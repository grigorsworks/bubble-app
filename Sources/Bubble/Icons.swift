import SwiftUI

/// Bubble's own icons: one family on a 24 by 24 grid, a single even stroke, round ends and soft corners.
struct Glyph: Shape {
    enum Kind: CaseIterable {
        case plus, close, send, settings, chat, mainChat, bin
        case dots, pin, pencil
        case stop, microphone, search, trash, copy, check, warning, arrowDown, key, terminal
        case gear, sparkle, sun, shield, download, chevron

        /// Solid shapes, so they read as a control and not as an empty box.
        var isFilled: Bool { self == .stop || self == .dots }
    }
    var kind: Kind

    func path(in r: CGRect) -> Path {
        /// A point on the 24 by 24 grid.
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: r.minX + r.width * x / 24, y: r.minY + r.height * y / 24)
        }
        var p = Path()
        func move(_ x: CGFloat, _ y: CGFloat) { p.move(to: at(x, y)) }
        func to(_ x: CGFloat, _ y: CGFloat) { p.addLine(to: at(x, y)) }
        func line(_ points: (CGFloat, CGFloat)...) { p.addLines(points.map { at($0.0, $0.1) }) }
        /// A rounded turn: heading for the corner (cx, cy), ending at (x, y).
        func turn(_ x: CGFloat, _ y: CGFloat, _ cx: CGFloat, _ cy: CGFloat) {
            p.addQuadCurve(to: at(x, y), control: at(cx, cy))
        }
        func circle(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) {
            let c = at(x, y), w = r.width * radius / 24
            p.addEllipse(in: CGRect(x: c.x - w, y: c.y - w, width: w * 2, height: w * 2))
        }
        func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat) {
            let o = at(x, y), k = r.width / 24
            p.addRoundedRect(in: CGRect(x: o.x, y: o.y, width: width * k, height: height * k),
                             cornerSize: CGSize(width: radius * k, height: radius * k), style: .continuous)
        }
        /// A round speech bubble with a small tail at the bottom left.
        func speech() {
            move(3.75, 20.25)
            turn(5.04, 16.9, 5.1, 19)
            p.addArc(center: at(12, 12), radius: r.width * 8.5 / 24,
                     startAngle: .degrees(145), endAngle: .degrees(475), clockwise: false)
            turn(3.75, 20.25, 6.4, 20.8)
            p.closeSubpath()
        }

        switch kind {
        case .plus:
            line((12, 4.5), (12, 19.5))
            line((4.5, 12), (19.5, 12))
        case .close:
            line((6, 6), (18, 18))
            line((18, 6), (6, 18))
        case .send:
            // A folded paper dart.
            move(5.6, 4.6); to(19.6, 11)
            turn(19.6, 13, 21.6, 12)
            to(5.6, 19.4)
            turn(4.2, 18.1, 3.6, 20.2)
            to(6.8, 12); to(4.2, 5.9)
            turn(5.6, 4.6, 3.6, 3.8)
            p.closeSubpath()
            line((6.8, 12), (12.5, 12))
        case .settings:
            // Two sliders with ring knobs.
            line((4, 7.5), (5.5, 7.5)); line((12.5, 7.5), (20, 7.5))
            circle(9, 7.5, 3)
            line((4, 16.5), (11.5, 16.5)); line((18.5, 16.5), (20, 16.5))
            circle(15, 16.5, 3)
        case .chat:
            speech()
        case .mainChat:
            // The same bubble, awake.
            speech()
            line((9.5, 10.25), (9.5, 13)); line((14.5, 10.25), (14.5, 13))
        case .bin, .trash:
            line((4, 6.5), (20, 6.5))
            move(9, 6.5); to(9, 5.5); turn(10.75, 3.75, 9, 3.75)
            to(13.25, 3.75); turn(15, 5.5, 15, 3.75); to(15, 6.5)
            move(6, 6.5); to(6.9, 18); turn(9.1, 20.25, 7.1, 20.25)
            to(14.9, 20.25); turn(17.1, 18, 16.9, 20.25); to(18, 6.5)
        case .dots:
            circle(5, 12, 1.25); circle(12, 12, 1.25); circle(19, 12, 1.25)
        case .pin:
            // A drawing pin, seen from the side.
            move(8.5, 3.75); to(15.5, 3.75)
            move(9.75, 3.75); to(9.75, 9.5); turn(6, 14.75, 6, 11.25); to(18, 14.75)
            turn(14.25, 9.5, 18, 11.25); to(14.25, 3.75)
            line((12, 14.75), (12, 20.5))
        case .pencil:
            move(4.25, 19.75); to(5.25, 15.25); to(15.75, 4.75); turn(18.25, 4.75, 17, 3.5)
            to(19.25, 5.75); turn(19.25, 8.25, 20.5, 7); to(8.75, 18.75); p.closeSubpath()
            line((13.75, 6.75), (17.25, 10.25))
        case .stop:
            box(6.5, 6.5, 11, 11, 3.25)
        case .microphone:
            box(9, 3.25, 6, 11.5, 3)
            move(5.75, 11.5)
            p.addCurve(to: at(12, 18), control1: at(5.75, 15.1), control2: at(8.55, 18))
            p.addCurve(to: at(18.25, 11.5), control1: at(15.45, 18), control2: at(18.25, 15.1))
            line((12, 18), (12, 20.75))
        case .search:
            circle(10.5, 10.5, 6.5)
            line((15.3, 15.3), (20, 20))
        case .copy:
            box(9, 9, 11, 11, 3)
            // The sheet behind shows only where the front one doesn't cover it.
            move(5.5, 15); turn(4, 13.25, 4, 15)
            to(4, 7); turn(7, 4, 4, 4)
            to(13.25, 4); turn(15, 5.5, 15, 4)
        case .check:
            line((4.75, 12.75), (9.75, 17.5), (19.25, 7))
        case .warning:
            move(10.3, 5)
            turn(13.7, 5, 12, 2.6)
            to(20.7, 17)
            turn(19, 20, 22.2, 20)
            to(5, 20)
            turn(3.3, 17, 1.8, 20)
            p.closeSubpath()
            line((12, 9.5), (12, 13.25))
            line((12, 16.5), (12, 16.55))
        case .arrowDown:
            line((12, 4.5), (12, 19.25))
            line((6, 13.25), (12, 19.25), (18, 13.25))
        case .key:
            circle(8.5, 15.5, 4.75)
            line((11.9, 12.1), (19.75, 4.25))
            line((16.25, 7.75), (19, 10.5))
        case .gear:
            circle(12, 12, 2.75); circle(12, 12, 6.5)
            line((12, 2.75), (12, 5.5)); line((12, 18.5), (12, 21.25))
            line((2.75, 12), (5.5, 12)); line((18.5, 12), (21.25, 12))
            line((5.5, 5.5), (7.4, 7.4)); line((16.6, 16.6), (18.5, 18.5))
            line((18.5, 5.5), (16.6, 7.4)); line((7.4, 16.6), (5.5, 18.5))
        case .sparkle:
            move(10.5, 4); turn(17.5, 11.5, 11.5, 10.5); turn(10.5, 19, 11.5, 12.5)
            turn(3.5, 11.5, 9.5, 12.5); turn(10.5, 4, 9.5, 10.5)
            line((18.5, 3.5), (18.5, 8)); line((16.25, 5.75), (20.75, 5.75))
        case .sun:
            circle(12, 12, 4)
            line((12, 2.75), (12, 4.75)); line((12, 19.25), (12, 21.25))
            line((2.75, 12), (4.75, 12)); line((19.25, 12), (21.25, 12))
            line((5.5, 5.5), (6.9, 6.9)); line((17.1, 17.1), (18.5, 18.5))
            line((18.5, 5.5), (17.1, 6.9)); line((6.9, 17.1), (5.5, 18.5))
        case .shield:
            move(12, 3); to(19.5, 6); to(19.5, 11.5)
            turn(12, 21, 19.5, 18); turn(4.5, 11.5, 4.5, 18)
            to(4.5, 6); p.closeSubpath()
            line((8.75, 11.75), (11, 14), (15.5, 9.5))
        case .download:
            line((12, 4), (12, 14.75))
            line((7.25, 10), (12, 14.75), (16.75, 10))
            line((4.75, 19.75), (19.25, 19.75))
        case .chevron:
            line((9, 5), (16, 12), (9, 19))
        case .terminal:
            box(3, 4.5, 18, 15, 4)
            line((7.25, 9), (10.25, 12), (7.25, 15))
            line((12.75, 15), (16.5, 15))
        }
        return p
    }
}

/// A glyph at a given size, in the current colour.
struct Icon: View {
    var kind: Glyph.Kind
    var size: CGFloat

    init(_ kind: Glyph.Kind, size: CGFloat = 16) {
        self.kind = kind
        self.size = size
    }

    var body: some View {
        // 1.3 pt at 12, 1.5 at 14, 1.8 at 18: a touch heavier when small, so the family looks one weight.
        let stroke = StrokeStyle(lineWidth: max(1.25, size * 0.085 + 0.3), lineCap: .round, lineJoin: .round)
        Glyph(kind: kind)
            .stroke(style: stroke)
            .background { if kind.isFilled { Glyph(kind: kind).fill() } }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
