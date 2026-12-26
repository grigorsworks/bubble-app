import AppKit
import SwiftUI
import Vision

/// Wants to press one button, again and again, and then says so.
final class OneStep: Brain, @unchecked Sendable {
    @MainActor static var got: [String] = []
    func warmUp() async throws {}
    func begin(chat: UUID, history: [(fromUser: Bool, text: String)], instructions: String, tools: [ToolSpec]) async throws {}
    func send(_ input: BrainInput) -> AsyncThrowingStream<BrainEvent, Error> {
        AsyncThrowingStream { out in
            Task { @MainActor in
                if case .user(let text, _) = input {
                    Self.got.append(text)
                    for i in 1...Asking.steps { out.yield(.tool(ToolCall(id: "\(i)-\(UUID())", name: "click", arguments: ["element": "\(i)"]))) }
                } else { out.yield(.text("Done.")) }
                out.yield(.finished); out.finish()
            }
        }
    }
    func interrupt() async {}
    func shutDown() async {}
}
@MainActor final class Asking: Hands {
    static var steps = 1
    var question = "", detail = "Clicking “Proceed”", pressed = 0
    var tools: [ToolSpec] { [ToolSpec(name: "click", description: "", arguments: ["element": ""], required: [])] }
    func screenText(changesOnly: Bool) async -> String? { nil }
    func risk(of call: ToolCall) -> Risk { .ask(question) }
    func describe(_ call: ToolCall) -> String { detail }
    func run(_ call: ToolCall) async -> ToolResult { pressed += 1; return ToolResult(id: call.id, text: "Clicked.") }
    func stopEverything() {}
}

@MainActor var failures = 0
@MainActor func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { failures += 1 } }
func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
let paying = "Click “Proceed” on “Lamps”? This may cost money."

@MainActor final class Scene {
    let model = BubbleModel(), hands = Asking(), store: ChatStore
    let assistant: Assistant
    /// The chat the question belongs to.
    let its: UUID
    private var host: NSHostingView<AnyView>?
    var either = ""

    init(_ question: String = paying, detail: String = "Clicking “Proceed”", steps: Int = 1, others: Bool = true) async {
        let folder = URL.applicationSupportDirectory.appending(path: "Bubble")
        precondition(!folder.path.hasPrefix("/Users/\(NSUserName())/Library"), "Never with the real chats")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let mine = Chat(title: "Buy a lamp", messages: [Message(fromUser: true, text: "Earlier", sent: Date())])
        let other = Chat(title: "Another chat", messages: [Message(fromUser: true, text: "Hello", sent: Date()), Message(fromUser: false, text: "Hi there.", sent: Date())])
        try! JSONEncoder().encode([mine, other]).write(to: folder.appending(path: "chats.json"))
        store = ChatStore(); store.selectedID = mine.id; its = mine.id
        hands.question = question; hands.detail = detail; Asking.steps = steps; OneStep.got = []
        assistant = Assistant(model: model, store: store, hands: hands, makeBrain: { OneStep() })
        Control.shared.always = true
        Allowed.all = false
        assistant.start()
        assistant.send("Buy the lamp")
        await until { self.assistant.confirm != nil }
        guard assistant.confirm != nil else { print("FAIL the test itself: no question came"); exit(1) }
    }
    func until(_ ok: () -> Bool) async { for _ in 0..<1000 where !ok() { await pause(0.02) } }

    /// Draws the open window and reads the picture.
    func words(_ size: CGSize = SizeRules.normalWindow, _ name: String) async -> String {
        model.isOpen = true
        let view = NSHostingView(rootView: AnyView(MainWindow(model: model, store: store, assistant: assistant).frame(width: size.width, height: size.height)))
        view.frame = CGRect(origin: .zero, size: size); view.appearance = NSAppearance(named: .aqua)
        host = view
        for _ in 0..<8 { view.layoutSubtreeIfNeeded(); await pause(0.1) }
        let picture = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: picture)
        try! picture.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1] + "/\(name).png"))
        // Slow and exact, not the quick reading that the app uses.
        let ask = VNRecognizeTextRequest(); ask.recognitionLevel = .accurate; ask.usesLanguageCorrection = false
        try! VNImageRequestHandler(cgImage: picture.cgImage!).perform([ask])
        // Each way of reading skips a line now and then, so words may be in either.
        let whole = picture.cgImage!, part = whole.cropping(to: CGRect(x: whole.width / 4, y: whole.height * 42 / 100, width: whole.width * 3 / 4, height: whole.height * 58 / 100))!
        either = await ScreenWords.read(part, limit: 20).map(\.text).joined(separator: "\n")
        let again = VNRecognizeTextRequest(); again.recognitionLevel = .accurate
        try! VNImageRequestHandler(cgImage: part).perform([again])
        either += "\n" + (again.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        let text = (ask.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        either += "\n" + text
        return text
    }
    func end() async { host?.rootView = AnyView(EmptyView()); host = nil; assistant.stop(); await assistant.shutDown(); store.flush() }
}
func count(_ part: String, in text: String) -> Int { text.components(separatedBy: part).count - 1 }

