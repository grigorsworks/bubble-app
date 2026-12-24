import SwiftUI
import AppKit
import Security

/// Offers a newer build from the project folder. Nothing is installed until the user presses Update.
@MainActor @Observable
final class Updater {
    static let shared = Updater()
    enum Phase: Equatable { case idle, installing, failed(String) }

    let current = Updater.version(of: Bundle.main.bundleURL) ?? "?"
    private(set) var available: String?
    private(set) var phase = Phase.idle
    /// What the offered build says is new; empty when it says nothing.
    private(set) var offeredNotes: [String] = []
    /// The version the user answered "Later" to: the card stays away until a newer one. Settings still offers it.
    private(set) var later = UserDefaults.standard.string(forKey: "updateLater")
    /// "See new changes" is open.
    var showingNotes = false

    func putOff() {
        later = available
        UserDefaults.standard.set(later, forKey: "updateLater")
    }

    /// Written into the app by build.sh: where finished builds are placed.
    private var source: URL? {
        (Bundle.main.object(forInfoDictionaryKey: "BubbleUpdateSource") as? String).map { URL(filePath: $0) }
    }

    func check() {
        guard phase != .installing else { return }
        let here = Bundle.main.bundleURL.standardizedFileURL
        guard let source, source.standardizedFileURL != here, let new = Self.version(of: source),
              new.compare(current, options: .numeric) == .orderedDescending else {
            if available != nil { withAnimation(.morph) { available = nil; phase = .idle } }
            return
        }
        if available != new {
            let notes = Self.info(source)?["BubbleNotes"] as? [String] ?? []
            withAnimation(.morph) { available = new; offeredNotes = notes; phase = .idle }
        }
    }

    func install() {
        guard let source, available != nil, phase != .installing else { return }
        withAnimation(.pop) { phase = .installing }
        let target = Bundle.main.bundleURL, current = current
        Task {
            do {
                try await Task.detached { try Self.replace(target, with: source, newerThan: current) }.value
                try relaunch(target)
            } catch {
                withAnimation(.pop) { phase = .failed("Update didn't work: \(error.localizedDescription)") }
            }
        }
    }

    // Read from disk each time: Bundle caches its Info.plist.
    private nonisolated static func info(_ app: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: app.appending(path: "Contents/Info.plist")) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    private nonisolated static func version(of app: URL) -> String? {
        guard let info = info(app), info["CFBundleIdentifier"] as? String == "local.bubble.app" else { return nil }
        return info["CFBundleShortVersionString"] as? String
    }

    private nonisolated static func replace(_ target: URL, with source: URL, newerThan current: String) throws {
        let fm = FileManager.default
        let folder = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
        defer { try? fm.removeItem(at: folder) }
        let copy = folder.appending(path: target.lastPathComponent)
        try fm.copyItem(at: source, to: copy)
        // Refuse a half-written or damaged build, or an older one put there since the offer; the working app stays as it is.
        var code: SecStaticCode?
        guard version(of: copy)?.compare(current, options: .numeric) == .orderedDescending,
              SecStaticCodeCreateWithPath(copy as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), nil) == errSecSuccess
        else { throw CocoaError(.fileReadCorruptFile) }
        _ = try fm.replaceItemAt(target, withItemAt: copy)
    }

    private func relaunch(_ app: URL) throws {
        // Wait for this copy to quit first, because a second copy closes itself.
        let p = Process()
        p.executableURL = URL(filePath: "/bin/sh")
        p.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.1; done; /usr/bin/open \"$2\"",
                       "sh", String(ProcessInfo.processInfo.processIdentifier), app.path(percentEncoded: false)]
        try p.run()
        NSApp.terminate(nil)
    }
}

