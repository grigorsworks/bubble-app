import SwiftUI

/// The one question Bubble asks before it clicks, types or drags: may it control this Mac?
/// "Always" is remembered until the user switches it off in Settings, "once" ends with the request.
@MainActor @Observable final class Control {
    static let shared = Control()
    enum Answer: Sendable { case no, once, always }

    nonisolated static let title = "Let Bubble control your Mac?"
    nonisolated static let detail = "Bubble will click, type and drag for you in any app or website. Say “stop” or move the mouse to stop it. Paying always asks first. It also asks before it sends or deletes something, unless you choose “Always allow” there too."
    /// The tools that need it. Looking and opening don't.
    nonisolated static let acting: Set = ["click", "type_text", "press_keys", "scroll", "drag", "close", "play", "hold_keys", "turn", "command"]
    private static let key = "mayControl"

    var always: Bool { didSet { UserDefaults.standard.set(always, forKey: Self.key) } }
    private(set) var once = false
    var granted: Bool { always || once }

    private init() { always = UserDefaults.standard.bool(forKey: Self.key) }

    func answer(_ a: Answer) {
        if a == .always { always = true }
        if a == .once { once = true }
    }
    /// The request is over, and "just this time" with it.
    func requestEnded() { if once { once = false } }

    /// What the rules said, seen with this permission. `.never` and `.ask` always stay as they are, except that
    /// without the permission its question comes first.
    nonisolated static func settle(_ risk: Risk, tool: String, granted: Bool) -> Risk {
        if case .never = risk { return risk }
        let acts = acting.contains(tool)
        if acts, !granted { return .control }
        if case .minor(let why) = risk { return acts ? .safe : .ask(why) }
        return risk
    }
}

/// Questions the user chose never to be asked again, by kind, and the switch that covers all of them.
/// What Bubble never does (passwords, card numbers, security settings) is not a question and stays refused.
enum Allowed {
    private static let kindsKey = "allowedKinds", allKey = "allowAll"
    static var all: Bool {
        get { UserDefaults.standard.bool(forKey: allKey) }
        set { UserDefaults.standard.set(newValue, forKey: allKey); if !newValue { UserDefaults.standard.removeObject(forKey: kindsKey) } }
    }
    static var kinds: Set<String> { Set(UserDefaults.standard.stringArray(forKey: kindsKey) ?? []) }
    /// Only these words of Bubble's own, never what a page or file is called, decide what an “always” covers.
    static func add(_ question: String) {
        if !alwaysAsks(question) { UserDefaults.standard.set(kinds.union(kinds(of: own(question))).sorted(), forKey: kindsKey) }
    }
    /// Without what a page or dialog says: only the first name in quotes, which is the button itself, counts.
    static func own(_ question: String) -> String {
        guard let first = question.firstIndex(of: "”") else { return question }
        let head = question[...first], tail = question[question.index(after: first)...]
        return head + tail.replacingOccurrences(of: "“[^”]*(”|$)", with: "", options: .regularExpression)
    }
    /// A question about several things at once needs a yes for each of them.
    static func covers(_ question: String) -> Bool { !alwaysAsks(question) && (all || kinds(of: question).isSubset(of: kinds)) }
    /// A page could try to plant a note that steers every later request, open what the user closed, or run code. No "always" here,
    /// and none for paying: the rule that finds a payment says so in the question, so nothing is guessed from its words again.
    static func alwaysAsks(_ question: String) -> Bool { RiskRules.pays(question) || !kinds(of: question).isDisjoint(with: ["remembering", "looking at private things", "running programs", "running shortcuts"]) }
    static func kind(of question: String) -> String { kinds(of: question).sorted().formatted(.list(type: .and)) }

    /// The kinds of a question, from its own words. Every kind that fits counts, so a name can only make it stricter.
    static func kinds(of question: String) -> Set<String> {
        if RiskRules.pays(question) { return ["paying"] }
        let q = question.lowercased()
        if q.hasPrefix("each time i hear") { return ["sounds"] }      // One yes for many times is a kind of its own.
        // Names of files and events can hold any word, so these go by how the question starts.
        for (start, kind) in [("send this mail", "sending mails"), ("run “", "running programs"), ("record ", "recording"), ("each time", "sounds"),
                              ("read the text you copied", "reading the clipboard"), ("read the page", "reading money pages"), ("open a very long address", "sending data out"),
                              ("add ", "adding events"), ("put ", "deleting"), ("move ", "moving files"), ("rename ", "moving files"), ("copy ", "copying files"),
                              ("remember ", "remembering"), ("let bubble see ", "looking at private things"), ("run the shortcut", "running shortcuts"),
                              ("change the event ", "changing events"), ("undo ", "undoing")] where q.hasPrefix(start) { return [kind] }
        var found: Set<String> = []
        func has(_ words: String...) -> Bool { words.contains(where: q.contains) }
        if has("payment", "buy", "purchase", "checkout", "check out", "subscri", "place order", "order now", "pay ", "pay”", "kaufen", "bestell", "bezahl") { found.insert("pages about paying") }
        if has("delete", "remove", "erase", "empty", "trash", "discard", "lösch", "entfern") { found.insert("deleting") }
        if has("send", "submit", "post”", "publish", "reply", "absenden") { found.insert("sending") }
        if has("others may see the change") { found.insert("publishing") }
        if has("download", "install") { found.insert("downloading") }
        if q.hasPrefix("close") || q.hasPrefix("quit") || has("lock or log out") { found.insert("closing") }
        if q.hasPrefix("open") { found.insert("opening") }
        if q.hasPrefix("type") { found.insert("typing") }
        if q.hasPrefix("answer") { found.insert("answering questions") }
        return found.isEmpty ? ["unclear things"] : found
    }
}
