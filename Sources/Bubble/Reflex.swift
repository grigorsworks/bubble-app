import AppKit

/// The fast path: commands whose meaning is certain are decided here, on this Mac, in well under a millisecond.
/// Everything else gives nil and goes to the AI. A wrong action is far worse than a slow one, so a command must
/// match from its first word to its last; one word too many and it is the AI's.
///
/// Nothing is run here. The calls go through `Hands.risk` and the approval like those of the AI.
@MainActor
final class Reflex {
    private let hands: Hands
    /// Bundle ID of the app in front. What a shortcut does depends on it.
    private let front: () -> String?
    /// How a name is said, without spaces, to the app's exact name. Nil when two apps share it.
    private var apps: [String: String?] = [:]
    private var scanned = ContinuousClock.now
    private var scanning = false
    /// Bubble's timers that are running now.
    private let timers: () -> [Timers.One]

    init(hands: Hands) {
        self.hands = hands
        timers = { Timers.shared.running }
        front = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
        apps = Self.index(Self.installed())
    }

    /// For tests: a fixed set of apps, a fixed app in front and fixed timers.
    init(hands: Hands, apps: [String], timers: @escaping () -> [Timers.One] = { [] }, front: @escaping () -> String?) {
        self.hands = hands
        self.timers = timers
        self.front = front
        self.apps = Self.index(apps)
        scanning = true
    }

    // MARK: What the app calls

    /// The whole request, once it is final. `screen` is the screen as text, when it was read.
    func match(_ text: String, screen: String?) -> [ToolCall]? {
        rescan()
        guard text.count <= 400, let said = Said(text), let calls = decide(said, screen) ?? several(text) else { return nil }
        // An app the user keeps private: nothing that acts inside it, also not its keys and tabs.
        if Self.isPrivate(screen), !calls.allSatisfy({ ["open_app", "open_url", "timer"].contains($0.name) || $0.name == "mac" && $0.arguments["do"] != "window" }) { return nil }
        return calls
    }

    /// Instead of the screen there is one line then, from `MacHands.screenText`.
    private static func isPrivate(_ screen: String?) -> Bool {
        guard let screen, screen.hasPrefix("App: ") else { return false }
        return screen.prefix { !$0.isNewline }.contains(". The user told Bubble to stay out")
    }

    /// “Dark mode, volume 20 and open Notes”: when every part by itself is certain and needs no look at the screen, all of it is done at once.
    /// One part that isn't, and the whole request is the AI's.
    private func several(_ text: String) -> [ToolCall]? {
        let whole = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard whole.range(of: "[\\n\"“”„]|https?:", options: .regularExpression) == nil else { return nil }
        let cut = whole.replacingOccurrences(of: "(,|;| and| und)+( and| und)?( then| dann| also)?[, ]+|,? then ", with: "\n", options: [.regularExpression, .caseInsensitive])
        let parts = cut.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard (2...6).contains(parts.count) else { return nil }
        var calls: [ToolCall] = []
        for part in parts {
            guard let said = Said(part), let one = decide(said, nil), one.count == 1, ["open_app", "open_url", "mac", "timer"].contains(one[0].name),
                  !["play_pause", "next", "previous", "window", "hide_others"].contains(one[0].arguments["do"] ?? "") else { return nil }
            calls += one
        }
        // The same thing twice, such as two timers, may be a correction.
        guard Set(calls.map { $0.name + ($0.arguments["do"] ?? $0.arguments["name"] ?? "") }).count == calls.count else { return nil }
        // On and off in one breath means something else.
        let states = Set(calls.compactMap { $0.arguments["do"] })
        guard !states.isSuperset(of: ["mute", "unmute"]), !states.isSuperset(of: ["dark", "light"]) else { return nil }
        return calls
    }

    private func decide(_ said: Said, _ screen: String?) -> [ToolCall]? {
        if let calls = closing(said, screen) { return calls.allSatisfy(fits) ? calls : nil }
        if let game = playing(said, screen) { return game }
        guard let found = typing(said, screen) ?? mac(said, screen) ?? timing(said) ?? searching(said, screen) ?? opening(said) ?? scrolling(said)
                ?? keys(said, screen) ?? window(said, screen) ?? clicking(said, screen),
              fits(found) else { return nil }
        return [found]
    }

    /// Speech that may still go on. `quiet` is how long the speaker has been silent, in seconds.
    /// Only opening and switching are started early: they are harmless, and still the right first step
    /// when more follows after all. Words alone can never show that a sentence is over, so a pause is needed.
    func matchPartial(_ text: String, screen: String?, quiet: Double) -> [ToolCall]? {
        guard quiet >= Self.pause, let calls = match(text, screen: screen), calls.count == 1,
              calls.allSatisfy({ $0.name == "open_app" || $0.name == "open_url" }) else { return nil }
        // "Open Google" can still become "open Google Maps".
        guard let said = Said(text), let name = said.after(Self.openers) ?? said.after(Self.germanOpeners) else { return nil }
        let heard = Self.squash(Self.bare(name))
        let longer = { (other: String) in other.count > heard.count && other.hasPrefix(heard) }
        if apps.keys.contains(where: longer) || Self.sites.keys.contains(where: { longer(Self.squash($0)) })
            || Self.moreSites.keys.contains(where: { longer(Self.squash($0)) }) { return nil }
        return calls
    }

    /// Stopping is not a tool: call `Hands.stopEverything` when this is true, also on partial speech.
    static func isStop(_ text: String) -> Bool {
        guard let said = Said(text) else { return false }
        return stops.contains(said.words.joined(separator: " "))
    }

    static let pause = 0.35

    // MARK: The words

    /// The request in small letters, without politeness around it.
    private struct Said {
        /// As it was said, for dictation.
        let original: String
        let words: [String]
        /// How many polite words were dropped from the start.
        private(set) var skipped = 0

        init?(_ text: String) {
            original = text.trimmingCharacters(in: .whitespacesAndNewlines)
            var s = original.lowercased().replacingOccurrences(of: "’", with: "'")
            // Trailing off is not a finished command.
            guard !s.isEmpty, !s.hasSuffix("..."), !s.hasSuffix("…") else { return nil }
            let question = s.hasSuffix("?")
            while let last = s.last, ".!?,".contains(last) { s.removeLast() }
            // Commas mean nothing in "Bubble, open Notes, please". Other marks stay, so two sentences never match.
            var w = s.replacingOccurrences(of: ",", with: " ").split(whereSeparator: \.isWhitespace).map(String.init)

            var asked = false
            var found = true
            while found {
                found = false
                for lead in Reflex.leads where w.count > lead.count && Array(w.prefix(lead.count)) == lead {
                    if lead.contains("you") || lead.contains("du") { asked = true }
                    w.removeFirst(lead.count)
                    skipped += lead.count
                    found = true
                    break
                }
            }
            found = true
            while found {
                found = false
                for tail in Reflex.tails where w.count > tail.count && Array(w.suffix(tail.count)) == tail {
                    w.removeLast(tail.count)
                    found = true
                    break
                }
            }
            // "Can you open Notes?" is a request. "Open Notes?" is not certain.
            guard !w.isEmpty, !question || asked else { return nil }
            words = w
        }

        /// What follows the first of these that the request starts with.
        func after(_ starts: [[String]]) -> [String]? {
            for start in starts where words.count > start.count && Array(words.prefix(start.count)) == start {
                return Array(words.dropFirst(start.count))
            }
            return nil
        }
    }

    private static func phrases(_ list: String...) -> [[String]] {
        list.map { $0.split(separator: " ").map(String.init) }.sorted { $0.count > $1.count }
    }

    private static let leads = phrases("hey bubble", "ok bubble", "okay bubble", "bubble", "please", "um", "uh", "ok", "okay",
                                       "can you", "could you", "would you", "will you", "can you please", "could you please",
                                       "bitte", "kannst du", "könntest du", "kannst du bitte", "könntest du bitte")
    private static let tails = phrases("please", "for me", "now", "right now", "thanks", "thank you", "real quick",
                                       "bitte", "danke", "jetzt")
    private static let stops: Set = ["stop", "stop it", "stop that", "stop now", "stop stop", "stop stop stop", "wait stop", "no stop",
                                     "cancel", "cancel that"]
    private static let openers = phrases("open", "open up", "launch", "switch to", "switch over to", "bring up", "pull up",
                                         "go to", "take me to", "opun", "oben")
    private static let germanOpeners = phrases("öffne", "öffne mal", "öffne bitte", "geh zu", "gehe zu", "geh auf", "gehe auf", "wechsle zu", "wechsel zu")

    private static func squash(_ s: String) -> String { String(s.filter { $0.isLetter || $0.isNumber }) }
    private static func squash(_ w: [String]) -> String { squash(w.joined()) }

    /// "The Notes app" is "notes".
    private static func bare(_ words: [String]) -> [String] {
        var w = words
        if w.count > 1, ["the", "my"].contains(w[0]) { w.removeFirst() }
        if w.count > 1, ["app", "application", "website", "site"].contains(w.last!) { w.removeLast() }
        return w
    }

