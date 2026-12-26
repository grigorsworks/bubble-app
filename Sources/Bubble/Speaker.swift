import AVFoundation
import NaturalLanguage
import SwiftUI

/// Bubble's voice: reads answers aloud with Kokoro, on this computer. Nothing is sent anywhere.
@MainActor @Observable
final class Speaker {
    static let shared = Speaker()

    struct Persona: Identifiable { let id: Int; let name: String }
    /// Places in the voice file, in Kokoro's own order.
    static let personas = [Persona(id: 3, name: "Heart"), Persona(id: 2, name: "Bella"), Persona(id: 9, name: "Sarah"),
                           Persona(id: 16, name: "Michael"), Persona(id: 14, name: "Fenrir"), Persona(id: 18, name: "Puck")]

    /// The user's switch.
    var on: Bool { didSet { UserDefaults.standard.set(on, forKey: "speakAnswers"); if !on { hush() } } }
    var persona: Int { didSet { UserDefaults.standard.set(persona, forKey: "speakVoice") } }
    var speed: Double { didSet { UserDefaults.standard.set(speed, forKey: "speakSpeed") } }
    /// Something is being said, or about to be.
    private(set) var speaking = false

    @ObservationIgnored private let mouth: Mouth
    /// The reply being read, and how far it is.
    @ObservationIgnored private var reply: UUID?
    @ObservationIgnored private var text = Spoken()
    /// The reply that was cut off: what is still being written of it stays unsaid.
    @ObservationIgnored private var left: UUID?
    /// What was said lately, so Bubble doesn't take its own voice for the user's.
    @ObservationIgnored private var recent: [[String]] = []
    @ObservationIgnored private var silentSince = ContinuousClock.now
    @ObservationIgnored private var rest: Task<Void, Never>?
    /// Told once this line, and with it all before it, was heard to its last word. A hush drops it.
    @ObservationIgnored private var told: (line: Int, done: () -> Void)?

    var works: Bool { mouth.works }

    private init() {
        let stored = UserDefaults.standard
        on = stored.object(forKey: "speakAnswers") as? Bool ?? true
        let voice = stored.integer(forKey: "speakVoice")
        persona = Self.personas.contains { $0.id == voice } ? voice : 3
        speed = stored.object(forKey: "speakSpeed") as? Double ?? 1
        mouth = Mouth(folder: Bundle.main.resourceURL?.appending(path: "Kokoro"),
                      library: Bundle.main.privateFrameworksURL?.appending(path: "libbubblevoice.dylib"))
        mouth.onSilence = { [weak self] line, whole in DispatchQueue.main.async { MainActor.assumeIsolated { self?.silent(after: line, whole: whole) } } }
    }

    /// Loads the voice before it is needed, so the first word comes quickly.
    func warmUp() {
        guard on else { return }
        rest?.cancel()
        mouth.warmUp()
        if !speaking { letGoLater() }
    }

    /// `whole` is the reply so far. Complete sentences are said at once.
    func read(_ whole: String, of id: UUID, final: Bool) {
        guard on, id != left else { return }
        if reply != id { hush(); reply = id; text = Spoken() }
        text.take(whole, final: final).forEach { say($0) }
    }

    /// One line of its own, such as a question. `heard` comes when it was played to the end, never when it was cut off.
    func say(_ line: String, heard: (() -> Void)? = nil) {
        let line = Spoken.clean(line)
        guard on, !line.isEmpty else { return }
        rest?.cancel()
        speaking = true
        recent.append(Words.tokens(line).map(\.word))
        if recent.count > 12 { recent.removeFirst() }
        let number = mouth.say(line, persona: persona, speed: Float(speed))
        if let heard { told = (number, heard) }
    }

    /// For the tests: as if this was just said, without a sound.
    func pretend(_ line: String, number: Int = 0, heard: (() -> Void)? = nil) { told = heard.map { (number, $0) }; recent.append(Words.tokens(line).map(\.word)); silentSince = .now + .seconds(20) }

