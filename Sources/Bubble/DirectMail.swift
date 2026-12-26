import AppKit

/// Apple's Mail app: read the newest mails, open drafts, and send a draft made here once the user has said yes to it.
@MainActor final class DirectMail: DirectTools {
    let tools = [ToolSpec(
        name: "mail",
        description: "Apple's Mail app. action: list (newest inbox mails with ids), read (one mail), draft (opens a new mail for the user to see), reply (opens a reply with the quoted thread), send (sends a draft made here; Bubble asks the user itself).",
        arguments: [
            "action": "list, read, draft, reply or send",
            "id": "read, reply: a mail id such as m3; leave out for the mail selected in Mail. send: the draft id, such as d1",
            "unread": "list: yes for unread only", "count": "list: 1-30, usually 10",
            "to": "draft: full addresses, comma between", "cc": "draft: like to", "subject": "draft",
            "body": "draft, reply: plain text", "all": "reply: yes to reply to everyone",
            "attachments": "draft, reply: full file paths, one per line"],
        required: ["action"])]

    // MARK: What is known

    private struct Ref: Equatable { var id: Int; var account, box: String; var selected = false }
    /// A draft window as Mail itself describes it. `raw` is compared letter for letter right before sending.
    private struct Look: Decodable {
        var visible: Bool, sender: String, subject: String, to: [String], cc: [String], bcc: [String], text: String, files: Int
    }
    private struct FileStamp: Equatable, Sendable { var path, name: String; var size: Int; var changed: Date }
    private struct Draft {
        var number: Int, raw: String, look: Look, files: [FileStamp]
        /// Why Bubble can't vouch for this draft. Then only the user may send it.
        var doubt: String?
        var tried = false
    }
    private struct Asked: Equatable { var draft, raw: String }

    private var refs: [String: Ref] = [:], drafts: [String: Draft] = [:]
    private var lastDraft: String?
    /// What each question was about, by call.
    private var asked: [String: Asked] = [:]

