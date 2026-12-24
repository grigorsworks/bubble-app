import AppKit
import Observation

/// The sign-in of one company's own command-line app, started for the user. Bubble reads one thing from it, whether
/// someone is signed in, and while signing in a short code to type. Everything else the app prints is thrown away,
/// and nothing is ever typed into it.
@MainActor @Observable final class CloudAccount {
    enum State: Equatable { case missing, settingUp, checking, signedIn, signedOut, unknown, signingIn, asking, signingOut }

    /// Outlives Settings: the window folds away while the user is in the browser.
    static func of(_ agent: CloudAgent) -> CloudAccount {
        if let known = all[agent.id] { return known }
        let new = CloudAccount(agent)
        all[agent.id] = new
        return new
    }
    private static var all: [String: CloudAccount] = [:]

    let agent: CloudAgent
    private(set) var state = State.checking
    /// What went wrong last time, in plain words.
    private(set) var note: String?
    /// A code like ABCD-1234 to type on the sign-in page.
    private(set) var code: String?
    /// The sign-in page the app named, in case the browser didn't open by itself.
    private(set) var page: URL?
    /// The app is waiting for the code the sign-in page shows.
    private(set) var wantsCode = false

    @ObservationIgnored private let home: String
    @ObservationIgnored private let folder: String
    @ObservationIgnored private let find: () -> String?
    @ObservationIgnored private let tool: (String) -> String?
    @ObservationIgnored private let limit: TimeInterval
    @ObservationIgnored private let setUpLimit: TimeInterval
    /// How often it is asked, while the browser is open, whether the sign-in is done.
    @ObservationIgnored private let poll: TimeInterval
    /// The set-up, sign-in or sign-out that is under way, and the status check. Only these are ever stopped.
    @ObservationIgnored private var action: Process?
    @ObservationIgnored private var check: Process?
    @ObservationIgnored private var reader: SignInReader?

