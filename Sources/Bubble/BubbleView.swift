import SwiftUI

/// The whole overlay: logo on top, glass bubble underneath, and the window it grows into.
/// Size and position always come from the model; this file only decides how it looks and moves.
struct OverlayView: View {
    @Bindable var model: BubbleModel
    var store: ChatStore
    var assistant: Assistant
    var talk: TalkMode
    var onDrag: (Bool) -> Void
    /// The pill's corner is dragged; true at the end.
    var onResize: (Bool) -> Void = { _ in }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// True once the current press has turned into a drag.
    @State private var moved = false
    /// True while the pill is turning into the window or back.
    @State private var morphing = false
    /// True once the window has finished opening. Its corner then holds a character drawn for that small size.
    @State private var settled = false
    @GestureState private var logoPressed = false
    @GestureState private var pillPressed = false

    private static let dragThreshold: CGFloat = 3

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            glass
            AnswerBox(model: model, asking: asking)
            logo
            if model.isOpen { WindowEdges(model: model).transition(.identity) }
        }
        .ignoresSafeArea()
        // With Reduce Motion, movements become a short fade.
        .transaction { if reduceMotion, $0.animation != nil { $0.animation = .easeOut(duration: 0.18) } }
        .task(id: model.isOpen) {
            morphing = true
            settled = false
            try? await Task.sleep(for: .seconds(0.35))
            if !Task.isCancelled { morphing = false; settled = model.isOpen }
        }
        // A drag that is cut short (hot key, screen change) must still end.
        .onChange(of: logoPressed || pillPressed) { _, down in
            if !down { DispatchQueue.main.async { finishDrag() } }
        }
    }

    /// The AI is waiting for an answer: the pill turns solid and a click on it opens the window.
    private var asking: Bool { assistant.confirm != nil || model.status == .needsOK }

    private var hint: String {
        if asking { return "Click to answer" }
        return model.listening ? "Click when you're done" : "Click and talk"
    }

    /// The three dots and the logo. Whoever opens the chat is done talking.
    private func openByHand() {
        model.open()
        talk.openedByHand()
    }

    /// A click on the pill itself.
    private func click() {
        guard !model.isOpen else { return }
        if asking { model.open() } else { talk.toggle() }
    }

    // MARK: Glass

    /// One shape for both the pill and the window, so opening and closing are a single morph.
    private var glass: some View {
        // Both contents hang from the top centre. The window's keeps its full size while the
        // shrinking glass clips it.
        ZStack(alignment: .top) {
            if model.isOpen {
                MainWindow(model: model, store: store, assistant: assistant)
                    .frame(width: model.openSize.width, height: model.openSize.height)
                    .transition(windowTransition)
            } else {
                PillContent(text: model.pillText, status: model.shownStatus, hovering: model.hovering, asking: asking,
                            hint: hint, click: click, open: openByHand,
                            stop: { assistant.stop(); talk.stop(); model.setStatus(.ready) },
                            resize: onResize,
                            normalSize: { withAnimation(reduceMotion ? nil : .pop) { model.setScale(1) }; model.saveScale() })
                    .transition(pillTransition)
            }
        }
        .transaction(shapeMotion) {
            $0.modifier(GlassShape(rect: model.glassRect, radius: model.cornerRadius,
                                   openness: model.isOpen ? 1 : 0,
                                   tintStrength: asking ? 0.94 : 0,
                                   drag: pillDrag, dragMask: model.isOpen ? .subviews : .all))
        }
    }

    /// The window's content waits for the glass to grow, and fades while the glass shrinks.
    private var windowTransition: AnyTransition {
        .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.16).delay(reduceMotion ? 0 : 0.03)),
                    removal: .opacity.animation(.easeOut(duration: 0.15)))
    }

    private var pillTransition: AnyTransition {
        .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.14).delay(reduceMotion ? 0 : 0.11)),
                    removal: .opacity.animation(.easeOut(duration: 0.08)))
    }

    /// How the glass and logo move. With Reduce Motion they change at once instead of flying
    /// across the screen. During a morph everything keeps the morph's curve, so a hover change
    /// halfway cannot swap in the shorter one.
    private func shapeMotion(_ transaction: inout Transaction) {
        if reduceMotion { transaction.animation = nil }
        else if morphing, transaction.animation != nil { transaction.animation = .morph }
    }

    // MARK: Logo

    /// The size the character is drawn at, so it is sharp both as the bubble and in the window's corner.
    private var drawn: CGFloat { model.isOpen && settled ? 1 : model.scale }

    private var logo: some View {
        LogoView(model: model, scale: drawn)
            .frame(width: 60 * drawn, height: 60 * drawn)
            .contentShape(Circle())
            .gesture(logoPress, including: model.isOpen ? .none : .all)
            .scaleEffect(logoPressed && !model.dragging && !reduceMotion ? 0.92 : 1)
            .animation(reduceMotion ? nil : .press(logoPressed), value: logoPressed)
            .transaction(shapeMotion) { content in
                content
                    .scaleEffect(logoScale)
                    .position(model.isOpen
                              ? CGPoint(x: model.openOrigin.x + 32, y: model.openOrigin.y + 32)
                              : model.anchor)
            }
            .allowsHitTesting(!model.isOpen)
            .accessibilityElement()
            .accessibilityLabel("Open Bubble")
            .accessibilityValue(model.shownStatus.rawValue)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { openByHand() }
            .accessibilityHidden(model.isOpen)
    }

    private var logoScale: CGFloat {
        if model.isOpen { return 0.5 / drawn }
        if reduceMotion { return 1 }
        return model.dragging ? 1.12 : (model.hovering ? 1.06 : 1)
    }

    // MARK: Gestures

    /// One gesture decides between click and drag, so a drag can never also open the window.
    private var logoPress: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($logoPressed) { _, down, _ in down = true }
            .onChanged { g in
                if moved || hypot(g.translation.width, g.translation.height) >= Self.dragThreshold { track() }
            }
            .onEnded { _ in if moved { finishDrag() } else if !model.isOpen { openByHand() } }
    }

    /// One gesture for clicks and drags on the pill. Its own buttons come first, so pressing them
    /// neither moves it nor starts listening.
    private var pillDrag: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($pillPressed) { _, down, _ in down = true }
            .onChanged { g in
                if moved || hypot(g.translation.width, g.translation.height) >= Self.dragThreshold { track() }
            }
            .onEnded { _ in if moved { finishDrag() } else { click() } }
    }

    private func track() {
        moved = true
        onDrag(false)
    }

    private func finishDrag() {
        guard moved else { return }
        moved = false
        onDrag(true)
    }
}

