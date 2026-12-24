import SwiftUI

/// The pages of Settings. Set `SettingsPage.current` to show one; after `model.open(settings:)`, never before it.
enum SettingsPage: String, CaseIterable, Identifiable {
    case general = "General", ai = "AI & apps", appearance = "Appearance", voice = "Voice",
         memory = "Memory", permissions = "Permissions", privacy = "Privacy & history", updates = "Updates"

    var id: Self { self }
    var name: String { rawValue }
    /// In the slim list, where the whole name doesn't fit.
    var shortName: String { self == .privacy ? "Privacy" : name }

    @MainActor static var current: SettingsPage {
        get { Shown.shared.page }
        set { Shown.shared.page = newValue }
    }

    /// Remembered for as long as the app runs.
    @MainActor @Observable fileprivate final class Shown {
        static let shared = Shown()
        var page = SettingsPage.general
    }

    var icon: Glyph.Kind {
        switch self {
        case .general: .gear
        case .ai: .sparkle
        case .appearance: .sun
        case .voice: .microphone
        case .memory: .pin
        case .permissions: .shield
        case .privacy: .key
        case .updates: .download
        }
    }

    /// A thin line is drawn between the groups.
    static let groups: [[SettingsPage]] = [[.general, .ai], [.appearance, .voice, .memory], [.permissions, .privacy], [.updates]]
}

/// The list of pages on the left of Settings.
struct SettingsList: View {
    let width: CGFloat
    private var updater = Updater.shared
    @State private var hovered: SettingsPage?

