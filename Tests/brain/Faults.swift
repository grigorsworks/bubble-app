import AppKit

/// Everything that can go wrong with the line to Claude. Uses a stand-in for the `claude` command, so it costs nothing.
@MainActor enum Faults {
    struct Case { var how: String, within: Double, want: String, starts: ClosedRange<Int>? = nil, extra: ((FakeMac, String) -> String?)? = nil, during: ((Assistant, ClaudeCLI?) async -> Void)? = nil }
    private static func once(_ m: FakeMac) -> String? { m.log.filter { $0.contains("volume") }.count == 1 ? nil : "the step was done \(m.log.count) times" }
    static let all: [Case] = [
        Case(how: "fine", within: 1, want: "^Hello there", starts: 1...1),
        Case(how: "dies-once", within: 2, want: "^Hello there"),
        Case(how: "dies-at-start", within: 4, want: "keeps stopping"),
        Case(how: "old-version", within: 3, want: "claude update"),
        Case(how: "deaf-at-start", within: 4, want: "^Hello there"),
        Case(how: "freeze-once", within: 4, want: "^Hello there", starts: 2...3),
        Case(how: "freeze-always", within: 12, want: "isn’t answering"),
        Case(how: "half-word", within: 4.5, want: "^Hello there"),
        Case(how: "dies-mid-word", within: 3, want: "^Hello there"),
        Case(how: "dies-after-step", within: 3, want: ".", extra: { m, _ in once(m) }),
        Case(how: "freezes-after-step", within: 4, want: ".", extra: { m, _ in once(m) }),
        Case(how: "net-after-step", within: 9, want: "^Hello there", extra: { m, _ in once(m) }),
        Case(how: "offline", within: 9, want: "can’t reach Claude"),
        Case(how: "signed-out", within: 1.5, want: "sign in", starts: 1...2),
        Case(how: "limit", within: 1.5, want: "usage limit.*resets", starts: 1...2),
        Case(how: "busy-once", within: 3, want: "^Hello there"),
        Case(how: "garbage", within: 3, want: "^Fine", starts: 1...1),
        Case(how: "too-long", within: 3, want: "^Hello there"),
        Case(how: "thinks-long", within: 5, want: "^Thought", starts: 1...1),
        Case(how: "tidies", within: 5, want: "^Tidied", starts: 1...1),
        // The Mac wakes up while an answer is still owed.
        Case(how: "freeze-once", within: 2.2, want: "^Hello there", during: { _, _ in try? await Task.sleep(for: .milliseconds(300)); NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil) }),
        // Stop, and at once something new, while the old process doesn't listen.
        Case(how: "wont-stop", within: 5, want: "^Hello there", during: { a, _ in try? await Task.sleep(for: .milliseconds(200)); a.stop(); a.send("what is the capital of Norway") }),
        // The closing words came along with the last step; then Claude goes on, says nothing more, or dies. The next request must work.
        Case(how: "closes", within: 1.5, want: "^Hello there", starts: 1...1, extra: { m, _ in once(m) }, during: next),
        Case(how: "closes-silent", within: 5, want: "^Hello there", extra: { m, _ in once(m) }, during: next),
        Case(how: "closes-dies", within: 3, want: "^Hello there", extra: { m, _ in once(m) }, during: next),
    ]
    private static func next(_ a: Assistant, _ b: ClaudeCLI?) async {
        let from = ContinuousClock.now
        while a.busy, ContinuousClock.now - from < .seconds(3) { try? await Task.sleep(for: .milliseconds(5)) }
        if ContinuousClock.now - from > .milliseconds(700) || a.error != nil { print("BAD the closing words came late or not at all", a.error ?? "") }
        a.send("what is the capital of Norway")
    }

    static func run(_ part: Int, _ parts: Int) async -> Bool {
        let script = ProcessInfo.processInfo.environment["FAKE_CLAUDE"]!, root = URL(filePath: NSTemporaryDirectory()).appending(path: "bubble-faults-\(getpid())")
        Control.shared.always = true
        var bad = 0
        for (i, c) in all.enumerated() where i % parts == part {
            let place = root.appending(path: UUID().uuidString)
            try? FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            var env = ProcessInfo.processInfo.environment
            env["FAKE"] = c.how; env["FAKE_DIR"] = place.path
            let mac = FakeMac(), store = ChatStore(); store.newChat(); mac.delay = 0.02
            var newest: ClaudeCLI?
            let a = Assistant(model: BubbleModel(), store: store, hands: mac, makeBrain: {
                let b = ClaudeCLI(path: script, model: "m", environment: env, patience: .init(first: 1.5, again: 3, long: 10, afterWake: 0.5)); newest = b; return b
            })
            a.limits.offline = 5
            a.start()
            try? await Task.sleep(for: .milliseconds(300))
            let from = ContinuousClock.now
            a.send("set the volume to twenty")
            await c.during?(a, newest)
            while a.busy, ContinuousClock.now - from < .seconds(20) { try? await Task.sleep(for: .milliseconds(10)) }
            let took = (ContinuousClock.now - from) / .seconds(1), said = a.error ?? store.selected?.messages.last { !$0.fromUser }?.text ?? ""
            let starts = (try? String(contentsOf: place.appending(path: "starts"), encoding: .utf8)).flatMap { Int($0) } ?? 0
            var why = took > c.within ? "took too long" : said.range(of: c.want, options: .regularExpression) == nil ? "wrong words" : c.extra?(mac, said)
            if why == nil, let s = c.starts, !s.contains(starts) { why = "\(starts) starts" }
            if why != nil { bad += 1 }
            print(why == nil ? "ok " : "BAD", c.how.padding(toLength: 20, withPad: " ", startingAt: 0), String(format: "%5.2f s", took), "starts \(starts)", said.prefix(90), why.map { "  <-- " + $0 } ?? "")
            a.stop(); await a.shutDown()
        }
        try? FileManager.default.removeItem(at: root)
        print(bad == 0 ? "PART \(part) FINE" : "\(bad) WRONG")
        return bad == 0
    }
}