    /// The example in Settings, also with the switch off.
    func sample() {
        hush()
        rest?.cancel()
        speaking = true
        let line = "Hi, I'm Bubble. This is how I sound."
        recent.append(Words.tokens(line).map(\.word))
        mouth.say(line, persona: persona, speed: Float(speed))
    }

    /// Quiet, at once. The rest of this reply isn't read either.
    func hush() {
        if let reply { left = reply }
        reply = nil
        told = nil
        guard speaking else { return }
        mouth.hush()
        finished()
    }

    /// Not private, because the tests can only pretend that something was heard.
    func silent(after line: Int, whole: Bool) {
        finished()
        // An older silence can arrive after a new line was asked for.
        guard let told, told.line <= line else { return }
        self.told = nil
        if whole { told.done() }
    }

    private func finished() {
        speaking = false
        silentSince = .now
        letGoLater()
    }

    /// The voice needs about half a gigabyte of memory, so it doesn't stay loaded while nobody talks.
    private func letGoLater() {
        rest?.cancel()
        rest = Task { [weak self] in
            try? await Task.sleep(for: .seconds(120))
            if !Task.isCancelled { self?.mouth.letGo() }
        }
    }

    /// How many of the first words heard are Bubble's own voice. The Mac normally takes them out of the
    /// microphone; this is for when it can't.
    func echo(in heard: [String]) -> Int {
        guard speaking || ContinuousClock.now - silentSince < .seconds(1.5), !heard.isEmpty else { return 0 }
        // These only ever stop things, so they always count as the user's.
        if heard.count == 1, ["stop", "no", "cancel", "nein", "stopp"].contains(heard[0]) { return 0 }
        let said = recent.suffix(4).flatMap { $0 }
        func same(_ i: Int, _ j: Int) -> Bool {
            // The last word may be only half heard so far: "sun" for "sunny".
            i < said.count && j < heard.count && (said[i] == heard[j] || j == heard.count - 1 && said[i].hasPrefix(heard[j]))
        }
        var best = 0
        for start in said.indices where same(start, 0) {
            var i = start, j = 0
            while j < heard.count, i < said.count {
                if same(i, j) { i += 1; j += 1; best = max(best, j); continue }
                // A misheard word in the middle doesn't make the rest the user's, if two words after it fit again.
                guard let (di, dj) = [(1, 1), (1, 0), (0, 1), (1, 2), (2, 1)].first(where: { same(i + $0.0, j + $0.1) && same(i + $0.0 + 1, j + $0.1 + 1) }) else { break }
                i += di; j += dj
            }
        }
        return best
    }
}

