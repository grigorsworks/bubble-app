import AppKit
@preconcurrency import AVFoundation

/// "Every time I snap, press send." Sounds the user makes do something, but only during a call: the microphone for it
/// is on while a call is on and there is something to listen for.
@MainActor
final class Sounds {
    static let shared = Sounds()

    enum Action: Equatable {
        /// Keys to press, or a button with this name, in the window that was in front when it was set up.
        case keys(String), button(String)
        /// Words for the AI, as if the user had said them. Everything risky in them is asked about as always.
        case words(String)
    }
    struct Rule {
        /// The Mac's own name for it, or the name the user taught it under.
        var sound: String
        var action: Action
        /// For keys and buttons: only here.
        var app: FrontApp?
        var window: AXUIElement?
        /// The kind of question that got a yes, such as sending. Nil when the key did nothing that needs one.
        var agreed: String?
    }

    private(set) var rules: [Rule] = []
    private(set) var taught: [SoundEar.Taught] = []
    /// Does it. Returns why not, in a few words, or nil.
    var onRule: ((Rule) async -> String?)?
    static let most = 8

    private var inCall = false
    private var microphone: SoundMicrophone?
    private var teaching: ((SoundPrint) -> Void)?
    private var working = false
    private var last: [String: ContinuousClock.Instant] = [:]
    private var complained: ContinuousClock.Instant?
    private static let key = "taughtSounds"

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key), let saved = try? JSONDecoder().decode([SoundEar.Taught].self, from: data) { taught = saved }
    }

    // MARK: Setting up

    /// The call begins or ends. With it goes everything that was set up; what was taught stays.
    func call(_ on: Bool) {
        guard on != inCall else { return }
        inCall = on
        if !on { rules = [] }
        listen()
    }

    var ready: Bool { inCall }

    func add(_ rule: Rule) -> Bool {
        rules.removeAll { $0.sound == rule.sound }
        guard rules.count < Self.most else { return false }
        rules.append(rule)
        listen()
        return true
    }

    /// Stops listening for one sound, or for all of them. Returns how many went.
    @discardableResult func cancel(_ sound: String? = nil) -> Int {
        let before = rules.count
        rules.removeAll { sound == nil || $0.sound == sound }
        listen()
        return before - rules.count
    }

    func forget(_ name: String) -> Bool {
        let before = taught.count
        taught.removeAll { $0.name == name }
        cancel(name)
        save()
        return taught.count < before
    }

    var list: String {
        let on = rules.isEmpty ? "No sound does anything right now." : "On until the call ends: " + rules.map { rule in
            Self.shown(rule.sound) + " → " + { switch rule.action { case .keys(let k): "press \(k)"; case .button(let b): "press “\(b)”"; case .words(let w): w } }()
        }.joined(separator: "; ") + "."
        return on + (taught.isEmpty ? "" : " Taught: " + taught.map(\.name).joined(separator: ", ") + ".")
    }

    /// The user makes the sound a few times and Bubble remembers what it is like. Nil when it worked, else why not.
    func teach(_ name: String, stopped: () -> Bool) async -> String? {
        guard inCall else { return "Sounds only work during a call. The user can start one with a click on the pill." }
        guard teaching == nil else { return "Another sound is being taught already." }
        guard taught.count < 20 || taught.contains(where: { $0.name == name }) else { return "Twenty sounds are taught already. Forget one first." }
        Speaker.shared.say("Make the sound four times, with a short pause in between.")
        AgentCursor.shared.alert("Make the sound four times")
        let clock = ContinuousClock()
        let talked = clock.now + .seconds(8)
        while Speaker.shared.speaking, clock.now < talked, !stopped() { try? await Task.sleep(for: .milliseconds(50)) }
        try? await Task.sleep(for: .milliseconds(350))      // The room's echo of it.
        var prints: [SoundPrint] = []
        teaching = { prints.append($0) }
        defer { teaching = nil; listen() }
        listen()
        let end = clock.now + .seconds(15)
        while clock.now < end, !stopped(), inCall {
            if prints.count >= 4, let found = Self.alike(prints, atLeast: 4) {
                taught.removeAll { $0.name == name }
                taught.append(found.taught(name))
                save()
                return nil
            }
            try? await Task.sleep(for: .milliseconds(80))
        }
        if stopped() || !inCall { return "Stopped." }
        if let microphone, !microphone.works { return "No sound comes from the microphone." }
        if let found = Self.alike(prints, atLeast: 3) {
            taught.removeAll { $0.name == name }
            taught.append(found.taught(name))
            save()
            return nil
        }
        return prints.count < 3 ? "Only \(prints.count) clear sounds were heard. Louder, or closer to the Mac." : "The sounds were too different from each other. Try again, the same each time."
    }

    /// The ones that are the same sound, without a word or a bump in between. Nil when there are too few.
    nonisolated static func alike(_ prints: [SoundPrint], atLeast: Int) -> Examples? {
        var left = prints
        while left.count >= atLeast {
            if let limit = SoundPrint.limit(left) { return Examples(prints: Array(left.suffix(8)), limit: limit) }
            let far = left.indices.max { a, b in
                func near(_ i: Int) -> Float { left.indices.filter { $0 != i }.map { left[i].distance(to: left[$0]) }.min() ?? 0 }
                return near(a) < near(b)
            }
            left.remove(at: far!)
        }
        return nil
    }
    struct Examples {
        var prints: [SoundPrint], limit: Float
        func taught(_ name: String) -> SoundEar.Taught { .init(name: name, prints: prints, limit: limit) }
    }

    private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(taught), forKey: Self.key) }

    // MARK: Names

    enum Found: Equatable { case sound(String), several([String]), none }

    /// What the user calls it, as one of the sounds: taught ones first, then the Mac's own.
    nonisolated static func find(_ words: String, taught: [String], known: [String] = SoundEar.builtIn) -> Found {
        func stem(_ w: Substring) -> String {
            var w = String(w)
            if w.count > 3, w.hasSuffix("s"), !w.hasSuffix("ss") { w.removeLast() }
            for end in ["ping", "bing", "ting", "ing", "e"] where w.count > end.count + 2 && w.hasSuffix(end) {
                w.removeLast(end.count)
                if end == "ping" || end == "bing" || end == "ting" { w.append(end.first!) }
                break
            }
            // snapp → snap, clapp → clap
            if w.count > 3, w.last == w.dropLast().last { w.removeLast() }
            return w
        }
        func parts(_ t: String) -> Set<String> {
            Set(t.lowercased().split { !$0.isLetter && !$0.isNumber }.map(stem)).subtracting(["my", "a", "the", "of", "sound", "nois", "i", "with"])
        }
        let said = parts(words)
        guard !said.isEmpty else { return .none }
        if let t = taught.first(where: { parts($0) == said }) { return .sound(t) }
        if said.contains("tongu") || said.contains("mouth") || said.contains("lip") { return .none }   // Not the Mac's “click”, which is a switch.
        if said == ["snap"] || said == ["finger", "snap"] || said == ["snap", "finger"] { return .sound("finger_snapping") }
        if let k = known.first(where: { parts($0) == said }) { return .sound(k) }
        let some = known.filter { parts($0).isSuperset(of: said) }
        return some.isEmpty ? .none : some.count == 1 ? .sound(some[0]) : .several(Array(some.prefix(8)))
    }

    nonisolated static func shown(_ sound: String) -> String { sound.replacingOccurrences(of: "_", with: " ") }

    // MARK: Listening

    private func listen() {
        microphone?.stop()
        microphone = nil
        guard inCall, teaching != nil || !rules.isEmpty else { return }
        let wanted = Set(rules.map(\.sound))
        let mine = taught.filter { wanted.contains($0.name) }
        let known = wanted.subtracting(mine.map(\.name))
        guard let ear = try? SoundEar(known: teaching == nil ? known : [], taught: teaching == nil ? mine : []) else { return }
        ear.onSound = { name, _ in DispatchQueue.main.async { MainActor.assumeIsolated { Sounds.shared.heard(name) } } }
        if teaching != nil { ear.onPrint = { print in DispatchQueue.main.async { MainActor.assumeIsolated { Sounds.shared.teaching?(print) } } } }
        microphone = SoundMicrophone(ear)
    }

    private func heard(_ name: String) {
        guard inCall, teaching == nil, !working, let rule = rules.first(where: { $0.sound == name }) else { return }
        let now = ContinuousClock.now
        // One at a time: a snap and its echo are one.
        if let before = last[name], now - before < .milliseconds(700) { return }
        last[name] = now
        working = true
        Task {
            let why = await onRule?(rule)
            working = false
            // Said now and then, not at every snap.
            if let why, complained.map({ ContinuousClock.now - $0 > .seconds(8) }) ?? true {
                complained = .now
                Speaker.shared.say(why)
            }
        }
    }
}

