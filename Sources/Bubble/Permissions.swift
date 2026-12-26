import SwiftUI
import ScreenCaptureKit

/// The two things macOS has to allow: controlling the Mac and seeing the screen.
/// Nothing here asks for anything until the user presses Allow.
@MainActor @Observable
final class Permissions {
    static let shared = Permissions()

    enum Kind: String, CaseIterable { case control, screen }

    private(set) var control = false
    private(set) var screen = false
    /// Screen recording is switched on, but this running copy of Bubble can't use it until it reopens.
    private(set) var needsReopen = false
    /// What has been asked before. macOS may not show its own question a second time.
    private(set) var asked = Set(Kind.allCases.filter { UserDefaults.standard.bool(forKey: "asked.\($0.rawValue)") })

    /// What was asked by this very version, and what has ever been allowed.
    private var askedNow = Set(Kind.allCases.filter {
        UserDefaults.standard.string(forKey: "askedIn.\($0.rawValue)") == Updater.shared.current
    })
    private var had = Set(Kind.allCases.filter { UserDefaults.standard.bool(forKey: "had.\($0.rawValue)") })

    private init() { refresh() }

    func allowed(_ kind: Kind) -> Bool { kind == .control ? control : screen }

    /// Looks every 2 seconds for as long as the calling view's task lives, so only while it is on screen.
    func watch() async {
        while !Task.isCancelled {
            refresh()
            try? await Task.sleep(for: .seconds(2))
        }
    }

    func refresh() {
        let control = MacHands.hasPermission
        let screen = CGPreflightScreenCaptureAccess()
        let reopen = !screen && asked.contains(.screen) && Self.seesWindowNames()
        // Only write real changes, so nothing redraws while nothing happens.
        if control != self.control { self.control = control }
        if screen != self.screen { self.screen = screen }
        if reopen != needsReopen { needsReopen = reopen }
        for kind in Kind.allCases where allowed(kind) && !had.contains(kind) {
            had.insert(kind)
            UserDefaults.standard.set(true, forKey: "had.\(kind.rawValue)")
        }
    }

    /// It was allowed before, or asked for by an older version, but macOS doesn't accept this build.
    /// Someone who has only just pressed Allow is not stale: clearing the entry again would undo their switch.
    func stale(_ kind: Kind) -> Bool {
        !allowed(kind) && !(kind == .screen && needsReopen)
            && (had.contains(kind) || asked.contains(kind) && !askedNow.contains(kind))
    }

    /// Only ever removes Bubble's own entry; it can't allow anything.
    private static func forgetOld(_ kind: Kind) {
        guard let id = Bundle.main.bundleIdentifier else { return }
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        tool.arguments = ["reset", kind == .control ? "Accessibility" : "ScreenCapture", id]
        tool.standardOutput = FileHandle.nullDevice
        tool.standardError = FileHandle.nullDevice
        guard (try? tool.run()) != nil else { return }
        tool.waitUntilExit()
    }

    /// Call only from a button press.
    func allow(_ kind: Kind) {
        // The switch may have been turned on since the last look.
        refresh()
        guard !allowed(kind) else { return }
        let again = asked.contains(kind)
        if stale(kind) {
            // The switch in System Settings belongs to an older Bubble. Clear that entry, so macOS asks afresh.
            Self.forgetOld(kind)
            had.remove(kind)
            UserDefaults.standard.set(false, forKey: "had.\(kind.rawValue)")
        }
        asked.insert(kind)
        askedNow.insert(kind)
        UserDefaults.standard.set(Updater.shared.current, forKey: "askedIn.\(kind.rawValue)")
        UserDefaults.standard.set(true, forKey: "asked.\(kind.rawValue)")
        // Asking also puts Bubble in the list in System Settings.
        switch kind {
        case .control: MacHands.askPermission()
        case .screen:
            _ = CGRequestScreenCaptureAccess()
            // On some systems only a real request puts the app in the list. Nothing is captured:
            // this just asks which windows there are.
            Task { _ = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true); refresh() }
        }
        if again {
            let page = kind == .control ? "Privacy_Accessibility" : "Privacy_ScreenCapture"
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(page)") {
                NSWorkspace.shared.open(url)
            }
        }
        refresh()
    }

    /// Quits, then opens Bubble again once this copy is gone.
    func reopen() {
        let waiter = Process()
        waiter.executableURL = URL(fileURLWithPath: "/bin/sh")
        waiter.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; open \"$2\"", "sh",
                            "\(ProcessInfo.processInfo.processIdentifier)", Bundle.main.bundlePath]
        guard (try? waiter.run()) != nil else { return }
        NSApp.terminate(nil)
    }

    /// macOS hides other apps' window titles without screen recording. Reading the list never asks anything.
    private static func seesWindowNames() -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let me = Int(ProcessInfo.processInfo.processIdentifier)
        return windows.contains {
            $0[kCGWindowOwnerPID as String] as? Int != me && $0[kCGWindowLayer as String] as? Int == 0
                && ($0[kCGWindowName as String] as? String)?.isEmpty == false
        }
    }
}

/// The first-run screen, shown in the chat area.
struct PermissionsView: View {
    let onDone: () -> Void
    private var permissions = Permissions.shared