/// The glass itself. Size, corners, position and depth are animated as one value, so they can
/// never drift apart between the pill and the window.
private struct GlassShape<Drag: Gesture>: ViewModifier, Animatable {
    var rect: CGRect
    var radius: CGFloat
    /// 0 is the pill, 1 is the window.
    var openness: Double
    /// How solid the pill is on top of its glass.
    var tintStrength: Double
    var drag: Drag
    var dragMask: GestureMask
    @Environment(\.displayScale) private var displayScale

    var animatableData: AnimatablePair<CGRect.AnimatableData, AnimatablePair<CGFloat, AnimatablePair<Double, Double>>> {
        get { AnimatablePair(rect.animatableData, AnimatablePair(radius, AnimatablePair(openness, tintStrength))) }
        set {
            rect.animatableData = newValue.first
            radius = newValue.second.first
            openness = newValue.second.second.first
            tintStrength = newValue.second.second.second
        }
    }

    func body(content: Content) -> some View {
        // Never thinner than a sliver.
        let width = max(rect.size.width, 36), height = max(rect.size.height, 20)
        let open = min(max(openness, 0), 1)
        let shape = RoundedRectangle(cornerRadius: min(max(radius, 0), height / 2), style: .continuous)
        content
            .frame(width: width, height: height, alignment: .top)
            // Keeps the words readable when the wallpaper behind the glass is busy.
            .background {
                shape.fill(Theme.paper.opacity(0.62 + 0.38 * open))
                shape.fill(Theme.solid.opacity(min(max(tintStrength, 0), 1) * (1 - open)))
            }
            // One pixel of edge, so the glass keeps its outline on a wallpaper of its own colour.
            // Drawn two wide and clipped to its inner half: strokeBorder leaves stray ticks while the corners change.
            .overlay { shape.stroke(Theme.ink.opacity(0.12), lineWidth: 2 / displayScale).allowsHitTesting(false) }
            .clipShape(shape)
            .contentShape(shape)
            .glassEffect(.regular, in: shape)
            .shadow(color: .black.opacity(0.14 + 0.14 * open), radius: 9 + 23 * open, y: 3 + 11 * open)
            .gesture(drag, including: dragMask)
            .position(x: rect.midX, y: rect.midY)
    }
}

