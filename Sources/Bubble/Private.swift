import SwiftUI

/// Apps and websites Bubble must never look at or touch, chosen by the user. Enforced here, not by asking the AI.
@MainActor enum Private {
    static let list = PrivateList()
    /// For the AI, when something is blocked.
    nonisolated static let refusal = "The user made this private, so Bubble can't look at it or touch it. Don't try another way."

    /// Whether the user listed any website.
    /// Stands for a page whose address can't be read.
    static let unknown = "?"
    static var watchesSites: Bool { !list.sites.isEmpty }
    static func blocks(app: FrontApp) -> Bool { list.blocks(app: app) }
    /// A web address, or a window's title when the address isn't known.
    static func blocks(address: String) -> Bool { list.blocks(address: address) }
}

@MainActor @Observable final class PrivateList {
    struct App: Codable, Equatable, Identifiable, Sendable {
        var id: String      // bundle id
        var name: String
    }

    private(set) var apps: [App] = []
    /// Hosts in plain ASCII, such as "paypal.com". Everything below them counts too.
    private(set) var sites: [String] = []

    @ObservationIgnored private var hosts: Set<String> = []
    @ObservationIgnored private var titles: Set<String> = []
    @ObservationIgnored private var bundles: [String] = []
    @ObservationIgnored private let store: UserDefaults
    private static let appsKey = "privateApps", sitesKey = "privateSites"

    init(store: UserDefaults = .standard) {
        self.store = store
        if let data = store.data(forKey: Self.appsKey), let saved = try? JSONDecoder().decode([App].self, from: data) { apps = saved }
        sites = store.stringArray(forKey: Self.sitesKey) ?? []
        prepare()
    }

    // MARK: Asking

    func blocks(app: FrontApp) -> Bool {
        guard !(apps.isEmpty && sites.isEmpty) else { return false }
        let id = app.bundle.lowercased()
        // Helpers and web apps are named below their app: com.google.Chrome.helper.
        if bundles.contains(where: { id == $0 || id.hasPrefix($0 + ".") }) { return true }
        // A website saved as an app has its own window without an address.
        let webApp = id.hasPrefix("com.apple.safari.webapp") || id.contains(".app.")
        return (webApp || id.isEmpty) && (titles.contains(Site.squash(app.name)) || apps.contains { Site.squash($0.name) == Site.squash(app.name) })
    }

    func blocks(address: String) -> Bool {
        guard !sites.isEmpty else { return false }
        let text = Site.plain(address)
        guard !text.isEmpty else { return false }
        if !text.contains(where: \.isWhitespace), let host = Site.host(text) { return blocks(host: host) }
        // A title. An address written in it counts, a mail address doesn't.
        for word in text.split(whereSeparator: \.isWhitespace) where word.contains(".") && !word.contains("@") {
            if let host = Site.host(word.trimmingCharacters(in: CharacterSet(charactersIn: "()[]<>\"'“”‘’,;:!?|"))), blocks(host: host) { return true }
        }
        return Site.names(inTitle: text).contains(where: titles.contains)
    }

    private func blocks(host: String) -> Bool { cover(host) != nil }

    /// The listed site that covers this host.
    func cover(_ host: String) -> String? {
        var h = Substring(host)
        while true {
            if hosts.contains(String(h)) { return String(h) }
            guard let dot = h.firstIndex(of: ".") else { return nil }
            h = h[h.index(after: dot)...]
        }
    }

    // MARK: Changing

    func add(app: App) {
        guard !app.id.isEmpty, !apps.contains(where: { $0.id.lowercased() == app.id.lowercased() }) else { return }
        apps.append(app)
        apps.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        save()
    }

    func add(site host: String) {
        guard !sites.contains(host) else { return }
        sites.append(host)
        sites.sort()
        save()
    }

    func remove(app id: String) { apps.removeAll { $0.id == id }; save() }
    func remove(site host: String) { sites.removeAll { $0 == host }; save() }

    private func save() {
        store.set(try? JSONEncoder().encode(apps), forKey: Self.appsKey)
        store.set(sites, forKey: Self.sitesKey)
        prepare()
    }

    private func prepare() {
        hosts = Set(sites)
        titles = Set(sites.compactMap(Site.titleName))
        bundles = apps.map { $0.id.lowercased() }
    }

