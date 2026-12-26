import SwiftUI

// MARK: - What Bubble is doing

/// The live list of steps. Short lists are shown whole; longer ones fold into one line that opens,
/// with whatever is happening now still under it.
struct StepsView: View {
    private let steps: [Step]
    @State private var open = false
    /// Nothing has run for a moment, so the last step may fold away too.
    @State private var settled: Bool
    @State private var height: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let foldAbove = 4

    init(steps: [Step]) {
        self.steps = steps
        _settled = State(initialValue: !steps.contains { $0.state == .running })
    }

    private var folds: Bool { steps.count > Self.foldAbove }
    private var isRunning: Bool { steps.contains { $0.state == .running } }
    private var motion: Animation { reduceMotion ? .easeOut(duration: 0.15) : .morph }

    /// The rows that stay in view when the list is folded.
    private var current: [Step] {
        steps.filter { $0.state == .running || ($0.id == steps.last?.id && !settled) }
    }

    var body: some View {
        if !steps.isEmpty {
            let shown = !folds || open ? steps : current
            VStack(alignment: .leading, spacing: 0) {
                if folds {
                    Summary(words: summary, failed: steps.contains { $0.state == .failed }, open: open) {
                        withAnimation(motion) { open.toggle() }
                    }
                    // Waits for the first row to fade, so their words never overlap.
                    .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.14).delay(0.08)),
                                            removal: .opacity))
                }
                ForEach(shown) { step in
                    StepRow(step: step, full: open)
                        .transition(reduceMotion ? .opacity : .asymmetric(
                            insertion: .offset(y: 10).combined(with: .opacity),
                            removal: .opacity.animation(.easeOut(duration: 0.12))))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .animation(motion, value: steps)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { old, new in
                // Glide to the new height, so what is below never jumps. A resized window just follows.
                let glide = height != nil && old.width == new.width && !reduceMotion
                withAnimation(glide ? .morph : nil) { height = new.height }
            }
            .frame(height: height, alignment: .top)
            // Room at the sides and ends for the hover shape and the focus outline.
            .mask { Rectangle().padding(.horizontal, -12).padding(.vertical, -4) }
            .task(id: "\(steps.count) \(isRunning)") {
                if isRunning { settled = false; return }
                guard !settled else { return }
                try? await Task.sleep(for: .seconds(3))
                if !Task.isCancelled { withAnimation(motion) { settled = true } }
            }
        }
    }

    /// Says what is folded away, and never leaves out that something went wrong.
    private var summary: String {
        let kept = Set(current.map(\.id))
        let hidden = steps.filter { !kept.contains($0.id) }
        let counted = open || hidden.isEmpty ? steps : hidden
        let failed = counted.filter { $0.state == .failed }.count
        let stopped = counted.filter { $0.state == .stopped }.count
        var words = counted.count == 1 ? "1 step" : "\(counted.count) steps"
        if counted.allSatisfy({ $0.state == .done }) { words += " done" }
        if failed > 0 { words += ", \(failed) didn’t work" }
        if stopped > 0 { words += ", \(stopped) stopped" }
        return words
    }
}

/// The one line a long list folds into.
private struct Summary: View {
    let words: String
    let failed: Bool
    let open: Bool
    let toggle: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 8) {
                Mark(kind: failed ? .cross : .check)
                    .foregroundStyle(failed ? Theme.red : Theme.soft)
                Text(verbatim: words).font(Theme.font(13)).lineLimit(1)
                    .contentTransition(.numericText())
                    .foregroundStyle(hover ? Theme.ink : Theme.soft)
                Mark(kind: .chevron, size: 10)
                    .foregroundStyle(hover ? Theme.ink : Theme.soft)
                    .rotationEffect(.degrees(open ? 90 : 0))
            }
            .padding(.horizontal, 8).frame(height: 28)
            .background(Theme.tint.opacity(hover ? 0.6 : 0), in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(Squish(scale: 0.98))
        .inkFocus(4)
        // The hover shape hangs outside, so the mark lines up with the rows below.
        .padding(.horizontal, -8)
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.14), value: hover)
        .accessibilityLabel(words)
        .accessibilityValue(open ? "Open" : "Folded")
        .accessibilityHint(open ? "Folds the list" : "Shows every step")
    }
}

