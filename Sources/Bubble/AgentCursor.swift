import AppKit
import SwiftUI

/// Bubble's own pointer, drawn over everything. It shows where Bubble acts and can circle something
/// with a short note. It only draws: the real mouse, the keyboard and the focus are never touched.
///
/// Points and rects are global screen points from the top left of the main display, the same as
/// CGEvent and accessibility use. Inside this file everything is AppKit's way up (from the bottom).
@MainActor
final class AgentCursor {
    static let shared = AgentCursor()

    /// Where the pointer flies out from when it was hidden, for example the bubble. Without it,
    /// it slides in from just beside its first target.
    var home: (() -> Home?)?
    /// The middle of the logo, and how many points one unit of its drawing is.
    struct Home { var middle: CGPoint, unit: CGFloat }
    /// Where the pointer is wanted while it still comes off the ring.
    private var heading: CGPoint?
    /// On its way back to the ring.
    private var homing = false

    private var overlays: [CGDirectDisplayID: Overlay] = [:]
    /// Where the pointer is, or is heading. Nil while hidden.
    private var tip: CGPoint?
    private var marked = false
    /// Notes Bubble has put on the screen. They stay when the pointer goes home.
    private var pinned = 0
    /// True while the pointer is held down for a drag.
    private var held = false
    /// Goes up whenever something is shown, so an older fade-out never removes it.
    private var turn = 0
    private var screenWatch: Any?
    /// The pointer stepping out of the logo. Newer places wait for it instead of starting it again, so it always gets out.
    private var leaving: Task<Void, Never>?
    /// True during a call: the pointer then rests where it was last, and goes home when the call is over.
    var stays = false

    private var calm: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    // MARK: What it can do

    /// Flies to the point and returns on arrival.
    func move(to point: CGPoint) async { await travel(to: point, straight: false) }

    /// Holds the pointer down, if it is not already, and drags it to the point in a straight line.
    /// It stays down until `release()`.
    func drag(to point: CGPoint) async { await travel(to: point, straight: true) }

    /// Lets go after a drag.
    func release() {
        guard held else { return }
        held = false
        for overlay in overlays.values { overlay.stage.hold(false, calm: calm) }
    }

    private func travel(to point: CGPoint, straight: Bool) async {
        guard point.x.isFinite, point.y.isFinite, let target = flipped(point) else { return }
        refresh()
        var arriving = tip == nil
        var start = position ?? home?().flatMap { flipped($0.middle) } ?? CGPoint(x: target.x + 64, y: target.y - 76)
        heading = target
        if arriving, homing, let now = drawn {
            // It was on its way home: it turns round where it is.
            homing = false
            start = now
            arriving = false
        } else if arriving, leaving == nil, !calm, !straight, home?() != nil {
            // The blue circle slips off the ring and turns into the pointer on the way.
            leaving = Task { await stepOut() }
        } else if arriving, leaving == nil, !calm, home != nil { SaturnPlop.shared.gone() }
        if let leaving {
            await leaving.value
            // A newer place took over, or it was hidden again in the meantime.
            guard !Task.isCancelled, let now = position else { return }
            start = now
            arriving = false
        }
        let flight = Flight(from: start, to: target, calm: calm, straight: straight)
        tip = target
        turn += 1
        if straight, !held {
            held = true
            for overlay in overlays.values { overlay.stage.hold(true, calm: calm) }
        }
        guard arriving || flight.distance >= 1 else { return }

        let area = flight.path.boundingBoxOfPath.insetBy(dx: -Pointer.side, dy: -Pointer.side)
        for overlay in overlays.values {
            // Every screen flies the same path, so the pointer crosses from one to the next.
            let passes = overlay.panel.frame.intersects(area)
            if passes { overlay.show() }
            guard passes || overlay.panel.isVisible else { continue }
            overlay.stage.fly(flight, origin: overlay.panel.frame.origin, fadeIn: arriving)
        }
        CATransaction.flush()
        try? await Task.sleep(for: .seconds(flight.duration), tolerance: .milliseconds(4))
    }

    /// A place on Saturn's ring on the screen, y up.
    private func ring(_ angle: Double, _ logo: Home) -> CGPoint {
        let p = SaturnCharacter.place(angle, SaturnPlop.shared.pose)
        return flipped(CGPoint(x: logo.middle.x + p.x * logo.unit, y: logo.middle.y + p.y * logo.unit)) ?? .zero
    }

    /// How the circle moves on the ring at an angle.
    private func ringMotion(_ angle: Double, _ speed: Double, _ logo: Home) -> Motion {
        let h = 0.01, p = ring(angle, logo), n = ring(angle + h, logo), l = ring(angle - h, logo)
        return Motion(at: p, speed: CGPoint(x: (n.x - l.x) / (2 * h) * speed, y: (n.y - l.y) / (2 * h) * speed),
                      pull: CGPoint(x: (n.x + l.x - 2 * p.x) / (h * h) * speed * speed, y: (n.y + l.y - 2 * p.y) / (h * h) * speed * speed))
    }

