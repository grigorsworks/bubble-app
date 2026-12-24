import SwiftUI
import AppKit

/// The conversation. It stays at the newest words only while the reader is at the bottom.
/// `footer` comes after the last message and scrolls with it.
struct TranscriptView<Footer: View>: View {
    var chatID: UUID
    var messages: [Message]
    var thinking: Bool
    /// The question that waits for an answer, if there is one.
    var asking: String?
    var footer: Footer

    init(chatID: UUID, messages: [Message], thinking: Bool, asking: String? = nil, @ViewBuilder footer: () -> Footer) {
        self.chatID = chatID
        self.messages = messages
        self.thinking = thinking
        self.asking = asking
        self.footer = footer()
    }

    var body: some View {
        // A new identity per chat, so each one opens at its end with nothing left over from the last.
        Conversation(messages: messages, thinking: thinking, asking: asking, footer: footer).id(chatID)
    }
}

private struct Conversation<Footer: View>: View {
    var messages: [Message]
    var thinking: Bool
    var asking: String?
    var footer: Footer
    @State private var scroll = ScrollPosition(edge: .bottom)
    @State private var following = true
    /// Older messages not laid out yet. They join as you scroll up. A lazy stack would guess their
    /// heights instead, and those guesses make the text jump when one reply is very long.
    @State private var hidden: Int
    /// Older messages are being added above, so the view has to move down by as much as they take.
    @State private var growing = false
    @State private var link = HoveredLink()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static var batch: Int { 24 }

    init(messages: [Message], thinking: Bool, asking: String?, footer: Footer) {
        self.messages = messages
        self.thinking = thinking
        self.asking = asking
        self.footer = footer
        _hidden = State(initialValue: max(0, messages.count - Self.batch))
    }

    /// The thinking line only until there is something real to look at: words, or a step that is running.
    private var waiting: Bool {
        guard thinking else { return false }
        guard let last = messages.last, !last.fromUser else { return true }
        return last.text.isEmpty && !(last.steps ?? []).contains { $0.state == .running }
    }

    /// A time above the first message, and wherever more than half an hour went by.
    private var times: [UUID: String] {
        var labels: [UUID: String] = [:], before: Date?
        for m in messages {
            guard let sent = m.sent else { continue }
            if before.map({ sent.timeIntervalSince($0) > 30 * 60 }) ?? true { labels[m.id] = TimeLabel.words(sent) }
            before = sent
        }
        return labels
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(messages.dropFirst(hidden)) { m in
                    if let time = times[m.id] { TimeLabel(text: time) }
                    if m.fromUser {
                        UserRow(text: m.text).equatable()
                            .transition(reduceMotion ? .opacity
                                        : .scale(scale: 0.97, anchor: .bottomTrailing)
                                            .combined(with: .offset(y: 10)).combined(with: .opacity).animation(.enter))
                    } else if !m.text.isEmpty || !(m.steps ?? []).isEmpty {
                        ReplyRow(message: m, busy: thinking && m.id == messages.last?.id).equatable()
                    }
                }
                if waiting {
                    ThinkingLine(still: reduceMotion)
                        .padding(.horizontal, 4).padding(.vertical, 8)
                        .transition(.asymmetric(insertion: (reduceMotion ? AnyTransition.opacity : .offset(y: 10).combined(with: .opacity)).animation(.enter),
                                                removal: .identity))
                }
                footer.padding(.bottom, 16)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24).padding(.top, 20)
        }
        .scrollPosition($scroll)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.top, for: .alignment)
        // Growing text pushes older text up while following, and leaves the view alone otherwise.
        .defaultScrollAnchor(following ? .bottom : .top, for: .sizeChanges)
        .onScrollGeometryChange(for: Extent.self) { g in
            Extent(offset: g.contentOffset.y, height: g.contentSize.height, room: g.containerSize.height,
                   below: g.contentSize.height + g.contentInsets.bottom - g.containerSize.height - g.contentOffset.y)
        } action: { old, new in
            follow(old, new)
        }
        .environment(link)
        .environment(\.openURL, OpenURLAction { SafeLink.allows($0) ? .systemAction : .discarded })
        .overlay(alignment: .bottomLeading) { LinkChip(link: link) }
        .overlay(alignment: .bottom) {
            if !following {
                JumpButton { jump() }
                    .padding(.bottom, 12)
                    .transition(reduceMotion ? .opacity
                                : .offset(y: 4).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .pop, value: following)
        // Sending something always brings you back to the end.
        .onChange(of: messages.last?.id) {
            guard messages.last?.fromUser == true else { return }
            // In a very long sitting, let go of rows far above so each new word stays cheap.
            if following, messages.count - hidden > 3 * Self.batch { hidden = messages.count - Self.batch }
            jump()
        }
        // Nothing goes on before a question is answered, so it is always brought into view.
        .onChange(of: asking) { if asking != nil { jump() } }
    }

    private func follow(_ old: Extent, _ new: Extent) {
        if growing {
            if new.height > old.height + 1 {
                growing = false
                if !following { scroll.scrollTo(y: new.offset + new.height - old.height) }
            }
        } else if hidden > 0, new.offset < 800, new.height > 0, !following || new.height < new.room * 2 {
            grow()
        }
        // Something tall came in at once, such as a question: go to the end by hand when the view didn't.
        if following, !growing, new.height > old.height + 1, new.below > max(old.below, 0) + 1 { scroll.scrollTo(y: new.offset + new.below) }
        // Within 80 of the end still counts as reading along, as in Wayzerr.
        if new.below <= 80 {
            if !following { following = true }
        } else if following, new.offset < old.offset - 1, new.height >= old.height - 1, new.room == old.room {
            // Growing text never moves the view up, so this was the reader.
            following = false
        }
    }

    private func grow() {
        growing = true
        hidden = max(0, hidden - Self.batch)
    }

    private func jump() {
        following = true
        scroll.scrollTo(edge: .bottom)
    }

    private struct Extent: Equatable { var offset, height, room, below: CGFloat }
}