private struct StepRow: View {
    let step: Step
    /// Show all of the words, however long.
    let full: Bool

    private static let line: CGFloat = 18

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            mark.frame(width: 14, height: Self.line)
            Text(verbatim: PlainText.oneLine(step.text))
                .foregroundStyle(step.state == .running || step.state == .failed ? Theme.ink : Theme.soft)
                .lineLimit(full ? nil : 2)
                .frame(minHeight: Self.line)
            if let word {
                Text(verbatim: word)
                    .foregroundStyle(step.state == .failed ? Theme.red : Theme.soft)
                    .fixedSize()
                    .frame(minHeight: Self.line)
                    .transition(.opacity)
            }
        }
        .font(Theme.font(13))
        .padding(.vertical, 5)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(PlainText.oneLine(step.text))
        .accessibilityValue(spoken)
    }

    @ViewBuilder private var mark: some View {
        ZStack {
            switch step.state {
            case .running: Spinner().transition(.opacity)
            case .done: Mark(kind: .check).foregroundStyle(Theme.soft).transition(arrive)
            case .failed: Mark(kind: .cross).foregroundStyle(Theme.red).transition(arrive)
            case .stopped: Mark(kind: .square).foregroundStyle(Theme.soft).transition(arrive)
            }
        }
    }

    private var arrive: AnyTransition { .scale(scale: 0.4).combined(with: .opacity) }

    private var word: String? {
        switch step.state {
        case .running, .done: nil
        case .failed: "Didn’t work"
        case .stopped: "Stopped"
        }
    }

    private var spoken: String {
        switch step.state {
        case .running: "Happening now"
        case .done: "Done"
        case .failed: "Didn’t work"
        case .stopped: "Stopped"
        }
    }
}

/// An open ring that turns while a step runs. With Reduce Motion, a still ring with a dot.
private struct Spinner: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().stroke(Theme.line, lineWidth: 1.8)
            if reduceMotion {
                Circle().fill(Theme.ink).frame(width: 5, height: 5)
            } else {
                TimelineView(.animation) { time in
                    let turn = time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) / 0.9
                    Circle().trim(from: 0, to: 0.3)
                        .stroke(Theme.ink, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                        .rotationEffect(.degrees(turn * 360))
                        .transaction { $0.animation = nil }
                }
            }
        }
        .frame(width: 11, height: 11)
        .accessibilityHidden(true)
    }
}

/// The small drawn marks used here, on a 14 by 14 grid.
private struct Mark: View {
    enum Kind { case check, cross, square, chevron, down }
    var kind: Kind
    var size: CGFloat = 14

