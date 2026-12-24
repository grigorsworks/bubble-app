import SwiftUI

/// Wayzerr's look: warm dark greys, thin lines, small corners and one burnt orange. No stock system controls.
/// Corners: 4 for controls, 6 for cards, 8 for messages and the pill, 10 for the window. The numbers come from Wayzerr's claude.css.
enum Theme {
    static let paper = dynamic(0xFAF9F5, 0x1C1B1A)
    static let side = dynamic(0xF1EFE7, 0x141312)
    static let card = dynamic(0xF5F3EC, 0x232220)
    static let box = dynamic(0xFFFFFF, 0x252422)
    static let ink = dynamic(0x141413, 0xFAF9F5)
    static let soft = dynamic(0x5F5D56, 0xA3A197)
    /// Hairlines between things, and the slightly stronger edge round them.
    static let line = dynamic(0xE6E3D8, 0x2A2927)
    static let edge = dynamic(0xD8D4C6, 0x3A3935)
    /// The one main colour: buttons you are meant to press, and switches that are on.
    static let accent = dynamic(0xB85636, 0xB85636)
    static let onAccent = dynamic(0xFFFFFF, 0xFFFFFF)
    /// Its lighter sister, for icons and outlines.
    static let glow = dynamic(0xC6613F, 0xD97757)
    static let tint = dynamic(0xE6E3D8, 0x2A2927)
    static let raised = dynamic(0xEEECE3, 0x272624)
    /// What the user said.
    static let said = dynamic(0xE9E5D9, 0x323130)
    /// The chosen piece in a row of choices.
    static let picked = dynamic(0xFFFFFF, 0x323130)
    /// Tabs that aren't picked, and boxes that sit below the page.
    static let quiet = dynamic(0x4B4A45, 0xC9C7BD)
    static let tile = dynamic(0xFFFFFF, 0x141312)
    static let link = dynamic(0x9C4527, 0xE08A6D)
    static let ok = dynamic(0x15803D, 0x4ADE80)
    static let okEdge = dynamic(0xBCD8CA, 0x2B4A3A)
    /// The small API and CLOUD tags.
    static let apiInk = dynamic(0x1D4ED8, 0x7FB2FF)
    static let apiTint = dynamic(0xDFE5F2, 0x232B3A)
    static let cloudInk = dynamic(0x166534, 0x6EE7A8)
    static let cloudTint = dynamic(0xDBEADC, 0x223628)
    static let red = dynamic(0xB42318, 0xFF8A8A)
    /// The pill when it asks something: solid, black or white.
    static let solid = dynamic(0x18181B, 0xF1F1F3)
    static let onSolid = dynamic(0xFFFFFF, 0x111113)
    static let trackOff = dynamic(0xCDC9BA, 0x403F3B)
    static let knobOff = dynamic(0xFFFFFF, 0xC9C7BD)
    static let eyeOff = dynamic(0x5F5D56, 0x232220)

    static func font(_ size: CGFloat, _ weight: Weight = .medium) -> Font { .system(size: size, weight: weight == .medium ? .regular : .semibold) }
    enum Weight { case medium, bold }

    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { look in
            let hex = look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

/// The face of every card: flat, with a thin edge and no shadow.
struct CardFace: View {
    var body: some View { RoundedRectangle(cornerRadius: 6).fill(Theme.card).strokeBorder(Theme.line, lineWidth: 1) }
}

/// A flat key that gives a little when pressed.
struct KeyButton: ButtonStyle {
    enum Kind { case main, plain, danger }
    var kind: Kind = .plain

    func makeBody(configuration: Configuration) -> some View {
        Face(kind: kind, configuration: configuration)
    }

    private struct Face: View {
        let kind: Kind
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hover = false

        var body: some View {
            let down = configuration.isPressed
            let shape = RoundedRectangle(cornerRadius: 4)
            // A switched-off key goes flat grey, not see-through, so its word stays readable.
            let main = kind == .main && enabled
            configuration.label
                .font(Theme.font(13, .bold))
                .foregroundStyle(!enabled ? Theme.soft : (main ? Theme.onAccent : (kind == .danger ? Theme.red : Theme.ink)))
                .padding(.horizontal, 16).frame(minHeight: 36)
                .background {
                    shape.fill(main ? Theme.accent : Theme.tint)
                    // Hover is one small step: toward the text colour on the solid key, toward ink on the grey one.
                    shape.fill(main ? Theme.onAccent : Theme.ink)
                        .opacity(enabled && (hover || down) ? (main ? (down ? 0.2 : 0.1) : (down ? 0.11 : 0.06)) : 0)
                    shape.strokeBorder(Theme.edge, lineWidth: 1).opacity(main ? 0 : 1)
                }
                .overlay { FocusRing(radius: 4, on: focused) }
                .contentShape(shape)
                .scaleEffect(down && !reduceMotion ? 0.97 : 1)
                .onHover { hover = $0 }
                .animation(reduceMotion ? nil : .press(down), value: down)
                .animation(.tone, value: hover)
        }
    }
}

/// Bubble's own keyboard focus outline, grey but dark enough to see on paper and cards.
private struct FocusRing: View {
    let radius: CGFloat
    let on: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: radius + 3).strokeBorder(Theme.glow, lineWidth: 2)
            .padding(-3).opacity(on ? 1 : 0).allowsHitTesting(false)
    }
}