/// Makes the sound and plays it. One sentence is prepared while the one before it is playing.
final class Mouth: @unchecked Sendable {
    private typealias Open = @convention(c) (UnsafeRawPointer?, Int, Int32) -> UnsafeMutableRawPointer?
    private typealias Close = @convention(c) (UnsafeMutableRawPointer?) -> Void
    private typealias Say = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<Int64>?, Int, UnsafePointer<Float>?, Float,
                                            UnsafeMutablePointer<Int>?) -> UnsafeMutablePointer<Float>?
    private typealias Free = @convention(c) (UnsafeMutablePointer<Float>?) -> Void
    private struct Engine { var handle: UnsafeMutableRawPointer, say: Say, free: Free, close: Close, words: Pronouncer, styles: Data }

    private let folder: URL?, library: URL?
    /// The model works on one, the loudspeaker on the other, so quiet never waits for a sentence.
    private let thinking = DispatchQueue(label: "bubble.voice", qos: .userInitiated)
    private let playing = DispatchQueue(label: "bubble.loudspeaker", qos: .userInitiated)
    private let lock = NSLock()
    /// Goes up with every hush; sound made for an older number is thrown away.
    private var turn = 0
    private var waiting = 0
    /// The number of the newest line, and what is known about hearing everything since the last silence.
    private var lines = 0, heard = Heard()

    /// Whether what is played can be heard. The player says that it is done also when the Mac is muted.
    struct Heard {
        private var all = true
        /// Something couldn't be made or played.
        mutating func lost() { all = false }
        /// Asked as the sound begins and as each part of it ends.
        mutating func check(_ sound: MacSound?) { if sound?.canBeHeard != true { all = false } }
        mutating func end() -> Bool { defer { all = true }; return all }
    }
    private func check() { let sound = MacSound.read(); lock.withLock { heard.check(sound) } }

    private var engine: Engine?
    private let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
    private var loudspeaker: AVAudioEngine?
    private var player = AVAudioPlayerNode()
    private var pending: [(id: Int, sound: AVAudioPCMBuffer)] = []
    private var count = 0
    private var observer: NSObjectProtocol?
    private let system = AVSpeechSynthesizer()

    /// Everything that was asked for has been heard: up to which line, and whether all of it could be heard.
    var onSilence: (@Sendable (Int, Bool) -> Void)?

    init(folder: URL?, library: URL?) { self.folder = folder; self.library = library }

    var works: Bool {
        guard let folder, let library else { return false }
        return FileManager.default.fileExists(atPath: folder.appending(path: "model.int8.onnx").path)
            && FileManager.default.fileExists(atPath: library.path)
    }

    func warmUp() { thinking.async { _ = self.ready() } }

    func letGo() {
        thinking.async { [self] in
            guard lock.withLock({ waiting == 0 }), let old = engine else { return }
            engine = nil
            old.close(old.handle)
        }
        playing.async { [self] in if pending.isEmpty { switchOff() } }
    }

    @discardableResult func say(_ line: String, persona: Int, speed: Float) -> Int {
        let (mine, number) = lock.withLock { waiting += 1; lines += 1; return (turn, lines) }
        thinking.async { [self] in
            guard lock.withLock({ turn == mine }) else { return }
            let sounds = make(line, persona: persona, speed: speed) { self.lock.withLock { self.turn == mine } }
            playing.async { [self] in
                guard lock.withLock({ turn == mine }) else { return }
                if sounds.isEmpty { lock.withLock { heard.lost() } } else { check() }
                sounds.forEach(play)
                lock.withLock { waiting -= 1 }
                checkSilence()
            }
        }
        return number
    }

    func hush() {
        lock.withLock { turn += 1; waiting = 0; _ = heard.end() }
        playing.async { [self] in pending = []; player.stop() }
    }

    // MARK: Sound

    func make(_ line: String, persona: Int, speed: Float, wanted: () -> Bool = { true }) -> [AVAudioPCMBuffer] {
        // Kokoro's word list is English. Other languages are read by the Mac's own voice for them.
        if let language = Self.otherLanguage(line) { return systemVoice(line, language, speed) }
        guard let engine = ready() else { return systemVoice(line, "en-US", speed) }
        var out: [AVAudioPCMBuffer] = []
        for part in engine.words.numbers(line) where wanted() {
            let ids = [0] + part + [0], step = 256 * 4
            let at = (persona * 510 + min(part.count, 509)) * step
            guard at + step <= engine.styles.count else { lock.withLock { heard.lost() }; continue }
            var length = 0
            let made = engine.styles.withUnsafeBytes { all in
                engine.say(engine.handle, ids, ids.count, all.baseAddress!.advanced(by: at).assumingMemoryBound(to: Float.self), speed, &length)
            }
            guard let made else { lock.withLock { heard.lost() }; continue }
            defer { engine.free(made) }
            if let sound = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(length)) {
                sound.frameLength = AVAudioFrameCount(length)
                sound.floatChannelData![0].update(from: made, count: length)
                out.append(sound)
            }
        }
        return out
    }

    private func ready() -> Engine? {
        if let engine { return engine }
        guard works, let folder, let library, let words = Pronouncer(folder: folder),
              let model = try? Data(contentsOf: folder.appending(path: "model.int8.onnx"), options: .mappedIfSafe),
              let styles = try? Data(contentsOf: folder.appending(path: "voices.bin"), options: .mappedIfSafe),
              let code = dlopen(library.path, RTLD_NOW | RTLD_LOCAL),
              let open = dlsym(code, "bubble_voice_open"), let say = dlsym(code, "bubble_voice_say"),
              let free = dlsym(code, "bubble_voice_free"), let close = dlsym(code, "bubble_voice_close") else { return nil }
        let start = unsafeBitCast(open, to: Open.self)
        guard let handle = model.withUnsafeBytes({ start($0.baseAddress, $0.count, 4) }) else { return nil }
        engine = Engine(handle: handle, say: unsafeBitCast(say, to: Say.self), free: unsafeBitCast(free, to: Free.self),
                        close: unsafeBitCast(close, to: Close.self), words: words, styles: styles)
        return engine
    }

    static func otherLanguage(_ line: String) -> String? {
        guard line.count > 14 else { return nil }
        let guess = NLLanguageRecognizer()
        guess.processString(line)
        guard let best = guess.languageHypotheses(withMaximum: 1).first, best.key != .english, best.value > 0.85,
              AVSpeechSynthesisVoice(language: best.key.rawValue) != nil else { return nil }
        return best.key.rawValue
    }

    private func systemVoice(_ line: String, _ language: String, _ speed: Float) -> [AVAudioPCMBuffer] {
        let words = AVSpeechUtterance(string: line)
        words.voice = AVSpeechSynthesisVoice(language: language)
        words.rate = AVSpeechUtteranceDefaultSpeechRate * speed
        final class Box: @unchecked Sendable { var parts: [AVAudioPCMBuffer] = [] }
        let box = Box(), done = DispatchSemaphore(value: 0), format = format
        system.write(words) { buffer in
            guard let sound = buffer as? AVAudioPCMBuffer, sound.frameLength > 0 else { done.signal(); return }
            let room = AVAudioFrameCount(Double(sound.frameLength) * format.sampleRate / sound.format.sampleRate) + 32
            guard let change = AVAudioConverter(from: sound.format, to: format), let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: room) else { return }
            var given = false
            change.convert(to: out, error: nil) { _, status in
                status.pointee = given ? .endOfStream : .haveData
                defer { given = true }
                return given ? nil : sound
            }
            if out.frameLength > 0 { box.parts.append(out) }
        }
        return done.wait(timeout: .now() + 10) == .success ? box.parts : []
    }

    // MARK: Loudspeaker, only on `playing`

    private func play(_ sound: AVAudioPCMBuffer) {
        guard switchOn() else { lock.withLock { heard.lost() }; return }
        count += 1
        pending.append((count, sound))
        schedule(sound, count)
        if !player.isPlaying { player.play() }
    }

    private func schedule(_ sound: AVAudioPCMBuffer, _ id: Int) {
        player.scheduleBuffer(sound, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            self?.playing.async {
                // Also called for sound that was cut off, which is no longer waited for.
                guard let self, let first = self.pending.firstIndex(where: { $0.id == id }), self.loudspeaker?.isRunning == true else { return }
                self.pending.remove(at: first)
                self.check()
                self.checkSilence()
            }
        }
    }

    private func checkSilence() {
        guard pending.isEmpty, let (line, whole) = lock.withLock({ () -> (Int, Bool)? in
            guard waiting == 0 else { return nil }
            return (lines, heard.end())
        }) else { return }
        onSilence?(line, whole)
    }

    private func switchOn() -> Bool {
        if let loudspeaker, loudspeaker.isRunning { return true }
        switchOff()
        let new = AVAudioEngine()
        player = AVAudioPlayerNode()
        new.attach(player)
        new.connect(player, to: new.mainMixerNode, format: format)
        new.prepare()
        guard (try? new.start()) != nil else { return false }
        loudspeaker = new
        // Headphones were plugged in, or the microphone changed how sound is set up: carry on there.
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: new, queue: nil) { [weak self] _ in
            self?.playing.async {
                guard let self, self.loudspeaker === new, !new.isRunning else { return }
                let left = self.pending
                self.pending = []
                self.switchOff()
                left.forEach { self.play($0.sound) }
                self.checkSilence()
            }
        }
        return true
    }

    private func switchOff() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        player.stop()
        loudspeaker?.stop()
        loudspeaker = nil
    }
}