// MARK: - Pill

/// Everything it shows is passed in, so a change in the same instant as the close is never missed.
struct PillContent: View {
    var text: PillText
    var status: Status
    var hovering: Bool
    var asking: Bool
    var hint: String
    var click: () -> Void
    var open: () -> Void
    var stop: () -> Void
    var resize: (Bool) -> Void = { _ in }
    var normalSize: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A question for the user turns the pill solid; everything else stays glass.
    private var ink: Color { asking ? Theme.onSolid : Theme.ink }
    private var scale: CGFloat { text.scale }

    var body: some View {
        // The word and bars hold on to the left end and the buttons to the right one, so while the
        // pill grows nothing in it moves by itself.
        HStack(spacing: 6 * scale) {
            Color.clear
                .overlay(alignment: .leading) { words }
                .clipped()
                .contentShape(Rectangle())
                .help(hint)
                .accessibilityElement()
                .accessibilityLabel(asking ? "Answer Bubble's question" : "Talk to Bubble")
                .accessibilityValue(text.word.map { text.bars > 0 ? $0 + ", listening" : $0 } ?? "Listening")
                .accessibilityHint(hint)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { click() }
            if status.isActive {
                Button(action: stop) { StopLabel(scale: scale, ink: ink, paper: asking ? Theme.solid : Theme.onSolid) }
                    .buttonStyle(PressStyle()).help("Stop").accessibilityLabel("Stop")
                    .transition(bubble)
            }
            if hovering {
                Button(action: open) { DotsLabel(scale: scale, ink: ink) }
                    .buttonStyle(PressStyle()).help("Open chats").accessibilityLabel("Open chats")
                    .transition(bubble)
            }
        }
        .padding(.horizontal, (hovering ? 14 : 13) * scale)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .pointerStyle(.link)
        .overlay(alignment: .bottomTrailing) {
            if hovering {
                PillGrip(ink: ink, scale: scale, drag: resize, reset: normalSize).transition(bubble)
            }
        }
    }

    private var words: some View {
        ZStack(alignment: .leading) {
            HStack(spacing: text.gap) {
                if let word = text.word {
                    Text(word).font(Font(text.font)).foregroundStyle(ink)
                        .fixedSize().frame(width: text.wordWidth, height: text.lineHeight, alignment: .leading)
                }
                if text.bars > 0 { VolumeBars(count: text.bars, scale: scale) }
            }
            // Another word or another number of bars is a new picture: it fades over in its place.
            .id("\(text.word ?? "") \(text.bars)")
            .transition(swap)
        }
        .fixedSize()
    }

    /// The old word leaves before the new one arrives, so they are never read on top of each other.
    private var swap: AnyTransition {
        .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.14).delay(0.07)),
                    removal: .opacity.animation(.easeOut(duration: 0.07)))
    }

    /// Fades in while the pill grows, leaves quickly so it never covers the word.
    private var bubble: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(
            insertion: .scale(scale: 0.9).combined(with: .opacity),
            removal: .scale(scale: 0.95).combined(with: .opacity).animation(.easeOut(duration: 0.10)))
    }
}