    // MARK: Apps and sites

    /// "Play 2048": the game program starts without asking the AI. When the game isn't open, its page comes first.
    /// The screen decides, so without it there is no match yet.
    private func playing(_ said: Said, _ screen: String?) -> [ToolCall]? {
        guard let rest = said.after([["play"], ["play", "the"], ["play", "a", "game", "of"]]), let game = Game.exactly(rest.joined(separator: " ")),
              let screen else { return nil }
        let go = call("play", ["game": game.rawValue])
        if let title = Self.windowTitle(screen), Game.shown(in: title) == game { return [go] }
        let pages: [Game: String] = [.g2048: "https://play2048.co", .aim: "https://humanbenchmark.com/tests/aim", .reaction: "https://humanbenchmark.com/tests/reactiontime",
                                     .sequence: "https://humanbenchmark.com/tests/sequence", .visual: "https://humanbenchmark.com/tests/memory",
                                     .chimp: "https://humanbenchmark.com/tests/chimp", .number: "https://humanbenchmark.com/tests/number-memory",
                                     .typing: "https://humanbenchmark.com/tests/typing"]
        return pages[game].map { [call("open_url", ["url": $0]), go] }
    }

    /// From the first line of the screen text: App: Safari, window "2048"
    nonisolated static func windowTitle(_ screen: String) -> String? {
        let line = screen.prefix { !$0.isNewline }
        guard let from = line.range(of: ", window \""), let to = line.lastIndex(of: "\""), from.upperBound <= to else { return nil }
        return String(line[from.upperBound..<to])
    }

    private func opening(_ said: Said) -> ToolCall? {
        guard var name = said.after(Self.openers) else { return germanOpening(said) }
        // Speech to text sometimes doubles a word: "open open the notes".
        if name.first == "open" { name.removeFirst() }
        // "Go to messages" is often a part of the page in front, not the app.
        let going = said.words[0] == "go" || said.words[0] == "take"
        let kind = name.last ?? ""
        let core = Self.bare(name)
        guard !core.isEmpty, core.count <= 5 else { return nil }
        // "Go to read it" is no website.
        if going, core == ["read", "it"] { return nil }
        let isApp = kind == "app" || kind == "application"
        let isSite = kind == "site" || kind == "website"
        let spoken = core.joined(separator: " ")
        let heard = Self.squash(core)

        if !isSite, let app = app(heard), isApp || !(going || Self.vague.contains(heard)) {
            return call("open_app", ["name": app])
        }
        guard !isApp else { return nil }
        let site = Self.sites[Self.misheardSites[spoken] ?? spoken] ?? Self.byHost[spoken.replacingOccurrences(of: " dot ", with: ".")]
            ?? Self.moreSites[spoken] ?? Self.moreByHost[spoken.replacingOccurrences(of: " dot ", with: ".")]
        return site.map { call("open_url", ["url": $0]) }
    }

    /// "Öffne Safari", "mach die Notizen auf", "kannst du YouTube öffnen".
    private func germanOpening(_ said: Said) -> ToolCall? {
        var name: [String]
        if let rest = said.after(Self.germanOpeners) { name = rest }
        else if let rest = said.after([["mach"], ["mache"]]), rest.count > 1, rest.last == "auf" { name = Array(rest.dropLast()) }
        else if said.skipped > 0, said.words.count > 1, ["öffnen", "aufmachen"].contains(said.words.last!) { name = Array(said.words.dropLast()) }
        else { return nil }
        let going = said.words[0].hasPrefix("geh")
        if name.count > 1, name[0] == "mal" || name[0] == "bitte" { name.removeFirst() }
        if name.count > 1, ["der", "die", "das", "den", "dem", "zur", "meine", "meinen", "mein"].contains(name[0]) { name.removeFirst() }
        let isApp = name.count > 1 && ["app", "programm"].contains(name.last!)
        if name.count > 1, ["app", "programm", "seite", "website", "webseite"].contains(name.last!) { name.removeLast() }
        guard name.count <= 4 else { return nil }
        let spoken = name.joined(separator: " "), heard = Self.squash(name)
        if let app = Self.germanApps[heard].flatMap({ apps[$0] ?? nil }) ?? app(heard), isApp || !(going || Self.vague.contains(heard)) {
            return call("open_app", ["name": app])
        }
        guard !isApp else { return nil }
        let site = Self.misheardSites[spoken] ?? spoken, host = spoken.replacingOccurrences(of: " punkt ", with: ".")
        return (Self.sites[site] ?? Self.byHost[host] ?? Self.moreSites[site] ?? Self.moreByHost[host]).map { call("open_url", ["url": $0]) }
    }

    /// Only for opening. "Nachrichten" is left out: it is the news as well as Messages.
    private static let germanApps = ["notizen": "notes", "kalender": "calendar", "rechner": "calculator", "taschenrechner": "calculator", "karten": "maps",
                                     "erinnerungen": "reminders", "kontakte": "contacts", "fotos": "photos", "musik": "music",
                                     "systemeinstellungen": "systemsettings"]

    /// "Close Chrome", "quit Notes and Safari", "close this tab", "close the Google site". Every part must be certain.
    private func closing(_ said: Said, _ screen: String?) -> [ToolCall]? {
        guard let rest = said.after([["close", "down"], ["close", "out"], ["close"], ["quit"]]) else { return nil }
        let quits = said.words[0] == "quit"
        var tabs: [ToolCall] = [], quit: [ToolCall] = []
        for part in rest.split(separator: "and", omittingEmptySubsequences: false).map(Array.init) {
            guard !part.isEmpty, part.count <= 5 else { return nil }
            let all = part.joined(separator: " ")
            if ["window", "this window", "the window"].contains(all), !quits { tabs.append(call("close", ["what": "window"])); continue }
            if ["tab", "this tab", "the tab"].contains(all), !quits {
                guard browsing(screen) else { return nil }
                tabs.append(call("close", ["what": "tab"])); continue
            }
            let core = Self.bare(part), kind = part.last ?? "", heard = Self.squash(core), spoken = core.joined(separator: " ")
            let isApp = ["app", "application"].contains(kind), isSite = ["site", "website", "tab", "page"].contains(kind)
            if !isSite, let app = app(heard), isApp || !Self.vague.contains(heard) { quit.append(call("close", ["what": "app", "name": app])); continue }
            guard !isApp, !quits else { return nil }
            let name = ["tab", "page"].contains(kind) && core.count > 1 ? core.dropLast().joined(separator: " ") : spoken
            let site = Self.misheardSites[name] ?? name
            if Self.sites[site] != nil { tabs.append(call("close", ["what": "tab", "name": site])) }
            else if let known = Self.byHost[name.replacingOccurrences(of: " dot ", with: ".")], let short = Self.sites.first(where: { $0.value == known })?.key {
                tabs.append(call("close", ["what": "tab", "name": short]))
            } else { return nil }
        }
        // Pages first: quitting their browser would take them along.
        return tabs + quit
    }

    private func app(_ heard: String) -> String? {
        if let exact = apps[heard] { return exact }
        guard let meant = Self.misheardApps[heard], let app = apps[meant] else { return nil }
        return app
    }

    /// Names that also mean something else: only with the word "app" after them.
    private static let vague: Set = ["home", "phone", "tips", "games", "apps", "preview", "screenshot", "stocks", "news",
                                     "settings", "siri", "bubble", "magnifier", "console", "tv", "clock", "shortcuts", "passwords"]

    /// Only slips that can't be another word someone would mean. Close spellings are not guessed:
    /// "contracts" is one letter away from "contacts".
    private static let misheardApps: [String: String] = [
        "chrome": "googlechrome", "googlecrome": "googlechrome", "crome": "googlechrome", "googlechrom": "googlechrome",
        "safary": "safari", "suffari": "safari", "saffari": "safari", "calender": "calendar", "calculater": "calculator",
        "imessage": "messages", "imessages": "messages", "applemusic": "music", "applenotes": "notes", "applemail": "mail",
        "applemaps": "maps", "systemsetting": "systemsettings", "systempreferences": "systemsettings",
        "macsettings": "systemsettings", "vscode": "visualstudiocode", "word": "microsoftword", "excel": "microsoftexcel",
        "powerpoint": "microsoftpowerpoint", "xcodes": "xcode", "excode": "xcode", "quicktime": "quicktimeplayer",
        "facetimes": "facetime", "finda": "finder"]

