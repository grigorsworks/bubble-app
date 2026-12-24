import AppKit

/// Signing in with a made-up company app. No real app, account or browser is touched.
@MainActor enum SignInTests {
    static func run() async -> Bool {
        let place = NSTemporaryDirectory() + "bubble-signin-\(getpid())"
        try? FileManager.default.createDirectory(atPath: place, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: place) }
        var bad = 0, n = 0
        func say(_ what: String, _ ok: Bool, _ got: Any) { n += 1; if !ok { bad += 1; print("BAD", what, "->", got) } }
        /// `status` and `login` are shell lines; $D is a folder of its own.
        func make(_ name: String, status: String, login: String, logout: String = "rm -f $D/in", limit: Double = 5, id: String = "madeup") -> (CloudAccount, String) {
            let d = "\(place)/\(name)"; try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
            let tool = d + "/tool"
            try? "#!/bin/bash\nD='\(d)'\necho $$ >> $D/pids\ncase \"$1\" in\nstatus) \(status);;\nlogin) \(login);;\nlogout) \(logout);;\nesac\n".write(toFile: tool, atomically: true, encoding: .utf8)
            chmod(tool, 0o755)
            let agent = CloudAgent(id: id, name: "Made up", app: "Made up", command: "bubble-no-such-app", login: ["login"], logout: ["logout"])
            return (CloudAccount(agent, limit: limit, setUpLimit: 3, poll: 0.3, home: d, folder: d + "/own", find: { FileManager.default.fileExists(atPath: tool) ? tool : nil }, tool: { _ in nil }), d)
        }
        func until(_ s: Double = 6, _ ok: () -> Bool) async -> Bool { let end = ContinuousClock.now + .seconds(s); while !ok() { if ContinuousClock.now > end { return false }; try? await Task.sleep(for: .milliseconds(20)) }; return true }
        func left(_ d: String) -> Int { ((try? String(contentsOfFile: d + "/pids", encoding: .utf8)) ?? "").split(separator: "\n").compactMap { Int32($0) }.filter { kill($0, 0) == 0 }.count }
        let known = "[ -f $D/in ] && echo Logged in as kim || echo Not currently logged in"
        let d = UserDefaults.standard

        // All goes well
        var (a, f) = make("good", status: known, login: "echo Open https://login.example/auth?x=ABCD-1234 now; echo code WXYZ-9876; sleep 1; touch $D/in")
        a.refresh(); say("signed out first", await until { a.state == .signedOut }, a.state)
        a.signIn(); a.signIn()
        say("shows page and code", await until { a.page != nil && a.code == "WXYZ-9876" }, (a.page as Any, a.code as Any))
        say("signs in", await until { a.state == .signedIn }, a.state); say("uses it", d.string(forKey: "cliTool") == "madeup", ""); say("forgets the code", a.code == nil && a.page == nil, "")
        a.askSignOut(); a.keepSignedIn(); say("keeps", a.state == .signedIn, a.state)
        a.signOut(); say("signs out", await until { a.state == .signedOut }, (a.state, a.note as Any)); say("nothing left running", await until { left(f) == 0 }, left(f))
        // Asks for a code, twice
        (a, f) = make("code", status: known, login: "for i in 1 2; do echo 'Paste the code here:'; read c; [ \"$c\" = right ] && touch $D/in && exit; echo Wrong code; done")
        a.signIn(); say("wants a code", await until { a.wantsCode }, ""); a.send(code: "  wrong\n"); say("wants it again after a wrong one", await until(3) { a.wantsCode }, a.state)
        a.send(code: "ri\nght "); say("in with the right one", await until { a.state == .signedIn }, (a.state, a.note as Any))
        // Stays open after the browser step
        (a, f) = make("stays", status: known, login: "sleep 0.5; touch $D/in; sleep 60")
        a.signIn(); say("in although the app stays open", await until { a.state == .signedIn }, a.state); say("and it is stopped", await until { left(f) == 0 }, left(f))
        // Cancel, crash, silence, floods
        (a, f) = make("cancel", status: known, login: "trap '' TERM; echo hello; while :; do sleep 0.2; done")
        a.signIn(); try? await Task.sleep(for: .seconds(0.6)); a.cancel(); say("cancelled", a.state == .signedOut, a.state); say("a stubborn app is stopped", await until { left(f) == 0 }, left(f))
        a.signIn(); try? await Task.sleep(for: .seconds(0.4)); a.cancel(); a.signIn(); a.cancel(); say("on and off", await until { a.state == .signedOut && left(f) == 0 }, a.state)
        (a, f) = make("crash", status: known, login: "exit 3"); a.signIn(); say("a crash is told", await until { a.state == .signedOut && a.note != nil }, a.state)
        (a, f) = make("long", status: known, login: "sleep 60", limit: 1); a.signIn(); say("gives up in the end", await until { a.state == .signedOut && a.note != nil }, a.state)
        (a, f) = make("flood", status: known, login: "head -c 3000000 /dev/zero | tr '\\0' x; echo; echo Code: ABCD-1234; sleep 0.5; touch $D/in"); a.signIn(); say("a flood of words", await until(9) { a.state == .signedIn }, a.state)
        (a, f) = make("wordy", status: "head -c 300000 /dev/zero | tr '\\0' x; echo; echo Logged in", login: "true"); a.refresh(); say("a long status doesn't hang", await until(4) { a.state == .signedIn }, a.state)
        (a, f) = make("dumb", status: "echo hmm", login: "true"); a.refresh(); say("an unclear status is unknown", await until { a.state == .unknown }, a.state)
        (a, f) = make("away", status: known, login: "true"); try? FileManager.default.removeItem(atPath: f + "/tool"); a.refresh(); say("app gone", a.state == .missing, a.state); a.signIn(); say("and says so", a.state == .missing && a.note != nil, a.state)
        (a, f) = make("logout", status: known, login: "touch $D/in", logout: "exit 1"); a.signIn(); _ = await until { a.state == .signedIn }; a.signOut(); say("a failed sign-out is told", await until { a.state == .signedIn && a.note != nil }, (a.state, a.note as Any))
        // A web address of someone else isn't a sign-in page
        (a, f) = make("news", status: known, login: "echo Read https://example.org/news today; sleep 0.6; touch $D/in"); a.signIn(); try? await Task.sleep(for: .seconds(0.5)); say("no page from news", a.page == nil, a.page as Any); _ = await until { a.state == .signedIn }
        print(bad == 0 ? "SIGN-IN: all \(n) fine" : "SIGN-IN: \(bad) of \(n) wrong"); return bad == 0
    }
}
