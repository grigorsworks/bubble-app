import AppKit
import Carbon.HIToolbox
@preconcurrency import ScreenCaptureKit

/// Remembers for a page that it is a shop, once that was seen.
struct Shops {
    private var pages: [String] = []
    var isEmpty: Bool { pages.isEmpty }
    mutating func isShop(now: Bool, page: String?) -> Bool {
        guard let page else { return now }
        if now, !pages.contains(page) { pages.append(page); if pages.count > 30 { pages.removeFirst() } }
        return pages.contains(page)
    }
}

/// What a yes was given for. One yes covers one press that may cost money, and only the one that the question was about.
enum Agreed {
    /// Between what something is and its link and id.
    static let sign = "\u{1}"
    static func plain(_ text: String) -> String { String(text.map { $0.isNewline || String($0) == sign ? " " : $0 }) }
    /// Whether it is still what the user agreed to. The link and the id only count against it when both times had one:
    /// a page that answers too late must not lose a yes.
    static func same(_ a: String, _ b: String) -> Bool {
        let a = a.components(separatedBy: sign), b = b.components(separatedBy: sign)
        return a[0] == b[0] && zip(a, b).dropFirst().allSatisfy { $0 == $1 || $0.isEmpty || $1.isEmpty }
    }
    /// `targets` begin with “pay”, “ask” or “-”. Only the first “pay” is named in the question; the others become “more”.
    static func places(_ targets: [String]) -> [String] {
        let first = targets.firstIndex { $0.hasPrefix("pay|") }
        return targets.enumerated().map { i, t in t.hasPrefix("pay|") && i != first ? "more|" + t.dropFirst(4) : t }
    }
    static func isLater(_ i: Int, _ target: String) -> Bool {
        let all = target.components(separatedBy: "\n")
        return all.indices.contains(i) && all[i].hasPrefix("more|")
    }
    /// Why this place isn't pressed. It is asked about in any case.
    static func refuses(place now: String, was: String) -> String? {
        func parts(_ t: String) -> [String] { t.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init) }
        let now = parts(now), was = parts(was)
        guard now.count == 2, was.count == 2, same(now[1], was[1]), was[0] != "-" else { return "Not done: what lies there changed after the user agreed. Read the screen and ask again." }
        if now[0] == "pay", was[0] == "more" { return "Not done: this one may cost money too, and a yes counts for one. Call it again and Bubble will ask." }
        if now[0] == "pay", was[0] != "pay" { return "Not done: this one may cost money, and the user hasn't said yes to that. Call it again and Bubble will ask." }
        return nil
    }
    /// The same for the keys of one call, which are counted from 0. Only the first may pay: where the keyboard is after it, such
    /// as after Tab, wasn't known when the question was asked.
    static func refuses(key i: Int, named: Int?, _ shown: String) -> String? {
        i == 0 && named == 0 ? nil : "Not done: what has the keyboard now may cost money, and a yes counts for one press. Press \(shown) on its own and Bubble will ask."
    }
    /// Tab moves the keyboard on, and Space held with it would press whatever comes next, which nobody was asked about.
    static func refuses(held keys: String, in app: FrontApp) -> String? {
        let held = Set(keys.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        guard RiskRules.isBrowser(app), held.contains("tab"), !held.isDisjoint(with: ["space", "return", "enter"]) else { return nil }
        return "Not done: Tab moves on, and the other key would press what comes next. Press them one after the other with press_keys."
    }
    /// After a press that may cost money the page is a new one, perhaps still empty. Another key that presses something there waits,
    /// unless it is known to be harmless.
    static func refuses(afterPaying rule: Risk, _ shown: String) -> String? {
        if case .ask = rule { return "Not done: the key before may have paid, and Bubble can't tell what this one would do now. Read the screen, then press \(shown) on its own." }
        return nil
    }
    static let once = "Not done: this would press something that may cost money more than once, and a yes counts for one press. Do it once, in a call of its own."
    /// How often typing this presses what has the keyboard: new lines, and outside a field spaces too.
    static func pushes(_ text: String, field: Bool) -> Int { text.filter { field ? $0.isNewline : $0.isWhitespace }.count }
}

/// Finds out what something without a name in a web page is, before it is clicked: its names in the page's code, the link
/// behind it and the words drawn on it. The picture stays on this Mac, only in memory. What is found is judged in `RiskRules`.
@MainActor final class Nameless {
    /// Looking at the picture may take this long, then it is tried once more with more time.
    nonisolated static let limit: TimeInterval = 0.3
    /// Asking the page is a few quick calls, but it happens on the main thread.
    nonisolated static let patience: TimeInterval = 0.02

