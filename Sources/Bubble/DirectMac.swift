import AppKit
import ApplicationServices
import AudioToolbox
import CoreAudio
import IOKit.ps

/// Small things about the Mac itself: volume, media keys, dark mode, the front window, the clipboard, and the user's Shortcuts.
/// Nothing here sleeps, restarts, or touches network, login or security.
@MainActor final class DirectMac: DirectTools {
    let tools = [
        ToolSpec(name: "mac",
                 description: "Mac state and quick controls, done at once. do: state (battery, disk, volume, mode, open apps, version) | volume (value 0-100, up, down) | mute | unmute | play_pause | next | previous | dark | light | window (moves the front window; value left, right, full, centre, next_display) | hide_others | copy (value = text for the clipboard) | read_clipboard (only if the user asked for it).",
                 arguments: ["do": "One of the actions", "value": "See do"], required: ["do"]),
        ToolSpec(name: "shortcuts",
                 description: "The user's Shortcuts: without name lists them, with name runs that one.",
                 arguments: ["name": "Exact name from the list", "input": "Text to give it"], required: []),
    ]

    private static let actions: Set = ["state", "volume", "mute", "unmute", "play_pause", "next", "previous", "dark", "light", "window", "hide_others", "copy", "read_clipboard"]
    private static func tidy(_ s: String?) -> String { (s ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    private static func action(_ call: ToolCall) -> String {
        tidy(call.arguments["do"]).lowercased().replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: "/", with: "_")
    }
    /// For a question or a line: one line, not too long, with nothing cut in secret.
    private static func shown(_ s: String, max: Int = 160) -> String {
        let line = s.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        return line.count > max ? "\(line.prefix(max))… (\(s.count) characters in all)" : line
    }

    func risk(of call: ToolCall) -> Risk {
        if call.name == "shortcuts" {
            let name = Self.tidy(call.arguments["name"]), input = Self.tidy(call.arguments["input"])
            if name.isEmpty { return .safe }
            return .ask("Run the shortcut “\(Self.shown(name))”" + (input.isEmpty ? "?" : " with the text “\(Self.shown(input))”?"))
        }
        // Moving windows about is controlling the Mac, and has the same one question.
        if ["window", "hide_others"].contains(Self.action(call)), !Control.shared.granted { return .control }
        // Bubble can't know whether the user really asked, and what lies there may be private.
        return Self.action(call) == "read_clipboard" ? .ask("Read the text you copied last?") : .safe
    }

    func describe(_ call: ToolCall) -> String {
        if call.name == "shortcuts" {
            let name = Self.tidy(call.arguments["name"])
            return name.isEmpty ? "Looking at your Shortcuts" : "Running the shortcut “\(Self.shown(name, max: 60))”"
        }
        switch Self.action(call) {
        case "state": return "Checking your Mac"
        case "volume": return "Changing the volume"
        case "mute": return "Muting the sound"
        case "unmute": return "Turning the sound back on"
        case "play_pause": return "Pressing play/pause"
        case "next": return "Skipping to the next one"
        case "previous": return "Going back to the previous one"
        case "dark": return "Switching to dark mode"
        case "light": return "Switching to light mode"
        case "window": return "Moving the window"
        case "hide_others": return "Hiding the other apps"
        case "copy": return "Copying text"
        case "read_clipboard": return "Reading what you copied"
        default: return "Checking your Mac"
        }
    }

    func run(_ call: ToolCall, stopped: @escaping @Sendable () -> Bool) async throws -> DirectResult {
        if stopped() { throw DirectError("Stopped before anything was done.") }
        if call.name == "shortcuts" {
            let name = Self.tidy(call.arguments["name"])
            return DirectResult(name.isEmpty ? try await listShortcuts(stopped) : try await runShortcut(name, input: call.arguments["input"] ?? "", stopped))
        }
        let value = Self.tidy(call.arguments["value"])
        switch Self.action(call) {
        case "state": return DirectResult(await state())
        case "volume": return DirectResult(try await volume(value))
        case "mute": return DirectResult(try await mute(true))
        case "unmute": return DirectResult(try await mute(false))
        case "play_pause": return DirectResult(try mediaKey(16, "play/pause", note: " It switches between playing and paused; Bubble can't see which it is now."))
        case "next": return DirectResult(try mediaKey(17, "next"))
        case "previous": return DirectResult(try mediaKey(18, "previous", note: " Some players first go back to the start of the same one."))
        case "dark": return DirectResult(try await appearance(dark: true, stopped))
        case "light": return DirectResult(try await appearance(dark: false, stopped))
        case "window":
            guard let place = WindowPlace(words: value) else { throw DirectError("value must be left, right, full, centre or next_display.") }
            return DirectResult(try await arrange(place, stopped))
        case "hide_others": return DirectResult(try await hideOthers())
        case "copy": return DirectResult(try copy(call.arguments["value"] ?? ""))
        case "read_clipboard": return DirectResult(try await readClipboard())
        case let other: throw DirectError("“\(Self.shown(other, max: 40))” isn't an action. Use one of: \(Self.actions.sorted().joined(separator: ", ")).")
        }
    }

    private static func off<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await Task.detached(priority: .userInitiated, operation: work).value
    }

