import AppKit
import AVFoundation
import CoreAudio
import Speech
import SwiftUI

/// Speech to text with the Mac's own on-device recognition. Nothing is sent to a server.
/// The microphone is only on while `state` is `.listening` (the button in the message box), while
/// `talking`, and while `awaitingName`, which the user can switch off in Settings.
@MainActor @Observable
final class Voice {
    static let shared = Voice()

    enum State: Equatable {
        /// Finding out what this Mac can do with the chosen language.
        case checking
        /// The Mac has no on-device recognition for this language.
        case unsupported
        /// The language works here, but macOS has to download a file for it first.
        case needsFile
        case downloading(Double)
        case ready, listening, writing
        case failed(String)
    }

    struct Language: Identifiable, Equatable {
        let id: String, name: String
        var onThisMac: Bool
    }

    private(set) var state = State.checking
    /// How loud the microphone is right now, 0 to 1.
    private(set) var level: Double = 0
    /// True from the press until the microphone is on.
    private(set) var waiting = false
    /// The language it listens for, in words, such as "English (United States)".
    private(set) var languageName = ""
    /// Every language this Mac can turn into text by itself, by name.
    private(set) var languages: [Language] = []
    private(set) var languageID = ""

    /// Live words, for instant commands: everything said since the box was last sent or edited, and
    /// whether those words are settled. They settle at every short pause and when listening ends.
    @ObservationIgnored var onPartial: ((String, Bool) -> Void)?

    /// Talk mode is on: Bubble listens without a window or a text box.
    private(set) var talking = false
    /// The microphone is on, only to notice the name.
    private(set) var awaitingName = false
    /// The user's switch for listening for "Bubble".
    var wakeWord: Bool {
        didSet {
            guard wakeWord != oldValue else { return }
            UserDefaults.standard.set(wakeWord, forKey: Self.wakeKey)
            if !wakeWord { if !talking { closeLine() }; return }
            // Switching it on is the user's own press, so macOS may ask now.
            Task { if await AVCaptureDevice.requestAccess(for: .audio) { awaitName() } }
        }
    }
    /// The words of the current request so far, and whether they are settled.
    @ObservationIgnored var onTalk: ((String, Bool) -> Void)?
    /// Talk mode ended by itself, with a plain problem if there was one.
    @ObservationIgnored var onTalkEnded: ((String?) -> Void)?
    /// Somebody began a phrase with "Bubble". Talk mode is already on.
    @ObservationIgnored var onWake: (() -> Void)? { didSet { awaitName() } }
    /// The name came while the Mac itself was playing sound, so it may have been a video or somebody in a call.
    /// Nothing is obeyed until the name comes again with the Mac's sound taken out. False: this microphone can't do that.
    @ObservationIgnored var onDoubt: ((Bool) -> Void)?
    /// Another app is playing sound that the microphone can hear.
    @ObservationIgnored lazy var loud: () -> Bool = { LoudMac.isPlaying }
    /// Set while the name has to come a second time.
    @ObservationIgnored private var doubt: Task<Void, Never>?
    @ObservationIgnored lazy var doubtLasts = 10.0
    /// The words given to `onTalk` last end with a comma or a dash, so more is coming.
    @ObservationIgnored private(set) var trailsOff = false
    /// Somebody is speaking right now, also when no word of it is written yet.
    var hearing: Bool { talking && soundNow() }
    /// When the words given to `onTalk` last began to be spoken. Nil when that isn't known for all of them.
    @ObservationIgnored private(set) var talkBegan: ContinuousClock.Instant?
    @ObservationIgnored lazy var soundNow: () -> Bool = { [recorder] in recorder.hearing }

    @ObservationIgnored private var line: Task<Void, Never>?
    @ObservationIgnored private var lineID = UUID()
    @ObservationIgnored private var lineEar: Ears?
    @ObservationIgnored private var words = Words()
    @ObservationIgnored private var lastTold = ""
    /// This phrase did not begin with the name, so the rest of it is thrown away unread.
    @ObservationIgnored private var deaf = false
    @ObservationIgnored private var asleep = false
    @ObservationIgnored private var locked = false
    /// Set while the microphone is already off and the last words are still being written.
    @ObservationIgnored private var finishing: (() -> Void)?
    /// How often the microphone or the recogniser was opened again without a word heard since.
    @ObservationIgnored private var tries = 0

    @ObservationIgnored private var tongue: Tongue?
    @ObservationIgnored private var looking: Task<Void, Never>?
    @ObservationIgnored private var fetching: Task<Void, Never>?
    @ObservationIgnored private var session: Task<Void, Never>?
    @ObservationIgnored private var sessionID = UUID()
    @ObservationIgnored private var ear: Ears?
    @ObservationIgnored private let recorder = Recorder()

    private static let key = "voiceLanguage", wakeKey = "wakeWord"