/// How loud the microphone hears the user. The newest sound comes in on the right and flows to the left.
/// Only this small view follows the level, so nothing else redraws with it.
private struct VolumeBars: View {
    var count: Int
    var scale: CGFloat
    @State private var wave = Wave()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: reduceMotion ? 1 / 10 : 1 / 30)) { time in
            let heights = wave.heights(count, at: time.date, level: Wave.heard, flows: !reduceMotion)
            Canvas { context, size in
                for (i, loud) in heights.enumerated() {
                    let height = (2.5 + 13.5 * loud) * scale
                    let bar = CGRect(x: CGFloat(i) * 5.5 * scale, y: (size.height - height) / 2, width: 3 * scale, height: height)
                    context.fill(Path(roundedRect: bar, cornerRadius: scale), with: .color(Theme.glow))
                }
            }
        }
        .frame(width: (CGFloat(count) * 5.5 - 2.5) * scale, height: 17 * scale)
        .accessibilityHidden(true)
    }
}

/// The last moments of sound, for the bars.
@MainActor
private final class Wave {
    private var past: [Double] = []
    private var shown: [Double] = []
    private var last: Date?
    private var wait = 0.0

    /// The user's voice, 0 to 1, without the hiss of a quiet room. Bubble's own voice doesn't count.
    static var heard: Double { Speaker.shared.speaking ? 0 : min(1, max(0, (Voice.shared.level - 0.08) / 0.85)) }

    func heights(_ count: Int, at date: Date, level: Double, flows: Bool) -> [Double] {
        if past.count != count { past = Array(repeating: 0, count: count); shown = past }
        let elapsed = min(max(date.timeIntervalSince(last ?? date), 0), 0.1)
        last = date
        guard flows else {
            // Reduce Motion: the bars only get taller and shorter in their place.
            return (0..<count).map { level * (0.45 + 0.55 * sin(Double($0 + 1) / Double(count + 1) * .pi)) }
        }
        wait += elapsed
        if wait >= 0.07 { wait = 0; past.removeFirst(); past.append(level) }
        past[count - 1] = max(level, past[count - 1] * 0.9)
        let ease = 1 - exp(-elapsed * 20)
        for i in 0..<count { shown[i] += (past[i] - shown[i]) * ease }
        return shown
    }
}

/// A small square on a soft square key.
private struct StopLabel: View {
    var scale: CGFloat
    var ink: Color
    var paper: Color
    @State private var over = false

    var body: some View {
        RoundedRectangle(cornerRadius: 1.5 * scale)
            .fill(paper)
            .frame(width: 6 * scale, height: 6 * scale)
            .frame(width: 16 * scale, height: 16 * scale)
            .background(ink.opacity(over ? 1 : 0.86), in: RoundedRectangle(cornerRadius: 4 * scale))
            .animation(.tone, value: over)
            .frame(height: 24 * scale)
            .contentShape(Rectangle())
            .onHover { over = $0 }
            .pointerStyle(.link)
    }
}

/// Three bare dots. They only get darker under the mouse.
private struct DotsLabel: View {
    var scale: CGFloat
    var ink: Color
    @State private var over = false

    var body: some View {
        HStack(spacing: 4 * scale) {
            ForEach(0..<3, id: \.self) { _ in Circle().frame(width: 4.5 * scale, height: 4.5 * scale) }
        }
        .foregroundStyle(ink.opacity(over ? 1 : 0.75))
        .animation(.tone, value: over)
        // Nothing is drawn behind the dots; this is only the area that takes the click.
        // They sit to its right, so the space after them matches the space before the word.
        .padding(.trailing, scale)
        .frame(width: 32 * scale, height: 26 * scale, alignment: .trailing)
        .contentShape(Rectangle())
        .onHover { over = $0 }
        .pointerStyle(.link)
    }
}