    private var known: [(ref: AXUIElement, frame: CGRect, words: String, at: TimeInterval)] = []
    /// What the page's code said. A slow answer later never makes a clue go away.
    private var clues: [(ref: AXUIElement, frame: CGRect, code: String, link: String, whole: Bool, at: TimeInterval)] = []
    /// Off the main thread there is more time.
    nonisolated static let longer: TimeInterval = 0.15
    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Something of the page itself that says what it is. The page's own title doesn't count.
    nonisolated static func isRead(_ e: ScreenElement) -> Bool { e.inWeb && e.offscreen == nil && e.role != "AXWebArea" && (!RiskRules.nameless(e.label) || e.isField) }

    nonisolated static func applies(_ e: ScreenElement) -> Bool { e.inWeb && !e.isField && !e.secret && e.role != "AXWebArea" && RiskRules.nameless(e.label) }

    /// As large as a button. A game's board or a photo is not read before every click.
    nonisolated static func isButtonSized(_ f: CGRect) -> Bool { !f.isNull && !f.isInfinite && (14...420).contains(f.width) && (12...200).contains(f.height) }

    /// The scene with everything known by now about what is clicked and what has the keyboard.
    func clued(_ s: RiskRules.Scene) -> RiskRules.Scene {
        var s = s
        s.element = s.element.map(clued); s.focus = s.focus.map(clued)
        return s
    }

    private func clued(_ e: ScreenElement) -> ScreenElement {
        guard Self.applies(e), e.code.isEmpty, e.link.isEmpty else { return e }
        var e = e
        let c = learn(e, Self.code(e, until: Self.now + Self.patience))
        (e.code, e.link) = (c.code, c.link)
        e.drawn = words(e) ?? ""
        e.unread = unread(e) != nil
        return e
    }

    /// Puts the new answer together with what was known. The main actor and the judging before and after a question see the same.
    @discardableResult private func learn(_ e: ScreenElement, _ new: (code: String, link: String, whole: Bool)) -> (code: String, link: String, whole: Bool) {
        clues.removeAll { Self.now - $0.at > 120 }
        guard let i = clues.lastIndex(where: { CFEqual($0.ref, e.ref) }) else {
            clues.append((e.ref, e.frame, new.code, new.link, new.whole, Self.now))
            if clues.count > 60 { clues.removeFirst() }
            return new
        }
        clues[i] = (e.ref, e.frame, Self.joined(new.whole ? Self.paying(clues[i].code) : clues[i].code, new.code), Self.joined(clues[i].link, new.link, by: "\n"), clues[i].whole || new.whole, Self.now)
        return (clues[i].code, clues[i].link, clues[i].whole)
    }
    /// The names that point to paying. After a full new answer only these are kept, so an old “next” never speaks for what the
    /// page made of the same button since.
    nonisolated static func paying(_ code: String) -> String {
        code.components(separatedBy: " | ").filter { part in
            var e = ScreenElement(ref: AXUIElementCreateSystemWide()); e.code = part
            return RiskRules.pointsToPaying(e, .init())
        }.joined(separator: " | ")
    }
    nonisolated static func joined(_ old: String, _ new: String, by sign: String = " | ") -> String {
        if new.isEmpty || old == new || old.components(separatedBy: sign).contains(new) || old.hasSuffix(sign + new) { return old.isEmpty ? new : old }
        return old.isEmpty ? new : String((new + sign + old).prefix(2000))
    }

    /// Nil when it wasn't looked at lately. What was found is kept longer, so that the second try is asked about at once.
    private func words(_ e: ScreenElement) -> String? {
        known.removeAll { Self.now - $0.at > ($0.words.isEmpty ? 10 : 120) }
        let mine = known.filter { CFEqual($0.ref, e.ref) }
        // What points to paying stays with it when it moves or grows. Other words count only for the place where they were read.
        return mine.last { Self.pays($0.words) }?.words ?? mine.last { $0.frame == e.frame }?.words
    }