/// The microphone as it is. The one for words takes out everything that isn't a voice, and with it every snap.
private final class SoundMicrophone: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let session = AVCaptureSession(), ear: SoundEar
    private let queue = DispatchQueue(label: "bubble.sounds")
    private let lock = NSLock()
    private var arrived = false, on = true
    private let turner = SoundTurner()
    private var watch: NSObjectProtocol?
    var works: Bool { lock.withLock { arrived } }

    init(_ ear: SoundEar) {
        self.ear = ear
        super.init()
        queue.async { self.open() }
        // Headphones went on or off: carry on with the microphone there is now.
        watch = NotificationCenter.default.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.queue.asyncAfter(deadline: .now() + 0.5) { if self.lock.withLock({ self.on }) { self.open() } }
        }
    }

    private func open() {
        guard lock.withLock({ on }), let device = AVCaptureDevice.default(for: .audio), let input = try? AVCaptureDeviceInput(device: device) else { return }
        session.beginConfiguration()
        session.inputs.forEach(session.removeInput)
        if session.canAddInput(input) { session.addInput(input) }
        if session.outputs.isEmpty {
            let output = AVCaptureAudioDataOutput()
            output.setSampleBufferDelegate(self, queue: queue)
            if session.canAddOutput(output) { session.addOutput(output) }
        }
        session.commitConfiguration()
        if !session.isRunning { session.startRunning() }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard lock.withLock({ arrived = true; return on }), let sound = turner.take(sample) else { return }
        ear.hear(sound)
    }

    func stop() {
        lock.withLock { on = false }
        if let watch { NotificationCenter.default.removeObserver(watch) }
        watch = nil
        queue.async { self.session.stopRunning() }
    }
}