    private func arg(_ call: ToolCall, _ name: String) -> String { (call.arguments[name] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    private func action(_ call: ToolCall) -> String { arg(call, "action").lowercased() }
    private func yes(_ call: ToolCall, _ name: String) -> Bool { ["yes", "true", "1"].contains(arg(call, name).lowercased()) }
    private func draftID(_ call: ToolCall) -> String? {
        let id = arg(call, "id").lowercased()
        return id.isEmpty ? lastDraft : id
    }
    private var isPrivate: Bool {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.mail").first
        return Private.blocks(app: FrontApp(pid: running?.processIdentifier ?? 0, name: "Mail", bundle: "com.apple.mail"))
    }

    // MARK: Rules

    func risk(of call: ToolCall) -> Risk {
        if isPrivate { return .never("you told me to stay out of Mail.") }
        switch action(call) {
        case "list", "read", "draft", "reply": return .safe
        case "send":
            guard let id = draftID(call), let d = drafts[id] else { return .never("only a draft that Bubble made can be sent.") }
            if let why = refusal(d) { return .never(why) }
            if asked[call.id] == nil {
                if asked.count > 100 { asked.removeAll() }
                asked[call.id] = Asked(draft: id, raw: d.raw)
            }
            return .ask(question(d))
        default: return .never("Mail has no such action.")
        }
    }

    private func refusal(_ d: Draft) -> String? {
        if d.tried { return "this draft was already sent, or Bubble tried to." }
        if let doubt = d.doubt { return "\(doubt) Please check it and press Send in Mail yourself." }
        let everyone = d.look.to + d.look.cc + d.look.bcc
        if everyone.isEmpty { return "the draft has no recipient." }
        if !everyone.allSatisfy(Self.isAddress) { return "one of the recipients is not a normal mail address." }
        return nil
    }

    private func question(_ d: Draft) -> String {
        var q = "Send this mail to \(d.look.to.joined(separator: ", "))"
        if d.look.to.isEmpty { q = "Send this mail" }
        if !d.look.cc.isEmpty { q += ", copy to \(d.look.cc.joined(separator: ", "))" }
        if !d.look.bcc.isEmpty { q += ", hidden copy to \(d.look.bcc.joined(separator: ", "))" }
        let subject = ScreenText.clean(d.look.subject, max: 150)
        q += subject.isEmpty ? " without a subject" : " about “\(subject)”"
        if !d.files.isEmpty { q += ", with \(d.files.count == 1 ? "the file" : "\(d.files.count) files:") \(d.files.map { "“\(ScreenText.clean($0.name, max: 100))”" }.joined(separator: ", "))" }
        return q + "?"
    }

    func describe(_ call: ToolCall) -> String {
        switch action(call) {
        case "list": "Looking at your newest mails"
        case "read": "Reading a mail"
        case "draft": "Writing a mail draft"
        case "reply": "Writing a reply"
        case "send": "Sending the mail"
        default: "Using Mail"
        }
    }

    // MARK: Doing it

    func run(_ call: ToolCall, stopped: @escaping @Sendable () -> Bool) async throws -> DirectResult {
        if isPrivate { throw DirectError("The user told Bubble to stay out of Mail.") }
        switch action(call) {
        case "list": return try await list(call, stopped)
        case "read": return try await read(call, stopped)
        case "draft": return try await draft(call, stopped)
        case "reply": return try await reply(call, stopped)
        case "send": return try await send(call, stopped)
        default: throw DirectError("Unknown action. Use list, read, draft, reply or send.")
        }
    }

    private struct Mail: Decodable { var id: Int; var account, box, from, subject: String; var date: Double; var unread: Bool }
    private struct Listing: Decodable { var mails: [Mail]; var looked: Int; var partial: Bool }

    private func list(_ call: ToolCall, _ stopped: @escaping @Sendable () -> Bool) async throws -> DirectResult {
        let count = min(max(Int(arg(call, "count")) ?? 10, 1), 30), unread = yes(call, "unread")
        struct Ask: Encodable { var count, look: Int; var unread: Bool; var seconds: Int }
        let found: Listing = try await Self.ask(Self.listScript, Ask(count: count, look: unread ? 50 : count, unread: unread, seconds: 30), limit: 45, stopped)
        let mails = found.mails.sorted { $0.date > $1.date }.prefix(count)
        let late = found.partial ? " Mail was slow or didn't open every inbox, so some may be missing." : ""
        if mails.isEmpty {
            return DirectResult((unread ? "No unread mails among the newest \(found.looked) looked at." : "No mails found in the inbox.") + late)
        }
        let lines = mails.map { m in
            "| \(name(Ref(id: m.id, account: m.account, box: m.box))) \(m.unread ? "unread" : "read") · \(Self.day(m.date)) · \(Self.person(m.from)) · \(ScreenText.clean(m.subject, max: 150))"
        }
        return DirectResult("\(mails.count) \(unread ? "unread among the newest \(found.looked) looked at" : "newest").\(late)\n" + Direct.quoted(lines.joined(separator: "\n"), from: "the inbox"))
    }

    private struct Letter: Decodable {
        var problem: String?
        var id: Int?, account, box, from, subject, text: String?, to, cc, files: [String]?, date: Double?, cut: Bool?
    }

    private struct Which: Encodable { var id: Int?; var account = "", box = "", selected = false; var body: String?, all: Bool? }
    private func which(_ call: ToolCall) throws -> Which {
        let id = arg(call, "id").lowercased()
        if id.isEmpty || id == "selected" { return Which(selected: true) }
        guard let r = refs[id] else { throw DirectError("There is no mail “\(ScreenText.clean(id, max: 20))”. Use list first, or leave id out for the mail selected in Mail.") }
        return Which(id: r.id, account: r.account, box: r.box, selected: r.selected)
    }
    private static func explain(_ problem: String) -> DirectError {
        switch problem {
        case "none selected": DirectError("No mail is selected in Mail. Use list, or ask the user to select one.")
        case "many selected": DirectError("More than one mail is selected in Mail. The user should select just one, or use list.")
        case "other selected": DirectError("Another mail is selected now. Read the selected mail again first.")
        default: DirectError("That mail is no longer there. Use list again.")
        }
    }

    private func read(_ call: ToolCall, _ stopped: @escaping @Sendable () -> Bool) async throws -> DirectResult {
        let which = try which(call)
        let m: Letter = try await Self.ask(Self.readScript, which, limit: 40, stopped)
        if let p = m.problem { throw Self.explain(p) }
        let label = name(Ref(id: m.id ?? 0, account: m.account ?? "", box: m.box ?? "", selected: which.selected))
        var head = ["From: \(Self.person(m.from ?? ""))", "To: \(Self.few(m.to ?? []))"]
        if let cc = m.cc, !cc.isEmpty { head.append("Cc: \(Self.few(cc))") }
        head += ["Date: \(Self.day(m.date ?? 0))", "Subject: \(ScreenText.clean(m.subject ?? "", max: 300))"]
        if let f = m.files, !f.isEmpty { head.append("Attachments: \(f.prefix(20).map { ScreenText.clean($0, max: 80) }.joined(separator: ", "))") }
        let (text, cut) = Self.body(m.text ?? "")
        var note = "Mail \(label)."
        if text.isEmpty { note += " It has no readable text, or Mail hasn't downloaded it yet." }
        if cut || m.cut == true { note += " It is long; only the first part is here." }
        let lines = (head + [""] + text.components(separatedBy: "\n")).map { "| " + $0 }
        return DirectResult(note + "\n" + Direct.quoted(lines.joined(separator: "\n"), from: "a mail"))
    }

    private struct Made: Decodable { var problem: String?; var draft: Int? }

    private func draft(_ call: ToolCall, _ stopped: @escaping @Sendable () -> Bool) async throws -> DirectResult {
        let to = try addresses(arg(call, "to")), cc = try addresses(arg(call, "cc"))
        if to.count + cc.count > 30 { throw DirectError("That is more than 30 recipients. The user should send such a mail themself.") }
        let body = try text(call), subject = ScreenText.clean(call.arguments["subject"] ?? "", max: 300)
        if to.isEmpty, cc.isEmpty, body.isEmpty, subject.isEmpty { throw DirectError("Say what the mail is: to, subject and body.") }
        let files = try await Self.files(arg(call, "attachments"))
        struct Ask: Encodable { var to, cc: [String]; var subject, body: String }
        let made: Made = try await Self.ask(Self.draftScript, Ask(to: to, cc: cc, subject: subject, body: body + (files.isEmpty ? "" : "\n\n")), limit: 30, stopped, half: Self.halfMade)
        return try await finish(made, body: body, files: files, to: to, cc: cc, stopped)
    }

    private func reply(_ call: ToolCall, _ stopped: @escaping @Sendable () -> Bool) async throws -> DirectResult {
        var which = try which(call)
        let body = try text(call)
        if body.isEmpty { throw DirectError("Say what the reply should be, in body.") }
        let files = try await Self.files(arg(call, "attachments"))
        which.body = body; which.all = yes(call, "all")
        let made: Made = try await Self.ask(Self.replyScript, which, limit: 40, stopped, half: Self.halfMade)
        if let p = made.problem { throw Self.explain(p) }
        return try await finish(made, body: body, files: files, to: nil, cc: nil, stopped)
    }

    private static let halfMade = " A half-made draft may be open in Mail; nothing was sent."
    private struct State: Decodable { var state: String? }
    private struct Pick: Encodable { var draft: Int; var state: String? }

    /// Adds the files, then reads the window back: only what Mail really shows is reported, and later sent.
    private func finish(_ made: Made, body: String, files: [FileStamp], to: [String]?, cc: [String]?, _ stopped: @escaping @Sendable () -> Bool) async throws -> DirectResult {
        guard let number = made.draft else { throw DirectError("Mail didn't open the draft.\(Self.halfMade)") }
        // Mail comes forward only now, and not at all while the user goes on typing to Bubble. The draft is open either way.
        if await Typing.shared.finish(stopped) == nil {
            _ = try await Self.script("Application(\"com.apple.mail\").activate(); \"{}\"", [], java: true, limit: 10, stopped, half: Self.halfMade)
        }
        var (raw, look) = try await settled(number, stopped)
        var doubts: [String] = []
        if !files.isEmpty {
            let before = look.files
            _ = try await Self.script(Self.attachScript, ["attach", "\(number)"] + files.map(\.path), java: false, limit: 60, stopped, half: Self.halfMade)
            (raw, look) = try await settled(number, stopped)
            if look.files - before != files.count { doubts.append("Mail doesn't show whether the \(files.count == 1 ? "file is" : "\(files.count) files are") attached.") }
        }
        let same: ([String], [String]) -> Bool = { Set($0.map { $0.lowercased() }) == Set($1.map { $0.lowercased() }) }
        if let to, let cc, !same(look.to, to) || !Set(cc.map { $0.lowercased() }).isSubset(of: Set(look.cc.map { $0.lowercased() })) { doubts.append("The recipients in the draft aren't the ones asked for.") }
        if !Self.squeeze(look.text).contains(Self.squeeze(body)) { doubts.append("Bubble can't see its text in the draft.") }
        let id = "d\(drafts.count + 1)"
        let d = Draft(number: number, raw: raw, look: look, files: files, doubt: doubts.isEmpty ? nil : doubts.joined(separator: " "))
        drafts[id] = d
        lastDraft = id
        let people = look.to + look.cc
        History.shared.add("Opened a mail draft\(people.isEmpty ? "" : " to \(Self.few(people))")")
        var out = "Draft \(id) is open in Mail, not sent. To: \(look.to.isEmpty ? "nobody yet" : Self.few(look.to))."
        if !look.cc.isEmpty { out += " Cc: \(Self.few(look.cc))." }
        if !look.bcc.isEmpty { out += " Bcc: \(Self.few(look.bcc))." }
        if to != nil { out += " Subject: \(ScreenText.clean(look.subject, max: 150))." }
        if !files.isEmpty, doubts.isEmpty { out += " Attached \(files.count) of \(files.count) files." }
        if let doubt = d.doubt { out += " \(doubt) Bubble won't send it; the user should check it and press Send." }
        return DirectResult(out)
    }

    private func settled(_ number: Int, _ stopped: @escaping @Sendable () -> Bool) async throws -> (String, Look) {
        let s: State = try await Self.ask(Self.lookScript, Pick(draft: number), limit: 30, stopped, half: Self.halfMade)
        guard let raw = s.state, let look = Self.look(raw) else { throw DirectError("Mail didn't show the draft.\(Self.halfMade)") }
        return (raw, look)
    }
    private static func look(_ raw: String) -> Look? { try? JSONDecoder().decode(Look.self, from: Data(raw.utf8)) }

    private struct Sent: Decodable { var gone: Bool?, changed: String?, ok: Bool?, start: Double? }
    private struct Found: Decodable { var place: String }

    private func send(_ call: ToolCall, _ stopped: @escaping @Sendable () -> Bool) async throws -> DirectResult {
        guard let id = draftID(call), let d = drafts[id] else { throw DirectError("Only a draft made with this tool can be sent.") }
        if let why = refusal(d) { throw DirectError("Not sent: \(why)") }
        guard asked.removeValue(forKey: call.id) == Asked(draft: id, raw: d.raw) else {
            throw DirectError("Not sent: the draft is not the one the user was asked about. Call send again to ask anew.")
        }
        let old = d.files
        let intact = await Task.detached { old.allSatisfy { (try? Self.stamp($0.path)) == $0 } }.value
        guard intact else { throw DirectError("Not sent: an attached file has changed or is gone since the draft was made. Make a new draft.") }
        if stopped() { throw DirectError("Stopped. Nothing was sent.") }

        // From here on the draft can't be sent a second time, unless Mail surely didn't get the order.
        drafts[id]?.tried = true
        let s: Sent
        do {
            s = try await Self.ask(Self.sendScript, Pick(draft: d.number, state: d.raw), limit: 60, stopped,
                                   half: " It is not known whether the mail was sent. The user should look in Sent and Outbox; don't send it again.")
        } catch let e as DirectError {
            if e.text == Self.denied.text || e.text == Self.tooBig.text { drafts[id]?.tried = false }
            throw e
        }
        if s.gone == true { throw DirectError("Not sent: the draft is no longer open in Mail.") }
        if let raw = s.changed {
            drafts[id]?.tried = false
            guard let now = Self.look(raw), now.visible || !d.look.visible else {
                drafts[id]?.doubt = "The draft window was closed."
                throw DirectError("Not sent: the draft window was closed.")
            }
            if now.files != d.look.files { drafts[id]?.doubt = "The attachments were changed." }
            drafts[id]?.raw = raw
            drafts[id]?.look = now
            throw DirectError("Not sent: the draft was changed after Bubble last looked. \(now.files != d.look.files ? "Its attachments changed, so the user should press Send." : "If the user still wants it sent, call send again; Bubble asks about the new version.")")
        }
        if s.ok == false { throw DirectError("Mail said it could not send this. The user should look at the draft and the Outbox.") }

        struct Seek: Encodable { var subject: String; var people: [String]; var start: Double; var seconds: Int }
        let people = d.look.to + d.look.cc + d.look.bcc
        let seek = Seek(subject: d.look.subject, people: people.map { $0.lowercased() }, start: s.start ?? 0, seconds: 20)
        let place = (try? await Self.ask(Self.checkScript, seek, limit: 35, stopped) as Found)?.place ?? ""
        let whom = Self.few(people)
        switch place {
        case "sent":
            History.shared.add("Sent a mail to \(whom)")
            return DirectResult("Sent to \(whom). It is in the Sent mailbox.")
        case "outbox":
            History.shared.add("Handed a mail to \(whom) to Mail; it was still in the Outbox")
            return DirectResult("Not gone yet: the mail to \(whom) is waiting in Mail's Outbox. Mail sends it when it can. Don't send it again.")
        default:
            History.shared.add("Handed a mail to \(whom) to Mail")
            return DirectResult("Mail took the mail to \(whom), but Bubble hasn't seen it in Sent yet. The user should check Sent. Don't send it again.")
        }
    }

    // MARK: Checking what the AI gives

    private func name(_ r: Ref) -> String {
        if let known = refs.first(where: { $0.value == r }) { return known.key }
        let id = "m\(refs.count + 1)"
        refs[id] = r
        return id
    }

    nonisolated private static func isAddress(_ s: String) -> Bool {
        s.utf8.count <= 254 && !s.contains("..")
            && s.range(of: "^[A-Za-z0-9_][A-Za-z0-9._%+'-]*@[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+\\z", options: .regularExpression) != nil
    }

    private func addresses(_ text: String) throws -> [String] {
        var out: [String] = []
        for part in text.split(whereSeparator: { $0 == "," || $0 == ";" || $0.isNewline }) {
            var one = part.trimmingCharacters(in: .whitespaces)
            if one.isEmpty { continue }
            if one.hasSuffix(">"), let open = one.lastIndex(of: "<") { one = String(one[one.index(after: open)...].dropLast()) }
            guard Self.isAddress(one) else {
                throw DirectError("“\(ScreenText.clean(one, max: 60))” is not a full mail address. Find it with list or ask the user for it; never guess one.")
            }
            if !out.contains(where: { $0.lowercased() == one.lowercased() }) { out.append(one) }
        }
        return out
    }

    private func text(_ call: ToolCall) throws -> String {
        let body = arg(call, "body").replacingOccurrences(of: "\r\n", with: "\n")
        if body.utf16.count > 20_000 { throw DirectError("The text is too long for one mail (over 20,000 characters).") }
        return String(String.UnicodeScalarView(body.unicodeScalars.filter { $0 == "\n" || $0 == "\t" || $0.properties.generalCategory != .control && $0 != "\u{FFFC}" }))
    }

    nonisolated private static func files(_ list: String) async throws -> [FileStamp] {
        let paths = list.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if paths.isEmpty { return [] }
        if paths.count > 10 { throw DirectError("At most 10 files fit in one mail here.") }
        return try await Task.detached {
            var out: [FileStamp] = []
            for p in paths { let f = try stamp(p); if !out.contains(f) { out.append(f) } }
            if out.reduce(0, { $0 + $1.size }) > 25_000_000 { throw DirectError("The files are over 25 MB together, which most mail services refuse.") }
            return out
        }.value
    }

    private nonisolated static let keyFiles: Set = ["pem", "ppk", "p8", "p12", "pfx", "jks", "keystore", "keychain", "keychain-db", "kdb", "kdbx", "asc", "gpg", "pgp",
                                                    "ovpn", "mobileconfig", "env", "1pux", "opvault", "agilekeychain", "wallet", "netrc", "rdp"]

    /// Follows links first, so a harmless name can't lead to a private file.
    nonisolated private static func stamp(_ path: String) throws -> FileStamp {
        let full = (path as NSString).expandingTildeInPath
        guard full.hasPrefix("/") else { throw DirectError("Give the full path of each file, starting with /.") }
        let url = URL(fileURLWithPath: full).resolvingSymlinksInPath().standardizedFileURL
        let real = url.path, low = real.lowercased(), shown = "“\(ScreenText.clean(url.lastPathComponent, max: 80))”"
        let home = NSHomeDirectory().lowercased()
        let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isHiddenKey, .fileSizeKey, .contentModificationDateKey, .isDirectoryKey])
        guard let info else { throw DirectError("There is no file \(shown) there, or Bubble may not read it.") }
        if info.isDirectory == true { throw DirectError("\(shown) is a folder. Only single files can be attached.") }
        guard info.isRegularFile == true, let size = info.fileSize, let changed = info.contentModificationDate else { throw DirectError("\(shown) is not an ordinary file.") }
        if low.hasPrefix(home + "/library/") || ["/library/", "/system/", "/private/etc/", "/private/var/db/", "/etc/"].contains(where: low.hasPrefix) {
            throw DirectError("\(shown) is in a Library or system folder. Bubble doesn't attach files from there.")
        }
        if info.isHidden == true || url.pathComponents.contains(where: { $0.hasPrefix(".") }) { throw DirectError("\(shown) is hidden. Bubble doesn't attach hidden files.") }
        let secret = DirectError("\(shown) looks like a key or password file. Bubble never mails those.")
        let kind = url.pathExtension.lowercased(), stem = url.deletingPathExtension().lastPathComponent
        if keyFiles.contains(kind) || RiskRules.isSecretField(stem.replacingOccurrences(of: "_", with: " ")) || stem.lowercased().hasPrefix("id_") && ["", "pub"].contains(kind) { throw secret }
        guard let file = try? FileHandle(forReadingFrom: url) else { throw DirectError("Bubble may not read \(shown). The user can allow it in System Settings › Privacy & Security › Files & Folders.") }
        defer { try? file.close() }
        let head = (try? file.read(upToCount: 4096)) ?? Data()
        // Keynote files end in .key too, but are zip files inside.
        if kind == "key", !head.starts(with: [0x50, 0x4B]) { throw secret }
        if String(decoding: head, as: UTF8.self).contains("PRIVATE KEY") { throw secret }
        return FileStamp(path: real, name: url.lastPathComponent, size: size, changed: changed)
    }

