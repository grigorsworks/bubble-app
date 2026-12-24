import SwiftUI

struct SettingsView: View {
    var model: BubbleModel
    @AppStorage("readInterval") private var readInterval = 1.0
    @AppStorage("allowPictures") private var allowPictures = true
    @AppStorage("ownMouse") private var ownMouse = false
    /// How often the screen was really read, when asked to read as fast as possible.
    @AppStorage("realReadInterval") private var realReadInterval = 0.0

    /// Pages fill the width up to here.
    private static let column: CGFloat = 820
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { space in
            // A slim list when the window is small, so the page keeps its room.
            let roomy = space.size.width >= 760
            HStack(spacing: 0) {
                SettingsList(width: roomy ? 216 : 152)
                // Reaches up to the top of the window, past the room left for the close button.
                Theme.line.frame(width: 1).padding(.top, -44).allowsHitTesting(false)
                page(SettingsPage.current, margin: roomy ? 32 : 16)
            }
        }
    }

    private func page(_ page: SettingsPage, margin: CGFloat) -> some View {
        // The title stays put, so nothing scrolls under the window's close button.
        VStack(spacing: 0) {
            Text(page.name).font(Theme.font(22, .bold))
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: Self.column, alignment: .leading)
                .padding(.horizontal, margin).frame(maxWidth: .infinity)
                .frame(height: 40)
                .allowsHitTesting(false)
            ScrollView {
                VStack(alignment: .leading, spacing: 24) { content(page) }
                    .font(Theme.font(14))
                    .frame(maxWidth: Self.column, alignment: .leading)
                    .padding(.horizontal, margin).padding(.top, 12).padding(.bottom, 28)
                    .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.never)
        }
        // A new page starts at its top.
        .id(page)
        .transition(.opacity)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: page)
    }

    @ViewBuilder private func content(_ page: SettingsPage) -> some View {
        switch page {
        case .general:
            SettingsSummary()
            group("How often should I look?") { screenCard }
            group("Shortcut") { shortcutCard }
            quitCard
        case .ai:
            AISettings()
        case .appearance:
            group("Size") { SizeCard(model: model) }
            group("Answers") { AnswerCard() }
        case .voice:
            group("Speech to text") { VoiceCard() }
            group("Talking back") { SpeakCard() }
        case .permissions:
            group("Permission to help") { permissionCard }
        case .memory:
            group("What Bubble remembers") { MemoryCard() }
        case .privacy:
            group("Keep out") { PrivacyCard() }
            group("What Bubble did") { HistoryCard() }
        case .updates:
            UpdatesPage()
        }
    }

    private func group<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(Theme.font(15, .bold))
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }

    @State private var allowAll = Allowed.all
    private var permissionCard: some View {
        card {
            PermissionRows()
            hint("Bubble only looks while it's working for you.")
            rule
            VStack(alignment: .leading, spacing: 4) {
                Toggle(isOn: Binding(get: { Control.shared.always }, set: { Control.shared.always = $0 })) {
                    Text("Always allow control")
                }
                .toggleStyle(FaceToggle())
                hint("Bubble clicks, types and drags without asking first. It still asks before it sends or deletes something, and paying always asks.")
                    .padding(.trailing, 64)
            }
            rule
            VStack(alignment: .leading, spacing: 4) {
                Toggle(isOn: Binding(get: { allowAll }, set: { allowAll = $0; Allowed.all = $0; if $0 { Control.shared.always = true } })) {
                    Text("Allow everything without asking")
                }
                .toggleStyle(FaceToggle())
                hint("Bubble also sends, deletes and closes without asking. Paying still asks every time. A page or message it reads could trick it into doing that, so leave this off unless you watch it work. It still asks before it runs programs or shortcuts, remembers something or looks at what you keep private, and it never types passwords or card numbers. Switching this off also makes it ask again for everything you chose “Always allow” for.")
                    .padding(.trailing, 64)
            }
        }
    }

    private var quitCard: some View {
        card {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Quit Bubble")
                    hint("Open it again from Spotlight or Applications.")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button("Quit") { NSApp.terminate(nil) }
                    .buttonStyle(KeyButton()).inkFocus(4)
                    .accessibilityLabel("Quit Bubble")
            }
        }
    }

    private var screenCard: some View {
        card {
            VStack(alignment: .leading, spacing: 8) {
                Text("Check the screen every")
                Chips(label: "Check the screen every",
                      options: [(0.01, "0.01 s"), (0.1, "0.1 s"), (0.5, "0.5 s"), (1.0, "1 s"), (2.0, "2 s"), (5.0, "5 s")],
                      selection: $readInterval)
                hint("Checking faster feels quicker, but does more work. It stops when you are not using Bubble.")
                if readInterval == 0.01 {
                    hint("Bubble reads as fast as the app allows. Big windows take longer." + (realReadInterval > 0
                        ? " Last real speed: about \(realReadInterval.formatted(.number.precision(.fractionLength(2)))) s." : ""))
                }
            }
            rule
            VStack(alignment: .leading, spacing: 4) {
                Toggle(isOn: $allowPictures) {
                    Text("Use a picture when text isn't enough").fixedSize(horizontal: false, vertical: true)
                }
                .toggleStyle(FaceToggle())
                hint("Bubble reads the screen as text first, because pictures use much more of your AI allowance.")
                    .padding(.trailing, 64)
            }
            rule
            VStack(alignment: .leading, spacing: 4) {
                Toggle(isOn: $ownMouse) {
                    Text("Bubble clicks without your mouse (experimental)").fixedSize(horizontal: false, vertical: true)
                }
                .toggleStyle(FaceToggle())
                hint("Your pointer stays yours while Bubble works in the app in front. Moving the mouse then no longer stops Bubble: say “stop” or press a key. Drawing, dragging, 3D games and some apps still need the real pointer.")
                    .padding(.trailing, 64)
            }
        }
    }

    private var shortcutCard: some View {
        card {
            HStack(spacing: 4) {
                Text("Show or hide the window")
                Spacer(minLength: 12)
                ForEach(["control", "option", "space"], id: \.self) { name in
                    Text(name).font(Theme.font(12))
                        .padding(.horizontal, 10).frame(height: 26)
                        .background(Theme.tint, in: RoundedRectangle(cornerRadius: 4))
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    /// Small quiet text that wraps instead of being cut off.
    private func hint(_ text: String) -> some View {
        Text(text).font(Theme.font(12)).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true)
    }

    private var rule: some View { Theme.line.frame(height: 1) }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 16, content: content)
            .padding(20).frame(maxWidth: .infinity, alignment: .leading)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .background {
                CardFace()
            }
    }
}