// MARK: - Rows

/// Messages leave a tenth of the width free on the other side.
private let messageGap: CGFloat = 59

/// "Today 9:19 AM" in the middle, as Wayzerr has it.
private struct TimeLabel: View {
    var text: String

    static func words(_ date: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened), day = Calendar.current
        if day.isDateInToday(date) { return "Today " + time }
        if day.isDateInYesterday(date) { return "Yesterday " + time }
        return date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) + " " + time
    }

    var body: some View {
        Text(text).font(Theme.font(12)).foregroundStyle(Theme.soft)
            .padding(.horizontal, 11).padding(.vertical, 3)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 4))
            .frame(maxWidth: .infinity).padding(.bottom, 16)
    }
}

private struct UserRow: View, Equatable {
    var text: String

    var body: some View {
        Text(verbatim: text).font(Theme.font(14)).lineSpacing(4)
            .foregroundStyle(Theme.ink).textSelection(.enabled)
            .padding(.horizontal, 15).padding(.vertical, 11)
            .background(Theme.said, in: UnevenRoundedRectangle(topLeadingRadius: 8, bottomLeadingRadius: 8, bottomTrailingRadius: 4, topTrailingRadius: 8))
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, messageGap).padding(.bottom, 15)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("You: \(text)")
    }
}

private struct ReplyRow: View, Equatable {
    var message: Message
    /// Bubble is still on this one.
    var busy: Bool
    @State private var reveal: Reveal
    @State private var hover = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(message: Message, busy: Bool) {
        self.message = message
        self.busy = busy
        _reveal = State(initialValue: Reveal(message.text, live: busy))
    }

    static func == (a: Self, b: Self) -> Bool { a.busy == b.busy && a.message == b.message }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let steps = message.steps, !steps.isEmpty { StepsView(steps: steps) }
            if !message.text.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(reveal.blocks) { BlockView(block: $0).equatable() }
                    if let seconds = message.seconds, !busy, !reveal.live {
                        Text(seconds < 60 ? String(format: "%.1fs", seconds) : "\(Int(seconds) / 60) min \(Int(seconds) % 60) s")
                            .font(Theme.font(12)).monospacedDigit().foregroundStyle(Theme.soft).padding(.top, 8)
                    }
                }
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 15).padding(.vertical, 11)
                .background {
                    UnevenRoundedRectangle(topLeadingRadius: 8, bottomLeadingRadius: 4, bottomTrailingRadius: 8, topTrailingRadius: 8)
                        .fill(Theme.raised).strokeBorder(Theme.edge, lineWidth: 1)
                }
                .padding(.trailing, messageGap)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // The gap below belongs to the reply, so the copy button has a place that never moves the text.
        .padding(.bottom, 48)
        .overlay(alignment: .bottomLeading) {
            if hover, !busy, !reveal.live, !message.text.isEmpty {
                CopyButton(text: message.text, name: "Copy reply")
                    .padding(3)
                    .background { RoundedRectangle(cornerRadius: 4).fill(Theme.tile).strokeBorder(Theme.line, lineWidth: 1) }
                    .padding(.leading, 6).padding(.bottom, 10)
                    .transition(reduceMotion ? .opacity : .offset(y: 4).combined(with: .opacity))
            }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .animation(.tone, value: hover)
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Copy reply") { Clipboard.put(message.text) }
        .onChange(of: message.text) { reveal.update(message.text, busy: busy, whole: reduceMotion) }
        .onChange(of: busy) { reveal.update(message.text, busy: busy, whole: reduceMotion) }
    }
}

private struct BlockView: View, Equatable {
    var block: Block

    var body: some View {
        content.padding(.top, block.gap).padding(.leading, CGFloat(block.depth) * 24)
    }

    @ViewBuilder private var content: some View {
        switch block.kind {
        case .paragraph:
            RichText(block: block)
        case .heading:
            RichText(block: block).accessibilityAddTraits(.isHeader)
        case .item(let marker):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: marker).font(Theme.font(14)).monospacedDigit()
                    .foregroundStyle(Theme.soft).frame(minWidth: marker == "•" ? 14 : 20, alignment: .trailing)
                RichText(block: block)
            }
        case .quote:
            RichText(block: block).foregroundStyle(Theme.soft)
                .padding(.leading, 14)
                .overlay(alignment: .leading) { Theme.edge.frame(width: 2) }
        case .rule:
            Theme.edge.frame(height: 1).accessibilityHidden(true)
        case .table:
            TableBlock(rows: block.rows)
        case .code(let language):
            CodeBlock(code: block.raw, language: language)
        }
    }
}

