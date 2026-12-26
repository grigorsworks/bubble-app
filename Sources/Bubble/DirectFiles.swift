import AppKit
import PDFKit
import UniformTypeIdentifiers

/// Files without clicking through Finder: find, read, open, and put many in order in one go.
/// The whole list is worked out first, each file is checked on disk afterwards, and it can all be taken back as one step.
@MainActor final class DirectFiles: DirectTools {
    let tools = [
        ToolSpec(name: "find_files", description: "Find files anywhere in the user's folders, or list one folder (give only folder). Shows paths, sizes, dates. files = \"found\" in organise_files means every file of the last result.",
                 arguments: ["name": "words from the name, or a pattern like *.pdf", "words": "words inside the file",
                             "kind": "pdf, image, video, audio, document, spreadsheet, presentation, archive, folder, or an extension",
                             "after": "from this day on, YYYY-MM-DD", "before": "up to and including this day, YYYY-MM-DD",
                             "folder": "such as ~/Downloads", "sort": "newest (default), oldest, largest or name"], required: []),
        ToolSpec(name: "read_file", description: "Read the text of a file: text, PDF, Word, RTF. Long ones come in parts.",
                 arguments: ["path": "the file", "pages": "PDF only, such as 3 or 2-5", "from": "position to continue from"], required: ["path"]),
        ToolSpec(name: "open_file", description: "Open a file or folder in its app, or show it in Finder.",
                 arguments: ["path": "the file or folder", "show": "yes = only show it in Finder"], required: ["path"]),
        ToolSpec(name: "organise_files", description: "Move, copy, rename or bin many files in ONE call, or make folders. Never overwrites; can be undone. Give files, or folder and pattern.",
                 arguments: ["action": "move, copy, rename, bin or new_folder", "files": "paths, one per line, or \"found\"",
                             "folder": "folder the pattern looks in, not deeper", "pattern": "such as *.png, *.jpg; */ means its folders",
                             "to": "destination folder, made if missing; for new_folder the new paths, one per line",
                             "names": "rename: new names, one per line in the order of files, or one template with {name}, {n} or {date}"], required: ["action"]),
    ]

    /// What the last search gave, for files = "found".
    private var found: [String] = []
    /// Folders Bubble has already been able to look into. Others may make macOS ask, which must only happen in `run`.
    private var looked: Set<String> = []
    /// What each question was about, so exactly that is done after the yes.
    private var judged: [String: (mark: String, question: String)] = [:]
    private var lastRead: FileText.Whole?

    // MARK: - Rules

    func risk(of call: ToolCall) -> Risk {
        do {
            switch call.name {
            case "read_file": _ = try FileRules.real(arg(call, "path")); return .safe
            case "open_file":
                let (question, mark) = try opening(call)
                guard let question else { return .safe }
                return ask(question, mark, call)
            case "organise_files":
                if needsLook(call) != nil { judged[key(call)] = nil; return .safe }   // `run` only looks then.
                let plan = try self.plan(call)
                guard let question = plan.question else { return .safe }
                return ask(question, plan.mark, call)
            default: return .safe
            }
        } catch {
            judged[key(call)] = nil
            // Anything else that is wrong is explained by `run`, which then does nothing.
            if let no = error as? FileNo, no.secret { return .never(no.text) }
            return .safe
        }
    }

    private func key(_ call: ToolCall) -> String {
        ([call.id, call.name] + call.arguments.sorted { $0.key < $1.key }.flatMap { [$0.key, $0.value] }).joined(separator: "\u{1}")
    }

    /// Bubble has been in this folder since it started, so macOS won't ask about it.
    func knows(_ folder: String) -> Bool { (try? FileRules.real(folder)).map(looked.contains) ?? false }

    private func ask(_ question: String, _ mark: String, _ call: ToolCall) -> Risk {
        let k = key(call)
        if let old = judged[k] {
            if old.mark == mark { return .ask(old.question) }
            // Same words, other files: it has to look like another question, so the old yes doesn't count.
            let new = old.question == question ? question + " (The files changed since I last asked.)" : question
            judged[k] = (mark, new)
            return .ask(new)
        }
        if judged.count > 60 { judged.removeAll() }
        judged[k] = (mark, question)
        return .ask(question)
    }

    private func approved(_ mark: String, _ call: ToolCall) throws {
        guard judged.removeValue(forKey: key(call))?.mark == mark else {
            throw DirectError("The files changed since the user was asked, so nothing was done. Look again, then call it again.")
        }
    }

    func describe(_ call: ToolCall) -> String {
        func last(_ k: String) -> String { FileRules.tidy((arg(call, k) as NSString).lastPathComponent) }
        switch call.name {
        case "find_files":
            let what = [arg(call, "name"), arg(call, "words"), arg(call, "kind")].first { !$0.isEmpty }
            return what.map { "Looking for “\(FileRules.tidy($0))” in your files" } ?? "Looking in \(last("folder").isEmpty ? "your files" : last("folder"))"
        case "read_file": return "Reading “\(last("path"))”"
        case "open_file": return yes(arg(call, "show")) ? "Showing “\(last("path"))” in Finder" : "Opening “\(last("path"))”"
        default:
            switch action(call) {
            case "move": return "Moving files to “\(last("to"))”"
            case "copy": return "Copying files to “\(last("to"))”"
            case "rename": return "Renaming files"
            case "bin": return "Putting files in the Bin"
            default: return "Making the folder “\(last("to"))”"
            }
        }
    }

    // MARK: - Doing

    func run(_ call: ToolCall, stopped: @escaping @Sendable () -> Bool) async throws -> DirectResult {
        do {
            switch call.name {
            case "find_files": return try await find(call, stopped)
            case "read_file": return try await read(call, stopped)
            case "open_file": return try await open(call, stopped)
            case "organise_files": return try await organise(call, stopped)
            default: throw DirectError("There is no tool called \(call.name).")
            }
        } catch let no as FileNo { throw DirectError(no.text) }
    }