    // MARK: Tidying what mails say

    nonisolated private static func day(_ ms: Double) -> String {
        ms <= 0 ? "no date" : Date(timeIntervalSince1970: ms / 1000).formatted(.dateTime.day().month(.abbreviated).year().hour().minute())
    }
    /// The real address always comes last and whole, whatever the name pretends to be.
    nonisolated private static func person(_ from: String) -> String {
        guard from.hasSuffix(">"), let open = from.lastIndex(of: "<") else { return ScreenText.clean(from, max: 254) }
        let address = ScreenText.clean(String(from[from.index(after: open)...].dropLast()), max: 254)
        let name = ScreenText.clean(String(from[..<open]), max: 60)
        return name.isEmpty ? address : "\(name) <\(address)>"
    }
    nonisolated private static func few(_ people: [String]) -> String {
        people.prefix(30).map { ScreenText.clean($0, max: 254) }.joined(separator: ", ") + (people.count > 30 ? " and \(people.count - 30) more" : "")
    }
    nonisolated private static func squeeze(_ s: String) -> String { String(String.UnicodeScalarView(s.unicodeScalars.filter { !$0.properties.isWhitespace })) }

    /// Links become "[link to site.com]": their long addresses only serve tracking.
    nonisolated private static func body(_ text: String) -> (String, Bool) {
        var t = text
        if let links = try? NSRegularExpression(pattern: "\\b(?:https?://|www\\.)[^\\s<>\"]+", options: .caseInsensitive) {
            for m in links.matches(in: t, range: NSRange(t.startIndex..., in: t)).reversed() {
                guard let r = Range(m.range, in: t) else { continue }
                let link = String(t[r])
                let host = URL(string: link.lowercased().hasPrefix("http") ? link : "https://" + link)?.host() ?? "a website"
                t.replaceSubrange(r, with: "[link to \(host.suffix(60))]")
            }
        }
        var lines: [String] = [], size = 0
        for raw in t.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = ScreenText.clean(String(raw), max: 3000)
            if line.isEmpty, lines.last?.isEmpty ?? true { continue }
            size += line.count + 1
            if size > 12_000 { return (lines.joined(separator: "\n"), true) }
            lines.append(line)
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return (lines.joined(separator: "\n"), false)
    }

