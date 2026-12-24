import SwiftUI

/// The left side of the open window: new chat, search, chats by day, updates and Settings.
/// The empty top lets the mouse through, so it still moves the window.
struct SidebarView: View {
    private let model: BubbleModel
    private let store: ChatStore
    @Binding private var search: String
    @Binding private var menu: UUID?
    @Binding private var renaming: UUID?
    private let onNewChat: () -> Void
    private let onDelete: (Chat) -> Void

    /// Moves on at midnight, so Today and Yesterday stay true while the window is open.
    @State private var now = Date()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: BubbleModel, store: ChatStore, search: Binding<String>, menu: Binding<UUID?>, renaming: Binding<UUID?>,
         onNewChat: @escaping () -> Void, onDelete: @escaping (Chat) -> Void) {
        self.model = model
        self.store = store
        _search = search
        _menu = menu
        _renaming = renaming
        self.onNewChat = onNewChat
        self.onDelete = onDelete
    }

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var morph: Animation { reduceMotion ? .easeOut(duration: 0.15) : .morph }

    var body: some View {
        let chats = store.found(query)
        VStack(alignment: .leading, spacing: 0) {
            // The character is drawn by another view, centred at 32, 32.
            Text("Bubble").font(Theme.font(20, .bold))
                .padding(.leading, 42).frame(height: 64)
                .allowsHitTesting(false)
                .accessibilityAddTraits(.isHeader)

            HStack(spacing: 8) {
                SidebarSearch(text: $search) {
                    // Return opens the best match.
                    if let first = chats.first, !query.isEmpty { open(first.id) }
                }
                SidebarNewChat {
                    withAnimation(morph) {
                        search = ""
                        onNewChat()
                    }
                }
            }

            list(chats)

            UpdateBox().padding(.top, 12).padding(.bottom, 12)
            Theme.line.frame(height: 1).padding(.horizontal, -12).padding(.bottom, 10)
            SidebarItem(title: "Settings", icon: .settings, selected: model.showSettings) {
                model.showSettings.toggle()
            }
            .equatable()
        }
        .padding(.horizontal, 12).padding(.bottom, 12)
        .frame(maxHeight: .infinity)
        .foregroundStyle(Theme.ink)
        // Must not take the mouse, or the top of the sidebar couldn't move the window.
        .background { Theme.side.allowsHitTesting(false) }
        .overlay(alignment: .trailing) { Theme.line.frame(width: 1).allowsHitTesting(false) }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
            now = Date()
        }
    }

    private func list(_ chats: [Chat]) -> some View {
        ScrollViewReader { scroller in
            ScrollView {
                // Everything at once moves best, but with very many chats the window would take seconds to open.
                SidebarStack(lazy: chats.count > 150) {
                    let groups = SidebarDay.groups(chats, now: now)
                    ForEach(groups) { group in
                        Text(group.day.rawValue).font(Theme.font(11, .bold)).tracking(0.9).textCase(.uppercase)
                            .foregroundStyle(Theme.soft)
                            .padding(.leading, 12).padding(.top, group.id == groups.first?.id ? 4 : 18)
                            .padding(.bottom, 6)
                            .accessibilityAddTraits(.isHeader)
                            .transition(.opacity)
                        ForEach(group.chats) { row($0) }
                    }
                    if chats.isEmpty { noResults }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // Only a new row moves; the others change places at once.
                .animation(nil, value: chats.map(\.id))
            }
            .contentMargins(.vertical, 12, for: .scrollContent)
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
            // Rows fade out at the edges instead of being cut. At rest nothing sits in the faded part.
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 12)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 12)
                }
            }
            .onChange(of: store.selectedID) { _, id in
                guard let id else { return }
                scroller.scrollTo(id)
            }
        }
    }

    private var noResults: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("No chats found").font(Theme.font(14))
            Text("Nothing matches “\(query)”.").font(Theme.font(12)).foregroundStyle(Theme.soft)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12).padding(.top, 8)
        .accessibilityElement(children: .combine)
        .transition(.opacity)
    }

    @ViewBuilder private func row(_ chat: Chat) -> some View {
        if renaming == chat.id {
            RenameField(title: chat.title) { new in
                if let new { store.rename(chat.id, new) }
                if renaming == chat.id { renaming = nil }
            }
            .id(chat.id)
        } else { item(chat) }
    }

    private func item(_ chat: Chat) -> some View {
        let id = chat.id
        let line = chat.title.split(whereSeparator: \.isNewline).joined(separator: " ")
        return SidebarItem(title: line.isEmpty ? "New chat" : line, icon: nil,
                           selected: !model.showSettings && store.selectedID == id,
                           delete: {
                               if let chat = store.chats.first(where: { $0.id == id }) { onDelete(chat) }
                           },
                           menuOpen: menu == id,
                           more: { withAnimation(reduceMotion ? nil : .pop) { menu = menu == id ? nil : id } }) {
            store.selectedID = id
            model.showSettings = false
        }
        .equatable()
        .anchorPreference(key: ChatMenuSpot.self, value: .bounds) { menu == id ? $0 : nil }
        .id(id)
        .transition(.asymmetric(insertion: (reduceMotion ? AnyTransition.opacity : .offset(x: -8).combined(with: .opacity)).animation(.enter),
                                removal: .identity))
    }

    private func open(_ id: UUID) {
        withAnimation(morph) {
            store.selectedID = id
            model.showSettings = false
        }
    }
}

