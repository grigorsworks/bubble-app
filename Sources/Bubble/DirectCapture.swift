import AppKit
import AVFoundation
import Carbon
import ScreenCaptureKit

/// Saves a picture or a short recording as a file the user can keep or attach. It is not shown to the AI: that is what look is for.
@MainActor final class DirectCapture: DirectTools {
    private let reader = ScreenReader()

    let tools = [ToolSpec(name: "capture", description: "Save a screenshot, or a short recording, as a file for the user (to keep, or to attach to a mail). You get its path, not the picture; to see something yourself use look. Nothing else can be done while it records.",
                          arguments: ["what": "window (the front one, default) or screen",
                                      "area": "Optional, only this part: x,y x,y (two corners in thousandths of the window or screen)",
                                      "seconds": "Record this long, 1 to 60, instead of a picture",
                                      "format": "Recording: mov (default) or mp4",
                                      "sound": "true to record the Mac's sound too. Only if asked",
                                      "folder": "Default Desktop. Another existing folder in the home folder, such as ~/Documents/Invoices",
                                      "copy": "true to put it on the clipboard too. Only if asked"], required: [])]

    /// A picture is a new file with a way back. Filming goes on for a while, so it has a question.
    func risk(of call: ToolCall) -> Risk {
        let s = Self.word(call, "seconds")
        let folder = Self.word(call, "folder")
        if s.isEmpty || s == "0" { return FileRules.syncs("/" + folder) ? .ask("Save a screenshot to “\(ScreenText.clean(folder, max: 80))”? Others may see that folder.") : .safe }
        return .ask("Record \(Self.word(call, "what") == "screen" ? "the screen" : "the window") for \(ScreenText.clean(s, max: 10)) seconds\(Self.word(call, "sound") == "true" ? ", with the Mac's sound" : "")?")
    }

    func describe(_ call: ToolCall) -> String {
        let place = Self.word(call, "what") == "screen" ? "the screen" : "the window"
        return Self.word(call, "seconds").isEmpty ? "Taking a screenshot of \(place)" : "Recording \(place)"
    }

    // MARK: Running

    private struct Wish {
        var screen = false, area: CGRect? = nil, seconds: Double? = nil, mp4 = false, sound = false, copy = false, folder: URL
    }
    private struct Scene {
        var filter: SCContentFilter, how: SCStreamConfiguration
        /// What is in the picture, in screen points, and what must be black in it.
        var frame: CGRect, hidden: [CGRect]
        var window: CGWindowID? = nil
        /// Private windows that are left out already, so they are no surprise later.
        var out: Set<CGWindowID> = []
    }

    func run(_ call: ToolCall, stopped: @escaping @Sendable () -> Bool) async throws -> DirectResult {
        let wish = try Self.wish(call)
        guard CGPreflightScreenCaptureAccess() else { throw DirectError("Screen Recording permission is missing. The user can switch on Bubble in System Settings > Privacy & Security > Screen & System Audio Recording.") }
        guard AXIsProcessTrusted() else { throw DirectError("Accessibility permission is missing, so Bubble can't check for private fields. The user can switch on Bubble in System Settings > Privacy & Security > Accessibility.") }
        guard let app = Self.appInFront() else { throw DirectError("There is no app in front.") }
        try Self.check(app)
        let scene = try await scene(app, wish, stopped)
        if stopped() { throw DirectError("Stopped. Nothing was saved.") }
        try Self.check(app)
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("bubble-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        var length: Double?, picture: Data?
        if let seconds = wish.seconds {
            length = try await record(scene, app, seconds, wish, to: temporary, stopped)
        } else {
            guard let image = await Self.within(10, { try? await SCScreenshotManager.captureImage(contentFilter: scene.filter, configuration: scene.how) }) ?? nil else { throw DirectError("The picture couldn't be taken.") }
            // Something private may have come up in that moment.
            try Self.check(app); try Self.checkWindows(scene)
            picture = await Task.detached { Self.png(image, scene.frame, scene.hidden) }.value
            guard picture != nil else { throw DirectError("The picture couldn't be taken.") }
            if stopped() { throw DirectError("Stopped. Nothing was saved.") }
        }
        let kind = picture != nil ? "png" : wish.mp4 ? "mp4" : "mov", ready = picture
        let file = try await Task.detached { try Self.save(ready, temporary, in: wish.folder, kind) }.value
        let noun = picture != nil ? "screenshot" : "recording"
        History.shared.add("Saved a \(noun): \(file.lastPathComponent)") {
            guard FileManager.default.fileExists(atPath: file.path) else { throw DirectError("\(file.lastPathComponent) isn't there any more.") }
            do { try FileManager.default.trashItem(at: file, resultingItemURL: nil) } catch { throw DirectError("\(file.lastPathComponent) couldn't be put in the Bin.") }
            return "Put \(file.lastPathComponent) in the Bin."
        }
        var said = "Saved the \(noun) of \(wish.screen ? "the screen" : "the front window (\(ScreenText.clean(app.name, max: 60)))"): \(file.path)"
        if let length {
            said += "\nIt is \(String(format: "%.1f", length)) seconds long."
            if let asked = wish.seconds, length < asked - 0.5 { said += " It was stopped early." }
        }
        if !scene.hidden.isEmpty { said += "\nPrivate fields are blacked out in it." }
        if !scene.out.isEmpty { said += "\nPrivate windows were left out." }
        if wish.copy { said += Self.copy(picture, file) ? "\nIt is on the clipboard too." : "\nIt couldn't be put on the clipboard." }
        return DirectResult(said)
    }

    // MARK: What was asked

    private static func word(_ call: ToolCall, _ name: String) -> String { (call.arguments[name] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    private static func wish(_ call: ToolCall) throws -> Wish {
        var w = Wish(folder: try folder((call.arguments["folder"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)))
        switch word(call, "what") {
        case "", "window": break
        case "screen": w.screen = true
        default: throw DirectError("what must be window or screen.")
        }
        let area = word(call, "area")
        if !area.isEmpty {
            guard let p = MacHands.places(area), p.count == 2, abs(p[0].x - p[1].x) >= 5, abs(p[0].y - p[1].y) >= 5 else {
                throw DirectError("area must be two corners in thousandths, such as 100,200 600,700.")
            }
            w.area = CGRect(x: min(p[0].x, p[1].x), y: min(p[0].y, p[1].y), width: abs(p[0].x - p[1].x), height: abs(p[0].y - p[1].y))
        }
        let seconds = word(call, "seconds")
        if !seconds.isEmpty, seconds != "0" {
            guard let n = Double(seconds), (1...60).contains(n) else { throw DirectError("seconds must be a number from 1 to 60.") }
            w.seconds = n
        }
        switch word(call, "format") {
        case "", "mov", "png": break
        case "mp4": w.mp4 = true
        default: throw DirectError("format must be mov or mp4. Screenshots are always png.")
        }
        w.sound = word(call, "sound") == "true"; w.copy = word(call, "copy") == "true"
        return w
    }

    /// An ordinary folder of the user's: in the home folder, not hidden, not in Library, not inside an app or a photo library.
    nonisolated static func folder(_ text: String) throws -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        let path = text.isEmpty ? "Desktop" : text
        let raw = path == "~" ? home : path.hasPrefix("~/") ? home.appendingPathComponent(String(path.dropFirst(2)))
            : path.hasPrefix("/") ? URL(fileURLWithPath: path) : home.appendingPathComponent(path)
        let url = raw.standardizedFileURL.resolvingSymlinksInPath()
        let base = home.pathComponents, parts = url.pathComponents
        guard parts.starts(with: base) else { throw DirectError("Captures can only be saved in the user's home folder.") }
        let inside = parts.dropFirst(base.count)
        guard inside.first?.lowercased() != "library", !inside.contains(where: { $0.hasPrefix(".") }) else { throw DirectError("Captures aren't saved in hidden or system folders. Choose an ordinary one, such as Desktop.") }
        let info = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        guard info?.isDirectory == true, info?.isPackage != true else { throw DirectError("There is no folder “\(ScreenText.clean(path))”.") }
        return url
    }

    // MARK: What is private

    private static func appInFront() -> FrontApp? {
        func make(_ a: NSRunningApplication) -> FrontApp { FrontApp(pid: a.processIdentifier, name: a.localizedName ?? "App", bundle: a.bundleIdentifier ?? "") }
        let me = getpid()
        if let a = NSWorkspace.shared.frontmostApplication, a.processIdentifier != me { return make(a) }
        if let a = NSWorkspace.shared.menuBarOwningApplication, a.processIdentifier != me { return make(a) }
        for w in windows() where w[kCGWindowLayer as String] as? Int == 0 {
            if let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != me, let a = NSRunningApplication(processIdentifier: pid) { return make(a) }
        }
        return nil
    }

    private static func windows() -> [[String: Any]] {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    }

    private static func isPrivate(_ app: FrontApp) -> Bool { RiskRules.isPasswordManager(app) || Private.blocks(app: app) }

    private static func check(_ app: FrontApp) throws {
        if IsSecureEventInputEnabled() { throw DirectError("A password field is active, so Bubble captures nothing now.") }
        if RiskRules.isPasswordManager(app) { throw DirectError("The app in front keeps passwords, so Bubble captures nothing.") }
        if Private.blocks(app: app) { throw DirectError("The user keeps \(ScreenText.clean(app.name, max: 60)) private, so Bubble captures nothing while it is in front.") }
        guard appInFront()?.pid == app.pid else { throw DirectError("Another app came to the front, so nothing was saved. Try again.") }
    }

    /// Private windows on the screen now, by app and by title.
    private static func privateWindows() -> Set<CGWindowID> {
        var out: Set<CGWindowID> = [], known: [pid_t: Bool] = [:]
        for w in windows() {
            guard let id = w[kCGWindowNumber as String] as? CGWindowID, let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != getpid() else { continue }
            let title = w[kCGWindowName as String] as? String ?? ""
            let blocked = known[pid] ?? isPrivate(FrontApp(pid: pid, name: w[kCGWindowOwnerName as String] as? String ?? "", bundle: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""))
            known[pid] = blocked
            if blocked || !title.isEmpty && Private.blocks(address: title) { out.insert(id) }
        }
        return out
    }

    /// A private window that wasn't there when the scene was made.
    private static func checkWindows(_ s: Scene) throws {
        let new = privateWindows().subtracting(s.out)
        if s.window.map(new.contains) ?? !new.isEmpty { throw DirectError("Something private came on the screen, so nothing was saved.") }
    }

    /// Windows whose page the user keeps private. The title doesn't always give the address, the app does.
    private func privatePages(_ pids: Set<pid_t>) async -> [(pid: pid_t, frame: CGRect)] {
        let watches = Private.watchesSites
        let pages = await reader.act { () -> [(pid_t, CGRect, String)] in
            pids.flatMap { pid -> [(pid_t, CGRect, String)] in
                let root = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(root, 0.3)
                return (ScreenReader.list(root, kAXWindowsAttribute, max: 40) ?? []).compactMap { w in
                    let v = ScreenReader.batch(w, [kAXPositionAttribute, kAXSizeAttribute, kAXDocumentAttribute])
                    guard v.count == 3, let frame = ScreenReader.rect(v[0], v[1]) else { return nil }
                    if let address = v[2] as? String, !address.isEmpty { return (pid, frame, address) }
                    // Only browsers show websites. One whose address can't be read is left out: better too much than too little.
                    guard watches, let app = NSRunningApplication(processIdentifier: pid),
                          RiskRules.isBrowser(FrontApp(pid: pid, name: app.localizedName ?? "", bundle: app.bundleIdentifier ?? "")) else { return nil }
                    guard let address = MacHands.address(w) else { return (pid, frame, Private.unknown) }
                    return address.isEmpty ? nil : (pid, frame, address)
                }
            }
        }
        return pages.filter { $0.2 == Private.unknown || Private.blocks(address: $0.2) }.map { ($0.0, $0.1) }
    }

    // MARK: The scene

    private static func distance(_ a: CGRect, _ b: CGRect) -> CGFloat { abs(a.minX - b.minX) + abs(a.minY - b.minY) + abs(a.width - b.width) + abs(a.height - b.height) }

    private func scene(_ app: FrontApp, _ wish: Wish, _ stopped: @escaping @Sendable () -> Bool) async throws -> Scene {
        let shot = await reader.read(app, stopped: stopped)
        if stopped() { throw DirectError("Stopped. Nothing was saved.") }
        let secret = shot.elements.filter { $0.secret && !$0.frame.isNull }
        // A password shows as dots, a card number doesn't, and a moving picture can't be blacked out safely.
        if wish.seconds != nil, secret.contains(where: { $0.subrole != "AXSecureTextField" }) { throw DirectError("There is a private field in the window, such as a card number, so Bubble doesn't record it. A screenshot works: the field is blacked out there.") }
        let hidden = secret.map(\.frame)
        let place = await reader.act { () -> CGRect? in
            guard let w = ScreenReader.window(of: AXUIElementCreateApplication(app.pid)) else { return nil }
            let v = ScreenReader.batch(w, [kAXPositionAttribute, kAXSizeAttribute])
            return ScreenReader.rect(v[0], v[1])
        }
        guard let content = await Self.within(10, { try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) }) ?? nil else { throw DirectError("The screen can't be captured now.") }
        let how = SCStreamConfiguration()
        var made: Scene
        if wish.screen {
            let middle = place.map { CGPoint(x: $0.midX, y: $0.midY) }
            guard let display = content.displays.first(where: { d in middle.map(d.frame.contains) ?? false }) ?? content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first else { throw DirectError("No screen was found.") }
            let me = getpid(), titled = Self.privateWindows()
            let pages = await privatePages(Set(content.windows.filter { $0.windowLayer == 0 }.compactMap { $0.owningApplication?.processID }).subtracting([me]))
            // A banner can show words of a private app, and doesn't say whose it is.
            let banners = !Private.list.apps.isEmpty || Private.watchesSites
            func blocked(_ a: SCRunningApplication) -> Bool { a.processID == me || banners && a.bundleIdentifier == "com.apple.notificationcenterui" || Self.isPrivate(FrontApp(pid: a.processID, name: a.applicationName, bundle: a.bundleIdentifier)) }
            let out = content.windows.filter { w in
                titled.contains(w.windowID) || w.owningApplication.map(blocked) ?? false || pages.contains { $0.pid == w.owningApplication?.processID && Self.distance($0.frame, w.frame) < 20 }
            }
            // While recording, only the apps that are known now can show new windows.
            let filter = wish.seconds == nil ? SCContentFilter(display: display, excludingWindows: out)
                : SCContentFilter(display: display, including: content.applications.filter { !blocked($0) }, exceptingWindows: out)
            made = Scene(filter: filter, how: how, frame: display.frame, hidden: hidden)
            made.out = Set(out.filter { $0.owningApplication?.processID != me && $0.isOnScreen }.map(\.windowID))
        } else {
            guard let place, let window = content.windows.filter({ $0.owningApplication?.processID == app.pid }).min(by: { Self.distance($0.frame, place) < Self.distance($1.frame, place) }),
                  Self.distance(window.frame, place) < 20 else { throw DirectError("There is no window to capture in \(ScreenText.clean(app.name, max: 60)).") }
            let pages = await privatePages([app.pid])
            if Private.blocks(address: shot.window) || pages.contains(where: { Self.distance($0.frame, window.frame) < 20 }) { throw DirectError("The user keeps this page private, so Bubble captures nothing.") }
            made = Scene(filter: SCContentFilter(desktopIndependentWindow: window), how: how, frame: window.frame, hidden: hidden, window: window.windowID)
            // Attached windows that stick out would shift the picture.
            how.includeChildWindows = hidden.isEmpty && !content.windows.contains {
                $0.owningApplication?.processID == app.pid && $0.windowID != window.windowID && $0.frame.intersects(window.frame) && !window.frame.contains($0.frame)
            }
            how.ignoreShadowsSingleWindow = true
        }
        if let a = wish.area {
            let part = CGRect(x: a.minX / 1000 * made.frame.width, y: a.minY / 1000 * made.frame.height, width: a.width / 1000 * made.frame.width, height: a.height / 1000 * made.frame.height)
            how.sourceRect = part
            made.frame = part.offsetBy(dx: made.frame.minX, dy: made.frame.minY)
        }
        made.hidden = hidden.filter { $0.intersects(made.frame) }
        var scale = CGFloat(made.filter.pointPixelScale)
        if wish.seconds != nil { scale = min(scale, 2560 / max(made.frame.width, made.frame.height, 1)) }
        // Video needs even sizes.
        how.width = max(2, Int(made.frame.width * scale) / 2 * 2); how.height = max(2, Int(made.frame.height * scale) / 2 * 2)
        how.showsCursor = wish.seconds != nil
        how.colorSpaceName = CGColorSpace.sRGB
        return made
    }

    // MARK: Recording

    /// How long the finished recording is.
    private func record(_ s: Scene, _ app: FrontApp, _ seconds: Double, _ wish: Wish, to file: URL, _ stopped: @escaping @Sendable () -> Bool) async throws -> Double {
        s.how.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        s.how.pixelFormat = kCVPixelFormatType_32BGRA
        s.how.queueDepth = 6
        if wish.sound { s.how.capturesAudio = true; s.how.excludesCurrentProcessAudio = true; s.how.sampleRate = 48000; s.how.channelCount = 2 }
        let film = try Film(file, width: s.how.width, height: s.how.height, mp4: wish.mp4, sound: wish.sound)
        let stream = SCStream(filter: s.filter, configuration: s.how, delegate: film)
        do {
            try stream.addStreamOutput(film, type: .screen, sampleHandlerQueue: film.line)
            if wish.sound { try stream.addStreamOutput(film, type: .audio, sampleHandlerQueue: film.line) }
        } catch { throw DirectError("The recording couldn't start.") }
        guard await Self.within(10, { (try? await stream.startCapture()) != nil }) == true else {
            Task { try? await stream.stopCapture() }
            film.drop(); throw DirectError("The recording couldn't start.")
        }
        do {
            let start = ContinuousClock.now
            while !film.started {
                if stopped() || film.broken || .now - start > .seconds(5) { throw DirectError(stopped() ? "Stopped. Nothing was saved." : "The recording couldn't start.") }
                try await Task.sleep(for: .milliseconds(20))
            }
            let end = ContinuousClock.now + .seconds(seconds)
            while .now < end, !stopped(), !film.broken {
                if IsSecureEventInputEnabled() { throw DirectError("A password field became active, so nothing was saved.") }
                if s.window == nil, let now = Self.appInFront(), Self.isPrivate(now) { throw DirectError("A private app came to the front, so nothing was saved.") }
                try Self.checkWindows(s)
                try? await Task.sleep(for: min(.milliseconds(150), end - .now))
            }
        } catch {
            _ = await Self.within(5) { try? await stream.stopCapture() }
            film.drop()
            throw error
        }
        _ = await Self.within(5) { try? await stream.stopCapture() }
        guard await Self.within(20, { await film.finish() }) == true else { film.drop(); throw DirectError("The recording couldn't be saved.") }
        // What the file really holds.
        guard let length = try? await AVURLAsset(url: file, options: [AVURLAssetOverrideMIMETypeKey: wish.mp4 ? "video/mp4" : "video/quicktime"]).load(.duration).seconds, length > 0 else { throw DirectError("The recording came out empty, so nothing was saved.") }
        return length
    }

    // MARK: Files

    nonisolated private static func png(_ image: CGImage, _ frame: CGRect, _ hidden: [CGRect]) -> Data? {
        var image = image
        if !hidden.isEmpty {
            let w = CGFloat(image.width), h = CGFloat(image.height), sx = w / frame.width, sy = h / frame.height
            guard let c = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            c.setFillColor(CGColor(gray: 0, alpha: 1))
            for f in hidden { c.fill(CGRect(x: (f.minX - frame.minX) * sx, y: h - (f.maxY - frame.minY) * sy, width: f.width * sx, height: f.height * sy).insetBy(dx: -3, dy: -3)) }
            guard let made = c.makeImage() else { return nil }
            image = made
        }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    /// Never over a file that is there: both ways of writing refuse that themselves.
    nonisolated static func save(_ picture: Data?, _ recording: URL, in folder: URL, _ kind: String, at time: Date = Date()) throws -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let name = "Bubble \(f.string(from: time))"
        for n in 1...50 {
            let file = folder.appendingPathComponent(n == 1 ? "\(name).\(kind)" : "\(name) \(n).\(kind)")
            do {
                if let picture { try picture.write(to: file, options: .withoutOverwriting) } else { try FileManager.default.moveItem(at: recording, to: file) }
            } catch let e as CocoaError where e.code == .fileWriteFileExists { continue
            } catch let e as CocoaError where e.code == .fileWriteNoPermission || e.code == .fileReadNoPermission {
                throw DirectError("macOS doesn't let Bubble save in \(folder.lastPathComponent). The user can allow it in System Settings > Privacy & Security > Files & Folders.")
            } catch { throw DirectError("The file couldn't be saved in \(folder.lastPathComponent): \(error.localizedDescription)") }
            let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
            guard size > 0 else { throw DirectError("The file came out empty.") }
            return file
        }
        throw DirectError("There are too many captures from this second. Try again.")
    }

    private static func copy(_ picture: Data?, _ file: URL) -> Bool {
        let board = NSPasteboard.general
        board.clearContents()
        return picture.map { board.setData($0, forType: .png) } ?? board.writeObjects([file as NSURL])
    }

    /// The result, or nil when it takes longer. The work itself may go on.
    private static func within<T>(_ seconds: Double, _ work: @escaping @Sendable () async -> T) async -> T? {
        let answer = FirstAnswer<Late<T>>()
        return await withCheckedContinuation { (done: CheckedContinuation<Late<T>, Never>) in
            answer.wait(done)
            Task.detached { let v = await work(); answer.give(Late(value: v)) }
            Task.detached { try? await Task.sleep(for: .seconds(seconds)); answer.give(Late(value: nil)) }
        }.value
    }
}

private struct Late<T>: @unchecked Sendable { var value: T? }

/// Writes what the screen gives to a file. A still screen gives no new frames, so the last one is held until the end.
final class Film: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let line = DispatchQueue(label: "bubble.film", qos: .userInitiated)
    private let lock = NSLock()
    private var began = false, dead = false
    // Only on `line`.
    private let writer: AVAssetWriter, video: AVAssetWriterInput, audio: AVAssetWriterInput?
    private var first = CMTime.invalid, last: CMSampleBuffer?, closed = false

    var started: Bool { lock.withLock { began } }
    var broken: Bool { lock.withLock { dead } }

    init(_ file: URL, width: Int, height: Int, mp4: Bool, sound: Bool) throws {
        do { writer = try AVAssetWriter(outputURL: file, fileType: mp4 ? .mp4 : .mov) } catch { throw DirectError("The recording couldn't start.") }
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height])
        video.expectsMediaDataInRealTime = true
        writer.add(video)
        if sound {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 160_000])
            a.expectsMediaDataInRealTime = true
            writer.add(a); audio = a
        } else { audio = nil }
        super.init()
        guard writer.startWriting() else { throw DirectError("The recording couldn't start.") }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) { take(sample, sound: type == .audio) }
    func stream(_ stream: SCStream, didStopWithError error: Error) { lock.withLock { dead = true } }

    /// On `line`.
    func take(_ sample: CMSampleBuffer, sound: Bool) {
        guard !closed, sample.isValid else { return }
        if writer.status == .failed { lock.withLock { dead = true }; return }
        if sound {
            if first.isValid, sample.presentationTimeStamp >= first, let audio, audio.isReadyForMoreMediaData { audio.append(sample) }
            return
        }
        // Frames without a change carry no picture.
        guard sample.imageBuffer != nil else { return }
        if !first.isValid {
            first = sample.presentationTimeStamp
            writer.startSession(atSourceTime: first)
            lock.withLock { began = true }
        }
        if video.isReadyForMoreMediaData, last.map({ sample.presentationTimeStamp > $0.presentationTimeStamp }) ?? true, video.append(sample) { last = sample }
    }

    /// `now` is the clock the frames are stamped with.
    func finish(at now: CMTime = CMClockGetTime(CMClockGetHostTimeClock())) async -> Bool {
        await withCheckedContinuation { done in
            line.async { [self] in
                guard !closed, first.isValid, let last, writer.status == .writing else { return done.resume(returning: false) }
                closed = true
                let end = max(now, last.presentationTimeStamp + CMTime(value: 1, timescale: 30))
                let hold = end - CMTime(value: 1, timescale: 30)
                if hold > last.presentationTimeStamp, video.isReadyForMoreMediaData,
                   let copy = try? CMSampleBuffer(copying: last, withNewTiming: [CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30), presentationTimeStamp: hold, decodeTimeStamp: .invalid)]) { video.append(copy) }
                writer.endSession(atSourceTime: end)
                video.markAsFinished(); audio?.markAsFinished()
                writer.finishWriting { [self] in done.resume(returning: writer.status == .completed) }
            }
        }
    }

    /// Throws away what was recorded.
    func drop() {
        line.async { [self] in
            if closed { return }
            closed = true
            writer.cancelWriting()
        }
    }
}