    private init() {
        wakeWord = UserDefaults.standard.object(forKey: Self.wakeKey) as? Bool ?? true
        recorder.onLevel = { [weak self] value in
            Task { @MainActor in
                guard let self, self.state == .listening || self.talking else { return }
                self.level = value
            }
        }
        recorder.onLost = { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.line != nil { self.mend("The microphone went away.") } else { self.finish() }
            }
        }
        let recorder = recorder
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: .main) { _ in recorder.stop() }
        let space = NSWorkspace.shared.notificationCenter, wide = DistributedNotificationCenter.default()
        space.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.asleep = true; self?.away() }
        }
        space.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.asleep = false; self?.awaitName() }
        }
        wide.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.locked = true; self?.away() }
        }
        wide.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.locked = false; self?.awaitName() }
        }
        look()
    }

    // MARK: Language

    /// Looks up the language again: macOS can add or clear language files by itself.
    /// Also warms the recogniser up, without touching the microphone, so the first press is quick.
    func look() {
        guard session == nil, fetching == nil else { return }
        looking?.cancel()
        looking = Task {
            let wanted = UserDefaults.standard.string(forKey: Self.key) ?? Locale.preferredLanguages.first ?? "en-US"
            let found = await Tongue.find(Locale(identifier: wanted))
            let here = await found?.isOnThisMac ?? false
            let all = await Tongue.all()
            guard !Task.isCancelled else { return }
            tongue = found
            languages = all
            languageID = found?.id ?? wanted
            languageName = all.first { $0.id == found?.id }?.name
                ?? Locale.current.localizedString(forIdentifier: wanted) ?? wanted
            state = found == nil ? .unsupported : (here ? .ready : .needsFile)
            guard here, let found, line == nil else { return }
            Task.detached(priority: .utility) { try? await Ear.warmUp(found) }
            awaitName()
        }
    }

    func choose(_ id: String) {
        guard id != languageID, fetching == nil else { return }
        cancel()
        hangUp(nil)
        UserDefaults.standard.set(id, forKey: Self.key)
        Task {
            await session?.value
            state = .checking
            look()
        }
    }

    /// Asks macOS for the language file. Only ever called by the user's press.
    func download() {
        guard fetching == nil, let tongue, state != .ready else { return }
        state = .downloading(0)
        fetching = Task {
            var problem: String?
            do {
                try await tongue.install { done in
                    Task { @MainActor in
                        if case .downloading = self.state { self.state = .downloading(done) }
                    }
                }
            } catch {
                if !Task.isCancelled { problem = "macOS couldn't download the language file. Check the internet and try again." }
            }
            let here = await tongue.isOnThisMac
            fetching = nil
            state = here ? .ready : (problem.map { .failed($0) } ?? .needsFile)
            if here { look() }
        }
    }

    func cancelDownload() { fetching?.cancel() }

    // MARK: Listening

    /// What the microphone button does. Returns false when the language has to be sorted out in Settings first.
    func press(_ text: Binding<String>) -> Bool {
        switch state {
        case .listening: finish()
        case .writing: cancel()
        case .unsupported, .needsFile, .downloading: return false
        case .checking, .ready, .failed:
            if waiting { cancel() } else { start(text) }
        }
        return true
    }

    /// Microphone off now; the last words are still written.
    func finish() {
        guard state == .listening else { return }
        recorder.stop()
        level = 0
        state = .writing
        ear?.finish()
    }

    /// Microphone off now, and nothing more is written.
    func cancel() {
        guard session != nil else { return }
        recorder.stop()
        ear?.cancel()
        session?.cancel()
        sessionID = UUID()
        level = 0
        waiting = false
        if state == .listening || state == .writing { state = .ready }
    }

    private func start(_ text: Binding<String>) {
        hangUp(nil)     // One microphone: the message box goes first.
        let old = session, id = UUID()
        sessionID = id
        waiting = true
        session = Task {
            await old?.value
            await run(id, text)
            guard sessionID == id else {
                // Cancelled: only tidy up if nothing newer has started.
                if !waiting, state != .listening { session = nil; awaitName() }
                return
            }
            recorder.stop()
            ear = nil
            level = 0
            waiting = false
            session = nil
            if state == .listening || state == .writing { state = .ready }
            awaitName()
        }
        stopWhenWindowCloses(id)
    }

    /// The window fades out for a moment, so the button disappearing would be too late.
    private func stopWhenWindowCloses(_ id: UUID) {
        guard let model = (NSApp.delegate as? AppDelegate)?.model else { return }
        withObservationTracking { _ = model.isOpen } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.sessionID == id, self.session != nil else { return }
                if model.isOpen { self.stopWhenWindowCloses(id) } else { self.cancel() }
            }
        }
    }

    private func run(_ id: UUID, _ text: Binding<String>) async {
        guard !Task.isCancelled else { return }
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            if sessionID == id {
                state = .failed("Bubble isn't allowed to use the microphone. You can allow it in System Settings, under Privacy & Security, Microphone.")
            }
            return
        }
        await looking?.value
        guard !Task.isCancelled else { return }
        guard let tongue, await tongue.isOnThisMac else {
            if sessionID == id {
                state = tongue == nil ? .unsupported : .needsFile
                (NSApp.delegate as? AppDelegate)?.openSettings()
                SettingsPage.current = .voice
            }
            return
        }
        do {
            let ear = try await Ears(tongue)
            guard !Task.isCancelled else { ear.cancel(); return }
            self.ear = ear
            do { try recorder.start(for: ear, mode: .talk) } catch {
                ear.cancel()
                state = .failed("Bubble couldn't start the microphone. Check that one is connected.")
                return
            }
            waiting = false
            state = .listening
            try await write(ear.words, into: text)
        } catch {
            guard sessionID == id, !Task.isCancelled else { return }
            recorder.stop()
            state = .failed("Mac speech recognition stopped. Please try again.")
        }
    }

    private func write(_ heard: AsyncThrowingStream<Heard, Error>, into text: Binding<String>) async throws {
        var base = text.wrappedValue
        var shown = base
        var said = Words()
        var told = ""

        for try await next in heard {
            if Task.isCancelled { return }
            // Typed in, sent or switched chat: what is there now stays, and only new words go after it.
            if text.wrappedValue != shown {
                base = text.wrappedValue
                shown = base
                said.next()
            }
            said.take(next)
            if next.mark != nil { continue }
            let words = said.text
            let gap = base.isEmpty || words.isEmpty || base.last!.isWhitespace ? "" : " "
            let new = base + gap + words
            if new != shown { text.wrappedValue = new; shown = new }
            if !words.isEmpty, next.final || words != told {
                told = words
                onPartial?(words, next.final)
            }
        }
    }

    // MARK: Talking without the window

    /// Microphone on. False if the language has to be sorted out in Settings first.
    func startTalk() -> Bool {
        switch state {
        case .unsupported, .needsFile, .downloading: return false
        default: break
        }
        if finishing != nil { closeLine() }
        guard !talking else { return true }
        cancel()
        if line != nil, awaitingName {
            // Already listening for the name: carry on with the same sound.
            words.next()
            beginTalking()
        } else {
            closeLine()
            talking = true
            openLine()
        }
        return true
    }

    /// The words so far were used. What is said from now on is a new request.
    func nextTalk() {
        words.next()
        lastTold = ""
    }

    /// Only the first `count` words were used; the rest is still being said.
    func useTalk(_ count: Int) {
        words.use(count)
        lastTold = ""
    }

    /// Microphone off now. The words still on their way come first, then `done`.
    func finishTalk(_ done: @escaping () -> Void) {
        guard talking, finishing == nil, let ear = lineEar else { stopTalk(); done(); return }
        recorder.stop()
        level = 0
        finishing = done
        ear.finish()
        let id = lineID
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if lineID == id { finished() }
        }
    }

    private func finished() {
        let done = finishing
        closeLine()
        done?()
        awaitName()
    }

    func stopTalk() {
        guard talking else { return }
        if finishing != nil { closeLine(); awaitName(); return }
        talking = false
        level = 0
        words = Words()
        lastTold = ""
        guard mayKeepLine, line != nil, lineEar != nil else { closeLine(); awaitName(); return }
        deaf = true     // Until the next pause: the rest of this sentence was not meant as a name.
        awaitingName = true
        recorder.setMode(.name)
        if paused { quiet() }
    }

    /// The window is open: whoever types there isn't calling Bubble, so nothing that is heard is used.
    /// The microphone itself stays as it is: switching it off and on again takes long enough to make the window stutter.
    @ObservationIgnored var paused = false {
        didSet {
            guard paused != oldValue else { return }
            if paused { if !talking { quiet() } }
            else if line != nil, lineEar != nil, !talking { recorder.setMuted(false); words = Words(); deaf = false }
            else { awaitName() }
        }
    }

    /// Deaf with the microphone still running. Not one piece of sound reaches the speech recognition.
    private func quiet() {
        guard line != nil, lineEar != nil else { closeLine(); return }
        recorder.setMuted(true)
        words = Words()
        lastTold = ""
        deaf = true
        awaitingName = true
        level = 0
    }

    private var mayKeepLine: Bool { wakeWord && onWake != nil && !asleep && !locked && session == nil }
    private var mayAwaitName: Bool { mayKeepLine && !paused }

    /// Starts waiting for the name, if the user wants that and has already allowed the microphone.
    private func awaitName() {
        var able = state == .ready
        if case .failed = state { able = tongue != nil }    // An old problem; it may be gone.
        guard mayAwaitName, line == nil, !talking, able,
              AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
        openLine()
    }

    /// Asleep or locked: microphone off.
    private func away() {
        cancel()
        hangUp(nil)
    }

    private func hangUp(_ problem: String?) {
        let was = talking
        closeLine()
        if was { onTalkEnded?(problem) }
    }

    private func closeLine() {
        lineID = UUID()
        if line != nil { recorder.stop() }
        line?.cancel()
        line = nil
        lineEar?.cancel()
        lineEar = nil
        finishing = nil
        words = Words()
        lastTold = ""
        talking = false
        doubt?.cancel()
        doubt = nil
        awaitingName = false
        level = 0
    }

    /// Something broke while listening. Only the user ends talk mode, so it is opened again,
    /// with the words so far kept, and given up only after a while.
    private func mend(_ problem: String) {
        guard talking, finishing == nil, tries < 10 else { lineFailed(problem); return }
        tries += 1
        words.settle()
        let id = UUID()
        lineID = id
        recorder.stop()
        line?.cancel()
        line = nil
        lineEar?.cancel()
        lineEar = nil
        level = 0
        Task {
            if tries > 1 { try? await Task.sleep(for: .seconds(1)) }
            if lineID == id, talking { openLine() }
        }
    }

    private func lineFailed(_ problem: String) {
        tries = 0
        hangUp(problem)
        Task {
            try? await Task.sleep(for: .seconds(5))
            awaitName()
        }
    }

    private func openLine() {
        let id = UUID()
        lineID = id
        line = Task {
            // Only talk mode, which the user started, may make macOS ask.
            if talking, !(await AVCaptureDevice.requestAccess(for: .audio)) {
                if lineID == id { hangUp("Bubble isn't allowed to use the microphone. Allow it in System Settings, Privacy & Security.") }
                return
            }
            await looking?.value
            guard lineID == id else { return }
            guard let tongue, await tongue.isOnThisMac else {
                if lineID == id { hangUp("Speech needs a language file. See Settings.") }
                return
            }
            do {
                let ear = try await Ears(tongue)
                guard lineID == id else { ear.cancel(); return }
                lineEar = ear
                do { try recorder.start(for: ear, mode: talking ? .talk : .name) } catch {
                    mend("Bubble couldn't start the microphone. Check that one is connected.")
                    return
                }
                deaf = false
                awaitingName = !talking
                if paused, !talking { quiet() }
                for try await heard in ear.words where lineID == id { take(heard) }
                guard lineID == id else { return }
                if finishing != nil { finished() } else { mend("Mac speech recognition stopped.") }
            } catch {
                guard lineID == id else { return }
                if finishing != nil { finished() } else { mend("Mac speech recognition stopped.") }
            }
        }
    }

    private func beginTalking() {
        talking = true
        doubt?.cancel()
        doubt = nil
        awaitingName = false
        deaf = false
        lastTold = ""
        recorder.setMuted(false)
        recorder.setMode(.talk)
    }

    func take(_ heard: Heard) {
        // The window is open: late words from before it opened count for nothing.
        if paused, !talking { return }
        if let mark = heard.mark {
            words.take(heard)
            if mark == .phrase, !talking { words = Words(); deaf = false }
            return
        }
        if !talking {
            guard !deaf else { return }
            // Bubble may say its own name.
            let heardWords = Words.tokens(heard.text).map(\.word)
            if !heardWords.isEmpty, Speaker.shared.echo(in: heardWords) == heardWords.count { return }
            words.take(heard)
            tries = 0
            switch Words.name(in: words.text, settled: heard.final) {
            case .found where doubt == nil && loud():
                deaf = true
                words = Words()
                recorder.setMode(.talk, atOnce: true)
                let clean = recorder.takesSoundOut
                if clean {
                    doubt = Task { [weak self] in
                        try? await Task.sleep(for: .seconds(self?.doubtLasts ?? 0))
                        guard !Task.isCancelled, let self else { return }
                        // Nobody answered: it was the video.
                        doubt = nil
                        if !talking { recorder.setMode(.name) }
                    }
                } else { recorder.setMode(.name) }
                onDoubt?(clean)
                return
            case .found(let length):
                words.use(length)
                talkBegan = heard.began
                beginTalking()
                onWake?()
            case .notYet where !heard.final || words.text.isEmpty || Words.tokens(words.text).count < 2 && Words.isHello(words.text):
                return
            // The first guess is often wrong ("Babble open"), so a short phrase gets until it is settled.
            case .no where !heard.final && Words.tokens(words.text).count < 7:
                return
            case .notYet, .no:
                deaf = true
                words = Words()
                return
            }
        } else {
            let fresh = words.text.isEmpty
            words.take(heard)
            talkBegan = fresh ? heard.began : talkBegan.flatMap { a in heard.began.map { min(a, $0) } }
            tries = 0
        }
        // onWake or onTalk may have stopped it.
        guard talking else { return }
        let text = words.text
        guard !text.isEmpty, heard.final || text != lastTold else { return }
        lastTold = text
        trailsOff = words.trailsOff
        onTalk?(text, heard.final)
    }
}