    private func arg(_ call: ToolCall, _ name: String) -> String { (call.arguments[name] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    private func yes(_ s: String) -> Bool { ["yes", "true", "1"].contains(s.lowercased()) }
    private func action(_ call: ToolCall) -> String {
        let a = arg(call, "action").lowercased()
        return ["trash": "bin", "delete": "bin", "make_folder": "new_folder"][a] ?? a
    }

    // MARK: Find

    private func find(_ call: ToolCall, _ stopped: @escaping @Sendable () -> Bool) async throws -> DirectResult {
        var want = FileSearch(name: arg(call, "name"), words: arg(call, "words"), kind: arg(call, "kind").lowercased(), sort: arg(call, "sort").lowercased())
        want.after = try day(arg(call, "after"))
        want.before = try day(arg(call, "before")).flatMap { Calendar.current.date(byAdding: .day, value: 1, to: $0) }
        let asked = arg(call, "folder")
        let folder = asked.isEmpty ? FileRules.home : try FileRules.real(asked)
        guard FileRules.facts(folder)?.folder == true else { throw FileNo("“\(FileRules.short(folder))” is not a folder.") }
        let plain = want.name.isEmpty && want.words.isEmpty && want.kind.isEmpty && want.after == nil && want.before == nil
        if plain, asked.isEmpty { throw FileNo("Say what to look for, or which folder to list.") }

        let search = want
        var paths: [String], note = ""
        if plain {
            paths = try await FileRules.off(30) { try FileRules.list(folder) }
            looked.insert(folder)
        } else {
            let hits = try await spotlight(want, in: folder, stopped)
            paths = hits ?? []
            if hits == nil { note = "\nThe search was cut short, so there may be more." }
            // Spotlight doesn't know every drive and folder. Names can be looked up without it.
            if paths.isEmpty, want.words.isEmpty, !asked.isEmpty {
                let walked = try await FileRules.off(40) { try search.walk(folder, stopped) }
                paths = walked.paths
                if walked.cut { note = "\nThe folder is very big and wasn't searched to the end." }
            }
        }
        if stopped() { throw DirectError("Stopped.") }
        let all = paths
        let hits = try await FileRules.off(30) { search.sorted(all, all: plain) }
        found = hits.map(\.path)
        guard !hits.isEmpty else {
            return DirectResult((plain ? "\(FileRules.short(folder)) is empty (hidden files aren't shown)." : "Nothing found in \(FileRules.short(folder)). Try fewer or other words.") + note)
        }
        let shown = 60
        let lines = hits.prefix(shown).map(\.line).joined(separator: "\n")
        let more = hits.count > shown ? "\nShown: the first \(shown). \"found\" means all \(hits.count)." : ""
        return DirectResult("\(hits.count) found in \(FileRules.short(folder)).\(more)\(note)\n" + Direct.quoted(lines, from: "file names"))
    }

    private func day(_ s: String) throws -> Date? {
        if s.isEmpty { return nil }
        let today = Calendar.current.startOfDay(for: Date())
        if s.lowercased() == "today" { return today }
        if s.lowercased() == "yesterday" { return Calendar.current.date(byAdding: .day, value: -1, to: today) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; f.isLenient = false
        guard let d = f.date(from: s) else { throw FileNo("“\(FileRules.tidy(s))” is not a date like 2026-05-31.") }
        return d
    }

    /// nil when it took too long.
    private func spotlight(_ want: FileSearch, in folder: String, _ stopped: @Sendable () -> Bool) async throws -> [String]? {
        guard let predicate = want.predicate else { return [] }
        let q = NSMetadataQuery()
        q.predicate = predicate
        q.searchScopes = [URL(fileURLWithPath: folder)]
        q.sortDescriptors = [NSSortDescriptor(key: NSMetadataItemFSContentChangeDateKey, ascending: false)]
        guard q.start() else { return [] }
        defer { q.stop() }
        let end = Date().addingTimeInterval(15)
        while q.isGathering, Date() < end {
            if stopped() || Task.isCancelled { throw DirectError("Stopped.") }
            try? await Task.sleep(for: .milliseconds(40))
        }
        let whole = !q.isGathering
        q.disableUpdates()
        let paths = (0..<min(q.resultCount, 5000)).compactMap { (q.result(at: $0) as? NSMetadataItem)?.value(forAttribute: NSMetadataItemPathKey) as? String }
        return whole || !paths.isEmpty ? paths : nil
    }

    // MARK: Read

    private func read(_ call: ToolCall, _ stopped: @escaping @Sendable () -> Bool) async throws -> DirectResult {
        let path = try FileRules.real(arg(call, "path")), pages = arg(call, "pages")
        guard let facts = FileRules.facts(path) else { throw FileNo("There is no file at \(FileRules.short(path)). Use find_files.") }
        let from = arg(call, "from")
        guard let start = from.isEmpty ? 0 : Int(from), start >= 0 else { throw FileNo("from must be the number given with the last part.") }
        let whole: FileText.Whole
        if let old = lastRead, old.path == path, old.facts == facts, old.pages == pages { whole = old } else {
            whole = try await FileRules.off(60, late: "The file took too long to read. If it is in iCloud it may still be downloading; try again in a moment.") {
                try FileText.read(path, facts, pages: pages, stopped)
            }
            lastRead = whole
        }
        let part = try whole.part(from: start)
        let name = (path as NSString).lastPathComponent
        return DirectResult("\(FileRules.tidy(name)): \(whole.about)\(part.note)\n" + Direct.quoted(part.text, from: "the file “\(FileRules.tidy(name))”"))
    }

    // MARK: Open

    /// The question to ask first, if any, and what exactly it is about.
    private func opening(_ call: ToolCall) throws -> (question: String?, mark: String) {
        let path = try FileRules.real(arg(call, "path"))
        guard let f = FileRules.facts(path) else { throw FileNo("There is no file at \(FileRules.short(path)). Use find_files.") }
        let mark = "\(path)\u{1}\(f.inode)\u{1}\(f.changed)"
        if yes(arg(call, "show")) { return (nil, mark) }
        try Self.checkPrivate(path)
        let name = "“\(FileRules.tidy((path as NSString).lastPathComponent))” (in \(FileRules.short((path as NSString).deletingLastPathComponent)))"
        switch FileRules.nature(path, f) {
        case .plain: return (nil, mark)
        case .program: return ("Run \(name)? It is an app, installer or script and can change things on your Mac.", mark)
        case .unknown: return ("Open \(name)? I can't tell whether this kind of file is harmless.", mark)
        }
    }

    /// A saved link can lead to a private site, and a document can open a private app.
    static func checkPrivate(_ path: String) throws {
        let url = URL(fileURLWithPath: path), kind = url.pathExtension.lowercased()
        if Private.watchesSites, ["webloc", "url", "inetloc", "webarchive", "html", "htm"].contains(kind),
           let file = try? FileHandle(forReadingFrom: url), let data = try? file.read(upToCount: 65_536) {
            var address = ((try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any])?["URL"] as? String
            if address == nil, kind == "url" {
                address = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).first { $0.lowercased().hasPrefix("url=") }.map { String($0.dropFirst(4)) }
            }
            if let address, Private.blocks(address: address) { throw FileNo("you told me to stay out of that website.", secret: true) }
        }
        guard !Private.list.apps.isEmpty else { return }
        // An app is opened as itself, anything else in the app that macOS picks.
        guard let app = kind == "app" ? url : NSWorkspace.shared.urlForApplication(toOpen: url) else { return }
        let name = app.deletingPathExtension().lastPathComponent
        if Private.blocks(app: FrontApp(pid: 0, name: name, bundle: Bundle(url: app)?.bundleIdentifier ?? "")) { throw FileNo("you told me to stay out of \(FileRules.tidy(name)).", secret: true) }
    }

    private func open(_ call: ToolCall, _ stopped: @escaping @Sendable () -> Bool) async throws -> DirectResult {
        if let why = await Typing.shared.finish(stopped) { throw DirectError(why) }
        let (question, mark) = try opening(call)
        if question != nil { try approved(mark, call) }
        if stopped() { throw DirectError("Stopped.") }
        let path = try FileRules.real(arg(call, "path")), url = URL(fileURLWithPath: path), short = FileRules.short(path)
        if yes(arg(call, "show")) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return DirectResult("Asked Finder to show \(short).")
        }
        let how = NSWorkspace.OpenConfiguration()
        let starts = Opening.hasToStart(url.pathExtension.lowercased() == "app" ? url : NSWorkspace.shared.urlForApplication(toOpen: url))
        how.activates = !starts
        let once = FileOnce<(name: String, at: URL?)>()
        let app = try await withCheckedThrowingContinuation { (c: CheckedContinuation<(name: String, at: URL?), Error>) in
            once.set(c)
            NSWorkspace.shared.open(url, configuration: how) { app, error in
                if let error { once.finish(.failure(DirectError("It could not be opened: \(error.localizedDescription)"))) }
                else { once.finish(.success((app?.localizedName ?? "its app", app?.bundleURL))) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 20) { once.finish(.failure(DirectError("The app is still starting. Wait for it, don't open the file again."))) }
        }
        if starts, let at = app.at {
            if let why = await Typing.shared.finish(stopped) {
                return DirectResult("Opened \(short) in \(app.name)" + (why == Typing.why ? ", behind Bubble, because the user is writing to Bubble right now." : ". It was stopped before it came to the front."))
            }
            // The file is open already, so whatever macOS answers here, or if it never does, the work is done.
            let seen = FileFlag()
            Opening.forward(at) { _, _ in seen.raise() }
            for _ in 0..<250 where !seen.up && !stopped() { try? await Task.sleep(for: .milliseconds(20)) }
        }
        return DirectResult("Opened \(short) in \(app.name).")
    }

    // MARK: Organise

    /// The folder of a pattern that Bubble hasn't looked into yet and that macOS may ask about.
    private func needsLook(_ call: ToolCall) -> String? {
        guard arg(call, "files").isEmpty, !arg(call, "pattern").isEmpty, action(call) != "new_folder",
              let folder = try? FileRules.real(arg(call, "folder")), FileRules.guarded(folder), !looked.contains(folder) else { return nil }
        return folder
    }

    private func plan(_ call: ToolCall) throws -> FilePlan {
        let files = arg(call, "files"), names = arg(call, "names")
        return try FilePlan.make(action: action(call), files: files.lowercased() == "found" ? found : FileRules.lines(files), byHand: !files.isEmpty,
                                 folder: arg(call, "folder"), pattern: arg(call, "pattern"), to: arg(call, "to"), names: FileRules.lines(names))
    }

    private func organise(_ call: ToolCall, _ stopped: @escaping @Sendable () -> Bool) async throws -> DirectResult {
        if let folder = needsLook(call) {
            _ = try await FileRules.off(60) { try FileRules.list(folder) }
            looked.insert(folder)
            let n = try plan(call).items.count
            return DirectResult("Nothing is changed yet: I first had to look into \(FileRules.short(folder)). \(n) match. Call organise_files again with the same arguments to do it.")
        }
        let plan = try self.plan(call)
        if plan.question != nil { try approved(plan.mark, call) } else { judged[key(call)] = nil }
        let halt = FileFlag()
        let done = await withTaskCancellationHandler {
            await FileWork.carryOut(plan) { stopped() || halt.up }
        } onCancel: { halt.raise() }

        if !done.records.isEmpty || !done.made.isEmpty {
            let records = done.records, made = done.made, copies = plan.action == "copy"
            History.shared.add(done.title) { try await FileWork.takeBack(records, made: made, copies: copies) }
        }
        guard done.good > 0 else { throw DirectError(done.text) }
        return DirectResult(done.text)
    }
}

// MARK: - Rules for paths

/// A reason not to. `secret` means Bubble never does it, whatever the user says.
struct FileNo: Error { var text: String; var secret = false; init(_ t: String, secret: Bool = false) { text = t; self.secret = secret } }

struct FileFacts: Equatable, Sendable {
    var device: Int32, inode: UInt64, born: Int, bornNano: Int, changed: Int, size: Int64
    var folder: Bool, link: Bool, regular: Bool, runs: Bool, hidden: Bool
    /// The same thing, also after its app saved it anew, which gives it a new inode but keeps the birthday.
    func same(_ o: FileFacts) -> Bool { device == o.device && folder == o.folder && (inode == o.inode || (born == o.born && bornNano == o.bornNano)) }
}

enum FileRules {
    /// Folders that other computers or people may get to see.
    static func syncs(_ path: String) -> Bool {
        let p = path.lowercased()
        return ["dropbox", "onedrive", "google drive", "googledrive", "nextcloud", "owncloud", "box", "mega", "syncthing", "sync", "pcloud", "proton drive"].contains { p.contains("/" + $0) }
    }
    static let home = canonical(NSHomeDirectory()) ?? NSHomeDirectory()
    private static let usual: Set = ["desktop", "documents", "downloads", "movies", "music", "pictures", "public", "applications", "library", "sites"]
    private static let keyKinds: Set = ["pem", "p12", "pfx", "p8", "ppk", "jks", "keystore", "gpg", "pgp", "asc", "env", "ovpn", "keychain", "keychain-db", "kdb", "kdbx",
                                        "agilekeychain", "opvault", "1pux", "1pif", "1password", "bitwarden", "enpassdb", "dashlane", "psafe3", "wallet"]

    static func canonical(_ p: String) -> String? {
        guard let r = realpath(p, nil) else { return nil }
        defer { free(r) }
        return String(cString: r)
    }
    static func facts(_ p: String) -> FileFacts? {
        var s = stat()
        guard lstat(p, &s) == 0 else { return nil }
        let kind = s.st_mode & S_IFMT
        return FileFacts(device: s.st_dev, inode: s.st_ino, born: s.st_birthtimespec.tv_sec, bornNano: s.st_birthtimespec.tv_nsec, changed: s.st_mtimespec.tv_sec, size: s.st_size,
                         folder: kind == S_IFDIR, link: kind == S_IFLNK, regular: kind == S_IFREG, runs: s.st_mode & 0o111 != 0, hidden: s.st_flags & UInt32(UF_HIDDEN) != 0)
    }

    static func lines(_ s: String) -> [String] { s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
    /// For questions and lists: no invisible or direction-changing characters, never too long, the ending always visible.
    static func tidy(_ s: String, _ max: Int = 60) -> String {
        let t = String(String.UnicodeScalarView(s.unicodeScalars.filter { ![.control, .format, .lineSeparator, .paragraphSeparator, .privateUse].contains($0.properties.generalCategory) }))
        return t.count <= max ? t : t.prefix(max - 16) + "…" + t.suffix(15)
    }
    static func short(_ p: String) -> String { tidy(p == home ? "~" : p.hasPrefix(home + "/") ? "~" + p.dropFirst(home.count) : p, 200) }

    private static func absolute(_ raw: String) throws -> String {
        var p = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if p.count > 1, let q = p.first, "\"'“".contains(q), let e = p.last, "\"'”".contains(e) { p = String(p.dropFirst().dropLast()) }
        if p.lowercased().hasPrefix("file://"), let u = URL(string: p) { p = u.path }
        guard !p.isEmpty, !p.contains("\0") else { throw FileNo("Give the path of a file or folder.") }
        if p == "~" { return home }
        if p.hasPrefix("~/") { return home + p.dropFirst(1) }
        guard !p.hasPrefix("~") else { throw FileNo("Only the user's own folders can be used.") }
        return p.hasPrefix("/") ? p : home + "/" + p
    }

    /// The true place of a path, links and ".." followed, and allowed. It may not exist yet.
    static func real(_ raw: String) throws -> String {
        let p = try absolute(raw)
        if let r = canonical(p) { try check(r); return r }
        var parts = p.split(separator: "/").map(String.init), rest: [String] = []
        while let last = parts.popLast() {
            guard last != "..", last != "." else { throw FileNo("“\(tidy(p, 200))” doesn't exist.") }
            // A link to nowhere: writing "into" it would land somewhere else.
            if facts("/" + (parts + [last]).joined(separator: "/")) != nil { throw FileNo("“\(tidy(p, 200))” can't be reached.") }
            rest.insert(last, at: 0)
            if let r = canonical("/" + parts.joined(separator: "/")) {
                let full = (r == "/" ? "" : r) + "/" + rest.joined(separator: "/")
                try check(full)
                return full
            }
        }
        throw FileNo("“\(tidy(p, 200))” doesn't exist.")
    }

    /// Like `real`, for something to move, rename, copy or bin: the thing itself, not what a link points to.
    static func thing(_ raw: String) throws -> (path: String, facts: FileFacts) {
        var p = try absolute(raw)
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        let last = (p as NSString).lastPathComponent
        guard last != "..", last != ".", last != "/", let folder = canonical((p as NSString).deletingLastPathComponent) else { throw FileNo("“\(short(p))” doesn't exist.") }
        var path = (folder == "/" ? "" : folder) + "/" + last
        guard let f = facts(path) else { throw FileNo("“\(short(path))” doesn't exist.") }
        guard !f.link else { throw FileNo("“\(short(path))” is only a link to something else.") }
        // The way the name is really written on disk.
        path = canonical(path) ?? path
        try check(path)
        guard f.folder || f.regular else { throw FileNo("“\(short(path))” is not a normal file.") }
        let home = home.lowercased(), low = path.lowercased(), parts = low.split(separator: "/")
        if low == home || (home + "/").hasPrefix(low + "/") || ((low as NSString).deletingLastPathComponent == home && usual.contains((low as NSString).lastPathComponent))
            || (parts.first == "volumes" && parts.count < 3) || low == "/private/tmp" || low == "/private/var/tmp" {
            throw FileNo("“\(short(path))” is one of the Mac's own folders, so it stays where it is. Only what is inside can be organised.")
        }
        return (path, f)
    }

    /// Where Bubble may be at all. Expects a path without links.
    static func check(_ path: String) throws {
        let all = path.split(separator: "/").map(String.init), low = all.map { $0.lowercased() }, h = home.split(separator: "/").map { $0.lowercased() }
        var start: Int
        let off = FileNo("“\(short(path))” is outside the user's own folders, so Bubble leaves it alone.")
        let system = FileNo("“\(short(path))” belongs to macOS and the apps, so Bubble leaves it alone.")
        if low.starts(with: h) {
            start = h.count
            if low.count > start, low[start] == "library" { throw system }
        } else if low.first == "volumes" {
            start = min(2, low.count)
            if low.count > 1, low[1].hasPrefix(".") { throw off }
            let inside = Array(low.dropFirst(2))
            if let top = inside.first, ["system", "library", "private", "backups.backupdb"].contains(top) { throw system }
            if inside.count > 2, inside[0] == "users", inside[2] == "library" { throw system }
        } else if low.starts(with: ["private", "tmp"]) { start = 2 }
        else if low.starts(with: ["private", "var", "tmp"]) { start = 3 }
        else { throw off }

        var at = "/" + all.prefix(start).joined(separator: "/")
        for i in start..<max(start, all.count) {
            at += "/" + all[i]
            let f = facts(at)
            if isSecret(all[i], f) { throw FileNo("“\(tidy(all[i]))” holds keys or passwords, and those are only for you.", secret: true) }
            if low[i].hasPrefix(".") || f?.hidden == true { throw FileNo("“\(short(at))” is hidden, so Bubble leaves it alone.") }
            if i < all.count - 1, f?.folder != false, isPackage(all[i]) { throw FileNo("“\(short(at))” is an app or a closed package. Bubble doesn't touch its insides.") }
        }
    }

    static func isSecret(_ name: String, _ f: FileFacts?) -> Bool {
        let n = name.lowercased(), ext = (n as NSString).pathExtension, stem = (n as NSString).deletingPathExtension
        if keyKinds.contains(ext) || [".ssh", ".gnupg", ".aws", ".netrc", ".env"].contains(n) || n.hasPrefix(".env.") { return true }
        // Keynote uses .key too, but its files are folders or far bigger than any key.
        if ext == "key" { return f.map { !$0.folder && $0.size < 65_536 } ?? true }
        if f?.folder == true { return false }
        if ["id_rsa", "id_dsa", "id_ecdsa", "id_ed25519"].contains(where: n.hasPrefix) { return true }
        if ["credentials", "secrets", "passwords", "password", "logins", "wallet"].contains(stem) { return true }
        if ["csv", "json", "xml"].contains(ext), ["password", "client_secret", "service-account", "service_account", "bitwarden", "lastpass", "1password", "dashlane"].contains(where: stem.contains) { return true }
        return ["recovery key", "recovery code", "recovery-code", "recovery_code", "seed phrase", "backup-codes", "backup codes"].contains(where: n.contains)
    }

    static func isPackage(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        if ext.isEmpty { return false }
        if ["app", "bundle", "framework", "plugin", "kext", "xpc", "appex", "photoslibrary", "sparsebundle", "backupbundle"].contains(ext) { return true }
        guard let t = UTType(filenameExtension: ext, conformingTo: .directory), !t.isDynamic else { return false }
        return t.conforms(to: .package) || t.conforms(to: .bundle)
    }

    enum Nature { case plain, program, unknown }
    private static let harmless = Set("pdf txt text md markdown rtf rtfd doc docx odt pages xls xlsx ods numbers csv tsv ppt pptx odp key epub jpg jpeg png gif heic heif tif tiff bmp webp avif psd mp3 m4a aac wav aif aiff flac ogg caf mp4 m4v mov avi mkv webm srt vtt".split(separator: " ").map(String.init))
    private static let programs = Set("app command tool sh bash zsh csh fish py rb pl php js mjs scpt scptd applescript workflow action shortcut terminal pkg mpkg dmg iso jar jnlp exe msi bat cmd ps1 prefpane saver kext plugin bundle mobileconfig configprofile safariextz xcodeproj".split(separator: " ").map(String.init))
    static func nature(_ path: String, _ f: FileFacts) -> Nature {
        let ext = (path as NSString).pathExtension.lowercased()
        if programs.contains(ext) { return .program }
        if f.folder, !isPackage(path) { return .plain }
        if harmless.contains(ext) { return .plain }
        if let t = UTType(filenameExtension: ext), t.conforms(to: .executable) || t.conforms(to: .script) || t.conforms(to: .application) { return .program }
        return f.runs && !f.folder ? .program : .unknown
    }

    /// Folders macOS asks about before an app may look inside.
    static func guarded(_ p: String) -> Bool {
        let low = p.lowercased() + "/", h = home.lowercased()
        return low.hasPrefix("/volumes/") || ["desktop", "documents", "downloads"].contains { low.hasPrefix(h + "/" + $0 + "/") }
    }

    /// Everything in a folder that Bubble may see.
    static func list(_ folder: String) throws -> [String] {
        guard let d = opendir(folder) else { throw refused(errno, folder) }
        defer { closedir(d) }
        var names: [String] = []
        while let e = readdir(d) {
            let name = withUnsafePointer(to: &e.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(e.pointee.d_namlen) + 1) { String(cString: $0) } }
            if !name.hasPrefix(".") { names.append(folder + "/" + name) }
        }
        return names.filter { facts($0)?.hidden == false }
    }

    static func refused(_ code: Int32, _ path: String) -> FileNo {
        if code == EPERM || code == EACCES {
            return FileNo("macOS didn't let Bubble into \(short(path)). The user can allow it in System Settings > Privacy & Security > Files & Folders > Bubble.")
        }
        return FileNo("\(short(path)) can't be opened: \(why(code)).")
    }
    static func why(_ code: Int32) -> String {
        switch code {
        case EPERM, EACCES: "it is locked or macOS doesn't allow it"
        case ENOENT: "it isn't there any more"
        case ENOSPC, EDQUOT: "the disk is full"
        case EROFS: "the disk can't be written to"
        case ENAMETOOLONG: "the name is too long"
        case ELOOP: "there is a link in its path"
        case EBUSY: "it is in use"
        default: String(cString: strerror(code))
        }
    }

    /// Slow work away from the main actor. When it takes too long the caller goes on, so only for looking, never for changing.
    static func off<T: Sendable>(_ seconds: Double, late: String = "That took too long.", _ work: @escaping @Sendable () throws -> T) async throws -> T {
        let once = FileOnce<T>()
        return try await withCheckedThrowingContinuation { c in
            once.set(c)
            DispatchQueue.global(qos: .userInitiated).async { once.finish(Result { try work() }) }
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { once.finish(.failure(DirectError(late))) }
        }
    }
}

final class FileOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: CheckedContinuation<T, Error>?
    func set(_ c: CheckedContinuation<T, Error>) { lock.withLock { waiting = c } }
    func finish(_ r: Result<T, Error>) { lock.withLock { let c = waiting; waiting = nil; return c }?.resume(with: r) }
}
final class FileFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    var up: Bool { lock.withLock { on } }
    func raise() { lock.withLock { on = true } }
}