    private static let sites: [String: String] = [
        "google": "https://www.google.com", "youtube": "https://www.youtube.com", "gmail": "https://mail.google.com",
        "google maps": "https://maps.google.com", "google docs": "https://docs.google.com",
        "google drive": "https://drive.google.com", "google calendar": "https://calendar.google.com",
        "google sheets": "https://sheets.google.com", "github": "https://github.com",
        "wikipedia": "https://www.wikipedia.org", "reddit": "https://www.reddit.com", "twitter": "https://x.com",
        "facebook": "https://www.facebook.com", "instagram": "https://www.instagram.com",
        "netflix": "https://www.netflix.com", "amazon": "https://www.amazon.com", "linkedin": "https://www.linkedin.com",
        "chatgpt": "https://chatgpt.com", "twitch": "https://www.twitch.tv", "tiktok": "https://www.tiktok.com",
        "spotify": "https://open.spotify.com", "ebay": "https://www.ebay.com", "pinterest": "https://www.pinterest.com",
        "stack overflow": "https://stackoverflow.com", "hacker news": "https://news.ycombinator.com",
        "whatsapp web": "https://web.whatsapp.com"]
    /// Only for opening: `closing` doesn't know these.
    private static let moreSites: [String: String] = [
        "bing": "https://www.bing.com", "duckduckgo": "https://duckduckgo.com", "duck duck go": "https://duckduckgo.com", "yahoo": "https://www.yahoo.com",
        "google translate": "https://translate.google.com", "google photos": "https://photos.google.com", "google news": "https://news.google.com",
        "google slides": "https://slides.google.com", "google meet": "https://meet.google.com", "google keep": "https://keep.google.com",
        "claude": "https://claude.ai", "perplexity": "https://www.perplexity.ai", "notion": "https://www.notion.so", "figma": "https://www.figma.com",
        "canva": "https://www.canva.com", "discord": "https://discord.com/app", "dropbox": "https://www.dropbox.com", "imdb": "https://www.imdb.com",
        "etsy": "https://www.etsy.com", "duolingo": "https://www.duolingo.com", "airbnb": "https://www.airbnb.com", "ikea": "https://www.ikea.com",
        "soundcloud": "https://soundcloud.com", "vimeo": "https://vimeo.com", "trello": "https://trello.com", "deepl": "https://www.deepl.com",
        "product hunt": "https://www.producthunt.com", "hugging face": "https://huggingface.co", "disney plus": "https://www.disneyplus.com",
        "new york times": "https://www.nytimes.com", "cnn": "https://www.cnn.com", "bbc": "https://www.bbc.com", "tagesschau": "https://www.tagesschau.de"]
    private static let moreByHost: [String: String] = Dictionary(moreSites.values.compactMap { url in
        URL(string: url)?.host().map { ($0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0, url) }
    }, uniquingKeysWith: { first, _ in first })
    private static let misheardSites = [
        "you tube": "youtube", "u tube": "youtube", "g mail": "gmail", "git hub": "github", "chat gpt": "chatgpt",
        "chat g p t": "chatgpt", "tik tok": "tiktok", "linked in": "linkedin", "net flix": "netflix", "read it": "reddit",
        "stackoverflow": "stack overflow", "insta gram": "instagram", "face book": "facebook", "wiki pedia": "wikipedia"]
    /// "youtube.com" to its address.
    private static let byHost: [String: String] = Dictionary(uniqueKeysWithValues: sites.values.compactMap { url in
        URL(string: url)?.host().map { ($0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0, url) }
    })

    private static func index(_ names: [String]) -> [String: String?] {
        var all: [String: String?] = [:]
        for name in Set(names) {
            let key = squash(name.lowercased())
            guard !key.isEmpty else { continue }
            // Two apps with one name: the AI may ask which.
            if let other = all[key], other != name { all[key] = .some(nil) } else { all[key] = name }
        }
        return all
    }