    var body: some View {
        Drawing(kind: kind)
            .stroke(style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    private struct Drawing: Shape {
        let kind: Kind

        func path(in r: CGRect) -> Path {
            var p = Path()
            func line(_ points: (CGFloat, CGFloat)...) {
                p.addLines(points.map { CGPoint(x: r.minX + r.width * $0.0 / 14, y: r.minY + r.height * $0.1 / 14) })
            }
            switch kind {
            case .check: line((2.5, 7.5), (5.5, 10.5), (11.5, 3.8))
            case .cross: line((3.2, 3.2), (10.8, 10.8)); line((10.8, 3.2), (3.2, 10.8))
            case .square:
                p.addRoundedRect(in: r.insetBy(dx: r.width * 0.25, dy: r.height * 0.25),
                                 cornerSize: CGSize(width: 1.5, height: 1.5))
            case .chevron: line((5, 2.5), (9.5, 7), (5, 11.5))
            case .down: line((2.5, 5), (7, 9.5), (11.5, 5))
            }
            return p
        }
    }
}

// MARK: - Asking first

/// Asks before a risky action, or whether Bubble may control the Mac. Only a deliberate press on a yes approves it.
struct ConfirmCard: View {
    private let request: ConfirmRequest
    private let stillWaits: Bool
    private let onAnswer: (Control.Answer) -> Void

    init(request: ConfirmRequest, stillWaits: Bool = false, onAnswer: @escaping (Control.Answer) -> Void) {
        self.request = request
        self.stillWaits = stillWaits
        self.onAnswer = onAnswer
    }

    var body: some View {
        // Any change to the question starts again, with a new wait and no answer.
        Question(request: request, stillWaits: stillWaits, onAnswer: onAnswer)
            .id([request.id, request.title, request.detail])
    }
}

/// Decides whether a press counts. A class, so two presses in the same moment can't both get through.
@MainActor private final class PressGate {
    static let wait: TimeInterval = 0.6
    private var shown: TimeInterval?
    private var pressed: TimeInterval?
    private var answered = false

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func appeared() { if shown == nil { shown = now } }

    /// Remember when the press really began. If the Mac was busy, that is earlier than now.
    func pressBegan() {
        if let event = NSApp.currentEvent, event.type == .leftMouseDown || event.type == .keyDown {
            pressed = event.timestamp
        } else {
            pressed = now
        }
    }

    func accept(_ yes: Bool) -> Bool {
        guard !answered else { return false }
        if yes {
            let began = pressed ?? now
            pressed = nil
            guard let shown, began - shown >= Self.wait else { return false }
        }
        answered = true
        return true
    }
}

private struct Question: View {
    let request: ConfirmRequest
    let stillWaits: Bool
    let onAnswer: (Control.Answer) -> Void
    @State private var gate = PressGate()
    @State private var armed = false
    @State private var answer: Control.Answer?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // In a low window the details get less room first; then all of the words scroll. The buttons never do.
        ViewThatFits(in: .vertical) {
            VStack(alignment: .leading, spacing: 12) { words(190); waiting; answers }
            VStack(alignment: .leading, spacing: 12) { words(90); waiting; answers }
            VStack(alignment: .leading, spacing: 12) {
                ScrollView { words(190) }.scrollIndicators(.visible).frame(minHeight: 40)
                // What matters most never scrolls away.
                Text(verbatim: "Scroll to read all of it." + (RiskRules.pays(request.title) ? " " + RiskRules.costs : ""))
                    .font(Theme.font(12, .bold)).foregroundStyle(Theme.ink)
                waiting
                answers
            }
        }
        .padding(16)
        .frame(maxWidth: 460, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line, lineWidth: 1).allowsHitTesting(false))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Bubble is asking")
        .transition(reduceMotion ? .opacity : .scale(scale: 0.96, anchor: .top).combined(with: .opacity))
        .onAppear {
            gate.appeared()
            AccessibilityNotification.Announcement("Bubble is asking. " + PlainText.oneLine(request.title)).post()
        }
        .task {
            try? await Task.sleep(for: .seconds(PressGate.wait))
            if !Task.isCancelled { withAnimation(.easeOut(duration: 0.15)) { armed = true } }
        }
    }

