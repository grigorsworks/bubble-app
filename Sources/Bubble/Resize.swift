import SwiftUI

/// Which sides of the window a grab moves.
struct Edges: OptionSet, Hashable {
    let rawValue: Int
    static let left = Edges(rawValue: 1), right = Edges(rawValue: 2), top = Edges(rawValue: 4), bottom = Edges(rawValue: 8)
}

/// The size sums, apart from any view. Points are measured from the top left of the screen.
enum SizeRules {
    /// Below this, names in Settings would be cut off.
    static let smallestWindow = CGSize(width: 800, height: 440)
    static let normalWindow = CGSize(width: 880, height: 600)
    static let scales: ClosedRange<CGFloat> = 0.75...1.75

    /// Whole points for the character, so it stays sharp and doesn't shimmer while it grows.
    static func scale(_ wanted: CGFloat) -> CGFloat {
        guard wanted.isFinite else { return 1 }
        return (min(max(wanted, scales.lowerBound), scales.upperBound) * 60).rounded() / 60
    }

    /// The pill's words stop shrinking at 10.5 points; smaller is hard to read.
    static func pillScale(_ scale: CGFloat) -> CGFloat { max(scale, 0.875) }

    /// No smaller than the smallest window and no larger than the room there is. A small screen wins.
    static func window(_ wanted: CGSize, room: CGSize) -> CGSize {
        let wanted = wanted.width.isFinite && wanted.height.isFinite ? wanted : normalWindow
        return CGSize(width: min(max(wanted.width, smallestWindow.width), room.width),
                      height: min(max(wanted.height, smallestWindow.height), room.height))
    }

    /// The window after its edges were dragged by `by`. The sides that aren't held never move.
    static func resize(_ start: CGRect, _ edges: Edges, by: CGSize, in room: CGRect) -> CGRect {
        let least = window(.zero, room: room.size)
        // A window that already hangs over the Dock doesn't jump when it is grabbed.
        let ends = room.union(start)
        var (x0, x1, y0, y1) = (start.minX, start.maxX, start.minY, start.maxY)
        if edges.contains(.left) { x0 = low(x0 + by.width, other: x1, least: least.width, most: room.width, end: ends.minX) }
        else if edges.contains(.right) { x1 = -low(-x1 - by.width, other: -x0, least: least.width, most: room.width, end: -ends.maxX) }
        if edges.contains(.top) { y0 = low(y0 + by.height, other: y1, least: least.height, most: room.height, end: ends.minY) }
        else if edges.contains(.bottom) { y1 = -low(-y1 - by.height, other: -y0, least: least.height, most: room.height, end: -ends.maxY) }
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// Where the lower side of a stretch may go, with its other side fixed.
    private static func low(_ wanted: CGFloat, other: CGFloat, least: CGFloat, most: CGFloat, end: CGFloat) -> CGFloat {
        min(max(wanted, end, other - most), other - least)
    }

    /// The size that keeps the pill's corner under the mouse. `from` and `to` are measured from the point that
    /// stays put, which everything grows away from.
    static func scale(_ start: CGFloat, from: CGPoint, to: CGPoint) -> CGFloat {
        let length = from.x * from.x + from.y * from.y
        guard length > 1 else { return start }
        return scale(start * (from.x * to.x + from.y * to.y) / length)
    }
}

/// Invisible grips round the open window: 5 pt outside it and 3 inside, a little more at the corners.
/// That is less than the margin of any button, and thin enough to leave scrolling alone.
struct WindowEdges: View {
    var model: BubbleModel
    @State private var start: CGRect?
    @State private var lastClick = Date.distantPast
    @GestureState private var held = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let inside: CGFloat = 3, corner: CGFloat = 9

    var body: some View {
        let out = BubbleModel.windowGrab, side = out + Self.inside, corner = out + Self.corner
        let r = model.openRect.insetBy(dx: -out, dy: -out)
        ZStack {
            grip(.top, .top, r.width, side, r.midX, r.minY + side / 2)
            grip(.bottom, .bottom, r.width, side, r.midX, r.maxY - side / 2)
            grip(.left, .leading, side, r.height, r.minX + side / 2, r.midY)
            grip(.right, .trailing, side, r.height, r.maxX - side / 2, r.midY)
            grip([.top, .left], .topLeading, corner, corner, r.minX + corner / 2, r.minY + corner / 2)
            grip([.top, .right], .topTrailing, corner, corner, r.maxX - corner / 2, r.minY + corner / 2)
            grip([.bottom, .left], .bottomLeading, corner, corner, r.minX + corner / 2, r.maxY - corner / 2)
            grip([.bottom, .right], .bottomTrailing, corner, corner, r.maxX - corner / 2, r.maxY - corner / 2)
        }
        .accessibilityHidden(true)
        // Also when the drag is cut short.
        .onChange(of: held) { _, down in if !down { DispatchQueue.main.async { finish() } } }
        .onDisappear { finish() }
    }