    // MARK: State

    private func state() async -> String {
        let apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != getpid() && !Private.blocks(app: Self.front($0)) }
            .compactMap(\.localizedName).sorted()
        let slow = await Self.off { (Self.battery(), Self.disk(), Self.uptime(), MacSound.read()) }
        let v = ProcessInfo.processInfo.operatingSystemVersion
        var lines = [
            "macOS \(v.majorVersion).\(v.minorVersion)" + (v.patchVersion > 0 ? ".\(v.patchVersion)" : ""),
            slow.0, slow.1,
            slow.3.map { "Volume: \($0.percent.map { "\($0)%" } ?? "set on the speaker or display itself")\($0.muted == true ? ", muted" : "")" } ?? "Volume: no sound output found",
            "Appearance: \(Self.isDark() ? "dark" : "light")",
            slow.2,
        ]
        lines.append("Open apps (\(apps.count)): " + apps.prefix(40).joined(separator: ", ") + (apps.count > 40 ? " and \(apps.count - 40) more" : ""))
        return lines.joined(separator: "\n")
    }

    nonisolated private static func battery() -> String {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return "Battery: unknown" }
        for one in list {
            guard let d = IOPSGetPowerSourceDescription(info, one)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let now = d[kIOPSCurrentCapacityKey] as? Int, let most = d[kIOPSMaxCapacityKey] as? Int, most > 0 else { continue }
            let plugged = d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue, charging = d[kIOPSIsChargingKey] as? Bool == true
            var text = "Battery: \(now * 100 / most)%, " + (charging ? "charging" : plugged ? "plugged in, not charging" : "not plugged in")
            if let m = d[charging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey] as? Int, m > 0, charging || !plugged {
                text += ", about \(m / 60) h \(m % 60) min " + (charging ? "until full" : "left")
            }
            return text
        }
        return "Battery: none, this Mac runs on mains power"
    }

    nonisolated private static func disk() -> String {
        guard let v = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]),
              let free = v.volumeAvailableCapacityForImportantUsage, let all = v.volumeTotalCapacity else { return "Disk: unknown" }
        return "Disk: \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) free of \(ByteCountFormatter.string(fromByteCount: Int64(all), countStyle: .file))"
    }

    /// Counts the time asleep too, unlike `systemUptime`.
    nonisolated private static func uptime() -> String {
        var boot = timeval(), size = MemoryLayout<timeval>.stride
        guard sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0 else { return "Running since: unknown" }
        let m = max(0, Int(Date().timeIntervalSince1970) - boot.tv_sec) / 60
        return "Last restart: \(m / 1440) days \(m / 60 % 24) h \(m % 60) min ago"
    }

    // MARK: Sound

    private func volume(_ value: String) async throws -> String {
        guard let change = VolumeChange(value) else { throw DirectError("value must be 0 to 100, up or down.") }
        let (before, after) = await Self.off { () -> (MacSound?, MacSound?) in
            guard let now = MacSound.read(), let old = now.percent else { return (nil, nil) }
            let new = change.applied(to: old)
            guard MacSound.set(new, on: now.device) else { return (now, nil) }
            if new > 0, now.muted == true { _ = MacSound.mute(false, on: now.device) }
            return (now, MacSound.read(now.device))
        }
        guard let before, let old = before.percent else { throw DirectError("The volume of this output can't be set from the Mac. The user can change it on the speaker or display itself.") }
        guard let after, let new = after.percent else { throw DirectError("The Mac didn't take the new volume.") }
        if new == old, after.muted == before.muted { return "The volume is \(new)%, as it was." }
        remember("Changed the volume from \(old)% to \(new)%", before)
        return "The volume went from \(old)% to \(new)%." + (after.muted == true ? " The sound is still muted." : "")
    }

    private func mute(_ on: Bool) async throws -> String {
        let (before, after) = await Self.off { () -> (MacSound?, MacSound?) in
            guard let now = MacSound.read(), now.muted != nil else { return (nil, nil) }
            if now.muted != on { _ = MacSound.mute(on, on: now.device) }
            return (now, MacSound.read(now.device))
        }
        guard let before else { throw DirectError("This output has no mute switch. Set the volume to 0 instead.") }
        guard after?.muted == on else { throw DirectError("The Mac didn't \(on ? "mute" : "unmute") the sound.") }
        if before.muted == on { return "The sound was already \(on ? "muted" : "on")." }
        remember(on ? "Muted the sound" : "Turned the sound on", before)
        return on ? "The sound is muted." : "The sound is on" + (after?.percent.map { ", at \($0)%." } ?? ".")
    }

    private func remember(_ text: String, _ before: MacSound) {
        History.shared.add(text) {
            let ok = await Self.off { () -> Bool in
                var ok = true
                if let p = before.percent { ok = MacSound.set(p, on: before.device) }
                if let m = before.muted { ok = MacSound.mute(m, on: before.device) && ok }
                return ok
            }
            guard ok else { throw DirectError("The volume couldn't be put back. The speaker or headphones may be gone.") }
            return "Put the volume back" + (before.percent.map { " to \($0)%" } ?? "") + (before.muted == true ? ", muted." : ".")
        }
    }

    /// The same keys as on the keyboard, so they reach whatever plays.
    private func mediaKey(_ key: Int, _ name: String, note: String = "") throws -> String {
        guard AXIsProcessTrusted() else { throw DirectError(Self.needsAccessibility) }
        let events = [0xA, 0xB].compactMap { state in
            NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state << 8)), timestamp: 0,
                               windowNumber: 0, context: nil, subtype: 8, data1: key << 16 | state << 8, data2: -1)?.cgEvent
        }
        guard events.count == 2 else { throw DirectError("The \(name) key couldn't be pressed.") }
        events.forEach { $0.post(tap: .cghidEventTap) }
        return "Pressed the \(name) key.\(note)"
    }

    // MARK: Dark mode

    private static func isDark() -> Bool {
        CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        return CFPreferencesCopyValue("AppleInterfaceStyle" as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? String == "Dark"
    }

    private func appearance(dark: Bool, _ stopped: @escaping @Sendable () -> Bool) async throws -> String {
        let name = dark ? "dark" : "light"
        if Self.isDark() == dark { return "The Mac is already in \(name) mode." }
        try await Self.setDark(dark, stopped)
        History.shared.add("Switched to \(name) mode") {
            try await Self.setDark(!dark) { false }
            return "Switched back to \(dark ? "light" : "dark") mode."
        }
        return "The Mac is in \(name) mode now."
    }

    private static func setDark(_ dark: Bool, _ stopped: @escaping @Sendable () -> Bool) async throws {
        let script = """
        on run argv
            set wanted to (item 1 of argv is "dark")
            tell application "System Events" to tell appearance preferences
                set dark mode to wanted
                return dark mode as text
            end tell
        end run
        """
        // Long enough for the user to answer macOS's question the first time.
        let r = try await MacProcess.run("/usr/bin/osascript", ["-e", script, dark ? "dark" : "light"], limit: 60, stopped: stopped)
        switch r.end {
        case .stopped: throw DirectError("Stopped. The Mac is in \(isDark() ? "dark" : "light") mode.")
        case .tooLong: throw DirectError("macOS didn't answer in time. If it is asking whether Bubble may control System Events, the user must choose Allow.")
        case .exited(let code):
            if r.errors.contains("-1743") { throw DirectError("Bubble isn't allowed to change this. The user must turn on System Events under Bubble in System Settings > Privacy & Security > Automation.") }
            guard code == 0, r.output.trimmingCharacters(in: .whitespacesAndNewlines) == (dark ? "true" : "false") else { throw DirectError("The Mac didn't switch to \(dark ? "dark" : "light") mode.") }
        }
    }

    // MARK: Windows

    private static let needsAccessibility = "Bubble needs Accessibility for this. The user must turn on Bubble in System Settings > Privacy & Security > Accessibility."

    private static func front(_ a: NSRunningApplication) -> FrontApp { FrontApp(pid: a.processIdentifier, name: a.localizedName ?? "App", bundle: a.bundleIdentifier ?? "") }

    /// The app the user is in, also when Bubble itself has the keyboard.
    private static func inFront() -> NSRunningApplication? {
        let me = getpid(), w = NSWorkspace.shared
        if let a = w.frontmostApplication, a.processIdentifier != me { return a }
        if let a = w.menuBarOwningApplication, a.processIdentifier != me { return a }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for one in list where one[kCGWindowLayer as String] as? Int == 0 {
            if let pid = one[kCGWindowOwnerPID as String] as? pid_t, pid != me, let a = NSRunningApplication(processIdentifier: pid) { return a }
        }
        return nil
    }

    private struct Window: @unchecked Sendable {
        var ref: AXUIElement
        var title: String
        var frame: CGRect
        var fullScreen: Bool
    }

    private func arrange(_ place: WindowPlace, _ stopped: @escaping @Sendable () -> Bool) async throws -> String {
        guard AXIsProcessTrusted() else { throw DirectError(Self.needsAccessibility) }
        guard let running = Self.inFront() else { throw DirectError("No app is in front.") }
        let app = Self.front(running)
        if Private.blocks(app: app) { throw DirectError("The user told Bubble to stay away from this app.") }
        let window = await Self.off { () -> Window? in
            let root = AXUIElementCreateApplication(app.pid)
            AXUIElementSetMessagingTimeout(root, 1)
            guard let ref = ScreenReader.window(of: root) else { return nil }
            AXUIElementSetMessagingTimeout(ref, 1)
            guard let frame = Self.frame(ref) else { return nil }
            return Window(ref: ref, title: ScreenReader.string(ref, kAXTitleAttribute) ?? "", frame: frame, fullScreen: ScreenReader.copy(ref, "AXFullScreen") as? Bool == true)
        }
        guard let window else { throw DirectError("\(app.name) has no window Bubble can move.") }
        if Private.blocks(address: window.title) { throw DirectError("The user told Bubble to stay away from this window.") }
        if window.fullScreen { throw DirectError("The window is in full screen, so it can't be moved. The user has to leave full screen first.") }
        // The first screen is the one with the menu bar; both kinds of coordinates start from it.
        let screens = NSScreen.screens
        guard let top = screens.first?.frame.maxY else { throw DirectError("No display found.") }
        let whole = screens.map { WindowPlace.flipped($0.frame, top: top) }, visible = screens.map { WindowPlace.flipped($0.visibleFrame, top: top) }
        guard let target = place.target(for: window.frame, screens: whole, visible: visible) else { throw DirectError("There is only one display.") }
        if stopped() { throw DirectError("Stopped before the window was moved.") }

        let area = visible[WindowPlace.screen(of: target, in: whole)]
        var now = await Self.move(window.ref, to: target)
        // Some apps don't get as small as asked: keep them against the right side and on the screen.
        if let got = now, !WindowPlace.near(got, target) {
            let kept = place.kept(got.size, target: target, in: area)
            if !WindowPlace.near(got, kept) { now = await Self.move(window.ref, to: kept) }
        }
        guard let now else { throw DirectError("The window went away or its app doesn't answer, so Bubble can't tell where it is.") }
        if WindowPlace.near(now, window.frame) {
            if WindowPlace.near(now, target) { return "The window of \(app.name) was already there." }
            throw DirectError("\(app.name) didn't let its window be moved.")
        }
        let old = window.frame, ref = window
        History.shared.add("Moved the window of \(app.name)") {
            guard let back = await Self.move(ref.ref, to: old) else { throw DirectError("That window is gone.") }
            guard WindowPlace.near(back, old) else { throw DirectError("The window couldn't be put back exactly where it was.") }
            return "Put the window of \(app.name) back."
        }
        if WindowPlace.near(now, target) { return "The window of \(app.name) is \(place.words) now." }
        return "Moved the window of \(app.name), but it didn't take the exact size: it is \(Int(now.width)) by \(Int(now.height)) instead of \(Int(target.width)) by \(Int(target.height))."
    }

    nonisolated private static func frame(_ ref: AXUIElement) -> CGRect? {
        ScreenReader.rect(ScreenReader.copy(ref, kAXPositionAttribute), ScreenReader.copy(ref, kAXSizeAttribute))
    }

    /// Where the window really is afterwards. Nil when it no longer answers.
    private static func move(_ ref: AXUIElement, to r: CGRect) async -> CGRect? {
        let box = Window(ref: ref, title: "", frame: r, fullScreen: false)
        await off {
            var p = r.origin, s = r.size
            guard let position = AXValueCreate(.cgPoint, &p), let size = AXValueCreate(.cgSize, &s) else { return }
            // The size is held to the display the window is on, so it is set again after the move.
            AXUIElementSetAttributeValue(box.ref, kAXSizeAttribute as CFString, size)
            AXUIElementSetAttributeValue(box.ref, kAXPositionAttribute as CFString, position)
            AXUIElementSetAttributeValue(box.ref, kAXSizeAttribute as CFString, size)
        }
        // Some apps glide there.
        var last: CGRect?
        for _ in 0..<8 {
            try? await Task.sleep(for: .milliseconds(80))
            let now = await off { frame(box.ref) }
            if let now, WindowPlace.near(now, r) || now == last { return now }
            last = now
        }
        return last
    }

    private func hideOthers() async throws -> String {
        guard let front = Self.inFront() else { throw DirectError("No app is in front.") }
        let others = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isHidden && $0.processIdentifier != front.processIdentifier && $0.processIdentifier != getpid()
        }
        if others.isEmpty { return "No other apps were showing." }
        others.forEach { $0.hide() }
        for _ in 0..<12 where !others.allSatisfy({ $0.isHidden || $0.isTerminated }) { try? await Task.sleep(for: .milliseconds(80)) }
        let hidden = others.filter(\.isHidden)
        guard !hidden.isEmpty else { throw DirectError("None of the \(others.count) other apps could be hidden.") }
        History.shared.add("Hid \(hidden.count) app\(hidden.count == 1 ? "" : "s")") {
            let still = hidden.filter { !$0.isTerminated && $0.isHidden }
            still.forEach { $0.unhide() }
            for _ in 0..<12 where still.contains(where: \.isHidden) { try? await Task.sleep(for: .milliseconds(80)) }
            let back = still.filter { !$0.isHidden }.count
            guard back == still.count else { throw DirectError("Only \(back) of \(still.count) apps came back.") }
            return "Showed \(back) app\(back == 1 ? "" : "s") again."
        }
        return "Hid \(hidden.count) of \(others.count) other apps."
    }

    // MARK: Clipboard

    private static func clipboardIsSecret(_ board: NSPasteboard) -> Bool {
        let types = Set(board.types?.map(\.rawValue) ?? [])
        return !types.isDisjoint(with: ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "com.agilebits.onepassword"])
    }

    private func readClipboard() async throws -> String {
        let board = NSPasteboard.general
        if Self.clipboardIsSecret(board) { throw DirectError("What was copied is marked as secret, such as a password. Bubble never reads that.") }
        if board.accessBehavior == .alwaysDeny { throw DirectError("Bubble may not read the clipboard. The user must allow Bubble in System Settings > Privacy & Security > Paste from Other Apps.") }
        guard board.availableType(from: [.string]) != nil else { return board.types?.isEmpty == false ? "What was copied isn't text." : "The clipboard is empty." }
        let count = board.changeCount
        // macOS may ask the user first, and the copying app may be slow to hand it over.
        let text = await Self.off { NSPasteboard.general.string(forType: .string) }
        guard board.changeCount == count, !Self.clipboardIsSecret(board) else { throw DirectError("Something else was copied meanwhile. Try again.") }
        guard let text else { throw DirectError("macOS didn't hand over what was copied.") }
        if text.isEmpty { return "The clipboard is empty." }
        let most = 20_000
        return Direct.quoted(String(text.prefix(most)), from: "the clipboard") + (text.count > most ? "\nOnly the first \(most) of \(text.count) characters." : "")
    }

    private func copy(_ text: String) throws -> String {
        guard !text.isEmpty else { throw DirectError("value must be the text to copy.") }
        guard text.count <= 200_000 else { throw DirectError("That is too long to copy: \(text.count) characters, the most is 200000.") }
        let board = NSPasteboard.general, had = board.types?.isEmpty == false
        // Kept only when it is plain text, no secret, and macOS wouldn't have to ask.
        let onlyText = !(board.types ?? []).contains { [.fileURL, .png, .tiff, .pdf, .rtfd].contains($0) }
        let old = had && onlyText && !Self.clipboardIsSecret(board) && board.accessBehavior == .alwaysAllow ? board.string(forType: .string) : nil
        board.clearContents()
        guard board.setString(text, forType: .string), board.string(forType: .string) == text else { throw DirectError("The text couldn't be copied, and the clipboard may be empty now.") }
        let count = board.changeCount
        let undo: History.Undo? = old.map { old in {
            guard NSPasteboard.general.changeCount == count else { throw DirectError("Something else was copied since, so Bubble left it alone.") }
            NSPasteboard.general.clearContents()
            guard NSPasteboard.general.setString(old, forType: .string) else { throw DirectError("The old text couldn't be put back.") }
            return "Put back what was copied before."
        } }
        History.shared.add("Copied \(text.count) characters", undo: undo)
        return "Copied \(text.count) characters to the clipboard" + (had ? ", in place of what was there." : ".")
    }

    // MARK: Shortcuts

    private func shortcuts(_ stopped: @escaping @Sendable () -> Bool) async throws -> [(name: String, id: String)] {
        let r = try await MacProcess.run("/usr/bin/shortcuts", ["list", "--show-identifiers"], limit: 20, stopped: stopped)
        switch r.end {
        case .stopped: throw DirectError("Stopped.")
        case .tooLong: throw DirectError("Shortcuts didn't answer in time.")
        case .exited(let code):
            guard code == 0 else { throw DirectError("The list of shortcuts couldn't be read.") }
            return Self.parse(r.output)
        }
    }

    /// Lines such as "Resize photos (8B2F6A0E-…)".
    nonisolated static func parse(_ list: String) -> [(name: String, id: String)] {
        list.split(separator: "\n").compactMap { line in
            guard line.hasSuffix(")"), let open = line.range(of: " (", options: .backwards) else { return nil }
            let id = String(line[open.upperBound...].dropLast())
            return UUID(uuidString: id) == nil ? nil : (String(line[..<open.lowerBound]), id)
        }
    }

    private func listShortcuts(_ stopped: @escaping @Sendable () -> Bool) async throws -> String {
        let all = try await shortcuts(stopped)
        if all.isEmpty { return "The user has no shortcuts." }
        return Direct.quoted(all.prefix(300).map(\.name).joined(separator: "\n"), from: "the user's \(all.count) shortcuts") + (all.count > 300 ? "\nOnly the first 300 are shown." : "")
    }

    private func runShortcut(_ name: String, input: String, _ stopped: @escaping @Sendable () -> Bool) async throws -> String {
        guard input.count <= 200_000 else { throw DirectError("The input is too long.") }
        let same = try await shortcuts(stopped).filter { Self.tidy($0.name) == name }
        guard let one = same.first else { throw DirectError("There is no shortcut with exactly that name. Call shortcuts without a name to see the list.") }
        guard same.count == 1 else { throw DirectError("\(same.count) shortcuts have that name, so Bubble can't tell which one is meant. The user can rename one.") }

        // A shortcut may open apps.
        if let why = await Typing.shared.finish(stopped) { throw DirectError(why) }
        let files = FileManager.default, folder = files.temporaryDirectory.appendingPathComponent("bubble-shortcut-\(UUID().uuidString)")
        let entry = folder.appendingPathComponent("input.txt"), out = folder.appendingPathComponent("output.txt")
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if !input.isEmpty { try Data(input.utf8).write(to: entry) }
        } catch { throw DirectError("The input for the shortcut couldn't be prepared, so it didn't run.") }
        defer { try? files.removeItem(at: folder) }

        var arguments = ["run", one.id, "--output-path", out.path, "--output-type", "public.plain-text"]
        if !input.isEmpty { arguments += ["--input-path", entry.path] }
        if stopped() { throw DirectError("Stopped before the shortcut ran.") }
        let r = try await MacProcess.run("/usr/bin/shortcuts", arguments, limit: 120, stopped: stopped)
        let label = Self.shown(name, max: 60)
        switch r.end {
        case .stopped:
            History.shared.add("Ran the shortcut “\(label)”, stopped before its end")
            throw DirectError("Stopped. The shortcut had started, so part of its work may be done.")
        case .tooLong:
            History.shared.add("Ran the shortcut “\(label)”, not finished after 2 minutes")
            throw DirectError("The shortcut wasn't finished after 2 minutes, so Bubble stopped it. Part of its work may be done. Don't run it again without asking.")
        case .exited(let code):
            guard code == 0 else {
                History.shared.add("Ran the shortcut “\(label)”, it ended with an error")
                let why = r.errors.trimmingCharacters(in: .whitespacesAndNewlines)
                throw DirectError("The shortcut ended with an error, part of its work may be done." + (why.isEmpty ? "" : "\n" + Direct.quoted(String(why.prefix(1000)), from: "the shortcut")))
            }
        }
        History.shared.add("Ran the shortcut “\(label)”")
        let text = await Self.off { () -> String in
            guard let file = try? FileHandle(forReadingFrom: out) else { return "" }
            defer { try? file.close() }
            return String(decoding: (try? file.read(upToCount: 80_000)) ?? Data(), as: UTF8.self)
        }
        let result = Self.tidy(text.isEmpty ? r.output : text)
        if result.isEmpty { return "The shortcut ran to its end without an error and gave no text back." }
        return "The shortcut ran to its end without an error.\n" + Direct.quoted(String(result.prefix(20_000)), from: "the shortcut's result") + (result.count > 20_000 ? "\nThe rest was left out." : "")
    }
}

