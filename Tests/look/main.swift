import AppKit
import SwiftUI

// Draws Bubble's screens with made-up chats into pictures, without showing a window, and checks what can be measured.
//   CFFIXED_USER_HOME=<work>/home <work>/pkg/.build/debug/Bubble <folder for the pictures> [name of one scene]

/// An AI that does nothing.
final class NoWork: Brain, @unchecked Sendable {
    func warmUp() async throws {}
    func begin(chat: UUID, history: [(fromUser: Bool, text: String)], instructions: String, tools: [ToolSpec]) async throws {}
    func send(_ input: BrainInput) -> AsyncThrowingStream<BrainEvent, Error> { AsyncThrowingStream { _ in } }
    func interrupt() async {}
    func shutDown() async {}
}
@MainActor final class NoHands: Hands {
    var tools: [ToolSpec] { [] }
    func screenText(changesOnly: Bool) async -> String? { nil }
    func risk(of call: ToolCall) -> Risk { .safe }
    func describe(_ call: ToolCall) -> String { "" }
    func run(_ call: ToolCall) async -> ToolResult { ToolResult(id: call.id, text: "") }
    func stopEverything() {}
}

@MainActor enum Shot {
    static var folder = "", only: String?, failures = 0

    static func wait(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
    static func check(_ ok: Bool, _ what: String) { print(ok ? "PASS" : "FAIL", what); if !ok { failures += 1 } }

    static func take(_ name: String, _ size: CGSize, settle: Double = 0.5, _ view: @autoclosure () -> some View) {
        if let only, !name.contains(only) { return }
        for dark in [true, false] {
            let began = Date()
            let host = NSHostingView(rootView: AnyView(view().frame(width: size.width, height: size.height)))
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            let first = Date().timeIntervalSince(began)
            wait(settle)
            let picture = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: picture)
            try! picture.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(folder)/\(name)-\(dark ? "dark" : "light").png"))
            if dark { check(first < 1.5, "\(name) is laid out in \(Int(first * 1000)) ms") }
            window.contentView = nil
        }
    }

    static func main(_ store: ChatStore, _ size: CGSize = SizeRules.normalWindow, settings: SettingsPage? = nil, on: Bool = true, extra: (BubbleModel) -> Void = { _ in }) -> some View {
        let model = BubbleModel(), assistant = Assistant(model: model, store: store, hands: NoHands(), makeBrain: { on ? NoWork() : nil })
        model.isOpen = true
        if let settings { model.showSettings = true; SettingsPage.current = settings }
        extra(model)
        assistant.start(); wait(0.15)
        return MainWindow(model: model, store: store, assistant: assistant)
    }

    /// A store with these chats only. The newest comes last.
    static func store(_ chats: [Chat], picked: Int = 0) -> ChatStore {
        let folder = URL.applicationSupportDirectory.appending(path: "Bubble")
        precondition(!folder.path.hasPrefix("/Users/\(NSUserName())/Library"), "Never with the real chats")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try! JSONEncoder().encode(chats).write(to: folder.appending(path: "chats.json"))
        let s = ChatStore()
        if chats.indices.contains(picked) { s.selectedID = chats[picked].id }
        return s
    }
}