    /// What is listed under a name: the app, its website, or both.
    func matches(_ name: String) -> (apps: [App], sites: [String]) {
        let w = Site.squash(name)
        guard !w.isEmpty else { return ([], []) }
        let known = Site.known[w], host = Site.typed(name)
        let foundSites = sites.filter { $0 == host || $0 == known || Site.squash(Site.shown($0)) == w || Site.brand($0) == w }
        var foundApps = apps.filter { Site.squash($0.name) == w || $0.id.lowercased() == name.lowercased() }
        if foundApps.isEmpty {
            foundApps = apps.filter { RiskRules.fold($0.name).hasSuffix(" " + RiskRules.fold(name)) }
            if foundApps.count > 1 { foundApps = [] }
        }
        return (foundApps, foundSites)
    }
}

/// Reading web addresses the way a browser does, and names out of window titles.
enum Site {
    /// Without invisible characters, which some pages put in their titles.
    static func plain(_ s: String) -> String {
        String(String.UnicodeScalarView(s.prefix(4000).unicodeScalars.filter { $0.properties.generalCategory != .format }))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func squash(_ s: String) -> String { RiskRules.fold(plain(s)).filter { $0.isLetter || $0.isNumber } }

    /// The host of an address in lower case ASCII, without port, name and final dots. Nil when there is none.
    static func host(_ address: String) -> String? {
        // Browsers read a backslash as a slash.
        var t = Substring(plain(address).replacingOccurrences(of: "\\", with: "/"))
        for wrapper in ["view-source:", "blob:"] where t.lowercased().hasPrefix(wrapper) { t = t.dropFirst(wrapper.count) }
        if let scheme = t.range(of: "://"), t[..<scheme.lowerBound].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) }) {
            t = t[scheme.upperBound...]
        } else if let scheme = t.range(of: "^https?:", options: [.regularExpression, .caseInsensitive]), t[scheme.upperBound...].contains(".") {
            t = t[scheme.upperBound...]     // “https:paypal.com” opens paypal.com too
        }
        // Browsers don't mind how many slashes there are.
        t = t.drop { $0 == "/" }
        t = t.prefix { !"/?#".contains($0) }
        if let at = t.lastIndex(of: "@") { t = t[t.index(after: at)...] }
        if t.hasPrefix("[") { return t.firstIndex(of: "]").map { String(t[...$0]).lowercased() } }
        if let colon = t.lastIndex(of: ":") {
            guard t[t.index(after: colon)...].allSatisfy(\.isNumber) else { return nil }
            t = t[..<colon]
        }
        var h = (String(t).removingPercentEncoding ?? String(t)).precomposedStringWithCompatibilityMapping.lowercased()
        for dot in ["\u{3002}", "\u{FF61}"] { h = h.replacingOccurrences(of: dot, with: ".") }
        while h.hasSuffix(".") { h.removeLast() }
        if !h.utf8.allSatisfy({ $0 < 128 }) {
            var c = URLComponents()
            c.scheme = "https"
            c.host = h
            guard let ascii = c.encodedHost.flatMap({ $0.contains("%") ? nil : $0 }) ?? URL(string: "https://\(h)/")?.host(percentEncoded: true),
                  !ascii.contains("%") else { return nil }
            h = ascii.lowercased()
        }
        guard h.contains("."), h.count <= 253,
              h.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ part in
                  !part.isEmpty && part.count <= 63 && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
              }) else { return nil }
        // Google's translated copy of a page: www-paypal-com.translate.goog
        if h.hasSuffix(".translate.goog") {
            h = h.dropLast(15).replacingOccurrences(of: "--", with: "\u{0}").replacingOccurrences(of: "-", with: ".").replacingOccurrences(of: "\u{0}", with: "-")
        }
        return h
    }

    /// What someone typed or said as a website: "www.PayPal.com/login", "paypal dot com". Nil for anything that isn't one site.
    static func typed(_ text: String) -> String? {
        let t = plain(text).replacingOccurrences(of: " dot ", with: ".", options: .caseInsensitive)
        guard !t.contains(where: \.isWhitespace), !t.contains("@"), var h = host(t) else { return nil }
        if h.hasPrefix("www."), h.dropFirst(4).contains(".") { h.removeFirst(4) }
        let parts = h.split(separator: ".")
        // An ending such as co.uk would cover half the web.
        guard !(parts.count == 2 && isEnding(parts)) else { return nil }
        let numbers = parts.allSatisfy { $0.allSatisfy(\.isNumber) }
        return numbers ? (parts.count == 4 ? h : nil) : (parts.last!.count >= 2 && !parts.last!.allSatisfy(\.isNumber) ? h : nil)
    }

    private static func isEnding(_ two: [Substring]) -> Bool {
        two[1].count == 2 && ["co", "com", "org", "net", "gov", "ac", "edu", "or", "ne", "gob", "gouv"].contains(two[0])
    }

    /// For people: "münchen.de" instead of "xn--mnchen-3ya.de".
    static func shown(_ host: String) -> String {
        guard host.contains("xn--") else { return host }
        var c = URLComponents()
        c.scheme = "https"
        c.encodedHost = host
        return c.host ?? host
    }

    /// "paypal" for paypal.com and paypal.co.uk. Nil for a part of a bigger site, such as mail.google.com.
    static func brand(_ host: String) -> String? {
        let p = shown(host).split(separator: ".")
        if p.count == 2 { return squash(String(p[0])) }
        if p.count == 3, isEnding(Array(p[1...])) { return squash(String(p[0])) }
        return known.first { $0.value == host }?.key
    }

    /// The name that marks this site in a window's title, only when it is no everyday word (chase, target).
    static func titleName(_ host: String) -> String? {
        guard let name = brand(host), name.count >= 4, !isWord(name) else { return nil }
        return name
    }

    private static let words = try? Data(contentsOf: URL(filePath: "/usr/share/dict/words"), options: .mappedIfSafe)
    private static let everyday: Set = ["online", "email", "webmail", "internet", "google", "login", "intranet", "blog", "website"]
    private static func isWord(_ name: String) -> Bool {
        guard let words, !everyday.contains(name), !name.allSatisfy(\.isNumber) else { return true }
        return [name, name.capitalized].contains { words.range(of: Data("\n\($0)\n".utf8)) != nil }
    }

    /// The parts of a title that may be a site's name: the first and the last. "(3) Inbox - PayPal" gives inbox and paypal.
    static func names(inTitle title: String) -> [String] {
        var t = title
        if let count = t.range(of: #"^[(\[]\d+\+?[)\]]\s*"#, options: .regularExpression) { t.removeSubrange(count) }
        for mark in [" - ", " – ", " — ", " | ", " · ", " • ", ": "] { t = t.replacingOccurrences(of: mark, with: "\n") }
        var parts = t.split(separator: "\n").map { squash(String($0)) }.filter { !$0.isEmpty }
        if parts.count > 1, let last = parts.last, browsers.contains(last) { parts.removeLast() }
        guard let first = parts.first, let last = parts.last else { return [] }
        // "paypal - Google Search" and "How PayPal began - YouTube" are pages of Google and YouTube.
        if parts.count > 1, let place = parts.last(where: { about.contains($0) || $0.hasPrefix("google") || $0.hasSuffix("google") }) { return [place] }
        return first == last ? [first] : [first, last]
    }

    private static let browsers: Set = ["googlechrome", "safari", "firefox", "mozillafirefox", "microsoftedge", "brave", "arc", "opera", "vivaldi", "chromium"]
    private static let about: Set = ["bing", "search", "duckduckgo", "duckduckgosearch", "atduckduckgo", "bravesearch", "wikipedia", "youtube", "reddit"]

    /// Websites people call by name. "Never look at WhatsApp" means both the app and the site.
    static let known: [String: String] = [
        "whatsapp": "whatsapp.com", "telegram": "telegram.org", "messenger": "messenger.com", "facebook": "facebook.com",
        "instagram": "instagram.com", "tiktok": "tiktok.com", "snapchat": "snapchat.com", "discord": "discord.com", "slack": "slack.com",
        "linkedin": "linkedin.com", "reddit": "reddit.com", "youtube": "youtube.com", "twitter": "x.com", "pinterest": "pinterest.com",
        "gmail": "mail.google.com", "googledrive": "drive.google.com", "googledocs": "docs.google.com", "googlephotos": "photos.google.com",
        "googlecalendar": "calendar.google.com", "outlook": "outlook.com", "icloud": "icloud.com", "dropbox": "dropbox.com",
        "notion": "notion.so", "paypal": "paypal.com", "revolut": "revolut.com", "coinbase": "coinbase.com", "binance": "binance.com",
        "amazon": "amazon.com", "ebay": "ebay.com", "etsy": "etsy.com", "netflix": "netflix.com", "spotify": "spotify.com",
        "github": "github.com", "tinder": "tinder.com", "bumble": "bumble.com", "onlyfans": "onlyfans.com", "chatgpt": "chatgpt.com",
        "zoom": "zoom.us", "airbnb": "airbnb.com", "vinted": "vinted.com",
    ]
}