    /// Names only; nothing is opened or read.
    nonisolated private static func installed() -> [String] {
        let files = FileManager.default
        let folders = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
                       NSHomeDirectory() + "/Applications"]
        return ["Finder"] + folders.flatMap { folder in
            ((try? files.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) }
        }
    }

    /// Notices new apps, without ever making a command wait.
    private func rescan() {
        guard !scanning, ContinuousClock.now - scanned > .seconds(60) else { return }
        scanning = true
        Task {
            let names = await Task.detached(priority: .utility) { Self.installed() }.value
            apps = Self.index(names)
            scanned = .now
            scanning = false
        }
    }

    // MARK: The Mac itself

    /// Whole sentences only. Left to the AI: play and pause, which is one key that may start music by mistake,
    /// "turn it down", where "it" may be the light, and "next" alone.
    private static let macWords: [String: [String: String]] = {
        var all: [String: [String: String]] = [:]
        func add(_ what: String, _ value: String?, _ said: String...) {
            for s in said { all[s] = value.map { ["do": what, "value": $0] } ?? ["do": what] }
        }
        add("volume", "up", "volume up", "turn up the volume", "turn the volume up", "turn the volume up a bit", "turn up the volume a bit", "raise the volume", "increase the volume", "louder", "make it louder",
            "a bit louder", "a little louder", "lauter", "mach lauter", "mach es lauter", "mach mal lauter", "etwas lauter", "ein bisschen lauter", "lautstärke hoch", "lautstärke erhöhen", "erhöhe die lautstärke")
        add("volume", "down", "volume down", "turn down the volume", "turn the volume down", "turn the volume down a bit", "turn down the volume a bit", "lower the volume", "decrease the volume", "quieter",
            "make it quieter", "a bit quieter", "a little quieter", "leiser", "mach leiser", "mach es leiser", "mach mal leiser", "etwas leiser", "ein bisschen leiser", "lautstärke runter", "lautstärke verringern", "verringere die lautstärke")
        add("mute", nil, "mute the sound", "mute the volume", "mute my mac", "mute the mac", "mute my computer", "turn the sound off", "turn off the sound", "ton aus", "ton ausschalten", "schalte den ton aus",
            "schalt den ton aus", "mach den ton aus")
        add("unmute", nil, "unmute the sound", "unmute the volume", "unmute my mac", "unmute the mac", "unmute my computer", "turn the sound on", "turn on the sound", "turn the sound back on", "ton an", "ton ein",
            "ton einschalten", "schalte den ton ein", "schalt den ton ein", "schalte den ton an", "mach den ton an")
        add("next", nil, "next song", "next track", "the next song", "the next track", "play the next song", "play the next track", "skip this song", "skip this track", "skip the song", "skip to the next song",
            "skip to the next track", "go to the next song", "nächstes lied", "nächster song", "nächster titel", "das nächste lied", "spiel das nächste lied", "nächsten song")
        add("previous", nil, "previous song", "previous track", "the previous song", "the previous track", "play the previous song", "play the previous track", "go back to the previous song", "go to the previous song",
            "voriges lied", "vorheriges lied", "vorheriger song", "vorheriger titel", "das vorherige lied", "spiel das vorherige lied")
        for (mode, german) in [("dark", "dunkel"), ("light", "hell")] {
            add(mode, nil, "\(mode) mode", "switch to \(mode) mode", "turn on \(mode) mode", "turn \(mode) mode on", "enable \(mode) mode", "go to \(mode) mode", "change to \(mode) mode", "put my mac in \(mode) mode",
                "\(german)er modus", "\(german)modus", "\(mode)mode", "wechsle in den \(german)en modus", "schalte den \(german)en modus ein", "schalte den \(german)modus ein", "mach den \(german)modus an", "\(german)modus an")
        }
        for window in ["this window", "the window"] {
            for side in ["left", "right"] {
                for verb in ["put", "move", "snap"] {
                    for place in ["on the \(side)", "to the \(side)", "on the \(side) half", "to the \(side) half", "on the \(side) side", "to the \(side) side"] {
                        add("window", side, "\(verb) \(window) \(place)", "\(verb) \(window) \(place) of the screen")
                    }
                }
            }
            for centre in ["center", "centre"] { add("window", "centre", "\(centre) \(window)", "put \(window) in the \(centre)", "move \(window) to the \(centre)", "put \(window) in the \(centre) of the screen") }
            for display in ["display", "screen", "monitor"] {
                for verb in ["move", "send", "put"] { add("window", "next_display", "\(verb) \(window) to the next \(display)", "\(verb) \(window) on the next \(display)", "\(verb) \(window) to the other \(display)", "\(verb) \(window) on the other \(display)") }
            }
        }
        for window in ["das fenster", "dieses fenster"] {
            for (side, german) in [("left", "link"), ("right", "recht")] {
                add("window", side, "\(window) nach \(german)s", "schieb \(window) nach \(german)s", "schiebe \(window) nach \(german)s", "mach \(window) nach \(german)s", "\(window) auf die \(german)e hälfte",
                    "schieb \(window) auf die \(german)e hälfte", "schiebe \(window) auf die \(german)e hälfte", "setz \(window) auf die \(german)e hälfte")
            }
            add("window", "centre", "zentriere \(window)", "\(window) zentrieren", "\(window) in die mitte", "schieb \(window) in die mitte", "schiebe \(window) in die mitte")
            add("window", "next_display", "\(window) auf den nächsten bildschirm", "schieb \(window) auf den nächsten bildschirm", "schiebe \(window) auf den nächsten bildschirm",
                "schieb \(window) auf den anderen bildschirm", "schiebe \(window) auf den anderen bildschirm")
        }
        return all
    }()
    private static let volumeTo = phrases("volume", "volume to", "volume at", "set volume to", "set the volume to", "set the volume at", "put the volume at", "put the volume to", "turn the volume to", "change the volume to",
                                          "turn the volume up to", "turn the volume down to", "turn up the volume to", "turn down the volume to", "lautstärke", "lautstärke auf", "stell die lautstärke auf",
                                          "stelle die lautstärke auf", "setz die lautstärke auf", "setze die lautstärke auf", "mach die lautstärke auf")
    private static let meetings = ["us.zoom.", "com.microsoft.teams", "com.apple.FaceTime", "com.hnc.Discord", "com.cisco.webex", "com.webex.", "Cisco-Systems.Spark", "com.tinyspeck.slackmacgap", "com.skype.", "net.whatsapp."]
    private static let meetingNames = ["zoom", "teams", "facetime", "discord", "webex", "slack", "skype", "whatsapp", "meet", "call", "huddle", "anruf"]

    private func mac(_ said: Said, _ screen: String?) -> ToolCall? {
        let all = said.words.joined(separator: " ")
        // Exactly these words: "a screenshot of the chart" needs the AI.
        if all == "take a screenshot" { return call("capture", ["what": "window"]) }
        if let known = Self.macWords[all] { return call("mac", known) }
        if ["mute", "unmute", "stumm", "stummschalten"].contains(all) {
            // In a call this is about the microphone.
            if let screen, screen.hasPrefix("App: ") {
                let top = screen.prefix { !$0.isNewline }.lowercased()
                guard !Self.meetingNames.contains(where: top.contains) else { return nil }
            } else {
                guard let app = front(), !Self.browsers.contains(app), !Self.meetings.contains(where: app.hasPrefix) else { return nil }
            }
            return call("mac", ["do": all == "unmute" ? "unmute" : "mute"])
        }
        guard var rest = said.after(Self.volumeTo) else { return nil }
        if let last = rest.last, last.count > 1, last.hasSuffix("%") { rest[rest.count - 1].removeLast() }
        else if rest.count > 1, ["percent", "prozent", "%"].contains(rest.last!) { rest.removeLast() }
        let german = all.contains("lautstärke")
        guard let n = SpokenNumber.parse(rest, german: german) ?? SpokenNumber.parse(rest), n == n.rounded(), (0...100).contains(n) else { return nil }
        return call("mac", ["do": "volume", "value": String(Int(n))])
    }

    // MARK: Timers

    /// "Set a timer for ten minutes", "a five minute timer called pasta", "Timer auf zehn Minuten", "cancel the timer".
    private func timing(_ said: Said) -> ToolCall? {
        var w = said.words.flatMap { $0.contains("-") ? $0.split(separator: "-").map(String.init) : [$0] }
        guard w.count <= 20, w.contains(where: { $0.hasPrefix("time") }) else { return nil }
        if let cancel = untiming(w) { return cancel }

        var label: String?
        for start in Self.labelStarts {
            guard let at = w.indices.first(where: { $0 > 0 && $0 + start.count < w.count && Array(w[$0..<($0 + start.count)]) == start }) else { continue }
            // "Called pasta for ten minutes": what comes after the name goes on.
            var name = Array(w[(at + start.count)...]), after: [String] = []
            if let cut = name.firstIndex(where: { ["for", "auf", "für"].contains($0) }) { after = Array(name[cut...]); name = Array(name[..<cut]) }
            guard Self.isLabel(name) else { return nil }
            label = name.joined(separator: " ")
            w = Array(w[..<at]) + after
            break
        }
        let german = w.contains { ["auf", "für", "einen", "den", "stell", "stelle", "setz", "setze", "minuten", "sekunden", "stunden", "stunde"].contains($0) }
        let verbs = german ? ["stell", "stelle", "setz", "setze", "starte", "mach", "mache", "timer"] : ["set", "start", "make", "create", "begin", "give", "put", "need", "add"]
        // "Set a time for ten minutes" is a timer misheard; "make time for ten minutes" isn't.
        var ordered = false
        if verbs.contains(w[0]), w[0] != "timer" {
            ordered = ["set", "start"].contains(w[0])
            w.removeFirst()
            if w.first == "me" || w.first == "mir" { w.removeFirst() }
            if german, let last = w.last, ["ein", "an"].contains(last) { w.removeLast() }
        }
        // "The timer" may be one that is running, to be changed.
        if w.count > 1, w[0] == "the" || w[0] == "den" || w[0] == "my" { guard timers().isEmpty else { return nil }; w.removeFirst() }
        else if w.count > 1, ["a", "an", "another", "einen", "nen"].contains(w[0]),
                !(w.count > 1 && (["hour", "half", "minute"].contains(w[1]))) { w.removeFirst() }
        guard let at = w.firstIndex(where: { $0 == "timer" || ordered && !german && $0 == "time" }) else { return nil }
        let before = Array(w[..<at])
        var after = Array(w[(at + 1)...])
        var time: Double?
        if before.isEmpty {
            if ["for", "of", "to", "auf", "für", "von", "über"].contains(after.first) { after.removeFirst() }
            // "Ten minutes for the pasta"
            time = Self.minutes(after, german)
            if time == nil, label == nil, let cut = after.lastIndex(where: { $0 == "for" || $0 == "für" }), cut > 0 {
                var name = Array(after[(cut + 1)...])
                if name.count > 1, ["the", "my", "die", "den", "das"].contains(name[0]) { name.removeFirst() }
                guard name.count == 1, Self.timed.contains(name[0]) else { return nil }
                label = name[0]
                time = Self.minutes(Array(after[..<cut]), german)
            }
        } else if w[at] == "timer" {
            if after.isEmpty { time = Self.minutes(before, german) }
            else if ["for", "auf", "für"].contains(after[0]) {
                if let known = Self.minutes(before, german) {
                    // "A ten minute timer for the pasta"
                    var name = Array(after.dropFirst())
                    if name.count > 1, ["the", "my", "die", "den", "das"].contains(name[0]) { name.removeFirst() }
                    guard label == nil, name.count == 1, Self.timed.contains(name[0]) else { return nil }
                    label = name[0]
                    time = known
                } else if label == nil, before.count == 1, Self.timed.contains(before[0]) {
                    // "A pasta timer for ten minutes"
                    label = before[0]
                    time = Self.minutes(Array(after.dropFirst()), german)
                }
            }
        }
        // The hands take from a second to a day.
        guard let time, time * 60 >= 1, time <= 1440 else { return nil }
        let whole = time == time.rounded()
        var arguments = ["minutes": whole ? String(Int(time)) : String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), time)]
        if let label { arguments["label"] = label }
        return call("timer", arguments)
    }

    private static let labelStarts = phrases("called", "named", "labeled", "labelled", "and call it", "and name it", "namens", "genannt", "mit dem namen")
    /// What people time. After "for" anything else may be a condition, a person or a place.
    private static let timed: Set = ["pasta", "spaghetti", "noodles", "rice", "eggs", "egg", "pizza", "tea", "coffee", "cake", "cookies", "bread", "oven", "chicken",
                                     "potatoes", "soup", "lunch", "dinner", "breakfast", "break", "nap", "laundry", "washing", "workout", "homework", "meditation", "cooking",
                                     "nudeln", "reis", "eier", "ei", "tee", "kaffee", "kuchen", "brot", "ofen", "kartoffeln", "suppe", "pause", "wäsche", "hausaufgaben"]
    private static let notLabels: Set = ["and", "then", "when", "if", "in", "to", "at", "by", "me", "my", "until", "after", "before", "with", "but", "or", "that", "this", "it", "please",
                                         "so", "because", "on", "from", "remind", "say", "tell", "minutes", "minute", "seconds", "second", "hours", "hour", "timer", "und", "dann", "wenn",
                                         "falls", "mir", "um", "aber", "oder", "damit", "minuten", "sekunden", "stunden", "every", "repeat", "again", "something", "whatever"]

    private static func isLabel(_ words: [String]) -> Bool {
        (1...3).contains(words.count) && words.allSatisfy { $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "'" } && !notLabels.contains($0) }
    }

    private static let seconds: [String: Double] = [
        "second": 1, "seconds": 1, "sec": 1, "secs": 1, "sekunde": 1, "sekunden": 1, "minute": 60, "minutes": 60, "min": 60, "mins": 60, "minuten": 60,
        "hour": 3600, "hours": 3600, "hr": 3600, "hrs": 3600, "stunde": 3600, "stunden": 3600]

    /// "Ten minutes", "an hour and a half", "one hour and twenty minutes", "eine halbe Stunde". Every word must fit.
    private static func minutes(_ words: [String], _ german: Bool) -> Double? {
        var w = words.flatMap { word -> [String] in
            guard let m = word.wholeMatch(of: #/(\d+)([a-z]+)/#) else { return [word] }
            return [String(m.1), String(m.2)]
        }
        guard !w.isEmpty else { return nil }
        let fixed: [String: Double] = ["half an hour": 30, "a half hour": 30, "half hour": 30, "a quarter of an hour": 15, "quarter of an hour": 15, "half a minute": 0.5,
                                       "three quarters of an hour": 45, "an hour and a half": 90, "one hour and a half": 90, "a minute and a half": 1.5,
                                       "one minute and a half": 1.5, "eine halbe stunde": 30, "ne halbe stunde": 30, "eine viertelstunde": 15, "eine dreiviertelstunde": 45,
                                       "halbe stunde": 30, "halbstunden": 30]
        if let known = fixed[w.joined(separator: " ")] { return known }
        var total = 0.0, smallest = Double.infinity
        while !w.isEmpty {
            guard let at = w.firstIndex(where: { seconds[$0] != nil }), at > 0, let unit = seconds[w[at]], unit < smallest else { return nil }
            var number = Array(w[..<at])
            if total > 0, ["and", "und"].contains(number[0]) { number.removeFirst() }
            guard let n = ["a", "an"].contains(number.joined(separator: " ")) ? 1 : SpokenNumber.parse(number, german: german) ?? SpokenNumber.parse(number), n > 0 else { return nil }
            total += n * unit
            smallest = unit
            w = Array(w[(at + 1)...])
        }
        return total / 60
    }

    /// Only when it is clear which one: the hands would otherwise stop more than was meant, or none.
    private func untiming(_ words: [String]) -> ToolCall? {
        var w = words
        if ["cancel", "stop", "end", "stopp", "stoppe", "beende", "lösche"].contains(w[0]) { w.removeFirst() }
        else if w.count > 3, w[0] == "turn" && w[1] == "off" { w.removeFirst(2) }
        else if w.count > 2, w[0] == "brich", w.last == "ab" { w = Array(w.dropFirst().dropLast()) }
        else if w.count > 1, ["stoppen", "abbrechen", "beenden"].contains(w.last!) { w.removeLast() }
        else { return nil }
        let running = timers(), counting = running.filter { !$0.reminder }
        if ["all timers", "all the timers", "all my timers", "all of my timers", "alle timer", "every timer"].contains(w.joined(separator: " ")) {
            // Reminders are kept in the same list.
            return !running.isEmpty && counting.count == running.count ? call("timer", ["cancel": "all"]) : nil
        }
        if w.count > 1, ["the", "my", "that", "this", "den", "meinen"].contains(w[0]) { w.removeFirst() }
        guard w.last == "timer" else { return nil }
        w.removeLast()
        if w.isEmpty, running.count == 1, counting.count == 1 { return call("timer", ["cancel": "all"]) }
        let name = w.joined(separator: " ")
        guard let one = w.isEmpty ? (counting.count == 1 ? counting[0] : nil) : counting.first(where: { $0.label.lowercased() == name }),
              !one.label.isEmpty, running.filter({ $0.label.localizedCaseInsensitiveContains(one.label) }).count == 1 else { return nil }
        return call("timer", ["cancel": one.label])
    }

    // MARK: Searching

    /// "Google the Eiffel Tower", "search YouTube for piano music". Everything after the start is what to look for,
    /// so anything that sounds like more than that is the AI's.
    private func searching(_ said: Said, _ screen: String?) -> ToolCall? {
        let w = said.words
        guard ["search", "google", "googel", "googele", "such", "suche", "look", "do"].contains(w[0]), !said.original.contains(",") else { return nil }
        let web = "https://www.google.com/search?q=", tube = "https://www.youtube.com/results?search_query=", maps = "https://www.google.com/maps/search/?api=1&query="
        var what: [String], place: String?
        if let rest = said.after(Self.webSearch) { what = rest; place = web }
        else if let rest = said.after(Self.tubeSearch) { what = rest; place = tube }
        else if let rest = said.after(Self.mapSearch) { what = rest; place = maps }
        else if w[0] == "google" || w[0].hasPrefix("googel") {
            guard var rest = said.after([["google"], ["googel"], ["googele"]]) else { return nil }
            if rest.count > 1, ["for", "nach", "mal"].contains(rest[0]) { rest.removeFirst() }
            if rest.count > 1, rest[0] == "nach" { rest.removeFirst() }
            // "Google Maps" is a name, "Google is slow" is talk.
            guard !Self.googles.contains(rest[0]) else { return nil }
            what = rest
            place = web
        } else {
            guard var rest = said.after([["search", "for"], ["search"], ["such", "nach"], ["suche", "nach"], ["such"], ["suche"], ["look", "for"]]) else { return nil }
            for (ends, to) in [(Self.onWeb, web), (Self.onTube, tube), (Self.onMaps, maps)] {
                if let end = ends.first(where: { rest.count > $0.count && Array(rest.suffix($0.count)) == $0 }) {
                    // "Such a mess on the internet" is no request.
                    if w[0].hasPrefix("such"), end[0].hasPrefix("on") { return nil }
                    rest.removeLast(end.count)
                    place = to
                    break
                }
            }
            if place == nil {
                // Without a place it may be a file, a song or something in this app. In a fresh tab it is the web.
                guard ["search for", "suche nach", "such nach"].contains(w.prefix(2).joined(separator: " ")), let screen, browsing(screen),
                      let title = Self.windowTitle(screen)?.lowercased() else { return nil }
                if title == "google" || title.contains("google search") || title.contains("google suche") || ["new tab", "start page", "neuer tab", "startseite"].contains(where: title.hasPrefix) { place = web }
                else if title == "youtube" || title.hasSuffix("- youtube") || title.contains("- youtube - ") { place = tube }
            }
            what = rest
        }
        guard let place, Self.isQuery(what) else { return nil }
        let text = what.joined(separator: " ")
        guard let safe = text.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-._~"))) else { return nil }
        return call("open_url", ["url": place + safe])
    }

    private static let webSearch = phrases("search the web for", "google search for", "do a google search for", "search the internet for", "search online for", "search google for", "search on google for", "search the net for",
                                           "suche im internet nach", "such im internet nach", "suche bei google nach", "such bei google nach", "suche auf google nach",
                                           "such auf google nach", "suche im web nach", "such im web nach")
    private static let tubeSearch = phrases("search youtube for", "search on youtube for", "search you tube for", "look on youtube for", "suche auf youtube nach", "such auf youtube nach",
                                            "suche bei youtube nach", "such bei youtube nach")
    /// "Maps" alone may be Apple's app.
    private static let mapSearch = phrases("search google maps for", "search on google maps for", "suche auf google maps nach", "such auf google maps nach", "suche bei google maps nach")
    private static let onWeb = phrases("on google", "on the web", "on the internet", "online", "auf google", "bei google", "im internet", "im web")
    private static let onTube = phrases("on youtube", "on you tube", "auf youtube", "bei youtube")
    private static let onMaps = phrases("on google maps", "in google maps", "auf google maps", "bei google maps")
    /// After "Google": its products, and verbs that make it a statement.
    private static let googles: Set = ["maps", "map", "docs", "doc", "drive", "sheets", "sheet", "slides", "flights", "translate", "calendar", "photos", "meet", "chrome", "earth",
                                       "play", "news", "images", "scholar", "pixel", "home", "pay", "wallet", "classroom", "forms", "keep", "lens", "ads", "analytics", "cloud",
                                       "gemini", "account", "search", "mail", "store", "voice", "tasks", "workspace", "assistant", "books", "fonts", "trends", "finance", "one",
                                       "is", "was", "has", "had", "says", "said", "isn't", "doesn't", "can't", "won't", "didn't", "can", "will", "keeps", "does", "did", "just", "thinks",
                                       "should", "would", "needs", "wants", "asks", "asked", "shows", "showed", "never", "always", "also", "on", "in", "at", "to", "with", "not", "suche", "ist", "hat",
                                       "sagt", "zeigt", "geht", "funktioniert", "kann", "wird"]
    /// Any of these may make it a second task, a condition, or something only the AI can know.
    private static let notQuery: Set = ["and", "then", "if", "unless", "until", "while", "after", "but", "or", "instead", "again", "also", "because", "please", "afterwards",
                                        "me", "my", "mine", "our", "it", "its", "this", "that", "these", "those", "them", "they", "him", "her", "his", "their", "there", "here", "you", "your", "i", "i'm", "we", "us",
                                        "something", "anything", "someone", "stuff", "everything", "one", "ones", "result", "results", "same", "previous", "other", "another", "open", "click",
                                        "send", "tell", "show", "write", "read", "copy", "save", "download", "summarize", "compare", "password", "passwords", "passwort", "whatever",
                                        "und", "dann", "wenn", "falls", "aber", "oder", "danach", "mir", "mich", "mein", "meine", "meinen", "meiner", "es", "das", "dies", "diese", "dieses", "diesen", "ihn", "ihm", "ihr",
                                        "sie", "dort", "hier", "etwas", "ergebnis", "ergebnisse", "öffne", "öffnen", "klick", "klicke", "schick", "schicke", "sag", "zeig", "zeige", "schreib", "schreibe", "lies",
                                        "tab", "window", "app", "folder", "file", "files", "email", "emails", "inbox", "fenster", "ordner", "datei", "dateien"]
    private static let within: Set = ["in", "on", "with", "using", "at", "via", "from", "inside", "auf", "im", "bei", "mit"]
    private static let otherPlaces: Set = ["amazon", "spotify", "ebay", "reddit", "wikipedia", "github", "netflix", "twitter", "facebook", "instagram", "tiktok", "gmail", "google", "youtube",
                                           "maps", "bing", "duckduckgo", "finder", "spotlight", "slack", "notion", "page", "document", "computer", "mac", "desktop", "chat", "seite", "schreibtisch", "etsy",
                                           "pinterest", "linkedin", "whatsapp", "internet", "web"]

    private static func isQuery(_ words: [String]) -> Bool {
        guard (1...10).contains(words.count), !words.contains(where: notQuery.contains) else { return false }
        for (i, word) in words.enumerated() {
            guard word.allSatisfy({ $0.isLetter || $0.isNumber || "'-.+#&".contains($0) }), word.contains(where: { $0.isLetter || $0.isNumber }) else { return false }
            // "Cats. Open …" is two sentences.
            if word.last == ".", i < words.count - 1 { return false }
            // "On Amazon", "in the Notes app", "with Safari": not the place that would be searched.
            if i > 0, within.contains(words[i - 1]), otherPlaces.contains(word) || misheardApps[word] != nil || browserNames.contains(word.capitalized) { return false }
            if i > 1, within.contains(words[i - 2]), ["the", "a", "der", "die", "dem", "den"].contains(words[i - 1]), otherPlaces.contains(word) { return false }
        }
        guard !within.contains(words.last!), !["for", "the", "a", "an", "of", "to", "nach", "der", "die", "um", "uh", "like", "about", "by"].contains(words.last!),
              !["for", "nach", "um", "uh", "how's"].contains(words[0]) else { return false }
        // Card and phone numbers stay out of addresses.
        return words.joined().filter(\.isNumber).count < 9
    }

    // MARK: Scrolling

    private static let directions = ["down": "down", "dawn": "down", "up": "up", "left": "left", "right": "right"]
    private static let germanDirections = ["runter": "down", "herunter": "down", "hinunter": "down", "nach unten": "down", "hoch": "up", "rauf": "up", "nach oben": "up",
                                           "nach links": "left", "nach rechts": "right"]
    private static let germanAmounts = ["": "1", "ein bisschen": "0.3", "ein wenig": "0.3", "etwas": "0.3", "ein stück": "0.3", "weiter": "1", "noch ein bisschen": "0.3",
                                        "eine seite": "1", "zwei seiten": "2"]
    private static let amounts = ["": "1", "more": "1", "again": "1", "a page": "1", "one page": "1", "a bit": "0.3", "a little": "0.3",
                                  "a little bit": "0.3", "a bit more": "0.3", "a little more": "0.3", "a little bit more": "0.3", "slightly": "0.3", "a bit further": "0.3",
                                  "a little further": "0.3", "a tiny bit": "0.2", "some more": "1", "further": "1", "one more page": "1", "another page": "1", "a lot": "3",
                                  "two pages": "2", "2 pages": "2", "three pages": "3", "3 pages": "3", "twice": "2", "four pages": "4", "4 pages": "4",
                                  "five pages": "5", "5 pages": "5"]

    private func scrolling(_ said: Said) -> ToolCall? {
        var w = said.words
        if ["scroll", "scrolle"].contains(w[0]), w.count > 1 {
            // "Scroll ein bisschen nach unten" and "scroll nach unten".
            let rest = w.dropFirst().filter { $0 != "mal" }.joined(separator: " ")
            for (way, direction) in Self.germanDirections {
                for joined in [rest.hasSuffix(way) ? rest.dropLast(way.count) : nil, rest.hasPrefix(way + " ") ? rest.dropFirst(way.count) : nil] {
                    if let joined, let amount = Self.germanAmounts[joined.trimmingCharacters(in: .whitespaces)] { return call("scroll", ["direction": direction, "amount": amount]) }
                }
            }
            // "Scroll a bit down", "scroll a little further up".
            if let last = w.last, let direction = Self.directions[last], w.count > 2, w[0] == "scroll",
               ["a bit", "a little", "a little bit", "slightly", "a bit further", "a little further", "a tiny bit", "further", "a lot"].contains(w[1..<(w.count - 1)].joined(separator: " ")),
               let amount = Self.amounts[w[1..<(w.count - 1)].joined(separator: " ")] { return call("scroll", ["direction": direction, "amount": amount]) }
        }
        if w == ["page", "down"] || w == ["page", "up"] { return call("scroll", ["direction": w[1], "amount": "1"]) }
        guard w.count > 1, w.removeFirst() == "scroll" else { return nil }
        // "Scroll the page down" and "scroll down the page".
        for thing in [["the", "page"], ["this", "page"]] {
            if w.count > 2, Array(w.prefix(2)) == thing { w.removeFirst(2) }
            else if w.count > 2, Array(w[1...2]) == thing { w.removeSubrange(1...2) }
        }
        guard let direction = Self.directions[w[0]],
              let amount = Self.amounts[w.dropFirst().joined(separator: " ")] else { return nil }
        return call("scroll", ["direction": direction, "amount": amount])
    }

    // MARK: Keys

    private static let browsers: Set = ["com.apple.Safari", "com.google.Chrome", "org.mozilla.firefox", "company.thebrowser.Browser",
                                        "com.microsoft.edgemac", "com.brave.Browser"]
    private static let browserNames: Set = ["Safari", "Google Chrome", "Firefox", "Arc", "Microsoft Edge", "Brave Browser"]

    /// Mean the same in every app. "Undo that" is left to the AI: it may be about what Bubble just did.
    private static let everywhere = ["undo": "cmd+z", "redo": "cmd+shift+z", "copy": "cmd+c", "copy this": "cmd+c", "copy the selection": "cmd+c",
                                     "paste": "cmd+v", "paste it": "cmd+v", "paste here": "cmd+v", "paste it here": "cmd+v", "select all": "cmd+a",
                                     "select everything": "cmd+a", "copy the selected text": "cmd+c", "copy selected text": "cmd+c", "copy selection": "cmd+c",
                                     "select all of it": "cmd+a", "select all the text": "cmd+a", "select all text": "cmd+a",
                                     "rückgängig": "cmd+z", "kopieren": "cmd+c", "kopiere das": "cmd+c", "kopier das": "cmd+c", "kopiere die auswahl": "cmd+c",
                                     "einfügen": "cmd+v", "füge es ein": "cmd+v", "füge es hier ein": "cmd+v", "hier einfügen": "cmd+v", "alles auswählen": "cmd+a",
                                     "alles markieren": "cmd+a", "markiere alles": "cmd+a", "markier alles": "cmd+a", "wähle alles aus": "cmd+a"]
    /// Elsewhere these keys do something else: in Xcode, "back" would change the text.
    private static let inBrowser = ["go back": "cmd+[", "go back a page": "cmd+[", "go back one page": "cmd+[",
                                    "go back to the previous page": "cmd+[", "go back to the last page": "cmd+[",
                                    "go forward": "cmd+]", "go forward a page": "cmd+]", "go forward one page": "cmd+]",
                                    "new tab": "cmd+t", "open new tab": "cmd+t", "open a new tab": "cmd+t",
                                    "reopen closed tab": "cmd+shift+t",
                                    "reopen the closed tab": "cmd+shift+t", "reopen the last tab": "cmd+shift+t",
                                    "next tab": "ctrl+tab", "previous tab": "ctrl+shift+tab", "refresh": "cmd+r", "reload": "cmd+r",
                                    "refresh the page": "cmd+r", "reload the page": "cmd+r", "refresh this page": "cmd+r",
                                    "reload this page": "cmd+r", "reload page": "cmd+r", "refresh page": "cmd+r", "reload the tab": "cmd+r", "reload this tab": "cmd+r",
                                    "refresh the tab": "cmd+r", "refresh this tab": "cmd+r", "go one page back": "cmd+[", "go a page back": "cmd+[",
                                    "go back to the page before": "cmd+[", "go one page forward": "cmd+]",
                                    "open another tab": "cmd+t", "open up a new tab": "cmd+t", "make a new tab": "cmd+t", "a new tab": "cmd+t",
                                    "reopen tab": "cmd+shift+t", "reopen the tab": "cmd+shift+t", "reopen that tab": "cmd+shift+t", "reopen last tab": "cmd+shift+t",
                                    "reopen the last closed tab": "cmd+shift+t", "reopen the tab i just closed": "cmd+shift+t", "open the last closed tab": "cmd+shift+t",
                                    "open the closed tab again": "cmd+shift+t", "bring back the closed tab": "cmd+shift+t", "bring back the last tab": "cmd+shift+t",
                                    "go to the next tab": "ctrl+tab", "switch to the next tab": "ctrl+tab", "go to next tab": "ctrl+tab", "the next tab": "ctrl+tab",
                                    "go to the previous tab": "ctrl+shift+tab", "switch to the previous tab": "ctrl+shift+tab", "go to previous tab": "ctrl+shift+tab",
                                    "find on this page": "cmd+f", "find on the page": "cmd+f", "find on page": "cmd+f", "find in page": "cmd+f", "find in this page": "cmd+f",
                                    "search this page": "cmd+f", "search on this page": "cmd+f", "open the find bar": "cmd+f",
                                    "geh zurück": "cmd+[", "gehe zurück": "cmd+[", "eine seite zurück": "cmd+[", "geh eine seite zurück": "cmd+[", "geh vorwärts": "cmd+]",
                                    "gehe vorwärts": "cmd+]", "eine seite vorwärts": "cmd+]", "neuer tab": "cmd+t", "neuen tab öffnen": "cmd+t", "öffne einen neuen tab": "cmd+t",
                                    "einen neuen tab öffnen": "cmd+t", "mach einen neuen tab auf": "cmd+t", "nächster tab": "ctrl+tab", "zum nächsten tab": "ctrl+tab",
                                    "geh zum nächsten tab": "ctrl+tab", "wechsle zum nächsten tab": "ctrl+tab", "vorheriger tab": "ctrl+shift+tab", "zum vorherigen tab": "ctrl+shift+tab",
                                    "geh zum vorherigen tab": "ctrl+shift+tab", "seite neu laden": "cmd+r", "die seite neu laden": "cmd+r", "lade die seite neu": "cmd+r",
                                    "lad die seite neu": "cmd+r", "aktualisiere die seite": "cmd+r", "auf dieser seite suchen": "cmd+f", "auf der seite suchen": "cmd+f",
                                    "geschlossenen tab wieder öffnen": "cmd+shift+t", "öffne den letzten tab wieder": "cmd+shift+t",
                                    "reset the zoom": "cmd+0", "reset zoom": "cmd+0", "zoom zurücksetzen": "cmd+0", "zoom in on the page": "cmd+plus", "zoom in on this page": "cmd+plus",
                                    "zoom the page in": "cmd+plus", "zoom out of the page": "cmd+minus", "zoom the page out": "cmd+minus", "make the page bigger": "cmd+plus",
                                    "make the page smaller": "cmd+minus"]
    private static let modifiers = ["command": "cmd", "cmd": "cmd", "shift": "shift", "option": "alt", "alt": "alt", "control": "ctrl", "ctrl": "ctrl"]
    private static let named = ["enter": "return", "return": "return", "escape": "escape", "esc": "escape", "tab": "tab",
                                "backspace": "delete", "space bar": "space", "spacebar": "space", "up arrow": "up", "down arrow": "down",
                                "left arrow": "left", "right arrow": "right", "arrow up": "up", "arrow down": "down",
                                "arrow left": "left", "arrow right": "right", "page up": "pageup", "page down": "pagedown"]
    /// Also common names of buttons, so only with the word "key".
    private static let keyOnly = ["delete": "delete", "space": "space", "home": "home", "end": "end", "up": "up", "down": "down",
                                  "left": "left", "right": "right"]

    private func keys(_ said: Said, _ screen: String?) -> ToolCall? {
        let all = said.words.joined(separator: " ")
        if let k = Self.everywhere[all] { return call("press_keys", ["keys": k]) }
        if let k = Self.inBrowser[all] { return browsing(screen) ? call("press_keys", ["keys": k]) : nil }

        guard var name = said.after([["press"], ["hit"]]) else { return nil }
        if name.count > 1, name[0] == "the" { name.removeFirst() }
        let sure = name.count > 1 && name.last == "key"
        if sure { name.removeLast() }
        let plain = name.joined(separator: " ")
        if let k = Self.named[plain] ?? (sure ? Self.keyOnly[plain] : nil) { return call("press_keys", ["keys": k]) }

        // "Command shift T", also written "Command + Shift + T".
        let parts = name.flatMap { $0.split(whereSeparator: { $0 == "+" || $0 == "-" }).map(String.init) }
        let mods = parts.prefix { Self.modifiers[$0] != nil }
        let last = parts.dropFirst(mods.count).joined(separator: " ")
        guard !mods.isEmpty, Set(mods).count == mods.count,
              let key = Self.named[last] ?? Self.keyOnly[last]
                ?? (last.count == 1 && last.first!.isASCII && (last.first!.isLetter || last.first!.isNumber) ? last : nil) else { return nil }
        return call("press_keys", ["keys": (mods.map { Self.modifiers[$0]! } + [key]).joined(separator: "+")])
    }

    private static let zooms = ["zoom in": "cmd+plus", "zoom in a bit": "cmd+plus", "zoom in a little": "cmd+plus", "zoom out": "cmd+minus", "zoom out a bit": "cmd+minus",
                               "zoom out a little": "cmd+minus", "zoom rein": "cmd+plus", "zoom raus": "cmd+minus", "reinzoomen": "cmd+plus", "rauszoomen": "cmd+minus"]
    private static let tops: Set = ["scroll to the top", "scroll to top", "scroll all the way up", "scroll up all the way", "scroll all the way to the top", "scroll to the very top",
                                    "go to the top of the page", "scroll to the top of the page", "scroll back to the top", "back to the top", "scroll up to the top", "scroll ganz nach oben",
                                    "scrolle ganz nach oben", "ganz nach oben scrollen", "nach ganz oben scrollen"]
    private static let bottoms: Set = ["scroll to the bottom", "scroll to bottom", "scroll all the way down", "scroll down all the way", "scroll all the way to the bottom",
                                       "scroll to the very bottom", "go to the bottom of the page", "scroll to the bottom of the page", "scroll down to the bottom", "scroll to the end of the page",
                                       "scroll ganz nach unten", "scrolle ganz nach unten", "ganz nach unten scrollen", "nach ganz unten scrollen"]
    private static let smaller: Set = ["minimize", "minimise", "minimize this", "minimise this", "minimize the window", "minimise the window", "minimize this window", "minimise this window",
                                       "minimize window", "minimise window", "minimieren", "fenster minimieren", "das fenster minimieren", "minimiere das fenster", "minimier das fenster"]
    /// "Full screen" alone may mean the video in a page.
    private static let fullWindow: Set = ["make the window full screen", "make this window full screen", "make the window fullscreen", "make this window fullscreen",
                                          "put the window in full screen", "put this window in full screen", "mach das fenster vollbild", "fenster im vollbild"]
    private static let full: Set = ["full screen", "fullscreen", "go full screen", "go fullscreen", "make it full screen", "make it fullscreen", "make this full screen",
                                    "make this fullscreen", "enter full screen", "enter fullscreen", "full screen mode", "vollbild", "vollbildmodus", "mach vollbild"]
    /// Apps that keep to the usual Mac shortcuts. In Photoshop cmd+m opens the curves.
    private static let usual: Set = ["Finder", "Notes", "Mail", "Messages", "Calendar", "Reminders", "Contacts", "Music", "Photos", "Maps", "Preview", "TextEdit", "Pages", "Numbers",
                                     "Keynote", "Podcasts", "TV", "Books", "Freeform", "App Store", "Xcode", "Slack", "Discord", "Spotify", "WhatsApp", "Telegram", "Notion"]
    private static let usualIDs: Set = ["com.apple.finder", "com.apple.Notes", "com.apple.mail", "com.apple.MobileSMS", "com.apple.iCal", "com.apple.reminders", "com.apple.AddressBook",
                                        "com.apple.Music", "com.apple.Photos", "com.apple.Maps", "com.apple.Preview", "com.apple.TextEdit", "com.apple.iWork.Pages", "com.apple.iWork.Numbers",
                                        "com.apple.iWork.Keynote", "com.apple.podcasts", "com.apple.TV", "com.apple.iBooksX", "com.apple.freeform", "com.apple.AppStore", "com.apple.dt.Xcode",
                                        "com.tinyspeck.slackmacgap", "com.hnc.Discord", "com.spotify.client", "net.whatsapp.WhatsApp", "ru.keepcoder.Telegram", "notion.id"]

    /// The window as a whole: its size, and the ends and size of its page.
    private func window(_ said: Said, _ screen: String?) -> ToolCall? {
        let all = said.words.joined(separator: " ")
        func press(_ keys: String) -> ToolCall { call("press_keys", ["keys": keys]) }
        if Self.smaller.contains(all) { return browsing(screen) || usual(screen) ? press("cmd+m") : nil }
        if Self.fullWindow.contains(all) { return browsing(screen) || usual(screen) ? press("cmd+ctrl+f") : nil }
        if Self.full.contains(all) { return !browsing(screen) && usual(screen) ? press("cmd+ctrl+f") : nil }
        // From here on the page itself decides, so it has to be seen.
        let zoom = Self.zooms[all], end = Self.tops.contains(all) ? "home" : Self.bottoms.contains(all) ? "end" : nil
        guard zoom != nil || end != nil, let screen, browsing(screen), let title = Self.windowTitle(screen)?.lowercased(),
              // These have a zoom, a cursor and pages of their own.
              !["maps", "earth", "figma", "miro", "canva", "google docs", "google sheets", "google slides", "openstreetmap", "excalidraw", "notion", "karte"].contains(where: title.contains)
        else { return nil }
        if let zoom { return press(zoom) }
        // In a field these keys move the cursor instead.
        guard let end, !screen.split(separator: "\n").contains(where: { $0.hasPrefix("(") && $0.contains(" off screen) ") && $0.contains("focused") }),
              let things = Self.things(screen), !things.contains(where: { $0.states.contains("focused") && !["button", "link"].contains($0.role) }) else { return nil }
        return press(end)
    }

    private func usual(_ screen: String?) -> Bool {
        if let screen, screen.hasPrefix("App: ") {
            return Self.usual.contains(String(screen.prefix { $0 != "\n" }.dropFirst(5).prefix { $0 != "," }))
        }
        return front().map(Self.usualIDs.contains) ?? false
    }

    /// What was read from the screen counts more: Bubble itself may be the app in front.
    private func browsing(_ screen: String?) -> Bool {
        if let screen, screen.hasPrefix("App: ") {
            let line = screen.prefix { $0 != "\n" }.dropFirst(5)
            return Self.browserNames.contains(String(line.prefix { $0 != "," }))
        }
        return front().map(Self.browsers.contains) ?? false
    }

    // MARK: The screen

    private struct Thing { var number: Substring, role: Substring, label: Substring, states: Substring }

    /// Reads the text `ScreenText.full` makes. Nil when it isn't the whole screen: a second “Save” could be missing.
    private static func things(_ screen: String?) -> [Thing]? {
        guard let screen, screen.hasPrefix("App: ") else { return nil }
        var all: [Thing] = []
        for line in screen.split(separator: "\n") {
            // Read from a picture: places, not elements with numbers. Nothing else follows.
            if line.hasPrefix("Words seen in the picture of this window") { break }
            if line.hasPrefix("changed: ") || line.hasPrefix("new: ") || line.hasPrefix("gone: ") || line.contains("more not shown")
                || line.hasPrefix("(The app answers slowly") || line.hasPrefix("(There is more on the screen") { return nil }
            if line.hasPrefix("Menus: ") {
                for menu in line.dropFirst(7).components(separatedBy: ", ") {
                    let parts = menu.split(separator: " ", maxSplits: 1)
                    if parts.count == 2, Int(parts[0]) != nil { all.append(Thing(number: parts[0], role: "menu", label: parts[1], states: "")) }
                }
                continue
            }
            // "(below, off screen) 57 link …" has no number in front: what the user can't see is not what they mean.
            let number = line.prefix { $0.isNumber }
            guard !number.isEmpty else { continue }
            let rest = line[number.endIndex...].dropFirst()
            // Labels never contain a double quote, so the first two are the label's.
            let role = rest.prefix { $0 != "\"" && $0 != "(" && $0 != "=" && $0 != "[" }
            var label = Substring(), tail = rest[role.endIndex...]
            if tail.first == "\"" {
                label = tail.dropFirst().prefix { $0 != "\"" }
                tail = tail[label.endIndex...].dropFirst()
            }
            let states = tail.last == "]" ? tail.lastIndex(of: "[").map { tail[$0...] } ?? "" : ""
            let end = role.last == " " ? role.dropLast() : role
            all.append(Thing(number: number, role: end, label: label, states: states))
        }
        return all
    }

    private static let clickable: Set<Substring> = ["button", "link", "menu item", "menu", "checkbox", "option", "popup", "menu button",
                                                    "tab", "switch"]
    /// Said last, these narrow the search: "the Save button".
    private static let kinds: [String: Set<Substring>] = ["button": ["button", "menu button", "popup"], "link": ["link"], "tab": ["tab", "option"],
                                                         "checkbox": ["checkbox"], "menu": ["menu", "menu button", "popup"], "switch": ["switch"]]
    private static let pointing: Set = ["here", "there", "this", "that", "it", "again", "one", "button", "link", "next one", "first one", "on", "out", "back", "in", "up", "off"]

    /// Only when exactly one thing on the whole screen has exactly this name.
    private func clicking(_ said: Said, _ screen: String?) -> ToolCall? {
        guard screen != nil, var name = said.after([["click", "on"], ["click"], ["tap", "on"], ["tap"], ["press"], ["hit"]]) else { return nil }
        if name.count > 1, name[0] == "the" { name.removeFirst() }
        guard !Self.pointing.contains(name.joined(separator: " ")), let things = Self.things(screen) else { return nil }

        func named(_ words: [String], _ roles: Set<Substring>) -> [Thing] {
            var heard = Self.squash(words)
            if heard == "okay" { heard = "ok" }
            guard heard.count > 1 else { return [] }
            return things.filter { roles.contains($0.role) && Self.sameName($0.label, heard) }
        }
        var found = named(name, Self.clickable)
        if name.count > 1, let roles = Self.kinds[name.last!] { found += named(name.dropLast(), roles) }
        guard found.count == 1, !found[0].states.contains("disabled") else { return nil }
        return call("click", ["element": String(found[0].number)])
    }

    private static func sameName(_ label: Substring, _ heard: String) -> Bool {
        // "10%" is not "10", and "C++" is not "C".
        guard label.count < heard.count * 3 + 8, !label.contains(where: { "+-−%$€£#*/=<>@".contains($0) }) else { return false }
        return squash(label.lowercased()) == heard
    }

    // MARK: Dictation

    private static let greetings: Set = ["hello", "hi", "hey", "thanks", "thank", "yes", "good", "i'm", "i'll", "sorry"]
    /// With one of these it may be an instruction about what to write, or where.
    private static let instructions: Set = ["and", "then", "in", "into", "to", "on", "at", "with", "for", "from", "about", "note", "message", "letter",
                                            "email", "reply", "card", "please", "now", "press", "hit", "send", "enter", "times", "twice", "again",
                                            "using", "as", "password", "instead", "after", "before", "until", "every", "each", "when", "if",
                                            "unless", "while", "caps", "uppercase", "lowercase", "capital", "capitals", "bold", "backwards", "by", "through", "but",
                                            "except", "or", "over", "under", "below", "above", "next", "here", "there", "spanish", "french", "german", "russian",
                                            "armenian", "because", "so", "like", "not", "never", "maybe", "slowly", "send", "submit"]

    /// "Type hello" and "type “anything”", into the field that has the keyboard. "Type a nice reply" is for the AI.
    private func typing(_ said: Said, _ screen: String?) -> ToolCall? {
        guard screen != nil, said.words[0] == "type" || said.words[0] == "type:", !said.original.contains(where: \.isNewline) else { return nil }
        let spoken = said.original.split(separator: " ").dropFirst(said.skipped + 1).joined(separator: " ")
        var text = spoken
        let quotes: Set<Character> = ["\"", "“", "”"]
        let marks = spoken.filter(quotes.contains).count
        if marks > 0 {
            if let last = text.last, ".,!".contains(last) { text.removeLast() }
            guard marks == 2, text.count > 2, quotes.contains(text.first!), quotes.contains(text.last!) else { return nil }
            text = String(text.dropFirst().dropLast())
        } else {
            // Speech to text ends everything with a full stop.
            if text.last == "." { text.removeLast() }
            let words = text.lowercased().replacingOccurrences(of: "’", with: "'")
                .split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
            guard let first = words.first, Self.greetings.contains(first), words.count <= 8, !text.contains("."),
                  !words.contains(where: Self.instructions.contains) else { return nil }
        }
        guard let things = Self.things(screen) else { return nil }
        let active = things.filter { $0.states.contains("focused") }
        guard active.count == 1, ["field", "search field", "text area", "combo box"].contains(active[0].role),
              !active[0].states.contains("disabled") else { return nil }
        return call("type_text", ["text": text, "element": String(active[0].number)])
    }

    // MARK: Calls

    private var count = 0

    private func call(_ name: String, _ arguments: [String: String]) -> ToolCall {
        count += 1
        return ToolCall(id: "reflex-\(count)", name: name, arguments: arguments)
    }

    /// If the hands ever change their tools, the AI takes over instead of a call going wrong.
    private func fits(_ call: ToolCall) -> Bool {
        guard let spec = hands.tools.first(where: { $0.name == call.name }) else { return false }
        return call.arguments.keys.allSatisfy { spec.arguments[$0] != nil } && spec.required.allSatisfy { call.arguments[$0] != nil }
    }
}