    // MARK: Talking to Mail

    nonisolated private static let denied = DirectError("macOS doesn't let Bubble use Mail. The user must turn on Mail under Bubble in System Settings › Privacy & Security › Automation.")
    nonisolated private static let tooBig = DirectError("This draft is too long for Bubble to handle. The user should press Send in Mail. Nothing was sent.")

    private struct NoAccount: Decodable { var none: Bool? }
    /// Runs one of the fixed scripts below. The values travel as one plain ASCII JSON argument, so no letter changes on the way.
    nonisolated private static func ask<In: Encodable, Out: Decodable>(_ script: String, _ value: In, limit: Double, _ stopped: @escaping @Sendable () -> Bool, half: String = "") async throws -> Out {
        var ascii = ""
        for unit in String(decoding: try JSONEncoder().encode(value), as: UTF8.self).utf16 {
            if unit < 127 { ascii.unicodeScalars.append(Unicode.Scalar(UInt8(unit))) } else { ascii += String(format: "\\u%04x", Int(unit)) }
        }
        if ascii.utf8.count > 700_000 { throw tooBig }
        let out = try await self.script(shared + script, [ascii], java: true, limit: limit, stopped, half: half)
        if (try? JSONDecoder().decode(NoAccount.self, from: out))?.none == true { throw DirectError("Mail has no mail account set up on this Mac. The user can add one in Mail › Add Account.") }
        guard let answer = try? JSONDecoder().decode(Out.self, from: out) else { throw DirectError("Mail gave an answer Bubble can't read.\(half)") }
        return answer
    }