private struct InkFocus: ViewModifier {
    let radius: CGFloat
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content.focused($focused).focusEffectDisabled()
            .overlay { FocusRing(radius: radius, on: focused) }
    }
}

/// A small give when pressed, for things that are not full keys.
struct Squish: ButtonStyle {
    var scale: CGFloat = 0.92

    func makeBody(configuration: Configuration) -> some View {
        Face(scale: scale, configuration: configuration)
    }

    private struct Face: View {
        let scale: CGFloat
        let configuration: Configuration
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let down = configuration.isPressed
            configuration.label
                .scaleEffect(down && !reduceMotion ? scale : 1)
                .opacity(down && reduceMotion ? 0.7 : 1)
                .animation(reduceMotion ? nil : .press(down), value: down)
        }
    }
}

/// A row of small choices, instead of a pop-up menu. The one you pick changes at once; nothing slides.
struct Chips<Value: Hashable>: View {
    var label: String
    var options: [(Value, String)]
    @Binding var selection: Value
    @State var hovered: Value?
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    var body: some View {
        Flow(spacing: 8) {
            ForEach(options, id: \.0) { value, title in
                let on = selection == value
                let shape = RoundedRectangle(cornerRadius: 4)
                Button { withAnimation(reduceMotion ? nil : .pop) { selection = value } } label: {
                    Text(title).font(Theme.font(13, on ? .bold : .medium)).lineLimit(1)
                        .foregroundStyle(on || hovered == value ? Theme.ink : Theme.soft)
                        .padding(.horizontal, 14).frame(height: 32)
                        .background {
                            if on { shape.fill(Theme.picked).strokeBorder(Theme.edge, lineWidth: 1) }
                            else { shape.fill(hovered == value ? Theme.tint : Theme.tint.opacity(0.55)) }
                        }
                        .contentShape(shape)
                }
                .buttonStyle(Squish())
                .modifier(InkFocus(radius: 4))
                .onHover { inside in
                    if inside { hovered = value } else if hovered == value { hovered = nil }
                }
                .accessibilityLabel("\(label): \(title)")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .animation(.tone, value: hovered)
    }
}

/// Left to right, moving to a new line when the width runs out.
private struct Flow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, p) in zip(subviews, arrange(subviews, width: bounds.width).points) {
            view.place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: .unspecified)
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (points: [CGPoint], size: CGSize) {
        var points: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let s = view.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { x = 0; y += row + spacing; row = 0 }
            points.append(CGPoint(x: x, y: y))
            widest = max(widest, x + s.width)
            x += s.width + spacing
            row = max(row, s.height)
        }
        return (points, CGSize(width: widest, height: y + row))
    }
}

/// A switch with a little face on it that wakes up when it is on.
struct FaceToggle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration)
    }

    private struct Face: View {
        let configuration: Configuration
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hover = false

        var body: some View {
            Button { withAnimation(reduceMotion ? nil : .slide) { configuration.isOn.toggle() } } label: {
                HStack(spacing: 12) {
                    configuration.label.frame(maxWidth: .infinity, alignment: .leading)
                    track
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(Squish(scale: 0.98))
            .modifier(InkFocus(radius: 4))
            .onHover { hover = $0 }
            .accessibilityRepresentation {
                Toggle(isOn: configuration.$isOn) { configuration.label }
            }
        }

        private var track: some View {
            let on = configuration.isOn
            let shape = Capsule()
            // Track 44 x 26, knob 20 x 20, 3 pt clear on every side: the knob's centre moves 9 pt each way.
            return ZStack {
                shape.fill(on ? Theme.accent : Theme.trackOff)
                shape.fill(on ? Theme.onAccent : Theme.ink).opacity(hover ? 0.1 : 0)
                knob.offset(x: on ? 9 : -9)
            }
            .frame(width: 44, height: 26)
            .animation(reduceMotion ? nil : .slide, value: on)
            .animation(.tone, value: hover)
        }

        private var knob: some View {
            let on = configuration.isOn
            return HStack(spacing: 4) {
                ForEach(0..<2, id: \.self) { _ in
                    Capsule().fill(on ? Theme.accent : Theme.eyeOff).frame(width: on ? 2.5 : 4, height: on ? 7 : 2)
                }
            }
            .frame(width: 20, height: 20)
            .background {
                Circle().fill(on ? Theme.onAccent : Theme.knobOff)
                    .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
            }
        }
    }
}

extension View {
    /// Keyboard focus drawn Bubble's way, for custom buttons.
    func inkFocus(_ radius: CGFloat) -> some View { modifier(InkFocus(radius: radius)) }
}

extension View {
    /// Flat text box with a hairline that darkens while you type.
    func inkField() -> some View { modifier(InkField()) }
}

private struct InkField: ViewModifier {
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 4)
        content.textFieldStyle(.plain).font(Theme.font(13))
            .focused($focused)
            .padding(.horizontal, 12).frame(height: 36)
            .background(Theme.paper, in: shape)
            .overlay(shape.strokeBorder(focused ? Theme.glow.opacity(0.7) : Theme.edge, lineWidth: 1).allowsHitTesting(false))
            .contentShape(shape)
            .onTapGesture { focused = true }
            .animation(.tone, value: focused)
    }
}
