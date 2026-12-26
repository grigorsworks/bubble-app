import SwiftUI

/// The open window: sidebar on the left, a chat or Settings on the right.
struct MainWindow: View {
    @Bindable var model: BubbleModel
    @Bindable var store: ChatStore
    @Bindable var assistant: Assistant
    @State private var search = ""
    @State private var dragStart: CGPoint?
    @State private var pendingDelete: Chat?
    /// The chat whose three dots are open, and the one whose name is being changed.
    @State private var menuChat: UUID?
    @State private var renaming: UUID?
    @State private var focusRequest = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var pop: Animation? { reduceMotion ? nil : .pop }

    var body: some View {
        Panes {
            SidebarView(model: model, store: store, search: $search, menu: $menuChat, renaming: $renaming,
                        onNewChat: {
                            withAnimation(pop) { store.newChat(); model.showSettings = false }
                            focusRequest += 1
                        },
                        onDelete: { chat in withAnimation(pop) { pendingDelete = chat } })
            ZStack {
                if model.showSettings {
                    // Starts below the header so it never scrolls under the close button or blocks window dragging.
                    VStack(spacing: 0) {
                        SettingsView(model: model).padding(.top, 44).frame(minHeight: 0, maxHeight: .infinity).clipped()
                        WaitingQuestion(assistant: assistant).padding(.bottom, assistant.confirm == nil ? 0 : 18).layoutPriority(1)
                    }
                        .transition(.page)
                } else {
                    ChatView(model: model, store: store, assistant: assistant, focusRequest: focusRequest)
                        .transition(.page)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay(alignment: .topTrailing) { CloseButton { model.close() }.padding(16) }
        .overlay { WhatsNewOverlay() }
        .foregroundStyle(Theme.ink)
        .tint(Theme.accent)
        .background(alignment: .top) {
            Color.clear.frame(height: 60).contentShape(Rectangle()).gesture(moveWindow)
        }
        .background { Theme.paper.allowsHitTesting(false) }
        .overlayPreferenceValue(ChatMenuSpot.self) { spot in
            GeometryReader { space in
                if let spot, let chat = store.chats.first(where: { $0.id == menuChat }) {
                    ChatMenu(chat: chat, row: space[spot], space: space.size, close: closeMenu,
                             pin: { store.pin(chat.id, !chat.isPinned); closeMenu() },
                             rename: { closeMenu(); renaming = chat.id })
                }
            }
        }
        // A system alert would attach to the full screen panel, outside the area that takes clicks,
        // so the question is drawn inside the window.
        .disabled(pendingDelete != nil)
        .accessibilityHidden(pendingDelete != nil)
        .overlay {
            if let chat = pendingDelete {
                DeleteQuestion(title: chat.title, onCancel: dismissDelete) {
                    if chat.id == store.selectedID { assistant.stop() }
                    store.delete(chat.id)
                    Drafts.shared.text[chat.id] = nil
                    dismissDelete()
                }
            }
        }
        // Not under another question, behind the news or on a locked or dark screen: then nobody can read it.
        .onChange(of: visibleQuestion, initial: true) { assistant.shows(visibleQuestion) }
        .onDisappear { assistant.shows(nil) }
        .onChange(of: wantsEscape, initial: true) {
            model.escapeHook = wantsEscape ? { escape() } : nil
        }
    }

    private var visibleQuestion: String? {
        ScreenSight.shared.lit && model.isOpen && pendingDelete == nil && !Updater.shared.showingNotes ? assistant.confirm?.id : nil
    }

    /// Escape answers questions with no, then stops the work, then clears the search, before it closes anything.
    private var wantsEscape: Bool {
        model.isOpen && (pendingDelete != nil || assistant.confirm != nil || assistant.busy || !search.isEmpty
                         || menuChat != nil || renaming != nil || Updater.shared.showingNotes)
    }

    private func escape() {
        if pendingDelete != nil { dismissDelete() }
        else if Updater.shared.showingNotes { Updater.shared.showingNotes = false }
        else if menuChat != nil { closeMenu() }
        else if renaming != nil { renaming = nil }
        else if assistant.confirm != nil { assistant.answer(false) }
        else if assistant.busy { assistant.stop() }
        else { search = "" }
    }

    private func closeMenu() { withAnimation(pop) { menuChat = nil } }

    private func dismissDelete() {
        withAnimation(pop) { pendingDelete = nil }
        focusRequest += 1
    }

    private var moveWindow: some Gesture {
        DragGesture(coordinateSpace: .global)
            .onChanged { g in
                let start = dragStart ?? model.openOrigin
                dragStart = start
                model.openOrigin = model.clampOpen(CGPoint(x: start.x + g.translation.width,
                                                           y: start.y + g.translation.height))
            }
            .onEnded { _ in dragStart = nil }
    }
}

/// The sidebar and the page. A narrow window takes a little from the sidebar first.
/// A layout of its own, so resizing never has to build the window's contents again.
private struct Panes: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: SizeRules.normalWindow)
    }