/// Puts the recogniser's changing results together into the words of one request, and remembers
/// which words were already used, because the recogniser repeats them until it has settled them.
struct Words {
    private var settled = "", open = "", raw = ""
    private var used: [String] = []

    var text: String {
        (settled + open).trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: ",;:-")))
    }

    /// They end with a mark after which a sentence goes on. `text` leaves it out.
    var trailsOff: Bool {
        let all = (settled + open).trimmingCharacters(in: .whitespacesAndNewlines)
        return [",", ":", "-", "–", "—", "…", "..."].contains { all.hasSuffix($0) }
    }

    mutating func take(_ heard: Heard) {
        // The next words come from a fresh recogniser, which repeats nothing.
        if heard.mark != nil { used = []; raw = ""; return }
        let (rest, left) = Self.drop(used, from: heard.text)
        raw = heard.text
        open = rest
        // After a pause the recogniser starts afresh, without a space.
        if let last = settled.last, let first = open.first, !last.isWhitespace, !first.isWhitespace { open = " " + open }
        if heard.final { settled += open; open = ""; raw = ""; used = left }
    }

    /// Nothing more comes from this recogniser: what it heard so far stays.
    mutating func settle() {
        settled += open
        open = ""
        raw = ""
        used = []
    }

    /// Everything so far was used.
    mutating func next() {
        if !raw.isEmpty { used = Self.tokens(raw).map(\.word) }
        settled = ""
        open = ""
    }

    /// Only the first `count` words were used.
    mutating func use(_ count: Int) {
        let done = Self.tokens(settled)
        if count <= done.count {
            settled = count == done.count ? "" : " " + settled[done[count].at...]
        } else {
            settled = ""
            used += Self.tokens(open).prefix(count - done.count).map(\.word)
            open = Self.drop(used, from: raw).rest
        }
        // What is left starts a request of its own.
        settled = String(settled.drop { !$0.isLetter && !$0.isNumber })
    }

    /// Bare words with the place they start. Chinese and Japanese put no spaces between words,
    /// so there every character counts as one.
    static func tokens(_ text: String) -> [(word: String, at: String.Index)] {
        var out: [(word: String, at: String.Index)] = []
        var inside = false
        for i in text.indices {
            let c = text[i]
            if c.isWhitespace { inside = false; continue }
            guard c.isLetter || c.isNumber else { continue }
            let alone = c.unicodeScalars.first.map { (0x3040...0x9FFF).contains($0.value) } ?? false
            if inside, !alone { out[out.count - 1].word += c.lowercased() } else { out.append((c.lowercased(), i)) }
            inside = !alone
        }
        return out
    }

    /// Takes the used words off the front, also when the recogniser has since changed its mind
    /// about some of them. `left` is what was used but not in this text yet.
    static func drop(_ used: [String], from text: String) -> (rest: String, left: [String]) {
        guard !used.isEmpty else { return (text, []) }
        let new = tokens(text), n = used.count, m = new.count
        guard m > 0 else { return ("", used) }
        var cost = (0...n).map { i in (0...m).map { j in i == 0 ? Double(j) : (j == 0 ? Double(i) : 0) } }
        for i in 1...n {
            for j in 1...m {
                let a = used[i - 1], b = new[j - 1].word
                let change = a == b ? 0 : (a.hasPrefix(b) || b.hasPrefix(a) ? 0.4 : 1)
                cost[i][j] = min(cost[i - 1][j - 1] + change, cost[i - 1][j] + 1, cost[i][j - 1] + 1)
            }
        }
        // Either all used words are in here, or this whole text is made of used words.
        var best = (i: n, j: m)
        for j in 0...m where better(cost[n][j], n + j, than: cost[best.i][best.j], best.i + best.j) { best = (n, j) }
        for i in 0...n where better(cost[i][m], i + m, than: cost[best.i][best.j], best.i + best.j) { best = (i, m) }
        return (best.j == m ? "" : " " + text[new[best.j].at...], Array(used[best.i...]))
    }

    private static func better(_ a: Double, _ reachA: Int, than b: Double, _ reachB: Int) -> Bool {
        a < b || a == b && reachA > reachB
    }

    enum Name { case found(Int), notYet, no }

    static func isHello(_ text: String) -> Bool {
        tokens(text).allSatisfy { ["hey", "hi", "hello", "ok", "okay", "hallo", "hola", "эй", "привет"].contains($0.word) }
    }

    /// What the recogniser makes of "Bubble". The second list is only believed right before a command.
    private static let names: Set = ["bubble", "babble", "bobble", "dubble", "bububble", "bubbel", "бабл", "баббл"]
    private static let almost: Set = ["bubbles", "bubbly", "double", "gabble"]
    private static let commands: Set = ["open", "opened", "close", "play", "draw", "show", "find", "search", "start", "stop", "make", "write", "go", "scroll", "turn"]

    /// Whether a phrase begins with "Bubble" or "hey Bubble".
    /// `settled`: these words won't change any more.
    static func name(in text: String, settled: Bool = false) -> Name {
        let all = tokens(text)
        // The name alone, before a short pause: "K bubble." and "Bubbles." can't be much else.
        if settled, all.count == 1, all[0].word == "bubbles" { return .found(1) }
        if settled, all.count == 2, names.contains(all[1].word), ["a", "k", "hay", "he", "eh", "ay", "they"].contains(all[0].word) { return .found(2) }
        for (i, token) in all.prefix(2).enumerated() {
            let command = i + 1 < all.count && commands.contains(all[i + 1].word)
            // "Hey Bubble" also comes out as "A bubble".
            let article = i == 1 && all[0].word == "a"
            if names.contains(token.word), !article || command { return .found(i + 1) }
            if almost.contains(token.word), command, !article { return .found(i + 1) }
            if i == 0, token.word == "a" { continue }
            guard isHello(token.word) else { return all.count > 2 ? .no : .notYet }
        }
        return all.count > 2 ? .no : .notYet
    }
}

