import SwiftUI

/// Where the little blue being is: going round on Saturn's ring, or out on the screen as Bubble's pointer.
/// The logo and the pointer both ask here, so one takes over exactly where the other stops.
@MainActor @Observable final class SaturnPlop {
    static let shared = SaturnPlop()
    /// It is out as the pointer, so the ring is drawn without it.
    private(set) var away = false
    /// When and where on the ring it left, for the droplet and the ripple.
    private(set) var leftAt: Date?
    private(set) var leftFrom = 0.0
    /// True while something plays, so the logo draws every frame.
    private(set) var active = false
    /// Where it is on the ring, in radians, and how fast it goes round.
    @ObservationIgnored private(set) var orbit = -0.35
    @ObservationIgnored private(set) var speed = 1.9
    /// It is wanted while it is behind the ball, so it hurries round to where it can be seen leaving.
    @ObservationIgnored private var hurry = false
    /// How the logo was last drawn, so the pointer starts from exactly there.
    @ObservationIgnored var pose = SaturnPose()
    @ObservationIgnored private var turn = 0

    /// Called for every frame of the logo.
    func advance(by elapsed: Double, usual: Double) {
        speed += ((hurry ? 6 : usual) - speed) * (1 - exp(-elapsed * (hurry ? 14 : 4)))
        if !away { orbit = (orbit + elapsed * speed).truncatingRemainder(dividingBy: 2 * .pi) }
    }

    /// Returns once it can be seen on the ring, which is at once most of the time.
    func ready() async {
        active = true
        hurry = true
        defer { hurry = false }
        for _ in 0..<40 {
            guard SaturnCharacter.hidden(orbit), !Task.isCancelled else { break }
            try? await Task.sleep(for: .milliseconds(16))
        }
        // The logo isn't being drawn, for example on a sleeping screen.
        if SaturnCharacter.hidden(orbit) { orbit = -0.5 }
        play(for: 0.3)
    }

    func left() { away = true; leftAt = Date(); leftFrom = orbit; play(for: 2.6) }
    /// Out without the show.
    func gone() { away = true }
    func cameHome(at angle: Double? = nil, speed s: Double = 1.9) {
        guard away else { return }
        if let angle { orbit = angle; speed = s }
        away = false
        play(for: 0.5)
    }

    private func play(for seconds: Double) {
        turn += 1
        let mine = turn
        active = true
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            if mine == turn { active = false }
        }
    }
}

/// What the logo needs for one frame. The default is the still logo.
struct SaturnPose {
    /// Which way and how strongly the mouse pulls; about 1 long at most.
    var pull = CGPoint.zero
    /// Where the blue being is on its ring, in radians.
    var orbit = -0.35
    var breath = 0.0, float = 0.0, glow = 0.0
    /// 0 to 1: a little closer while the user may speak, and how loud they are.
    var attention = 0.0, hearing = 0.0
}

/// The blue being with two eyes: a circle on the ring, an arrow as the pointer, and everything between.
/// Measured from its middle, y down. Sketch: exports/bubble-circle-to-mouse.html.
enum Being {
    static let radius = 6.2
    /// The white outline, the same for the circle and the pointer.
    static let edge = 1.48
    static let colours: [(Int, Double)] = [(0xA6DCFF, 0), (0x4FA9FF, 0.45), (0x1F6BFF, 1)]

    private static let corners: [(p: CGPoint, r: Double)] = [
        (CGPoint(x: 0, y: 0), 2.6), (CGPoint(x: 33, y: 14.5), 3.6), (CGPoint(x: 15.5, y: 16.5), 1.6), (CGPoint(x: 12, y: 34.5), 3.6)]
    private static let middle = 13.0

    /// The pointing end of the arrow, with its outline, measured from the middle.
    static let tip: CGPoint = {
        let a = atan2(14.5, 33.0), b = atan2(34.5, 12.0), way = (a + b) / 2
        let pull = corners[0].r * (1 / sin((b - a) / 2) - 1) - edge
        return CGPoint(x: pull * cos(way) - middle, y: pull * sin(way) - middle)
    }()