    func placeSubviews(in r: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let side = min(max(r.width - 600, 200), 240).rounded()
        subviews[0].place(at: r.origin, proposal: ProposedViewSize(width: side, height: r.height))
        subviews[1].place(at: CGPoint(x: r.minX + side, y: r.minY),
                          proposal: ProposedViewSize(width: r.width - side, height: r.height))
    }
}

private struct CloseButton: View {
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Icon(.close, size: 12)
                .foregroundStyle(hover ? Theme.ink : Theme.soft)
                .frame(width: 28, height: 28)
                .background(Theme.tint.opacity(hover ? 1 : 0), in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
        }
        .buttonStyle(SqueezeStyle())
        .onHover { hover = $0 }
        .animation(.tone, value: hover)
        .help("Shrink back to the bubble").accessibilityLabel("Close")
    }
}

extension AnyTransition {
    /// The old page is gone at once and the new one fades in, as in Wayzerr.
    static var page: AnyTransition { .asymmetric(insertion: .opacity.animation(.pop), removal: .identity) }
}

/// No look of its own, only the small squeeze every button in the window shares.
private struct SqueezeStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.92 : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(reduceMotion ? nil : .press(configuration.isPressed), value: configuration.isPressed)
    }
}

private struct DeleteQuestion: View {
    var title: String
    var onCancel: () -> Void
    var onDelete: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Color.black.opacity(0.45)
                .contentShape(Rectangle())
                .onTapGesture(perform: onCancel)
                .accessibilityHidden(true)
                .transition(.opacity.animation(.pop))
            VStack(alignment: .leading, spacing: 6) {
                Text("Delete this chat?").font(Theme.font(16, .bold))
                Text("“\(title.split(whereSeparator: \.isNewline).joined(separator: " "))” will be gone for good.")
                    .font(Theme.font(13)).foregroundStyle(Theme.soft).lineLimit(3)
                HStack(spacing: 8) {
                    // Return picks Keep it, the safe choice.
                    Button(action: onCancel) { Text("Keep it").frame(maxWidth: .infinity) }
                        .buttonStyle(KeyButton(kind: .main)).keyboardShortcut(.defaultAction)
                    Button(role: .destructive, action: onDelete) { Text("Delete").frame(maxWidth: .infinity) }
                        .buttonStyle(KeyButton(kind: .danger))
                }
                .padding(.top, 12)
            }
            .padding(20).frame(width: 300)
            .background { CardFace() }
            .shadow(color: .black.opacity(0.3), radius: 24, y: 10)
            .accessibilityAddTraits(.isModal)
            .transition(reduceMotion ? .opacity : .scale(scale: 0.97).combined(with: .offset(y: -4)).combined(with: .opacity).animation(.enter))
        }
    }
}

/// Unsent text for each chat. Kept outside the views so opening Settings or closing the window doesn't lose it.
@MainActor @Observable
final class Drafts {
    static let shared = Drafts()
    var text: [UUID: String] = [:]
}

struct ChatView: View {
    var model: BubbleModel
    var store: ChatStore
    var assistant: Assistant
    var focusRequest = 0
    @FocusState private var focused: Bool
    /// The permission screen is shown once, on the first opening; after that it lives in Settings.
    @AppStorage("askedPermissions") private var askedPermissions = false
    private var permissions = Permissions.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var pop: Animation? { reduceMotion ? nil : .pop }

    init(model: BubbleModel, store: ChatStore, assistant: Assistant, focusRequest: Int) {
        self.model = model
        self.store = store
        self.assistant = assistant
        self.focusRequest = focusRequest
    }

    private static let column: CGFloat = 820

    private var draft: Binding<String> {
        let id = store.selectedID
        return Binding(get: { id.flatMap { Drafts.shared.text[$0] } ?? "" },
                       set: { if let id { Drafts.shared.text[id] = $0 } })
    }