    /// Whether macOS will first ask the user about Mail. Asking this never shows anything.
    nonisolated private static func permission() -> OSStatus {
        let mail = NSAppleEventDescriptor(bundleIdentifier: "com.apple.mail")
        guard let target = mail.aeDesc else { return noErr }
        return AEDeterminePermissionToAutomateTarget(target, typeWildCard, typeWildCard, false)
    }

    nonisolated private static func script(_ source: String, _ arguments: [String], java: Bool, limit: Double, _ stopped: @escaping @Sendable () -> Bool, half: String) async throws -> Data {
        try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                done.resume(with: Result { try perform(source, arguments, java: java, limit: limit, stopped, half: half) })
            }
        }
    }

    nonisolated private static func perform(_ source: String, _ arguments: [String], java: Bool, limit: Double, _ stopped: () -> Bool, half: String) throws -> Data {
        if stopped() { throw DirectError("Stopped.\(half)") }
        let status = permission()
        if status == OSStatus(errAEEventNotPermitted) { throw denied }
        // Time for the user to answer macOS, or for Mail to start.
        let limit = status == noErr ? limit : limit + 60
        let p = Process(), out = Pipe(), err = Pipe(), ended = DispatchSemaphore(value: 0), readers = DispatchGroup()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = (java ? ["-l", "JavaScript"] : []) + ["-e", source] + arguments
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = err
        p.terminationHandler = { _ in ended.signal() }
        do { try p.run() } catch { throw DirectError("Bubble couldn't talk to Mail.\(half)") }
        final class Box: @unchecked Sendable { var data = Data() }
        let said = Box(), wrong = Box()
        for (pipe, box) in [(out, said), (err, wrong)] {
            DispatchQueue.global(qos: .userInitiated).async(group: readers) { box.data = pipe.fileHandleForReading.readDataToEndOfFile() }
        }
        let end = Date(timeIntervalSinceNow: limit)
        while ended.wait(timeout: .now() + 0.1) == .timedOut {
            let halt = stopped()
            guard halt || Date() > end else { continue }
            p.terminate()
            if ended.wait(timeout: .now() + 1) == .timedOut { kill(p.processIdentifier, SIGKILL) }
            throw DirectError(halt ? "Stopped.\(half)" : "Mail took too long to answer.\(half)")
        }
        _ = readers.wait(timeout: .now() + 2)
        if p.terminationStatus == 0 { return said.data }
        let why = String(decoding: wrong.data, as: UTF8.self)
        if why.contains("-1743") { throw denied }
        throw DirectError("Mail reported a problem (\(ScreenText.clean(why, max: 160))).\(half)")
    }

    // MARK: The scripts. Fixed text; values only ever arrive as arguments.

    /// `newest` never asks Mail to search: it only looks at one end of a mailbox. A mail that moves up meanwhile is read again.
    nonisolated private static let shared = #"""
    const M = Application("Mail");
    function newest(box, n, end, get) {
      const total = box.messages.length, out = [], seen = {};
      if (!total) return out;
      const last = total > 1 && box.messages[total - 1].dateReceived() > box.messages[0].dateReceived();
      for (let i = 0; i < Math.min(n, total) && Date.now() < end; i++) {
        for (let turn = 0; turn < 3; turn++) {
          const m = box.messages[last ? total - 1 - i : i], id = m.id(), one = get(m, id);
          if (m.id() !== id) continue;
          if (!seen[id]) { seen[id] = true; if (one) out.push(one); }
          break;
        }
      }
      return out;
    }
    function find(o) {
      if (o.selected) {
        const s = M.selection() || [];
        if (s.length !== 1) return s.length ? "many selected" : "none selected";
        if (o.id != null && s[0].id() !== o.id) return "other selected";
        return s[0];
      }
      try {
        const m = M.accounts.byId(o.account).mailboxes.byName(o.box).messages.byId(o.id);
        return m.id() === o.id ? m : "gone";
      } catch (e) { return "gone"; }
    }
    function look(n) {
      const d = M.outgoingMessages.byId(n), t = d.content() || "";
      let f = 0;
      try { f = d.content.attachments.length; } catch (e) {}
      return JSON.stringify({ visible: d.visible() === true, sender: d.sender() || "", subject: d.subject() || "",
        to: d.toRecipients.address(), cc: d.ccRecipients.address(), bcc: d.bccRecipients.address(),
        text: t.replace(/\s+/g, " ").trim(), files: Math.max(f, (t.match(/\uFFFC/g) || []).length) });
    }
    function run(argv) {
      if (!M.accounts.id().length) return JSON.stringify({ none: true });
      return JSON.stringify(work(JSON.parse(argv[0])));
    }

    """#

    nonisolated private static let listScript = #"""
    function work(o) {
      const end = Date.now() + o.seconds * 1000, ids = M.accounts.id(), on = M.accounts.enabled();
      let mails = [], looked = 0, partial = false, opened = 0;
      const get = (account, box) => (m, id) => {
        looked++;
        const unread = !m.readStatus();
        if ((o.unread && !unread) || m.deletedStatus()) return null;
        return { id: id, account: account || m.mailbox.account.id(), box: box || m.mailbox.name(), from: m.sender() || "", subject: m.subject() || "",
                 date: +m.dateReceived() || 0, unread: unread };
      };
      ids.forEach((id, i) => {
        if (!on[i]) return;
        try {
          const a = M.accounts.byId(id), name = a.mailboxes.name().find(x => /^inbox$/i.test(x));
          if (!name) { partial = true; return; }
          mails = mails.concat(newest(a.mailboxes.byName(name), o.look, end, get(id, name)));
          opened++;
        } catch (e) { partial = true; }
      });
      if (!opened) { mails = newest(M.inbox, o.look, end, get("", "")); partial = false; }
      return { mails: mails, looked: looked, partial: partial || Date.now() >= end };
    }
    """#

    nonisolated private static let readScript = #"""
    function work(o) {
      const m = find(o);
      if (typeof m === "string") return { problem: m };
      const t = m.content() || "";
      let files = [], account = o.account, box = o.box;
      try { files = m.mailAttachments.name(); } catch (e) {}
      if (o.selected) { try { box = m.mailbox.name(); account = m.mailbox.account.id(); } catch (e) {} }
      return { id: m.id(), account: account, box: box, from: m.sender() || "", subject: m.subject() || "", date: +m.dateReceived() || 0,
               to: m.toRecipients.address(), cc: m.ccRecipients.address(), files: files, text: t.slice(0, 40000), cut: t.length > 40000 };
    }
    """#

    nonisolated private static let draftScript = #"""
    function work(o) {
      const d = M.OutgoingMessage({ subject: o.subject, content: o.body, visible: true });
      M.outgoingMessages.push(d);
      o.to.forEach(a => d.toRecipients.push(M.ToRecipient({ address: a })));
      o.cc.forEach(a => d.ccRecipients.push(M.CcRecipient({ address: a })));
      return { draft: d.id() };
    }
    """#

    /// Mail can't add to its own quote by script, so the text and the quoted mail are written together.
    nonisolated private static let replyScript = #"""
    function work(o) {
      const m = find(o);
      if (typeof m === "string") return { problem: m };
      let t = (m.content() || "").replace(/\uFFFC/g, "").replace(/\r\n?|\u2028|\u2029/g, "\n").trim();
      if (t.length > 20000) t = t.slice(0, 20000) + "\n[…]";
      const quote = "On " + m.dateSent().toLocaleString() + ", " + m.sender() + " wrote:\n" + t.split("\n").map(x => "> " + x).join("\n");
      const r = M.reply(m, { openingWindow: true, replyToAll: o.all === true });
      delay(1);
      const n = r.id(), d = M.outgoingMessages.byId(n);
      d.content = o.body + "\n\n" + quote + "\n";
      return { draft: n };
    }
    """#

    /// Waits until Mail has finished adding a signature, quote or file.
    nonisolated private static let lookScript = #"""
    function work(o) {
      let last = look(o.draft);
      for (let i = 0; i < 8; i++) {
        delay(0.6);
        const now = look(o.draft);
        if (now === last) break;
        last = now;
      }
      return { state: last };
    }
    """#

    nonisolated private static let sendScript = #"""
    function work(o) {
      if (!M.outgoingMessages.id().includes(o.draft)) return { gone: true };
      const now = look(o.draft);
      if (now !== o.state) return { changed: now };
      const start = Date.now(), ok = M.outgoingMessages.byId(o.draft).send();
      return { ok: ok !== false, start: start };
    }
    """#

    nonisolated private static let checkScript = #"""
    function work(o) {
      const end = Date.now() + o.seconds * 1000;
      let waiting = false;
      const mine = m => (m.subject() || "") === o.subject
        && m.toRecipients.address().concat(m.ccRecipients.address(), m.bccRecipients.address()).some(a => o.people.includes((a || "").toLowerCase()));
      while (Date.now() < end) {
        delay(1.5);
        waiting = false;
        try { waiting = newest(M.outbox, 10, end, m => mine(m)).length > 0; } catch (e) {}
        if (waiting) continue;
        const boxes = [M.sentMailbox];
        try { M.sentMailbox.mailboxes.name().forEach((x, i) => boxes.push(M.sentMailbox.mailboxes[i])); } catch (e) {}
        for (const box of boxes) {
          try { if (newest(box, 6, end, m => +m.dateSent() >= o.start - 3000 && mine(m)).length) return { place: "sent" }; } catch (e) {}
        }
      }
      return { place: waiting ? "outbox" : "unknown" };
    }
    """#

    nonisolated private static let attachScript = #"""
    on run argv
      set n to (item 2 of argv) as integer
      set fs to {}
      repeat with i from 3 to count of argv
        set end of fs to (POSIX file (item i of argv)) as alias
      end repeat
      tell application "Mail"
        set d to outgoing message id n
        repeat with f in fs
          tell content of d to make new attachment with properties {file name:(contents of f)} at after the last paragraph
          delay 0.5
        end repeat
      end tell
      return "ok"
    end run
    """#
}
