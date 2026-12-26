import AppKit
import ApplicationServices

/// The whole text of the page in front, and the open tabs.
/// Pages are read through Accessibility, which Bubble already has. AppleScript is used only when that shows too little.
@MainActor final class DirectWeb: DirectTools {
    let tools = [
        ToolSpec(name: "read_page", description: "The whole text of the web page in the browser's front tab, also what is below the visible part. Use it to sum up or answer from an article, thread or mail; no scrolling needed.",
                 arguments: ["find": "Only the passages around these words", "part": "Long pages come in parts: 2, 3 … Default 1"], required: []),
        ToolSpec(name: "tabs", description: "List the open tabs of all running browsers, or switch to one.",
                 arguments: ["switch_to": "Words from the tab's title or site. Leave out to list"], required: []),
    ]

    /// The question that was asked for a call: the yes counts only for that page.
    private var judged: [String: (page: String, risk: Risk)] = [:]
    /// What part 1 came from, so the next parts fit to it. Kept for a few minutes only.
    private var last: (page: String, title: String, lines: [String], notes: [String], at: Date)?

    // MARK: Judging

    func risk(of call: ToolCall) -> Risk {
        guard call.name == "read_page", let app = Self.browser() else { return .safe }   // `run` says what is missing
        if Private.blocks(app: app) { return .never(Self.kept) }
        guard let s = WebEyes.survey(app, limit: 0.3) else { return .safe }
        // The page may not be built yet; `run` waits for it and judges it then.
        if s.address.isEmpty, !Self.blocked("", s.title) { return .safe }
        let risk = Self.judge(app, s)
        if judged.count > 20 { judged = [:] }
        judged[call.id] = (WebRules.page(s.address), risk)
        return risk
    }

    private static let kept = "the user keeps this app or website private from Bubble."

    private static func judge(_ app: FrontApp, _ s: WebEyes.Survey) -> Risk {
        if Private.blocks(app: app) || blocked(s.address, s.title) { return .never(kept) }
        if s.address.isEmpty, Private.watchesSites { return .never("Bubble can't see which website this is, and the user keeps some private.") }
        if s.isPrivate { return .never("this is a private window, and Bubble doesn't read those.") }
        return WebRules.judge(app, address: s.address, title: s.title)
    }
    private static func blocked(_ address: String, _ title: String) -> Bool {
        (!address.isEmpty && Private.blocks(address: address)) || (!title.isEmpty && Private.blocks(address: title))
    }

    func describe(_ call: ToolCall) -> String {
        func short(_ key: String) -> String { ScreenText.clean(call.arguments[key] ?? "", max: 40) }
        if call.name == "tabs" { return short("switch_to").isEmpty ? "Looking at your open tabs" : "Switching to the tab “\(short("switch_to"))”" }
        return short("find").isEmpty ? "Reading the page" : "Looking for “\(short("find"))” on the page"
    }