@MainActor let long = Array(repeating: "This is a rather long answer that goes on and on, with many words in it, to see what the window does.", count: 400).joined(separator: " ")
let now = Date()
func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
let normal = Chat(title: "Sort the holiday photos", messages: [
    Message(fromUser: true, text: "Put the holiday photos into folders by month", sent: ago(9)),
    Message(fromUser: false, text: "Done. **48 photos** are now in three folders:\n\n- June: 12\n- July: 30\n- August: 6\n\nNothing was deleted. Say “undo” to put them back.",
            steps: [Step(id: "1", text: "Looking in Pictures", state: .done), Step(id: "2", text: "Making 3 folders", state: .done),
                    Step(id: "3", text: "Moving 48 photos", state: .done)], sent: ago(9), seconds: 6.4),
    Message(fromUser: true, text: "And how do I list them in Terminal?", sent: ago(2)),
    Message(fromUser: false, text: "Like this:\n\n```bash\nls -la ~/Pictures/Holiday\n```\n\n> It only looks and changes nothing.\n\n| Month | Photos |\n|---|---|\n| June | 12 |\n| July | 30 |", sent: ago(2), seconds: 2.1),
], updated: ago(2))
let working = Chat(title: "Find a train", messages: [
    Message(fromUser: true, text: "Find me a train to Hamburg tomorrow morning", sent: ago(1)),
    Message(fromUser: false, text: "", steps: [Step(id: "1", text: "Opening Safari", state: .done), Step(id: "2", text: "Typing “Hamburg”", state: .failed),
                                              Step(id: "3", text: "Clicking “Search”", state: .running)], sent: ago(1)),
], updated: ago(1))
let nasty = Chat(title: String(repeating: "Averylongtitlewithoutspaces", count: 12), messages: [
    Message(fromUser: true, text: String(repeating: "wordwithoutanyspace", count: 60), sent: ago(3000)),
    Message(fromUser: false, text: "https://example.com/" + String(repeating: "path/", count: 120) + "\n\n" + String(repeating: "👩‍👩‍👧‍👦", count: 80) + "\n\nمرحبا بالعالم שלום\n\n```\n" + String(repeating: "x = 1; ", count: 200) + "\n```", sent: ago(3000), seconds: 4000),
], updated: ago(3000))
let others = ["Weather this week", "Reply to the landlord", "New chat about shoes", "Budget table", "Reminder for the dentist"].enumerated().map {
    Chat(title: $1, messages: [Message(fromUser: true, text: $1, sent: ago(Double($0) * 900 + 30))], updated: ago(Double($0) * 900 + 30), pinned: $0 == 3)
}