    private func stepOut() async {
        await SaturnPlop.shared.ready()
        guard !Task.isCancelled, let logo = home?(), let goal = heading else { return }
        let end = CGPoint(x: goal.x - Being.tip.x, y: goal.y + Being.tip.y)
        let flight = Glide(from: ringMotion(SaturnPlop.shared.orbit, SaturnPlop.shared.speed, logo), to: .still(end), unit: logo.unit, out: true)
        let xs = flight.steps.map(\.tip.x), ys = flight.steps.map(\.tip.y)
        let area = CGRect(x: xs.min() ?? 0, y: ys.min() ?? 0, width: (xs.max() ?? 0) - (xs.min() ?? 0), height: (ys.max() ?? 0) - (ys.min() ?? 0))
            .insetBy(dx: -Pointer.side, dy: -Pointer.side)
        tip = goal
        turn += 1
        for overlay in overlays.values where overlay.panel.frame.intersects(area) {
            overlay.show()
            overlay.stage.glide(flight, origin: overlay.panel.frame.origin)
        }
        SaturnPlop.shared.left()
        CATransaction.flush()
        try? await Task.sleep(for: .seconds(flight.duration))
        if !Task.isCancelled { leaving = nil }
    }

    /// Dips the pointer and sends out one ripple. Returns when the pointer is down, which is the
    /// moment to click; the ripple finishes by itself.
    func press() async {
        guard tip != nil else { return }
        for overlay in overlays.values where overlay.panel.isVisible { overlay.stage.press(calm: calm) }
        CATransaction.flush()
        try? await Task.sleep(for: .seconds(Stage.pressDown), tolerance: .milliseconds(4))
    }

    /// Draws a soft outline round the rect, with a short note beside it. Replaces the last one.
    func highlight(_ rect: CGRect, note: String?) {
        let r = rect.standardized
        guard r.minX.isFinite, r.minY.isFinite, r.width.isFinite, r.height.isFinite,
              let corner = flipped(CGPoint(x: r.minX, y: r.maxY)) else { return }
        refresh()
        let area = CGRect(origin: corner, size: r.size)
        guard let (overlay, screen) = bestScreen(for: area) else { clear(); return }
        for other in overlays.values where other !== overlay { other.stage.unmark() }

        let origin = overlay.panel.frame.origin
        turn += 1
        marked = true
        overlay.show()
        overlay.stage.mark(area.offsetBy(dx: -origin.x, dy: -origin.y), note: note,
                           free: screen.visibleFrame.offsetBy(dx: -origin.x, dy: -origin.y),
                           tip: tip.map { CGPoint(x: $0.x - origin.x, y: $0.y - origin.y) }, calm: calm)
    }

    /// Puts a note on the screen with its middle at the point. Several can be up at once; the oldest goes after eight.
    /// `size` is 1 for the usual note; `colour` nil for the usual card.
    @discardableResult
    func pin(_ words: String, at point: CGPoint, size: CGFloat, colour: CGColor?) -> Bool {
        guard point.x.isFinite, point.y.isFinite, let p = flipped(point) else { return false }
        refresh()
        guard let (overlay, _) = bestScreen(for: CGRect(x: p.x - 1, y: p.y - 1, width: 2, height: 2)) else { return false }
        turn += 1
        pinned += 1
        overlay.show()
        let origin = overlay.panel.frame.origin
        overlay.stage.pin(words, at: CGPoint(x: p.x - origin.x, y: p.y - origin.y), size: size, colour: colour, calm: calm)
        return true
    }

    /// The timers' countdown, at the top right of the main screen. Nil takes it away.
    private var clocked = false
    func clock(_ words: String?) {
        if words != nil { refresh() }
        guard let screen = NSScreen.screens.first, let overlay = overlays.values.first(where: { $0.panel.frame == screen.frame }) ?? overlays.values.first else { return }
        if let words {
            if !clocked { clocked = true; turn += 1; pinned += 1; overlay.show() }
            let free = screen.visibleFrame, origin = overlay.panel.frame.origin
            overlay.stage.clock(words, corner: CGPoint(x: free.maxX - origin.x - 14, y: free.maxY - origin.y - 12))
        } else if clocked {
            clocked = false
            pinned = max(0, pinned - 1)
            for o in overlays.values { o.stage.clock(nil, corner: .zero) }
            if tip == nil, !marked, pinned == 0 { closeAfterFade() }
        }
    }

    /// A timer has ended: a large note in the middle of the top of the main screen, gone after twenty seconds.
    func alert(_ words: String) {
        guard let top = NSScreen.screens.first else { return }
        guard pin("⏰  " + words, at: CGPoint(x: top.frame.midX, y: 110), size: 1.7, colour: Paint.orange) else { return }
        Task {
            try? await Task.sleep(for: .seconds(20))
            self.dropAlert(words)
        }
    }

    private func dropAlert(_ words: String) {
        var gone = false
        for overlay in overlays.values where overlay.stage.unpin(saying: "⏰  " + words) { gone = true }
        guard gone else { return }
        pinned = max(0, pinned - 1)
        if tip == nil, !marked, pinned == 0 { closeAfterFade() }
    }

    /// Takes every note away. The timers' countdown stays.
    func unpin() {
        guard pinned > (clocked ? 1 : 0) else { return }
        pinned = clocked ? 1 : 0
        for overlay in overlays.values { overlay.stage.unpin() }
        if tip == nil, !marked, pinned == 0 { closeAfterFade() }
    }

    /// Removes the outline and note; the pointer stays.
    func clear() {
        guard marked else { return }
        marked = false
        for overlay in overlays.values { overlay.stage.unmark() }
        if tip == nil { closeAfterFade() }
    }

