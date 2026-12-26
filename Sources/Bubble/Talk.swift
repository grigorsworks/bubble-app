import SwiftUI

/// Talking to Bubble without opening the window: a click on the pill, or saying "Bubble".
/// Each request starts at the first short pause, while the user may still be going on.
@MainActor
final class TalkMode {
    private let model: BubbleModel, store: ChatStore, assistant: Assistant, reflex: Reflex
    private var voice: Voice { .shared }
    /// What is being said now and not sent yet.
    private var words = ""
    private var settled = false
    private var lastWord = ContinuousClock.now
    /// When the person began to say them, for a yes that is about money.
    private var began: ContinuousClock.Instant?
    /// What was already sent of this paragraph, and the message it is in.
    private var paragraph = ""
    private var message: UUID?
    /// The microphone is off and the last words are on their way.
    private var closing = false
    /// "Stop" already stopped the work; the words after it may still make it "stop the music".
    private var halted = false
    /// The user began speaking after a pause, so it is a new request and not the rest of the last one.
    private var late = false
    /// Messages that were spoken. Only their answers are read aloud.
    private var spoken: Set<UUID> = []
    private var speaker: Speaker { .shared }
    private var watch: Task<Void, Never>?
    private var goodbye: Task<Void, Never>?
    /// The latest answer, and when it was last on show: a wish about its look may bring it back.
    private var lastAnswer = ""
    private var shownAt: ContinuousClock.Instant?
    /// The reply that had its box already. It never comes back by itself.
    private var boxed: UUID?
    /// The user said stop: what was being answered stays away.
    private var hushed = false
    /// What is being said was already tried as a wish about the answer box.
    private var tried = false
    /// The words so far end with a comma.
    private var trailsOff = false
    /// When the last piece was sent, and whether it sounded unfinished: words right after it belong to it.
    private var sentAt: ContinuousClock.Instant?
    private var sentHalf = false
    /// The user began speaking right after the last piece was sent.
    private var soon = false
    /// An answer came while the user was speaking and was not shown.
    private var held = false
    /// What the box says about trouble that may still pass.
    private var trouble: String?

    enum Place { case chat, settings }
    /// Said on their own, these open the window.
    private static let chatWords: Set = ["open chat", "open the chat", "open my chat", "open my chats", "show chat", "chat", "öffne den chat", "chat öffnen"]
    private static let settingsWords: Set = ["open settings", "settings", "show settings", "open the settings", "open your settings",
                                             "einstellungen", "öffne die einstellungen", "einstellungen öffnen"]

    /// Words after this long a silence, with nothing being done, start a new paragraph.
    private static let paragraphPause = Duration.seconds(4)
    /// Listening ends only when the user ends it. This is for a microphone that was forgotten.
    private static let forgotten = Duration.seconds(600)
    private static let endWords = ["stop the call", "end the call", "stop call", "end call", "stop listening", "hang up", "stop talking"]
    /// These often go on ("hang up the coat"), so they count once the speaker pauses.
    private static let softEnds: Set = ["stop listening", "hang up", "stop talking"]
    private static let fillers: Set = ["um", "uh", "erm", "hmm", "mm", "ähm", "äh"]
    /// May stand before or after "stop call" and "open Notes".
    private static let polite: Set = ["please", "can", "could", "would", "you", "okay", "ok", "hey", "bubble", "now", "also", "so", "alright", "thanks",
                                      "and", "then", "um", "uh", "bitte", "und", "dann"]
    private static let nodding: Set = ["yes", "yeah", "yep", "yup", "mhm", "good", "nice", "cool", "great", "perfect", "right", "sure", "wow", "thank",
                                       "keep", "going", "continue", "come", "go", "on", "carry", "ja", "gut", "super", "weiter", "danke"]
    /// What follows these is mostly text or a story, where "and then" is no new task.
    private static let telling: Set = ["type", "write", "tell", "send", "say", "read", "dictate", "story", "message", "email", "who", "where", "when", "if",
                                       "how", "that", "says", "saying", "about", "schreib", "schreibe", "erzähl", "erzähle", "sag", "geschichte"]
    /// After one of these a sentence surely goes on.
    private static let open: Set = ["and", "then", "to", "the", "a", "an", "of", "for", "with", "in", "on", "at", "my", "or", "but", "so", "that",
                                    "um", "uh", "like", "from", "about", "und", "dann", "der", "die", "das", "ein", "eine", "zu", "mit"]
    private static let verbs: Set = ["open", "close", "quit", "play", "draw", "go", "click", "type", "write", "search", "make", "create", "show", "find",
                                     "scroll", "turn", "send", "start", "put", "tell", "read", "switch", "set", "add", "look", "press", "delete", "copy",
                                     "öffne", "schließ", "schließe", "spiel", "spiele", "zeichne", "mach", "zeig", "zeige", "such", "suche", "geh", "starte"]