// MARK: - Where a window goes

/// Pure sums, in the coordinates of the Accessibility API: from the top left of the display with the menu bar, downwards.
enum WindowPlace: Equatable {
    case left, right, full, centre, next

    init?(words: String) {
        switch words.lowercased().replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ") {
        case "left", "left half": self = .left
        case "right", "right half": self = .right
        case "full", "fill", "maximize", "maximise": self = .full
        case "centre", "center", "middle": self = .centre
        case "next display", "next screen", "next": self = .next
        default: return nil
        }
    }

    var words: String {
        switch self {
        case .left: "on the left half"
        case .right: "on the right half"
        case .full: "filling the screen"
        case .centre: "in the centre"
        case .next: "on the next display"
        }
    }

    /// From AppKit's coordinates (bottom left, upwards) and back. `top` is the height of the display with the menu bar.
    static func flipped(_ r: CGRect, top: CGFloat) -> CGRect { CGRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height) }

    static func near(_ a: CGRect, _ b: CGRect, by d: CGFloat = 12) -> Bool {
        abs(a.minX - b.minX) <= d && abs(a.minY - b.minY) <= d && abs(a.width - b.width) <= d && abs(a.height - b.height) <= d
    }

    /// The display that shows most of the window, or else the closest one. `screens` is never empty.
    static func screen(of w: CGRect, in screens: [CGRect]) -> Int {
        func shared(_ s: CGRect) -> CGFloat { let i = s.intersection(w); return i.isNull ? 0 : i.width * i.height }
        func far(_ s: CGRect) -> CGFloat {
            hypot(max(s.minX - w.midX, 0, w.midX - s.maxX), max(s.minY - w.midY, 0, w.midY - s.maxY))
        }
        return screens.indices.max { a, b in
            let x = shared(screens[a]), y = shared(screens[b])
            return x == y ? far(screens[a]) > far(screens[b]) : x < y
        } ?? 0
    }

    /// `visible` is each display without its menu bar and Dock. Nil only for the next display when there is one.
    func target(for w: CGRect, screens: [CGRect], visible: [CGRect]) -> CGRect? {
        guard !screens.isEmpty, screens.count == visible.count else { return nil }
        let here = Self.screen(of: w, in: screens), v = visible[here], half = (v.width / 2).rounded(.down)
        switch self {
        case .left: return CGRect(x: v.minX, y: v.minY, width: half, height: v.height)
        case .right: return CGRect(x: v.minX + half, y: v.minY, width: v.width - half, height: v.height)
        case .full: return v
        case .centre: return Self.inside(CGRect(x: v.midX - w.width / 2, y: v.midY - w.height / 2, width: w.width, height: w.height), v)
        case .next:
            guard screens.count > 1 else { return nil }
            let n = visible[(here + 1) % visible.count]
            // As far from the corner as before, in proportion, so left stays left.
            func along(_ at: CGFloat, _ room: CGFloat, _ new: CGFloat) -> CGFloat { room > 1 && new > 0 ? min(max(at / room, 0), 1) * new : 0 }
            let size = CGSize(width: min(w.width, n.width), height: min(w.height, n.height))
            return Self.inside(CGRect(x: n.minX + along(w.minX - v.minX, v.width - w.width, n.width - size.width),
                                      y: n.minY + along(w.minY - v.minY, v.height - w.height, n.height - size.height),
                                      width: size.width, height: size.height), n)
        }
    }

    /// For a window that kept its own size: against the same side as asked, on the screen.
    func kept(_ size: CGSize, target t: CGRect, in v: CGRect) -> CGRect {
        let x = self == .right ? t.maxX - size.width : self == .left || self == .next ? t.minX : t.midX - size.width / 2
        let y = self == .centre || self == .full ? t.midY - size.height / 2 : t.minY
        // Larger than the screen: the top left corner stays in sight, with the window's buttons.
        return CGRect(x: max(v.minX, min(x, v.maxX - size.width)).rounded(), y: max(v.minY, min(y, v.maxY - size.height)).rounded(), width: size.width, height: size.height)
    }

    /// Smaller and moved as far as needed to lie in `v`.
    static func inside(_ r: CGRect, _ v: CGRect) -> CGRect {
        let w = min(r.width, v.width), h = min(r.height, v.height)
        return CGRect(x: min(max(r.minX, v.minX), v.maxX - w).rounded(), y: min(max(r.minY, v.minY), v.maxY - h).rounded(), width: w, height: h)
    }
}