/// Squeezes when pressed and springs back.
private struct PressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.7 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.92 : 1)
            .animation(reduceMotion ? nil : .press(configuration.isPressed), value: configuration.isPressed)
    }
}

// MARK: - Status looks

private extension Status {
    /// How lively the logo is.
    /// How fast Saturn's dot goes round, in radians a second: always the same calm turn, about 3.3 seconds a round.
    var orbit: Double { self == .paused ? 0 : 1.9 }

    var life: Life {
        switch self {
        case .ready, .needsOK: Life(speed: 1, wave: 2.4, float: 1.4, tilt: 0, glow: 0.04)
        case .listening: Life(speed: 1.7, wave: 3.6, float: 1.2, tilt: 0, glow: 0.10)
        case .thinking: Life(speed: 1.1, wave: 2.6, float: 1.6, tilt: 4, glow: 0.07)
        case .working: Life(speed: 1.6, wave: 2.8, float: 2.4, tilt: 1.5, glow: 0.08)
        case .paused: Life(speed: 0.4, wave: 1.6, float: 0, tilt: 0, glow: 0)
        }
    }
}

/// Wave is in the character's own 100-point units, float in points, tilt in degrees.
private struct Life {
    var speed = 0.0, wave = 0.0, float = 0.0, tilt = 0.0, glow = 0.0

    mutating func ease(towards other: Life, by amount: Double) {
        speed += (other.speed - speed) * amount
        wave += (other.wave - wave) * amount
        float += (other.float - float) * amount
        tilt += (other.tilt - tilt) * amount
        glow += (other.glow - glow) * amount
    }
}

// MARK: - Logo

/// Saturn, the logo, on a light orange glow. Its dot always goes round at the same calm speed, and the
/// whole of it leans towards the mouse. `WayzerrCharacter` below is the logo it replaced, kept for going back.
struct LogoView: View {
    var model: BubbleModel
    /// 1 is a character in a box of 60 points.
    var scale: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var jelly = Jelly()
    @State private var asleep = false
    @State private var nudge = 0

    var body: some View {
        // Only this small view redraws. It sleeps while the window is open.
        TimelineView(.animation(minimumInterval: model.hovering || SaturnPlop.shared.active ? 1 / 60 : 1 / 30,
                                paused: (asleep && !SaturnPlop.shared.active) || reduceMotion)) { context in
            let pose = reduceMotion ? JellyPose() : jelly.pose(at: context.date, model: model)
            SaturnCharacter(pose: SaturnPose(pull: pose.pull, orbit: reduceMotion ? -0.35 : pose.orbit, breath: pose.breath,
                                             float: pose.life.float, glow: pose.life.glow,
                                             attention: pose.attention, hearing: pose.hearing), now: context.date)
                .frame(width: 104 * scale, height: 104 * scale)
                .frame(width: 60 * scale, height: 60 * scale)
        }
        .saturation(model.status == .paused ? 0.45 : 1)
        // One hop when it needs an answer.
        .keyframeAnimator(initialValue: CGFloat(1), trigger: nudge) { view, scale in
            view.scaleEffect(scale, anchor: .bottom)
        } keyframes: { _ in
            SpringKeyframe(1.16, duration: 0.18, spring: .snappy)
            SpringKeyframe(1, duration: 0.5, spring: .bouncy)
        }
        .onChange(of: model.status) { _, new in if new == .needsOK && !reduceMotion { nudge += 1 } }
        .task(id: model.isOpen) {
            asleep = false
            guard model.isOpen else { return }
            // Let the shape settle in its corner first.
            try? await Task.sleep(for: .seconds(1.2))
            if !Task.isCancelled { asleep = true }
        }
    }
}