    private func grip(_ edges: Edges, _ side: FrameResizePosition, _ width: CGFloat, _ height: CGFloat,
                      _ x: CGFloat, _ y: CGFloat) -> some View {
        Color.clear.contentShape(Rectangle())
            .frame(width: width, height: height)
            .pointerStyle(.frameResize(position: side))
            .gesture(drag(edges))
            .position(x: x, y: y)
    }

    private func drag(_ edges: Edges) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($held) { _, down, _ in down = true }
            .onChanged { g in
                guard model.isOpen, start != nil || hypot(g.translation.width, g.translation.height) >= 2 else { return }
                let from = start ?? model.openRect
                start = from
                model.setWindow(SizeRules.resize(from, edges, by: g.translation, in: model.room))
            }
            .onEnded { _ in
                if start != nil { finish(); return }
                if -lastClick.timeIntervalSinceNow < NSEvent.doubleClickInterval {
                    lastClick = .distantPast
                    withAnimation(reduceMotion ? nil : .morph) { model.resetWindow() }
                } else { lastClick = Date() }
            }
    }

    private func finish() {
        guard start != nil else { return }
        start = nil
        model.saveWindow()
    }
}

/// The small arc in the pill's bottom right corner. It shows with the mouse over Bubble.
struct PillGrip: View {
    var ink: Color
    /// The pill's own scale; its corner is 8 points at 1.
    var scale: CGFloat
    /// Called while the corner is dragged; true at the end.
    var drag: (Bool) -> Void
    var reset: () -> Void
    @State private var over = false
    @State private var moved = false
    @State private var lastClick = Date.distantPast
    @GestureState private var held = false

    var body: some View {
        // Fits between the pill's edge and the three dots.
        Path { p in
            p.addArc(center: CGPoint(x: 6 * scale, y: 8 * scale), radius: 4.5 * scale,
                     startAngle: .degrees(5), endAngle: .degrees(85), clockwise: false)
        }
        .stroke(ink.opacity(over || held ? 0.9 : 0.4), style: StrokeStyle(lineWidth: 1.5 * scale, lineCap: .round))
        .frame(width: 14 * scale, height: 16 * scale)
        .animation(.tone, value: over)
        .contentShape(Rectangle())
        .onHover { over = $0 }
        .pointerStyle(.frameResize(position: .bottomTrailing))
        .help("Drag to resize, double-click for normal size")
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($held) { _, down, _ in down = true }
            .onChanged { g in
                guard moved || hypot(g.translation.width, g.translation.height) >= 2 else { return }
                moved = true
                drag(false)
            }
            .onEnded { _ in
                if moved { finish() }
                else if -lastClick.timeIntervalSinceNow < NSEvent.doubleClickInterval { lastClick = .distantPast; reset() }
                else { lastClick = Date() }
            })
        .onChange(of: held) { _, down in if !down { DispatchQueue.main.async { finish() } } }
        .accessibilityHidden(true)  // Settings has the same choice.
    }

    private func finish() {
        guard moved else { return }
        moved = false
        drag(true)
    }
}

/// Both sizes, for the Settings page.
struct SizeCard: View {
    var model: BubbleModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let choices: [(CGFloat, String)] = [(0.75, "Small"), (1, "Normal"), (1.35, "Large"), (1.75, "Extra large")]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Bubble's size")
                    Spacer(minLength: 12)
                    Text("\(Int((model.scale * 100).rounded()))%").foregroundStyle(Theme.soft).monospacedDigit()
                }
                .accessibilityElement(children: .combine)
                Chips(label: "Bubble's size", options: Self.choices,
                      selection: Binding(get: { model.scale }, set: { model.setScale($0); model.saveScale() }))
                hint("You can also drag the corner of its pill.")
            }
            Theme.line.frame(height: 1)
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Window size")
                    hint("Drag any edge or corner. Double-click one to go back to normal.")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button("Reset") { withAnimation(reduceMotion ? nil : .morph) { model.resetWindow() } }
                    .buttonStyle(KeyButton()).inkFocus(4)
                    .disabled(model.windowSize == nil)
                    .accessibilityLabel("Reset window size")
            }
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background { CardFace() }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(Theme.font(12)).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true)
    }
}