@MainActor func shown() async {
    let long = String(repeating: "Click “Proceed” on a page with a very long name that goes on and on? ", count: 12) + "This may cost money."
    let places: [(String, (Scene) -> Void)] = [
        ("its own chat", { $0.store.selectedID = $0.its }), ("a new empty chat", { $0.store.newChat() }),
        ("another chat", { s in s.store.selectedID = s.store.chats.first { $0.title == "Another chat" }!.id }),
        ("Settings", { $0.model.showSettings = true; SettingsPage.current = .general }),
    ]
    for (size, how) in [(SizeRules.normalWindow, "usual"), (SizeRules.smallestWindow, "smallest")] {
        for (place, go) in places {
            for (question, detail, kind) in [(paying, "Clicking “Proceed”", "short"), (long, (1...60).map { "Line \($0) of the details" }.joined(separator: "\n"), "long")] {
                let s = await Scene(question, detail: detail)
                go(s)
                let seen = await s.words(size, "\(how)-\(kind)-\(place)".replacingOccurrences(of: " ", with: "-"))
                let yes = count("Yes, do it", in: seen), no = count("No, don", in: seen), asks = s.either.contains("Click") && s.either.contains("cost money")
                if !(yes == 1 && no == 1 && asks) { print("     read:", seen.replacingOccurrences(of: "\n", with: " | ")) }
                check(yes == 1 && no == 1 && asks, "\(kind) question in \(place), \(how) window: once, with both buttons (yes \(yes), no \(no), its words with the money \(asks))")
                await s.end()
            }
        }
    }
    let s = await Scene()
    s.store.newChat(); s.model.isOpen = false; s.model.showSettings = false
    s.model.open()
    let seen = await s.words(SizeRules.normalWindow, "opened-from-the-pill")
    check(count("Yes, do it", in: seen) == 1, "opening from the pill with an empty chat picked shows it")
    await s.end()
}

/// The rule alone.
@MainActor func rule() {
    let t = ContinuousClock.now
    func at(_ s: Double) -> ContinuousClock.Instant { t + .seconds(s) }
    func yes(_ way: PayingYes.Way, now: Double = 10, shown: Double? = nil, read: Double? = nil, only: Bool = false) -> Bool {
        PayingYes.counts(way, now: at(now), shown: shown.map(at), read: read.map(at), onlyClick: only)
    }
    for (name, ok) in [
        ("a click counts", yes(.click)), ("typed, not shown", !yes(.typed)), ("typed, only read aloud", !yes(.typed, read: 1)), ("typed, shown", yes(.typed, shown: 1)),
        ("typed, shown a blink ago", !yes(.typed, shown: 9.7)), ("typed, half of it before it was shown", !yes(.typed, shown: 8.7)), ("typed, shown for 1.6 s", yes(.typed, shown: 8.4)), ("spoken, neither shown nor read", !yes(.spoken(at(9)))),
        ("spoken, begun before it was shown", !yes(.spoken(at(4)), shown: 5)), ("spoken, begun as it appeared", !yes(.spoken(at(5.2)), shown: 5)), ("spoken, begun after it was shown", yes(.spoken(at(6)), shown: 5)),
        ("spoken, begun before the reading ended", !yes(.spoken(at(4.9)), read: 5)), ("spoken, begun after the reading", yes(.spoken(at(5.1)), read: 5)),
        ("spoken, start not known", !yes(.spoken(nil), shown: 1, read: 1)),
        ("one switch: only a click", yes(.click, only: true) && !yes(.typed, shown: 1, only: true) && !yes(.spoken(at(9)), shown: 1, read: 1, only: true)),
    ] { check(ok, "rule: " + name) }
}