/// Everything needed to draw one frame. The default is the exact, still logo.
private struct JellyPose {
    var life = Life()
    var phase = 0.0
    /// Which way and how strongly the mouse pulls; about 1 long at most.
    var pull = CGPoint.zero
    var blink = 0.0
    /// 0 to 1: leaning in with wide eyes while the user may speak.
    var attention = 0.0
    /// 0 to 1: a little ripple that follows how loud the user speaks.
    var hearing = 0.0
    /// Where Saturn's white dot is on its ring, in radians.
    var orbit = -0.35
    /// One slow, even rise and fall, shared by the float, the face and the glow.
    var breath: Double { sin(phase) }
}

/// Remembers the movement between frames. The pull is a real spring, so both its direction and
/// its strength are always smooth, even when the mouse arrives, leaves or crosses over.
@MainActor
private final class Jelly {
    private var state = JellyPose()
    private var velocity = CGPoint.zero
    private var last: Date?
    private var untilBlink = 2.5

    func pose(at date: Date, model: BubbleModel) -> JellyPose {
        // The time since the last frame, kept small after a sleep so nothing leaps.
        let elapsed = min(max(date.timeIntervalSince(last ?? date), 0), 0.05)
        last = date
        guard elapsed > 0 else { return state }

        var target = CGPoint.zero
        if let mouse = model.pointer {
            let dx = mouse.x - model.anchor.x, dy = mouse.y - model.anchor.y
            let reach = max(hypot(dx, dy), 26 * model.scale)
            target = CGPoint(x: dx / reach, y: dy / reach)
        }
        let steps = 6, dt = elapsed / Double(steps)
        for _ in 0..<steps {
            velocity.x += ((target.x - state.pull.x) * 150 - velocity.x * 12) * dt
            velocity.y += ((target.y - state.pull.y) * 150 - velocity.y * 12) * dt
            state.pull.x += velocity.x * dt
            state.pull.y += velocity.y * dt
        }
        state.life.ease(towards: model.shownStatus.life, by: 1 - exp(-elapsed * 5))
        state.attention += ((model.listening ? 1 : 0) - state.attention) * (1 - exp(-elapsed * 9))
        let heard = model.listening ? Wave.heard : 0
        state.hearing += (heard - state.hearing) * (1 - exp(-elapsed * 14))
        state.phase += elapsed * 1.7 * state.life.speed
        let plop = SaturnPlop.shared
        plop.advance(by: elapsed, usual: model.shownStatus.orbit)
        state.orbit = plop.orbit
        plop.pose = SaturnPose(pull: state.pull, orbit: state.orbit, breath: state.breath, float: state.life.float,
                               glow: state.life.glow, attention: state.attention, hearing: state.hearing)

        untilBlink -= elapsed
        if untilBlink < -0.18 { untilBlink = .random(in: 2.8...5.5) }
        state.blink = untilBlink < 0 ? sin(min(-untilBlink / 0.18, 1) * .pi) : 0
        return state
    }
}

/// The Wayzerr mark, drawn from brand/wayzerr-mark-face.svg in the same 100-point units.
/// The outline is soft; the face only shifts, so it stays crisp. All movement happens inside the
/// canvas: moving the view itself snaps to whole pixels, which makes slow floating look jerky.
private struct WayzerrCharacter: View {
    var pose: JellyPose

    /// Points on screen for one unit of the drawing.
    private static let scale = 0.6
    private static let tilt = -8.0 * .pi / 180

