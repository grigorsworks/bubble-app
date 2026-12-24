import SwiftUI

/// What an empty chat shows: a few things to try, or a way to connect an AI first.
/// The pieces arrive one after another, once, and then stay still.
struct WelcomeView: View {
    var connected: Bool
    /// Puts an example in the message box. It does not send it.
    var onPick: (String) -> Void
    var onConnect: () -> Void

    @State private var arrived = false
    @State private var hovered: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(connected: Bool, onPick: @escaping (String) -> Void, onConnect: @escaping () -> Void) {
        self.connected = connected
        self.onPick = onPick
        self.onConnect = onConnect
    }

    /// Each one shows a different thing Bubble does: reading, browsing, typing, clicking.
    private static let examples: [(WelcomeGlyph.Kind, String)] = [
        (.screen, "Explain what’s on my screen"),
        (.globe, "Open YouTube and find calm piano music"),
        (.pencil, "Write a friendly reply to the open message"),
        (.pointer, "Open Settings and show how full my Mac is"),
    ]

    var body: some View {
        // Centred when there is room; scrolls, rather than clips, in a short window.
        GeometryReader { space in
            ScrollView {
                Group {
                    if connected { ready } else { notReady }
                }
                .transition(.opacity)
                .frame(maxWidth: 420)
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: space.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .foregroundStyle(Theme.ink)
        .animation(.easeOut(duration: 0.2), value: connected)
        .onAppear { arrived = true }
    }

    // MARK: Connected

    private var ready: some View {
        VStack(spacing: 0) {
            title("What can I do for you?").entrance(arrived)
            line("Type it or say it. Here are a few to try.")
                .padding(.top, 4).entrance(arrived)

            VStack(spacing: 0) {
                ForEach(Array(Self.examples.enumerated()), id: \.offset) { index, example in
                    VStack(spacing: 0) {
                        // Hairlines start under the words, not under the icons.
                        if index > 0 {
                            // Gone next to the hovered row, so its grey shape stays clean.
                            Theme.line.opacity(hovered == index || hovered == index - 1 ? 0 : 0.6)
                                .frame(height: 1).padding(.leading, 44).padding(.trailing, 12)
                        }
                        ExampleRow(glyph: example.0, text: example.1, hover: hovered == index) { inside in
                            if inside { hovered = index } else if hovered == index { hovered = nil }
                        } action: {
                            onPick(example.1)
                        }
                    }
                    .entrance(arrived)
                }
            }
            .padding(4)
            .background {
                CardFace()
                    .entrance(arrived)
            }
            .overlay {
                Color.clear
                    .allowsHitTesting(false)
                    .entrance(arrived)
            }
            .padding(.top, 28)
        }
    }

    // MARK: Not connected

    private var notReady: some View {
        VStack(spacing: 0) {
            WelcomeGlyph(kind: .plug)
                .stroke(style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
                .frame(width: 26, height: 26)
                .frame(width: 56, height: 56)
                .background(Theme.tint.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                .accessibilityHidden(true)
                .entrance(arrived)
            title("Bubble needs an AI first").padding(.top, 20).entrance(arrived)
            line("It can’t answer or do anything until one is connected.")
                .padding(.top, 8).entrance(arrived)
            Button("Connect an AI", action: onConnect)
                .buttonStyle(ConnectStyle())
                .inkFocus(4)
                .padding(.top, 24)
                .entrance(arrived)
        }
    }

    // MARK: Words

    private func title(_ text: String) -> some View {
        Text(text).font(Theme.font(24, .bold))
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    private func line(_ text: String) -> some View {
        Text(text).font(Theme.font(14)).foregroundStyle(Theme.soft)
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
    }
}

/// One example. A press puts it in the message box.
private struct ExampleRow: View {
    var glyph: WelcomeGlyph.Kind
    var text: String
    var hover: Bool
    var onHover: (Bool) -> Void
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                icon(glyph)
                    .foregroundStyle(hover ? Theme.ink : Theme.soft)
                    .frame(width: 20)
                Text(text).font(Theme.font(14))
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(minHeight: 44)
            .background(Theme.tint.opacity(hover ? 0.55 : 0), in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(Squish(scale: 0.98))
        .inkFocus(4)
        .onHover(perform: onHover)
        .help("Put this in the message box")
        .accessibilityLabel("Example: \(text)")
        .accessibilityHint("Puts it in the message box without sending it")
    }

    private func icon(_ kind: WelcomeGlyph.Kind) -> some View {
        WelcomeGlyph(kind: kind)
            .stroke(style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
            .frame(width: 17, height: 17)
            .accessibilityHidden(true)
    }
}

/// The one solid button: fades a little on hover, gives a little when pressed.
private struct ConnectStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration)
    }

    private struct Face: View {
        let configuration: Configuration
        @State private var hover = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let down = configuration.isPressed
            configuration.label
                .font(Theme.font(14, .bold))
                .foregroundStyle(Theme.onAccent)
                .padding(.horizontal, 24).frame(minHeight: 40)
                .background(Theme.accent.opacity(down ? 0.72 : (hover ? 0.85 : 1)),
                            in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
                .scaleEffect(down && !reduceMotion ? 0.97 : 1)
                .onHover { hover = $0 }
                .animation(reduceMotion ? nil : .press(down), value: down)
                .animation(.tone, value: hover)
        }
    }
}

/// Icons for this screen only, drawn like the ones in `Glyph`: a round-ended stroke on a 24 grid.
private struct WelcomeGlyph: Shape {
    enum Kind { case screen, globe, pencil, pointer, drop, plug }
    var kind: Kind

    func path(in r: CGRect) -> Path {
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: r.minX + r.width * x / 24, y: r.minY + r.height * y / 24)
        }
        var p = Path()
        func line(_ points: (CGFloat, CGFloat)...) { p.addLines(points.map { at($0.0, $0.1) }) }
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
            CGRect(origin: at(x, y), size: CGSize(width: r.width * w / 24, height: r.height * h / 24))
        }
        func round(_ rect: CGRect, _ radius: CGFloat) {
            let c = r.width * radius / 24
            p.addRoundedRect(in: rect, cornerSize: CGSize(width: c, height: c))
        }

        switch kind {
        case .screen:
            round(box(3, 4, 18, 13), 3.5)
            line((8.5, 21), (15.5, 21))
        case .globe:
            p.addEllipse(in: box(3, 3, 18, 18))
            p.addEllipse(in: box(8, 3, 8, 18))
            line((3.5, 12), (20.5, 12))
        case .pencil:
            line((4, 20), (5, 15.5), (16, 4.5), (19.5, 8), (8.5, 19))
            p.closeSubpath()
            line((13.5, 7), (17, 10.5))
        case .pointer:
            line((5, 4), (19.5, 10), (13, 12.5), (10.5, 19.5))
            p.closeSubpath()
            line((13, 12.5), (19, 19))
        case .drop:
            // Down into the message box.
            line((12, 4), (12, 17))
            line((6.5, 11.5), (12, 17), (17.5, 11.5))
            line((6, 21), (18, 21))
        case .plug:
            line((9, 3), (9, 8))
            line((15, 3), (15, 8))
            p.move(to: at(6, 8))
            p.addLine(to: at(18, 8))
            p.addLine(to: at(18, 10))
            p.addCurve(to: at(6, 10), control1: at(18, 19), control2: at(6, 19))
            p.closeSubpath()
            line((12, 17), (12, 21))
        }
        return p
    }
}

/// Fades and rises into place, together with the rest of the page. Reduce Motion only fades.
private struct Entrance: ViewModifier {
    var arrived: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(arrived ? 1 : 0)
            .offset(y: arrived || reduceMotion ? 0 : 6)
            .animation(reduceMotion ? .easeOut(duration: 0.18) : .enter, value: arrived)
    }
}

private extension View {
    func entrance(_ arrived: Bool) -> some View {
        modifier(Entrance(arrived: arrived))
    }
}
