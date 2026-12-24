import AppKit

/// Random orders, stops, corrections, chat switches and a brain that crashes, freezes and loses the line. Whatever happens,
/// Bubble must end up ready again, answer or explain every last request, and leave no process behind.
@MainActor enum Chaos {
    static func run(seconds: Double) async -> Bool {
        let place = URL(filePath: NSTemporaryDirectory()).appending(path: "bubble-chaos-\(getpid())")
        try? FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        var env = ProcessInfo.processInfo.environment
        env["FAKE"] = "chaos"; env["FAKE_DIR"] = place.path
        Control.shared.always = true
        let mac = FakeMac(), store = ChatStore(); mac.delay = 0.03; store.newChat()
        let a = Assistant(model: BubbleModel(), store: store, hands: mac, makeBrain: {
            ClaudeCLI(path: env["FAKE_CLAUDE"]!, model: "m", environment: env, patience: .init(first: 0.8, again: 1.2, long: 5, afterWake: 0.3))
        })
        a.limits.offline = 3; a.limits.windDown = 0.5
        a.start()
        var did: [String: Int] = [:], problems: [String] = [], n = 0
        let end = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < end {
            for _ in 0..<Int.random(in: 1...8) {
                n += 1
                let what = Int.random(in: 0...9)
                did["\(what)", default: 0] += 1
                switch what {
                case 0...3: a.send("please do thing number \(n)")
                case 4: a.stop()
                case 5: if let last = store.selected?.messages.last(where: \.fromUser) { _ = a.goOn(["and also this \(n)", "i meant that \(n)"].randomElement()!, after: last.id) }
                case 6: store.newChat()
                case 7: if let other = store.chats.randomElement() { store.selectedID = other.id }
                case 8: NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
                default: a.reconnect()
                }
                try? await Task.sleep(for: .milliseconds(Int.random(in: 0...120)))
            }
            // A calm request must always come to an end, with an answer or a reason.
            if a.busy { a.stop() }
            store.newChat(); a.send("calm request \(n)")
            let from = ContinuousClock.now
            while a.busy, ContinuousClock.now - from < .seconds(9) { try? await Task.sleep(for: .milliseconds(10)) }
            did["calm", default: 0] += 1
            if a.busy { problems.append("stuck after action \(n)"); a.stop() }
            else if (store.selected?.messages.last { !$0.fromUser }?.text ?? "").isEmpty, a.error == nil { problems.append("no answer and no reason after action \(n)") }
        }
        a.stop(); await a.shutDown(); try? await Task.sleep(for: .seconds(1.5))
        let p = Process(), out = Pipe(); p.executableURL = URL(filePath: "/bin/ps"); p.arguments = ["-axo", "ppid,command"]; p.standardOutput = out
        try? p.run(); let list = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let left = list.split(separator: "\n").filter { $0.trimmingCharacters(in: .whitespaces).hasPrefix("\(getpid()) ") && $0.contains("fake-claude") }.count
        if left > 0 { problems.append("\(left) processes left behind") }
        try? FileManager.default.removeItem(at: place)
        print("CHAOS: \(n) random actions, \(did["calm"] ?? 0) calm requests, problems: \(problems.isEmpty ? "none" : problems.joined(separator: "; "))")
        return problems.isEmpty
    }
}