    /// `home` and `folder` are the user's folder and Bubble's own one; `tool` finds npm and node.
    init(_ agent: CloudAgent, limit: TimeInterval = 900, setUpLimit: TimeInterval = 600, poll: TimeInterval = 2.5,
         home: String = NSHomeDirectory(), folder: String = CloudAgent.home,
         find: (() -> String?)? = nil, tool: @escaping (String) -> String? = { CloudAgent.program($0) }) {
        self.agent = agent
        self.limit = limit
        self.setUpLimit = setUpLimit
        self.poll = poll
        self.home = home
        self.folder = folder
        self.find = find ?? { agent.path }
        self.tool = tool
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let running = self?.action { Self.stop(running) }
                if let running = self?.check { Self.stop(running) }
            }
        }
    }

    /// From npm, or with the company's own install script.
    var canSetUp: Bool { agent.package != nil ? tool("npm") != nil : agent.script != nil }
    var installCommand: String { agent.script ?? "npm install -g \(agent.package ?? agent.command)" }

    /// Something the user started has not finished yet, its last check included.
    private var busy: Bool { state == .settingUp || state == .signingIn || state == .signingOut }

    /// Asks again, unless something is under way.
    func refresh() {
        guard !busy, state != .asking else { return }
        guard find() != nil else {
            dropCheck()
            state = .missing
            return
        }
        if state == .unknown || state == .missing { state = .checking }
        status { [weak self] signedIn in
            // The answer may come after Sign out was pressed; it must not take that question away.
            guard let self, state != .asking else { return }
            if signedIn == true { note = nil }
            settle(signedIn)
        }
    }

    private func settle(_ signedIn: Bool?) {
        state = signedIn.map { $0 ? .signedIn : .signedOut } ?? .unknown
    }

    // MARK: Signing in

    /// The one press: fetch the app if it isn't here, then straight on to the sign-in in the browser.
    func signIn() {
        guard !busy, state != .asking else { return }
        note = nil
        clearSignIn()
        if find() != nil { return startSignIn() }
        guard canSetUp else {
            state = .missing
            note = "\(agent.app) needs Node.js. Install it from nodejs.org, then press Sign in again."
            return
        }
        fetch()
    }

    /// Downloads the company's app. Only ever from the user's press.
    private func fetch() {
        state = .settingUp
        guard let package = agent.package, let npm = tool("npm") else {
            let install = process("/bin/bash", ["-c", "set -o pipefail; " + (agent.script ?? "false")])
            return run(install, limit: setUpLimit) { [weak self] in self?.finishFetch() }
        }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let list = folder + "/package.json"
        if !FileManager.default.fileExists(atPath: list) {
            try? Data(#"{"name":"bubble-cli","private":true}"#.utf8).write(to: URL(fileURLWithPath: list))
        }
        let install = process(npm, ["install", "--no-audit", "--no-fund", "--prefix", folder, package + "@latest"], in: folder)
        run(install, limit: setUpLimit) { [weak self] in self?.finishPackage(package) }
    }

    /// Newer npm leaves out a package's own last step, which puts the real program in place.
    private func finishPackage(_ package: String) {
        let place = "\(folder)/node_modules/\(package)"
        guard find() == nil, let node = tool("node"),
              let script = ["install.cjs", "install.js"].map({ "\(place)/\($0)" })
                  .first(where: { FileManager.default.fileExists(atPath: $0) }) else { return finishFetch() }
        run(process(node, [script], in: place), limit: min(setUpLimit, 300)) { [weak self] in self?.finishFetch() }
    }

    private func finishFetch() {
        guard find() != nil else {
            state = .missing
            note = "Couldn't download \(agent.app). Check your internet connection and try again, "
                + "or run \u{201C}\(installCommand)\u{201D} in Terminal."
            return
        }
        startSignIn()
    }

    /// Someone who is signed in already is only connected.
    private func startSignIn() {
        state = .signingIn
        status { [weak self] signedIn in
            guard let self, state == .signingIn else { return }
            if signedIn == true { signedInNow() } else { openSignIn() }
        }
    }

    private func openSignIn() {
        guard let path = find() else { state = .missing; return }
        let login = process(path, agent.login)
        // Google's app has to be told to use a Google account.
        if agent.id == "gemini" { login.environment?["GOOGLE_GENAI_USE_GCA"] = "true" }
        let pipe = Pipe(), reader = SignInReader()
        login.standardOutput = pipe
        login.standardError = pipe
        // Read to the end even after the code is found: a full pipe would hold the app up.
        self.reader = reader
        pipe.fileHandleForReading.readabilityHandler = { [weak self, weak login] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            guard let found = reader.look(in: data) else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let login, self.action === login else { return }
                    if let code = found.code { self.code = code }
                    if let page = found.page { self.page = page }
                    if found.wantsCode { self.wantsCode = true }
                }
            }
        }
        run(login, limit: limit) { [weak self] in self?.finishSignIn() }
        watch(login)
    }

    /// Some apps stay open after the browser step, so it is also asked while they run.
    private func watch(_ login: Process) {
        DispatchQueue.main.asyncAfter(deadline: .now() + poll) { [weak self, weak login] in
            MainActor.assumeIsolated {
                guard let self, let login, self.action === login else { return }
                self.status { [weak self] signedIn in
                    guard let self, action === login else { return }
                    guard signedIn == true else { return watch(login) }
                    action = nil
                    Self.stop(login)
                    signedInNow()
                }
            }
        }
    }

    /// The code the user copied from the sign-in page, handed to the app that asked for it.
    func send(code typed: String) {
        // One line, whatever was copied along with it.
        let typed = typed.components(separatedBy: .newlines).joined().trimmingCharacters(in: .whitespacesAndNewlines)
        guard state == .signingIn, !typed.isEmpty, let pipe = action?.standardInput as? Pipe else { return }
        let file = pipe.fileHandleForWriting
        _ = fcntl(file.fileDescriptor, F_SETNOSIGPIPE, 1)
        try? file.write(contentsOf: Data((typed + "\n").utf8))
        wantsCode = false
        // If it was wrong, the app asks once more.
        reader?.askAgain()
    }

    private func finishSignIn() {
        status { [weak self] signedIn in
            guard let self, state == .signingIn else { return }
            if signedIn == true {
                signedInNow()
            } else {
                state = .signedOut
                clearSignIn()
                // Gemini's own words for it are a question it has to answer; opened plainly it asks by itself.
                let command = terminal(agent.id == "gemini" ? [] : agent.login)
                note = "Sign-in didn't finish. Try again, or run \u{201C}\(command)\u{201D} in Terminal."
            }
        }
    }

    private func signedInNow() {
        clearSignIn()
        state = .signedIn
        useIt()
    }

    private func clearSignIn() {
        code = nil
        page = nil
        wantsCode = false
    }

    /// Stops a download or a sign-in.
    func cancel() {
        guard state == .signingIn || state == .settingUp else { return }
        let wasSigningIn = state == .signingIn
        dropCheck()
        if let running = action { action = nil; Self.stop(running) }
        clearSignIn()
        guard wasSigningIn else {
            state = .checking
            return refresh()
        }
        state = .signedOut
        // The browser step may have finished just before.
        status { [weak self] signedIn in
            guard let self, signedIn == true, state != .asking else { return }
            signedInNow()
        }
    }

    /// Whoever just signed in wants Bubble to think with it.
    private func useIt() {
        let d = UserDefaults.standard
        d.set(agent.id, forKey: "cliTool")
        d.set("cli", forKey: "connection")
        // Another account may have other models and limits.
        CloudInfo.shared.forget(agent.id)
        CloudInfo.shared.refresh(agent, force: true)
        KeyVault.keyChanged()
    }

    // MARK: Sign out

    func askSignOut() { if !busy { state = .asking } }
    func keepSignedIn() { if state == .asking { state = .signedIn } }

    func signOut() {
        guard !busy else { return }
        note = nil
        guard let logout = agent.logout else {
            state = .signedIn
            note = "To sign out, run \u{201C}\(terminal([]))\u{201D} in Terminal and type "
                + (agent.id == "gemini" ? "/auth." : "/logout.")
            return
        }
        guard let path = find() else { state = .missing; return }
        state = .signingOut
        run(process(path, logout), limit: min(limit, 30)) { [weak self] in
            self?.status { [weak self] signedIn in
                guard let self else { return }
                settle(signedIn)
                if signedIn != false { note = "Couldn't sign out. Try \u{201C}\(terminal(logout))\u{201D} in Terminal." }
                if signedIn == false { CloudInfo.shared.forget(agent.id) }
                KeyVault.keyChanged()
            }
        }
    }

    /// What the user would type. Terminal doesn't know Bubble's own folder, so there it is the whole path.
    private func terminal(_ words: [String]) -> String {
        var program = agent.command
        if let path = find(), path.hasPrefix(folder + "/") {
            program = "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        return ([program] + words).joined(separator: " ")
    }

    // MARK: Status

    /// Only a yes or no is taken; nil when it can't be told.
    private func status(_ done: @escaping @MainActor (Bool?) -> Void) {
        dropCheck()
        switch agent.id {
        case "gemini": done(holds(".gemini/oauth_creds.json"))
        case "augment": done(holds(".augment/session.json"))
        case "amp": done(holds(".local/share/amp/secrets.json") || holds(".config/amp/secrets.json"))
        case "copilot": done(copilotHasUser())
        case "claude": ask(["auth", "status", "--json"], done) { _, text in
            guard let start = text.firstIndex(of: "{") else { return nil }
            return (try? JSONSerialization.jsonObject(with: Data(text[start...].utf8)) as? [String: Any])?["loggedIn"] as? Bool
        }
        case "codex": ask(["login", "status"], done) { ended, text in
            Self.saysNo(text) ? false : ended == 0 ? true : nil
        }
        default: ask(["status"], done) { _, text in
            Self.saysNo(text) ? false : text.range(of: "(logged|signed) in", options: .regularExpression) != nil ? true : nil
        }
        }
    }

    /// “Not logged in”, “you are not currently signed in”, “logged in: false”, “please log in”.
    nonisolated static func saysNo(_ text: String) -> Bool {
        text.range(of: "\\b(not|no longer|isn['’]t|aren['’]t|nobody|never)\\b[^\n.]{0,25}(logged|signed)[ -]?in\\b|(logged|signed)[ -]?in\"?\\s*[:=]\\s*(false|no\\b)|(logged|signed)[ -]?out\\b|(please|to|must|need to) (log|sign)[ -]?in\\b",
                   options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The file is there and is more than an emptied `{}`. It is never opened.
    private func holds(_ file: String) -> Bool {
        let size = (try? FileManager.default.attributesOfItem(atPath: "\(home)/\(file)"))?[.size] as? Int
        return (size ?? 0) > 4
    }

    private func copilotHasUser() -> Bool {
        guard let text = try? String(contentsOfFile: home + "/.copilot/config.json", encoding: .utf8) else { return false }
        // It may start with lines of comment.
        let plain = text.split(separator: "\n").filter { !$0.drop { $0 == " " || $0 == "\t" }.hasPrefix("//") }.joined(separator: "\n")
        guard let config = try? JSONSerialization.jsonObject(with: Data(plain.utf8)) as? [String: Any] else { return false }
        let users = (config["loggedInUsers"] ?? config["logged_in_users"]) as? [Any] ?? []
        let last = config["lastLoggedInUser"] ?? config["last_logged_in_user"]
        return !users.isEmpty || !(last == nil || last is NSNull || last as? String == "")
    }

    /// Runs the app's own status command. `read` gets how it ended and what it said (lower case, except Claude's JSON).
    private func ask(_ arguments: [String], _ done: @escaping @MainActor (Bool?) -> Void,
                     read: @escaping @Sendable (Int32, String) -> Bool?) {
        guard let path = find() else { return done(nil) }
        let process = process(path, arguments), pipe = Pipe(), json = agent.id == "claude"
        process.standardOutput = pipe
        if !json { process.standardError = pipe }
        // Read along: an app with much to say would wait for a full pipe, and never end.
        let heard = StatusWords()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { heard.add(data) }
        }
        process.terminationHandler = { [weak self] ended in
            pipe.fileHandleForReading.readabilityHandler = nil
            var answer: Bool?
            if ended.terminationReason == .exit {
                heard.add(Self.rest(of: pipe))
                let text = String(decoding: heard.all, as: UTF8.self)
                answer = read(ended.terminationStatus, json ? text : plain(text).lowercased())
            }
            let told = answer
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // A newer check has taken over.
                    guard let self, self.check === ended else { return }
                    self.check = nil
                    done(told)
                }
            }
        }
        check = process
        do { try process.run() } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            check = nil
            return done(nil)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
            MainActor.assumeIsolated { Self.stop(process) }
        }
    }

    /// What is in the pipe now. Not waiting for its end: something the app left running could hold it open for good.
    nonisolated private static func rest(of pipe: Pipe) -> Data {
        let file = pipe.fileHandleForReading.fileDescriptor
        _ = fcntl(file, F_SETFL, fcntl(file, F_GETFL) | O_NONBLOCK)
        var data = Data(), bytes = [UInt8](repeating: 0, count: 65_536)
        while data.count < 1 << 20 {
            let count = Darwin.read(file, &bytes, bytes.count)
            guard count > 0 else { break }
            data.append(contentsOf: bytes[..<count])
        }
        return data
    }

    // MARK: Running

    private func dropCheck() {
        if let old = check { check = nil; Self.stop(old) }
    }

    /// `done` runs when it ends or runs out of time, never after Cancel.
    private func run(_ process: Process, limit: TimeInterval, done: @escaping @MainActor () -> Void) {
        // A check still going would answer for the old account.
        dropCheck()
        // Open and silent: nobody is there to type, and an end of input could look like giving up.
        process.standardInput = Pipe()
        process.terminationHandler = { [weak self] ended in
            (ended.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.action === ended else { return }
                    self.action = nil
                    done()
                }
            }
        }
        action = process
        do { try process.run() } catch {
            action = nil
            (process.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
            return done()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + limit) {
            MainActor.assumeIsolated { Self.stop(process) }
        }
    }

    /// Not started yet, and silent unless a pipe is given.
    private func process(_ path: String, _ arguments: [String], in place: String? = nil) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = agent.id == "claude" ? Self.claudeEnvironment(for: path) : CloudAgent.environment(for: path)
        process.currentDirectoryURL = place.map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return process
    }

    /// As ClaudeCLI starts it: the same account, and `node` found beside an npm install.
    private static func claudeEnvironment(for path: String) -> [String: String] {
        var env = ProcessInfo.processInfo.environment.filter { key, _ in
            !key.hasPrefix("CLAUDE") || key == "CLAUDE_CONFIG_DIR" || key == "CLAUDE_CODE_OAUTH_TOKEN"
                || key.hasPrefix("CLAUDE_CODE_USE_")
        }
        let folder = (path as NSString).deletingLastPathComponent
        env["PATH"] = "\(folder):/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
        return env
    }

    /// Asks it to end, and insists two seconds later. Only ever this one process and the helpers it started itself.
    private static func stop(_ process: Process) {
        guard process.isRunning else { return }
        let id = process.processIdentifier
        // Its own group, when it has one: npm and Gemini do their work in a second process.
        let target = getpgid(id) == id ? -id : id
        kill(target, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if process.isRunning { kill(target, SIGKILL) }
        }
    }
}