    func run(_ call: ToolCall, stopped: @escaping @Sendable () -> Bool) async throws -> DirectResult {
        guard AXIsProcessTrusted() else {
            throw DirectError("Bubble can't see the browser. The user must switch on Bubble in System Settings > Privacy & Security > Accessibility.")
        }
        switch call.name {
        case "read_page": return try await readPage(call, stopped)
        case "tabs":
            let wanted = String((call.arguments["switch_to"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
            return DirectResult(try await tabs(wanted, stopped))
        default: throw DirectError("There is no tool “\(ScreenText.clean(call.name, max: 40))”.")
        }
    }

    // MARK: Places

    private static func make(_ a: NSRunningApplication) -> FrontApp {
        FrontApp(pid: a.processIdentifier, name: a.localizedName ?? "Browser", bundle: a.bundleIdentifier ?? "")
    }
    private static func browsers() -> [FrontApp] {
        NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated }.map(make).filter(RiskRules.isBrowser)
    }
    /// The browser in front, else the one whose window lies highest on the screen.
    private static func browser() -> FrontApp? {
        let all = browsers()
        for a in [NSWorkspace.shared.frontmostApplication, NSWorkspace.shared.menuBarOwningApplication] {
            if let a, let hit = all.first(where: { $0.pid == a.processIdentifier }) { return hit }
        }
        guard !all.isEmpty else { return nil }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in list where w[kCGWindowLayer as String] as? Int == 0 {
            if let pid = w[kCGWindowOwnerPID as String] as? pid_t, let hit = all.first(where: { $0.pid == pid }) { return hit }
        }
        return nil
    }

    // MARK: Reading

    private func readPage(_ call: ToolCall, _ stopped: @escaping @Sendable () -> Bool) async throws -> DirectResult {
        let find = String((call.arguments["find"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        let asked = (call.arguments["part"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let part = asked.isEmpty ? 1 : Int(asked), part >= 1 else { throw DirectError("“part” must be a number such as 2.") }
        guard let app = Self.browser() else { throw DirectError("No browser window is on the screen. Open the page first.") }
        if Private.blocks(app: app) { throw DirectError("Not read: " + Self.kept) }

        guard let s = await WebEyes.off({ WebEyes.awake(app, stopped) }) else { throw DirectError("\(app.name) has no open window with a page.") }
        try halt(stopped)
        let page = WebRules.page(s.address)
        switch Self.judge(app, s) {
        case .never(let why): throw DirectError("Not read: " + why)
        case .ask(let q), .minor(let q):
            guard let j = judged[call.id], j.risk == .ask(q), j.page == page else {
                throw DirectError("Not read: this page needs the user's OK. Call read_page again and Bubble will ask.")
            }
        case .safe, .control: break
        }
        judged[call.id] = nil

        if part > 1, let l = last, l.page == s.address, l.title == s.title, l.at.timeIntervalSinceNow > -300 {
            return try show(l.lines, l.notes, s, find, part)
        }
        var notes: [String] = [], lines: [String] = []
        if let area = s.area {
            let got = await WebEyes.off { WebEyes.read(area, address: s.address, limit: 15, stopped) }
            try halt(stopped)
            // The page may have changed while it was read, and frames inside it can belong to other sites.
            if got.address != s.address, !got.address.isEmpty {
                var now = s; now.address = got.address; now.title = got.title
                guard Self.judge(app, now) == Self.judge(app, s), URL(string: got.address)?.host() == URL(string: s.address)?.host() else {
                    throw DirectError("The page changed while Bubble was reading. Try again.")
                }
            }
            let shut = Set(got.frames.indices.dropFirst().filter { i in
                let a = got.frames[i]
                if case .never = WebRules.judge(app, address: a, title: "") { return true }
                return Self.blocked(a, "")
            })
            var kept = got.lines.filter { !shut.contains($0.frame) }
            if !shut.isEmpty { notes.append("A private or payment part of the page was left out.") }
            if find.isEmpty {
                let main = kept.filter { !$0.extra }
                if main.reduce(0, { $0 + $1.text.count }) >= 300, main.count < kept.count { kept = main; notes.append("The page's menus and buttons were left out.") }
            }
            lines = kept.map(\.text)
            if got.cut { notes.append("The page is very long or slow, so only its beginning was read. Say so.") }
        }
        if lines.reduce(0, { $0 + $1.count }) < 80, app.bundle.lowercased().hasPrefix("com.apple.safari"),
           let more = try? await Self.script(app, ["text"], stopped), let row = more.first, let text = row.x {
            // Only when it is the same page that was judged.
            if !s.address.isEmpty, row.u == s.address {
                let better = PageText.lines(of: text)
                if better.count > lines.count { lines = better; notes = [] }
            }
        }
        try halt(stopped)
        guard !lines.isEmpty else {
            throw DirectError("The page shows no text to read. It may still be loading, or be drawn as a picture: use read_screen or look.")
        }
        lines = lines.map { RiskRules.looksLikeCard($0) ? "(A line with a card number was left out.)" : $0 }
        last = (s.address, s.title, lines, notes, Date())
        return try show(lines, notes, s, find, part)
    }

    private func show(_ lines: [String], _ notes: [String], _ s: WebEyes.Survey, _ find: String, _ part: Int) throws -> DirectResult {
        var notes = notes, body = lines
        if !find.isEmpty {
            let hit = PageText.passages(lines, find)
            guard hit.count > 0 else {
                return DirectResult("“\(ScreenText.clean(find, max: 80))” is not on the page. It has \(PageText.parts(lines).count) parts of text; read it without “find”, or try other words."
                                    + (notes.isEmpty ? "" : "\n" + notes.joined(separator: "\n")))
            }
            body = hit.lines
            notes.insert(hit.exact ? "\(hit.count) places fit." : "Nothing fits all the words; \(hit.count) places have some of them.", at: 0)
        }
        let parts = PageText.parts(body)
        guard part <= parts.count else { throw DirectError("There are only \(parts.count) parts.") }
        if parts.count > 1 { notes.insert("Part \(part) of \(parts.count)." + (part < parts.count ? " Next: part \(part + 1), same “find”." : ""), at: 0) }
        let host = URL(string: s.address)?.host() ?? "the browser"
        let head = "Title: \(ScreenText.clean(s.title, max: 200))\nAddress: \(WebRules.shown(s.address))\n\n"
        return DirectResult(Direct.quoted(head + parts[part - 1], from: "the web page on \(ScreenText.clean(host, max: 80))")
                            + (notes.isEmpty ? "" : "\n" + notes.joined(separator: "\n")))
    }

    private func halt(_ stopped: () -> Bool) throws { if stopped() { throw DirectError("Stopped.") } }

    // MARK: Tabs

    struct Tab: @unchecked Sendable {
        var app: FrontApp
        var title: String
        var address = ""
        var active = false
        /// How to get there: through Accessibility, or its window and place for a script.
        var window: AXUIElement?, ref: AXUIElement?
        var id = "", index = 0
        var site: String { URL(string: address)?.host() ?? "" }
        var line: String { "“\(ScreenText.clean(title, max: 90))”" + (site.isEmpty ? "" : " (\(ScreenText.clean(site, max: 60)))") }
    }

    private func tabs(_ wanted: String, _ stopped: @escaping @Sendable () -> Bool) async throws -> String {
        let running = Self.browsers(), apps = running.filter { !Private.blocks(app: $0) }
        guard !apps.isEmpty else { throw DirectError(running.isEmpty ? "No browser is running." : "Not looked: " + Self.kept) }
        var all: [Tab] = [], notes: [String] = [], left: [FrontApp] = []
        for app in apps {
            let seen = await WebEyes.off { WebEyes.tabs(app, stopped) }
            try halt(stopped)
            if seen.hidden { notes.append("Private windows of \(app.name) are left out.") }
            let access = await WebEyes.off { WebEyes.scripting(app) }
            // A script also knows the sites and other desktops. It is used when that needs no new question, or nothing else works.
            if access == .allowed || (access == .unasked && seen.tabs.isEmpty && !seen.hidden) {
                do { all += try await scripted(app, seen, stopped); continue }
                catch let e as DirectError { try halt(stopped); if seen.tabs.isEmpty { notes.append(e.text) } }
            } else if access == .refused, seen.tabs.isEmpty, !seen.hidden { notes.append(Self.refused(app)) }
            else if access == .unasked { left.append(app) }
            all += seen.tabs
        }
        // With a private list, a tab whose site can't be seen isn't named.
        all.removeAll { Self.blocked($0.address, $0.title) || (Private.watchesSites && $0.address.isEmpty) }
        let more = notes.isEmpty ? "" : "\n" + notes.joined(separator: "\n")

        guard !wanted.isEmpty else {
            guard !all.isEmpty else { return "No open tabs found." + more }
            var lines: [String] = []
            for app in apps {
                let own = all.filter { $0.app == app }
                if own.isEmpty { continue }
                lines.append("\(app.name), \(own.count) \(own.count == 1 ? "tab" : "tabs"):")
                lines += own.prefix(120).map { "- " + $0.line + ($0.active ? " [showing]" : "") }
                if own.count > 120 { lines.append("(\(own.count - 120) more not shown)") }
            }
            return Direct.quoted(lines.joined(separator: "\n"), from: "the open tabs") + more
        }

        var hits = all.filter { WebRules.fits(wanted, $0.title + " " + $0.site) }
        if hits.isEmpty {
            // Accessibility doesn't show sites or other desktops, so now a script is worth the question macOS asks.
            for app in left {
                let seen = await WebEyes.off { WebEyes.tabs(app, stopped) }
                do { hits += try await scripted(app, seen, stopped).filter { !Self.blocked($0.address, $0.title) && WebRules.fits(wanted, $0.title + " " + $0.site) } }
                catch let e as DirectError { try halt(stopped); notes.append(e.text) }
            }
        }
        let shown = ScreenText.clean(wanted, max: 60)
        guard let first = hits.first else {
            throw DirectError("No open tab fits “\(shown)”, so nothing was switched." + (notes.isEmpty ? "" : " " + notes.joined(separator: " ")))
        }
        guard Set(hits.map { "\($0.app.pid)|\($0.title)|\($0.address)" }).count == 1 else {
            throw DirectError("Several tabs fit; give more words of the one that is meant.\n"
                              + Direct.quoted(hits.prefix(8).map { "- \($0.line) in \($0.app.name)" }.joined(separator: "\n"), from: "the open tabs"))
        }
        try halt(stopped)
        return try await go(to: hits.first(where: \.active) ?? first, stopped)
    }

    private func scripted(_ app: FrontApp, _ seen: WebEyes.Seen, _ stopped: @escaping @Sendable () -> Bool) async throws -> [Tab] {
        let rows = try await Self.script(app, ["list"], stopped)
        // Safari's scripts don't tell which windows are private; what the eyes saw does.
        let shut = Set(rows.filter { $0.p == true || ($0.a == true && seen.privateTitles.contains(ScreenText.clean($0.t ?? "", max: 200))) }.compactMap(\.w))
        return rows.filter { !shut.contains($0.w ?? "") }.map {
            Tab(app: app, title: $0.t ?? "", address: $0.u ?? "", active: $0.a ?? false, id: $0.w ?? "", index: $0.i ?? 0)
        }
    }

    private func go(to tab: Tab, _ stopped: @escaping @Sendable () -> Bool) async throws -> String {
        guard let app = NSRunningApplication(processIdentifier: tab.app.pid), !app.isTerminated else { throw DirectError("\(tab.app.name) was closed.") }
        // Choosing the tab may already bring its window up.
        if let why = await Typing.shared.finish(stopped) { throw DirectError(why) }
        var there = false
        if let window = tab.window {
            there = await WebEyes.off { WebEyes.show(window, tab.ref, stopped) }
        } else {
            let now = try await Self.script(tab.app, ["switch", tab.id, String(tab.index), tab.address], stopped)
            there = now.first?.u == tab.address
        }
        try halt(stopped)
        guard there else { throw DirectError("The tab \(tab.line) didn't come to the front. The tabs may have changed; try again.") }
        if let why = await Typing.shared.finish(stopped) { throw DirectError(why == "Stopped." ? why : "The tab is chosen, but \(tab.app.name) stays in the background, because the user is writing to Bubble right now.") }
        if let me = NSApp, me.isActive { me.yieldActivation(to: app) }
        app.activate()
        for _ in 0..<40 {
            if app.isActive { return "Now showing " + Direct.quoted(tab.line, from: "a tab in \(tab.app.name)") }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return "The tab is chosen, but \(tab.app.name) isn't in front yet. Use open_app for that."
    }

    // MARK: Scripts

    /// One line of what a script says.
    struct Row: Decodable, Sendable { var w: String?, i: Int?, t: String?, u: String?, a: Bool?, p: Bool?, x: String? }

    private static func refused(_ app: FrontApp) -> String {
        "macOS doesn't let Bubble ask \(app.name) for its tabs. The user can switch on \(app.name) under Bubble in System Settings > Privacy & Security > Automation."
    }

    private static func script(_ app: FrontApp, _ words: [String], _ stopped: @escaping @Sendable () -> Bool) async throws -> [Row] {
        let access = await WebEyes.off { WebEyes.scripting(app) }
        guard access != .none else { throw DirectError("\(app.name) can't be asked for its tabs.") }
        guard access != .refused else { throw DirectError(refused(app)) }
        let kind = RiskRules.isChromium(app) ? "chrome" : "safari"
        // While macOS asks the user, the script waits.
        let got = await WebEyes.off { WebScript.run([app.bundle, kind] + words, limit: access == .unasked ? 60 : 8, stopped) }
        if stopped() { throw DirectError("Stopped.") }
        if got.error.contains("-1743") { throw DirectError(refused(app)) }
        guard let data = got.text, let rows = try? JSONDecoder().decode([Row].self, from: data) else {
            throw DirectError(got.late ? "\(app.name) didn't answer in time." : "\(app.name) didn't tell its tabs.")
        }
        return rows
    }
}

// MARK: - Rules

@MainActor private enum WebRules {
    private static let moneySites: Set = ["chase", "wellsfargo", "citi", "citibank", "capitalone", "americanexpress", "amex", "barclays", "hsbc", "santander", "natwest",
                                          "lloyds", "bbva", "ing", "bnpparibas", "commerzbank", "klarna", "affirm", "afterpay", "payoneer", "skrill", "idram"]
    private static let moneyPaths: Set = ["payment", "payments", "pay", "banking", "billing"]
    private static let money = "pages of banks and payments are only for the user."

    /// Bank or payment words, by the rules for typing: they ask only where such a word is in the window's title.
    private static func money(_ app: FrontApp, _ text: String) -> Bool {
        if text.isEmpty { return false }
        if case .ask = RiskRules.type("x", .init(app: app, window: text)) { return true }
        return false
    }

    static func judge(_ app: FrontApp, address: String, title: String) -> Risk {
        let url = URLComponents(string: address), host = (url?.host ?? "").lowercased(), scheme = (url?.scheme ?? "").lowercased()
        let labels = host.split(separator: ".").map(String.init)
        if RiskRules.isPasswordManager(FrontApp(pid: 0, name: host, bundle: "")) || labels.contains("passwords")
            || (["about", "chrome", "edge", "brave", "vivaldi", "opera", "arc"].contains(scheme) && (address.contains("password") || address.contains("logins") || address.contains("wallet"))) {
            return .never("pages that hold passwords are only for the user.")
        }
        if !host.isEmpty {
            // The last label is only the country or kind, such as .ing.
            let names = labels.dropLast()
            let steps = (url?.path ?? "").lowercased().split(separator: "/").map(String.init)
            if money(app, host) || host == "dashboard.stripe.com" || steps.contains("checkout") || steps.contains("checkouts") || steps.contains("onlinebanking")
                || names.contains(where: { moneySites.contains($0) || $0.hasPrefix("bank") || $0.hasSuffix("bank") || $0.contains("banking") || $0 == "pay" || $0 == "checkout" }) {
                return .never(money)
            }
            // It can also be a manual about payments.
            if steps.contains(where: moneyPaths.contains) { return .ask(question(host)) }
        }
        // A title alone can also be news about a bank.
        if money(app, title) { return .ask(question(host)) }
        return .safe
    }
    private static func question(_ host: String) -> String { "Read the page\(host.isEmpty ? "" : " on \(ScreenText.clean(host, max: 60))")? It may show your bank or money." }

    /// The page without what only marks a place in it.
    static func page(_ address: String) -> String { String(address.prefix { $0 != "#" }) }

    /// For the AI: without sign-in keys that some addresses carry.
    static func shown(_ address: String) -> String {
        guard var u = URLComponents(string: address) else { return ScreenText.clean(address, max: 300) }
        u.user = nil; u.password = nil
        let secret = ["token", "key", "code", "session", "sid", "sig", "auth", "pass", "secret", "otp", "ticket", "jwt"]
        let kept = u.queryItems?.filter { q in !secret.contains { q.name.lowercased().contains($0) } }
        if let kept { u.queryItems = kept.isEmpty ? nil : kept }
        if u.fragment?.contains("=") == true { u.fragment = nil }
        return ScreenText.clean(u.string ?? "", max: 300)
    }

    static func fits(_ name: String, _ title: String) -> Bool {
        let filler: Set = ["the", "a", "my", "this", "that", "site", "website", "page", "tab", "www", "com", "https", "http"]
        let all = RiskRules.words(RiskRules.fold(name)), some = all.filter { !filler.contains($0) }, wanted = some.isEmpty ? all : some
        let there = RiskRules.words(RiskRules.fold(title))
        return !wanted.isEmpty && wanted.allSatisfy { w in there.contains { $0 == w || (w.count >= 4 && $0.hasPrefix(w)) } }
    }
}

// MARK: - Text

/// Puts the pieces of a page together: words of one paragraph on one line. Pure, so it can be tested.
struct PageText: Sendable {
    struct Line: Equatable, Sendable {
        var text: String
        var frame = 0
        /// Menus, footers and buttons.
        var extra = false
    }
    private(set) var lines: [Line] = []
    private(set) var size = 0
    /// How many pieces with words came in.
    private(set) var pieces = 0
    private var now = "", nowExtra = false, spaced = false, lead = ""
    var frame = 0

    mutating func add(_ text: String, extra: Bool = false) {
        for (i, piece) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            if i > 0 { end() }
            let word = Self.clean(String(piece))
            if word.isEmpty { if !piece.isEmpty { spaced = true }; continue }
            if !now.isEmpty, nowExtra != extra { end() }
            if !now.isEmpty, spaced || piece.first?.isWhitespace == true || !(Self.closing.contains(word.first!) || Self.opening.contains(now.last!)) { now += " " }
            if now.isEmpty { now = lead; lead = "" }
            now += word; nowExtra = extra; pieces += 1
            spaced = piece.last?.isWhitespace == true
        }
    }
    /// The paragraph is over.
    mutating func end() {
        defer { now = ""; spaced = false; lead = "" }
        guard !now.isEmpty, lines.last != Line(text: now, frame: frame, extra: nowExtra) else { return }
        lines.append(Line(text: now, frame: frame, extra: nowExtra))
        size += now.count + 1
    }
    /// What the next line begins with.
    mutating func begin(_ mark: String) { end(); lead = mark }
    /// The next words are another cell of the same row.
    mutating func cell() { if !now.isEmpty, !now.hasSuffix(" |") { now += " |" } }

    private static let closing: Set<Character> = [",", ".", ";", ":", "!", "?", ")", "]", "}", "'", "’", "”", "»", "…", "%", "。", "，", "、"]
    private static let opening: Set<Character> = ["(", "[", "{", "“", "«", "‘", "$", "€", "£", "/", "@", "#"]

    /// Tidy, without invisible characters, and never looking like the end of what is quoted.
    static func clean(_ text: String) -> String {
        ScreenText.clean(text, max: 200_000).replacingOccurrences(of: "[End of", with: "(End of", options: .caseInsensitive)
            .replacingOccurrences(of: "[From", with: "(From", options: .caseInsensitive)
    }

    static func lines(of text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { clean(String($0)) }.filter { !$0.isEmpty }
    }

    /// Pieces that are small enough for one answer, cut between lines, or between words in a huge line.
    static func parts(_ lines: [String], size: Int = 14_000) -> [String] {
        var out: [String] = [], part = "", count = 0
        func add(_ line: Substring) {
            let n = line.count
            if count > 0, count + n + 1 > size { out.append(part); part = ""; count = 0 }
            if count > 0 { part += "\n"; count += 1 }
            part += line; count += n
        }
        for line in lines {
            var rest = line[...]
            while rest.count > size {
                let end = rest.index(rest.startIndex, offsetBy: size)
                let cut = rest[..<end].lastIndex(of: " ").flatMap { $0 > rest.startIndex ? $0 : nil } ?? end
                add(rest[..<cut]); rest = rest[cut...].drop { $0 == " " }
            }
            add(rest)
        }
        if count > 0 || out.isEmpty { out.append(part) }
        return out
    }

    /// The lines around the wanted words: the exact words first, then all of them close together, then some of them.
    static func passages(_ lines: [String], _ find: String, around: Int = 2) -> (lines: [String], count: Int, exact: Bool) {
        let phrase = RiskRules.fold(find).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let wanted = Set(RiskRules.words(RiskRules.fold(find)))
        guard !phrase.isEmpty else { return ([], 0, false) }
        let folded = lines.map(RiskRules.fold)
        var hits = folded.indices.filter { folded[$0].contains(phrase) }, exact = true
        if hits.isEmpty, !wanted.isEmpty {
            let has = folded.map { line -> Set<String> in
                let there = RiskRules.words(line)
                return wanted.filter { w in there.contains { $0 == w || (w.count >= 4 && $0.hasPrefix(w)) } }
            }
            hits = has.indices.filter { i in !has[i].isEmpty && has[max(0, i - 1)...min(has.count - 1, i + 1)].reduce(Set()) { $0.union($1) } == wanted }
            if hits.isEmpty, wanted.count > 1 {
                exact = false
                let best = has.map(\.count).max() ?? 0
                if best > 0 { hits = has.indices.filter { has[$0].count == best } }
            }
        }
        var out: [String] = [], end = -1
        for h in hits {
            let from = max(h - around, end + 1), to = min(h + around, lines.count - 1)
            if from > to { continue }
            if !out.isEmpty, from > end + 1 { out.append("…") }
            out += lines[from...to]; end = to
        }
        return (out, hits.count, exact)
    }
}

// MARK: - Eyes

/// Reads pages and tabs through Accessibility. Nothing here belongs on the main thread, except a short `survey`.
private enum WebEyes {
    struct Survey: @unchecked Sendable {
        var title = "", address = ""
        var isPrivate = false
        var area: AXUIElement?
        var tabs: [ScreenElement] = []
    }
    struct Reading: Sendable {
        var lines: [PageText.Line] = []
        /// Addresses: the page itself, then the frames inside it.
        var frames: [String] = []
        var address = "", title = ""
        var cut = false
    }
    struct Seen: Sendable { var tabs: [DirectWeb.Tab] = [], privateTitles: Set<String> = [], hidden = false }
    enum Access: Sendable { case allowed, unasked, refused, none }

    private static var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    static func off<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { c in DispatchQueue.global(qos: .userInitiated).async { c.resume(returning: work()) } }
    }

    static func survey(_ app: FrontApp, limit: TimeInterval) -> Survey? {
        ScreenReader.window(of: AXUIElementCreateApplication(app.pid)).map { look($0, app, until: uptime + limit) }
    }

    private static let marks: Set = ["incognito", "inkognito", "incognito mode", "inprivate", "private browsing", "private window", "navigation privee", "navegacion privada",
                                     "navegacao privada", "navegacao anonima", "navigazione privata", "navigazione in incognito", "privates surfen", "privates fenster",
                                     "инкогнито", "режим инкогнито", "частный доступ", "приватный просмотр", "無痕模式", "无痕模式", "シークレット", "시크릿 모드"].reduce(into: Set<String>()) { $0.insert(RiskRules.fold($1)) }

    private static func look(_ window: AXUIElement, _ app: FrontApp, until end: TimeInterval) -> Survey {
        var s = Survey()
        let name = ScreenReader.string(window, kAXTitleAttribute) ?? ""
        s.title = ScreenText.clean(name, max: 200)
        let safari = app.bundle.lowercased().hasPrefix("com.apple.safari")
        // Other browsers end the window's name with their own; what a page is called comes before it.
        if !safari {
            let tail = RiskRules.fold(name.components(separatedBy: CharacterSet(charactersIn: "-–—")).last ?? "")
            s.isPrivate = marks.contains { tail.contains($0) } || RiskRules.fold(name).contains("[inprivate]")
        }
        var areas: [(ref: AXUIElement, size: CGFloat)] = [], level = [window], budget = 1500
        for _ in 0..<18 where !level.isEmpty && budget > 0 && uptime < end {
            var below: [AXUIElement] = []
            for ref in level where uptime < end {
                for kid in ScreenReader.children(ref, max: 400) {
                    budget -= 1
                    if budget <= 0 { break }
                    let v = ScreenReader.batch(kid, [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXPositionAttribute, kAXSizeAttribute])
                    let role = v[0] as? String ?? ""
                    switch role {
                    case "AXWebArea":
                        let r = ScreenReader.rect(v[4], v[5]) ?? .zero
                        areas.append((kid, r.width * r.height))
                    case kAXRadioButtonRole:
                        if v[1] as? String == "AXTabButton" || ScreenReader.string(ref, kAXRoleAttribute) == kAXTabGroupRole, let e = ScreenReader.extract(kid) { s.tabs.append(e) }
                    case kAXButtonRole, kAXPopUpButtonRole, kAXMenuButtonRole, kAXStaticTextRole, kAXImageRole:
                        for text in [v[2], v[3]].compactMap({ $0 as? String }) where !text.isEmpty {
                            let t = RiskRules.fold(text)
                            if marks.contains(t) || (safari && ["private", "privat", "prive", "privado", "privato"].contains(t)) { s.isPrivate = true }
                        }
                    case kAXMenuRole, kAXTextFieldRole, kAXTextAreaRole, "AXLink": break
                    default: below.append(kid)
                    }
                }
            }
            level = below
        }
        // The page is the biggest one; others are tools at its side.
        if let area = areas.max(by: { $0.size < $1.size })?.ref {
            s.area = area
            s.address = address(area)
            let title = ScreenText.clean(ScreenReader.string(area, kAXTitleAttribute) ?? ScreenReader.string(area, kAXDescriptionAttribute) ?? "", max: 200)
            if !title.isEmpty { s.title = title }
        }
        if s.address.isEmpty, let u = ScreenReader.string(window, kAXDocumentAttribute), u.contains(":") { s.address = u }
        return s
    }

    private static func address(_ area: AXUIElement) -> String {
        let v = ScreenReader.copy(area, kAXURLAttribute)
        return (v as? URL)?.absoluteString ?? v as? String ?? ""
    }

    /// Browsers like Chrome build the page's tree only after being asked, and then need a moment.
    static func awake(_ app: FrontApp, _ stopped: () -> Bool) -> Survey? {
        func ready(_ s: Survey?) -> Bool { s?.area.map { !ScreenReader.children($0, max: 1).isEmpty } ?? false }
        let first = survey(app, limit: 1.5)
        if ready(first) { return first }
        let root = AXUIElementCreateApplication(app.pid)
        if RiskRules.isChromium(app) { AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) }
        AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        var s = first
        let end = uptime + 3
        while uptime < end, !stopped() {
            usleep(80_000)
            s = survey(app, limit: 1.5)
            if ready(s) { usleep(250_000); return survey(app, limit: 1.5) ?? s }   // the rest of the tree follows at once
        }
        return s
    }

    static func read(_ area: AXUIElement, address: String, limit: TimeInterval, _ stopped: @escaping () -> Bool) -> Reading {
        let walk = PageWalk(until: uptime + limit, stopped)
        walk.frames = [address]
        walk.inside(area, depth: 0, extra: false, inline: false)
        walk.text.end()
        return Reading(lines: walk.text.lines, frames: walk.frames, address: Self.address(area),
                       title: ScreenText.clean(ScreenReader.string(area, kAXTitleAttribute) ?? "", max: 200), cut: walk.cut)
    }

    private final class PageWalk {
        struct Key: Hashable {
            let ref: AXUIElement
            static func == (a: Key, b: Key) -> Bool { CFEqual(a.ref, b.ref) }
            func hash(into h: inout Hasher) { h.combine(CFHash(ref)) }
        }
        var text = PageText(), frames: [String] = [], cut = false
        private var seen: Set<Key> = [], nodes = 0
        private let end: TimeInterval, stopped: () -> Bool
        init(until end: TimeInterval, _ stopped: @escaping () -> Bool) { self.end = end; self.stopped = stopped }

        func inside(_ ref: AXUIElement, depth: Int, extra: Bool, inline: Bool) {
            for kid in ScreenReader.list(ref, kAXChildrenAttribute, max: 20_000) ?? [] { visit(kid, depth, extra, inline) }
        }

        private func visit(_ ref: AXUIElement, _ depth: Int, _ extra: Bool, _ inline: Bool) {
            if cut { return }
            nodes += 1
            if depth > 220 || nodes > 80_000 || text.size > 500_000 || uptime > end || (nodes % 32 == 0 && stopped()) { cut = true; return }
            guard seen.insert(Key(ref: ref)).inserted else { return }   // tables list their cells twice
            // The content of a field is never asked for here.
            let v = ScreenReader.batch(ref, [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute])
            let role = v[0] as? String ?? "", subrole = v[1] as? String ?? ""
            let name = [v[2], v[3]].compactMap { $0 as? String }.first { !$0.isEmpty } ?? ""
            /// Goes in, and falls back to the name when there are no words inside.
            func named(_ extra: Bool) {
                let before = text.pieces
                inside(ref, depth: depth + 1, extra: extra, inline: true)
                if text.pieces == before { text.add(name, extra: extra) }
            }
            switch role {
            case kAXStaticTextRole, "AXListMarker":
                let words = ScreenReader.string(ref, kAXValueAttribute) ?? ""
                text.add(words.isEmpty ? name : words, extra: extra)
            case "AXLink": named(extra)
            case "AXHeading":
                text.begin("# "); named(extra); text.end()
            case kAXImageRole:
                if name.split(separator: " ").count > 2 { text.add("(Picture: \(name))", extra: extra) }
            case kAXButtonRole, kAXPopUpButtonRole, kAXMenuButtonRole, kAXDisclosureTriangleRole:
                if inline { named(extra) } else { text.end(); text.add(name, extra: true); text.end() }
            case kAXCheckBoxRole, kAXRadioButtonRole:
                let on = (ScreenReader.copy(ref, kAXValueAttribute) as? NSNumber)?.intValue == 1
                text.end(); text.add((on ? "[x] " : "[ ] ") + name, extra: extra); text.end()
            case kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField":
                // `extract` finds out first whether it is a password, card or code field.
                guard subrole != kAXSecureTextFieldSubrole, let e = ScreenReader.extract(ref), !e.secret else { return }
                text.end()
                if role == kAXTextAreaRole, !ScreenReader.children(ref, max: 1).isEmpty { inside(ref, depth: depth + 1, extra: extra, inline: false) }
                else if let value = e.value, !value.isEmpty {
                    text.add("(Field\(e.label.isEmpty ? "" : " “\(e.label)”"): \(role == kAXTextAreaRole ? ScreenReader.string(ref, kAXValueAttribute) ?? value : value))", extra: extra)
                }
                text.end()
            case kAXColumnRole, kAXScrollBarRole, kAXMenuRole, kAXMenuBarRole: return
            case "AXWebArea":
                text.end()
                let outer = text.frame
                frames.append(WebEyes.address(ref)); text.frame = frames.count - 1
                inside(ref, depth: depth + 1, extra: extra, inline: false)
                text.end(); text.frame = outer
            case kAXCellRole:
                // Mails and old pages are laid out with tables: a cell with blocks inside is no cell of a row.
                let plain: Set = [kAXStaticTextRole, "AXLink", kAXImageRole, kAXButtonRole]
                let row = ScreenReader.children(ref, max: 12).allSatisfy { plain.contains(ScreenReader.string($0, kAXRoleAttribute) ?? "") }
                if row { text.cell() } else { text.end() }
                inside(ref, depth: depth + 1, extra: extra, inline: row)
                if !row { text.end() }
            default:
                let aside = extra || subrole == "AXLandmarkNavigation" || subrole == "AXLandmarkContentInfo"
                // Bold, code, dates and the like are part of their sentence. So are the pieces of a table's row.
                if inline || (role == kAXGroupRole && (subrole.hasSuffix("StyleGroup") || subrole == "AXTimeGroup")) {
                    inside(ref, depth: depth + 1, extra: aside, inline: inline)
                } else {
                    text.end(); inside(ref, depth: depth + 1, extra: aside, inline: false); text.end()
                }
            }
        }
    }

    // MARK: Tabs

    static func tabs(_ app: FrontApp, _ stopped: () -> Bool) -> Seen {
        var out = Seen()
        let end = uptime + 3, root = AXUIElementCreateApplication(app.pid)
        let windows = ScreenReader.list(root, kAXWindowsAttribute, max: 40) ?? []
        var looks = windows.map { ($0, look($0, app, until: end)) }
        if RiskRules.isChromium(app), !windows.isEmpty, looks.allSatisfy({ $0.1.tabs.isEmpty }) {
            AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            let wait = uptime + 0.8
            while looks.allSatisfy({ $0.1.tabs.isEmpty }), uptime < wait, !stopped() { usleep(60_000); looks = windows.map { ($0, look($0, app, until: end)) } }
        }
        for (window, s) in looks {
            if s.isPrivate {
                out.hidden = true
                out.privateTitles.formUnion([s.title] + s.tabs.filter(\.selected).map(\.label))
            } else if s.tabs.count > 1 {
                out.tabs += s.tabs.map { .init(app: app, title: $0.label, address: $0.selected ? s.address : "", active: $0.selected, window: window, ref: $0.ref) }
            } else if s.area != nil {
                out.tabs.append(.init(app: app, title: s.title, address: s.address, active: true, window: window))
            }
        }
        return out
    }

    /// Brings a tab to the front of its app, and looks whether it worked.
    static func show(_ window: AXUIElement, _ tab: AXUIElement?, _ stopped: () -> Bool) -> Bool {
        AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        guard let tab else { return ScreenReader.string(window, kAXRoleAttribute) != nil }
        func chosen() -> Bool {
            guard let e = ScreenReader.extract(tab) else { return false }
            return e.selected
        }
        if chosen() { return true }
        AXUIElementPerformAction(tab, kAXPressAction as CFString)
        let end = uptime + 1.5
        while uptime < end, !stopped() { if chosen() { return true }; usleep(40_000) }
        return false
    }

    /// Whether macOS lets Bubble ask this app, without asking the user now.
    static func scripting(_ app: FrontApp) -> Access {
        let b = app.bundle.lowercased()
        guard RiskRules.isChromium(app) || b.hasPrefix("com.apple.safari") || b.hasPrefix("com.kagi.") else { return .none }
        let target = NSAppleEventDescriptor(bundleIdentifier: app.bundle)
        guard let desc = target.aeDesc else { return .none }
        switch AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, false) {
        case noErr: return .allowed
        case OSStatus(errAEEventNotPermitted): return .refused
        case OSStatus(-1744): return .unasked   // the user hasn't been asked yet
        default: return .none                   // not running any more
        }
    }
}

// MARK: - Script

/// The only script, always the same text. What it is about comes as arguments: app, its kind, what to do, and for “switch” window, place and address.
private enum WebScript {
    static let source = """
    function run(argv) {
      const app = Application(argv[0]), safari = argv[1] === "safari", what = argv[2], out = [];
      if (!app.running()) return "[]";
      const n = app.windows.length;
      for (let k = 0; k < n; k++) {
        try {
          const w = app.windows[k], raw = w.id(), id = String(raw), urls = w.tabs.url();
          let on = 0;
          try { on = safari ? w.currentTab.index() : w.activeTabIndex(); } catch (e) {}
          if (what === "text") {
            const t = w.currentTab;
            return JSON.stringify([{ t: t.name(), u: t.url() || "", x: t.text() || "" }]);
          }
          if (what === "switch") {
            const i = Number(argv[4]);
            if (id !== argv[3]) continue;
            if ((urls[i - 1] || "") !== argv[5]) return "[]";
            try { if (safari) w.miniaturized = false; else w.minimized = false; } catch (e) {}
            if (safari) w.currentTab = w.tabs[i - 1];
            else { try { w.activeTabIndex = i; } catch (e) { w.tabs[i - 1].select(); } }
            try { w.index = 1; } catch (e) {}
            const same = app.windows.byId(raw);
            const now = safari ? same.currentTab : same.activeTab;
            return JSON.stringify([{ u: now.url() || "" }]);
          }
          const names = safari ? w.tabs.name() : w.tabs.title();
          let hidden = false;
          if (!safari) { try { hidden = w.mode() === "incognito"; } catch (e) {} }
          for (let i = 0; i < urls.length; i++)
            out.push({ w: id, i: i + 1, t: names[i] || "", u: urls[i] || "", a: i + 1 === on, p: hidden });
        } catch (e) { if (e.errorNumber === -1743) throw e; }
      }
      return JSON.stringify(out);
    }
    """

    private final class Box: @unchecked Sendable { var data = Data() }

    static func run(_ words: [String], limit: TimeInterval, _ stopped: () -> Bool) -> (text: Data?, error: String, late: Bool) {
        let p = Process(), out = Pipe(), err = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-l", "JavaScript", "-e", source] + words
        p.standardInput = FileHandle.nullDevice; p.standardOutput = out; p.standardError = err
        guard (try? p.run()) != nil else { return (nil, "", false) }
        let box = Box(), wrong = Box(), done = DispatchGroup()
        for (pipe, b) in [(out, box), (err, wrong)] {
            DispatchQueue.global(qos: .userInitiated).async(group: done) { b.data = pipe.fileHandleForReading.readDataToEndOfFile() }
        }
        let end = Date(timeIntervalSinceNow: limit)
        while done.wait(timeout: .now() + 0.03) == .timedOut {
            if stopped() || Date() > end {
                p.terminate()
                if done.wait(timeout: .now() + 1) == .timedOut { kill(p.processIdentifier, SIGKILL) }
                p.waitUntilExit()
                return (nil, "", true)
            }
        }
        p.waitUntilExit()
        return (p.terminationStatus == 0 ? box.data : nil, String(decoding: wrong.data, as: UTF8.self), false)
    }
}