/// Read to the end, or not. Nothing is played.
@MainActor func aloud() {
    let s = Speaker.shared; var heard = 0
    func again() { heard = 0; s.pretend("Buy it?", number: 5) { heard += 1 } }
    again(); s.silent(after: 5, whole: true); check(heard == 1, "read aloud to the end counts")
    s.silent(after: 6, whole: true); check(heard == 1, "and only once")
    again(); s.hush(); s.silent(after: 5, whole: true); check(heard == 0, "cut off halfway doesn't")
    again(); s.silent(after: 4, whole: true); check(heard == 0, "an older silence doesn't")
    again(); s.silent(after: 5, whole: false); check(heard == 0, "a line that couldn't be played whole doesn't")
    // The Mac's volume as the reading starts and as it ends.
    let loud = MacSound(device: 1, percent: 40, muted: false), muted = MacSound(device: 1, percent: 40, muted: true), zero = MacSound(device: 1, percent: 0, muted: false)
    func reads(_ start: MacSound?, _ end: MacSound?) -> Int {
        var ear = Mouth.Heard()
        ear.check(start); ear.check(end)
        again(); s.silent(after: 5, whole: ear.end()); return heard
    }
    check(reads(loud, loud) == 1, "sound on: read aloud counts")
    for (name, start, end) in [("muted", muted, muted), ("volume 0", zero, zero), ("muted at the start", muted, loud), ("muted at the end", loud, muted), ("turned to 0 on the way", loud, zero),
                               ("no volume known", MacSound(device: 1, percent: nil, muted: false), loud), ("mute not known", MacSound(device: 1, percent: 40, muted: nil), loud)] as [(String, MacSound, MacSound)] {
        check(reads(start, end) == 0, "\(name): not read aloud")
    }
    check(reads(nil, nil) == 0, "no loudspeaker known: not read aloud")
}