/// One language, and which of the Mac's two on-device recognisers knows it.
struct Tongue: Sendable {
    let locale: Locale
    /// True for the newer, faster recogniser; false for the one behind the Mac's own dictation,
    /// which knows more languages. Both work only on this Mac.
    let fast: Bool
    var id: String { locale.identifier }

    static func find(_ wanted: Locale) async -> Tongue? {
        if SpeechTranscriber.isAvailable, let l = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) {
            return Tongue(locale: l, fast: true)
        }
        return await DictationTranscriber.supportedLocale(equivalentTo: wanted).map { Tongue(locale: $0, fast: false) }
    }

    static func all() async -> [Voice.Language] {
        let fast = SpeechTranscriber.isAvailable ? await SpeechTranscriber.supportedLocales : []
        let fastIDs = Set(fast.map(\.identifier))
        let others = await DictationTranscriber.supportedLocales.filter { !fastIDs.contains($0.identifier) }
        let here = Set(await SpeechTranscriber.installedLocales.map(\.identifier)).intersection(fastIDs)
            .union(await DictationTranscriber.installedLocales.map(\.identifier).filter { !fastIDs.contains($0) })
        let locales = fast + others
        let perLanguage = Dictionary(grouping: locales) { $0.language.languageCode?.identifier ?? $0.identifier }
        return locales.map { l in
            let code = l.language.languageCode?.identifier ?? l.identifier
            // The country only where there is more than one to choose from.
            let name = (perLanguage[code]?.count == 1 ? Locale.current.localizedString(forLanguageCode: code) : nil)
                ?? Locale.current.localizedString(forIdentifier: l.identifier) ?? l.identifier
            return Voice.Language(id: l.identifier, name: name.prefix(1).localizedUppercase + name.dropFirst(),
                                  onThisMac: here.contains(l.identifier))
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var isOnThisMac: Bool {
        get async {
            let installed = fast ? await SpeechTranscriber.installedLocales : await DictationTranscriber.installedLocales
            return installed.contains { $0.identifier == id }
        }
    }

    func install(_ progress: @escaping @Sendable (Double) -> Void) async throws {
        // An app may hold on to a few languages only; let go of an old one when they are used up.
        let held = await AssetInventory.reservedLocales
        if held.count >= AssetInventory.maximumReservedLocales, !held.contains(where: { $0.identifier == id }),
           let old = held.first {
            await AssetInventory.release(reservedLocale: old)
        }
        let module: any SpeechModule = fast ? Ear.fastModule(locale) : Ear.dictationModule(locale)
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) else { return }
        let watch = Task {
            while !Task.isCancelled {
                progress(request.progress.fractionCompleted)
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        defer { watch.cancel() }
        try await request.downloadAndInstall()
    }
}

/// `text` replaces what came since the last final one.
struct Heard: Sendable {
    /// What happened instead of words.
    enum Mark { case pause, phrase }
    var text = "", final = false
    var mark: Mark?
    /// When this stretch of speech began. Nil when that isn't known.
    var began: ContinuousClock.Instant?
}

/// Sound in, words out, for as long as needed. Every stretch of speech gets a fresh recogniser:
/// one that is told to settle its words again and again soon starts making them up, and a fresh
/// one takes a few milliseconds and is made ahead of time.
final class Ears: @unchecked Sendable {
    let words: AsyncThrowingStream<Heard, Error>
    let format: AVAudioFormat

    private enum Item { case ear(Ear, ContinuousClock.Instant), phrase }
    private let tongue: Tongue
    private let out: AsyncThrowingStream<Heard, Error>.Continuation
    private let queue: AsyncStream<Item>.Continuation
    private let lock = NSLock()
    private var now: Ear?           // Has been given sound.
    private var spare: Ear?         // Ready for the next stretch.
    private var early: [AVAudioPCMBuffer] = []  // Sound that came before the spare was ready.
    private var earlySince = ContinuousClock.now
    /// The gate opens late: up to 0.4 s of sound from before it belongs to the words, and each piece arrives after it was
    /// spoken. So this is the earliest that they can have begun.
    private static let gate = Duration.seconds(0.5)
    private var pausedEarly = false
    private var done = false
    private var cancelled = false

    init(_ tongue: Tongue) async throws {
        self.tongue = tongue
        let first = try await Ear(tongue)
        spare = first
        format = first.format
        let (words, out) = AsyncThrowingStream<Heard, Error>.makeStream()
        let (items, queue) = AsyncStream<Item>.makeStream()
        self.words = words
        self.out = out
        self.queue = queue
        Task.detached {
            do {
                for await item in items {
                    guard case .ear(let ear, let began) = item else { out.yield(Heard(mark: .phrase)); continue }
                    var open: Heard?
                    for try await heard in ear.words { var heard = heard; heard.began = began; out.yield(heard); open = heard.final ? nil : heard }
                    if let open { out.yield(Heard(text: open.text, final: true, began: began)) }
                    out.yield(Heard(mark: .pause))
                }
                out.finish()
            } catch { out.finish(throwing: error) }
        }
    }

    func hear(_ sound: AVAudioPCMBuffer) {
        lock.withLock {
            guard !done else { return }
            if now == nil, let next = spare {
                spare = nil
                now = next
                queue.yield(.ear(next, .now - Self.gate))
            }
            if let now { now.hear(sound) } else {
                if early.isEmpty { earlySince = .now - Self.gate }
                early.append(sound); pausedEarly = false
            }
        }
    }

    /// The speaker paused: settle these words now. The next sound goes to a fresh recogniser.
    func pause() {
        lock.withLock {
            guard !done else { return }
            guard let old = now else { pausedEarly = !early.isEmpty; return }
            now = nil
            old.finish()
            prepare()
        }
    }

    /// The next words begin a new phrase.
    func phrase() { lock.withLock { if !done { queue.yield(.phrase) } } }

    private func prepare() {
        Task {
            do {
                let next = try await Ear(tongue)
                lock.withLock {
                    guard !cancelled else { next.cancel(); return }
                    if done {
                        // Finished before this one was ready, with words still waiting for it.
                        if early.isEmpty { next.cancel() } else {
                            queue.yield(.ear(next, earlySince))
                            early.forEach(next.hear)
                            early = []
                            next.finish()
                        }
                        queue.finish()
                        return
                    }
                    guard !early.isEmpty else { spare = next; return }
                    queue.yield(.ear(next, earlySince))
                    early.forEach(next.hear)
                    early = []
                    if pausedEarly { pausedEarly = false; next.finish(); prepare() } else { now = next }
                }
            } catch { out.finish(throwing: error) }
        }
    }

    func finish() {
        lock.withLock {
            guard !done else { return }
            done = true
            now?.finish()
            now = nil
            spare?.cancel()
            spare = nil
            if early.isEmpty { queue.finish() }
        }
    }

    func cancel() {
        lock.withLock {
            done = true
            cancelled = true
            early = []
            now?.cancel()
            spare?.cancel()
            queue.finish()
            out.finish()
        }
    }
}

/// One stretch of speech. Quick to make once the Mac has the language in memory.
final class Ear: @unchecked Sendable {
    let words: AsyncThrowingStream<Heard, Error>
    let format: AVAudioFormat
    private let analyzer: SpeechAnalyzer
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let out: AsyncThrowingStream<Heard, Error>.Continuation

    static func fastModule(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [],
                          reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
    }

    static func dictationModule(_ locale: Locale) -> DictationTranscriber {
        DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [.punctuation],
                             reportingOptions: [.volatileResults, .frequentFinalization], attributeOptions: [])
    }

    init(_ tongue: Tongue) async throws {
        let (words, out) = AsyncThrowingStream<Heard, Error>.makeStream()
        let (sound, input) = AsyncStream<AnalyzerInput>.makeStream()
        let module: any SpeechModule
        let read: @Sendable () async throws -> Void
        if tongue.fast {
            let m = Self.fastModule(tongue.locale)
            module = m
            read = { for try await r in m.results { out.yield(Heard(text: String(r.text.characters), final: r.isFinal)) } }
        } else {
            let m = Self.dictationModule(tongue.locale)
            module = m
            read = { for try await r in m.results { out.yield(Heard(text: String(r.text.characters), final: r.isFinal)) } }
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
            throw CocoaError(.featureUnsupported)
        }
        let analyzer = SpeechAnalyzer(modules: [module],
                                      options: .init(priority: .userInitiated, modelRetention: .processLifetime))
        self.words = words
        self.format = format
        self.input = input
        self.out = out
        self.analyzer = analyzer
        try await analyzer.prepareToAnalyze(in: format)
        Task.detached {
            do { try await read(); out.finish() } catch { out.finish(throwing: error) }
        }
        try await analyzer.start(inputSequence: sound)
    }

    /// Loads the language into memory, where it stays, so the first real go is as quick as the next.
    static func warmUp(_ tongue: Tongue) async throws {
        try await Ear(tongue).analyzer.cancelAndFinishNow()
    }

    func hear(_ buffer: AVAudioPCMBuffer) { input.yield(AnalyzerInput(buffer: buffer)) }

    func finish() {
        input.finish()
        Task {
            do { try await analyzer.finalizeAndFinishThroughEndOfInput() } catch { await analyzer.cancelAndFinishNow() }
        }
        // One that never comes back must not hold up everything said after it.
        Task { [out] in
            try? await Task.sleep(for: .seconds(8))
            out.finish()
        }
    }

    func cancel() {
        input.finish()
        Task { await analyzer.cancelAndFinishNow() }
    }
}

/// The microphone. Sound goes straight to the recogniser. The only thing kept is the last moment
/// before somebody starts to speak, in memory, so the first syllable isn't cut off.
/// Started and stopped on the main thread; only the sound itself arrives on another one.
private final class Recorder: @unchecked Sendable {
    struct NoMicrophone: Error {}

    // Set once, before the first start.
    var onLevel: (@Sendable (Double) -> Void)?
    /// The microphone went away while listening. Called on the main thread.
    var onLost: (() -> Void)?
    enum Mode { case talk, name }

    private let lock = NSLock()
    private var on = false
    private var engine: AVAudioEngine?
    private var observer: NSObjectProtocol?
    private var ear: Ears?
    /// The Mac's own sound can't be taken out with this microphone, so it is used as it is.
    private var plain = false
    private var arrived = false
    private var restarts = 0
    private var lastRestart = Date.distantPast
    private var mode = Mode.talk
    /// Running, but nothing is passed on.
    private var muted = false
    private var gate = Gate()
    /// Taking the Mac's own sound out waits for the end of what is being said: switching over loses a moment of sound.
    private var later = false

    var hearing: Bool { lock.withLock { on && !muted && gate.speaking } }
    private var before: [AVAudioPCMBuffer] = []

    /// False once this microphone turned out to give only everything it hears.
    var takesSoundOut: Bool { !plain }

    /// `atOnce`: not even the end of this sentence may be heard with the Mac's own sound in it.
    func setMode(_ new: Mode, atOnce: Bool = false) {
        let changed = lock.withLock {
            let was = mode
            mode = new
            if on, was != new, engine != nil, !plain {
                // "Bubble, open Notes" in one breath: the words after the name must not fall into the gap.
                if new == .talk, gate.speaking, !atOnce {
                    later = true
                    // In a room that never gets quiet it happens anyway.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in self?.switchOver() }
                    return false
                }
                // It never came to that, so the microphone is still as it should be.
                if later { later = false; if gate.broken { ear?.phrase() }; return false }
            }
            // Quiet already, so the next sound is a new phrase.
            if new == .name, gate.broken { ear?.phrase() }
            return on && was != new
        }
        // Taking the Mac's own sound out (which also turns that sound down) is only for talking.
        // Waiting for the name uses the microphone as it is, so music keeps its volume.
        guard changed, !plain, engine != nil else { return }
        reopen()
    }

    private func reopen() {
        close()
        do { try open() } catch { stop(); onLost?() }
    }

    private func switchOver() {
        guard lock.withLock({ on && later }), engine != nil else { return }
        reopen()
    }

    func setMuted(_ new: Bool) {
        lock.withLock {
            guard muted != new else { return }
            muted = new
            // What was said before or during the quiet time is no part of what comes next.
            gate = Gate()
            before = []
            ear?.phrase()
        }
    }

    func start(for ear: Ears, mode: Mode) throws {
        stop()
        lock.withLock {
            self.ear = ear
            self.mode = mode
            muted = false
            gate = Gate()
            before = []
            on = true
        }
        restarts = 0
        plain = false
        do { try open() } catch { stop(); throw error }
    }

    func stop() {
        lock.withLock { on = false; ear = nil; before = []; later = false }
        close()
    }

    /// One small piece of sound, already in the recogniser's format.
    func take(_ sound: AVAudioPCMBuffer, loudness: Double, seconds: Double) {
        lock.withLock {
            // A last piece can arrive just after stopping; it is not used.
            guard on, !muted, let ear else { return }
            let step = gate.take(loudness, seconds: seconds, wait: mode == .name ? 0.2 : 0.3)
            if step.open {
                before.forEach(ear.hear)
                before = []
                ear.hear(sound)
            } else {
                // Silence is not recognised at all: it costs nothing and no words are made up from it.
                before.append(sound)
                if Double(before.count) * seconds > 0.4 { before.removeFirst() }
            }
            if step.paused {
                ear.pause()
                if later { DispatchQueue.main.async { [weak self] in self?.switchOver() } }
            }
            if step.broke { ear.phrase() }
        }
    }

    private func open() throws {
        guard let ear = lock.withLock({ ear }), AVCaptureDevice.default(for: .audio) != nil else { throw NoMicrophone() }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        // Takes everything the Mac itself plays (music, podcasts, videos) out of the microphone, while the user talks to Bubble.
        let voice = !plain && lock.withLock { later = false; return mode == .talk }
        if voice {
            do {
                try input.setVoiceProcessingEnabled(true)
                // Other sound is only turned down while somebody speaks, and as little as macOS allows.
                input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: true, duckingLevel: .min)
            } catch { plain = true; return try open() }
        }
        let format = input.outputFormat(forBus: 0), wanted = ear.format
        guard format.sampleRate > 0, format.channelCount > 0,
              let converter = AVAudioConverter(from: format, to: wanted) else {
            guard !voice else { plain = true; return try open() }
            throw NoMicrophone()
        }
        // The cleaned voice is in the first channel; the others can hold the raw sound.
        if voice, format.channelCount > 1 { converter.channelMap = Array(repeating: 0, count: Int(wanted.channelCount)) }
        lock.withLock { arrived = false }

        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            let room = AVAudioFrameCount(Double(buffer.frameLength) * wanted.sampleRate / format.sampleRate) + 64
            guard let self, self.lock.withLock({ self.arrived = true; return self.on }),
                  let out = AVAudioPCMBuffer(pcmFormat: wanted, frameCapacity: room) else { return }
            var given = false
            converter.convert(to: out, error: nil) { _, status in
                status.pointee = given ? .noDataNow : .haveData
                defer { given = true }
                return given ? nil : buffer
            }
            guard out.frameLength > 0 else { return }
            let loudness = Self.rms(buffer)
            self.take(out, loudness: loudness, seconds: Double(buffer.frameLength) / format.sampleRate)
            if self.lock.withLock({ self.muted }) { return }
            self.onLevel?(min(1, max(0, (20 * log10(max(1e-6, loudness)) + 50) / 38)))
        }
        self.engine = engine
        // The microphone changed, which headphones also do right after they are switched on:
        // the engine has stopped by itself, so carry on with whatever microphone there is now.
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                          object: engine, queue: .main) { [weak self] _ in
            guard let self, self.lock.withLock({ self.on }), self.engine?.isRunning != true else { return }
            self.close()
            // Five in a row means it isn't coming back. Now and then over a long day is normal.
            if self.lastRestart.timeIntervalSinceNow < -10 { self.restarts = 0 }
            self.lastRestart = Date()
            self.restarts += 1
            do {
                guard self.restarts <= 5 else { throw NoMicrophone() }
                if self.restarts > 2 { self.plain = true }
                try self.open()
            } catch {
                self.stop()
                self.onLost?()
            }
        }
        engine.prepare()
        do { try engine.start() } catch {
            guard voice else { throw error }
            close()
            plain = true
            return try open()
        }
        guard voice else { return }
        // Some devices start but never deliver any sound this way.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self, weak engine] in
            guard let self, let engine, self.engine === engine, self.lock.withLock({ self.on && !self.arrived }) else { return }
            self.close()
            self.plain = true
            do { try self.open() } catch { self.stop(); self.onLost?() }
        }
    }

    private func close() {
        guard let old = engine else { return }
        engine = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        old.inputNode.removeTap(onBus: 0)
        old.stop()
        old.reset()
    }

    private static func rms(_ buffer: AVAudioPCMBuffer) -> Double {
        guard let data = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        let all = UnsafeBufferPointer(start: data, count: Int(buffer.frameLength))
        return Double((all.reduce(0) { $0 + $1 * $1 } / Float(all.count)).squareRoot())
    }
}