private struct CodeBlock: View {
    var code: String
    var language: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(verbatim: language.isEmpty ? "Code" : language).font(Theme.font(12))
                    .foregroundStyle(Theme.soft).lineLimit(1)
                Spacer(minLength: 8)
                CopyButton(text: code, name: "Copy code")
            }
            .padding(.leading, 14).padding(.trailing, 6).padding(.top, 5)
            ScrollView(.horizontal) {
                Text(verbatim: code.isEmpty ? " " : code)
                    .font(.system(size: 12.5, design: .monospaced)).lineSpacing(3)
                    .foregroundStyle(Theme.ink).textSelection(.enabled)
                    .fixedSize()
                    .padding(.horizontal, 14).padding(.top, 4).padding(.bottom, 13)
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        }
        .background(Theme.side, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Theme.edge, lineWidth: 1).allowsHitTesting(false) }
    }
}

/// Rows and columns with hairlines, as in Wayzerr. A wide one scrolls sideways instead of squeezing its words.
private struct TableBlock: View {
    var rows: [[AttributedString]]
    @State private var all = false

    /// Hundreds of rows at once would hold up the window.
    private static let most = 60
    private var shown: Int { all || rows.count <= Self.most + 10 ? rows.count : Self.most + 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            table
            if shown < rows.count {
                Button("Show all \(rows.count - 1) rows") { all = true }.buttonStyle(KeyButton())
            }
        }
    }

    private var table: some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        return Group {
            if columns > 4 {
                ScrollView(.horizontal) { grid }.scrollIndicators(.never).scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            } else { grid }
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(Theme.edge, lineWidth: 1).allowsHitTesting(false) }
    }

    private var columns: Int { rows.first?.count ?? 0 }

    private var grid: some View {
        TableLayout(columns: columns) {
            ForEach(0..<shown * columns, id: \.self) { i in
                let r = i / columns, c = i % columns
                cell(rows[r][c]).padding(.horizontal, 12).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background { if r == 0 { Theme.card } }
                    .overlay(alignment: .leading) { if c > 0 { Theme.edge.frame(width: 1) } }
                    .overlay(alignment: .top) { if r > 0 { Theme.edge.frame(height: 1) } }
            }
        }
        .accessibilityElement(children: .contain).accessibilityLabel("Table")
    }

    @ViewBuilder private func cell(_ words: AttributedString) -> some View {
        if words.runs.contains(where: { $0.link != nil }) { LinkedText(rich: words) } else { styled(Text(words)) }
    }
}

/// Every column as wide as its words, up to a limit, and every row as tall as its tallest cell.
/// Without a width to fill (inside a sideways scroll) the columns simply take what they need.
private struct TableLayout: Layout {
    var columns: Int
    struct Sizes { var width: CGFloat?, wide: [CGFloat] = [], tall: [CGFloat] = [] }

    func makeCache(subviews: Subviews) -> Sizes? { nil }
    func updateCache(_ cache: inout Sizes?, subviews: Subviews) { cache = nil }

    private func sizes(_ width: CGFloat?, _ subviews: Subviews, _ cache: inout Sizes?) -> Sizes {
        let width = width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        if let cache, cache.width == width { return cache }
        var wide = [CGFloat](repeating: 48, count: columns)
        for (i, cell) in subviews.enumerated() { wide[i % columns] = max(wide[i % columns], cell.sizeThatFits(.unspecified).width.rounded(.up)) }
        if let width {
            let all = wide.reduce(0, +)
            if all <= width { wide = wide.map { $0 + (width - all) / CGFloat(columns) } }
            else {
                // Narrow columns keep what they need; the wide ones share the rest.
                var left = width, open = Array(wide.indices)
                while let i = open.min(by: { wide[$0] < wide[$1] }), wide[i] <= left / CGFloat(open.count) { left -= wide[i]; open.removeAll { $0 == i } }
                for i in open { wide[i] = left / CGFloat(open.count) }
            }
        } else { wide = wide.map { min($0, 220) } }
        var tall = [CGFloat](repeating: 0, count: (subviews.count + columns - 1) / columns)
        for (i, cell) in subviews.enumerated() {
            tall[i / columns] = max(tall[i / columns], cell.sizeThatFits(ProposedViewSize(width: wide[i % columns], height: nil)).height.rounded(.up))
        }
        let found = Sizes(width: width, wide: wide, tall: tall)
        cache = found
        return found
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Sizes?) -> CGSize {
        guard columns > 0 else { return .zero }
        let s = sizes(proposal.width, subviews, &cache)
        return CGSize(width: s.wide.reduce(0, +), height: s.tall.reduce(0, +))
    }

    func placeSubviews(in r: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Sizes?) {
        guard columns > 0 else { return }
        let s = sizes(proposal.width, subviews, &cache)
        var x = r.minX, y = r.minY
        for (i, cell) in subviews.enumerated() {
            let c = i % columns, row = i / columns
            cell.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: s.wide[c], height: s.tall[row]))
            x += s.wide[c]
            if c == columns - 1 { x = r.minX; y += s.tall[row] }
        }
    }
}