/// The real assistant with the real page, and no window.
@MainActor func answers() async {
    /// What a try led to: bought, said no, or still waiting without a new request.
    func result(_ s: Scene) async -> String {
        await pause(0.3)
        if s.hands.pressed > 0 { return "bought" }
        if s.assistant.confirm == nil { return OneStep.got.count > 1 ? "new request" : "no" }
        return OneStep.got.count > 1 ? "new request" : s.assistant.stillWaits ? "still waits" : "waits"
    }
    func typed(_ name: String, _ word: String, want: String, question: String = paying, _ before: @MainActor (Scene) async -> Void) async {
        let s = await Scene(question)
        await before(s)
        s.assistant.send(word)
        let got = await result(s)
        check(got == want, "\(name): \(got)")
        if want == "still waits" { check(s.model.isOpen, "\(name): the window opens") }
        await s.end()
    }
    func see(_ s: Scene) async { _ = await s.words(SizeRules.normalWindow, "answers"); await pause(1) }
    await typed("typed ok, question shown in its chat", "ok", want: "bought") { await see($0) }
    await typed("typed ok, shown in a new empty chat", "ok", want: "bought") { $0.store.newChat(); await see($0) }
    await typed("typed yes, shown in another chat", "yes", want: "bought") { s in s.store.selectedID = s.store.chats.first { $0.title == "Another chat" }!.id; await see(s) }
    await typed("typed ok, window small", "ok", want: "still waits") { _ in await pause(0.8) }
    await typed("typed ok, window closed again", "ok", want: "still waits") { await see($0); $0.model.close(); $0.assistant.shows(nil) }
    await typed("typed ok, 0.1 s after the question came", "ok", want: "still waits") { $0.assistant.shows($0.assistant.confirm?.id); await pause(0.1) }
    await typed("typed ok, 1 s after the question came", "ok", want: "still waits") { $0.assistant.shows($0.assistant.confirm?.id); await pause(1) }
    await typed("typed ok, screen locked", "ok", want: "still waits") { await see($0); ScreenSight.shared.take("locked", lit: false); await pause(0.3) }
    ScreenSight.shared.take("locked", lit: true)
    await typed("typed ok, just after unlocking", "ok", want: "still waits") { await see($0); ScreenSight.shared.take("locked", lit: false); await pause(0.3); ScreenSight.shared.take("locked", lit: true); await pause(0.4) }
    await typed("typed ok, a while after unlocking", "ok", want: "bought") { await see($0); ScreenSight.shared.take("locked", lit: false); await pause(0.3); ScreenSight.shared.take("locked", lit: true); await pause(2) }
    ScreenSight.shared.take("asleep", lit: false); ScreenSight.shared.take("locked", lit: false); ScreenSight.shared.take("asleep", lit: true)
    check(!ScreenSight.shared.lit, "awake again but still locked is dark"); ScreenSight.shared.take("locked", lit: true); check(ScreenSight.shared.lit, "unlocked is lit")
    check(ScreenSight.isLocked(["CGSSessionScreenIsLocked": true]) && !ScreenSight.isLocked(["kCGSSessionOnConsoleKey": true]) && !ScreenSight.isLocked(nil), "a screen that is locked already as Bubble starts")
    await typed("typed ok, screen saver", "ok", want: "still waits") { await see($0); ScreenSight.shared.take("saver", lit: false); await pause(0.3) }
    ScreenSight.shared.take("saver", lit: true)
    // The real way, inside this program only. The other two would tell every app, so they aren't sent here.
    for (name, lit) in [(NSWorkspace.screensDidSleepNotification, false), (NSWorkspace.screensDidWakeNotification, true)] {
        NSWorkspace.shared.notificationCenter.post(name: name, object: nil); await pause(0.2)
        check(ScreenSight.shared.lit == lit, "display \(lit ? "awake" : "asleep") is \(lit ? "lit" : "dark")")
    }
    // Talk mode, muted, window small: the reading ends, but nobody heard it.
    for (name, sound, want) in [("muted", MacSound(device: 1, percent: 40, muted: true), "still waits"), ("sound on", MacSound(device: 1, percent: 40, muted: false), "bought")] {
        await typed("spoken ok after a reading, \(name)", "", want: want) { s in
            let id = s.assistant.confirm!.id; var ear = Mouth.Heard()
            Speaker.shared.pretend("Buy it?", number: 5) { s.assistant.wasRead(id) }
            ear.check(sound); ear.check(sound); Speaker.shared.silent(after: 5, whole: ear.end())
            await pause(0.8); s.assistant.send("ok", .spoken(.now))
        }
    }
    await typed("typed sure, which is no clear yes", "sure", want: "still waits") { await see($0) }
    await typed("spoken yes, start not known", "", want: "still waits") { await see($0); $0.assistant.send("yes", .spoken(nil)); $0.model.isOpen = true; check($0.assistant.stillWaits && $0.hands.pressed == 0, "spoken yes, start not known: still waits") }
    for (place, go) in [("its chat", { _ in }), ("a new empty chat", { $0.store.newChat() }), ("another chat", { s in s.store.selectedID = s.store.chats.first { $0.title == "Another chat" }!.id }),
                        ("Settings", { $0.model.showSettings = true })] as [(String, @MainActor (Scene) -> Void)] {
        await typed("typed no from \(place), window small", "no", want: "no") { go($0) }
        await typed("spoken no from \(place)", "", want: "no") { go($0); $0.assistant.send("no", .spoken(nil)) }
    }
    await typed("another question, typed yes, window small, as before", "yes", want: "bought", question: "Send this message?") { _ in await pause(0.8) }
    let other: @MainActor (Scene) -> Void = { s in s.store.selectedID = s.store.chats.first { $0.title == "Another chat" }!.id }
    await typed("another question, typed yes in another chat that shows it", "yes", want: "bought", question: "Send this message?") { other($0); await see($0) }
    await typed("another question, typed yes in an empty chat that shows it", "yes", want: "bought", question: "Send this message?") { $0.store.newChat(); await see($0) }
    await typed("another question, yes in another chat while it can't be seen, as before a new request", "yes", want: "new request", question: "Send this message?") { other($0); await pause(0.8) }
    await typed("another question, yes too soon, as before a new request", "yes", want: "new request", question: "Send this message?") { _ in }

    // A second question right after the first.
    let s = await Scene(steps: 2)
    await see(s)
    let first = s.assistant.confirm?.id, before = ContinuousClock.now
    s.assistant.send("ok"); await s.until { s.assistant.confirm != nil && s.assistant.confirm?.id != first }
    check(s.hands.pressed == 1 && s.assistant.confirm != nil, "the first yes buys one thing")
    s.assistant.shows(s.assistant.confirm?.id)
    s.assistant.send("ok", .spoken(before)); await pause(0.2)
    check(s.hands.pressed == 1 && s.assistant.confirm != nil, "a yes from before the second question doesn't answer it")
    await pause(0.7)
    s.assistant.send("ok", .spoken(before)); await pause(0.2)
    check(s.hands.pressed == 1 && s.assistant.confirm != nil, "not later either")
    s.assistant.send("ok", .spoken(.now)); await pause(0.3)
    check(s.hands.pressed == 2, "a new yes does")
    await s.end()

    let w = await Scene()
    w.assistant.send("ok"); await pause(0.2)
    _ = await w.words(SizeRules.smallestWindow, "still-waiting")
    check(w.either.contains("still waiting"), "it says that it still waits")
    await w.end()
}

@MainActor func all() async {
    Speaker.shared.on = false
    Voice.shared.wakeWord = false
    UserDefaults.standard.set(true, forKey: "askedPermissions")
    await shown()
    rule()
    aloud()
    await answers()
    print(failures == 0 ? "QUESTION: all fine" : "QUESTION: \(failures) FAILED")
    exit(failures == 0 ? 0 : 1)
}
MainActor.assumeIsolated { _ = NSApplication.shared.setActivationPolicy(.prohibited) }
// macOS's own text reader can get stuck. Then the test ends and says so.
DispatchQueue.global().asyncAfter(deadline: .now() + 300) { print("QUESTION: FAILED, not done after 5 minutes"); exit(1) }
Task { @MainActor in await all() }
RunLoop.main.run()