    /// A button can be drawn anew at any time: “Next”, then “Buy now”. So words count only for the press that follows at once,
    /// unless they point to paying, which is asked about anyway.
    nonisolated static func looksAgain(after seconds: TimeInterval, _ e: ScreenElement, _ s: RiskRules.Scene) -> Bool {
        seconds >= 2 && !RiskRules.pointsToPaying(e, s)
    }
    private func settled(_ e: ScreenElement, _ app: FrontApp) -> Bool {
        guard let words = words(e) else { return false }
        if Self.pays(words) { return true }
        guard let at = known.last(where: { $0.frame == e.frame && CFEqual($0.ref, e.ref) })?.at else { return false }
        var e = e; e.drawn = words
        return at > lastPress && !Self.looksAgain(after: Self.now - at, e, .init(app: app))
    }

    // MARK: The page's code

    nonisolated private static func code(_ e: ScreenElement, until end: TimeInterval) -> (code: String, link: String, whole: Bool) {
        var names: [String] = [], link = "", calls = 12, whole = true
        func ask(_ ref: AXUIElement, around: Bool) -> (up: AXUIElement?, kids: [AXUIElement])? {
            guard ProcessInfo.processInfo.systemUptime < end else { whole = false; return nil }
            guard calls > 0 else { return nil }
            calls -= 1
            var error = AXError.success
            let v = ScreenReader.batch(ref, [kAXRoleAttribute, "AXDOMIdentifier", "AXDOMClassList", kAXURLAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXParentAttribute, kAXChildrenAttribute, kAXDescriptionAttribute], error: &error)
            if error == .cannotComplete { whole = false; return nil }   // the page didn't answer
            let role = v[0] as? String ?? ""
            let up = v[6].flatMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }
            if ["AXWebArea", kAXWindowRole, kAXScrollAreaRole].contains(role) { return nil }
            // A box around it counts only when it is hardly larger, or a link or button. Else it names a whole part of the page.
            let f = ScreenReader.rect(v[4], v[5]) ?? .null, tight = !f.isNull && f.width * f.height <= e.frame.width * e.frame.height * 1.6
            if around, !tight, !["AXLink", kAXButtonRole].contains(role) { return (up, []) }
            names.append(v[1] as? String ?? ""); names += v[2] as? [String] ?? []; names.append(v[8] as? String ?? "")
            if let u = v[3] as? URL {
                if role == "AXLink" { if link.isEmpty { link = u.absoluteString } }
                else if u.scheme != "data" { names.append(u.deletingPathExtension().lastPathComponent) }   // the picture's file
            }
            return (up, v[7] as? [AXUIElement] ?? [])
        }
        if let own = ask(e.ref, around: false) {
            for kid in own.kids.prefix(3) { for inner in ask(kid, around: false)?.kids.prefix(2) ?? [] { _ = ask(inner, around: false) } }
            var up = own.up
            for _ in 0..<3 { guard let at = up, let next = ask(at, around: true) else { break }; up = next.up }
        }
        return (String(names.filter { !$0.isEmpty }.joined(separator: " | ").prefix(1000)), link, whole)
    }

    // MARK: The words drawn on it

    /// Reads them, unless that was just done, more wouldn't matter or it isn't the size of a button. True when it looked.
    /// It counts as not read from the start, and only a real answer changes that: words, or nothing there.
    func look(at e: ScreenElement, _ app: FrontApp, _ page: ScreenSnapshot?, halted: @escaping @Sendable () -> Bool) async -> Bool {
        guard RiskRules.isBrowser(app), Self.applies(e) else { return false }
        let sized = Self.isButtonSized(e.frame), before = unread(e)
        // Tried a moment ago with all the time there is.
        if let before, Self.now - before.at < 2 { return false }
        var coded = clue(e)?.whole == true
        let seen = settled(e, app)
        let sees = sized && !seen && eyes.allowed() && page?.elements.contains(where: { $0.secret && ($0.frame.isNull || $0.frame.intersects(e.frame)) }) != true
        defer { ended.append((e.ref, e.frame, Self.now)); if ended.count > 60 { ended.removeFirst() } }
        guard !coded || sees else { if seen { mark(e, code: false, drawn: false) }; return false }
        var drawn = sees || before?.drawn == true && !seen
        if sized { mark(e, code: !coded, drawn: drawn) }
        // The page was too slow on the main thread: again, with more time.
        for time in [Self.longer, Self.longest.code] where !coded && !halted() && (time == Self.longer || sized && before == nil && !pays(e, app)) { coded = learn(e, await eyes.code(e, time)).whole }
        if sees {
            for time in [Self.limit, Self.longest.picture] where drawn && !halted() && (time == Self.limit || before == nil && !pays(e, app)) {
                guard let said = await eyes.words(e.frame, app.pid, time, halted) else { continue }
                drawn = false
                known.append((e.ref, e.frame, String(said.prefix(400)), Self.now))
                if known.count > 40 { known.removeFirst() }
            }
        }
        guard sized else { return true }
        // What points to paying is asked about anyway. What is gone can't be pressed, and whoever wants to press it is told so.
        let settled = !coded || drawn ? pays(e, app) : true
        let gone = settled ? false : await eyes.gone(e)
        mark(e, code: !coded && !settled && !gone, drawn: drawn && !settled && !gone)
        return true
    }

    // MARK: What couldn't be read

    /// Looks at it, finds it again, and where it moved meanwhile looks once more. If it has moved again by then, it counts as not read:
    /// a look at one place says nothing about what lies at another. Gives back what is there now.
    func follow<T>(_ first: T, _ app: FrontApp, _ page: ScreenSnapshot?, halted: @escaping @Sendable () -> Bool,
                   element: @MainActor (T) -> ScreenElement?, again: @MainActor () async throws -> T) async rethrows -> T {
        var now = first
        for _ in 0..<2 {
            guard let e = element(now), await look(at: e, app, page, halted: halted) else { break }
            now = try await again()
            guard let e = element(now), moved(e, app) else { break }
        }
        if let e = element(now), moved(e, app) { mark(e, code: false, drawn: true) }
        return now
    }
    /// No look ended just now for this very thing at this very place, and nothing else makes Bubble ask.
    func moved(_ e: ScreenElement, _ app: FrontApp) -> Bool {
        RiskRules.isBrowser(app) && Self.applies(e) && Self.isButtonSized(e.frame) && eyes.allowed() && unread(e) == nil && !pays(e, app)
            && !ended.contains { Self.now - $0.at < 3 && $0.at > lastPress && $0.frame == e.frame && CFEqual($0.ref, e.ref) }
    }
    /// Bubble pressed something: “Next” may be “Buy now” in a moment. Only what points to paying, or wasn't read, still counts.
    func pressed() { lastPress = Self.now; for i in clues.indices { clues[i].whole = false } }
    private var lastPress = -TimeInterval.infinity
    private var ended: [(ref: AXUIElement, frame: CGRect, at: TimeInterval)] = []

    /// Looks at everything one call would press, before it is judged. After the first that couldn't be read, or when the time is
    /// over, the rest counts as not read too: so one question names them all, and nothing is pressed before.
    func lookAll(_ places: [@MainActor () async -> ScreenElement?], _ app: FrontApp, _ page: ScreenSnapshot?, until end: TimeInterval, halted: @escaping @Sendable () -> Bool) async {
        var over = false
        for place in places {
            guard !halted(), !Task.isCancelled else { return }
            guard let e = await place() else { continue }
            if over || Self.now >= end { skipped(e, app); continue }
            if let now = await follow(e, app, page, halted: halted, element: { $0 }, again: place), isUnread(now) { over = true }
        }
    }

    /// The second try gets this long. What wasn't read lately gets only the short one: it is asked about anyway.
    nonisolated static let longest = (code: 0.5, picture: 1.0)
    /// Kept as long as words that point to paying, so that a yes counts for the question that was shown. Only `look` changes it.
    /// It belongs to the thing and not to its place, or a pulsing button would ask for ever.
    private var missed: [(ref: AXUIElement, code: Bool, drawn: Bool, at: TimeInterval)] = []
    private func unread(_ e: ScreenElement) -> (code: Bool, drawn: Bool, at: TimeInterval)? {
        missed.removeAll { Self.now - $0.at > 120 }
        return missed.last { CFEqual($0.ref, e.ref) }.map { ($0.code, $0.drawn, $0.at) }
    }
    func isUnread(_ e: ScreenElement) -> Bool { Self.applies(e) && unread(e) != nil }
    private func mark(_ e: ScreenElement, code: Bool, drawn: Bool) {
        missed.removeAll { CFEqual($0.ref, e.ref) }
        if code || drawn { missed.append((e.ref, code, drawn, Self.now)) }
        if missed.count > 60 { missed.removeFirst() }
    }
    /// There was no time left to look at it.
    func skipped(_ e: ScreenElement, _ app: FrontApp) {
        if RiskRules.isBrowser(app), Self.applies(e), Self.isButtonSized(e.frame), !settled(e, app), eyes.allowed(), unread(e) == nil { mark(e, code: false, drawn: true) }
    }
    private func clue(_ e: ScreenElement) -> (code: String, link: String, whole: Bool)? {
        clues.last { CFEqual($0.ref, e.ref) }.map { ($0.code, $0.link, $0.whole) }
    }
    private func pays(_ e: ScreenElement, _ app: FrontApp) -> Bool {
        var e = e
        if let c = clue(e) { (e.code, e.link) = (c.code, c.link) }
        e.drawn = words(e) ?? ""
        return RiskRules.pointsToPaying(e, .init(app: app))
    }
    /// The one of several that has to be asked about.
    func worst(_ all: [ScreenElement], _ app: FrontApp) -> ScreenElement? {
        all.map(clued).first { $0.unread || RiskRules.pointsToPaying($0, .init(app: app)) }
    }

    /// How many of them would have to be asked about. The same one twice counts twice.
    func paying(_ all: [ScreenElement], _ app: FrontApp) -> Int { all.filter { isUnread($0) || pays($0, app) }.count }

    // MARK: The eyes

    /// What looks at the page and the screen, so that the tests can be slow or fail on purpose.
    struct Eyes {
        var code: (ScreenElement, TimeInterval) async -> (code: String, link: String, whole: Bool)
        /// Nil when it couldn't be read, empty when nothing is there.
        var words: (CGRect, pid_t, TimeInterval, @escaping @Sendable () -> Bool) async -> String?
        var allowed: () -> Bool
        /// Whether it isn't there any more.
        var gone: (ScreenElement) async -> Bool = { _ in false }
    }
    private let eyes: Eyes
    init(_ eyes: Eyes? = nil) {
        self.eyes = eyes ?? Eyes(
            code: { e, time in await Task.detached(priority: .userInitiated) { Self.code(e, until: ProcessInfo.processInfo.systemUptime + time) }.value },
            words: { await Self.read($0, $1, $2, halted: $3) },
            allowed: { CGPreflightScreenCaptureAccess() && !IsSecureEventInputEnabled() },
            gone: { e in await Task.detached { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e.ref, kAXRoleAttribute as CFString, &v) == .invalidUIElement }.value })
    }

    /// Faint words count only when they point to paying: an icon often looks a little like letters.
    nonisolated static func weighed(_ all: [ScreenWords.Word]) -> String {
        func text(_ w: [ScreenWords.Word]) -> String { w.map(\.text).joined(separator: "\n") }
        let clear = all.filter { $0.sure >= ScreenWords.clear }
        guard clear.count < all.count else { return text(clear) }
        return pays(text(all)) ? text(all) : text(clear)
    }
    nonisolated private static func pays(_ words: String) -> Bool {
        var e = ScreenElement(ref: AXUIElementCreateSystemWide()); e.drawn = words
        return RiskRules.pointsToPaying(e, .init(app: FrontApp(pid: 0, name: "Safari", bundle: "com.apple.Safari")))
    }

    nonisolated private static func read(_ frame: CGRect, _ pid: pid_t, _ limit: TimeInterval, halted: @escaping @Sendable () -> Bool) async -> String? {
        let start = ProcessInfo.processInfo.systemUptime, shot = FirstAnswer<CGImage?>()
        let work = Task.detached(priority: .userInitiated) { _ = shot.give(await picture(frame, pid)) }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + limit) { if shot.give(nil) { work.cancel() } }
        guard let image = await withCheckedContinuation({ shot.wait($0) }), !halted() else { return nil }
        let left = limit - (ProcessInfo.processInfo.systemUptime - start)
        guard let words = await ScreenWords.seen(image, limit: left, first: true), !halted() else { return nil }
        return weighed(words)
    }

    nonisolated private static func picture(_ part: CGRect, _ pid: pid_t) async -> CGImage? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
              let window = content.windows.first(where: { $0.owningApplication?.processID == pid && $0.windowLayer == 0 && $0.frame.contains(part) }) else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: window), how = SCStreamConfiguration()
        how.sourceRect = part.offsetBy(dx: -window.frame.minX, dy: -window.frame.minY)
        let scale = CGFloat(filter.pointPixelScale)
        how.width = max(1, Int(part.width * scale)); how.height = max(1, Int(part.height * scale))
        how.showsCursor = false
        how.ignoreShadowsSingleWindow = true
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: how)
    }
}