/// The end of what an app said, up to a megabyte.
private final class StatusWords: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func add(_ more: Data) { lock.lock(); data.append(more); if data.count > 1 << 20 { data = Data(data.suffix(1 << 19)) }; lock.unlock() }
    var all: Data { lock.lock(); defer { lock.unlock() }; return data }
}

/// Text without its colour codes, which would sit right against a word.
private func plain(_ text: String) -> String {
    text.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
}

/// Looks for the sign-in code, the sign-in page and a request for a code in what an app prints, and forgets the rest.
private final class SignInReader: @unchecked Sendable {
    struct Found: Sendable { var code: String?, page: URL?, wantsCode = false }
    private let lock = NSLock()
    private var seen = Data()
    private var told = Found()

    func askAgain() { lock.lock(); seen = Data(); told.wantsCode = false; lock.unlock() }

    /// Only what is new since last time.
    func look(in data: Data) -> Found? {
        lock.lock()
        defer { lock.unlock() }
        seen.append(data)
        var text = plain(String(decoding: seen, as: UTF8.self)), found = Found()
        // Only whole lines' worth of an address: the rest of it may still be on the way.
        if told.page == nil, let hit = text.range(of: "https://[^\\s\"'<>]+(?=[\\s\"'<>])", options: .regularExpression),
           text[hit].range(of: "auth|login|oauth|device|claude|anthropic|openai|chatgpt|google|github|cursor|augment|ampcode",
                           options: [.regularExpression, .caseInsensitive]) != nil {
            found.page = URL(string: String(text[hit]))
            told.page = found.page
        }
        if !told.wantsCode, text.range(of: "(paste|enter)[^\n]{0,60}code[^\n]{0,60}(here|:|>)",
                                       options: [.regularExpression, .caseInsensitive]) != nil {
            found.wantsCode = true
            told.wantsCode = true
        }
        // A web address can hold something that looks like a code.
        text = text.replacingOccurrences(of: "https?://\\S+", with: " ", options: .regularExpression)
        if told.code == nil, let hit = text.range(of: "(?<![A-Za-z0-9-])[A-Z0-9]{4}-[A-Z0-9]{4}(?![A-Za-z0-9-])",
                                                  options: .regularExpression) {
            found.code = String(text[hit])
            told.code = found.code
        }
        if seen.count > 65_536 { seen = Data(seen.suffix(4_096)) }
        return found.code == nil && found.page == nil && !found.wantsCode ? nil : found
    }
}