private struct SidebarStack<Content: View>: View {
    var lazy: Bool
    @ViewBuilder var content: Content

    var body: some View {
        if lazy { LazyVStack(alignment: .leading, spacing: 2) { content } }
        else { VStack(alignment: .leading, spacing: 2) { content } }
    }
}

/// When a chat was last used.
private enum SidebarDay: String {
    case pinned = "Pinned", today = "Today", yesterday = "Yesterday", earlier = "Earlier"

    struct Group: Identifiable {
        var day: SidebarDay
        var chats: [Chat]
        var id: SidebarDay { day }
    }

    /// Keeps the order the chats came in. Days without chats are left out.
    static func groups(_ chats: [Chat], now: Date) -> [Group] {
        let today = Calendar.current.startOfDay(for: now)
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: today) ?? today
        let byDay = Dictionary(grouping: chats) { chat -> SidebarDay in
            chat.isPinned ? .pinned : chat.updated >= today ? .today : (chat.updated >= yesterday ? .yesterday : .earlier)
        }
        return [.pinned, .today, .yesterday, .earlier].compactMap { day in byDay[day].map { Group(day: day, chats: $0) } }
    }
}

/// One line of the sidebar. Icons are centred under the character, at 32 from the window's edge.
/// Equatable, so a reply being written doesn't redraw every row for each new word.
private struct SidebarItem: View, Equatable {
    var title: String
    var icon: Glyph.Kind?
    var selected: Bool
    /// Nil for rows that can't be deleted.
    var delete: (() -> Void)?
    var menuOpen = false
    /// The three dots.
    var more: (() -> Void)?
    var action: () -> Void

    @State private var hover = false
    @State private var binHover = false
    @FocusState private var focused: Bool
    @State private var dotsHover = false
    @FocusState private var binFocused: Bool
    @FocusState private var dotsFocused: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.title == b.title && a.icon == b.icon && a.selected == b.selected && a.menuOpen == b.menuOpen
            && (a.delete == nil) == (b.delete == nil)
    }

    private var showsBin: Bool { delete != nil && enabled && (hover || focused || binFocused || dotsFocused || menuOpen) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4)
        Button { withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .morph, action) } label: {
            HStack(spacing: 12) {
                if let icon {
                    Icon(icon, size: 16).frame(width: 20)
                        .foregroundStyle(selected || hover ? Theme.glow : Theme.soft)
                }
                Text(title).font(Theme.font(14)).lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // The end of a long title fades under the dots and the bin, so the words never reflow.
                    .mask {
                        HStack(spacing: 0) {
                            Color.black
                            LinearGradient(colors: [.black, .black.opacity(showsBin ? 0 : 1)],
                                           startPoint: .leading, endPoint: .trailing).frame(width: 16)
                            Color.black.opacity(showsBin ? 0 : 1).frame(width: delete == nil ? 20 : 48)
                        }
                    }
            }
            .padding(.leading, icon == nil ? 12 : 10).padding(.trailing, 12).frame(height: 38)
            .background {
                ZStack {
                    shape.fill(Theme.ink).opacity(hover && enabled && !selected ? 0.05 : 0)
                    shape.fill(Theme.tint).strokeBorder(Theme.edge, lineWidth: 1).opacity(selected ? 1 : 0)
                }
                // Rows are used all the time, so they answer at once, without a fade.
                .transaction { $0.animation = nil }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(Squish(scale: 1))
        .focused($focused).focusEffectDisabled()
        .overlay { shape.strokeBorder(Theme.ink, lineWidth: 1.5).opacity(focused ? 1 : 0).allowsHitTesting(false) }
        .onKeyPress(.delete) {
            guard let delete else { return .ignored }
            delete()
            return .handled
        }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityActions {
            if let more { Button("More options", action: more) }
            if let delete { Button("Delete chat", action: delete) }
        }
        .overlay(alignment: .trailing) {
            if showsBin, let delete {
                HStack(spacing: 2) {
                    if let more { dots(more) }
                    bin(delete)
                }
                .padding(.trailing, 4)
            }
        }
        .onHover { hover = $0 }
    }

    private func dots(_ more: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: 4)
        return Button(action: more) {
            Icon(.dots, size: 14)
                .foregroundStyle(dotsHover || dotsFocused || menuOpen ? Theme.ink : Theme.soft)
                .frame(width: 26, height: 26)
                .background { shape.fill(Theme.ink).opacity(dotsHover || menuOpen ? 0.08 : 0) }
                .overlay { shape.strokeBorder(Theme.ink, lineWidth: 1.5).opacity(dotsFocused ? 1 : 0) }
                .contentShape(Rectangle())
        }
        .buttonStyle(Squish())
        .focused($dotsFocused).focusEffectDisabled()
        .onHover { dotsHover = $0 }
        .onDisappear { dotsHover = false }
        .animation(.tone, value: dotsHover)
        .help("More options").accessibilityLabel("More options for \(title)")
    }

    private func bin(_ delete: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: 4)
        return Button(action: delete) {
            Icon(.bin, size: 14)
                .foregroundStyle(binHover || binFocused ? Theme.red : Theme.soft)
                .frame(width: 26, height: 26)
                .background { shape.fill(Theme.ink).opacity(binHover ? 0.08 : 0) }
                .overlay { shape.strokeBorder(Theme.ink, lineWidth: 1.5).opacity(binFocused ? 1 : 0) }
                .contentShape(Rectangle())
        }
        .buttonStyle(Squish())
        .focused($binFocused).focusEffectDisabled()
        .onHover { binHover = $0 }
        .onDisappear { binHover = false }
        .animation(.tone, value: binHover)
        .help("Delete chat").accessibilityLabel("Delete chat \(title)")
    }
}