/// Notices when somebody starts and stops talking, also in a room that is never quite silent.
struct Gate {
    private var floor = 1.0, quiet = 0.0, loud = 0.0
    private var open = false
    private(set) var broken = true
    /// Speech, up to this moment.
    var speaking: Bool { open && quiet < 0.2 }

    init() {}

    /// `open`: this could be speech. `paused`: once, `wait` seconds into a pause.
    /// `broke`: once, when it has been quiet so long that the next words are a new phrase.
    mutating func take(_ loudness: Double, seconds: Double, wait: Double) -> (open: Bool, paused: Bool, broke: Bool) {
        floor = min(max(loudness, 1e-4), floor * (1 + 0.25 * seconds))
        if loudness >= max(0.003, floor * 2.5) {
            loud += seconds
            quiet = 0
            // A single click of a key is shorter than this.
            if loud >= 0.04 { open = true; broken = false }
            return (open, false, false)
        }
        loud = 0
        quiet += seconds
        let paused = open && quiet >= wait
        if paused { open = false }
        let broke = !broken && quiet >= 0.6
        if broke { broken = true }
        return (open || paused, paused, broke)
    }
}

/// Whether some other app is playing sound through a loudspeaker right now. Only asks macOS who is playing; nothing is recorded.
enum LoudMac {
    static var isPlaying: Bool {
        let system = AudioObjectID(kAudioObjectSystemObject)
        if let out = read(system, kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0)) {
            let id = read(out, kAudioDevicePropertyDeviceUID, "" as CFString) as String? ?? ""
            let name = (read(out, kAudioObjectPropertyName, "" as CFString) as String? ?? "").lowercased()
            // What plays in headphones never reaches the microphone.
            if id.contains("Headphone") || ["airpods", "headphone", "headset", "earbuds", "buds", "kopfhörer"].contains(where: name.contains) { return false }
        }
        var place = address(kAudioHardwarePropertyProcessObjectList), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &place, 0, nil, &size) == noErr, size > 0 else { return false }
        var all = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &place, 0, nil, &size, &all) == noErr else { return false }
        let own = ProcessInfo.processInfo.processIdentifier
        return all.contains { read($0, kAudioProcessPropertyIsRunningOutput, UInt32(0)) == 1 && read($0, kAudioProcessPropertyPID, pid_t(0)) != own }
    }

    private static func address(_ what: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: what, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private static func read<T>(_ object: AudioObjectID, _ what: AudioObjectPropertySelector, _ empty: T) -> T? {
        var place = address(what), value = empty, size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &place, 0, nil, &size, $0) } == noErr ? value : nil
    }
}