    /// Fades everything away and takes the panels off the screen. During a call only the outline goes and the pointer
    /// rests where it is, unless it is `now`.
    func hide(now: Bool = false) {
        if stays, !now {
            release()
            clear()
            return
        }
        leaving?.cancel()
        leaving = nil
        guard tip != nil || marked else { return }
        // It flies home into the logo first, when there is one to fly to.
        if !calm, !held, let from = position, let logo = home?(), overlays.values.contains(where: { $0.panel.isVisible }) {
            // The nearest place on the ring that isn't behind the ball. It arrives there already moving with the ring.
            let middle = CGPoint(x: from.x - Being.tip.x, y: from.y + Being.tip.y)
            let angle = stride(from: 0.0, to: 2 * .pi, by: 0.1).filter { !SaturnCharacter.hidden($0) && !SaturnCharacter.hidden($0 + 0.5) }
                .min { a, b in
                    let p = ring(a, logo), q = ring(b, logo)
                    return hypot(p.x - middle.x, p.y - middle.y) < hypot(q.x - middle.x, q.y - middle.y)
                } ?? -0.3
            let speed = 1.9
            let flight = Glide(from: .still(middle), to: ringMotion(angle, speed, logo), unit: logo.unit, out: false)
            homing = true
            tip = nil
            marked = false
            turn += 1
            let mine = turn
            for overlay in overlays.values where overlay.panel.isVisible {
                overlay.stage.unmark()
                overlay.stage.glide(flight, origin: overlay.panel.frame.origin)
            }
            Task {
                try? await Task.sleep(for: .seconds(flight.duration), tolerance: .milliseconds(2))
                guard mine == turn else { return }
                homing = false
                // The logo draws it again, and a frame later the pointer is gone.
                SaturnPlop.shared.cameHome(at: angle, speed: speed)
                try? await Task.sleep(for: .milliseconds(24))
                guard mine == turn else { return }
                for overlay in overlays.values { overlay.stage.gone() }
                closeAfterFade()
            }
            return
        }
        tip = nil
        marked = false
        held = false
        homing = false
        SaturnPlop.shared.cameHome()
        for overlay in overlays.values {
            overlay.stage.unmark()
            overlay.stage.vanish()
        }
        closeAfterFade()
    }

    // MARK: Screens

    private func closeAfterFade() {
        turn += 1
        let mine = turn
        Task {
            try? await Task.sleep(for: .seconds(Stage.fade + 0.03))
            if mine == turn, pinned == 0 { closeAll() }
        }
    }

    private func closeAll() {
        for overlay in overlays.values { overlay.panel.orderOut(nil) }
    }

    /// One panel for each display, made on first use and kept in step with the displays.
    private func refresh() {
        if screenWatch == nil {
            screenWatch = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.screensChanged() }
            }
        }
        var found: Set<CGDirectDisplayID> = []
        for screen in NSScreen.screens {
            guard let id = Self.id(of: screen) else { continue }
            found.insert(id)
            let overlay = overlays[id] ?? Overlay()
            overlays[id] = overlay
            overlay.fit(screen)
        }
        for (id, overlay) in overlays where !found.contains(id) {
            overlay.panel.close()
            overlays[id] = nil
        }
    }

    /// What was pointed at has moved, so point at nothing.
    private func screensChanged() {
        hide(now: true)
        turn += 1
        closeAll()
    }

    private func bestScreen(for area: CGRect) -> (Overlay, NSScreen)? {
        // Grown a little, so a rect with no size still counts as being on its screen.
        let probe = area.insetBy(dx: -1, dy: -1)
        let best = NSScreen.screens.max { overlap($0.frame, probe) < overlap($1.frame, probe) }
        guard let best, overlap(best.frame, probe) > 0, let id = Self.id(of: best), let overlay = overlays[id] else { return nil }
        return (overlay, best)
    }

    private func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let both = a.intersection(b)
        return both.isNull ? 0 : both.width * both.height
    }

    /// Where the pointer is drawn right now, also halfway through a flight.
    private var position: CGPoint? { tip == nil ? nil : drawn ?? tip }
    private var drawn: CGPoint? {
        guard let overlay = overlays.values.first(where: { $0.panel.isVisible }),
              let now = overlay.stage.position else { return nil }
        return CGPoint(x: now.x + overlay.panel.frame.minX, y: now.y + overlay.panel.frame.minY)
    }

    /// Between "from the top left" and AppKit's "from the bottom left" of the main display.
    private func flipped(_ p: CGPoint) -> CGPoint? {
        NSScreen.screens.first.map { CGPoint(x: p.x, y: $0.frame.maxY - p.y) }
    }

    private static func id(of screen: NSScreen) -> CGDirectDisplayID? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}

// MARK: - Panel

@MainActor
private final class Overlay {
    let panel = CursorPanel()
    let stage = Stage()

    init() {
        let view = StageView(stage)
        panel.contentView = view
    }

    func fit(_ screen: NSScreen) {
        if panel.frame != screen.frame { panel.setFrame(screen.frame, display: false) }
        stage.fit(size: screen.frame.size, scale: screen.backingScaleFactor)
    }

    func show() {
        if !panel.isVisible { panel.orderFrontRegardless() }
    }
}

/// See-through to the mouse, the keyboard and accessibility readers, Bubble's own included.
private final class CursorPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        // Above open menus, because Bubble points at those too.
        level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = true
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func isAccessibilityElement() -> Bool { false }
    override func isAccessibilityHidden() -> Bool { true }
    override func accessibilityChildren() -> [Any]? { [] }
    override func accessibilityHitTest(_ point: NSPoint) -> Any? { nil }
}

private final class StageView: NSView {
    let stage: Stage

    init(_ stage: Stage) {
        self.stage = stage
        super.init(frame: .zero)
        layer = stage.root
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidChangeEffectiveAppearance() { stage.look = effectiveAppearance }
}

// MARK: - Flight

/// One trip of the pointer, in global points.
struct Flight {
    let path: CGPath
    let distance: CGFloat
    let duration: Double
    /// How far it leans into the movement.
    let lean: CGFloat
    let calm: Bool
    /// A drag: no arc, no lean.
    let straight: Bool