// MARK: - Searching

struct FileSearch: Sendable {
    var name, words, kind, sort: String
    var after: Date?, before: Date?

    private static let kinds: [String: [String]] = [
        "pdf": ["com.adobe.pdf"], "image": ["public.image"], "picture": ["public.image"], "photo": ["public.image"], "video": ["public.movie"], "movie": ["public.movie"],
        "audio": ["public.audio"], "music": ["public.audio"], "folder": ["public.folder"], "archive": ["public.archive"], "spreadsheet": ["public.spreadsheet", "public.comma-separated-values-text"],
        "presentation": ["public.presentation"], "text": ["public.plain-text"],
        "document": ["com.adobe.pdf", "public.composite-content", "public.rtf", "public.plain-text", "org.openxmlformats.wordprocessingml.document", "com.microsoft.word.doc", "com.apple.iwork.pages.sffpages"],
    ]
    private var types: [String]? { Self.kinds[kind] ?? (kind.hasSuffix("s") ? Self.kinds[String(kind.dropLast())] : nil) }
    private var ending: String { kind.hasPrefix(".") ? String(kind.dropFirst()) : kind }
    /// Wildcards for the name; plain words may be anywhere in it.
    private var patterns: [String] {
        if name.contains("*") || name.contains("?") { return [name] }
        return name.split(separator: " ").map { "*" + $0.replacingOccurrences(of: "\\", with: "\\\\") + "*" }
    }