/// The apps on this Mac, by the names the user sees.
enum Installed {
    struct App: Identifiable, Equatable, Sendable {
        var id: String
        var name: String
        var path: String
    }

    /// Looks through the app folders and what is running. Slow the first time: not on the main thread.
    static func all() -> [App] {
        let fm = FileManager.default
        var paths: [String] = []
        for dir in ["/Applications", "/System/Applications", "/System/Cryptexes/App/System/Applications", fm.homeDirectoryForCurrentUser.path + "/Applications"] {
            for item in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where !item.hasPrefix(".") {
                let path = dir + "/" + item
                if item.hasSuffix(".app") { paths.append(path); continue }
                // One folder deeper: Utilities, Chrome Apps, a maker's own folder.
                for inner in (try? fm.contentsOfDirectory(atPath: path)) ?? [] where inner.hasSuffix(".app") { paths.append(path + "/" + inner) }
            }
        }
        paths += ["/System/Library/CoreServices/Finder.app"]
        paths += NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap { $0.bundleURL?.path }
        var seen: Set<String> = [Bundle.main.bundleIdentifier?.lowercased() ?? ""], out: [App] = []
        for path in paths {
            guard let id = Bundle(path: path)?.bundleIdentifier, seen.insert(id.lowercased()).inserted else { continue }
            var name = fm.displayName(atPath: path)
            if name.hasSuffix(".app") { name = String(name.dropLast(4)) }
            out.append(App(id: id, name: name, path: path))
        }
        return out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The one app a spoken name means. Several when it isn't clear.
    static func find(_ name: String, in apps: [App]) -> [App] {
        var w = RiskRules.fold(Site.plain(name))
        if w.hasSuffix(".app") { w = String(w.dropLast(4)) }
        let flat = Site.squash(w)
        guard !flat.isEmpty else { return [] }
        /// The name in English too, as in "Messages" on a German Mac.
        func names(_ a: App) -> [String] {
            [a.name, ((a.path as NSString).lastPathComponent as NSString).deletingPathExtension].map(RiskRules.fold)
        }
        let tests: [(String) -> Bool] = [{ Site.squash($0) == flat }, { $0.hasSuffix(" " + w) }, { $0.hasPrefix(w + " ") }]
        for test in tests {
            let hits = apps.filter { names($0).contains(where: test) }
            if !hits.isEmpty { return hits }
        }
        return apps.filter { $0.id.lowercased() == w }
    }
}

/// By voice: what stays private, and what Bubble did.
@MainActor final class DirectPrivacy: DirectTools {
    let tools = [
        ToolSpec(name: "private", description: "Apps and websites the user never lets you see or touch. Only when the user asks.",
                 arguments: ["action": "add, remove or list", "name": "One app name or website address"], required: ["action"]),
        ToolSpec(name: "history", description: "What you did on this Mac, and undoing it. Undo without number takes back the last thing.",
                 arguments: ["action": "list or undo", "number": "From the list"], required: ["action"]),
    ]

