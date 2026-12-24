import Foundation

/// Turns an answer that is still being written into sentences to say, without the marks that are only for the eyes.
struct Spoken {
    private var taken = 0
    private var inCode = false
    private(set) var saidAnything = false

    /// The sentences that are complete now. `whole` is everything written so far.
    mutating func take(_ whole: String, final: Bool) -> [String] {
        let all = Array(whole)
        if all.count < taken { taken = all.count }
        var found: [String] = [], start = taken, i = taken
        func piece(_ end: Int) -> String { String(all[start..<end]) }
        while i < all.count {
            let c = all[i]
            if c == "`", i + 2 < all.count, all[i + 1] == "`", all[i + 2] == "`" {
                if !inCode { found.append(piece(i)) }
                inCode.toggle()
                i += 3
                start = i
                continue
            }
            // Two marks may still become three.
            if c == "`", !final, i + 2 >= all.count { break }
            if inCode { i += 1; start = i; continue }
            if c.isNewline { found.append(piece(i)); i += 1; start = i; continue }
            if ".!?…".contains(c) {
                var end = i + 1
                while end < all.count, ".!?…\"'”’)*_".contains(all[end]) { end += 1 }
                if end < all.count, all[end].isWhitespace, !Self.goesOn(piece(i)) { found.append(piece(end)); i = end; start = i; continue }
                i = end
                continue
            }
            // The very first words shouldn't wait for a long sentence to end.
            if ",;:".contains(c), !saidAnything, found.isEmpty, i - start > 28, i + 1 < all.count, all[i + 1] == " " {
                found.append(piece(i + 1)); i += 1; start = i; continue
            }
            i += 1
        }
        if final, !inCode, start < all.count { found.append(piece(all.count)); start = all.count }
        taken = start
        let clean = found.map(Self.clean).filter { $0.contains { $0.isLetter || $0.isNumber } }
        if !clean.isEmpty { saidAnything = true }
        return clean
    }

    /// "1." and "Mr." don't end a sentence.
    private static func goesOn(_ text: String) -> Bool {
        let last = text.split(whereSeparator: \.isWhitespace).last.map(String.init) ?? ""
        if last.allSatisfy(\.isNumber) { return text.trimmingCharacters(in: .whitespaces) == last }
        return ["mr", "mrs", "ms", "dr", "st", "vs", "e.g", "i.e", "etc", "no", "approx"].contains(last.lowercased())
            && last.lowercased() != "no"
    }

    static func clean(_ text: String) -> String {
        var text = text
        for (pattern, new) in [(#"!?\[([^\]]*)\]\([^)]*\)"#, "$1"), (#"(?:https?://|www\.)\S+"#, "the link"),
                               (#"^\s*(?:#{1,6}\s+|[-*•+]\s+|>\s*|\d+[.)]\s+)"#, ""), (#"^\s*\|?[\s:|-]+\|[\s:|-]*$"#, ""),
                               (#"\s*\|\s*"#, ", "), (#"[*`~]|(?<![A-Za-z0-9])_|_(?![A-Za-z0-9])"#, "")] {
            text = text.replacingOccurrences(of: pattern, with: new, options: .regularExpression)
        }
        text.unicodeScalars.removeAll { $0.properties.isEmojiPresentation || $0.value == 0xFE0F || $0.value == 0x200D }
        return text.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: ",")))
    }
}

/// Writes English down in Kokoro's sound signs. Words come from its word list; the rest are worked out, so none is left out.
final class Pronouncer: @unchecked Sendable {
    private let list: Data
    /// Where a word's sounds are in the list.
    private var places: [String: Range<Int>] = [:]
    private var signs: [Character: Int64] = [:]