    var predicate: NSPredicate? {
        var all = patterns.map { NSPredicate(format: "%K LIKE[cd] %@", NSMetadataItemFSNameKey, $0) }
        for w in words.split(whereSeparator: \.isWhitespace) {
            let plain = w.filter { !"*?\\\"'".contains($0) }
            if !plain.isEmpty { all.append(NSPredicate(format: "%K LIKE[cd] %@", NSMetadataItemTextContentKey, plain + "*")) }
        }
        if let types {
            // An "or" of one crashes NSMetadataQuery.
            let each = types.map { NSPredicate(format: "%K == %@", NSMetadataItemContentTypeTreeKey, $0) }
            all.append(each.count == 1 ? each[0] : NSCompoundPredicate(orPredicateWithSubpredicates: each))
        }
        else if !kind.isEmpty { all.append(NSPredicate(format: "%K LIKE[cd] %@", NSMetadataItemFSNameKey, "*." + ending.filter { $0.isLetter || $0.isNumber })) }
        // Either changed or arrived in that time: downloads often keep an old date.
        func time(_ op: String, _ d: Date) -> NSPredicate {
            NSPredicate(format: "%K \(op) %@ OR %K \(op) %@", NSMetadataItemFSContentChangeDateKey, d as NSDate, "kMDItemDateAdded", d as NSDate)
        }
        if let after { all.append(time(">=", after)) }
        if let before { all.append(time("<", before)) }
        return all.isEmpty ? nil : all.count == 1 ? all[0] : NSCompoundPredicate(andPredicateWithSubpredicates: all)
    }

    private func fits(_ path: String, folder: Bool) -> Bool {
        let file = (path as NSString).lastPathComponent
        guard patterns.allSatisfy({ fnmatch($0, file, FNM_CASEFOLD) == 0 }) else { return false }
        if kind.isEmpty { return true }
        guard let types else { return file.lowercased().hasSuffix("." + ending) }
        if types == ["public.folder"] { return folder && !FileRules.isPackage(file) }
        guard let t = UTType(filenameExtension: (file as NSString).pathExtension) else { return false }
        return types.contains { UTType($0).map(t.conforms) == true }
    }