    /// `slow` is for coming out of the logo and going back in, which is there to be watched.
    init(from a: CGPoint, to b: CGPoint, calm: Bool, straight: Bool = false, slow: Bool = false) {
        let dx = b.x - a.x, dy = b.y - a.y
        distance = hypot(dx, dy)
        let far = min(1, (distance / 1600).squareRoot())
        duration = calm ? 0.16 : slow ? 0.35 + 0.65 * far : 0.12 + 0.4 * far
        lean = straight || distance < 1 ? 0 : -dx / distance * 0.16 * min(1, distance / 300)
        self.calm = calm
        self.straight = straight
        let line = CGMutablePath()
        line.move(to: a)
        if straight {
            line.addLine(to: b)
        } else {
            // A shallow arc, like a wrist makes: it swings out early and straightens to land.
            // It always bows upwards, and a short trip is all but straight.
            let bow = distance < 1 ? 0 : min(distance * 0.12, 60) * min(1, distance / 240) * (dx < 0 ? -1 : 1) / distance
            line.addCurve(to: b, control1: CGPoint(x: a.x + dx * 0.28 - dy * bow * 1.25, y: a.y + dy * 0.28 + dx * bow * 1.25),
                          control2: CGPoint(x: a.x + dx * 0.74 - dy * bow * 0.6, y: a.y + dy * 0.74 + dx * bow * 0.6))
        }
        path = line
    }
}

/// A place, its speed and its pull, in points and seconds.
struct Motion {
    var at: CGPoint, speed = CGPoint.zero, pull = CGPoint.zero
    static func still(_ p: CGPoint) -> Motion { Motion(at: p) }
}

/// The way between the ring and the screen, as one curve that starts and ends with exactly the given place, speed and
/// pull, so the circle never stops on the ring. On the way it grows and turns into the pointer, or back.
struct Glide {
    struct Step { var tip: CGPoint, form: CGFloat, size: CGFloat, lean: CGFloat }
    let steps: [Step]
    let duration: Double
    let out: Bool

    /// Both ends are the middle of the being, y up. `unit` is its size on the ring.
    init(from s: Motion, to e: Motion, unit: CGFloat, out: Bool) {
        let far = min(1, (hypot(e.at.x - s.at.x, e.at.y - s.at.y) / 1400).squareRoot())
        let d = 0.75 + 0.5 * far
        duration = d
        self.out = out
        func curve(_ p: CGFloat, _ v: CGFloat, _ a: CGFloat, _ p1: CGFloat, _ v1: CGFloat, _ a1: CGFloat, _ x: CGFloat) -> CGFloat {
            let v = v * d, a = a * d * d / 2
            let i = p1 - p - v - a, j = v1 * d - v - 2 * a, k = a1 * d * d - 2 * a
            return p + v * x + a * x * x + (10 * i - 4 * j + k / 2) * pow(x, 3) + (-15 * i + 7 * j - k) * pow(x, 4) + (6 * i - 3 * j + k / 2) * pow(x, 5)
        }
        func place(_ x: CGFloat) -> CGPoint {
            CGPoint(x: curve(s.at.x, s.speed.x, s.pull.x, e.at.x, e.speed.x, e.pull.x, x), y: curve(s.at.y, s.speed.y, s.pull.y, e.at.y, e.speed.y, e.pull.y, x))
        }
        func smooth(_ x: CGFloat) -> CGFloat { let x = min(1, max(0, x)); return x * x * x * (x * (6 * x - 15) + 10) }
        let n = 90
        steps = (0...n).map { i in
            let x = CGFloat(i) / CGFloat(n), p = place(x)
            let form = out ? smooth(x / 0.7) : 1 - smooth((x - 0.3) / 0.7)
            let size = unit + (1 - unit) * form
            let vx = (place(min(1, x + 0.01)).x - place(max(0, x - 0.01)).x) / 0.02 / d
            // The tip is what is placed, so it is worked back from the middle. Both ends stand straight.
            return Step(tip: CGPoint(x: p.x + Being.tip.x * size, y: p.y - Being.tip.y * size), form: form, size: size,
                        lean: -max(-0.24, min(0.24, vx * 0.00022)) * form)
        }
    }
}

// MARK: - Stage

/// Everything drawn on one screen. Core Animation plays all movement by itself, so nothing here
/// runs while the pointer rests.
final class Stage {
    static let fade = 0.18, pressDown = 0.08
    /// How small the pointer is while it is held down.
    private static let heldScale: CGFloat = 0.86
    private var rest: CGFloat = 1

    let root = CALayer()
    private let ripple = CAShapeLayer()
    private let pointer = Pointer()
    private var mark: CALayer?
    private var pins: [NoteCard] = []
    private var clockCard: NoteCard?
    private var clockWords = ""
    var look = NSAppearance.currentDrawing() { didSet { recolour() } }

    init() {
        let ring = CGRect(x: -23, y: -23, width: 46, height: 46)
        ripple.path = CGPath(ellipseIn: ring, transform: nil)
        ripple.fillColor = Paint.rgb(0x4FA9FF, 0.18)
        ripple.strokeColor = Paint.rgb(0x4FA9FF)
        ripple.lineWidth = 2.5
        // A light rim round the ring, so it shows on dark and on orange.
        ripple.shadowColor = CGColor(gray: 1, alpha: 1)
        ripple.shadowOpacity = 0.9
        ripple.shadowRadius = 1.5
        ripple.shadowOffset = .zero
        ripple.opacity = 0
        ripple.zPosition = 1
        pointer.zPosition = 2
        pointer.opacity = 0
        root.addSublayer(ripple)
        root.addSublayer(pointer)
    }