// MARK: - Small controls

private enum Clipboard {
    static func put(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// Turns into a tick for a moment, so you know it worked.
private struct CopyButton: View {
    var text: String
    var name: String
    @State private var copies = 0
    @State private var done = false
    @State private var hover = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            Clipboard.put(text)
            copies += 1
            done = true
            AccessibilityNotification.Announcement("Copied").post()
        } label: {
            ZStack {
                if done { Icon(.check, size: 14).transition(swap) } else { Icon(.copy, size: 14).transition(swap) }
            }
            .foregroundStyle(hover || done ? Theme.ink : Theme.soft)
            .frame(width: 28, height: 28)
            .background(Theme.tint.opacity(hover ? 1 : 0), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(Squish(scale: 0.92)).inkFocus(4)
        .onHover { hover = $0 }
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .pop, value: done)
        .animation(.tone, value: hover)
        .help(done ? "Copied" : name).accessibilityLabel(name)
        .task(id: copies) {
            guard copies > 0 else { return }
            try? await Task.sleep(for: .seconds(1.4))
            if !Task.isCancelled { done = false }
        }
    }

    private var swap: AnyTransition { reduceMotion ? .opacity : .scale(scale: 0.9).combined(with: .opacity) }
}

private struct JumpButton: View {
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        Button(action: action) {
            Icon(.arrowDown, size: 14).foregroundStyle(Theme.ink)
                .frame(width: 34, height: 34)
                .background { shape.fill(Theme.card); shape.fill(Theme.tint).opacity(hover ? 0.7 : 0) }
                .overlay(shape.strokeBorder(Theme.line, lineWidth: 1))
                .contentShape(shape)
        }
        .buttonStyle(Squish(scale: 0.92)).inkFocus(4)
        .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
        .onHover { hover = $0 }
        .animation(.tone, value: hover)
        .help("Go to the newest").accessibilityLabel("Go to the newest message")
    }
}

/// Wayzerr's line while the AI works: grey words with a light running through them, and the time.
private struct ThinkingLine: View {
    var still: Bool
    @State private var began = Date()

    var body: some View {
        HStack(spacing: 10) {
            // The hidden words give the size; the layer draws them.
            Text(Shimmer.words).font(Font(Shimmer.font)).hidden()
                .overlay { Shimmer(still: still) }
            TimelineView(.periodic(from: began, by: 1)) { now in
                let seconds = max(0, Int(now.date.timeIntervalSince(began)))
                if seconds > 0 {
                    Text(verbatim: seconds < 60 ? "\(seconds)s" : "\(seconds / 60)m \(seconds % 60)s")
                        .font(Theme.font(12)).monospacedDigit().foregroundStyle(Theme.soft)
                        .padding(.horizontal, 7).padding(.vertical, 1)
                        .background { RoundedRectangle(cornerRadius: 4).fill(Theme.tile).strokeBorder(Theme.line, lineWidth: 1) }
                }
            }
        }
        .frame(height: 22)
        .accessibilityElement().accessibilityLabel("Thinking")
    }
}

/// Core Animation runs the light, so it costs the app nothing and stays smooth while it is busy.
private struct Shimmer: NSViewRepresentable {
    static let words = "Thinking…"
    static let font = NSFont.systemFont(ofSize: 14)
    var still: Bool

    func makeNSView(context: Context) -> Band { Band(still: still) }
    func updateNSView(_ view: Band, context: Context) {}

    final class Band: NSView {
        private let still: Bool
        private let light = CAGradientLayer()
        private let letters = CATextLayer()

        init(still: Bool) {
            self.still = still
            super.init(frame: .zero)
            wantsLayer = true
            letters.string = NSAttributedString(string: Shimmer.words, attributes: [.font: Shimmer.font, .foregroundColor: NSColor.black])
            light.mask = letters
            layer?.addSublayer(light)
        }
        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            light.frame = bounds
            letters.frame = bounds
            CATransaction.commit()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            letters.contentsScale = window?.backingScaleFactor ?? 2
            paint()
            // The band is out of sight at both ends, so going round again never shows a jump.
            place(light, -0.75)
            guard window != nil, !still else { return }
            let run = CAAnimationGroup()
            run.animations = [("startPoint", -0.375), ("endPoint", 0.375)].map { key, side in
                let move = CABasicAnimation(keyPath: key)
                move.fromValue = CGPoint(x: -0.75 + side, y: 0.5)
                move.toValue = CGPoint(x: 1.75 + side, y: 0.5)
                return move
            }
            run.duration = 2
            run.repeatCount = .infinity
            light.add(run, forKey: "shimmer")
        }

        private func place(_ layer: CAGradientLayer, _ centre: CGFloat) {
            layer.startPoint = CGPoint(x: centre - 0.375, y: 0.5)
            layer.endPoint = CGPoint(x: centre + 0.375, y: 0.5)
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            letters.contentsScale = window?.backingScaleFactor ?? 2
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            paint()
        }