    init(model: BubbleModel, store: ChatStore, assistant: Assistant, reflex: Reflex) {
        self.model = model
        self.store = store
        self.assistant = assistant
        self.reflex = reflex
        voice.onTalk = { [weak self] text, final in self?.heard(text, final) }
        voice.onTalkEnded = { [weak self] problem in self?.ended(problem) }
        voice.onWake = { [weak self] in self?.begin() }
        voice.onDoubt = { [weak self] listening in
            self?.show(listening ? "Was that you? Your Mac is playing sound. Say “Bubble” again."
                                 : "I heard my name, but your Mac is playing sound. Click me to talk.")
        }
        assistant.onReply = { [weak self] asked, reply, text, final in
            guard let self else { return }
            // Only the finished answer is shown, in a box of its own.
            if final { write(text, of: reply) }
            guard spoken.contains(asked) else { return }
            speaker.read(text, of: reply, final: final)
        }
        assistant.onQuestion = { [weak self] asked, question in
            guard let self, spoken.contains(asked) else { return }
            speaker.say(question.title) { [weak self] in self?.assistant.wasRead(question.id) }
        }
        followReply()
        followTrouble()
        followWindow()
    }

    /// The click on the pill.
    func toggle() { model.listening ? finish() : start() }

    func start() {
        guard !model.listening else { return }
        if closing { wrapUp(); voice.stopTalk() }
        guard voice.startTalk() else {
            // The language needs sorting out first, and Settings says how.
            model.open(settings: true)
            SettingsPage.current = .voice
            return
        }
        begin()
    }

    /// Off, and what was said so far still counts, also the words the recogniser is still writing.
    func finish() {
        guard model.listening else { return }
        watch?.cancel()
        watch = nil
        closing = true
        withAnimation(.pop) { model.listening = false }
        voice.finishTalk { [weak self] in self?.wrapUp() }
    }

    /// The window was opened with the three dots or the logo. The microphone goes off at once.
    func openedByHand() {
        guard model.listening || closing else { return }
        // Finished requests were sent at their pause. Half a sentence isn't one.
        stop()
    }

    /// The last words are in.
    private func wrapUp() {
        guard closing else { return }
        closing = false
        sendRest()
    }

    private func sendRest() {
        var rest = words
        words = ""
        if let before = Self.beforeEnd(rest) { rest = before }
        if Self.quits(rest) { NSApp.terminate(nil); return }
        if Self.stops(rest) || Self.leaves(rest) { hush(); if assistant.busy { assistant.stop() }; return }
        if let place = Self.opens(rest) { openWindow(place); return }
        if !Self.saysNothing(rest), !wish(rest) { hand(rest) }
    }

    /// Off, and anything unsent is dropped.
    func stop() {
        watch?.cancel()
        watch = nil
        words = ""
        closing = false
        speaker.hush()
        voice.stopTalk()
        withAnimation(.pop) { model.listening = false }
    }