    func fit(size: CGSize, scale: CGFloat) {
        guard root.bounds.size != size || root.contentsScale != scale else { return }
        still {
            root.bounds.size = size
            for layer in [root, ripple, pointer] { layer.contentsScale = scale }
            pointer.setNeedsDisplay()
        }
    }

    var position: CGPoint? { pointer.presentation()?.position }

    // MARK: Pointer

    /// Between the ring and the screen: it moves, grows and changes shape in one go.
    func glide(_ g: Glide, origin: CGPoint) {
        let end = g.steps[g.steps.count - 1]
        still {
            pointer.position = CGPoint(x: end.tip.x - origin.x, y: end.tip.y - origin.y)
            ripple.position = pointer.position
            pointer.opacity = 1
            pointer.setValue(1, forKeyPath: "transform.scale")
        }
        rest = 1
        for key in ["fly", "lean", "pop", "press", "appear"] { pointer.removeAnimation(forKey: key) }
        let go = CAKeyframeAnimation(keyPath: "position")
        go.values = g.steps.map { NSValue(point: CGPoint(x: $0.tip.x - origin.x, y: $0.tip.y - origin.y)) }
        go.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        let shape = CAKeyframeAnimation(keyPath: "contents")
        shape.values = pointer.shapes(g.steps.map(\.form))
        shape.calculationMode = .discrete
        for (key, animation) in [("fly", go), ("form", shape), ("pop", frames("transform.scale", g.steps.map(\.size))),
                                 ("lean", frames("transform.rotation.z", g.steps.map(\.lean)))] {
            if !g.out {
                // It stays a small circle until the logo has taken over.
                animation.fillMode = .forwards
                animation.isRemovedOnCompletion = false
            }
            pointer.play(animation, g.duration, .linear, as: key)
        }
    }

    /// Off the screen at once: the logo shows it now.
    func gone() {
        still { pointer.opacity = 0 }
        pointer.removeAllAnimations()
    }

    func fly(_ flight: Flight, origin: CGPoint, fadeIn: Bool) {
        for key in ["form", "pop", "lean"] { pointer.removeAnimation(forKey: key) }
        var shift = CGAffineTransform(translationX: -origin.x, y: -origin.y)
        guard let path = flight.path.copy(using: &shift) else { return }
        still {
            pointer.position = path.currentPoint
            ripple.position = path.currentPoint
            pointer.opacity = 1
        }
        if flight.calm {
            // No flying: it fades out here and in there.
            let jump = CAKeyframeAnimation(keyPath: "position")
            jump.calculationMode = .discrete
            jump.values = [path.firstPoint, path.currentPoint].map { NSValue(point: $0) }
            jump.keyTimes = [0, 0.5, 1]
            pointer.play(jump, flight.duration, .linear, as: "fly")
            pointer.play(frames("opacity", [fadeIn ? 0 : 1, 0, 1]), flight.duration, .linear, as: "appear")
            return
        }
        let go = CAKeyframeAnimation(keyPath: "position")
        go.path = path
        go.calculationMode = .paced
        go.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        // Sets off at once and lands softly.
        // Sets off at once and lands softly. A drag starts gentler, as if it carries something.
        let timing = flight.straight ? CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1)
                                     : CAMediaTimingFunction(controlPoints: 0.3, 0.08, 0.14, 1)
        pointer.play(go, flight.duration, timing, as: "fly")
        if flight.lean != 0 {
            pointer.play(frames("transform.rotation.z", [0, flight.lean, -flight.lean * 0.12, 0], at: [0, 0.35, 0.8, 1]),
                         flight.duration + 0.07, .easeInOut, as: "lean")
        }
        if fadeIn {
            // It pops out of its tip.
            pointer.play(frames("opacity", [0, 1]), 0.09, .easeOut, as: "appear")
            pointer.play(frames("transform.scale", [0.4, 1.12, 1].map { $0 * rest }, at: [0, 0.65, 1]),
                         0.26, .easeOut, as: "pop")
        } else {
            pointer.removeAnimation(forKey: "appear")
        }
    }

    /// Down and staying down, or up again.
    func hold(_ down: Bool, calm: Bool) {
        let from = rest
        rest = down ? Self.heldScale : 1
        still { pointer.setValue(rest, forKeyPath: "transform.scale") }
        guard !calm else { return }
        pointer.play(frames("transform.scale", down ? [from, rest] : [from, 1.07, 1]), down ? Self.pressDown : 0.18,
                     .easeOut, as: "press")
    }

    func press(calm: Bool) {
        if !calm {
            let dip = Self.pressDown / 0.3
            pointer.play(frames("transform.scale", [1, 0.76, 1.07, 1].map { $0 * rest }, at: [0, dip, 0.7, 1]),
                         0.3, .easeInOut, as: "press")
            ripple.play(frames("transform.scale", [0.2, 0.2, 1], at: [0, 0.12, 1]), 0.46, .easeOut, as: "grow")
        }
        ripple.play(frames("opacity", [0, 0.9, 0], at: [0, 0.14, 1]), 0.46, .easeOut, as: "fade")
    }