    /// The arrow as evenly spaced points.
    private static let arrow: [CGPoint] = {
        var raw: [CGPoint] = []
        for (i, c) in corners.enumerated() {
            func unit(_ q: CGPoint) -> CGPoint { let d = hypot(q.x - c.p.x, q.y - c.p.y); return CGPoint(x: (q.x - c.p.x) / d, y: (q.y - c.p.y) / d) }
            let a = unit(corners[(i + 3) % 4].p), b = unit(corners[(i + 1) % 4].p)
            let angle = acos(a.x * b.x + a.y * b.y), t = c.r / tan(angle / 2), h = c.r / sin(angle / 2)
            let l = hypot(a.x + b.x, a.y + b.y)
            let o = CGPoint(x: c.p.x + (a.x + b.x) / l * h, y: c.p.y + (a.y + b.y) / l * h)
            let from = atan2(c.p.y + a.y * t - o.y, c.p.x + a.x * t - o.x)
            var turn = atan2(c.p.y + b.y * t - o.y, c.p.x + b.x * t - o.x) - from
            while turn > .pi { turn -= 2 * .pi }
            while turn < -.pi { turn += 2 * .pi }
            for k in 0...12 {
                let at = from + turn * Double(k) / 12
                raw.append(CGPoint(x: o.x + c.r * cos(at) - middle, y: o.y + c.r * sin(at) - middle))
            }
        }
        var sums = [0.0]
        for i in raw.indices { let q = raw[(i + 1) % raw.count]; sums.append(sums[i] + hypot(q.x - raw[i].x, q.y - raw[i].y)) }
        return (0..<160).map { k in
            let l = Double(k) / 160 * sums[raw.count]
            var i = 0
            while i < raw.count - 1, sums[i + 1] < l { i += 1 }
            let f = (l - sums[i]) / max(sums[i + 1] - sums[i], 0.0001), a = raw[i], b = raw[(i + 1) % raw.count]
            return CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
        }
    }()

    private static func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }

    /// 0 is the circle, 1 the pointer.
    static func shape(_ t: Double) -> CGPath {
        let start = atan2(arrow[0].y, arrow[0].x), path = CGMutablePath()
        for (k, p) in arrow.enumerated() {
            let a = start + Double(k) / Double(arrow.count) * 2 * .pi
            let at = CGPoint(x: mix(cos(a) * radius, p.x, t), y: mix(sin(a) * radius, p.y, t))
            if k == 0 { path.move(to: at) } else { path.addLine(to: at) }
        }
        path.closeSubpath()
        return path
    }

    static func eyes(_ t: Double) -> CGPath {
        let r = radius, path = CGMutablePath()
        for (x, y, w, h) in [(mix(-r * 0.3, -4.3, t), mix(-r * 0.08, -1.4, t), mix(r * 0.3, 3.2, t), mix(r * 0.68, 6.2, t)),
                             (mix(r * 0.3, 0.9, t), mix(-r * 0.08, -1, t), mix(r * 0.28, 2.9, t), mix(r * 0.64, 6.2, t))] {
            path.addPath(CGPath(roundedRect: CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h),
                                cornerWidth: w / 2, cornerHeight: w / 2, transform: nil))
        }
        return path
    }
}

/// Saturn, Bubble's logo: an orange ball, a cream ring that passes behind it at the top and in front of it at the
/// bottom, and the blue being that goes round on the ring. Drawn in a box of 104 units.
/// When the being leaves to be the pointer, a cream drop is pulled off the ring and falls back into it, and the ring
/// ripples from there. The ball never changes.
struct SaturnCharacter: View {
    var pose: SaturnPose
    var now: Date
    private var plop: SaturnPlop { .shared }

    /// The ball's radius, the ring's two radii and its tilt.
    static let radius = 16.5, ringX = 30.0, ringY = 11.0, tilt = -25.0 * Double.pi / 180
    /// The droplet, in seconds: pulled out, then thrown up and back.
    private static let snap = 0.3, fly = 0.6, reach = 13.0, throwUp = 9.0

    /// A place on the ring before the whole logo moves.
    private static func onRing(_ a: Double, _ pose: SaturnPose) -> CGPoint {
        let lean = tilt + pose.pull.x * 0.1
        let x = ringX * cos(a), y = ringY * (1 + pose.hearing * 0.18) * sin(a)
        return CGPoint(x: x * cos(lean) - y * sin(lean), y: x * sin(lean) + y * cos(lean))
    }

    /// Where the middle of the being is, from the middle of the logo's box, as it is drawn.
    static func place(_ a: Double, _ pose: SaturnPose) -> CGPoint {
        let p = onRing(a, pose), near = 1 + pose.attention * 0.05
        return CGPoint(x: pose.pull.x * 1.5 + p.x * near, y: pose.pull.y * 1.5 - pose.float * pose.breath + p.y * near)
    }