    var body: some View {
        // The pull, turned into the tilted space the character is drawn in.
        let c = cos(-Self.tilt), s = sin(-Self.tilt)
        let pull = CGPoint(x: pose.pull.x * c - pose.pull.y * s, y: pose.pull.x * s + pose.pull.y * c)

        Canvas { context, size in
            context.translateBy(x: size.width / 2, y: size.height / 2)
            // Drawn at its real size: the lines are redrawn larger, not a picture stretched.
            context.scaleBy(x: size.width / 104, y: size.width / 104)
            Self.drawGlow(context, pose)
            context.translateBy(x: 0, y: -pose.life.float * pose.breath)
            // Listening: head to one side, a little closer, nodding along with the voice.
            context.rotate(by: .degrees(pose.life.tilt * sin(pose.phase * 0.6) + pose.attention * 9))
            let near = 1 + pose.attention * 0.05
            context.scaleBy(x: near * (1 + pose.hearing * 0.03), y: near * (1 - pose.hearing * 0.045))
            context.scaleBy(x: Self.scale, y: Self.scale)
            context.rotate(by: .radians(Self.tilt))
            context.translateBy(x: -50, y: -51)

            let body = Self.softened(pose, pull)
            context.fill(body, with: .linearGradient(
                Gradient(colors: [Self.rgb(0xFFBE85), Self.rgb(0xFF8E3A), Self.rgb(0xE8691E)]),
                startPoint: CGPoint(x: 78, y: 15.9), endPoint: CGPoint(x: 26, y: 90)))

            // Shading at the feet and a highlight at the top, kept inside the body.
            context.drawLayer { inside in
                inside.clip(to: body)
                Self.softOval(&inside, 22, 92, 53, 35, core: 0.62, Self.rgb(0xB8470A), 0.36)
                inside.fill(Path(CGRect(x: -20, y: -20, width: 140, height: 140)), with: .radialGradient(
                    Gradient(colors: [.white.opacity(0.38), .white.opacity(0)]),
                    center: CGPoint(x: 36, y: 20), startRadius: 0, endRadius: 48))
            }

            // The face drifts with the body and leans towards the mouse.
            let drift = pose.life.wave * 0.25
            context.translateBy(x: pull.x * 4 + drift * sin(pose.phase * 0.8),
                                y: pull.y * 4 - drift * pose.breath)
            Self.softOval(&context, 30.5, 57.6, 8, 5.5, core: 0.45, Self.rgb(0xFF5236), 0.5)
            Self.softOval(&context, 78.4, 57.6, 6.8, 5.3, core: 0.42, Self.rgb(0xFF5236), 0.5)
            let ink = GraphicsContext.Shading.color(Self.rgb(0x1A1008))
            context.stroke(Self.smile, with: ink, style: StrokeStyle(lineWidth: 3.1, lineCap: .round))
            context.translateBy(x: pull.x * 2, y: pull.y * 2)
            context.fill(eye(x: 37, width: 10), with: ink)
            context.fill(eye(x: 65, width: 7.6), with: ink)
        }
        .allowsHitTesting(false)
    }

    /// Light orange light behind and below the character. It stays put and only breathes.
    private static func drawGlow(_ context: GraphicsContext, _ pose: JellyPose) {
        let size = 1 + pose.life.glow * pose.breath
        var c = context
        // Ends just above the pill, so it never stains the glass.
        c.translateBy(x: pose.pull.x * 3, y: 4 + pose.pull.y * 2)
        c.scaleBy(x: 37 * size, y: 31 * size)
        c.fill(Path(ellipseIn: CGRect(x: -1, y: -1, width: 2, height: 2)),
               with: .radialGradient(glow, center: .zero, startRadius: 0, endRadius: 1))
    }

    private static let glow = Gradient(stops: [(0.90, 0), (0.72, 0.50), (0.38, 0.70), (0.11, 0.87), (0, 1)].map {
        Gradient.Stop(color: rgb(0xFFB26B).opacity($0.0), location: $0.1)
    })

    private func eye(x: Double, width: Double) -> Path {
        let height = (19 + 4 * pose.attention) * (1 - 0.84 * pose.blink)
        let x = x - 0.8 * pose.attention, width = width + 1.6 * pose.attention
        return Path(roundedRect: CGRect(x: x, y: 44.5 - height / 2, width: width, height: height),
                    cornerRadius: min(width, height) / 2, style: .circular)
    }