    /// Without Spotlight, folder by folder.
    func walk(_ folder: String, _ stopped: @Sendable () -> Bool) throws -> (paths: [String], cut: Bool) {
        var queue = [folder], hits: [String] = [], seen = 0, next = 0
        let end = Date().addingTimeInterval(25)
        while next < queue.count {
            let here = queue[next]; next += 1
            guard let inside = here == folder ? try FileRules.list(here) : try? FileRules.list(here) else { continue }
            for p in inside {
                seen += 1
                guard let f = FileRules.facts(p), !f.link, (try? FileRules.check(p)) != nil else { continue }
                if fits(p, folder: f.folder) { hits.append(p) }
                if f.folder, !FileRules.isPackage(p) { queue.append(p) }
            }
            if stopped() || Date() > end || seen > 200_000 { return (hits, true) }
        }
        return (hits, false)
    }

    struct Hit: Sendable { var path, line: String }
    /// Only what Bubble may see, in order, with size and date.
    func sorted(_ paths: [String], all: Bool) -> [Hit] {
        var rows: [(path: String, facts: FileFacts, date: Date)] = []
        for p in paths where (try? FileRules.check(p)) != nil {
            guard let f = FileRules.facts(p), !f.link else { continue }
            let changed = Date(timeIntervalSince1970: Double(f.changed))
            let added = (try? URL(fileURLWithPath: p).resourceValues(forKeys: [.addedToDirectoryDateKey]))?.addedToDirectoryDate
            func inTime(_ d: Date) -> Bool { (after.map { d >= $0 } ?? true) && (before.map { d < $0 } ?? true) }
            guard inTime(changed) || added.map(inTime) == true else { continue }
            rows.append((p, f, inTime(changed) && !(added.map(inTime) ?? false) ? changed : max(changed, added.map { inTime($0) ? $0 : changed } ?? changed)))
        }
        switch sort {
        case "oldest": rows.sort { $0.date < $1.date }
        case "largest": rows.sort { $0.facts.size > $1.facts.size }
        case "name": rows.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        default: rows.sort { $0.date > $1.date }
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm"
        return rows.map { r in
            let package = FileRules.isPackage(r.path)
            let size = r.facts.folder ? (package ? "package" : "folder") : ByteCountFormatter.string(fromByteCount: r.facts.size, countStyle: .file)
            return Hit(path: r.path, line: "\(FileRules.short(r.path))\(r.facts.folder && !package ? "/" : "") | \(size) | \(f.string(from: r.date))")
        }
    }
}

// MARK: - Reading

enum FileText {
    struct Whole: Sendable {
        var path: String, facts: FileFacts, pages: String, text: String, about: String
        static let size = 24_000
        /// Cut between letters, at the end of a line if there is one near.
        func part(from: Int) throws -> (text: String, note: String) {
            let t = text as NSString
            guard from < t.length || (from == 0 && t.length == 0) else { throw FileNo("That is past the end: the text has \(t.length) characters.") }
            if from == 0, t.length <= Self.size { return (text, "") }
            let start = from == 0 ? 0 : t.rangeOfComposedCharacterSequence(at: from).location
            var end = min(start + Self.size, t.length)
            if end < t.length {
                let line = t.range(of: "\n", options: .backwards, range: NSRange(location: end - 2000, length: 2000))
                end = line.location != NSNotFound ? line.location + 1 : t.rangeOfComposedCharacterSequence(at: end).location
            }
            let rest = end < t.length ? "There is more: continue with from = \(end)." : "This is the last part."
            return (t.substring(with: NSRange(location: start, length: end - start)), ". Characters \(start) to \(end) of \(t.length). \(rest)")
        }
    }

    private static let rich: [String: NSAttributedString.DocumentType] = ["rtf": .rtf, "doc": .docFormat, "docx": .officeOpenXML, "odt": .openDocument]

    static func read(_ path: String, _ facts: FileFacts, pages: String, _ stopped: @Sendable () -> Bool) throws -> Whole {
        let ext = (path as NSString).pathExtension.lowercased()
        func whole(_ text: String, _ about: String) throws -> Whole {
            guard !text.contains("PRIVATE KEY-----") else { throw FileNo("This file holds a private key, and those are only for the user.") }
            return Whole(path: path, facts: facts, pages: pages, text: text, about: about)
        }
        guard pages.isEmpty || ext == "pdf" || ext == "pages" else { throw FileNo("Only PDF files have page numbers. Leave pages out.") }
        if facts.folder {
            if ext == "rtfd", let s = try? NSAttributedString(url: URL(fileURLWithPath: path), options: [.documentType: NSAttributedString.DocumentType.rtfd], documentAttributes: nil) {
                return try whole(s.string, "the whole text")
            }
            if ext == "pages" {
                let inside = path + "/QuickLook/Preview.pdf"
                if FileRules.canonical(inside) == inside, let data = try? bytes(inside, max: 200_000_000) { let r = try pdf(data, pages, stopped); return try whole(r.text, r.about) }
            }
            throw FileNo(FileRules.isPackage(path) ? "This kind of file can't be read directly. Use open_file, then read the screen." : "This is a folder. Use find_files with folder to list it.")
        }
        guard facts.regular else { throw FileNo("This is not a normal file.") }
        if ext == "pdf" { let r = try pdf(bytes(path, max: 300_000_000), pages, stopped); return try whole(r.text, r.about) }
        if ext == "pages" {
            // A zip; many of them carry a PDF of themselves.
            if let data = unzip(path, "QuickLook/Preview.pdf"), !data.isEmpty { let r = try pdf(data, pages, stopped); return try whole(r.text, r.about) }
            throw FileNo("This Pages file has no readable copy inside. Use open_file, then read the screen.")
        }
        if let type = rich[ext] {
            guard let s = try? NSAttributedString(data: bytes(path, max: 100_000_000), options: [.documentType: type], documentAttributes: nil) else { throw FileNo("This document is damaged or locked with a password.") }
            return try whole(s.string, "the whole text")
        }
        let data = try bytes(path, max: 30_000_000)
        return try whole(decode(data), "the whole text")
    }

    /// Opened in a way that follows no link, in case the path was swapped since it was checked.
    private static func bytes(_ path: String, max: Int) throws -> Data {
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw FileRules.refused(errno, path) }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { throw FileNo("This is not a normal file.") }
        guard s.st_size <= max else { throw FileNo("This file is too big to read (\(ByteCountFormatter.string(fromByteCount: s.st_size, countStyle: .file))).") }
        do { return try h.readToEnd() ?? Data() } catch { throw FileNo("The file could not be read: \(error.localizedDescription)") }
    }

    private static func decode(_ data: Data) throws -> String {
        let no = FileNo("This is not a text file. Use open_file, then read the screen.")
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { if let s = String(data: data, encoding: .utf16) { return s } }
        guard !data.prefix(8192).contains(0) else { throw no }
        if let s = String(data: data, encoding: .utf8) { return s.hasPrefix("\u{FEFF}") ? String(s.dropFirst()) : s }
        var s: NSString?
        guard NSString.stringEncoding(for: data, encodingOptions: [.allowLossyKey: false], convertedString: &s, usedLossyConversion: nil) != 0, let s else { throw no }
        return s as String
    }

    static func pdf(_ data: Data, _ pages: String, _ stopped: @Sendable () -> Bool) throws -> (text: String, about: String) {
        guard let doc = PDFDocument(data: data) else { throw FileNo("This PDF is damaged.") }
        guard !doc.isLocked else { throw FileNo("This PDF is locked with a password. The user has to open it themselves.") }
        let count = doc.pageCount
        var which: [Int] = []
        for piece in pages.split(separator: ",") {
            let ends = piece.split(whereSeparator: { "-–".contains($0) }).map { Int($0.trimmingCharacters(in: .whitespaces)) }
            guard let a = ends.first ?? nil, let b = ends.last ?? nil, ends.count <= 2, a >= 1, a <= b else { throw FileNo("pages must look like 3 or 2-5.") }
            guard a <= count else { throw FileNo("The PDF has only \(count) pages.") }
            which += (a...min(b, count))
        }
        if which.isEmpty { which = Array(1...max(count, 1)) }
        var text = "", empty = 0
        for n in which where n <= count {
            if stopped() { throw DirectError("Stopped.") }
            autoreleasepool {
                let t = (doc.page(at: n - 1)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if t.isEmpty { empty += 1 }
                text += "[Page \(n)]\n\(t)\n\n"
            }
        }
        if empty == which.count { throw FileNo("These pages are pictures without text. Use open_file, then look at the screen.") }
        return (text, "PDF with \(count) \(count == 1 ? "page" : "pages")" + (empty > 0 ? ", \(empty) of the ones read without text (pictures)" : ""))
    }

    private static func unzip(_ path: String, _ inside: String) -> Data? {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        p.arguments = ["-p", path, inside]
        p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20) { if p.isRunning { p.terminate() } }
        let data = try? out.fileHandleForReading.readToEnd()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? data : nil
    }
}

// MARK: - Organising