    private func begin() {
        words = ""
        settled = false
        trailsOff = false
        held = false
        lastWord = .now
        halted = false
        // While something is being done, the words still belong to it.
        if !assistant.busy { paragraph = ""; message = nil }
        speaker.hush()
        speaker.warmUp()
        assistant.start()   // Ready before the first request.
        withAnimation(.pop) { model.listening = true }
        watch?.cancel()
        watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(20))
                guard let self, !Task.isCancelled else { return }
                self.tick()
            }
        }
    }

    private func heard(_ text: String, _ final: Bool) {
        guard model.listening || closing else { return }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let all = Words.tokens(text)
        let echo = speaker.echo(in: all.map(\.word))
        if echo == all.count {
            // Bubble's own voice, and nothing else yet.
            if final { voice.nextTalk() }
            return
        }
        if echo > 2 {
            // The user talks right after it, or over it.
            voice.useTalk(echo)
            heard(String(text[all[echo].at...]), final)
            return
        }
        // Whoever starts talking gets silence.
        // "Okay" and "nice" don't take away an answer that is still being read.
        if !Self.saysNothing(text), !Self.cheers(text) { speaker.hush(); clearAnswer() }
        if words.isEmpty {
            tried = false
            late = ContinuousClock.now - lastWord > Self.paragraphPause
            soon = sentAt.map { ContinuousClock.now - $0 < Self.soonAfter } ?? false
        }
        if words.isEmpty, !assistant.busy, ContinuousClock.now - lastWord > Self.paragraphPause { paragraph = ""; message = nil }
        if text != words { lastWord = .now }
        words = text
        settled = final
        trailsOff = voice.trailsOff
        began = voice.talkBegan
        if closing { return }
        // Ending and stopping never wait for anything.
        if let before = Self.beforeEnd(text), final || before.isEmpty && !Self.softEnds.contains(Self.plain(text)) {
            stop()
            if Self.stops(before) { hush(); assistant.stop() }
            else if let place = Self.opens(before) { openWindow(place) }
            else if !Self.saysNothing(before), !wish(before) { hand(before) }
            return
        }
        // These wait for a short pause: it may still become "quit Chrome", "stop the music" or "open chat GPT".
        if Self.quits(text) || Self.leaves(text) || Self.opens(text) != nil { return }
        if Self.stops(text) {
            hush()
            Sounds.shared.cancel()
            if assistant.busy, !halted { assistant.stop(); halted = true }
        } else if final, voice.hearing {
            // The recogniser settles words in the middle of a sentence too. `tick` sends them if nothing more comes.
            startAhead()
        } else if final, Self.ending(text, trailsOff: trailsOff) == .complete, wish(text) {
            next()
        } else if final, Self.ending(text) != .open, QuickTalk.answer(text) != nil || reflex.match(text, screen: nil) != nil || Assistant.newChatRequest(text) == "" {
            send(text)
        } else { startAhead() }
    }

    /// What was said before "stop call", or nil when the words don't end with that.
    /// "Tell Anna to end the call" doesn't: only a new sentence or "and then" may come before it.
    static func beforeEnd(_ text: String) -> String? {
        var all = Words.tokens(text)
        while let last = all.last, polite.contains(last.word) { all.removeLast() }
        for phrase in endWords {
            let end = phrase.split(separator: " ").map(String.init)
            guard all.count >= end.count, all.suffix(end.count).map(\.word) == end else { continue }
            let at = all[all.count - end.count].at
            var before = Array(all.dropLast(end.count))
            let mark = text[..<at].last { !$0.isWhitespace }
            let apart = mark.map { ".!?,;".contains($0) } ?? true
            if !apart, !["then", "okay", "ok", "please", "bubble"].contains(before.last?.word ?? "") { return nil }
            while let last = before.last, polite.contains(last.word) { before.removeLast() }
            guard let last = before.last else { return "" }
            // Up to the end of its last word.
            let rest = text[last.at..<at]
            let stop = rest.firstIndex { $0.isWhitespace || ".!?,;".contains($0) } ?? at
            return String(text[..<stop])
        }
        return nil
    }

    /// "Stop", also when it comes after words that were not sent yet.
    static func stops(_ text: String) -> Bool {
        let all = plain(text)
        if Reflex.isStop(all) || !all.isEmpty && all.split(separator: " ").allSatisfy({ $0 == "stop" }) { return true }
        guard let last = text.split(whereSeparator: { ".!?".contains($0) }).last(where: { !plain(String($0)).isEmpty }) else { return false }
        return Reflex.isStop(plain(String(last)))
    }

    /// "Quit" alone ends the work and the listening. Only "quit Bubble" closes Bubble.
    static func leaves(_ text: String) -> Bool {
        let all = Words.tokens(text).map(\.word)
        return all.filter { !polite.contains($0) } == ["quit"]
    }

    /// "Quit Bubble", "close Bubble", and nothing else: "quit Chrome" means Chrome.
    static func quits(_ text: String) -> Bool {
        let all = Words.tokens(text).map(\.word)
        // The name comes last: "Bubble, quit" only calls it.
        guard let verb = all.firstIndex(where: { ["quit", "close", "exit"].contains($0) }),
              all[verb...].dropFirst().first == "bubble" else { return false }
        return all.filter { !polite.contains($0) }.count == 1
    }

    /// "Open the chat", "settings", and nothing else: "open settings in Safari" means Safari.
    static func opens(_ text: String) -> Place? {
        let said = Words.tokens(clean(text)).map(\.word).filter { !polite.contains($0) }.joined(separator: " ")
        return chatWords.contains(said) ? .chat : (settingsWords.contains(said) ? .settings : nil)
    }

    private func openWindow(_ place: Place) { model.open(settings: place == .settings) }

    /// How finished a sentence sounds.
    enum Ending { case complete, maybe, open }

    /// Settled words are sent after this long a silence, in seconds, if the speaker isn't heard again.
    /// Every ending has an upper bound, so nothing ever hangs.
    static func wait(_ ending: Ending, settled: Bool, quick: Bool = false) -> Double {
        switch ending {
        case .complete: settled ? 0.12 : (quick ? 0.3 : 1.2)
        case .maybe: settled ? 0.9 : 1.5
        case .open: 3
        }
    }
    /// Somebody who is heard again gets this long until the next words are written.
    private static let nextWords = 0.7
    /// Words this soon after a piece was sent may be the rest of it.
    private static let soonAfter = Duration.seconds(2)

    /// A sentence never ends with these. Exceptions such as "turn it on" are looked at first.
    private static let leading: Set = open.union([
        "because", "which", "whose", "if", "while", "until", "than", "as", "into", "onto", "by", "via", "between", "without", "your", "his", "their", "our",
        "its", "im", "i", "every", "called", "named", "titled", "saying", "says", "lets", "plus", "minus", "divided",
        "weil", "dass", "daß", "wenn", "ob", "welche", "welcher", "welches", "welchen", "den", "dem", "des", "einen", "einem", "einer", "mein", "meine",
        "meinen", "meinem", "meiner", "dein", "deine", "deinen", "im", "am", "an", "auf", "von", "vom", "für", "bei", "nach", "zum", "zur", "über",
        "oder", "aber", "als", "ich", "namens",
    ])
    /// So far only the way into a request.
    private static let stems: Set = ["can you", "could you", "would you", "will you", "can i", "i want", "i need", "id like", "i would like", "i want you", "i need you",
                                     "i wanted", "i think", "kannst du", "könntest du", "würdest du", "ich will", "ich möchte", "ich brauche", "ich hätte gern"]
    /// These alone, or with only "me" or "it" after them, lack what they are about.
    private static let needy: Set = ["call", "open", "close", "type", "write", "search", "find", "make", "create", "show", "send", "put", "tell", "set", "add", "turn", "switch",
                                     "draw", "give", "remind", "move", "rename", "öffne", "schließ", "schließe", "mach", "mache", "zeig", "zeige", "such", "suche",
                                     "schreib", "schreibe", "schick", "schicke", "gib", "sag", "stell", "stelle", "erinnere", "zeichne", "starte"]
    private static let placed: Set = ["make", "put", "set", "turn", "move", "rename", "call", "stell", "stelle", "dreh"]
    private static let messages: Set = ["message", "email", "mail", "text", "letter", "nachricht", "brief"]
    private static let sending: Set = ["send", "write", "schick", "schicke", "schreib", "schreibe"]
    private static let questions: Set = ["what", "whats", "who", "whos", "where", "wheres", "when", "why", "how", "hows", "which", "is", "are", "do", "does", "did",
                                         "was", "wer", "wo", "wann", "warum", "wie", "ist", "sind"]
    private static let describing: Set = ["best", "big", "bigger", "small", "smaller", "new", "newest", "old", "oldest", "latest", "last", "next", "first", "second", "other", "same", "good", "nice", "cheap",
                                          "cheapest", "long", "short", "red", "blue", "green", "black", "white", "whole", "nearest", "large", "little", "quick",
                                          "beste", "besten", "große", "großen", "kleine", "kleinen", "neue", "neuen", "letzte", "letzten", "nächste", "nächsten", "andere", "anderen", "erste", "ersten"]
    /// "Turn it on", "mach das Licht an".
    private static let switching: Set = ["turn", "switch", "keep", "leave", "mach", "mache", "schalt", "schalte", "stell", "stelle", "dreh", "spiel", "spiele", "schließ", "schließe"]
    private static let numbers: Set = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "fifteen", "twenty", "thirty", "forty", "fifty",
                                       "ein", "eins", "zwei", "drei", "vier", "fünf", "sechs", "sieben", "acht", "neun", "zehn", "fünfzehn", "zwanzig", "dreißig"]
    /// The first word of the rest of a sentence.
    private static let joining: Set = ["and", "then", "but", "or", "because", "with", "to", "in", "on", "for", "at", "from", "about", "that", "which", "into", "of", "by",
                                       "called", "saying", "und", "dann", "aber", "oder", "weil", "mit", "nach", "auf", "für", "dass", "von", "zu", "im"]
    /// The first word of a sentence of its own, besides verbs, questions and "please".
    private static let starting: Set = ["i", "im", "id", "ill", "its", "thats", "this", "no", "not", "dont", "stop", "wait", "actually", "sorry", "never", "lets", "new", "give",
                                        "remind", "call", "pause", "skip", "volume", "ich", "nein", "warte", "kannst", "könntest", "gib", "schreib", "schick", "undo"]
    /// Never begun before the whole sentence is there: these can't be taken back, or reach other people.
    private static let careful: Set = ["send", "buy", "order", "pay", "delete", "remove", "erase", "trash", "empty", "clear", "close", "quit", "post", "publish", "share",
                                       "submit", "reply", "forward", "tweet", "book", "call", "email", "message", "transfer", "cancel", "uninstall", "install",
                                       "schick", "schicke", "sende", "kauf", "kaufe", "bestell", "bestelle", "bezahl", "bezahle", "lösch", "lösche", "entferne", "schließ",
                                       "schließe", "beende", "poste", "teile", "veröffentliche", "antworte", "ruf"]
    /// The speaker is still making up their mind.
    private static let unclear: Set = ["um", "uh", "erm", "hmm", "ähm", "äh", "oops", "scratch", "meant", "mean", "nevermind", "maybe", "something", "whatever", "actually", "wait", "sorry", "no", "not", "dont", "vielleicht",
                                       "irgendwas", "irgendwie", "warte", "nein", "nicht"]

    /// Whether more words are surely coming, may be coming, or the sentence is whole. The full stop means nothing:
    /// the recogniser puts one after every pause.
    static func ending(_ text: String, trailsOff: Bool = false) -> Ending {
        var all = Words.tokens(text).map(\.word)
        while let first = all.first, fillers.contains(first) || ["okay", "ok", "hey", "bubble", "please", "bitte", "so", "and", "then", "und", "dann"].contains(first), all.count > 1 { all.removeFirst() }
        while let last = all.last, ["please", "bitte"].contains(last), all.count > 1 { all.removeLast() }
        guard let last = all.last else { return .open }
        if stems.contains(all.joined(separator: " ")) { return .open }
        // The request without "can you".
        var body = all
        while let first = body.first, polite.contains(first) || ["kannst", "könntest", "du", "mir", "mal"].contains(first), body.count > 1 { body.removeFirst() }
        let verb = body[0], before = body.count > 1 ? body[body.count - 2] : ""
        let found = whole(body, verb, before, last)
        return found == .complete && trailsOff ? .maybe : found
    }

    private static func whole(_ body: [String], _ verb: String, _ before: String, _ last: String) -> Ending {
        let asks = questions.contains(verb)
        if body.count == 1 {
            if needy.contains(verb) { return .open }
            return leading.contains(verb) ? .open : .complete
        }
        // "Show me", "make it", "tell Anna"
        if body.count == 2 {
            if needy.contains(verb), ["me", "us", "mir", "uns", "mich"].contains(last) { return .open }
            if placed.contains(verb), ["it", "that", "this", "them", "es", "das", "ihn", "sie"].contains(last) { return .open }
            if ["mach", "mache"].contains(verb), ["es", "ihn", "sie"].contains(last) { return .maybe }
            if ["tell", "ask", "sag", "frag"].contains(verb) { return .open }
            if ["go", "come", "carry", "hold"].contains(verb), last == "on" { return .complete }
            if ["log", "sign", "zoom", "check"].contains(verb), last == "in" { return .complete }
            if ["text", "email", "message"].contains(verb), !["bigger", "larger", "smaller", "größer", "kleiner"].contains(last) { return .maybe }
        }
        if ["tell", "ask", "sag"].contains(verb), body.count == 3, ["my", "the", "meiner", "meinem"].contains(before) { return .maybe }
        // "Write an email to" is heard as "write an email too" when the speaker stops there.
        if ["too", "two"].contains(last), messages.contains(before) || sending.union(["give", "move", "forward", "share"]).contains(verb) && ["it", "this", "that", "them"].contains(before) { return .open }
        // "Log me in", but not "log me"
        if ["log", "sign", "let", "check"].contains(verb), body.count == 3, ["me", "us", "mich", "uns"].contains(before), ["in", "out"].contains(last) { return .complete }
        // "Set a timer for", "stell den Timer auf"
        if ["for", "to", "auf", "für"].contains(last), ["timer", "alarm", "wecker"].contains(before) { return .open }
        // "What's the weather like", "take a screenshot of that"
        if asks, last == "like", body.count > 2 { return .maybe }
        if ["that", "this"].contains(last), ["of", "for", "with", "from", "about", "like", "in", "on", "to"].contains(before) { return .maybe }
        // "Search for the best", "draw a big": of what?
        if body.count > 2, describing.contains(last), ["a", "an", "the", "my", "ein", "eine", "einen", "der", "die", "das", "den"].contains(before) { return .maybe }
        if leading.contains(last) {
            // "Turn the wifi on", "mach die Musik an", but not "turn on".
            if body.count > 2, switching.contains(verb), ["on", "in", "an", "auf", "zu", "ein"].contains(last), !leading.contains(before) { return .complete }
            // "Open that", "mach das", "what is that"
            if ["that", "das"].contains(last), body.count == 2 || asks && body.count < 5 { return .maybe }
            // "What is this for", "what does it look like"
            if asks, ["this", "that", "it", "these", "those", "you", "they", "look", "looks", "sound", "looking", "talking", "listening", "come", "made"].contains(before) { return .maybe }
            if last == "so", ["think", "hope", "guess"].contains(before) { return .complete }
            return .open
        }
        // "What's 5 times"
        if last == "times", asks || verb == "calculate" || isNumber(verb) { return .open }
        // "Send a message", "write an email to Anna"
        if sending.contains(verb), let i = body.lastIndex(where: messages.contains) {
            let after = body[(i + 1)...]
            if after.isEmpty || ["to", "an"].contains(after.first ?? "") && after.count <= (["my", "the", "meine", "meinen"].contains(after.dropFirst().first ?? "") ? 3 : 2) { return .maybe }
        }
        // "Set a timer", "set a timer for five", "remind me in ten"
        let timed = body.contains { ["timer", "alarm", "wecker", "remind", "erinnere"].contains($0) }
        if timed, ["timer", "alarm", "wecker"].contains(last), ["set", "start", "stell", "stelle"].contains(verb) { return .maybe }
        if isNumber(last), ["in", "for", "auf", "für"].contains(before), timed && !body.contains("alarm") && !body.contains("wecker") || verb == "wait" || before == "in" && last.count < 3 || before == "in" && !last.allSatisfy(\.isNumber) { return .maybe }
        // "Make it a bit"
        if ["bit", "bisschen"].contains(last), ["make", "mach", "mache"].contains(verb) { return .maybe }
        // "If the page is open": what then?
        if ["if", "when", "once", "because", "while", "after", "wenn", "weil", "falls", "sobald"].contains(verb), body.count < 7,
           !["is", "are", "was", "do", "does", "did", "will", "can", "should"].contains(body[1]) { return .maybe }
        return .complete
    }

    private static func isNumber(_ word: String) -> Bool { numbers.contains(word) || !word.isEmpty && word.allSatisfy(\.isNumber) }

    /// Only "um", "and" or the name so far: nothing to do yet.
    static func saysNothing(_ text: String) -> Bool {
        Words.tokens(text).allSatisfy { open.contains($0.word) || fillers.contains($0.word) || ["bubble", "hey"].contains($0.word) }
    }

    /// Without "um" in front, and without a "stop" that was already obeyed.
    static func clean(_ text: String) -> String {
        var text = text
        if let end = text.firstIndex(where: { ".!?".contains($0) }), Reflex.isStop(plain(String(text[..<end]))) {
            text = String(text[end...].drop { !$0.isLetter && !$0.isNumber })
        }
        let all = Words.tokens(text)
        guard let first = all.firstIndex(where: { !fillers.contains($0.word) }), first > 0 else { return text }
        return String(text[all[first].at...])
    }

    /// "Play some jazz and then draw a …": the first part is complete, so it starts while the user goes on.
    private func startAhead() {
        guard let cut = Self.firstPart(words) else { return }
        let all = Words.tokens(words)
        let part = words[..<all[cut].at].trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: ",")))
        voice.useTalk(cut)
        words = String(words[all[cut].at...])
        hand(part)
        // The rest is the same request, also when the first part is done already.
        soon = true
    }

    /// How many words from the start are a finished task of their own.
    static func firstPart(_ text: String) -> Int? {
        let all = Words.tokens(text)
        guard let start = all.firstIndex(where: { !polite.contains($0.word) }), verbs.contains(all[start].word) else { return nil }
        guard !all.contains(where: { unclear.contains($0.word) }) else { return nil }
        for i in stride(from: all.count - 2, to: start + 2, by: -1) where verbs.contains(all[i].word) && ["then", "dann"].contains(all[i - 1].word) {
            let cut = ["and", "und"].contains(all[i - 2].word) ? i - 2 : i - 1
            guard cut >= start + 2, !all[start..<cut].contains(where: { telling.contains($0.word) || careful.contains($0.word) }),
                  ending(String(text[..<all[cut].at])) == .complete else { continue }
            return cut
        }
        return nil
    }

    private func tick() {
        let quiet = ContinuousClock.now - lastWord
        guard !words.isEmpty else {
            if assistant.busy || assistant.confirm != nil { return }
            if quiet > Self.forgotten { stop() }
            return
        }
        let seconds = Double(quiet.components.seconds) + Double(quiet.components.attoseconds) / 1e18
        if Self.quits(words) {
            if seconds > 0.6 { stop(); NSApp.terminate(nil) }
            return
        }
        if Self.stops(words) {
            // Only the work ends. Bubble stays there for what the user wants instead.
            if seconds > 0.6 { hush(); next() }
            return
        }
        if Self.leaves(words) {
            if seconds > 0.6 { hush(); if assistant.busy { assistant.stop() }; stop() }
            return
        }
        if let place = Self.opens(words) {
            if seconds > 0.6 { stop(); openWindow(place) }
            return
        }
        if Self.saysNothing(words) {
            if quiet > Self.paragraphPause { next() }
            return
        }
        let quick = QuickTalk.answer(words) != nil
        let ending = quick ? Ending.complete : Self.ending(words, trailsOff: trailsOff)
        // Settled, but the user is speaking again and the next words are on their way.
        if settled, seconds < Self.nextWords, voice.hearing { return }
        let enough = seconds > Self.wait(ending, settled: settled, quick: quick)
        // With an answer just shown, the words may be about its look: only a pause tells.
        if !tried, answerIsRecent || AnswerWish.namesAnswers(words) {
            guard ending == .complete && (settled && seconds > 0.1 || seconds > 0.6) || enough else { return }
            if wish(words) { next(); return }
        }
        if enough || ending != .open && reflex.matchPartial(words, screen: nil, quiet: seconds) != nil { send(words) }
    }

    private func send(_ text: String) {
        next()
        hand(text)
    }

    /// Gives a piece to the assistant: into the paragraph being spoken, or as a new one.
    private func hand(_ text: String) {
        let text = Self.clean(text)
        // Answered on the spot, and what is being done goes on.
        if QuickTalk.answer(text) != nil { message = nil; paragraph = "" }
        else if assistant.busy {
            // "Okay", "keep going": the work goes on. While a question is open, it may be the answer.
            if assistant.confirm == nil, Self.nods(text) { showHeld(); return }
            // A new request replaces what is being done. The rest of the same request waits for its turn.
            if Self.replaces(text, late: late) { message = nil; paragraph = "" }
        } else {
            // "Okay" after an answer needs no reply, unless Bubble had asked something.
            if assistant.confirm == nil, Self.nods(text), !lastAnswer.contains("?") { showHeld(); return }
            // What was answered is over: this is a new message with an answer of its own,
            // unless it is the rest of a sentence that was sent a moment too early.
            if !(soon && Self.continues(text, half: sentHalf)) { message = nil; paragraph = "" }
        }
        late = false
        soon = false
        held = false
        sentAt = .now
        sentHalf = Self.ending(text, trailsOff: trailsOff) != .complete
        hushed = false
        // Something typed since then is a message of its own, and this must not go in above it.
        if store.selected?.messages.last(where: \.fromUser)?.id != message { message = nil; paragraph = "" }
        let newChat = Assistant.newChatRequest(text)
        if newChat == nil, let message, assistant.goOn(text, after: message) {
            spoken.insert(message)
            paragraph = ChatStore.joined(paragraph, text)
            return
        }
        message = assistant.send(text, .spoken(began))
        if let message { spoken.insert(message) }
        paragraph = message == nil ? "" : text
        if newChat == "" { show("New chat. What’s next?") }
    }

    /// Whether words said right after a piece was sent are the rest of it: always after half a sentence,
    /// otherwise unless they begin a sentence of their own.
    static func continues(_ text: String, half: Bool) -> Bool {
        var all = Words.tokens(text).map(\.word)
        while let first = all.first, fillers.contains(first) { all.removeFirst() }
        guard let first = all.first else { return false }
        // Taking something back is never the rest of it.
        if ["scratch", "oops", "whoops", "nevermind", "forget", "vergiss"].contains(first) || all.starts(with: ["never", "mind"]) { return false }
        if half || joining.contains(first) { return true }
        return !(polite.contains(first) || nodding.contains(first) || verbs.contains(first) || questions.contains(first) || starting.contains(first)
                 || QuickTalk.answer(text) != nil)
    }

    /// An answer that came while the user only said "okay".
    private func showHeld() {
        guard held, !hushed, !lastAnswer.isEmpty else { return }
        held = false
        model.answerNumber += 1
        show(lastAnswer)
    }

    /// "Okay", "nice, thank you": said while listening to an answer, not to end it.
    static func cheers(_ text: String) -> Bool {
        Words.tokens(text).allSatisfy { ["okay", "ok", "thanks"].contains($0.word) || fillers.contains($0.word) || nodding.contains($0.word) && $0.word != "go" }
    }

    /// Agreeing or cheering on, and nothing else.
    static func nods(_ text: String) -> Bool {
        let all = Words.tokens(text).map(\.word)
        return !all.isEmpty && all.allSatisfy { polite.contains($0) || fillers.contains($0) || nodding.contains($0) }
    }

    /// Words said while something is being done: true for "okay, can you now open Notes" and for anything after a pause,
    /// false for "and then open Notes".
    static func replaces(_ text: String, late: Bool) -> Bool {
        var all = Words.tokens(text).map(\.word)
        let whole = " " + all.joined(separator: " ") + " "
        if [" you now ", " okay now ", " ok now ", " alright now ", " instead ", " forget that ", " forget it "].contains(where: whole.contains) { return true }
        while let first = all.first, fillers.contains(first) || ["okay", "ok", "hey", "bubble", "so", "please"].contains(first) { all.removeFirst() }
        if ["and", "then", "also", "plus", "after", "afterwards", "und", "dann", "auch", "danach"].contains(all.first ?? "") { return false }
        if all.prefix(4).contains(where: { ["also", "auch"].contains($0) }) { return false }
        return late
    }

    /// Keeps listening, for what comes next.
    private func next() {
        words = ""
        settled = false
        halted = false
        // `trailsOff` stays for `hand`, and is set again with the next words.
        voice.nextTalk()
    }

    private static func plain(_ text: String) -> String { Words.tokens(text).map(\.word).joined(separator: " ") }

    private func ended(_ problem: String?) {
        guard model.listening || closing else { return }
        watch?.cancel()
        watch = nil
        closing = false
        withAnimation(.pop) { model.listening = false }
        if let problem { show(problem) }
        sendRest()
    }

    // MARK: The answer

    /// While the window is closed, the answer shows in a box under the character for a while.
    private func followReply() {
        withObservationTracking { _ = assistant.busy } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.assistant.busy { self.hushed = false } else { self.showReply() }
                    self.followReply()
                }
            }
        }
    }

    /// Trouble that Bubble is still working on, such as a lost connection, stays in the box until it is over.
    /// Otherwise the pill would only say "Thinking".
    private func followTrouble() {
        withObservationTracking { _ = assistant.error } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let error = self.assistant.error {
                        if self.assistant.busy, !self.hushed, !self.model.isOpen, self.trouble != Self.oneLine(error) {
                            self.trouble = Self.oneLine(error)
                            self.model.answerNumber += 1
                            self.show(error, done: false)
                            if let last = self.store.selected?.messages.last(where: \.fromUser), self.spoken.contains(last.id) { self.speaker.say(error) }
                        }
                    } else if let old = self.trouble {
                        self.trouble = nil
                        if self.model.answer == old { self.clearAnswer() }
                    }
                    self.followTrouble()
                }
            }
        }
    }

    /// The chat shows everything, so the box goes when the window opens.
    private func followWindow() {
        withObservationTracking { _ = model.isOpen } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.voice.paused = self.model.isOpen
                    if self.model.isOpen { self.clearAnswer() }
                    self.followWindow()
                }
            }
        }
    }

    private func showReply() {
        guard !hushed, Self.saysNothing(words) else { return }
        guard let last = store.selected?.messages.last, !last.fromUser, boxed != last.id else { return }
        // An error was already shown under an id of its own.
        if let error = assistant.error, Self.oneLine(error) == lastAnswer { trouble = nil; if model.answer != nil { clearLater() }; return }
        write(assistant.error ?? last.text, of: last.id)
    }

    /// It stays out of the way while the user is saying something.
    private func write(_ text: String, of reply: UUID) {
        guard !hushed, !model.isOpen, boxed != reply else { return }
        boxed = reply
        if model.listening, !Self.saysNothing(words) { lastAnswer = Self.oneLine(text); held = true }
        else { model.answerNumber += 1; show(text) }
    }

    /// Lists and tables lose their marks here, while it is still clear where each line begins.
    private static func oneLine(_ text: String) -> String { AnswerText.plain(text) }

    /// Puts it in the box. One that is still being written is not timed out.
    private func show(_ text: String, done: Bool = true) {
        let text = Self.oneLine(text)
        guard !model.isOpen, !text.isEmpty else { return }
        goodbye?.cancel()
        lastAnswer = text
        shownAt = .now
        if model.answer == nil { withAnimation(.pop) { model.answer = text } } else { model.answer = text }
        if done { clearLater() }
    }

    private func clearAnswer() {
        goodbye?.cancel()
        guard model.answer != nil else { return }
        shownAt = .now
        withAnimation(.pop) { model.answer = nil }
    }

    private func hush() {
        hushed = true
        clearAnswer()
    }

    private var answerIsRecent: Bool {
        guard !model.isOpen, !lastAnswer.isEmpty else { return false }
        return model.answer != nil || shownAt.map { ContinuousClock.now - $0 < .seconds(10) } ?? false
    }

    /// True when the words were a wish about how the answer looks. That is then done, and the answer is back to see it.
    /// Asked once for what is being said, because asking already changes the look.
    private func wish(_ text: String) -> Bool {
        guard !tried, answerIsRecent || AnswerWish.namesAnswers(text), !Self.saysNothing(text) else { return false }
        tried = true
        guard AnswerLook.shared.obey(Self.clean(text)) else { return false }
        show(lastAnswer.isEmpty ? "My answers look like this now." : lastAnswer, done: !assistant.busy)
        return true
    }

    private func clearLater() {
        goodbye?.cancel()
        // Longer answers stay longer: enough to read all that the box can show without hurry.
        var left = 4 + Double(min(model.answer?.count ?? 0, 450)) / 14
        goodbye = Task { [weak self] in
            while left > 0 {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, !Task.isCancelled else { return }
                // Not while it is read out or the mouse is on it, and a moment longer after.
                if self.speaker.speaking || self.model.overAnswer { left = max(left, 2) } else { left -= 0.25 }
            }
            self?.clearAnswer()
        }
    }
}