/// Where the row with the open menu is.
struct ChatMenuSpot: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

/// What the three dots of a chat offer. Drawn in the window, under its row, or above it near the bottom.
struct ChatMenu: View {
    var chat: Chat
    var row: CGRect
    var space: CGSize
    var close: () -> Void
    var pin: () -> Void
    var rename: () -> Void
    @State private var copied = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let size = CGSize(width: 168, height: 3 * 34 + 8)

    var body: some View {
        let below = row.maxY + 4 + Self.size.height < space.height - 12
        let y = below ? row.maxY + 4 : row.minY - 4 - Self.size.height
        ZStack(alignment: .topLeading) {
            Color.clear.contentShape(Rectangle()).onTapGesture(perform: close).accessibilityHidden(true)
            VStack(spacing: 0) {
                ChatMenuLine(title: chat.isPinned ? "Unpin" : "Pin", icon: .pin, action: pin)
                ChatMenuLine(title: "Rename", icon: .pencil, action: rename)
                ChatMenuLine(title: copied ? "Copied" : "Copy chat", icon: copied ? .check : .copy, action: copy)
                    .disabled(chat.messages.isEmpty)
            }
            .padding(4).frame(width: Self.size.width, height: Self.size.height)
            .background { CardFace() }
            .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
            .offset(x: max(12, row.maxX - Self.size.width), y: max(12, y))
            .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
        }
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: below ? -4 : 4)).animation(.pop))
    }

    private func copy() {
        guard !copied else { return }
        NSPasteboard.general.clearContents()
        copied = NSPasteboard.general.setString(chat.plainText, forType: .string)
        Task {
            try? await Task.sleep(for: .seconds(0.7))
            close()
        }
    }
}

private struct ChatMenuLine: View {
    var title: String
    var icon: Glyph.Kind
    var action: () -> Void
    @State private var hover = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Icon(icon, size: 14).frame(width: 18).foregroundStyle(hover && enabled ? Theme.glow : Theme.soft)
                Text(title).font(Theme.font(13))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).frame(height: 34)
            .opacity(enabled ? 1 : 0.45)
            .background { RoundedRectangle(cornerRadius: 4).fill(Theme.ink).opacity(hover && enabled ? 0.06 : 0) }
            .contentShape(Rectangle())
        }
        .buttonStyle(Squish(scale: 0.98))
        .inkFocus(4)
        .onHover { hover = $0 }
    }
}