    init(width: CGFloat) { self.width = width }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Settings").font(Theme.font(17, .bold)).padding(.leading, 10).frame(height: 40)
                .accessibilityAddTraits(.isHeader)
                .allowsHitTesting(false)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(SettingsPage.groups.indices, id: \.self) { i in
                        if i > 0 { Theme.line.frame(height: 1).padding(.horizontal, 10).padding(.vertical, 6) }
                        ForEach(SettingsPage.groups[i]) { item($0) }
                    }
                }
                .padding(.vertical, 4)
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(.horizontal, 8)
        .frame(width: width)
        .animation(.tone, value: hovered)
    }

    private func item(_ page: SettingsPage) -> some View {
        let on = SettingsPage.current == page, lit = on || hovered == page
        let news = page == .updates && updater.available != nil
        return Button { SettingsPage.current = page } label: {
            HStack(spacing: 10) {
                Icon(page.icon, size: 16).foregroundStyle(lit ? Theme.glow : Theme.soft)
                Text(page.shortName).font(Theme.font(13)).foregroundStyle(lit ? Theme.ink : Theme.quiet).lineLimit(1)
                Spacer(minLength: 0)
                if news { Circle().fill(Theme.accent).frame(width: 7, height: 7) }
            }
            .padding(.horizontal, 10).frame(height: 34)
            .background(on ? Theme.tint : (hovered == page ? Theme.tint.opacity(0.55) : .clear),
                        in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(Squish(scale: 0.98)).inkFocus(4)
        .onHover { inside in
            if inside { hovered = page } else if hovered == page { hovered = nil }
        }
        .accessibilityLabel(news ? "\(page.name), an update is ready" : page.name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// On General: the main state of the other pages, each a way there.
struct SettingsSummary: View {
    @AppStorage("connection") private var connection = "api"
    @AppStorage("provider") private var providerName = Provider.claude.rawValue
    @AppStorage("cliTool") private var cliTool = "claude"
    private var shelf = Connected.shared
    private var speaker = Speaker.shared
    private var voice = Voice.shared
    private var permissions = Permissions.shared
    private var updater = Updater.shared
    @State private var hovered: SettingsPage?

    var body: some View {
        VStack(spacing: 0) {
            row(.ai, ai)
            rule
            row(.voice, [speaker.on && speaker.works ? "Reads answers aloud" : "Answers stay silent",
                         voice.wakeWord ? "listens for “Bubble”" : nil].compactMap { $0 }.joined(separator: ", "))
            rule
            row(.permissions, allowed, warn: !(permissions.control && permissions.screen))
            rule
            row(.updates, updater.available.map { "Version \($0) is ready" } ?? "Version \(updater.current)")
        }
        .padding(6).frame(maxWidth: .infinity)
        .background { CardFace() }
        .animation(.tone, value: hovered)
        .task { await permissions.watch() }
    }

    private var ai: String {
        _ = shelf.saved  // Redraws when a key is added or removed.
        if connection == "apple" { return AppleBrain.problem ?? "Apple's AI on this Mac: free, no limits" }
        if connection == "cli" {
            return Engine.problem ?? "\(CloudAgent.find(cliTool)?.name ?? "A CLI"), through its CLI"
        }
        let p = Provider(rawValue: providerName) ?? .claude
        guard p.isConnected else { return "Not connected" }
        return p.model.isEmpty ? "\(p.rawValue): pick a model" : "\(p.rawValue) · \(p.model)"
    }

    private var allowed: String {
        switch (permissions.control, permissions.screen) {
        case (true, true): "Bubble can control your Mac and see the screen"
        case (false, true): "Control your Mac is not allowed yet"
        case (true, false): "See your screen is not allowed yet"
        case (false, false): "Bubble isn't allowed to help yet"
        }
    }

    private var rule: some View { Theme.line.frame(height: 1).padding(.horizontal, 10) }

    private func row(_ page: SettingsPage, _ detail: String, warn: Bool = false) -> some View {
        Button { SettingsPage.current = page } label: {
            HStack(spacing: 12) {
                Icon(warn ? .warning : page.icon, size: 16).foregroundStyle(warn ? Theme.glow : Theme.ink)
                    .frame(width: 32, height: 32)
                    .background(Theme.tint, in: RoundedRectangle(cornerRadius: 4))
                VStack(alignment: .leading, spacing: 2) {
                    Text(page.name)
                    Text(detail).font(Theme.font(12)).foregroundStyle(Theme.soft).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Icon(.chevron, size: 12).foregroundStyle(Theme.soft)
            }
            .padding(10)
            .background(hovered == page ? Theme.tint.opacity(0.55) : .clear, in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(Squish(scale: 0.99)).inkFocus(4)
        .onHover { inside in
            if inside { hovered = page } else if hovered == page { hovered = nil }
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens \(page.name)")
    }
}

/// The Updates page: the version, the button, and what's new.
struct UpdatesPage: View {
    private var updater = Updater.shared
    @State private var checking = false
    @State private var checked = false

    var body: some View {
        let new = updater.available
        VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Bubble \(updater.current)")
                    Text(status).font(Theme.font(12))
                        .foregroundStyle(failure == nil ? Theme.soft : Theme.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if new != nil {
                    Button(installing ? "Restarting…" : failure == nil ? "Restart to update" : "Restart") { updater.install() }
                        .buttonStyle(KeyButton(kind: .main)).inkFocus(4).disabled(installing).fixedSize()
                } else {
                    Button(checking ? "Checking…" : "Check for updates") { check() }
                        .buttonStyle(KeyButton()).inkFocus(4).disabled(checking).fixedSize()
                }
            }
            .padding(20)
            .background { CardFace() }

            if let new, !updater.offeredNotes.isEmpty { list("What's new in Bubble \(new)", updater.offeredNotes) }
            list("What's new in Bubble \(updater.current)", WhatsNew.notes)
        }
        .onAppear { updater.check() }
    }

    private var installing: Bool { updater.phase == .installing }
    private var failure: String? { if case .failed(let text) = updater.phase { text } else { nil } }

    private var status: String {
        if let failure { return failure }
        if installing { return "Bubble will reopen in a few seconds." }
        if let new = updater.available { return "Version \(new) is ready." }
        return checked ? "You're up to date." : "Nothing installs until you press the button."
    }

    private func check() {
        checking = true
        Task {
            // Long enough to be seen: the look itself takes no time.
            try? await Task.sleep(for: .milliseconds(400))
            updater.check()
            checking = false
            checked = true
        }
    }

    private func list(_ title: String, _ notes: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(Theme.font(15, .bold)).accessibilityAddTraits(.isHeader)
            NotesList(notes: notes)
                .padding(20).frame(maxWidth: .infinity, alignment: .leading)
                .background { CardFace() }
        }
    }
}

/// The lines of "What's new".
struct NotesList: View {
    let notes: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(notes.isEmpty ? ["Improvements and fixes."] : notes, id: \.self) { note in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("•").foregroundStyle(Theme.soft).accessibilityHidden(true)
                    Text(note).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(Theme.font(14))
    }
}

/// "What's new", over the whole window, from the update card's "See new changes".
struct WhatsNewOverlay: View {
    private var updater = Updater.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if updater.showingNotes, let new = updater.available {
                Color.black.opacity(0.4).contentShape(Rectangle())
                    .onTapGesture { close() }
                    .transition(.opacity)
                    .accessibilityHidden(true)
                card(new)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97)))
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.14) : .pop, value: updater.showingNotes)
        .onDisappear { updater.showingNotes = false }
    }

    private func card(_ new: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text("What's new in Bubble \(new)").font(Theme.font(17, .bold)).accessibilityAddTraits(.isHeader)
                Text("Ready to install").font(Theme.font(12)).foregroundStyle(Theme.soft)
            }
            ScrollView { NotesList(notes: updater.offeredNotes).frame(maxWidth: .infinity, alignment: .leading) }
                .scrollIndicators(.never)
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 220)
                .fixedSize(horizontal: false, vertical: updater.offeredNotes.count < 7)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Later") { close() }
                    .buttonStyle(KeyButton()).inkFocus(4).keyboardShortcut(.cancelAction)
                Button("Restart to update") { close(); updater.install() }
                    .buttonStyle(KeyButton(kind: .main)).inkFocus(4)
            }
        }
        .foregroundStyle(Theme.ink)
        .padding(20)
        .frame(maxWidth: 460)
        .background { RoundedRectangle(cornerRadius: 6).fill(Theme.card).strokeBorder(Theme.edge, lineWidth: 1) }
        .padding(24)
        .accessibilityAddTraits(.isModal)
    }

    private func close() { updater.showingNotes = false }
}