        private func paint() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                // Without the light running through it the words need the readable grey.
                let grey = dark && !still ? NSColor(srgbRed: 0.435, green: 0.435, blue: 0.435, alpha: 1) : NSColor(Theme.soft)
                let bright = still ? grey : NSColor(Theme.ink)
                light.colors = [grey.cgColor, bright.cgColor, grey.cgColor]
            }
        }
    }
}

// MARK: - Links

private enum SafeLink {
    static func allows(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "http", "https": return !(url.host() ?? "").isEmpty
        case "mailto": return true
        default: return false
        }
    }
}

/// Only the chip reads this, so hovering a link re-renders nothing else.
@MainActor @Observable
private final class HoveredLink {
    var url: URL?
}

/// The real address of the link under the mouse, whatever its words claim.
private struct LinkChip: View {
    var link: HoveredLink

    var body: some View {
        ZStack {
            if let url = link.url {
                Text(verbatim: url.absoluteString).font(Theme.font(12)).foregroundStyle(Theme.soft)
                    .lineLimit(1).truncationMode(.tail)
                    .padding(.horizontal, 10).frame(height: 26)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
                    .frame(maxWidth: 420, alignment: .leading)
                    .transition(.opacity)
            }
        }
        .padding(.leading, 12).padding(.bottom, 8)
        .animation(.tone, value: link.url)
        .allowsHitTesting(false)
    }
}

private struct LinkMark: TextAttribute { var url: URL }

/// One run of formatted text. Text with links also knows where on screen each link is.
private struct RichText: View {
    var block: Block

    var body: some View {
        if block.hasLinks { LinkedText(rich: block.rich) }
        else { styled(Text(block.rich)) }
    }
}

private func styled(_ text: Text) -> some View {
    text.lineSpacing(4).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
}

private struct LinkedText: View {
    var rich: AttributedString
    @State private var places = Places()
    @Environment(HoveredLink.self) private var hovered

    private final class Places { var links: [(rect: CGRect, url: URL)] = [] }

    var body: some View {
        styled(marked)
            .overlayPreferenceValue(Text.LayoutKey.self) { layouts in
                GeometryReader { geo in
                    let _ = places.links = find(layouts, geo)
                    Color.clear
                }
                .allowsHitTesting(false)
            }
            .onContinuousHover { phase in
                var url: URL?
                if case .active(let p) = phase { url = places.links.first { $0.rect.contains(p) }?.url }
                if hovered.url != url { hovered.url = url }
            }
            .onDisappear { hovered.url = nil }
    }

    private var marked: Text {
        rich.runs[\.link].reduce(Text(verbatim: "")) { text, run in
            let part = Text(AttributedString(rich[run.1]))
            return Text("\(text)\(run.0.map { part.customAttribute(LinkMark(url: $0)) } ?? part)")
        }
    }

    private func find(_ layouts: Text.LayoutKey.Value, _ geo: GeometryProxy) -> [(rect: CGRect, url: URL)] {
        layouts.flatMap { item in
            let origin = geo[item.origin]
            return item.layout.flatMap { line in
                line.compactMap { run in
                    run[LinkMark.self].map {
                        (run.typographicBounds.rect.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -1, dy: -2), $0.url)
                    }
                }
            }
        }
    }
}

// MARK: - Growing text

/// Lets a reply that arrives in uneven lumps appear at an even pace, whole words at a time,
/// a fraction of a second behind. Whole words, because half a word at the end of a line
/// jumps to the next line as it grows. It also caps how often the text is laid out.
@MainActor @Observable
private final class Reveal {
    /// More words may come, so an unfinished `**bold` is shown as bold and not as stars.
    private(set) var live: Bool
    private var version = 0
    @ObservationIgnored private var text: String
    /// How much of it is showing, in UTF-8 bytes.
    @ObservationIgnored private var shown: Int
    @ObservationIgnored private var busy: Bool
    @ObservationIgnored private var whole = false
    @ObservationIgnored private var grew = ContinuousClock.now
    @ObservationIgnored private var parser = MarkdownParser()
    @ObservationIgnored private var stale = true
    @ObservationIgnored private var task: Task<Void, Never>?

    init(_ text: String, live: Bool) {
        self.text = text
        self.live = live
        busy = live
        shown = text.utf8.count
    }

    /// Worked out only when a row is really on screen.
    var blocks: [Block] {
        _ = version
        if stale {
            stale = false
            let end = text.utf8.index(text.startIndex, offsetBy: shown)
            parser.read(shown == text.utf8.count ? text : String(text[..<end]), live: live)
        }
        return parser.blocks
    }

    func update(_ new: String, busy: Bool, whole: Bool) {
        self.busy = busy
        self.whole = whole
        if new != text {
            if new.utf8.starts(with: text.utf8) {
                text = new
                grew = .now
                live = true
            } else {
                // Rewritten, not continued.
                text = new
                shown = new.utf8.count
                parser = MarkdownParser()
                refresh()
            }
        }
        if live, task == nil { task = Task { [weak self] in await Self.run { self } } }
    }

    private static func run(_ me: () -> Reveal?) async {
        while let pause = me()?.step() { try? await Task.sleep(for: pause) }
    }