/// Everything that will be done, worked out before anything is touched.
struct FilePlan: Sendable {
    struct Item: Sendable { var path: String, facts: FileFacts; var to = "" }
    var action: String, items: [Item] = [], folder = "", notes: [String] = [], question: String? = nil
    /// Exactly these things, to exactly this place.
    var mark: String { ([action, folder] + items.flatMap { [$0.path, "\($0.facts.device).\($0.facts.inode)", $0.to] }).joined(separator: "\u{1}") }

    static func things(_ items: [Item]) -> String { count(items.count { !$0.facts.folder }, items.count { $0.facts.folder }) }
    static func count(_ files: Int, _ folders: Int) -> String {
        [(files, "file"), (folders, "folder")].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }.joined(separator: " and ")
    }

    static func make(action: String, files: [String], byHand: Bool, folder: String, pattern: String, to: String, names: [String]) throws -> FilePlan {
        var plan = FilePlan(action: action)
        guard ["move", "copy", "rename", "bin", "new_folder"].contains(action) else { throw FileNo("action must be move, copy, rename, bin or new_folder.") }
        if action == "new_folder" {
            let wanted = FileRules.lines(to)
            guard !wanted.isEmpty, wanted.count <= 200 else { throw FileNo("Give the new folder's path in to.") }
            for w in wanted {
                let p = try place(w)
                if FileRules.facts(p) != nil { plan.notes.append("\(FileRules.short(p)) was already there.") }
                else { plan.items.append(Item(path: p, facts: .init(device: 0, inode: 0, born: 0, bornNano: 0, changed: 0, size: 0, folder: true, link: false, regular: false, runs: false, hidden: false))) }
            }
            guard !plan.items.isEmpty else { throw FileNo("Nothing to make: " + plan.notes.joined(separator: " ")) }
            return plan
        }

        // Which ones.
        if byHand {
            guard !files.isEmpty else { throw FileNo("There is no last search result. Use find_files, or give the paths.") }
            var bad: [String] = [], seen: Set<String> = []
            for f in files.prefix(limit + 1) {
                do {
                    let t = try FileRules.thing(f)
                    if seen.insert(t.path).inserted { plan.items.append(Item(path: t.path, facts: t.facts)) }
                } catch let no as FileNo {
                    if no.secret { throw no }
                    bad.append(no.text)
                }
            }
            // Never quietly do only some of them.
            guard bad.isEmpty else { throw FileNo("Nothing was changed, because \(bad.count) of \(files.count) can't be used: " + bad.prefix(10).joined(separator: " ") + " Correct the list and call it again.") }
        } else {
            guard !pattern.isEmpty, !folder.isEmpty else { throw FileNo("Give files, or folder and pattern.") }
            let from = try FileRules.real(folder)
            guard FileRules.facts(from)?.folder == true, !FileRules.isPackage(from) else { throw FileNo("“\(FileRules.short(from))” is not a folder.") }
            let globs = pattern.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard !globs.contains(where: { $0.dropLast().contains("/") }) else { throw FileNo("A pattern is for names only, such as *.pdf. Put the folder in folder.") }
            let target = to.isEmpty ? nil : try? FileRules.real(to)
            var kept = 0
            for p in try FileRules.list(from).sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
                let name = (p as NSString).lastPathComponent
                guard let f = FileRules.facts(p), !f.link else { continue }
                let asFolder = f.folder && !FileRules.isPackage(name)
                guard globs.contains(where: { g in g.hasSuffix("/") == asFolder && fnmatch(asFolder ? String(g.dropLast()) : g, name, FNM_CASEFOLD) == 0 }) else { continue }
                if let target, (target + "/").hasPrefix(p + "/") { continue }
                if let t = try? FileRules.thing(p) { plan.items.append(Item(path: t.path, facts: t.facts)) } else { kept += 1 }
            }
            if kept > 0 { plan.notes.append("\(kept) left alone, because Bubble doesn't touch keys, passwords and the Mac's own folders.") }
            guard !plan.items.isEmpty else { throw FileNo("Nothing in \(FileRules.short(from)) matches \(FileRules.tidy(pattern)).") }
        }
        guard plan.items.count <= limit else { throw FileNo("That is more than \(limit) at once. Do it in smaller groups.") }
        let paths = Set(plan.items.map(\.path))
        for i in plan.items {
            var up = (i.path as NSString).deletingLastPathComponent
            while up.count > 1 {
                if paths.contains(up) { throw FileNo("“\(FileRules.short(i.path))” is inside “\(FileRules.short(up))”, which is on the list too. Leave one out.") }
                up = (up as NSString).deletingLastPathComponent
            }
        }

        // Where to.
        func names3(_ s: [String]) -> String { s.prefix(3).joined(separator: ", ") + (s.count > 3 ? " and \(s.count - 3) more" : "") }
        func examples() -> String { names3(plan.items.map { "“\(FileRules.tidy(($0.path as NSString).lastPathComponent))”" }) }
        switch action {
        case "bin":
            plan.question = "Put \(things(plan.items)) in the Bin? \(examples()), from \(origin(plan.items))."
        case "rename":
            try plan.name(names)
            plan.question = "Rename \(things(plan.items)) in \(origin(plan.items))? " + names3(plan.items.map {
                "“\(FileRules.tidy(($0.path as NSString).lastPathComponent))” to “\(FileRules.tidy(($0.to as NSString).lastPathComponent))”" }) + "."
        default:
            guard !to.isEmpty else { throw FileNo("Give the destination folder in to.") }
            let target = try place(to), there = FileRules.facts(target)
            if let there { guard there.folder else { throw FileNo("“\(FileRules.short(target))” is a file. to must be a folder.") } }
            else if plan.items.contains(where: { !$0.facts.folder && !($0.path as NSString).pathExtension.isEmpty && ($0.path as NSString).pathExtension.lowercased() == (target as NSString).pathExtension.lowercased() }) {
                throw FileNo("to must be the folder only, without the file's name.")
            }
            if let i = plan.items.first(where: { $0.facts.folder && (target.lowercased() + "/").hasPrefix($0.path.lowercased() + "/") }) { throw FileNo("“\(FileRules.short(i.path))” can't go into itself.") }
            plan.folder = target
            if action == "move" {
                let before = plan.items.count
                plan.items.removeAll { ($0.path as NSString).deletingLastPathComponent == target }
                let already = before - plan.items.count
                if already > 0 { plan.notes.append("\(already) already there.") }
                guard !plan.items.isEmpty else { throw FileNo("They are all in \(FileRules.short(target)) already.") }
            }
            for i in plan.items.indices { plan.items[i].to = target + "/" + (plan.items[i].path as NSString).lastPathComponent }
            let new = there == nil ? "the new folder " : ""
            let low = target.lowercased() + "/"
            if action == "move" { plan.question = "Move \(things(plan.items)) to \(new)\(FileRules.short(target))? \(examples()), from \(origin(plan.items))." }
            // Copies that leave this Mac or that others on the network can see.
            else if low.hasPrefix("/volumes/") || low.hasPrefix(FileRules.home.lowercased() + "/public/") || FileRules.syncs(low) { plan.question = "Copy \(things(plan.items)) to \(new)\(FileRules.short(target))? \(examples()), from \(origin(plan.items))." }
        }
        return plan
    }
    private static let limit = 2000

    private static func origin(_ items: [Item]) -> String {
        let from = Set(items.map { ($0.path as NSString).deletingLastPathComponent }).sorted()
        return from.count == 1 ? FileRules.short(from[0]) : "\(FileRules.short(from[0])) and \(from.count - 1) other \(from.count == 2 ? "folder" : "folders")"
    }

    /// A folder to put things in, which may not exist yet.
    private static func place(_ raw: String) throws -> String {
        let p = try FileRules.real(raw)
        try FileRules.check(p + "/x")
        guard p.lowercased() != "/volumes" else { throw FileNo("Choose a drive inside /Volumes.") }
        if FileRules.facts(p) == nil {
            guard p.split(separator: "/").allSatisfy({ $0.utf8.count <= 255 && !$0.contains(":") && !$0.unicodeScalars.contains { $0.value < 32 } }) else { throw FileNo("That folder name can't be used.") }
            if p.lowercased().hasPrefix("/volumes/"), p.split(separator: "/").count < 3 { throw FileNo("There is no drive called “\(FileRules.tidy((p as NSString).lastPathComponent))”.") }
        }
        return p
    }

    private mutating func name(_ names: [String]) throws {
        let template = names.count == 1 && ["{name}", "{n}", "{date}"].contains { names[0].contains($0) }
        guard template || names.count == items.count else { throw FileNo("There are \(items.count) files but \(names.count) new names. Give one name per file, in the same order, or one template with {n}.") }
        let digits = String(items.count).count, f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        for i in items.indices {
            let old = (items[i].path as NSString).lastPathComponent, whole = items[i].facts.folder && !FileRules.isPackage(old)
            let ext = whole ? "" : (old as NSString).pathExtension
            var new = template ? names[0] : names[i]
            if template {
                let n = String(i + 1)
                // {name} last: what is in it is not a template.
                new = new.replacingOccurrences(of: "{n}", with: String(repeating: "0", count: digits - n.count) + n)
                    .replacingOccurrences(of: "{date}", with: f.string(from: Date(timeIntervalSince1970: Double(items[i].facts.changed))))
                    .replacingOccurrences(of: "{name}", with: whole ? old : (old as NSString).deletingPathExtension)
            }
            // The kind of file never changes with its name.
            let given = (new as NSString).pathExtension
            if !ext.isEmpty, given.lowercased() != ext.lowercased() {
                let a = UTType(filenameExtension: ext), b = UTType(filenameExtension: given)
                if given.isEmpty || a == nil || a != b || a?.isDynamic == true { new += "." + ext }
            }
            guard !new.isEmpty, !new.hasPrefix("."), new.utf8.count <= 250, !new.contains(where: { "/:".contains($0) }), !new.unicodeScalars.contains(where: { $0.value < 32 }) else {
                throw FileNo("“\(FileRules.tidy(new))” can't be a file name. Names can't contain / or : or start with a dot.")
            }
            guard !FileRules.isSecret(new, items[i].facts) else { throw FileNo("“\(FileRules.tidy(new))” is a name for keys or passwords. Choose another.") }
            items[i].to = (items[i].path as NSString).deletingLastPathComponent + "/" + new
        }
        let before = items.count
        items.removeAll { $0.path == $0.to }
        if items.count < before { notes.append("\(before - items.count) already had that name.") }
        guard !items.isEmpty else { throw FileNo("They all have those names already.") }
    }
}