    /// A yes came too early, or while the question couldn't be seen.
    @ViewBuilder private var waiting: some View {
        if stillWaits, answer == nil {
            Text(verbatim: "I’m still waiting. " + (PayingYes.onlyClick ? "Press a button to answer." : "Press a button, or say or type yes now that you can read this."))
                .font(Theme.font(13, .bold)).foregroundStyle(Theme.accent).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The question and exactly what it is about.
    private func words(_ most: CGFloat) -> some View {
        let detail = PlainText.shown(request.detail)
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: PlainText.oneLine(request.title))
                    .font(Theme.font(15, .bold)).foregroundStyle(Theme.ink)
                    .accessibilityAddTraits(.isHeader)
                if request.forControl {
                    // Bubble's own words, so they need no box.
                    Text(verbatim: detail.text).font(Theme.font(13)).foregroundStyle(Theme.ink).lineSpacing(2)
                }
                Text(verbatim: request.forControl ? "You can switch this off in Settings." : note(detail))
                    .font(Theme.font(12)).foregroundStyle(Theme.soft)
            }
            .fixedSize(horizontal: false, vertical: true)
            if !request.forControl, !detail.text.isEmpty { DetailBox(text: detail.text, most: most) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Bubble's own words, always outside the box, so nothing in the box can pass for them.
    private func note(_ detail: (text: String, hidden: Bool)) -> String {
        if detail.text.isEmpty { return "There are no more details about this." }
        let origin = "Exactly what I’ll do. Some words may come from the page."
        return detail.hidden ? origin + " Hidden characters are shown as \(PlainText.marker)." : origin
    }

    private var answers: some View {
        ZStack {
            Group {
                if request.forControl {
                    // Side by side, or below each other in a narrow window.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { controlButtons }.frame(minWidth: 330)
                        VStack(spacing: 8) { controlButtons }
                    }
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { askButtons }.frame(minWidth: 330)
                        VStack(spacing: 8) { askButtons }
                    }
                }
            }
            .opacity(answer == nil ? 1 : 0)
            .disabled(answer != nil)
            .accessibilityHidden(answer != nil)
            if let answer {
                HStack(spacing: 8) {
                    Mark(kind: answer == .no ? .cross : .check)
                    Text(verbatim: words(for: answer)).font(Theme.font(13))
                }
                .foregroundStyle(Theme.soft)
                .frame(maxWidth: .infinity, alignment: .leading)
                .transition(reduceMotion ? .opacity : .offset(y: 6).combined(with: .opacity))
            }
        }
    }

    // "No" is first in line, so the keyboard reaches it before a yes.
    @ViewBuilder private var controlButtons: some View {
        noButton("No")
        yesButton("Just this time", .once, solid: false)
        yesButton("Always allow", .always, solid: true)
    }

    @ViewBuilder private var askButtons: some View {
        noButton("No, don’t")
        yesButton("Yes, do it", .once, solid: true)
        if !Allowed.alwaysAsks(request.title) { yesButton("Always allow", .always, solid: false) }
    }

    private func noButton(_ title: String) -> some View {
        Button(title) { give(.no) }
            .buttonStyle(AnswerButton(solid: false, ready: true))
            .inkFocus(4)
            .keyboardShortcut(.cancelAction)
    }

    private func yesButton(_ title: String, _ value: Control.Answer, solid: Bool) -> some View {
        Button(title) { give(value) }
            .buttonStyle(AnswerButton(solid: solid, ready: armed) { gate.pressBegan() })
            .inkFocus(4)
            .disabled(!armed)
    }

    private func words(for answer: Control.Answer) -> String {
        if answer == .no { return "You said no" }
        guard request.forControl else { return answer == .always ? "Always allowed: \(Allowed.kind(of: request.title))" : "You said yes" }
        return answer == .always ? "Always allowed" : "Allowed for this request"
    }

    private func give(_ a: Control.Answer) {
        guard gate.accept(a != .no) else { return }
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .morph) { answer = a }
        onAnswer(a)
    }
}

/// The exact details, as plain text. Long ones scroll, and always say when there is more.
private struct DetailBox: View {
    let text: String
    let most: CGFloat
    @State private var scroll = ScrollPosition()
    @State private var view = Reach()
    @State private var hover = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Reach: Equatable {
        var top: CGFloat = 0, page: CGFloat = 0, total: CGFloat = 0
        var overflows: Bool { page > 0 && total > page + 1 }
        var more: Bool { top + page < total - 2 }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                Text(verbatim: text)
                    .font(Theme.font(14)).foregroundStyle(Theme.ink).lineSpacing(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
            .scrollPosition($scroll)
            .onScrollGeometryChange(for: Reach.self) {
                Reach(top: $0.contentOffset.y, page: $0.containerSize.height, total: $0.contentSize.height)
            } action: { _, new in view = new }
            .frame(maxHeight: most)
            .fixedSize(horizontal: false, vertical: true)
            if view.overflows { more }
        }
        .background(Theme.paper)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.line, lineWidth: 1).allowsHitTesting(false))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Details, may include words from the page")
    }

    /// Stays in place at the end too, so the answers below never move under the pointer.
    private var more: some View {
        Button {
            withAnimation(reduceMotion ? nil : .morph) {
                scroll.scrollTo(y: min(view.top + view.page - 40, view.total - view.page))
            }
        } label: {
            HStack(spacing: 6) {
                Text(verbatim: view.more ? "There’s more below" : "That’s all of it")
                Mark(kind: view.more ? .down : .check, size: 10)
            }
            .font(Theme.font(12, view.more ? .bold : .medium))
            .foregroundStyle(view.more ? Theme.ink : Theme.soft)
            .frame(maxWidth: .infinity).frame(height: 32)
            .background(Theme.tint.opacity(hover && view.more ? 1 : 0.5))
            .overlay(alignment: .top) { Theme.line.frame(height: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(Squish(scale: 0.98))
        .disabled(!view.more)
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.14), value: hover)
        .accessibilityHint("Scrolls the details")
    }
}