    /// Shows a little more. Returns how long to wait, or nil when there is nothing left to do.
    private func step() -> Duration? {
        let quiet = grew.duration(to: .now)
        let bytes = text.utf8
        if shown == bytes.count {
            // Caught up. Look often for a moment, then stop; `update` starts this again.
            guard quiet > .milliseconds(600) else { return .milliseconds(25) }
            task = nil
            if !busy {
                live = false
                refresh()
            }
            return nil
        }
        let start = bytes.index(bytes.startIndex, offsetBy: shown)
        func isSpace(_ b: UInt8) -> Bool { b == 32 || b == 10 }
        var limit = bytes.endIndex
        // The very first words never wait.
        if shown > 0, quiet < .milliseconds(150), let space = bytes[start...].lastIndex(where: isSpace) {
            limit = bytes.index(after: space)
        } else if shown > 0, quiet < .milliseconds(150), bytes.count - shown < 24 {
            return .milliseconds(25)
        }
        if !whole {
            let waiting = bytes.distance(from: start, to: limit)
            let least = bytes.index(start, offsetBy: min(waiting, max(10, waiting / 4)))
            if let space = bytes[least..<limit].firstIndex(where: isSpace) { limit = bytes.index(after: space) }
        }
        shown = bytes.distance(from: bytes.startIndex, to: limit)
        refresh()
        // One enormous paragraph costs more to lay out, so it moves in slightly bigger steps.
        let tail = parser.blocks.last?.raw.utf8.count ?? 0
        return .milliseconds(tail > 12_000 ? 120 : tail > 3_000 ? 66 : 33)
    }

    private func refresh() {
        stale = true
        version += 1
    }
}

// MARK: - Markdown

private struct Block: Identifiable, Equatable {
    enum Kind: Equatable {
        case paragraph, heading(Int), item(String), quote, rule, code(String), table
    }
    /// Where it starts in the reply, so it keeps its identity while the reply grows.
    var id: Int
    var kind: Kind
    var raw = ""
    var depth = 0
    var gap: CGFloat = 0
    var rich = AttributedString()
    var hasLinks = false
    /// Only a table has them. The first is the one with the names.
    var rows: [[AttributedString]] = []

    static func == (a: Block, b: Block) -> Bool {
        a.id == b.id && a.kind == b.kind && a.depth == b.depth && a.gap == b.gap
            && a.raw == b.raw && a.rich == b.rich
    }
}

/// Splits a reply into blocks. When the reply grows, only its last block is read again,
/// and the one before it if the last began in a line that wasn't complete yet: that line may turn out to belong there.
private struct MarkdownParser {
    private(set) var blocks: [Block] = []
    private var length = 0
    /// Indents of the lists that were open where each block starts.
    private var indents: [Int: [Int]] = [:]
    private var halfLine = false