    func vanish() {
        let now = pointer.presentation()?.opacity ?? pointer.opacity
        rest = 1
        still {
            pointer.opacity = 0
            pointer.setValue(1, forKeyPath: "transform.scale")
        }
        if now > 0, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            // It tucks back into its tip.
            pointer.play(frames("transform.scale", [1, 1.08, 0.5], at: [0, 0.3, 1]), Self.fade, .easeInOut, as: "pop")
        }
        pointer.play(frames("opacity", [CGFloat(now), 0]), Self.fade, .easeOut, as: "appear")
    }

    // MARK: Outline and note

    /// `free` is the part of the screen without the menu bar and Dock, where a note may go.
    func mark(_ target: CGRect, note: String?, free: CGRect, tip: CGPoint?, calm: Bool) {
        unmark()
        // A little air round the thing, never smaller than a fingertip, always inside the screen.
        let wanted = target.insetBy(dx: -max(6, (30 - target.width) / 2), dy: -max(6, (30 - target.height) / 2))
        let limits = root.bounds.insetBy(dx: 7, dy: 7)
        var ring = wanted
        // Something small at the edge gets its outline moved in, not squashed.
        if ring.width <= 60 { ring.origin.x = max(limits.minX, min(ring.minX, limits.maxX - ring.width)) }
        if ring.height <= 60 { ring.origin.y = max(limits.minY, min(ring.minY, limits.maxY - ring.height)) }
        ring = ring.intersection(limits)
        guard !ring.isNull, ring.width > 0, ring.height > 0 else { return }

        let group = CALayer()
        group.frame = root.bounds
        let path = Self.loop(ring, radius: min(12, ring.width / 2, ring.height / 2))
        // A soft halo, a white edge that keeps it clear on any colour, and the orange line.
        for (colour, width) in [(Paint.orange.copy(alpha: 0.2)!, 13.0), (CGColor(gray: 1, alpha: 0.9), 5), (Paint.orange, 2.5)] {
            let line = CAShapeLayer()
            line.path = path
            line.fillColor = nil
            line.strokeColor = colour
            line.lineWidth = width
            line.lineCap = .round
            line.lineJoin = .round
            line.contentsScale = root.contentsScale
            group.addSublayer(line)
            if !calm {
                line.play(frames("strokeEnd", [0, 1]), 0.42, CAMediaTimingFunction(controlPoints: 0.4, 0, 0.15, 1), as: "draw")
            }
        }

        let words = (note ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if !words.isEmpty {
            let card = NoteCard(words, look: look, scale: root.contentsScale)
            let spot = Self.place(card.size, by: ring, free: free, avoiding: tip.map(Pointer.area))
            card.position = CGPoint(x: spot.midX, y: spot.midY)
            group.addSublayer(card)
            if !calm {
                // It comes out of the outline once the line is well on its way.
                let from = CGPoint(x: min(max(spot.midX, ring.minX), ring.maxX) - spot.midX,
                                   y: min(max(spot.midY, ring.minY), ring.maxY) - spot.midY)
                let reach = max(hypot(from.x, from.y), 1), step = min(8, reach)
                let nudge = NSValue(size: CGSize(width: from.x / reach * step, height: from.y / reach * step))
                let slide = CAKeyframeAnimation(keyPath: "transform.translation")
                slide.values = [nudge, nudge, NSValue(size: .zero)]
                slide.keyTimes = [0, 0.4, 1]
                card.play(slide, 0.42, .easeOut, as: "slide")
                card.play(frames("opacity", [0, 0, 1], at: [0, 0.4, 0.85]), 0.42, .linear, as: "appear")
            }
        }
        still { root.addSublayer(group) }
        if calm { group.play(frames("opacity", [0, 1]), 0.18, .easeOut, as: "appear") }
        mark = group
    }

    func pin(_ words: String, at p: CGPoint, size: CGFloat, colour: CGColor?, calm: Bool) {
        let text = words.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !text.isEmpty else { return }
        let card = NoteCard(text, look: look, scale: root.contentsScale, size: size, fill: colour)
        // Wholly on the screen, wherever it was asked for.
        let room = root.bounds.insetBy(dx: 8 + card.size.width / 2, dy: 8 + card.size.height / 2)
        card.position = CGPoint(x: min(max(p.x, room.minX), max(room.minX, room.maxX)),
                                y: min(max(p.y, room.minY), max(room.minY, room.maxY)))
        still { root.addSublayer(card) }
        if !calm {
            card.play(frames("opacity", [0, 1]), 0.2, .easeOut, as: "appear")
            card.play(frames("transform.scale", [0.92, 1]), 0.24, .easeOut, as: "pop")
        }
        pins.append(card)
        if pins.count > 8 { pins.removeFirst().removeFromSuperlayer() }
    }

    /// The countdown: redrawn in place each second, its top right corner at the point.
    func clock(_ words: String?, corner: CGPoint) {
        guard let words else {
            clockCard?.removeFromSuperlayer(); clockCard = nil; clockWords = ""
            return
        }
        guard words != clockWords || clockCard == nil else { return }
        clockWords = words
        let card = NoteCard("⏱ " + words, look: look, scale: root.contentsScale, size: 1, fill: nil, digits: true)
        card.position = CGPoint(x: corner.x - card.size.width / 2, y: corner.y - card.size.height / 2)
        still {
            clockCard?.removeFromSuperlayer()
            root.addSublayer(card)
        }
        clockCard = card
    }

    /// Removes one note by its words. False when it is no longer there.
    func unpin(saying words: String) -> Bool {
        guard let i = pins.firstIndex(where: { $0.said == words }) else { return false }
        let card = pins.remove(at: i)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { card.removeFromSuperlayer() }
        card.opacity = 0
        card.play(frames("opacity", [1, 0]), Self.fade, .easeOut, as: "appear")
        CATransaction.commit()
        return true
    }

    func unpin() {
        let old = pins
        pins = []
        guard !old.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { old.forEach { $0.removeFromSuperlayer() } }
        for card in old {
            card.opacity = 0
            card.play(frames("opacity", [1, 0]), Self.fade, .easeOut, as: "appear")
        }
        CATransaction.commit()
    }

    func unmark() {
        guard let old = mark else { return }
        mark = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { old.removeFromSuperlayer() }
        let now = old.presentation()?.opacity ?? 1
        old.opacity = 0
        old.play(frames("opacity", [CGFloat(now), 0]), Self.fade, .easeOut, as: "appear")
        CATransaction.commit()
    }

    private func recolour() {
        for case let card as NoteCard in mark?.sublayers ?? [] { card.look = look }
        for card in pins { card.look = look }
        clockCard?.look = look
    }

    /// Clockwise from the top left corner, the way a hand draws a box.
    private static func loop(_ r: CGRect, radius: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let corners = [CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.maxX, y: r.minY),
                       CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.minX, y: r.maxY)]
        path.move(to: CGPoint(x: r.minX + radius, y: r.maxY))
        for (i, corner) in corners.enumerated() {
            path.addArc(tangent1End: corner, tangent2End: corners[(i + 1) % 4], radius: radius)
        }
        path.closeSubpath()
        return path
    }

    /// Below, above, right or left of the outline: the first side with room, and not under the
    /// pointer if that can be helped. When the outline fills the screen, inside it.
    static func place(_ size: CGSize, by ring: CGRect, free: CGRect, avoiding pointer: CGRect?) -> CGRect {
        let gap: CGFloat = 14, room = free.insetBy(dx: 10, dy: 10)
        func along(_ middle: CGFloat, _ length: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
            max(low, min(middle - length / 2, high - length))
        }
        let x = along(ring.midX, size.width, room.minX, room.maxX)
        let y = along(ring.midY, size.height, room.minY, room.maxY)
        let spots = [CGPoint(x: x, y: ring.minY - gap - size.height), CGPoint(x: x, y: ring.maxY + gap),
                     CGPoint(x: ring.maxX + gap, y: y), CGPoint(x: ring.minX - gap - size.width, y: y)]
            .map { CGRect(origin: $0, size: size) }
            .filter { room.contains($0) && !$0.intersects(ring) }
        if let spot = spots.first(where: { spot in !(pointer.map(spot.intersects) ?? false) }) ?? spots.first { return spot }
        let inside = ring.intersection(room)
        let base = inside.isNull ? room : inside
        return CGRect(x: along(base.midX, size.width, room.minX, room.maxX),
                      y: along(base.minY + gap + size.height / 2, size.height, room.minY, room.maxY),
                      width: size.width, height: size.height)
    }

    private func still(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}