    init(onDone: @escaping () -> Void) { self.onDone = onDone }

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 16)
            VStack(spacing: 8) {
                Text("Let Bubble help").font(Theme.font(20, .bold)).accessibilityAddTraits(.isHeader)
                Text("Two switches in macOS. You can change them any time.")
                    .font(Theme.font(14)).foregroundStyle(Theme.soft)
            }
            .multilineTextAlignment(.center)
            PermissionRows()
                .padding(20)
                .background {
                    CardFace()
                }
                .padding(.top, 24)
            Text("Bubble only looks while it's working for you.")
                .font(Theme.font(12)).foregroundStyle(Theme.soft)
                .padding(.top, 12)
            HStack(spacing: 8) {
                Button(action: onDone) { Text("Not now").frame(minWidth: 88) }
                    .buttonStyle(KeyButton()).inkFocus(4)
                Button(action: onDone) { Text("Continue").frame(minWidth: 88) }
                    .buttonStyle(KeyButton(kind: .main)).inkFocus(4)
                    .disabled(!permissions.control)
            }
            .padding(.top, 24)
            Spacer(minLength: 16)
        }
        .foregroundStyle(Theme.ink)
        .frame(maxWidth: 500)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The same two rows on the first-run screen and in Settings.
struct PermissionRows: View {
    private var permissions = Permissions.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 16) {
            row(.control, "Control your Mac", "Lets Bubble click and type for you.")
            Theme.line.frame(height: 1).padding(.leading, 48)
            row(.screen, "See your screen", permissions.screen ? "Lets Bubble look when text isn't enough."
                : "Lets Bubble look when text isn't enough. Without it, Bubble can't read buttons that are only pictures.")
        }
        .animation(reduceMotion ? nil : .pop, value: permissions.control)
        .animation(reduceMotion ? nil : .pop, value: permissions.screen)
        .animation(reduceMotion ? nil : .pop, value: permissions.needsReopen)
        .task { await permissions.watch() }
    }

    private func row(_ kind: Permissions.Kind, _ title: String, _ detail: String) -> some View {
        let allowed = permissions.allowed(kind)
        let reopen = kind == .screen && permissions.needsReopen
        let old = permissions.stale(kind)
        let waiting = !allowed && !reopen && permissions.asked.contains(kind)
        let swap: AnyTransition = reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97, anchor: .trailing))
        return HStack(spacing: 12) {
            Group {
                if kind == .control {
                    PointerMark().fill(Theme.ink).frame(width: 14, height: 16)
                } else {
                    ScreenMark().stroke(Theme.ink, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                        .frame(width: 18, height: 15)
                }
            }
            .frame(width: 36, height: 36)
            .background(Theme.tint, in: RoundedRectangle(cornerRadius: 4))
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(Theme.font(14, .bold))
                Text(reopen ? "Switched on. Reopen Bubble so it takes effect."
                     : old ? "Not active for this version. Press Allow again, then switch Bubble on." : detail)
                    .font(Theme.font(12)).foregroundStyle(Theme.soft)
                if waiting && !old && kind == .screen {
                    Text("Not in the list? Press + there and pick Bubble in Applications. Already switched on? Quit Bubble and open it again.")
                        .font(Theme.font(12)).foregroundStyle(Theme.soft)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)

            if allowed {
                HStack(spacing: 6) {
                    Tick().stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        .frame(width: 12, height: 12)
                    Text("Allowed").font(Theme.font(12))
                }
                .foregroundStyle(Theme.soft).frame(height: 36)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(title): allowed")
                .transition(swap)
            } else if reopen {
                Button("Reopen Bubble") { permissions.reopen() }
                    .buttonStyle(KeyButton(kind: .main)).inkFocus(4)
                    .transition(swap)
            } else {
                Button(old ? "Allow again" : waiting ? "Open Settings" : "Allow") { permissions.allow(kind) }
                    .buttonStyle(KeyButton(kind: .main)).inkFocus(4)
                    .accessibilityLabel(waiting ? "Open System Settings for \(title)" : "Allow: \(title)")
                    .transition(swap)
            }
        }
    }
}

/// Bubble's own marks.
private struct Tick: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX + r.width * 0.08, y: r.minY + r.height * 0.55))
        p.addLine(to: CGPoint(x: r.minX + r.width * 0.38, y: r.minY + r.height * 0.83))
        p.addLine(to: CGPoint(x: r.minX + r.width * 0.93, y: r.minY + r.height * 0.2))
        return p
    }
}

private struct PointerMark: Shape {
    func path(in r: CGRect) -> Path {
        let points: [(CGFloat, CGFloat)] = [(0.08, 0), (0.95, 0.62), (0.56, 0.66), (0.76, 0.95), (0.56, 1),
                                            (0.37, 0.72), (0.08, 0.92)]
        var p = Path()
        p.addLines(points.map { CGPoint(x: r.minX + r.width * $0.0, y: r.minY + r.height * $0.1) })
        p.closeSubpath()
        return p
    }
}

private struct ScreenMark: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.addRoundedRect(in: CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height * 0.72),
                         cornerSize: CGSize(width: 3, height: 3))
        p.move(to: CGPoint(x: r.midX, y: r.minY + r.height * 0.72))
        p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
        p.move(to: CGPoint(x: r.minX + r.width * 0.28, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + r.width * 0.72, y: r.maxY))
        return p
    }
}