    mutating func read(_ text: String, live: Bool) {
        var start = 0
        var lists: [Int] = []
        if halfLine, blocks.count > 1 { blocks.removeLast() }
        halfLine = false
        if let last = blocks.last, text.utf8.count >= length {
            start = last.id
            lists = indents[last.id] ?? []
            blocks.removeLast()
        } else {
            blocks = []
            indents = [:]
        }
        length = text.utf8.count
        let kept = blocks.count

        let bytes = text.utf8
        var at = bytes.index(bytes.startIndex, offsetBy: start)
        var offset = start
        var open = false                    // the last block can take more lines
        var fence: (mark: Character, count: Int, indent: Int)?

        var halfLineNow = false
        func add(_ kind: Block.Kind, _ raw: String, depth: Int, open stays: Bool) {
            indents[offset] = lists
            blocks.append(Block(id: offset, kind: kind, raw: raw, depth: depth))
            open = stays
            halfLine = halfLineNow
        }

        while at < bytes.endIndex {
            let end = bytes[at...].firstIndex(of: 10) ?? bytes.endIndex
            let isLast = end == bytes.endIndex
            halfLineNow = isLast
            // Windows line endings leave a return character behind.
            let stop = end > at && bytes[bytes.index(before: end)] == 13 ? bytes.index(before: end) : end
            let line = text[at..<stop]
            defer {
                offset += bytes.distance(from: at, to: end) + 1
                at = isLast ? end : bytes.index(after: end)
            }
            let body = line.drop { $0 == " " || $0 == "\t" }
            let indent = line[..<body.startIndex].reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            let words = body.trimmingCharacters(in: .whitespaces)

            if let f = fence {
                let run = words.prefix { $0 == f.mark }.count
                if run == words.count, run >= f.count { fence = nil; open = false; continue }
                // The closing fence on its way.
                if live, isLast, run > 0, run == words.count { continue }
                var row = line
                for _ in 0..<f.indent { if row.first == " " { row.removeFirst() } }
                let i = blocks.count - 1
                if open { blocks[i].raw += "\n" }
                blocks[i].raw += row
                open = true
                continue
            }
            if words.isEmpty { open = false; continue }
            // Marks with nothing after them yet: wait and see what they become.
            if live, isLast, words.allSatisfy({ "#*-+>`~.)".contains($0) || $0.isNumber && words.count < 4 }),
               !words.allSatisfy(\.isNumber), !words.hasPrefix("```"), !words.hasPrefix("---") { continue }

            if words.hasPrefix("```") || words.hasPrefix("~~~") {
                let mark = words.first!
                let count = words.prefix { $0 == mark }.count
                let info = words.dropFirst(count)
                if mark == "~" || !info.contains("`") {
                    while let l = lists.last, l >= indent { lists.removeLast() }
                    fence = (mark, count, indent)
                    add(.code(info.split(separator: " ").first.map(String.init) ?? ""), "", depth: lists.count, open: false)
                    continue
                }
            }
            let hashes = words.prefix { $0 == "#" }.count
            if (1...6).contains(hashes), words.dropFirst(hashes).first == " " {
                lists = []
                add(.heading(hashes), words.dropFirst(hashes).trimmingCharacters(in: CharacterSet(charactersIn: " #")),
                    depth: 0, open: false)
                continue
            }
            let solid = words.filter { $0 != " " }
            if solid.count >= 3, let c = solid.first, "-*_".contains(c), solid.allSatisfy({ $0 == c }) {
                lists = []
                add(.rule, "", depth: 0, open: false)
                continue
            }
            if let (marker, rest) = Self.listItem(words) {
                while let l = lists.last, l > indent { lists.removeLast() }
                if lists.last != indent { lists.append(indent) }
                add(.item(marker), rest, depth: lists.count - 1, open: true)
                continue
            }
            if words.first == ">" {
                let rest = words.dropFirst().trimmingCharacters(in: .whitespaces)
                if open, blocks.last?.kind == .quote { blocks[blocks.count - 1].raw += "\n" + rest }
                else { lists = []; add(.quote, rest, depth: 0, open: true) }
                continue
            }
            // The rows of a table are a block of their own, also right under or above other words.
            if open, let last = blocks.last, last.kind != .paragraph || last.raw.hasPrefix("|") == words.hasPrefix("|") {
                blocks[blocks.count - 1].raw += "\n" + words
            } else {
                // Indented text after a list item belongs to that item.
                while let l = lists.last, l >= indent { lists.removeLast() }
                add(.paragraph, words, depth: lists.count, open: true)
            }
        }

        for i in kept..<max(kept, blocks.count) {
            blocks[i].gap = i == 0 ? 0 : Self.gap(blocks[i - 1].kind, blocks[i].kind)
            if case .code = blocks[i].kind { continue }
            if let rows = Self.table(blocks[i], growing: live && i == blocks.count - 1) {
                blocks[i].kind = .table
                blocks[i].rows = rows
                continue
            }
            Inline.style(&blocks[i], unfinished: live && i == blocks.count - 1)
        }
    }

    /// The cells, if these lines are a table: names, a line of dashes, and rows. Every row gets as many cells as there are names.
    /// `growing`: more lines may come, so the names alone count too.
    private static func table(_ block: Block, growing: Bool) -> [[AttributedString]]? {
        guard block.kind == .paragraph, block.raw.hasPrefix("|") else { return nil }
        var lines = block.raw.split(separator: "\n").map(String.init)
        if lines.count > 1 {
            guard lines[1].contains("-"), lines[1].allSatisfy({ "|-: ".contains($0) }) else { return nil }
            lines.remove(at: 1)
        } else if !growing { return nil }
        let columns = cells(lines[0]).count
        guard columns > 0 else { return nil }
        return lines.enumerated().map { i, line in
            let found = cells(line)
            return (0..<columns).map { c in
                // The last cell keeps what is left over, so no word is lost.
                let words = c < found.count ? (c == columns - 1 ? found[c...].joined(separator: " | ") : found[c]) : ""
                var one = Block(id: 0, kind: .paragraph, raw: words)
                Inline.style(&one, unfinished: growing && i == lines.count - 1, size: 13, bold: i == 0)
                return one.rich
            }
        }
    }

    /// Split at every "|" that isn't inside `code` or written as "\|".
    private static func cells(_ line: String) -> [String] {
        var out = [""], code = false, escaped = false
        for c in line.trimmingCharacters(in: .whitespaces).dropFirst() {
            if escaped { out[out.count - 1] += c == "|" ? "|" : "\\\(c)"; escaped = false; continue }
            switch c {
            case "\\": escaped = true
            case "|" where !code: out.append("")
            case "`": code.toggle(); out[out.count - 1].append(c)
            default: out[out.count - 1].append(c)
            }
        }
        if escaped { out[out.count - 1] += "\\" }
        out = out.map { $0.trimmingCharacters(in: .whitespaces) }
        if out.count > 1, out.last == "" { out.removeLast() }
        return out
    }

    private static func listItem(_ s: String) -> (String, String)? {
        if let c = s.first, "-*+•".contains(c), s.dropFirst().first == " " {
            return ("•", s.dropFirst(2).trimmingCharacters(in: .whitespaces))
        }
        let digits = s.prefix { $0.isASCII && $0.isNumber }
        let rest = s.dropFirst(digits.count)
        guard (1...9).contains(digits.count), let mark = rest.first, mark == "." || mark == ")",
              rest.dropFirst().first == " " else { return nil }
        return (digits + ".", rest.dropFirst(2).trimmingCharacters(in: .whitespaces))
    }