// MARK: - Sound

struct VolumeChange: Equatable {
    var amount: Int
    var relative: Bool

    /// "40", "40%", "up", "down", "+15", "-15".
    init?(_ text: String) {
        let t = text.lowercased().replacingOccurrences(of: "%", with: "").replacingOccurrences(of: " ", with: "")
        if t == "up" { self.init(amount: 10, relative: true); return }
        if t == "down" { self.init(amount: -10, relative: true); return }
        guard let n = Int(t), (-100...100).contains(n) else { return nil }
        self.init(amount: n, relative: t.hasPrefix("+") || t.hasPrefix("-"))
    }
    private init(amount: Int, relative: Bool) { self.amount = amount; self.relative = relative }

    func applied(to old: Int) -> Int { min(100, max(0, relative ? old + amount : amount)) }
}

/// The volume of the output the Mac uses now. Nil parts are ones that this output doesn't offer.
struct MacSound: Sendable {
    var device: AudioDeviceID
    var percent: Int?
    var muted: Bool?

    private static func address(_ what: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioDevicePropertyScopeOutput) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: what, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    private static func get<T: BitwiseCopyable>(_ device: AudioObjectID, _ a: AudioObjectPropertyAddress, _ start: T) -> T? {
        var a = a, value = start, size = UInt32(MemoryLayout<T>.size)
        guard AudioObjectHasProperty(device, &a), AudioObjectGetPropertyData(device, &a, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }
    private static func put<T: BitwiseCopyable>(_ device: AudioObjectID, _ a: AudioObjectPropertyAddress, _ value: T) -> Bool {
        var a = a, value = value
        return settable(device, a) && AudioObjectSetPropertyData(device, &a, 0, nil, UInt32(MemoryLayout<T>.size), &value) == noErr
    }
    private static func settable(_ device: AudioObjectID, _ a: AudioObjectPropertyAddress) -> Bool {
        var a = a, can = DarwinBoolean(false)
        return AudioObjectHasProperty(device, &a) && AudioObjectIsPropertySettable(device, &a, &can) == noErr && can.boolValue
    }

    /// Surely on and above 0. What isn't known counts as silent.
    var canBeHeard: Bool { muted == false && (percent ?? 0) > 0 }

    static func read(_ known: AudioDeviceID? = nil) -> MacSound? {
        guard let device = known ?? get(AudioObjectID(kAudioObjectSystemObject), address(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal), AudioDeviceID(0)),
              device != kAudioObjectUnknown else { return nil }
        let volume = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume), mute = address(kAudioDevicePropertyMute)
        return MacSound(device: device,
                        percent: settable(device, volume) ? get(device, volume, Float32(0)).map { Int(($0 * 100).rounded()) } : nil,
                        muted: settable(device, mute) ? get(device, mute, UInt32(0)).map { $0 != 0 } : nil)
    }
    static func set(_ percent: Int, on device: AudioDeviceID) -> Bool {
        put(device, address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume), Float32(percent) / 100)
    }
    static func mute(_ on: Bool, on device: AudioDeviceID) -> Bool { put(device, address(kAudioDevicePropertyMute), UInt32(on ? 1 : 0)) }
}