MainActor.assumeIsolated {
    _ = NSApplication.shared
    Shot.folder = CommandLine.arguments[1]
    Shot.only = CommandLine.arguments.dropFirst(2).first
    UserDefaults.standard.set(true, forKey: "askedPermissions")
    Voice.shared.wakeWord = false   // No microphone here.
    if Shot.only == "break" { Break.all(); print(Shot.failures == 0 ? "ALL GOOD" : "\(Shot.failures) FAILED"); exit(Shot.failures == 0 ? 0 : 1) }
    let usual = SizeRules.normalWindow
    Shot.take("chat", usual, Shot.main(Shot.store([normal, working] + others)))
    Shot.take("working", usual, Shot.main(Shot.store([working, normal] + others)))
    Shot.take("empty", usual, settle: 1.2, Shot.main(Shot.store([])))
    Shot.take("not-connected", usual, settle: 1.2, Shot.main(Shot.store([]), on: false))
    Shot.take("not-connected-chat", usual, Shot.main(Shot.store([normal] + others), on: false))
    Shot.take("nasty", usual, Shot.main(Shot.store([nasty] + others)))
    Shot.take("small", SizeRules.smallestWindow, Shot.main(Shot.store([normal, nasty] + others)))
    Shot.take("small-empty", SizeRules.smallestWindow, settle: 1.2, Shot.main(Shot.store([])))
    Shot.take("huge", CGSize(width: 2400, height: 1400), Shot.main(Shot.store([normal, working] + others)))
    Shot.take("very-long", usual, Shot.main(Shot.store([Chat(title: "Long", messages: [Message(fromUser: true, text: long, sent: now), Message(fromUser: false, text: long, sent: now)])])))
    let many = (0..<2000).map { Chat(title: "Chat number \($0)", messages: [Message(fromUser: true, text: "Hello \($0)", sent: ago(Double($0) * 60))], updated: ago(Double($0) * 60)) }
    Shot.take("many-chats", usual, Shot.main(Shot.store(many)))
    let talked = Chat(title: "A thousand messages", messages: (0..<1000).map { Message(fromUser: $0 % 2 == 0, text: "Message \($0) with a few words in it.", sent: ago(1000 - Double($0))) })
    Shot.take("many-messages", usual, Shot.main(Shot.store([talked])))
    for page in SettingsPage.allCases { Shot.take("settings-" + page.name.split(separator: " ")[0].lowercased(), usual, Shot.main(Shot.store([normal] + others), settings: page)) }
    Shot.take("settings-small", SizeRules.smallestWindow, Shot.main(Shot.store([normal]), settings: .voice))
    let ask = ConfirmRequest(id: "a", title: "Send this message?", detail: "To: anna@example.com\n\nHi Anna, see you at eight."), control = ConfirmRequest(id: "b", title: "May Bubble use your Mac?", detail: "It clicks and types for you.", forControl: true)
    Shot.take("questions", CGSize(width: 620, height: 620), settle: 1.2, VStack(alignment: .leading, spacing: 16) {
        ConfirmCard(request: ask) { _ in }; ConfirmCard(request: control) { _ in }
    }.padding(24).background(Theme.paper).foregroundStyle(Theme.ink))
    for (name, draft) in [("draft-long", long), ("draft-lines", (0..<300).map { "Line \($0)" }.joined(separator: "\n"))] {
        Shot.take(name, usual, { let st = Shot.store([normal] + others); Drafts.shared.text[st.selectedID!] = draft; return Shot.main(st) }())
    }
    let rows = "| a | b | c |\n|---|---|---|\n" + (0..<400).map { "| \($0) | some words | and a few more words here |" }.joined(separator: "\n")
    Shot.take("big-table", usual, Shot.main(Shot.store([Chat(title: "Big", messages: [Message(fromUser: false, text: rows, sent: now)])])))
    for (name, listening, status, answer) in [("pill-listening", true, Status.ready, nil), ("pill-working", true, .working, nil), ("pill-answer", false, .ready, "The 48 photos are in three folders: June, July and August. Nothing was deleted, and you can say undo to put them back.")] as [(String, Bool, Status, String?)] {
        Shot.take(name, CGSize(width: 520, height: 260), {
            let m = BubbleModel(), st = Shot.store([normal]); m.screenSize = CGSize(width: 520, height: 260); m.anchor = CGPoint(x: 260, y: 70)
            m.listening = listening; m.status = status; m.answer = answer
            let a = Assistant(model: m, store: st, hands: NoHands(), makeBrain: { NoWork() })
            return OverlayView(model: m, store: st, assistant: a, talk: TalkMode(model: m, store: st, assistant: a, reflex: Reflex(hands: NoHands(), apps: [], front: { nil })), onDrag: { _ in })
                .background(LinearGradient(colors: [.gray, .teal], startPoint: .top, endPoint: .bottom))
        }())
    }
    let wide = "Compared:\n| Name | Price | Weight | Colour | Notes |\n|:--|--:|--|--|--|\n| `a|b` | **12 €** | 1 kg | [red](https://example.com) | A longer note that has to wrap over a few lines to fit |\n| Two \\| three | 9 € |\nThat was all.\n\n| What | Why |\n|---|---|\n| Short | This one has a long reason that needs more than a single line in this window, so it has to wrap |\n| Next | Below |\n\n| not a table\n\n1. One\n2. Two"
    Shot.take("tables", usual, Shot.main(Shot.store([Chat(title: "Tables", messages: [Message(fromUser: false, text: wide, sent: now, seconds: 1)])])))
    Shot.check(AnswerText.plain("Now in folders:\n\n- June: 12\n- July: 30\n\nNothing was deleted.") == "Now in folders: June: 12 · July: 30. Nothing was deleted.", "a list reads well in the answer box")
    Shot.check(AnswerText.plain("| Month | Photos |\n|---|---|\n| June | 12 |") == "Month, Photos · June, 12", "a table reads well in the answer box: " + AnswerText.plain("| Month | Photos |\n|---|---|\n| June | 12 |"))
    for (md, want) in [("[a](http://b.c/d_(e))", "a"), ("\\*not bold\\*", "*not bold*"), ("- [ ] todo\n- [x] done", "todo · done"), ("- one\n- two\n\nDone.", "one · two. Done."), ("Is **2 * 3** six?", "Is 2 * 3 six?")] {
        Shot.check(AnswerText.plain(md) == want, "\(want.debugDescription) in the answer box: \(AnswerText.plain(md))")
    }
    print(Shot.failures == 0 ? "ALL GOOD" : "\(Shot.failures) FAILED")
    exit(Shot.failures == 0 ? 0 : 1)
}