/// The part that touches the disk. Never overwrites, never deletes for good.
enum FileWork {
    /// What happened to one thing. `bin` is where its original went when it had to be copied to another drive.
    struct Record: Sendable { var old: String, now: String, facts: FileFacts; var bin: String?, original: FileFacts? }
    struct Job: Sendable { var from: String, to: String, facts: FileFacts }
    struct Done: Sendable { var text = "", title = "", good = 0, records: [Record] = [], made: [String] = [] }

    static func carryOut(_ plan: FilePlan, _ stopped: @escaping @Sendable () -> Bool) async -> Done {
        var done = Done(), failed: [(String, String)] = []
        let total = plan.items.count, all = FilePlan.things(plan.items)
        func base(_ p: String) -> String { (p as NSString).lastPathComponent }
        switch plan.action {
        case "new_folder":
            for i in plan.items {
                if stopped() { failed.append((i.path, "stopped before it")); continue }
                do { done.made += try makeFolder(i.path); if FileRules.facts(i.path)?.folder == true { done.good += 1 } }
                catch { failed.append((i.path, reason(error))) }
            }
        case "bin":
            for i in plan.items {
                if stopped() { failed.append((i.path, "stopped before it")); continue }
                do { done.records.append(Record(old: i.path, now: try bin(i.path, i.facts), facts: i.facts)) } catch { failed.append((i.path, reason(error))) }
            }
        case "copy":
            do { done.made = try makeFolder(plan.folder) } catch { failed = plan.items.map { ($0.path, reason(error)) }; break }
            for i in plan.items {
                if stopped() { failed.append((i.path, "stopped before it")); continue }
                do {
                    let new = try copy(i.path, i.facts, to: i.to, stopped)
                    guard let f = FileRules.facts(new) else { throw FileNo("the copy isn't there") }
                    done.records.append(Record(old: i.path, now: new, facts: f))
                } catch { failed.append((i.path, reason(error))) }
            }
        default:
            if plan.action == "move" { do { done.made = try makeFolder(plan.folder) } catch { failed = plan.items.map { ($0.path, reason(error)) }; break } }
            let r = shift(plan.items.map { Job(from: $0.path, to: $0.to, facts: $0.facts) }, stopped)
            done.records = r.good; failed = r.bad
        }
        // A folder made for nothing goes away again.
        if plan.action != "new_folder" {
            done.good = done.records.count
            if done.good == 0 { done.made.reversed().forEach { rmdir($0) }; done.made = [] }
        }

        let verb = ["move": "Moved", "copy": "Copied", "rename": "Renamed", "bin": "Put", "new_folder": "Made"][plan.action] ?? "Did"
        let place = ["move", "copy"].contains(plan.action) ? " to \(FileRules.short(plan.folder))" : plan.action == "bin" ? " in the Bin" : ""
        let folders = done.records.count { $0.facts.folder }
        let what = plan.action == "new_folder" ? FilePlan.count(0, done.good) : FilePlan.count(done.records.count - folders, folders)
        done.title = "\(verb) \(what)\(["move", "copy"].contains(plan.action) ? " to \(FileRules.tidy(base(plan.folder)))" : place)"
        var text = "\(verb) \(done.good) of \(total)\(place) (\(all)), checked on disk."
        if done.good < total { text += " \(total - done.good) NOT done; tell the user which and why." }
        if stopped() { text += " It was stopped by the user." }
        if !plan.notes.isEmpty { text += " " + plan.notes.joined(separator: " ") }
        var names: [String] = failed.prefix(40).map { "Not done: \(FileRules.short($0.0)) (\($0.1))" }
        if failed.count > 40 { names.append("Not done: \(failed.count - 40) more") }
        let wanted = Dictionary(plan.items.map { ($0.path, $0.to) }, uniquingKeysWith: { a, _ in a })
        if plan.action != "bin" {
            let other = done.records.filter { base($0.now) != base(wanted[$0.old] ?? $0.now) }
            names += other.prefix(40).map { "The name was taken, so \(FileRules.tidy(base($0.old))) is now \(FileRules.tidy(base($0.now)))" }
        }
        let crossed = done.records.count { $0.bin != nil }
        if crossed > 0 { text += " It is another drive, so the originals of \(crossed) are in the Bin." }
        if !names.isEmpty { text += "\n" + Direct.quoted(names.joined(separator: "\n"), from: "file names") }
        done.text = text
        return done
    }

    /// Undo. Also never overwrites: a taken name gets a number.
    static func takeBack(_ records: [Record], made: [String], copies: Bool) async throws -> String {
        var good = 0, bad: [(String, String)] = [], renamed = 0
        if copies {
            for r in records { do { _ = try bin(r.now, r.facts); good += 1 } catch { bad.append((r.now, reason(error))) } }
        } else if !records.isEmpty {
            var jobs: [Job] = []
            for r in records {
                do { _ = try makeFolder((r.old as NSString).deletingLastPathComponent) } catch { bad.append((r.now, reason(error))); continue }
                jobs.append(Job(from: r.bin ?? r.now, to: r.old, facts: r.original ?? r.facts))
            }
            let back = shift(jobs) { false }
            good = back.good.count; bad += back.bad
            renamed = zip(back.good, back.good.map { g in jobs.first { $0.from == g.old }?.to }).count { $0.now != $1 }
            // The original is back, so the copy on the other drive can go to the Bin.
            let home = Set(back.good.map(\.old))
            for r in records { if let b = r.bin, home.contains(b), let f = FileRules.facts(r.now) { _ = try? bin(r.now, f) } }
        }
        var emptied = 0
        for m in made.reversed() where rmdir(m) == 0 { emptied += 1 }
        if records.isEmpty {
            guard emptied > 0 else { throw DirectError("The folder isn't empty or is gone, so I left it.") }
            return "Took away \(emptied) empty \(emptied == 1 ? "folder" : "folders")" + (emptied < made.count ? "; \(made.count - emptied) stayed because they aren't empty." : ".")
        }
        let why = bad.prefix(5).map { "\(FileRules.short($0.0)) (\($0.1))" }.joined(separator: ", ")
        guard good > 0 else { throw DirectError("I couldn't put anything back: \(why).") }
        var text = copies ? "Put \(good) of \(records.count) copies in the Bin." : "Put \(good) of \(records.count) back."
        if renamed > 0 { text += " \(renamed) got a number, because the old name was taken." }
        if !bad.isEmpty { text += " Not: \(why)\(bad.count > 5 ? " and \(bad.count - 5) more" : "")." }
        return text
    }

    private static func reason(_ e: Error) -> String { (e as? FileNo)?.text ?? (e as? DirectError)?.text ?? e.localizedDescription }