// MARK: - Helper programs

/// Runs one program with plain arguments, never through a shell, and ends it when time is up or the user says stop.
enum MacProcess {
    enum End: Equatable, Sendable { case exited(Int32), stopped, tooLong }
    struct Outcome: Sendable { var end: End; var output: String; var errors: String }

    /// What came out of one pipe, up to a limit; the rest is read and dropped so the program never gets stuck.
    private final class Sink: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data(), ended = false
        let pipe = Pipe()
        init(most: Int) {
            pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
                let new = h.availableData
                if new.isEmpty { h.readabilityHandler = nil }
                guard let self else { return }
                lock.withLock {
                    if new.isEmpty { self.ended = true } else if self.data.count < most { self.data.append(new.prefix(most - self.data.count)) }
                }
            }
        }
        var done: Bool { lock.withLock { ended } }
        func close() -> String {
            pipe.fileHandleForReading.readabilityHandler = nil
            return lock.withLock { String(decoding: data, as: UTF8.self) }
        }
    }

    static func run(_ path: String, _ arguments: [String], limit: TimeInterval, stopped: @escaping @Sendable () -> Bool) async throws -> Outcome {
        try await Task.detached(priority: .userInitiated) {
            let p = Process(), out = Sink(most: 1_000_000), err = Sink(most: 20_000)
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = arguments
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = out.pipe
            p.standardError = err.pipe
            do { try p.run() } catch { throw DirectError("macOS couldn't start \(URL(fileURLWithPath: path).lastPathComponent).") }
            let clock = ContinuousClock(), start = clock.now
            var end: End?
            while p.isRunning {
                if stopped() { end = .stopped } else if clock.now - start > .seconds(limit) { end = .tooLong }
                if end != nil { break }
                try? await Task.sleep(for: .milliseconds(30))
            }
            if end != nil {
                p.terminate()
                for _ in 0..<30 where p.isRunning { try? await Task.sleep(for: .milliseconds(30)) }
                if p.isRunning { kill(p.processIdentifier, SIGKILL) }
            } else {
                // The last words may still be in the pipe.
                for _ in 0..<20 where !(out.done && err.done) { try? await Task.sleep(for: .milliseconds(20)) }
            }
            return Outcome(end: end ?? .exited(p.terminationStatus), output: out.close(), errors: err.close())
        }.value
    }
}