    /// The ghost with slow waves running round it and a bulge towards the pull.
    private static func softened(_ pose: JellyPose, _ pull: CGPoint) -> Path {
        let strength = hypot(pull.x, pull.y), wave = pose.life.wave + pose.hearing * 1.2, phase = pose.phase
        guard wave > 0 || strength > 0 else { return ghost }
        let ux = strength > 0.0001 ? pull.x / strength : 0, uy = strength > 0.0001 ? pull.y / strength : 0

        var path = Path()
        for (i, p) in outline.enumerated() {
            let dx = p.x - 50, dy = p.y - 51
            let distance = max(hypot(dx, dy), 1), nx = dx / distance, ny = dy / distance
            let angle = atan2(dy, dx)
            // 1 straight towards the mouse, 0 at the sides and behind.
            let facing = max(0, nx * ux + ny * uy)
            let bulge = facing * facing * strength
            var out = wave * (0.50 * sin(2 * angle + phase)
                              + 0.32 * sin(3 * angle - phase * 1.3)
                              + 0.18 * sin(5 * angle + phase * 1.7))
            // Small wrinkles that run through the bulge.
            out += bulge * 1.0 * sin(7 * angle - phase * 4)
            // The sides pull in a little, as if the jelly were stretched.
            let side = -nx * uy + ny * ux
            let pinch = -2.5 * strength * side
            let q = CGPoint(x: p.x + nx * out + ux * (bulge * 9 + strength * 2) - uy * pinch,
                            y: p.y + ny * out + uy * (bulge * 9 + strength * 2) + ux * pinch)
            if i == 0 { path.move(to: q) } else { path.addLine(to: q) }
        }
        path.closeSubpath()
        return path
    }

    /// An oval with a soft edge, made from a gradient: a real blur on every frame costs far more.
    private static func softOval(_ context: inout GraphicsContext, _ x: Double, _ y: Double, _ rx: Double, _ ry: Double,
                                 core: Double, _ color: Color, _ opacity: Double) {
        var c = context
        c.translateBy(x: x, y: y)
        c.scaleBy(x: rx, y: ry)
        c.fill(Path(ellipseIn: CGRect(x: -1, y: -1, width: 2, height: 2)), with: .radialGradient(
            Gradient(stops: [.init(color: color.opacity(opacity), location: core),
                             .init(color: color.opacity(opacity * 0.5), location: (1 + core) / 2),
                             .init(color: color.opacity(0), location: 1)]),
            center: .zero, startRadius: 0, endRadius: 1))
    }

    private static func rgb(_ hex: Int) -> Color {
        Color(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }

    private static let smile = Path { p in
        p.move(to: CGPoint(x: 48.3, y: 60.2))
        p.addQuadCurve(to: CGPoint(x: 62.1, y: 60.2), control: CGPoint(x: 55.2, y: 68.6))
    }

    private static let ghost = Path { p in
        func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }
        p.move(to: pt(50, 12))
        p.addCurve(to: pt(90, 51), control1: pt(80, 12), control2: pt(90, 38))
        p.addLine(to: pt(90, 74))
        p.addCurve(to: pt(75, 90), control1: pt(90, 83), control2: pt(84, 90))
        p.addCurve(to: pt(58, 80), control1: pt(66, 90), control2: pt(62, 84))
        p.addQuadCurve(to: pt(42, 80), control: pt(50, 74))
        p.addCurve(to: pt(25, 90), control1: pt(38, 84), control2: pt(34, 90))
        p.addCurve(to: pt(10, 74), control1: pt(16, 90), control2: pt(10, 83))
        p.addLine(to: pt(10, 51))
        p.addCurve(to: pt(50, 12), control1: pt(10, 38), control2: pt(20, 12))
        p.closeSubpath()
    }

    /// The same ghost as evenly spaced points, worked out once.
    private static let outline: [CGPoint] = (0..<160).compactMap {
        ghost.trimmedPath(from: 0, to: max(Double($0) / 160, 0.0001)).currentPoint
    }
}