    init?(folder: URL) {
        guard let list = try? Data(contentsOf: folder.appending(path: "lexicon-us-en.txt"), options: .mappedIfSafe),
              let table = try? String(contentsOf: folder.appending(path: "tokens.txt"), encoding: .utf8) else { return nil }
        self.list = list
        for line in table.split(separator: "\n") {
            guard let sign = line.first, let number = line.split(separator: " ").last.flatMap({ Int64($0) }) else { continue }
            signs[sign] = number
        }
        places.reserveCapacity(180_000)
        list.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var at = 0
            while at < bytes.count {
                var gap = at
                while gap < bytes.count, bytes[gap] != 32, bytes[gap] != 10 { gap += 1 }
                var end = gap
                while end < bytes.count, bytes[end] != 10 { end += 1 }
                let word = String(decoding: UnsafeRawBufferPointer(rebasing: bytes[at..<gap]), as: UTF8.self)
                if places[word] == nil { places[word] = min(gap + 1, end)..<end }
                at = end + 1
            }
        }
        guard places.count > 1000, signs.count > 50 else { return nil }
    }

    /// The model's numbers for a sentence, in parts short enough for it.
    func numbers(_ text: String) -> [[Int64]] {
        var parts: [[Int64]] = [], part: [Int64] = []
        for piece in sounds(text).split(separator: " ") {
            let new = piece.compactMap { signs[$0] }
            if part.count + new.count > 300 || (part.count > 180 && (part.last.map { $0 <= 9 } ?? false)) { parts.append(part); part = [] }
            if !part.isEmpty { part.append(16) }
            part += new.prefix(400)
        }
        if !part.isEmpty { parts.append(part) }
        return parts
    }

    /// "Hello there!" as "həlˈO ðˈɛɹ!".
    func sounds(_ text: String) -> String {
        var out = "", words = Self.pieces(Self.spelledOut(text))
        while words.last == "," { words.removeLast() }
        for (i, word) in words.enumerated() {
            guard word.first?.isLetter == true else { out += word; continue }
            if !out.isEmpty { out += " " }
            let next = i + 1 < words.count ? words[i + 1] : ""
            switch word.lowercased() {
            case "a" where word == "a" || i == 0: out += "ɐ"
            case "the": out += sound(of: next).first { $0 != "ˈ" && $0 != "ˌ" }.map(Self.vowels.contains) == true ? "ði" : "ðə"
            default: out += sound(of: word)
            }
        }
        return out
    }

    // MARK: Words

    private static let vowels = Set("AIOQWYɑɐæɔəɛɜɪiuʊʌᵊᵻ")
    private static let letters: Set = ["AI", "PDF", "URL", "API", "USB", "US", "UK", "EU", "IT", "TV", "PC", "OS", "CLI", "HTML", "SMS", "ID", "UI", "CEO", "FBI", "CSS", "GB", "MB", "KB"]

    private func listed(_ word: String) -> String? {
        places[word].map { String(decoding: list[$0], as: UTF8.self).filter { $0 != " " } }
    }

    private func sound(of word: String) -> String {
        guard word.first?.isLetter == true else { return "" }
        let small = word.lowercased()
        if word.count > 1, word == word.uppercased(), Self.letters.contains(word) || listed(small) == nil && word.count < 6 { return spelled(word) }
        if let known = listed(small) ?? bent(small) { return known }
        // "ChatGPT" is "Chat" and "GPT".
        let parts = Self.humps(word)
        if parts.count > 1 { return parts.map { $0.count == 1 ? spelled($0) : sound(of: $0) }.joined(separator: " ") }
        return joined(small) ?? guessed(small)
    }

    private func spelled(_ word: String) -> String {
        word.lowercased().compactMap { $0 == "a" ? "ˈA" : listed(String($0)) }.joined(separator: " ")
    }

    /// "opened", "clicks", "Anna's": the list doesn't have every form.
    private func bent(_ word: String) -> String? {
        func stem(_ ending: String, _ more: [String]) -> String? {
            guard word.hasSuffix(ending), word.count > ending.count + 1 else { return nil }
            let short = String(word.dropLast(ending.count))
            for one in [short] + more.map({ short + $0 }) { if let found = listed(one) { return found } }
            guard short.count > 3, let last = short.last, short.dropLast().last == last else { return nil }
            return listed(String(short.dropLast()))
        }
        let hiss = Set("szʃʒʧʤ"), sharp = Set("ptkfθsʃʧ")
        func s(_ base: String) -> String { base + (base.last.map(hiss.contains) == true ? "ᵻz" : base.last.map(sharp.contains) == true ? "s" : "z") }
        if let base = stem("'s", []) ?? stem("s'", []) ?? stem("s", []) ?? stem("es", []) { return s(base) }
        if word.hasSuffix("ies"), let base = listed(word.dropLast(3) + "y") { return s(base) }
        if word.hasSuffix("ied"), let base = listed(word.dropLast(3) + "y") { return base + "d" }
        if let base = stem("ed", ["e"]) { return base + ("td".contains(base.last ?? " ") ? "ᵻd" : sharp.contains(base.last ?? " ") ? "t" : "d") }
        if let base = stem("ing", ["e"]) { return base + "ɪŋ" }
        if let base = stem("ly", []) { return base + "li" }
        if word.hasSuffix("'ll"), let base = listed(String(word.dropLast(3))) { return base + "ᵊl" }
        return nil
    }

    /// "freeform" is "free" and "form".
    private func joined(_ word: String) -> String? {
        let all = Array(word)
        guard (6...24).contains(all.count) else { return nil }
        for cut in (3...(all.count - 3)).sorted(by: { abs($0 * 2 - all.count) < abs($1 * 2 - all.count) }) {
            let first = String(all[..<cut]), second = String(all[cut...])
            if let a = listed(first), let b = listed(second) ?? bent(second) { return a + b.replacingOccurrences(of: "ˈ", with: "ˌ") }
        }
        return nil
    }

    private static let spellings: [(String, String)] = [
        ("tion", "ʃən"), ("sion", "ʒən"), ("tch", "ʧ"), ("sch", "ʃ"), ("igh", "I"), ("ch", "ʧ"), ("sh", "ʃ"), ("th", "θ"), ("ph", "f"), ("ck", "k"),
        ("ng", "ŋ"), ("qu", "kw"), ("wh", "w"), ("wr", "ɹ"), ("kn", "n"), ("ee", "i"), ("ea", "i"), ("ie", "i"), ("oo", "u"), ("ou", "W"), ("ow", "O"),
        ("oa", "O"), ("ai", "A"), ("ay", "A"), ("ey", "A"), ("ei", "A"), ("oi", "Y"), ("oy", "Y"), ("au", "ɔ"), ("aw", "ɔ"), ("ew", "u"), ("ar", "ɑɹ"),
        ("er", "əɹ"), ("ir", "əɹ"), ("ur", "əɹ"), ("or", "ɔɹ"), ("ce", "sɛ"), ("ci", "sɪ"), ("cy", "sI"), ("a", "æ"), ("b", "b"), ("c", "k"), ("d", "d"), ("e", "ɛ"), ("f", "f"),
        ("g", "ɡ"), ("h", "h"), ("i", "ɪ"), ("j", "ʤ"), ("k", "k"), ("l", "l"), ("m", "m"), ("n", "n"), ("o", "O"), ("p", "p"), ("q", "k"), ("r", "ɹ"),
        ("s", "s"), ("t", "t"), ("u", "u"), ("v", "v"), ("w", "w"), ("x", "ks"), ("y", "i"), ("z", "z")]

    /// A name nobody listed, such as "Wayzerr", read the way it is spelled.
    private func guessed(_ word: String) -> String {
        var rest = Substring(word.folding(options: .diacriticInsensitive, locale: .init(identifier: "en_US")))
        if rest.count > 3, rest.hasSuffix("e"), !"aeiou".contains(rest.dropLast().last ?? "a") { rest = rest.dropLast() }
        var out = "", stressed = false
        while !rest.isEmpty {
            if let first = rest.first, rest.dropFirst().first == first, !"eo".contains(first) { rest = rest.dropFirst(); continue }
            guard let (letters, sound) = Self.spellings.first(where: { rest.hasPrefix($0.0) }) else { rest = rest.dropFirst(); continue }
            if !stressed, sound.first.map(Self.vowels.contains) == true { out += "ˈ"; stressed = true }
            out += sound
            rest = rest.dropFirst(letters.count)
        }
        return out
    }

    private static func humps(_ word: String) -> [String] {
        var parts: [String] = []
        let all = Array(word)
        for (i, c) in all.enumerated() {
            let new = i == 0 || c.isUppercase && (!all[i - 1].isUppercase || i + 1 < all.count && all[i + 1].isLowercase)
            if new { parts.append(String(c)) } else { parts[parts.count - 1].append(c) }
        }
        return parts
    }

    /// Words, and the marks that make the voice pause or rise.
    private static func pieces(_ text: String) -> [String] {
        var out: [String] = []
        for c in text {
            if c.isLetter || c == "'" && out.last?.last?.isLetter == true {
                if out.last?.first?.isLetter == true { out[out.count - 1].append(c) } else { out.append(String(c)) }
            } else if ".!?,;:—…".contains(c) {
                if let last = out.last(where: { !$0.isEmpty }), last.first?.isLetter == true { out.append(String(c)) }
            } else { out.append("") }
        }
        return out.compactMap { word in
            let word = word.hasSuffix("'") && !word.hasSuffix("s'") ? String(word.dropLast()) : word
            return word.isEmpty ? nil : word
        }
    }

    // MARK: Numbers

    private static let speller: NumberFormatter = {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US")
        f.numberStyle = .spellOut
        return f
    }()

    private static func say(_ number: Substring) -> String {
        guard number.count < 16, let value = Int(number) else { return number.map { say(Substring(String($0))) }.joined(separator: " ") }
        return speller.string(from: value as NSNumber) ?? String(number)
    }

    private static func swap(_ text: String, _ pattern: String, _ change: ([Substring]) -> String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return text }
        var out = "", at = text.startIndex
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            out += text[at..<range.lowerBound]
            out += " " + change((0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { text[$0] } ?? "" }) + " "
            at = range.upperBound
        }
        return out + text[at...]
    }

    private static func spelledOut(_ text: String) -> String {
        var t = text.replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "–", with: "—").replacingOccurrences(of: " - ", with: " — ")
        for (sign, word) in [("&", " and "), ("+", " plus "), ("=", " equals "), ("@", " at "), ("°C", " degrees"), ("°F", " degrees"), ("°", " degrees "), ("→", ", ")] {
            t = t.replacingOccurrences(of: sign, with: word)
        }
        t = swap(t, #"(?<=\d),(?=\d{3}\b)"#) { _ in "\u{1}" }.replacingOccurrences(of: " \u{1} ", with: "")
        t = swap(t, #"([$€£])(\d+)(?:\.(\d\d))?(?! ?(?:million|billion|\d))"#) { m in
            let name = m[1] == "$" ? "dollar" : m[1] == "€" ? "euro" : "pound"
            return "\(m[2]) \(name)\(m[2] == "1" ? "" : "s")" + (m[3].isEmpty || m[3] == "00" ? "" : " \(Int(m[3]) ?? 0)")
        }
        t = swap(t, #"\b(\d{1,2}):(\d\d)\b(?! ?[ap]\.?m)"#) { m in
            say(m[1]) + " " + (m[2] == "00" ? "o'clock" : m[2].first == "0" ? "oh " + say(m[2].dropFirst()) : say(m[2]))
        }
        t = swap(t, #"\b(\d{1,2}):(\d\d) ?([ap])\.?m\b"#) { m in
            say(m[1]) + " " + (m[2] == "00" ? "" : m[2].first == "0" ? "oh " + say(m[2].dropFirst()) + " " : say(m[2]) + " ") + (m[3].lowercased() == "a" ? "ay em" : "pee em")
        }
        t = swap(t, #"\b(\d+)(?:st|nd|rd|th)\b"#) { m in
            var words = say(m[1]).replacingOccurrences(of: "-", with: " ").split(separator: " ").map(String.init)
            let last = words.removeLast()
            let odd = ["one": "first", "two": "second", "three": "third", "five": "fifth", "eight": "eighth", "nine": "ninth", "twelve": "twelfth"]
            words.append(odd[last] ?? (last.hasSuffix("y") ? last.dropLast() + "ieth" : last + "th"))
            return words.joined(separator: " ")
        }
        t = swap(t, #"(?<![\d.])((?:19|20)\d\d)(?![\d.]*\d)(?=s?\b)"#) { m in
            guard let year = Int(m[1]), !(2000...2009).contains(year) else { return say(m[1]) }
            let end = year % 100
            return say(m[1].prefix(2)) + " " + (end == 0 ? "hundred" : end < 10 ? "oh " + say("\(end)") : say("\(end)"))
        }
        t = swap(t, #"(\d+)((?:\.\d+)+)"#) { m in
            let rest = m[2].split(separator: ".")
            return say(m[1]) + rest.map { " point " + (rest.count > 1 ? say($0) : $0.map { say(Substring(String($0))) }.joined(separator: " ")) }.joined()
        }
        t = swap(t, #"\d+"#) { say($0[0]) }
        return t.replacingOccurrences(of: "%", with: " percent ")
    }
}
