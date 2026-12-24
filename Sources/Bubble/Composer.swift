import SwiftUI

/// The message box. It grows from one line to six and then scrolls.
/// `onSend` is only called when there is something to send; the owner reads the text and clears it.
struct Composer: View {
    @Binding var text: String
    var busy: Bool
    var focused: FocusState<Bool>.Binding
    var onSend: () -> Void
    var onStop: () -> Void

    @State private var fieldHeight: CGFloat?
    @State private var moreAbove = false
    @State private var moreBelow = false
    @State private var finishingWord = false
    @State private var flipped = Date.distantPast
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(text: Binding<String>, busy: Bool, focused: FocusState<Bool>.Binding,
         onSend: @escaping () -> Void, onStop: @escaping () -> Void) {
        _text = text
        self.busy = busy
        self.focused = focused
        self.onSend = onSend
        self.onStop = onStop
    }

    private var hasText: Bool { text.contains { !$0.isWhitespace } }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4)
        HStack(alignment: .bottom, spacing: 4) {
            field
            MicButton(text: $text).frame(minHeight: 32)
            sendButton
        }
        .padding(.leading, 14).padding([.trailing, .vertical], 7)
        .background {
            shape.fill(enabled ? Theme.box : Theme.tint)
                .contentShape(shape)
                .onTapGesture { focused.wrappedValue = true }
                .pointerStyle(enabled ? .horizontalText : .default)
        }
        .overlay {
            shape.strokeBorder(focused.wrappedValue && enabled ? Theme.glow.opacity(0.7) : Theme.edge, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .animation(.pop, value: focused.wrappedValue)
        .animation(.tone, value: enabled)
        .onChange(of: busy) { flipped = .now }
        .onChange(of: focused.wrappedValue) { _, now in
            DispatchQueue.main.async {
                if now { keepDraft() }
                findHiddenLines()
            }
        }
        .onChange(of: text) { DispatchQueue.main.async { findHiddenLines() } }
        .onChange(of: fieldHeight) { DispatchQueue.main.async { findHiddenLines() } }
        .onReceive(NotificationCenter.default.publisher(for: NSView.boundsDidChangeNotification)) { note in
            // Every scrolling view in the app reports here; only the one around this text matters.
            guard focused.wrappedValue, let moved = note.object as? NSClipView, moved === editor?.superview else { return }
            DispatchQueue.main.async { findHiddenLines() }
        }
    }

    private var field: some View {
        TextField("Message", text: $text,
                  prompt: Text(busy ? "Add or change something" : "Ask for anything").foregroundStyle(Theme.soft),
                  axis: .vertical)
            .textFieldStyle(.plain).font(Theme.font(14)).lineLimit(1...6)
            .foregroundStyle(Theme.ink).tint(Theme.ink)
            .focused(focused)
            // "\u{3}" is Enter on the number pad.
            .onKeyPress(keys: [.return, "\u{3}"], phases: [.down, .repeat]) { press in
                // A half-typed Japanese or Chinese word keeps its Return, to finish the word.
                finishingWord = editor?.hasMarkedText() ?? false
                // Plain Return falls through to onSubmit.
                guard !finishingWord, !press.modifiers.isDisjoint(with: [.shift, .option]),
                      let editor else { return .ignored }
                editor.insertNewlineIgnoringFieldEditor(nil)
                return .handled
            }
            .onSubmit {
                if finishingWord { finishingWord = false } else { send() }
            }
            .accessibilityLabel("Message")
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                // The first size is simply taken; later ones glide.
                withAnimation(fieldHeight == nil || reduceMotion ? nil : .pop) { fieldHeight = height }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // The words stay with the top edge while the next line is uncovered below them.
            .frame(height: fieldHeight, alignment: .top)
            // Room for the caret, which stands just outside the first and last letters.
            .padding(.horizontal, 2)
            .mask { edges }
            .padding(.horizontal, -2)
            .padding(.vertical, 6)
            .frame(minHeight: 32)
    }

    /// Clips the words, and fades them where more lines wait above or below.
    private var edges: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(moreAbove ? 0.1 : 1), .black], startPoint: .top, endPoint: .bottom)
                .frame(height: 14)
            Color.black
            LinearGradient(colors: [.black, .black.opacity(moreBelow ? 0.1 : 1)], startPoint: .top, endPoint: .bottom)
                .frame(height: 14)
        }
        .animation(.tone, value: moreAbove)
        .animation(.tone, value: moreBelow)
    }

    private func findHiddenLines() {
        guard focused.wrappedValue, let editor, let window = editor.superview as? NSClipView else {
            // Without focus the box shows its first lines again.
            moreAbove = false
            if text.isEmpty { moreBelow = false }
            return
        }
        moreAbove = window.bounds.minY > 6
        moreBelow = window.bounds.maxY < editor.frame.maxY - 6
    }

    private var sendButton: some View {
        Button(action: press) {
            ZStack {
                if busy {
                    RoundedRectangle(cornerRadius: 2).frame(width: 11, height: 11)
                } else {
                    // The dart's weight sits left of its box, so it is nudged to look centred.
                    Icon(.send, size: 15).offset(x: -0.5)
                }
            }
            .frame(width: 32, height: 32)
        }
        .buttonStyle(ComposerKey())
        .disabled(!busy && !hasText)
        // Send and Stop simply change places.
        .transaction { $0.animation = nil }
        .help(busy ? "Stop. Return still sends what you type." : "Send (Return). Shift Return adds a line.")
        .accessibilityLabel(busy ? "Stop" : "Send")
    }

    private func press() {
        // The button has only just changed its meaning, so this click was meant for the old one:
        // a double click on Send must not stop the task it started.
        guard Date.now.timeIntervalSince(flipped) > 0.4 else { return }
        if busy { onStop() } else { send() }
    }

    private func send() {
        guard enabled, hasText else { return }
        onSend()
        focused.wrappedValue = true
    }

    /// The text view that is taking the typing.
    private var editor: NSTextView? {
        guard let view = NSApp.keyWindow?.firstResponder as? NSTextView, view.isFieldEditor else { return nil }
        return view
    }

    /// Focus selects everything, so the next letter would wipe a waiting draft. Put the caret at the end instead.
    private func keepDraft() {
        guard let editor, !text.isEmpty, editor.string == text, !editor.hasMarkedText() else { return }
        let length = (text as NSString).length
        guard editor.selectedRange() == NSRange(location: 0, length: length) else { return }
        editor.setSelectedRange(NSRange(location: length, length: 0))
        editor.scrollRangeToVisible(NSRange(location: length, length: 0))
    }
}

/// The solid key at the end of the box.
private struct ComposerKey: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

    private struct Face: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hover = false

        var body: some View {
            let down = configuration.isPressed
            let shape = RoundedRectangle(cornerRadius: 4)
            configuration.label
                .foregroundStyle(enabled ? Theme.onAccent : Theme.soft)
                .background {
                    shape.fill(enabled ? Theme.accent : Theme.tint)
                    shape.fill(Theme.onAccent).opacity(enabled && (hover || down) ? 0.18 : 0)
                }
                .contentShape(shape)
                .scaleEffect(down && !reduceMotion ? 0.92 : 1)
                .inkFocus(4)
                .onHover { hover = $0 }
                .animation(reduceMotion ? nil : .press(down), value: down)
                .animation(.tone, value: hover)
                .animation(.tone, value: enabled)
        }
    }
}
