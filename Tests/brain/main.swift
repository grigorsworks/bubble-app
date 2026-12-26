import AppKit

/// Counts what goes to the AI and comes back.
final class Counting: Brain, @unchecked Sendable {
    let brain: Brain; var trips = 0, cutAt = 0, rounds: [String] = []
    init(_ b: Brain) { brain = b }
    func warmUp() async throws { try await brain.warmUp() }
    func begin(chat: UUID, history: [(fromUser: Bool, text: String)], instructions: String, tools: [ToolSpec]) async throws { try await brain.begin(chat: chat, history: history, instructions: instructions, tools: tools) }
    func send(_ input: BrainInput) -> AsyncThrowingStream<BrainEvent, Error> { trips += 1
        if trips == cutAt { cutAt = 0; let b = brain; Task { await b.shutDown() }; return AsyncThrowingStream { $0.finish(throwing: BrainError("Bubble can’t reach Claude. Check your internet connection and try again.")) } }
        // Every round as one line, with what the AI wanted in it.
        rounds.append(""); let at = rounds.count - 1, from = brain.send(input)
        return AsyncThrowingStream { out in
            let work = Task { @MainActor in
                do { for try await e in from { if case .tool(let call) = e { rounds[at] += call.name + "," }; out.yield(e) }; out.finish() } catch { out.finish(throwing: error) }
            }
            out.onTermination = { _ in work.cancel() }
        }
    }
    var closesEarly: Bool { brain.closesEarly }
    func close(_ results: [ToolResult], said: String) async { await brain.close(results, said: said) }
    func interrupt() async { await brain.interrupt() }
    func shutDown() async { await brain.shutDown() }
}

@MainActor func bench(_ wanted: [Request], model: String?, out: FileHandle) async {
    Control.shared.always = true
    for r in wanted {
        Allowed.all = false
        let mac = FakeMac(), store = ChatStore(), path = CloudAgent.claude.path ?? "/Users/\(NSUserName())/.local/bin/claude"
        store.newChat()
        r.setUp(mac)
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("CLAUDE") }
        env["CFFIXED_USER_HOME"] = nil
        var shared: Counting?
        // The questions are part of the test, but the pretend user always says yes.
        let a = Assistant(model: BubbleModel(), store: store, hands: mac, makeBrain: {
            let new = Counting(ClaudeCLI(path: path, model: model, environment: env))
            new.trips = shared?.trips ?? 0; if shared == nil { new.cutAt = r.cutAt }; shared = new; return new
        })
        a.start()
        try? await Task.sleep(for: .seconds(1.2))
        var questions = 0
        for say in r.says {
            var text = say
            if say.hasPrefix("@"), let gap = say.firstIndex(of: " ") { text = String(say[say.index(after: gap)...]); try? await Task.sleep(for: .seconds(Double(say.dropFirst().prefix { $0 != " " }) ?? 1)) }
            else { while a.busy { try? await Task.sleep(for: .milliseconds(20)) } }
            a.send(text)
            if say == r.says.last || !r.says[r.says.firstIndex(of: say)! + 1].hasPrefix("@") {
                let end = ContinuousClock.now + .seconds(75)
                while a.busy, ContinuousClock.now < end { if a.confirm != nil { questions += 1; try? await Task.sleep(for: .milliseconds(700)); a.answer(true) }; try? await Task.sleep(for: .milliseconds(20)) }
            }
        }
        if a.busy { a.stop() }
        let answer = store.selected?.messages.last { !$0.fromUser }?.text ?? ""
        let wrong = a.error.map { "error: " + $0 } ?? r.check(mac, answer), t = a.lastTimings
        let row: [String: Any] = ["id": r.id, "kind": r.kind, "ok": wrong == nil, "why": wrong ?? "", "answer": answer, "trips": shared?.trips ?? 0, "calls": mac.log, "rounds": shared?.rounds ?? [], "questions": questions,
                                  "first": t.first.flatMap { [$0.firstAction, $0.firstWord].compactMap { $0 }.min() } ?? -1, "total": t.compactMap(\.total).reduce(0, +), "words": answer.split(separator: " ").count]
        out.write(try! JSONSerialization.data(withJSONObject: row) + Data("\n".utf8))
        await a.shutDown()
    }
}

let args = CommandLine.arguments
Task { @MainActor in
    let part = Int(args.dropFirst(2).first ?? "0") ?? 0, parts = Int(args.dropFirst(3).first ?? "1") ?? 1
    if args.dropFirst().first == "faults" { exit(await Faults.run(part, parts) ? 0 : 1) }
    if args.dropFirst().first == "rules" { let a = await Rules.run(), b = Quick.run(); exit(a && b ? 0 : 1) }
    if args.dropFirst().first == "signin" { exit(await SignInTests.run() ? 0 : 1) }
    if args.dropFirst().first == "chaos" { exit(await Chaos.run(seconds: 35) ? 0 : 1) }
    let only = Set(ProcessInfo.processInfo.environment["ONLY"]?.split(separator: ",").map(String.init) ?? [])
    let list = (["hard": Request.hard, "tricks": Request.tricks][args.dropFirst().first ?? ""] ?? Request.all).enumerated().filter { $0.offset % parts == part && (only.isEmpty || only.contains($0.element.id)) }.map(\.element)
    await bench(list, model: ProcessInfo.processInfo.environment["MODEL"] ?? "claude-sonnet-5-5", out: .standardOutput)
    exit(0)
}
RunLoop.main.run()