/// Sits above Settings in the sidebar. It looks and behaves like the one in Wayzerr.
struct UpdateBox: View {
    private var updater = Updater.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let new = updater.available, updater.later != new || updater.phase == .installing {
                Card(new: new, phase: updater.phase, hasNotes: !updater.offeredNotes.isEmpty,
                     notes: { updater.showingNotes = true },
                     later: { withAnimation(.pop) { updater.putOff() } },
                     install: { updater.install() })
                    .transition(reduceMotion ? .opacity
                                : .offset(y: 10).combined(with: .scale(scale: 0.97)).combined(with: .opacity))
            } else {
                Text("Version \(updater.current)").font(Theme.font(11)).foregroundStyle(Theme.soft)
                    .lineLimit(1).padding(.horizontal, 12).padding(.vertical, 2)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // The model animates the change; Reduce Motion swaps it for a short fade.
        .transaction { if reduceMotion && $0.animation != nil { $0.animation = .easeOut(duration: 0.15) } }
        // Only looks while the window is open.
        .task {
            while !Task.isCancelled {
                updater.check()
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    /// The offer itself: ready, restarting or failed.
    struct Card: View {
        let new: String
        let phase: Updater.Phase
        let hasNotes: Bool
        let notes: () -> Void
        let later: () -> Void
        let install: () -> Void

        var body: some View {
            let installing = phase == .installing
            let why: String? = if case .failed(let text) = phase { text } else { nil }
            let shape = RoundedRectangle(cornerRadius: 6)

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Update ready").font(Theme.font(13, .bold)).foregroundStyle(Theme.ink)
                        Text("Version \(new)").font(Theme.font(12)).foregroundStyle(Theme.soft)
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    if !installing { CloseMark(action: later) }
                }
                if hasNotes {
                    Button(action: notes) {
                        Text("See new changes").font(Theme.font(12)).underline().foregroundStyle(Theme.link)
                            .frame(minHeight: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(Squish(scale: 0.97)).inkFocus(4)
                    .padding(.top, 4)
                }
                // Side by side where they fit, else one under the other.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        go(installing: installing, failed: why != nil)
                        if !installing { notNow.fixedSize() }
                    }
                    VStack(spacing: 6) {
                        go(installing: installing, failed: why != nil)
                        if !installing { notNow }
                    }
                }
                .padding(.top, 10)
                Text(why ?? (installing ? "Bubble will reopen in a few seconds."
                             : "Bubble restarts for a few seconds. Your chats stay."))
                    .font(Theme.font(12)).foregroundStyle(why == nil ? Theme.soft : Theme.red)
                    .lineLimit(4).fixedSize(horizontal: false, vertical: true)
                    .help(why ?? "")
                    .padding(.top, 8)
            }
            .padding(10)
            .background { shape.fill(Theme.card) }
            .overlay { shape.strokeBorder(Theme.line, lineWidth: 1).allowsHitTesting(false) }
        }

        private func go(installing: Bool, failed: Bool) -> some View {
            Button(installing ? "Restarting…" : failed ? "Restart" : "Restart to update", action: install)
                .buttonStyle(Action(main: true)).inkFocus(4).disabled(installing)
        }

        private var notNow: some View {
            Button("Later", action: later).buttonStyle(Action(main: false)).inkFocus(4)
        }
    }

    private struct CloseMark: View {
        let action: () -> Void
        @State private var hover = false

        var body: some View {
            Button(action: action) {
                Icon(.close, size: 12).foregroundStyle(hover ? Theme.ink : Theme.soft)
                    .frame(width: 24, height: 24)
                    .background(hover ? Theme.tint : .clear, in: RoundedRectangle(cornerRadius: 4))
                    .contentShape(Rectangle())
            }
            .buttonStyle(Squish()).inkFocus(4)
            .onHover { hover = $0 }
            .help("Later").accessibilityLabel("Later")
        }
    }

    /// The card's two buttons: the solid one takes the room, "Later" only has an edge.
    private struct Action: ButtonStyle {
        let main: Bool

        func makeBody(configuration: Configuration) -> some View {
            Face(main: main, configuration: configuration)
        }

        private struct Face: View {
            let main: Bool
            let configuration: Configuration
            @Environment(\.isEnabled) private var enabled
            @Environment(\.accessibilityReduceMotion) private var reduceMotion
            @State private var hover = false

            var body: some View {
                let down = configuration.isPressed
                let shape = RoundedRectangle(cornerRadius: 4)
                configuration.label
                    .font(Theme.font(12, .bold)).foregroundStyle(main ? Theme.onAccent : Theme.ink)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity).frame(height: 30)
                    .background {
                        if main {
                            shape.fill(Theme.accent)
                            shape.fill(Theme.onAccent).opacity(down ? 0.2 : hover && enabled ? 0.1 : 0)
                        } else {
                            shape.fill(Theme.tint).opacity(down || hover ? 1 : 0)
                            shape.strokeBorder(Theme.edge, lineWidth: 1)
                        }
                    }
                    .opacity(enabled ? 1 : 0.6)
                    .contentShape(shape)
                    .scaleEffect(down && !reduceMotion ? 0.97 : 1)
                    .onHover { hover = $0 }
                    .animation(reduceMotion ? nil : .press(down), value: down)
                    .animation(.tone, value: hover)
            }
        }
    }
}