/// The row of a chat while its name is being changed. Return or a click elsewhere keeps the new name; Escape doesn't.
private struct RenameField: View {
    var title: String
    var done: (String?) -> Void
    @State private var text = ""
    @State private var ended = false
    @FocusState private var focused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4)
        TextField("Chat name", text: $text)
            .textFieldStyle(.plain).font(Theme.font(14)).lineLimit(1)
            .focused($focused)
            .onSubmit(keep)
            .padding(.horizontal, 12).frame(height: 38)
            .background(Theme.paper, in: shape)
            .overlay { shape.strokeBorder(Theme.glow.opacity(0.7), lineWidth: 1).allowsHitTesting(false) }
            .accessibilityLabel("New name for the chat")
            .onAppear {
                text = title.split(whereSeparator: \.isNewline).joined(separator: " ")
                // The field must be in the window before it can take the keyboard.
                DispatchQueue.main.async { focused = true }
            }
            .onChange(of: focused) { was, now in if was, !now { keep() } }
    }

    private func keep() {
        guard !ended else { return }
        ended = true
        done(text)
    }
}

/// The one solid button in the sidebar.
private struct SidebarNewChat: View {
    var action: () -> Void
    @State private var hover = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4)
        Button(action: action) {
            Icon(.plus, size: 15)
            .foregroundStyle(Theme.onAccent)
            .frame(width: 38, height: 38)
            .background {
                shape.fill(Theme.accent)
                shape.fill(Theme.onAccent).opacity(hover && enabled ? 0.14 : 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(Squish(scale: 0.97))
        .inkFocus(4)
        .onHover { hover = $0 }
        .animation(.tone, value: hover)
        .help("New chat").accessibilityLabel("New chat")
    }
}

private struct SidebarSearch: View {
    @Binding var text: String
    var submit: () -> Void
    @State private var hover = false
    @State private var clearHover = false
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4)
        HStack(spacing: 12) {
            SidebarLens()
                .stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .frame(width: 15, height: 15).frame(width: 20)
                .foregroundStyle(focused ? Theme.ink : Theme.soft)
                .accessibilityHidden(true)
            TextField("Search chats", text: $text, prompt: Text("Search").foregroundStyle(Theme.soft))
                .textFieldStyle(.plain).font(Theme.font(14)).lineLimit(1)
                .focused($focused)
                .onSubmit(submit)
                // The field sets its text a point higher than a label does.
                .offset(y: 1)
                .accessibilityLabel("Search chats")
        }
        .padding(.leading, 10).padding(.trailing, text.isEmpty ? 12 : 34).frame(height: 38)
        .background { shape.fill(hover && enabled && !focused ? Theme.tint : Theme.raised) }
        .overlay { shape.strokeBorder(Theme.glow.opacity(0.7), lineWidth: 1).opacity(focused ? 1 : 0).allowsHitTesting(false) }
        .contentShape(Rectangle())
        .pointerStyle(.horizontalText)
        .onTapGesture { focused = true }
        .overlay(alignment: .trailing) {
            if !text.isEmpty { clear }
        }
        .onHover { hover = $0 }
        .animation(.tone, value: hover)
        .animation(.tone, value: focused)
        .animation(reduceMotion ? .easeOut(duration: 0.14) : .pop, value: text.isEmpty)
    }

    private var clear: some View {
        Button {
            text = ""
            focused = true
        } label: {
            Icon(.close, size: 10)
                .foregroundStyle(clearHover ? Theme.ink : Theme.soft)
                .frame(width: 26, height: 26)
                .background { RoundedRectangle(cornerRadius: 4).fill(Theme.ink).opacity(clearHover ? 0.08 : 0) }
                .contentShape(Rectangle())
        }
        .buttonStyle(Squish())
        .inkFocus(4)
        .pointerStyle(.default)
        .onHover { clearHover = $0 }
        .onDisappear { clearHover = false }
        .animation(.tone, value: clearHover)
        .padding(.trailing, 5)
        .help("Clear search").accessibilityLabel("Clear search")
        .transition(reduceMotion ? .opacity : .scale(scale: 0.9).combined(with: .opacity))
    }
}

/// A looking glass with the same round, slightly uneven line as the other icons.
private struct SidebarLens: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let u = r.width / 24
        p.addEllipse(in: CGRect(x: r.minX + 2.5 * u, y: r.minY + 2.5 * u, width: 15.5 * u, height: 15 * u))
        p.move(to: CGPoint(x: r.minX + 16 * u, y: r.minY + 15.5 * u))
        p.addQuadCurve(to: CGPoint(x: r.minX + 21.5 * u, y: r.minY + 21.5 * u),
                       control: CGPoint(x: r.minX + 19 * u, y: r.minY + 18 * u))
        return p
    }
}