/// Flat and quiet. The solid one stays grey until it is ready to be pressed.
private struct AnswerButton: ButtonStyle {
    let solid: Bool
    let ready: Bool
    var onPress: () -> Void = {}

    func makeBody(configuration: Configuration) -> some View {
        Face(style: self, configuration: configuration)
    }

    private struct Face: View {
        let style: AnswerButton
        let configuration: Configuration
        @State private var hover = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let dark = style.solid && style.ready
            let down = configuration.isPressed
            let shape = RoundedRectangle(cornerRadius: 4)
            configuration.label
                .font(Theme.font(13, .bold)).lineLimit(1)
                .foregroundStyle(dark ? Theme.onAccent : (style.ready ? Theme.ink : Theme.soft))
                .frame(maxWidth: .infinity).frame(height: 36)
                .background {
                    shape.fill(dark ? Theme.accent : Theme.tint)
                    shape.fill(dark ? Theme.onAccent : Theme.ink)
                        .opacity(style.ready && (hover || down) ? (dark ? 0.16 : 0.08) : 0)
                }
                .contentShape(shape)
                .scaleEffect(down && !reduceMotion ? 0.97 : 1)
                .animation(reduceMotion ? nil : .pop, value: down)
                .animation(.easeOut(duration: 0.14), value: hover)
                .onHover { hover = $0 }
                .onChange(of: down) { _, now in if now { style.onPress() } }
        }
    }
}

// MARK: - Other people's words

/// Text from outside, made safe to look at: characters that hide or reorder words are made visible.
private enum PlainText {
    static let marker = "▯"

    static func shown(_ raw: String) -> (text: String, hidden: Bool) {
        var out = String.UnicodeScalarView()
        var hidden = false, lines = 0, spaces = 0, accents = 0, marked = false
        let mark = marker.unicodeScalars.first!
        // One mark for a whole run of hidden characters, and for a gap or pile that would push the rest out of sight.
        func hide() { hidden = true; if !marked { out.append(mark); marked = true } }
        for c in raw.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars {
            let kind = c.properties.generalCategory
            switch c.value {
            case 0x0A, 0x0D, 0x0B, 0x0C, 0x85, 0x2028, 0x2029:
                lines += 1; spaces = 0; accents = 0
                if lines <= 3 { out.append("\n"); marked = false } else { hide() }
            // Needed inside emoji and some languages.
            case 0x200C, 0x200D, 0xFE0E, 0xFE0F: out.append(c)
            case _ where kind == .spaceSeparator || c.value == 0x09 || c.value == 0x2800:
                spaces += 1
                if c.value == 0x2800 { hide() } else if spaces <= 12 { out.append(c); if lines == 0 { marked = false } } else { hide() }
            default:
                if kind == .control || kind == .format || c.properties.isDefaultIgnorableCodePoint { hide(); continue }
                if kind == .nonspacingMark || kind == .enclosingMark {
                    accents += 1
                    if accents > 6 { hide(); continue }
                } else { accents = 0 }
                if marked, lines > 3 { out.append("\n") }
                lines = 0; spaces = 0; marked = false
                out.append(c)
            }
        }
        return (String(out).trimmingCharacters(in: .whitespacesAndNewlines), hidden)
    }

    static func oneLine(_ raw: String) -> String {
        shown(raw).text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