// MARK: - Drawings

private enum Paint {
    /// The character's own oranges.
    static let light = rgb(0xFFB06A), orange = rgb(0xFF8E3A), deep = rgb(0xE8691E)

    static func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

/// A soft, rounded mouse arrow in the character's colours, with its two eyes and its light
/// orange glow. Its tip is the exact spot it points at, and it turns and squeezes round that tip.
private final class Pointer: CALayer {
    static let side: CGFloat = 72
    private static let inset: CGFloat = 18

    override init() {
        super.init()
        bounds = CGRect(x: 0, y: 0, width: Self.side, height: Self.side)
        anchorPoint = CGPoint(x: Self.inset / Self.side, y: 1 - Self.inset / Self.side)
        needsDisplayOnBoundsChange = false
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }

    /// What it covers when it points at `tip`.
    static func area(_ tip: CGPoint) -> CGRect { CGRect(x: tip.x - 3, y: tip.y - 36, width: 36, height: 39) }

    override func draw(in c: CGContext) { Self.paint(c, 1, contentsScale) }

    /// The being between circle (0) and pointer (1), with its tip where the pointer points.
    private static func paint(_ c: CGContext, _ form: CGFloat, _ scale: CGFloat) {
        c.translateBy(x: inset - Being.tip.x, y: side - inset + Being.tip.y)
        c.scaleBy(x: 1, y: -1)
        let shape = Being.shape(form)
        c.setLineJoin(.round)
        c.setFillColor(CGColor(gray: 1, alpha: 1))
        c.setStrokeColor(CGColor(gray: 1, alpha: 1))
        c.setLineWidth(2 * Being.edge)
        // The white edge, first with a blue glow that comes with the pointer, then with a soft shadow below.
        // Shadows are measured in pixels and ignore the turned axis: down is negative.
        for (drop, blur, colour) in [(0, 10, Paint.rgb(0x4FA9FF, 0.6 * form)), (-1.5, 3.5, CGColor(gray: 0, alpha: 0.38))] {
            c.saveGState()
            c.setShadow(offset: CGSize(width: 0, height: CGFloat(drop) * scale), blur: CGFloat(blur) * scale, color: colour)
            c.addPath(shape)
            c.drawPath(using: .fillStroke)
            c.restoreGState()
        }
        c.saveGState()
        c.addPath(shape)
        c.clip()
        let box = shape.boundingBoxOfPath
        if let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: Being.colours.map { Paint.rgb(UInt32($0.0)) } as CFArray,
                              locations: Being.colours.map { CGFloat($0.1) }) {
            c.drawLinearGradient(g, start: CGPoint(x: box.maxX, y: box.minY), end: CGPoint(x: box.minX, y: box.maxY),
                                 options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        c.restoreGState()
        c.addPath(Being.eyes(form))
        c.fillPath()
    }

    /// Pictures of the change, drawn once for each kind of screen.
    private static var drawn: [CGFloat: [CGImage]] = [:]
    func shapes(_ forms: [CGFloat]) -> [CGImage] {
        let last = 40
        if Self.drawn[contentsScale] == nil {
            let pixels = Int(Self.side * contentsScale)
            Self.drawn[contentsScale] = (0...last).compactMap { i in
                guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                      let c = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
                c.scaleBy(x: contentsScale, y: contentsScale)
                Self.paint(c, CGFloat(i) / CGFloat(last), contentsScale)
                return c.makeImage()
            }
        }
        guard let all = Self.drawn[contentsScale], all.count == last + 1 else { return [] }
        return forms.map { all[Int(($0 * CGFloat(last)).rounded())] }
    }
}

/// A small card with a few words.
private final class NoteCard: CALayer {
    private static let lines: CGFloat = 4
    /// These grow with the note's size.
    private let widest: CGFloat, padding: CGSize, radius: CGFloat
    /// Bubble's own choice of colour; nil is the usual card.
    private let fill: CGColor?
    /// Drawing room for the shadow.
    private static let margin: CGFloat = 28