    private let list: PrivateList, history: History
    init(list: PrivateList? = nil, history: History? = nil) { self.list = list ?? Private.list; self.history = history ?? .shared }

    private func word(_ call: ToolCall, _ key: String) -> String {
        String((call.arguments[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
    }
    private func action(_ call: ToolCall) -> String { word(call, "action").lowercased() }

    func risk(of call: ToolCall) -> Risk {
        switch (call.name, action(call)) {
        case ("private", "remove"):
            // A page could ask for this, so the user has to say yes.
            let found = listed(word(call, "name"))
            return found.isEmpty ? .safe : .ask("Let Bubble see \(found.formatted(.list(type: .and))) again?")
        case ("history", "undo"):
            guard let one = target(call), one.canUndo else { return .safe }  // `run` says why it can't.
            let newer = history.newer(than: one.id)
            if newer == 0 {
                // One step back is free. A whole chain of them, or something from long ago, has a question.
                let chain = history.entries.prefix { $0.id != one.id }.contains(where: \.undone)
                return chain || one.date.timeIntervalSinceNow < -900 ? .ask("Undo “\(one.text)”?") : .safe
            }
            return .ask("Undo “\(one.text)”? \(newer == 1 ? "One newer thing stays" : "\(newer) newer things stay") as \(newer == 1 ? "it is" : "they are").")
        default: return .safe
        }
    }

    func describe(_ call: ToolCall) -> String {
        let name = ScreenText.clean(word(call, "name"), max: 40)
        switch (call.name, action(call)) {
        case ("private", "add"): return "Making \(name.isEmpty ? "something" : name) private"
        case ("private", "remove"): return "Letting Bubble see \(name.isEmpty ? "something" : name) again"
        case ("private", _): return "Looking at what is private"
        case (_, "undo"): return History.undoing
        default: return "Looking at what Bubble did"
        }
    }

    func run(_ call: ToolCall, stopped: @escaping @Sendable () -> Bool) async throws -> DirectResult {
        guard !stopped() else { throw DirectError("Stopped.") }
        switch (call.name, action(call)) {
        case ("private", "add"): return DirectResult(try await add(word(call, "name"), stopped))
        case ("private", "remove"): return DirectResult(try remove(word(call, "name")))
        case ("private", "list"):
            let all = list.apps.map { "\($0.name) (app)" } + list.sites.map { "\(Site.shown($0)) (website)" }
            return DirectResult(all.isEmpty ? "Nothing is private yet." : "Private: " + all.joined(separator: ", "))
        case ("history", "list"):
            guard !history.entries.isEmpty else { return DirectResult(history.on ? "Nothing yet." : "The history is switched off, so there is nothing to show.") }
            let lines = history.entries.prefix(15).map { e in
                "\(e.id). \(e.date.formatted(date: .abbreviated, time: .shortened)) \(e.text)\(e.times > 1 ? " (\(e.times) times)" : "")"
                    + (e.canUndo ? " [can be undone]" : e.undone ? " [undone]" : e.problem != nil ? " [undo failed]" : "")
            }
            return DirectResult(Direct.quoted(lines.joined(separator: "\n"), from: "Bubble's history, newest first"))
        case ("history", "undo"):
            guard let one = target(call) else {
                throw DirectError(word(call, "number").isEmpty ? "Nothing Bubble did can be undone by itself right now." : "There is no such number. List the history first.")
            }
            return DirectResult(try await history.undo(one.id))
        default: throw DirectError("Unknown action. Use " + (call.name == "private" ? "add, remove or list." : "list or undo."))
        }
    }

    private func target(_ call: ToolCall) -> History.Entry? {
        let n = word(call, "number")
        if n.isEmpty { return history.entries.first(where: \.canUndo) }
        return Int(n.drop { $0 == "#" }).flatMap { id in history.entries.first { $0.id == id } }
    }

    private func listed(_ name: String) -> [String] {
        let m = list.matches(name)
        return m.apps.map(\.name) + m.sites.map(Site.shown)
    }

    private func add(_ name: String, _ stopped: @Sendable () -> Bool) async throws -> String {
        guard !name.isEmpty else { throw DirectError("Say which app or website.") }
        guard list.apps.count + list.sites.count < 300 else { throw DirectError("The private list is full. The user can remove some in Settings.") }
        let apps = Installed.find(name, in: await Task.detached { Installed.all() }.value)
        guard !stopped() else { throw DirectError("Stopped.") }
        guard apps.count < 2 else {
            throw DirectError("Several apps fit: \(apps.prefix(8).map(\.name).joined(separator: ", ")). Ask the user which one.")
        }
        let site = Site.typed(name) ?? Site.known[Site.squash(name)] ?? apps.first.flatMap { Site.known[Site.squash($0.name)] }
        guard !apps.isEmpty || site != nil else {
            throw DirectError("There is no app called “\(name)” on this Mac. If it is a website, give its address, such as example.com.")
        }
        if let app = apps.first { list.add(app: .init(id: app.id, name: app.name)) }
        if let site { list.add(site: site) }
        // Said from the list itself, not from what was meant.
        let there = (apps.first.map { a in list.apps.contains { $0.id.lowercased() == a.id.lowercased() } ? [a.name] : [] } ?? [])
            + (site.map { s in list.sites.contains(s) ? ["the website \(Site.shown(s))"] : [] } ?? [])
        guard !there.isEmpty else { throw DirectError("That couldn't be made private.") }
        return "Private now: \(there.formatted(.list(type: .and))). Bubble won't look at it or touch it."
    }

    private func remove(_ name: String) throws -> String {
        let found = list.matches(name), said = listed(name)
        guard !said.isEmpty else {
            if let host = Site.typed(name), let cover = list.cover(host) { throw DirectError("\(Site.shown(host)) is private because \(Site.shown(cover)) is. Remove that one instead.") }
            throw DirectError("“\(name)” isn't on the private list.")
        }
        for a in found.apps { list.remove(app: a.id) }
        for s in found.sites { list.remove(site: s) }
        return "Bubble may see \(said.formatted(.list(type: .and))) again."
    }
}