    private static func gap(_ above: Block.Kind, _ below: Block.Kind) -> CGFloat {
        switch (above, below) {
        case (.item, .item): return 6
        case (.heading, _): return 6
        case (_, .heading): return 20
        case (.rule, _), (_, .rule): return 16
        case (.paragraph, .item): return 8
        default: return 12
        }
    }
}

/// Bold, italic, code and links inside one block.
private enum Inline {
    static func style(_ block: inout Block, unfinished: Bool, size: CGFloat = 14, bold: Bool = false) {
        let source = unfinished ? closed(block.raw) : block.raw
        var size = size
        var heading = bold
        if case .heading(let level) = block.kind { heading = true; size = level == 1 ? 18 : level == 2 ? 16 : 14 }

        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        let parsed = (try? AttributedString(markdown: source, options: options)) ?? AttributedString(source)
        // Built afresh from the plain words, so nothing else a reply might carry gets through.
        var out = AttributedString()
        for run in parsed.runs {
            var part = AttributedString(String(parsed[run.range].characters))
            let intent = run.inlinePresentationIntent ?? []
            let bold = heading || intent.contains(.stronglyEmphasized)
            if intent.contains(.code) {
                part.font = .system(size: size - 1.5, weight: bold ? .semibold : .regular, design: .monospaced)
                part.backgroundColor = Theme.tint.opacity(0.7)
            } else if intent.contains(.emphasized) {
                part.font = Theme.font(size, bold ? .bold : .medium).italic()
            } else {
                part.font = Theme.font(size, bold ? .bold : .medium)
            }
            if intent.contains(.strikethrough) { part.strikethroughStyle = .single }
            if let url = run.link, SafeLink.allows(url) { mark(&part, url) }
            else if run.link == nil, !intent.contains(.code) { findAddresses(&part) }
            out += part
        }
        block.rich = out
        block.hasLinks = out.runs.contains { $0.link != nil }
    }

    private static func mark(_ part: inout AttributedString, _ url: URL) {
        part.link = url
        part.foregroundColor = Theme.link
        part.underlineStyle = .single
    }

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// Plain web addresses become links too.
    private static func findAddresses(_ part: inout AttributedString) {
        let words = String(part.characters)
        guard words.contains("http://") || words.contains("https://"), let detector else { return }
        for match in detector.matches(in: words, range: NSRange(words.startIndex..., in: words)) {
            guard let url = match.url, let r = Range(match.range, in: words), words[r].hasPrefix("http"),
                  SafeLink.allows(url) else { continue }
            let from = part.index(part.startIndex, offsetByCharacters: words.distance(from: words.startIndex, to: r.lowerBound))
            let to = part.index(from, offsetByCharacters: words.distance(from: r.lowerBound, to: r.upperBound))
            var piece = AttributedString(part[from..<to])
            mark(&piece, url)
            part.replaceSubrange(from..<to, with: piece)
        }
    }

    /// Finishes marks that are still open at the end of text that is still arriving.
    static func closed(_ raw: String) -> String {
        guard raw.contains(where: { "*_`[".contains($0) }) else { return raw }
        let s = Array(raw)
        var out = s
        var open: [String] = []
        var i = 0
        while i < s.count {
            let c = s[i]
            if c == "\\" { i += 2; continue }
            if c == "`" {
                let ticks = s[i...].prefix { $0 == "`" }.count
                var j = i + ticks
                var found = false
                while j < s.count {
                    guard s[j] == "`" else { j += 1; continue }
                    let run = s[j...].prefix { $0 == "`" }.count
                    j += run
                    if run == ticks { found = true; break }
                }
                if !found {
                    if i + ticks == s.count { out.removeLast(ticks) }
                    else { out.append(contentsOf: String(repeating: "`", count: ticks)) }
                    return finish(out, open)
                }
                i = j
                continue
            }
            if c == "[" {
                if let close = s[i...].firstIndex(of: "]") {
                    let next = close + 1
                    if next < s.count, s[next] == "(", !s[next...].contains(")") {
                        // The address is still arriving: show only the words.
                        return finish(Array(s[..<i]) + s[(i + 1)..<close], open)
                    }
                } else {
                    out.remove(at: i)
                    return finish(out, open)
                }
            }
            if c == "*" || c == "_" {
                let run = s[i...].prefix { $0 == c }.count
                let before = i > 0 ? s[i - 1] : " "
                let after = i + run < s.count ? s[i + run] : " "
                var left = run
                while left > 0 {
                    let mark = String(repeating: c, count: left >= 2 ? 2 : 1)
                    if open.last == mark, !before.isWhitespace, c == "*" || !after.isLetter { open.removeLast() }
                    else if i + run == s.count { out.removeLast(left); break }
                    else if !after.isWhitespace, c == "*" || !before.isLetter && !before.isNumber { open.append(mark) }
                    left -= mark.count
                }
                i += run
                continue
            }
            i += 1
        }
        return finish(out, open)
    }

    private static func finish(_ text: [Character], _ open: [String]) -> String {
        guard !open.isEmpty else { return String(text) }
        var text = text
        while text.last?.isWhitespace == true { text.removeLast() }
        return String(text) + open.reversed().joined()
    }
}