    /// On the far half and touching the ball, so drawn under it.
    static func hidden(_ a: Double, _ pose: SaturnPose = SaturnPose()) -> Bool {
        let p = onRing(a, pose)
        return sin(a) < 0 && hypot(p.x, p.y) < radius + Being.radius + 3
    }

    var body: some View {
        let since = plop.leftAt.map { now.timeIntervalSince($0) } ?? 99
        let away = plop.away, from = plop.leftFrom
        Canvas { context, size in
            context.translateBy(x: size.width / 2, y: size.height / 2)
            context.scaleBy(x: size.width / 104, y: size.width / 104)
            Self.drawGlow(context, pose)
            context.translateBy(x: pose.pull.x * 1.5, y: pose.pull.y * 1.5 - pose.float * pose.breath)
            let near = 1 + pose.attention * 0.05
            context.scaleBy(x: near, y: near)

            let quiet = since > 3
            /// A point beside the middle line of the ring: the ring is the same width all round, and ripples.
            func edge(_ a: Double, _ side: Double, extra: Double = 0) -> CGPoint {
                let p = Self.onRing(a, pose), q = Self.onRing(a + 0.01, pose), l = max(hypot(q.x - p.x, q.y - p.y), 0.0001)
                let n = CGPoint(x: (q.y - p.y) / l, y: -(q.x - p.x) / l)
                let wave = quiet ? 0 : (Self.wave(a, from + 0.3, since - Self.snap, 0.6) + Self.wave(a, from + 0.3, since - Self.snap - Self.fly, 2))
                    * min(1, 0.3 + l / 0.01 / 36)
                let d = wave + side * (1.35 + extra)
                return CGPoint(x: p.x + n.x * d, y: p.y + n.y * d)
            }
            func band(_ a: Double, _ b: Double, extra: Double = 0) -> Path {
                var path = Path()
                let n = max(8, Int(abs(b - a) * 28))
                for i in 0...n {
                    let p = edge(a + (b - a) * Double(i) / Double(n), 1, extra: extra)
                    if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                for i in (0...n).reversed() { path.addLine(to: edge(a + (b - a) * Double(i) / Double(n), -1, extra: extra)) }
                path.closeSubpath()
                return path
            }
            let cream = GraphicsContext.Shading.color(Self.rgb(0xFAF9F5))
            let front = band(0, .pi)

            // The whole ring under the ball, with a faint shadow that keeps it readable on a light desktop.
            context.drawLayer { layer in
                layer.addFilter(.shadow(color: .black.opacity(0.3), radius: 1.1, x: 0, y: 0.6))
                layer.fill(band(-.pi, .pi + 0.03), with: cream)
            }
            let hidden = Self.hidden(pose.orbit, pose)
            if !away, hidden { Self.drawBeing(context, at: Self.onRing(pose.orbit, pose)) }

            // The ball: one gradient, dark at the lower left and bright at the upper right.
            let ball = Path(ellipseIn: CGRect(x: -Self.radius, y: -Self.radius, width: Self.radius * 2, height: Self.radius * 2))
            context.drawLayer { layer in
                layer.fill(ball, with: .linearGradient(
                    Gradient(colors: [Self.rgb(0xE8691E), Self.rgb(0xFF8E3A), Self.rgb(0xFFBE85)]),
                    startPoint: CGPoint(x: -12.5, y: 12.5), endPoint: CGPoint(x: 12.5, y: -12.5)))
                layer.drawLayer { inside in
                    inside.clip(to: ball)
                    // The ring's faint shadow on the ball.
                    inside.addFilter(.shadow(color: .black.opacity(0.4), radius: 0.9, x: 0, y: 0.5))
                    inside.fill(front, with: cream)
                }
                // A thin gap between the ball and the ring in front of it.
                layer.blendMode = .destinationOut
                layer.fill(band(-0.05, .pi + 0.05, extra: 1), with: .color(.black))
            }
            context.fill(band(-0.02, .pi + 0.02), with: cream)

            if since < Self.snap + Self.fly { Self.drawDrop(context, since, from, pose, cream, band(from - 0.55, from + 0.85)) }
            if !away, !hidden { Self.drawBeing(context, at: Self.onRing(pose.orbit, pose)) }
        }
        .allowsHitTesting(false)
    }

    private static func drawBeing(_ context: GraphicsContext, at p: CGPoint) {
        var c = context
        c.translateBy(x: p.x, y: p.y)
        let body = Path(Being.shape(0)), r = Being.radius
        c.drawLayer { layer in
            layer.addFilter(.shadow(color: .black.opacity(0.42), radius: 1.6, x: 0, y: 1.2))
            layer.fill(Path(ellipseIn: CGRect(x: -r - Being.edge, y: -r - Being.edge, width: 2 * (r + Being.edge), height: 2 * (r + Being.edge))), with: .color(.white))
        }
        c.fill(body, with: .linearGradient(Gradient(stops: Being.colours.map { .init(color: rgb($0.0), location: $0.1) }),
                                           startPoint: CGPoint(x: r, y: -r), endPoint: CGPoint(x: -r, y: r)))
        c.fill(Path(Being.eyes(0)), with: .color(.white))
    }

    /// How far the ring stands out at an angle: waves that start where the drop landed and run both ways round.
    private static func wave(_ angle: Double, _ from: Double, _ since: Double, _ size: Double) -> Double {
        guard since > 0 else { return 0 }
        var away = abs(angle - from).truncatingRemainder(dividingBy: 2 * .pi)
        if away > .pi { away = 2 * .pi - away }
        away = (away * away + 0.09).squareRoot() - 0.3
        let s = since - away / 3.6
        return s <= 0 ? 0 : size * exp(-s * 2.6) * exp(-away * 0.22) * sin(s * 24) * (1 - exp(-s * 10))
    }

    /// The strand and the drop, pulled straight out from the ring. Blurred together with a piece of the ring and cut
    /// sharp again, so they join like water.
    private static func drawDrop(_ context: GraphicsContext, _ s: Double, _ from: Double, _ pose: SaturnPose, _ cream: GraphicsContext.Shading, _ ring: Path) {
        let pulled = min(1, s / snap), flight = max(0, s - snap), x = min(1, flight / fly)
        func mix(_ a: CGPoint, _ b: CGPoint, _ t: Double) -> CGPoint { CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t) }
        let root = onRing(from + 0.3 * pulled, pose), first = onRing(from + 0.15, pose), end = onRing(from + 0.3, pose)
        let l = max(hypot(first.x, first.y), 1), out = CGPoint(x: first.x / l, y: first.y / l)
        func beyond(_ p: CGPoint, _ d: Double) -> CGPoint { CGPoint(x: p.x + out.x * d, y: p.y + out.y * d) }
        let top = beyond(first, reach * sin(pulled * .pi / 2))
        let tip = flight > 0 ? mix(root, top, exp(-flight * 13)) : top
        let drop = flight > 0 ? beyond(mix(top, end, x), 4 * throwUp * x * (1 - x)) : top
        context.drawLayer { layer in
            layer.clipToLayer { mask in
                mask.addFilter(.alphaThreshold(min: 0.5, color: .white))
                mask.addFilter(.blur(radius: 0.9))
                mask.drawLayer { shapes in
                    let white = GraphicsContext.Shading.color(.white)
                    shapes.fill(ring, with: white)
                    func dot(_ p: CGPoint, _ r: Double) { shapes.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)), with: white) }
                    for i in 0...12 {
                        let k = Double(i) / 12
                        dot(mix(root, tip, k), (2.1 - 0.6 * pulled) * (1 - 0.35 * sin(k * .pi) * pulled))
                    }
                    dot(drop, 2.7)
                }
            }
            layer.fill(Path(CGRect(x: -60, y: -60, width: 120, height: 120)), with: cream)
        }
    }

    /// Light orange light behind and below the logo. It stays put and only breathes.
    private static func drawGlow(_ context: GraphicsContext, _ pose: SaturnPose) {
        let size = 1 + pose.glow * pose.breath
        var c = context
        c.translateBy(x: pose.pull.x * 3, y: 4 + pose.pull.y * 2)
        c.scaleBy(x: 37 * size, y: 31 * size)
        c.fill(Path(ellipseIn: CGRect(x: -1, y: -1, width: 2, height: 2)),
               with: .radialGradient(glow, center: .zero, startRadius: 0, endRadius: 1))
    }

    private static let glow = Gradient(stops: [(0.90, 0), (0.72, 0.50), (0.38, 0.70), (0.11, 0.87), (0, 1)].map {
        Gradient.Stop(color: rgb(0xFFB26B).opacity($0.0 * 0.22), location: $0.1)     // a faint glow, about a fifth of the ghost's
    })

    private static func rgb(_ hex: Int) -> Color {
        Color(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}