    var body: some View {
        let messages = store.selected?.messages ?? []
        VStack(spacing: 0) {
            Text(messages.isEmpty ? "" : store.selected?.title.split(whereSeparator: \.isNewline).joined(separator: " ") ?? "")
                .font(Theme.font(14, .bold)).foregroundStyle(Theme.ink).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading).frame(height: 60).padding(.leading, 24).padding(.trailing, 56)
                .overlay(alignment: .bottom) { Theme.line.frame(height: 1).opacity(messages.isEmpty ? 0 : 1) }
                .allowsHitTesting(false)
                .accessibilityAddTraits(.isHeader)

            ZStack {
                // Only ever in an empty chat, so it can't hide a conversation.
                if !askedPermissions, messages.isEmpty, !(permissions.control && permissions.screen) {
                    PermissionsView { withAnimation(pop) { askedPermissions = true } }
                        .transition(.opacity)
                } else if messages.isEmpty {
                    WelcomeView(connected: assistant.connected,
                                onPick: { draft.wrappedValue = $0; focused = true },
                                onConnect: openSettings)
                        .transition(.opacity)
                } else if let id = store.selectedID {
                    // In a wide window the words stay in a column that is easy to read, and still scroll from anywhere.
                    GeometryReader { space in
                        TranscriptView(chatID: id, messages: messages, thinking: assistant.thinking, asking: assistant.confirm?.id) { footer }
                            .contentMargins(.horizontal, max(0, (space.size.width - Self.column) / 2), for: .scrollContent)
                    }
                        .id(id)
                        .transition(.page)
                }
            }
            // A waiting question takes the room it needs from what is above it.
            .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity).clipped()

            WaitingQuestion(assistant: assistant).frame(maxWidth: Self.column).layoutPriority(1)
            // An empty chat has no footer to say it in.
            if messages.isEmpty { storeProblem.padding(.horizontal, 24).padding(.top, 8) }
            Composer(text: draft, busy: assistant.busy, focused: $focused, onSend: send, onStop: { assistant.stop() })
                .frame(maxWidth: Self.column - 48)
                .padding(.horizontal, 24).padding(.top, 6).padding(.bottom, 18)
        }
        // The panel only becomes key just after the window opens, so wait a moment before focusing.
        .task {
            try? await Task.sleep(for: .milliseconds(80))
            focused = true
        }
        .onChange(of: store.selectedID) { focused = true }
        // A turn later, so a composer that was disabled is ready to take focus again.
        .onChange(of: focusRequest) { Task { focused = true } }
    }

    @ViewBuilder private var footer: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !assistant.connected { problem(Engine.problem ?? "Connect an AI first, then I can answer.", settings: true) }
            else if let error = assistant.error { problem(error, settings: false) }
            storeProblem
        }
    }

    @ViewBuilder private var storeProblem: some View {
        if let error = store.saveError ?? store.loadProblem { problem(error, settings: false) }
    }

    private func problem(_ text: String, settings: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(text).font(Theme.font(13)).foregroundStyle(settings ? Theme.soft : Theme.red)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if settings { Button("Open Settings", action: openSettings).buttonStyle(KeyButton()) }
        }
    }

    private func openSettings() { SettingsPage.current = .ai; withAnimation(reduceMotion ? nil : .morph) { model.showSettings = true } }

    private func send() {
        let text = draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        askedPermissions = true
        draft.wrappedValue = ""
        withAnimation(pop) { assistant.send(text) }
        focused = true
    }
}

/// The question Bubble waits for, in one fixed place: above the message box of whatever chat is open, or under Settings.
/// So it is never on a page that isn't there, and never twice.
struct WaitingQuestion: View {
    var assistant: Assistant
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let request = assistant.confirm {
                ConfirmCard(request: request, stillWaits: assistant.stillWaits) { assistant.answer($0) }
                    .id(request.id)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24).padding(.vertical, 8)
                    .transition(reduceMotion ? .opacity : .offset(y: 10).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .pop, value: assistant.confirm)
    }
}

/// Whether the screen shows anything: not locked, not asleep and no screen saver. Made as Bubble starts, so that it knows of all of them.
@Observable @MainActor final class ScreenSight {
    static let shared = ScreenSight()
    /// What keeps it dark now. Waking up doesn't unlock it.
    private var dark: Set<String> = []
    var lit: Bool { dark.isEmpty }

    private init() {
        if Self.isLocked(CGSessionCopyCurrentDictionary() as? [String: Any]) { dark.insert("locked") }
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { dark.insert("asleep") }
        let wide: NotificationCenter = DistributedNotificationCenter.default()
        for (why, name, on, center) in [
            ("locked", "com.apple.screenIsLocked", false, wide), ("locked", "com.apple.screenIsUnlocked", true, wide),
            ("saver", "com.apple.screensaver.didstart", false, wide), ("saver", "com.apple.screensaver.didstop", true, wide),
            ("asleep", NSWorkspace.screensDidSleepNotification.rawValue, false, NSWorkspace.shared.notificationCenter), ("asleep", NSWorkspace.screensDidWakeNotification.rawValue, true, NSWorkspace.shared.notificationCenter),
        ] {
            center.addObserver(forName: .init(name), object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.take(why, lit: on) } }
        }
    }
    /// What macOS says about the session. It has this key only while the screen is locked.
    nonisolated static func isLocked(_ session: [String: Any]?) -> Bool { session?["CGSSessionScreenIsLocked"] as? Bool == true }
    func take(_ why: String, lit: Bool) { if lit { dark.remove(why) } else { dark.insert(why) } }
}