    private let words: NSAttributedString
    /// The plain words, to find the note again.
    let said: String
    let size: CGSize
    var look: NSAppearance { didSet { setNeedsDisplay() } }

    init(_ note: String, look: NSAppearance, scale: CGFloat, size big: CGFloat = 1, fill: CGColor? = nil, digits: Bool = false) {
        said = note
        let big = min(max(big, 0.6), 4)
        let widest = 248 * big, padding = CGSize(width: 13 * big, height: 9 * big)
        self.widest = widest; self.padding = padding; radius = 12 * min(big, 2); self.fill = fill
        // Digits of one width, so a countdown doesn't wobble.
        let font = digits ? NSFont.monospacedDigitSystemFont(ofSize: 13 * big, weight: .medium) : NSFont.systemFont(ofSize: 13 * big, weight: .medium)
        // On a colour of its own the words are black or white, whichever reads better.
        var ink = NSColor(Theme.ink)
        if let fill, let rgb = NSColor(cgColor: fill)?.usingColorSpace(.sRGB) {
            let light = 0.299 * rgb.redComponent + 0.587 * rgb.greenComponent + 0.114 * rgb.blueComponent
            ink = light > 0.6 ? NSColor(white: 0.08, alpha: 1) : .white
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        let words = NSAttributedString(string: note, attributes: [
            .font: font, .paragraphStyle: style, .foregroundColor: ink])
        let line = ceil(font.ascender - font.descender + font.leading)
        func measure(_ width: CGFloat) -> CGSize {
            words.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                               options: [.usesLineFragmentOrigin, .usesFontLeading]).size
        }
        var text = measure(widest)
        // Narrow it while it keeps the same number of lines, so no single word is left alone.
        if text.height > line * 1.5, text.height <= line * Self.lines + 2 {
            var width = widest
            while width > 96 * big, measure(width - 8).height <= text.height { width -= 8 }
            text = CGSize(width: width, height: text.height)
        }
        self.words = words
        self.look = look
        size = CGSize(width: ceil(min(text.width, widest)) + 1 + 2 * padding.width,
                      height: ceil(min(text.height, line * Self.lines + 2)) + 2 * padding.height)
        super.init()
        bounds = CGRect(x: 0, y: 0, width: size.width + 2 * Self.margin, height: size.height + 2 * Self.margin)
        contentsScale = scale
        setNeedsDisplay()
    }

    override init(layer: Any) {
        let other = layer as! NoteCard
        words = other.words
        said = other.said
        size = other.size
        look = other.look
        widest = other.widest; padding = other.padding; radius = other.radius; fill = other.fill
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(in c: CGContext) {
        let box = bounds.insetBy(dx: Self.margin, dy: Self.margin)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        look.performAsCurrentDrawingAppearance {
            let radius = min(radius, box.height / 2)
            let card = CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil)
            c.saveGState()
            c.setShadow(offset: CGSize(width: 0, height: -3 * contentsScale), blur: 10 * contentsScale, color: CGColor(gray: 0, alpha: 0.2))
            c.addPath(card)
            c.setFillColor(fill ?? NSColor(Theme.card).cgColor)
            c.fillPath()
            c.restoreGState()
            // A hairline inside the edge, for a white card on a white page.
            c.addPath(CGPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), cornerWidth: radius - 0.5,
                             cornerHeight: radius - 0.5, transform: nil))
            c.setStrokeColor(NSColor(Theme.line).cgColor)
            c.setLineWidth(1)
            c.strokePath()
            words.draw(with: box.insetBy(dx: padding.width, dy: padding.height),
                       options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine])
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}

// MARK: - Small helpers

private func frames(_ key: String, _ values: [CGFloat], at times: [Double]? = nil) -> CAKeyframeAnimation {
    let a = CAKeyframeAnimation(keyPath: key)
    a.values = values
    a.keyTimes = times?.map { NSNumber(value: $0) }
    return a
}

private extension CAMediaTimingFunction {
    static let linear = CAMediaTimingFunction(name: .linear)
    static let easeOut = CAMediaTimingFunction(name: .easeOut)
    static let easeInOut = CAMediaTimingFunction(name: .easeInEaseOut)
}

private extension CALayer {
    func play(_ animation: CAAnimation, _ duration: Double, _ timing: CAMediaTimingFunction, as key: String) {
        animation.duration = duration
        animation.timingFunction = timing
        add(animation, forKey: key)
    }
}

private extension CGPath {
    var firstPoint: CGPoint {
        var first = CGPoint.zero, found = false
        applyWithBlock { if !found { first = $0.pointee.points[0]; found = true } }
        return first
    }
}