    /// Makes what is missing of a folder's path and says which ones it made.
    private static func makeFolder(_ path: String) throws -> [String] {
        var missing: [String] = [], p = path
        while FileRules.facts(p) == nil, p.count > 1 { missing.insert(p, at: 0); p = (p as NSString).deletingLastPathComponent }
        guard FileRules.canonical(p) == p, FileRules.facts(p)?.folder == true else { throw FileNo("the folder can't be reached") }
        var made: [String] = []
        for m in missing {
            guard mkdir(m, 0o755) == 0 else { let e = errno; made.reversed().forEach { rmdir($0) }; throw FileNo(FileRules.why(e)) }
            made.append(m)
        }
        return made
    }

    /// Puts something in a place that must be free. 0 or the error.
    private static func place(_ from: String, _ to: String) -> Int32 {
        if renamex_np(from, to, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0 { return 0 }
        let e = errno
        guard e == ENOTSUP || e == EINVAL else { return e }
        // Drives that can't do that in one go: take the free name first with something empty, then put the file on it.
        guard let f = FileRules.facts(from) else { return ENOENT }
        if f.folder { guard mkdir(to, 0o755) == 0 else { return errno } }
        else {
            let fd = Darwin.open(to, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW_ANY, 0o600)
            guard fd >= 0 else { return errno }
            close(fd)
        }
        if rename(from, to) == 0 { return 0 }
        let r = errno
        if f.folder { rmdir(to) } else if FileRules.facts(to)?.size == 0 { unlink(to) }
        return r
    }

    /// "Name.pdf", then "Name 2.pdf", "Name 3.pdf" …
    private static func numbered(_ path: String, _ n: Int, folder: Bool) -> String {
        if n == 1 { return path }
        let dir = (path as NSString).deletingLastPathComponent, name = (path as NSString).lastPathComponent
        let ext = folder && !FileRules.isPackage(name) ? "" : (name as NSString).pathExtension
        var stem = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        while stem.utf8.count + ext.utf8.count > 245 { stem.removeLast() }
        return "\(dir)/\(stem) \(n)" + (ext.isEmpty ? "" : "." + ext)
    }
    private static func placeFree(_ from: String, _ to: String, folder: Bool) -> (path: String, code: Int32) {
        for n in 1...5000 {
            let p = numbered(to, n, folder: folder), e = place(from, p)
            if e != EEXIST && e != ENOTEMPTY { return (p, e) }
        }
        return (to, EEXIST)
    }

    /// Moves everything on the list. One whose new name is still held by another on the list waits for it;
    /// when they wait for each other in a circle, one steps aside for a moment.
    static func shift(_ jobs: [Job], _ stopped: @Sendable () -> Bool) -> (good: [Record], bad: [(String, String)]) {
        func key(_ p: String) -> String { p.precomposedStringWithCanonicalMapping.lowercased() }
        var good: [Record] = [], bad: [(String, String)] = [], aside: [Int: String] = [:]
        var left = Array(jobs.indices), held = Set(jobs.map { key($0.from) })
        while !left.isEmpty {
            // Never in the middle of a circle: one file would be left without its name.
            if stopped(), aside.isEmpty { break }
            let free = left.firstIndex { let to = key(jobs[$0].to); return !held.contains(to) || (to == key(jobs[$0].from) && aside[$0] == nil) }
            let n = left[free ?? 0], job = jobs[n]
            let from = aside[n] ?? job.from
            func fail(_ why: String) {
                var why = why
                if let a = aside[n] {
                    let back = placeFree(a, job.from, folder: job.facts.folder)
                    if back.code != 0 || back.path != job.from { why += "; it is now at \(back.code == 0 ? back.path : a)" }
                }
                bad.append((job.from, why)); aside[n] = nil; held.remove(key(job.from)); left.remove(at: free ?? 0)
            }
            guard let now = FileRules.facts(from) else { fail(FileRules.why(ENOENT)); continue }
            guard now.same(job.facts) else { fail("another file is there now"); continue }
            if free == nil {
                let side = (job.from as NSString).deletingLastPathComponent + "/.bubble-" + UUID().uuidString
                let e = place(from, side)
                if e != 0 { fail(FileRules.why(e)) } else { aside[n] = side; held.remove(key(job.from)) }
                continue
            }
            // Only capitals differ: the "taken" name is the file itself.
            if aside[n] == nil, key(job.from) == key(job.to), let there = FileRules.facts(job.to), there.inode == now.inode, there.device == now.device {
                if rename(from, job.to) != 0 { fail(FileRules.why(errno)); continue }
                good.append(Record(old: job.from, now: job.to, facts: now))
                held.remove(key(job.from)); left.remove(at: free ?? 0)
                continue
            }
            var (to, code) = placeFree(from, job.to, folder: job.facts.folder), original: String?
            if code == EXDEV {
                do {
                    to = try copy(from, now, to: job.to, stopped)
                    do { original = try bin(from, now); code = 0 } catch {
                        // Both exist now. Take the copy away again rather than leave the job half done.
                        if let f = FileRules.facts(to) { _ = try? bin(to, f) }
                        throw error
                    }
                } catch { fail(reason(error)); continue }
            }
            guard code == 0 else { fail(FileRules.why(code)); continue }
            guard let landed = FileRules.facts(to), original != nil || landed.same(now) else { fail("it didn't arrive"); continue }
            if original == nil, let still = FileRules.facts(from), still.inode == now.inode, still.device == now.device { fail("it is still in the old place"); continue }
            good.append(Record(old: job.from, now: to, facts: landed, bin: original, original: original == nil ? nil : now))
            aside[n] = nil; held.remove(key(job.from)); left.remove(at: free ?? 0)
        }
        for n in left {
            var why = "stopped before it"
            if let a = aside[n] { let back = placeFree(a, jobs[n].from, folder: jobs[n].facts.folder); if back.code != 0 || back.path != jobs[n].from { why += "; it is now at \(back.code == 0 ? back.path : a)" } }
            bad.append((jobs[n].from, why))
        }
        return (good, bad)
    }

    /// Into the Bin, and only there: a drive without one gives an error, never a deletion.
    static func bin(_ path: String, _ facts: FileFacts) throws -> String {
        guard let now = FileRules.facts(path) else { throw FileNo(FileRules.why(ENOENT)) }
        guard now.same(facts), FileRules.canonical((path as NSString).deletingLastPathComponent) == (path as NSString).deletingLastPathComponent else { throw FileNo("another file is there now") }
        var out: NSURL?
        do { try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &out) } catch { throw FileNo("it can't go in the Bin: \(error.localizedDescription)") }
        if let still = FileRules.facts(path), still.inode == now.inode { throw FileNo("it is still there") }
        guard let p = out?.path else { throw FileNo("it went in the Bin, but I can't tell where") }
        return p
    }

    private final class Watch: NSObject, FileManagerDelegate {
        let stopped: () -> Bool
        init(_ s: @escaping () -> Bool) { stopped = s }
        func fileManager(_ f: FileManager, shouldCopyItemAtPath a: String, toPath b: String) -> Bool { !stopped() }
    }

    /// Copied under a hidden name first, compared, and only then given its real name.
    private static func copy(_ from: String, _ facts: FileFacts, to: String, _ stopped: @Sendable () -> Bool) throws -> String {
        guard let now = FileRules.facts(from) else { throw FileNo(FileRules.why(ENOENT)) }
        guard now.same(facts) else { throw FileNo("another file is there now") }
        let part = (to as NSString).deletingLastPathComponent + "/.bubble-" + UUID().uuidString
        // Only ever Bubble's own unfinished copy.
        func clear() { try? FileManager().removeItem(atPath: part) }
        do {
            try withoutActuallyEscaping(stopped) { s in
                let watch = Watch(s), files = FileManager()
                files.delegate = watch
                try files.copyItem(atPath: from, toPath: part)
                files.delegate = nil
            }
        } catch { clear(); throw FileNo(stopped() ? "stopped while copying" : "it couldn't be copied: \(error.localizedDescription)") }
        if stopped() { clear(); throw FileNo("stopped while copying") }
        guard tally(from) == tally(part) else { clear(); throw FileNo("the copy wasn't complete") }
        let r = placeFree(part, to, folder: facts.folder)
        guard r.code == 0 else { clear(); throw FileNo(FileRules.why(r.code)) }
        return r.path
    }

    /// How many things and how many bytes, everything inside included.
    private static func tally(_ path: String) -> [Int64] {
        guard let f = FileRules.facts(path) else { return [] }
        guard f.folder else { return [1, f.size] }
        var n: Int64 = 1, bytes: Int64 = 0
        // "._" files hold a Mac file's extras on drives that can't store them.
        for case let p as String in FileManager.default.enumerator(atPath: path) ?? .init() where !(p as NSString).lastPathComponent.hasPrefix("._") {
            guard let g = FileRules.facts(path + "/" + p) else { continue }
            n += 1
            if g.regular { bytes += g.size }
        }
        return [n, bytes]
    }
}