/// Turns whatever a microphone sends, at any rate and with any number of channels, into what the ear takes.
final class SoundTurner {
    private var converter: AVAudioConverter?

    func take(_ sample: CMSampleBuffer) -> AVAudioPCMBuffer? {
        let count = CMSampleBufferGetNumSamples(sample)
        guard count > 0, let kind = CMSampleBufferGetFormatDescription(sample) else { return nil }
        let format = AVAudioFormat(cmAudioFormatDescription: kind)
        guard let raw = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else { return nil }
        raw.frameLength = AVAudioFrameCount(count)
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(count), into: raw.mutableAudioBufferList) == noErr else { return nil }
        return turn(raw)
    }

    func turn(_ raw: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if converter?.inputFormat != raw.format {
            converter = AVAudioConverter(from: raw.format, to: SoundEar.format)
            // Several microphones in one: the first will do.
            if raw.format.channelCount > 1 { converter?.channelMap = [0] }
        }
        let room = AVAudioFrameCount(Double(raw.frameLength) * SoundEar.rate / raw.format.sampleRate) + 64
        guard let converter, let out = AVAudioPCMBuffer(pcmFormat: SoundEar.format, frameCapacity: room) else { return nil }
        var given = false
        converter.convert(to: out, error: nil) { _, status in
            status.pointee = given ? .noDataNow : .haveData
            defer { given = true }
            return given ? nil : raw
        }
        return out.frameLength > 0 ? out : nil
    }
}
