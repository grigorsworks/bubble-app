import SwiftUI

/// What Bubble did, kept on this Mac only, and how to take it back.
@MainActor @Observable final class History {
    static let shared = History()
    typealias Undo = @MainActor () async throws -> String

    struct Entry: Codable, Identifiable, Equatable, Sendable {
        var id: Int
        var date: Date
        var text: String
        var times = 1
        /// What the undo said, or why it failed.
        var undone = false
        var answer: String?
        var problem: String?
        /// Only while the app runs: the way back isn't kept in the file.
        var canUndo = false
        fileprivate var secret = false

        private enum CodingKeys: String, CodingKey { case id, date, text, times, undone, answer, problem }
    }

    /// Newest first.
    private(set) var entries: [Entry] = []
    /// The one being undone right now.
    private(set) var busy: Int?
    /// Off: nothing is written down. What can be undone stays listed until Bubble quits.
    var on: Bool { didSet { store.set(on, forKey: Self.key) } }

    static let most = 200
    nonisolated static let undoing = "Undoing something"
    private static let key = "keepHistory"
    @ObservationIgnored private var undos: [Int: Undo] = [:]
    @ObservationIgnored private var last = 0
    @ObservationIgnored private let file: URL
    @ObservationIgnored private let store: UserDefaults
    @ObservationIgnored private let disk = DispatchQueue(label: "bubble.history", qos: .utility)

    init(file: URL = URL.applicationSupportDirectory.appending(path: "Bubble/history.json"), store: UserDefaults = .standard) {
        self.file = file
        self.store = store
        on = store.object(forKey: Self.key) as? Bool ?? true
        if let data = try? Data(contentsOf: file) {
            if let saved = try? JSONDecoder().decode([Entry].self, from: data) {
                entries = Array(saved.prefix(Self.most))
            } else {
                // Damaged: every line that can still be read is kept, and the old file is put aside instead of written over.
                let each = (try? JSONSerialization.jsonObject(with: data)) as? [Any] ?? []
                entries = Array(each.compactMap { one in
                    JSONSerialization.isValidJSONObject(one) ? (try? JSONSerialization.data(withJSONObject: one)).flatMap { try? JSONDecoder().decode(Entry.self, from: $0) } : nil
                }.prefix(Self.most))
                try? FileManager.default.moveItem(at: file, to: file.deletingLastPathComponent().appending(path: "history-unreadable-\(Int(Date().timeIntervalSince1970)).json"))
            }
            last = entries.map(\.id).max() ?? 0
        }
    }

    /// `undo` puts things back and says what it did. Leave it out when that isn't possible.
    func add(_ text: String, undo: Undo? = nil) {
        guard on || undo != nil else { return }
        let t = Self.tidy(text, max: 200)
        guard !t.isEmpty else { return }
        last += 1
        entries.insert(Entry(id: last, date: Date(), text: t, canUndo: undo != nil, secret: !on), at: 0)
        undos[last] = undo
        while entries.count > Self.most { undos[entries.removeLast().id] = nil }
        save()
    }

    /// A plain line for the log, from `describe`. What was typed is cut out.
    func note(_ text: String) {
        guard on, let t = Self.line(text) else { return }
        if let first = entries.first, first.text == t, !first.canUndo, !first.undone, first.problem == nil, !first.secret {
            entries[0].times += 1
            entries[0].date = Date()
            save()
        } else { add(t) }
    }

    /// One line, no invisible characters, not too long.
    nonisolated private static func tidy(_ s: String, max: Int) -> String {
        let t = Site.plain(s).split { $0.isWhitespace || $0.isNewline }.joined(separator: " ")
        let clean = String(String.UnicodeScalarView(t.unicodeScalars.filter { $0.properties.generalCategory != .control }))
        return clean.count > max ? clean.prefix(max) + "…" : clean
    }

    nonisolated static func line(_ text: String) -> String? {
        let t = Self.tidy(text, max: 200), low = t.lowercased()
        if t.isEmpty || t == undoing || low.hasPrefix("reading the screen") || low.hasPrefix("waiting for") { return nil }
        if ["typing", "writing", "entering", "pasting", "filling"].contains(where: low.hasPrefix), let quote = t.firstIndex(where: { "“”\"„«‘'".contains($0) }) {
            let kept = t[..<quote].trimmingCharacters(in: .whitespaces)
            return kept.lowercased() == "typing" ? "Typing text" : kept
        }
        if low.hasPrefix("pressing ") {
            // Single letters in a row can spell a word. Shortcuts such as ⌘S can't.
            let keys = t.dropFirst(9).split(separator: " ")
            if keys.contains(where: { k in
                let k = k.filter { $0 != "⇧" }
                return k.count == 1 && (k.first!.isLetter || k.first!.isNumber || k.first!.isPunctuation || k.first!.isASCII)
            }) { return "Pressing keys" }
        }
        return t
    }

    /// How many things were done after this one. Looking doesn't count, nor what was undone already.
    func newer(than id: Int) -> Int {
        entries.prefix { $0.id != id }.filter { e in !e.undone && (e.canUndo || !["Looking", "Scrolling", "Showing you", "Opening"].contains(where: e.text.hasPrefix) && !e.text.hasSuffix("(didn't work)")) }.count
    }

    /// Runs once, one at a time. Throws a `DirectError` with the reason when it didn't work.
    @discardableResult
    func undo(_ id: Int) async throws -> String {
        guard busy == nil else { throw DirectError("Another undo is still running. Wait for it.") }
        guard let one = entries.first(where: { $0.id == id }) else { throw DirectError("That is no longer in the history.") }
        guard let work = undos.removeValue(forKey: id) else {
            throw DirectError(one.undone ? "“\(one.text)” was already undone." : one.problem != nil ? "Undoing “\(one.text)” was already tried and failed."
                              : "“\(one.text)” can't be undone by itself.")
        }
        busy = id
        defer { busy = nil }
        change(id) { $0.canUndo = false }
        do {
            let answer = Self.tidy(try await work(), max: 300)
            change(id) { $0.undone = true; $0.answer = answer }
            return answer.isEmpty ? "Undone: \(one.text)" : answer
        } catch {
            let why = Self.tidy((error as? DirectError)?.text ?? error.localizedDescription, max: 300)
            change(id) { $0.problem = why }
            throw DirectError("Undoing “\(one.text)” didn't work: \(why)")
        }
    }

    /// Forgets everything, and with it every way back.
    func clear() {
        entries = []
        undos = [:]
        let file = file
        disk.async { try? FileManager.default.removeItem(at: file) }
    }

    private func change(_ id: Int, _ edit: (inout Entry) -> Void) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        edit(&entries[i])
        save()
    }

    private func save() {
        let kept = entries.filter { !$0.secret }, file = file
        disk.async {
            let fm = FileManager.default, dir = file.deletingLastPathComponent(), new = dir.appending(path: ".history.new")
            guard let data = try? JSONEncoder().encode(kept) else { return }
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try? fm.removeItem(at: new)
            // Only for this user from its first moment, and swapped in whole.
            guard fm.createFile(atPath: new.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
            if rename(new.path, file.path) != 0 { try? fm.removeItem(at: new) }
        }
    }

    /// Waits until the file is written.
    func flush() { disk.sync {} }
}
