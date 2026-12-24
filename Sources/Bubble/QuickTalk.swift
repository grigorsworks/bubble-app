import Foundation
import IOKit.ps

/// Small talk, the time and simple sums, answered on this Mac at once. Only when the whole sentence is certain;
/// one word too many and it is the AI's.
enum QuickTalk {
    static func answer(_ said: String, now: Date = Date()) -> String? {
        guard said.count < 80 else { return nil }
        let clean = said.lowercased().replacingOccurrences(of: "’", with: "'")
        if ambiguous(clean) { return nil }
        if let sum = sum(clean) { return sum }
        var words = clean.split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
        while let first = words.first, words.count > 1, ["hey", "okay", "ok", "bubble", "so", "um", "uh", "please", "bitte"].contains(first) { words.removeFirst() }
        while let last = words.last, words.count > 1, ["bubble", "please", "now", "right", "bitte", "jetzt"].contains(last) { words.removeLast() }
        let all = words.joined(separator: " ")
        if let fixed = fixed[all] { return fixed }
        if times.contains(all) { return "It's \(now.formatted(date: .omitted, time: .shortened))." }
        if space.contains(all), let free = freeSpace() { return free }
        if days.contains(all) { return "It's \(now.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(Locale(identifier: "en_US"))))." }
        if germanTimes.contains(all) { return "Es ist \(now.formatted(.dateTime.hour().minute().locale(Locale(identifier: "de_DE")))) Uhr." }
        if batteries.contains(all) || germanBatteries.contains(all) { return battery(german: germanBatteries.contains(all)) }
        if germanSpace.contains(all) { return freeSpace(german: true) }
        return Dates.answer(words, now: now) ?? Sums.answer(clean) ?? Units.answer(clean)
    }

    private static let fixed: [String: String] = {
        var all: [String: String] = [:]
        for (answer, asked) in [
            ("Yes, I hear you.", ["can you hear me", "do you hear me", "are you hearing me", "can you hear me okay", "you hear me"]),
            ("I'm here.", ["are you there", "you there", "are you listening", "are you awake", "bubble"]),
            ("Hi!", ["hi", "hello", "hey", "hi there", "hello there", "good morning", "good evening", "good afternoon"]),
            ("Good! You?", ["how are you", "how are you doing", "how's it going", "how is it going"]),
            ("Anytime.", ["thanks", "thank you", "thanks a lot", "thank you so much", "thank you very much"]),
            ("I'm Bubble.", ["who are you", "what's your name", "what is your name"]),
            ("Bye!", ["bye", "goodbye", "bye bye", "good night"]),
            ("Ja, ich höre dich.", ["kannst du mich hören", "hörst du mich"]),
            ("Hallo!", ["hallo", "guten morgen", "guten tag", "guten abend"]),
            ("Gern.", ["danke", "danke schön", "vielen dank"]),
        ] { for a in asked { all[a] = answer } }
        return all
    }()
    private static let times: Set = ["what time is it", "what's the time", "what is the time", "tell me the time", "how late is it",
                                     "do you know what time it is", "can you tell me the time", "can you tell me what time it is", "tell me what time it is",
                                     "do you have the time", "what's the time right now", "what's the current time", "what is the current time"]
    private static let germanTimes: Set = ["wie spät ist es", "wie viel uhr ist es", "wieviel uhr ist es", "wie viel uhr haben wir", "wieviel uhr haben wir",
                                           "wie spät haben wir es", "sag mir die uhrzeit", "sag mir wie spät es ist"]
    private static let days: Set = ["what day is it", "what day is it today", "what's the date", "what's the date today", "what is the date",
                                    "what's today's date", "what is today's date", "what day is today", "what date is it", "what date is it today",
                                    "what is the date today", "today's date", "what's today", "what day of the week is it", "what weekday is it", "tell me the date"]

    private static let space: Set = ["how full is my mac", "how full is my computer", "how full is my disk", "how full is the mac", "how much space is free",
                                     "how much space is left", "how much space do i have", "how much space do i have left", "how much storage is free",
                                     "how much storage is left", "how much storage do i have", "how much storage do i have left", "how much free space do i have",
                                     "how much disk space is left", "how much disk space is free", "how much disk space do i have", "how much disk space do i have left",
                                     "how much free disk space do i have", "how much storage space do i have left", "how much storage space is left"]
    private static let germanSpace: Set = ["wie viel speicherplatz ist frei", "wie viel speicherplatz ist noch frei", "wie viel speicher ist noch frei",
                                           "wie viel speicherplatz habe ich noch", "wie viel speicher habe ich noch", "wie viel platz ist noch frei",
                                           "wie voll ist die festplatte", "wie voll ist meine festplatte", "wie voll ist mein mac"]
    private static let batteries: Set = ["how much battery do i have", "how much battery do i have left", "how much battery is left", "how much battery have i got left",
                                         "what's my battery", "what's my battery level", "what is my battery level", "what's the battery level", "what is the battery level",
                                         "what's my battery at", "battery level", "how full is my battery", "how full is the battery", "how's my battery",
                                         "how is my battery", "what's my battery percentage", "what's the battery percentage"]
    private static let germanBatteries: Set = ["wie viel akku habe ich noch", "wie viel akku hab ich noch", "wie voll ist mein akku", "wie voll ist der akku",
                                               "wie ist mein akkustand", "wie ist der akkustand", "akkustand"]

    /// What the menu bar shows. Needs no permission. Nil on a Mac without a battery.
    private static func battery(german: Bool) -> String? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType, let now = d[kIOPSCurrentCapacityKey] as? Int,
                  let most = d[kIOPSMaxCapacityKey] as? Int, most > 0 else { continue }
            let percent = Int((Double(now) / Double(most) * 100).rounded())
            let charging = d[kIOPSIsChargingKey] as? Bool == true
            return german ? "Akku bei \(percent) Prozent\(charging ? ", lädt" : "")." : "Battery at \(percent) percent\(charging ? ", charging" : "")."
        }
        return nil
    }

    /// "24/7" and "9/11" are not sums.
    private static func ambiguous(_ text: String) -> Bool {
        guard let m = text.firstMatch(of: #/(?:^|\s)(\d{1,2})/(\d{1,2})(?:\D|$)/#), let a = Int(m.1), let b = Int(m.2) else { return false }
        return a <= 31 && b <= 31
    }

    /// What macOS itself counts as free, as System Settings shows it.
    static func freeSpace(german: Bool = false) -> String? {
        guard let v = try? URL(filePath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]),
              let free = v.volumeAvailableCapacityForImportantUsage, let all = v.volumeTotalCapacity, all > 0 else { return nil }
        func gb(_ n: Int64) -> String { String(Int((Double(n) / 1e9).rounded())) }
        return german ? "\(gb(free)) GB von \(gb(Int64(all))) sind frei." : "\(gb(free)) GB free of \(gb(Int64(all)))."
    }

    /// "What's 12 times 7?", "15 plus 4".
    private static func sum(_ text: String) -> String? {
        let pattern = #/^(?:(?:hey |okay |ok |bubble,? )*(?:what's|what is|how much is|calculate) )?(-?\d+(?:\.\d+)?)\s*(plus|minus|times|divided by|x|\+|-|\*|\/|×|÷)\s*(-?\d+(?:\.\d+)?)\s*[?.=]*$/#
        guard let m = text.trimmingCharacters(in: .whitespaces).wholeMatch(of: pattern), let a = Double(m.1), let b = Double(m.3) else { return nil }
        let result: Double
        switch m.2 {
        case "plus", "+": result = a + b
        // "3-4" may be a date or a score.
        case "-": guard text.contains(" - ") else { return nil }; result = a - b
        case "minus": result = a - b
        case "times", "x", "*", "×": result = a * b
        default:
            guard text.contains("divided") || text.contains("÷") || text.contains("what") else { return nil }
            guard b != 0 else { return "You can't divide by zero." }
            result = a / b
        }
        return shown(result)
    }

    /// A result as a sentence. Nil when it is too big or too small to be said well.
    fileprivate static func shown(_ result: Double, german: Bool = false) -> String? {
        guard result.isFinite, abs(result) < 1e12 else { return nil }
        let near = (result * 10_000).rounded() / 10_000
        if near == 0, result != 0 { return nil }
        // 0.1 + 0.2 is 0.3, whatever the last digit of a Double says.
        let exact = abs(near - result) <= abs(result) * 1e-12
        return (exact ? "" : german ? "Etwa " : "About ")
            + near.formatted(.number.precision(.fractionLength(0...4)).grouping(.never).locale(Locale(identifier: german ? "de_DE" : "en_US"))) + "."
    }
}

// MARK: - Numbers as they are said

/// "Twenty-five", "a hundred and five", "two and a half", "fünfundzwanzig", "3.5". Strict: anything odd is nil.
enum SpokenNumber {
    private static let units = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9]
    private static let teens = ["ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17,
                                "eighteen": 18, "nineteen": 19]
    private static let tens = ["twenty": 20, "thirty": 30, "forty": 40, "fourty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90]

    /// 1 to 999 in German, written as one word.
    private static let german: [String: Int] = {
        let ones = ["", "ein", "zwei", "drei", "vier", "fünf", "sechs", "sieben", "acht", "neun"]
        let ten = ["", "", "zwanzig", "dreißig", "vierzig", "fünfzig", "sechzig", "siebzig", "achtzig", "neunzig"]
        var small: [Int: String] = [10: "zehn", 11: "elf", 12: "zwölf", 13: "dreizehn", 14: "vierzehn", 15: "fünfzehn", 16: "sechzehn", 17: "siebzehn",
                                    18: "achtzehn", 19: "neunzehn"]
        for n in 1...9 { small[n] = n == 1 ? "eins" : ones[n] }
        for n in 20...99 { small[n] = n % 10 == 0 ? ten[n / 10] : ones[n % 10] + "und" + ten[n / 10] }
        var all: [String: Int] = ["null": 0, "ein": 1, "eine": 1, "einen": 1, "einer": 1, "zwo": 2]
        for h in 0...9 {
            for heads in h == 0 ? [""] : h == 1 ? ["hundert", "einhundert"] : [ones[h] + "hundert"] {
                if h > 0 { all[heads] = h * 100 }
                for (n, word) in small { all[heads + word] = h * 100 + n }
            }
        }
        for (word, n) in all where word.contains("ß") { all[word.replacingOccurrences(of: "ß", with: "ss")] = n }
        return all
    }()

    static func parse(_ words: some Collection<String>, german isGerman: Bool = false) -> Double? {
        var w = words.flatMap { word -> [String] in
            // "Twenty-five", but not "-5".
            word.dropFirst().contains("-") ? word.split(separator: "-").map(String.init) : [word]
        }
        guard !w.isEmpty, w.count <= 12 else { return nil }
        if w.count > 1, w[0] == "minus" || w[0] == "negative" { return parse(w.dropFirst().map { $0 }, german: isGerman).flatMap { $0 < 0 ? nil : -$0 } }
        if isGerman { return germanValue(w) }
        var extra = 0.0
        if w.count > 3, Array(w.suffix(3)) == ["and", "a", "half"] { w.removeLast(3); extra = 0.5 }
        var fraction = 0.0
        if let point = w.firstIndex(of: "point") {
            guard extra == 0, point > 0, point + 1 < w.count else { return nil }
            var digits = ""
            for word in w[(point + 1)...] {
                if let d = units[word] { digits += String(d) } else if word == "zero" || word == "oh" { digits += "0" }
                else if word.allSatisfy(\.isASCIIDigit) { digits += word } else { return nil }
            }
            guard let f = Double("0." + digits) else { return nil }
            fraction = f
            w = Array(w[..<point])
        }
        guard let whole = english(w), fraction == 0 && extra == 0 || whole == whole.rounded() else { return nil }
        return whole + fraction + extra
    }

    private static func english(_ w: [String]) -> Double? {
        if w == ["zero"] { return 0 }
        if w.count == 1, let d = digits(w[0]) { return d }
        var total = 0.0, rest = w[...]
        for (scale, size) in [("million", 1e6), ("thousand", 1e3)] {
            guard let at = rest.firstIndex(of: scale) else { continue }
            let head = Array(rest[..<at])
            guard let n = head.count == 1 ? (["a", "one"].contains(head[0]) ? 1 : digits(head[0])) ?? group(head) : group(head), n > 0 else { return nil }
            total += n * size
            rest = rest[(at + 1)...]
            if rest.isEmpty { return total }
            if rest.first == "and" { rest = rest.dropFirst(); if rest.isEmpty { return nil } }
        }
        guard let last = group(Array(rest)), total == 0 || last > 0 else { return nil }
        return total + last
    }

    /// Below a thousand.
    private static func group(_ words: [String]) -> Double? {
        var w = words[...], n = 0
        if let at = w.firstIndex(of: "hundred") {
            guard at == w.startIndex + 1, let head = w.first, let h = ["a", "one"].contains(head) ? 1 : units[head] ?? Int(head), (1...9).contains(h) else { return nil }
            n = h * 100
            w = w[(at + 1)...]
            if w.isEmpty { return Double(n) }
            if w.first == "and" { w = w.dropFirst() }
        }
        guard let first = w.first else { return nil }
        if w.count == 1 {
            guard let small = units[first] ?? teens[first] ?? tens[first] ?? Int(first), (1...(n > 0 ? 99 : 999)).contains(small) else { return nil }
            return Double(n + small)
        }
        guard w.count == 2, let t = tens[first], let u = units[w.last!] else { return nil }
        return Double(n + t + u)
    }

    private static func germanValue(_ words: [String]) -> Double? {
        if words.count == 1, words[0] == "anderthalb" || words[0] == "eineinhalb" { return 1.5 }
        if words.count == 1, words[0].hasSuffix("einhalb"), let n = german[String(words[0].dropLast(7))], n > 0, n < 100 { return Double(n) + 0.5 }
        if let comma = words.firstIndex(of: "komma") {
            guard comma == 1, words.count > 2, let whole = germanValue([words[0]]), whole == whole.rounded() else { return nil }
            var digits = ""
            for word in words[2...] {
                if let d = german[word], d < 10 { digits += String(d) } else if word.allSatisfy(\.isASCIIDigit) { digits += word } else { return nil }
            }
            return Double("0." + digits).map { whole + $0 }
        }
        guard words.count == 1, let word = words.first else { return nil }
        if word.first?.isNumber == true || word.first == "-" {
            let dotted = word.replacingOccurrences(of: ",", with: ".")
            // "1.000" is a thousand in German and one to a machine.
            guard !(word.contains(".") && word.split(separator: ".").last?.count == 3), dotted.allSatisfy({ $0.isASCIIDigit || $0 == "." || $0 == "-" }) else { return nil }
            return Double(dotted)
        }
        if let n = german[word] { return Double(n) }
        guard let cut = word.range(of: "tausend") else { return nil }
        let head = String(word[..<cut.lowerBound]), tail = String(word[cut.upperBound...])
        guard let h = head.isEmpty ? 1 : german[head], h > 0, let t = tail.isEmpty ? 0 : german[tail], tail.isEmpty || t > 0 else { return nil }
        return Double(h * 1000 + t)
    }

    /// "12", "3.5", "-4", "1,000". Not "3,5": that is half of Europe's 3.5.
    private static func digits(_ word: String) -> Double? {
        guard let first = word.first, first.isASCIIDigit || first == "-", word.allSatisfy({ $0.isASCIIDigit || ".,-".contains($0) }) else { return nil }
        if word.contains(",") {
            guard word.wholeMatch(of: #/-?\d{1,3}(,\d{3})+(\.\d+)?/#) != nil else { return nil }
            return Double(word.replacingOccurrences(of: ",", with: ""))
        }
        return word.last == "." ? nil : Double(word)
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}

/// Words for numbers and units: "25%" is "25 percent", "5km" is "5 km". Marks at the end are dropped.
private func pieces(_ text: String) -> [String] {
    var s = text
    for (mark, word) in [("%", " percent "), ("°c", " celsius "), ("°f", " fahrenheit "), ("° c", " celsius "), ("° f", " fahrenheit "), ("°", " degrees "),
                         ("×", " times "), ("÷", " divided by "), ("*", " times "), (" + ", " plus "), (" - ", " minus "), (" x ", " times ")] where s.contains(mark) {
        s = s.replacingOccurrences(of: mark, with: word)
    }
    var w = s.split(whereSeparator: \.isWhitespace).map(String.init)
    while let last = w.last, let mark = last.last, ".?!,".contains(mark) { w[w.count - 1].removeLast(); if w[w.count - 1].isEmpty { w.removeLast() } }
    let lead: Set = ["hey", "ok", "okay", "bubble", "so", "um", "uh", "please", "bitte"]
    while w.count > 1, let first = w.first, lead.contains(first.last == "," ? String(first.dropLast()) : first) { w.removeFirst() }
    while w.count > 1, ["please", "bitte", "bubble"].contains(w.last!) { w.removeLast(); if w[w.count - 1].last == "," { w[w.count - 1].removeLast() } }
    return w.flatMap { word -> [String] in
        // "5km"
        guard let m = word.wholeMatch(of: #/(-?\d+(?:[.,]\d+)?)([a-z]+)/#) else { return [word] }
        return [String(m.1), String(m.2)]
    }
}

private func starting(_ w: [String], _ starts: [String]) -> [String]? {
    for start in starts {
        let s = start.split(separator: " ").map(String.init)
        if w.count > s.count, Array(w.prefix(s.count)) == s { return Array(w.dropFirst(s.count)) }
    }
    return nil
}

// MARK: - Sums

/// "What's fifteen percent of eighty", "twelve times seven", "fünf mal sieben".
private enum Sums {
    static func answer(_ text: String) -> String? {
        let all = pieces(text)
        guard all.count >= 2 else { return nil }
        // Which language it is shows in the words. A sum of digits only is English.
        let german = all.contains { ["was", "wie", "mal", "geteilt", "durch", "prozent", "von", "wurzel", "berechne"].contains($0) }
        let w = german ? starting(all, ["was ist", "was sind", "was macht", "was ergibt", "wie viel ist", "wie viel sind", "wieviel ist", "wieviel sind", "berechne"]) ?? all
                       : starting(all, ["what's", "what is", "what are", "how much is", "how much are", "calculate", "work out"]) ?? all
        return value(w, german).flatMap { $0.isNaN ? (german ? "Durch null kann man nicht teilen." : "You can't divide by zero.") : QuickTalk.shown($0, german: german) }
    }

    /// NaN for a division by zero.
    private static func value(_ w: [String], _ german: Bool) -> Double? {
        func number(_ words: some Collection<String>) -> Double? { SpokenNumber.parse(Array(words), german: german) }
        let percent = german ? "prozent" : "percent", of = german ? "von" : "of"
        if german, w.count > 3, Array(w.prefix(3)) == ["die", "wurzel", "aus"] { return root(number(w[3...])) }
        if german, w.count > 2, Array(w.prefix(2)) == ["wurzel", "aus"] { return root(number(w[2...])) }
        if !german {
            if let rest = starting(w, ["the square root of", "square root of"]) { return root(number(rest)) }
            if let rest = starting(w, ["half of"]) { return number(rest).map { $0 / 2 } }
            if w.last == "squared" { return number(w.dropLast()).map { $0 * $0 } }
        }
        if let at = w.firstIndex(where: { $0 == percent || $0 == "percent" }) {
            guard let p = number(w[..<at]) else {
                // "80 plus 15 percent": the percent of the first number.
                guard at == w.count - 1, let op = w.firstIndex(where: { $0 == "plus" || $0 == "minus" }), op > 0, op + 1 < at,
                      let base = number(w[..<op]), let p = number(w[(op + 1)..<at]) else { return nil }
                return base + base * p / 100 * (w[op] == "plus" ? 1 : -1)
            }
            guard at + 2 < w.count, w[at + 1] == of, let base = number(w[(at + 2)...]) else { return nil }
            return p * base / 100
        }
        var parts: [[String]] = [[]], ops: [Character] = [], i = 0
        while i < w.count {
            var op: Character?, used = 1
            switch w[i] {
            // At the start of a number it belongs to the number.
            case "plus" where !parts.last!.isEmpty: op = "+"
            case "minus" where !parts.last!.isEmpty: op = "-"
            case "times", "mal": op = "*"
            case "multiplied" where i + 1 < w.count && w[i + 1] == "by": op = "*"; used = 2
            case "divided" where i + 1 < w.count && w[i + 1] == "by": op = "/"; used = 2
            case "geteilt" where i + 1 < w.count && w[i + 1] == "durch": op = "/"; used = 2
            case "durch": op = "/"
            default: parts[parts.count - 1].append(w[i])
            }
            if let op { ops.append(op); parts.append([]) }
            i += used
        }
        guard (1...4).contains(ops.count), parts.allSatisfy({ !$0.isEmpty }) else { return nil }
        // "Two plus three times four" is heard in two ways.
        guard ops.count == 1 || ops.allSatisfy({ $0 == "+" || $0 == "-" }) || ops.allSatisfy({ $0 == "*" }) else { return nil }
        let numbers = parts.compactMap { number($0) }
        guard numbers.count == parts.count else { return nil }
        var total = numbers[0]
        for (op, n) in zip(ops, numbers.dropFirst()) {
            switch op {
            case "+": total += n
            case "-": total -= n
            case "*": total *= n
            default: if n == 0 { return .nan }; total /= n
            }
        }
        return total
    }

    private static func root(_ n: Double?) -> Double? { n.flatMap { $0 < 0 ? nil : $0.squareRoot() } }
}

// MARK: - Units

/// "How many miles is five kilometers", "72 fahrenheit in celsius", "wie viele Meter sind drei Meilen".
private enum Units {
    private enum Kind { case length, weight, volume, time, heat }
    private struct Unit { var one: String, many: String, kind: Kind, size: Double, german: String }

    private static let table: [String: Unit] = {
        var all: [String: Unit] = [:]
        func add(_ one: String, _ many: String, _ kind: Kind, _ size: Double, _ german: String, _ names: String) {
            for name in names.split(separator: " ") { all[String(name)] = Unit(one: one, many: many, kind: kind, size: size, german: german) }
        }
        add("kilometer", "kilometers", .length, 1000, "Kilometer", "km kms kilometer kilometers kilometre kilometres kilometern")
        add("mile", "miles", .length, 1609.344, "Meilen", "mi mile miles meile meilen")
        add("meter", "meters", .length, 1, "Meter", "m meter meters metre metres metern")
        add("foot", "feet", .length, 0.3048, "Fuß", "ft foot feet fuß")
        add("yard", "yards", .length, 0.9144, "Yard", "yd yard yards")
        add("centimeter", "centimeters", .length, 0.01, "Zentimeter", "cm centimeter centimeters centimetre centimetres zentimeter zentimetern")
        add("millimeter", "millimeters", .length, 0.001, "Millimeter", "mm millimeter millimeters millimetre millimetres millimetern")
        add("inch", "inches", .length, 0.0254, "Zoll", "inch inches zoll")
        add("kilo", "kilos", .weight, 1000, "Kilo", "kg kgs kilo kilos kilogram kilograms kilogramm")
        add("gram", "grams", .weight, 1, "Gramm", "g gram grams gramm")
        add("pound", "pounds", .weight, 453.59237, "", "lb lbs pound pounds")
        add("ounce", "ounces", .weight, 28.349523125, "Unzen", "oz ounce ounces unze unzen")
        add("liter", "liters", .volume, 1, "Liter", "l liter liters litre litres litern")
        add("milliliter", "milliliters", .volume, 0.001, "Milliliter", "ml milliliter milliliters millilitre millilitres millilitern")
        add("US gallon", "US gallons", .volume, 3.785411784, "US-Gallonen", "gal gallon gallons gallone gallonen")
        add("second", "seconds", .time, 1, "Sekunden", "second seconds sekunde sekunden")
        add("minute", "minutes", .time, 60, "Minuten", "minute minutes minuten")
        add("hour", "hours", .time, 3600, "Stunden", "hour hours stunde stunden")
        add("day", "days", .time, 86400, "Tage", "day days tag tage tagen")
        add("week", "weeks", .time, 604800, "Wochen", "week weeks woche wochen")
        add("degree Celsius", "degrees Celsius", .heat, 0, "Grad Celsius", "c celsius centigrade")
        add("degree Fahrenheit", "degrees Fahrenheit", .heat, 1, "Grad Fahrenheit", "f fahrenheit")
        return all
    }()

    static func answer(_ text: String) -> String? {
        var w = pieces(text)
        guard (3...14).contains(w.count) else { return nil }
        let german = w.contains { ["wie", "was", "sind", "ist", "grad", "hat"].contains($0) } || w.contains { ["meilen", "zoll", "gramm", "kilogramm", "stunden", "minuten"].contains($0) }
        w = w.filter { !["degrees", "degree", "grad"].contains($0) }
        if german {
            // "Wie viele Meilen sind fünf Kilometer"
            if let rest = starting(w, ["wie viele", "wie viel", "wieviele", "wieviel"]), rest.count > 2, let to = table[rest[0]], ["sind", "ist", "hat", "haben"].contains(rest[1]) {
                return convert(Array(rest[2...]), to, german)
            }
            w = starting(w, ["was sind", "was ist", "wie viel sind", "wie viel ist", "wieviel sind", "wieviel ist"]) ?? w
        } else {
            if let rest = starting(w, ["how many"]) {
                guard rest.count > 2, let to = table[rest[0]] else { return nil }
                guard let from = starting(Array(rest[1...]), ["are there in", "is there in", "are in", "is in", "in", "are", "is"]) else { return nil }
                return convert(from, to, german)
            }
            w = starting(w, ["what's", "what is", "what are", "how much is", "how much are", "convert"]) ?? w
        }
        // "Five miles in kilometers"
        guard w.count >= 4, let to = table[w[w.count - 1]], ["in", "to", "into"].contains(w[w.count - 2]) else { return nil }
        return convert(Array(w.dropLast(2)), to, german)
    }

    private static func convert(_ from: [String], _ to: Unit, _ german: Bool) -> String? {
        guard from.count >= 2, let unit = table[from.last!], unit.kind == to.kind, unit.many != to.many, !german || !unit.german.isEmpty && !to.german.isEmpty else { return nil }
        let words = Array(from.dropLast())
        guard let n = !german && ["a", "an"].contains(words.joined(separator: " ")) ? 1
                : !german && words == ["half", "a"] ? 0.5 : SpokenNumber.parse(words, german: german) else { return nil }
        let result: Double
        if unit.kind == .heat {
            guard n >= (unit.size == 0 ? -273.15 : -459.67) else { return nil }
            result = unit.size == 0 ? n * 9 / 5 + 32 : (n - 32) * 5 / 9
        } else {
            guard n > 0 else { return nil }
            result = n * unit.size / to.size
        }
        guard abs(result) < 1e9, unit.kind == .heat || result >= 0.001 else { return nil }
        let places = unit.kind == .heat ? 1 : result >= 100 ? 1 : result >= 1 ? 2 : result >= 0.1 ? 3 : 5
        let scale = pow(10, Double(places)), near = (result * scale).rounded() / scale + 0
        let exact = abs(near - result) <= max(abs(result), 1) * 1e-9
        func text(_ x: Double) -> String {
            x.formatted(.number.precision(.fractionLength(0...6)).grouping(.never).locale(Locale(identifier: german ? "de_DE" : "en_US")))
        }
        if german { return "\(exact ? "" : "Etwa ")\(text(near)) \(to.german)." }
        return "\(exact ? "" : "About ")\(text(near)) \(near == 1 ? to.one : to.many)."
    }
}

// MARK: - Dates

/// "What day is December 24th", "how many days until Christmas", "welcher Tag ist morgen".
private enum Dates {
    private static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
    private static let germanMonths = ["januar", "februar", "märz", "april", "mai", "juni", "juli", "august", "september", "oktober", "november", "dezember"]
    private static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    private static let germanWeekdays = ["sonntag", "montag", "dienstag", "mittwoch", "donnerstag", "freitag", "samstag"]
    private static let feasts: [String: (Int, Int)] = [
        "christmas": (12, 25), "christmas day": (12, 25), "christmas eve": (12, 24), "new year": (1, 1), "new year's": (1, 1), "new year's day": (1, 1),
        "the new year": (1, 1), "new year's eve": (12, 31), "halloween": (10, 31), "valentine's day": (2, 14),
        "heiligabend": (12, 24), "silvester": (12, 31), "neujahr": (1, 1)]
    private static let ordinals: [String: Int] = {
        let ones = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth"]
        var all: [String: Int] = [:]
        for (i, word) in (ones + ["tenth", "eleventh", "twelfth", "thirteenth", "fourteenth", "fifteenth", "sixteenth", "seventeenth", "eighteenth", "nineteenth"]).enumerated() { all[word] = i + 1 }
        all["twentieth"] = 20; all["thirtieth"] = 30; all["thirty first"] = 31
        for (i, word) in ones.enumerated() { all["twenty " + word] = 21 + i }
        for n in 1...31 { for end in ["st", "nd", "rd", "th"] { all["\(n)\(end)"] = n } }
        return all
    }()

    private struct Day { var month: Int, day: Int, year: Int? }

    static func answer(_ words: [String], now: Date) -> String? {
        guard words.count >= 3, words.count <= 14 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let all = words.joined(separator: " "), today = calendar.startOfDay(for: now)
        func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: today)! }

        switch all {
        case "what day is tomorrow", "what day is it tomorrow", "what's the date tomorrow", "what's tomorrow's date", "what is tomorrow's date", "what is the date tomorrow":
            return "Tomorrow is \(shown(day(1), year: false))."
        case "what day was yesterday", "what day was it yesterday", "what was yesterday's date", "what was the date yesterday": return "Yesterday was \(shown(day(-1), year: false))."
        case "what year is it", "what year is this": return "It's \(calendar.component(.year, from: now))."
        case "what month is it", "what month is this": return "It's \(months[calendar.component(.month, from: now) - 1].capitalized)."
        case "welcher tag ist heute", "welcher tag ist es", "welches datum ist heute", "welches datum haben wir heute", "welches datum haben wir", "was ist heute für ein tag",
             "was für ein tag ist heute", "den wievielten haben wir heute", "der wievielte ist heute", "welchen tag haben wir heute", "was ist heute für ein datum":
            return "Heute ist \(shown(today, year: false, german: true))."
        case "welcher tag ist morgen", "was ist morgen für ein tag", "was für ein tag ist morgen": return "Morgen ist \(shown(day(1), year: false, german: true))."
        default: break
        }

        // Which weekday
        for (start, german) in [("what day of the week is", false), ("what weekday is", false), ("what day is", false), ("what day of the week was", false), ("what day was", false),
                                ("what weekday was", false), ("welcher wochentag ist", true), ("welcher tag ist", true), ("was für ein tag ist", true), ("was für ein wochentag ist", true),
                                ("auf welchen tag fällt", true), ("auf welchen wochentag fällt", true)] {
            guard let rest = starting(words, [start]) else { continue }
            guard let d = date(rest, german) else { return nil }
            let past = start.hasSuffix("was")
            // "What day was June 3rd": of which year?
            guard let when = d.year == nil ? (past ? nil : next(d, today, calendar)) : exact(d, d.year!, calendar) else { return nil }
            return shown(when, year: true, german: german) + "."
        }
        if words.count >= 5, let rest = starting(words, ["what day does", "what day of the week does", "what weekday does"]), rest.count > 2, Array(rest.suffix(2)) == ["fall", "on"] {
            guard let d = date(Array(rest.dropLast(2)), false), let when = d.year.map({ exact(d, $0, calendar) }) ?? next(d, today, calendar) else { return nil }
            return shown(when, year: true) + "."
        }

        // How many days
        let until = ["how many days until", "how many days till", "how many days are there until", "how many days are left until", "how many more days until", "how many days is it until",
                     "how many days to", "how many days is it to", "days until", "how long until", "how long is it until", "how long till"]
        let bis = ["wie viele tage sind es noch bis", "wie viele tage noch bis", "wie viele tage sind es bis", "wie viele tage bis", "wie viele tage sind es noch bis zum",
                   "wie lange ist es noch bis", "wie lange noch bis"]
        for german in [false, true] {
            guard var rest = starting(words, german ? bis : until) else { continue }
            if german, rest.count > 1, ["zum", "zu"].contains(rest[0]) { rest.removeFirst() }
            let name = rest.joined(separator: " ")
            var when: Date?
            if let i = (german ? germanWeekdays : weekdays).firstIndex(of: name) {
                let ahead = (i + 1 - calendar.component(.weekday, from: today) + 7) % 7
                // On a Friday, "until Friday" may be today or in a week.
                guard ahead > 0 else { return nil }
                when = day(ahead)
            } else if let d = date(rest, german) { when = d.year.map { exact(d, $0, calendar) } ?? next(d, today, calendar) }
            guard let when, let n = calendar.dateComponents([.day], from: today, to: when).day, n >= 0 else { return nil }
            if n == 0 { return german ? "Das ist heute." : "That's today." }
            return german ? "\(n) \(n == 1 ? "Tag" : "Tage")." : "\(n) \(n == 1 ? "day" : "days")."
        }
        return nil
    }

    private static func shown(_ date: Date, year: Bool, german: Bool = false) -> String {
        let style = Date.FormatStyle.dateTime.weekday(.wide).day().month(.wide).locale(Locale(identifier: german ? "de_DE" : "en_US"))
        return date.formatted(year ? style.year() : style)
    }

    /// Nil for the 31st of June.
    private static func exact(_ d: Day, _ year: Int, _ calendar: Calendar) -> Date? {
        guard let date = calendar.date(from: DateComponents(year: year, month: d.month, day: d.day)) else { return nil }
        let back = calendar.dateComponents([.month, .day], from: date)
        return back.month == d.month && back.day == d.day ? calendar.startOfDay(for: date) : nil
    }

    /// The next time it comes, today included.
    private static func next(_ d: Day, _ today: Date, _ calendar: Calendar) -> Date? {
        let year = calendar.component(.year, from: today)
        guard let now = exact(d, year, calendar) else { return nil }
        return now >= today ? now : exact(d, year + 1, calendar)
    }

    /// "December 24th 2027", "the 24th of December", "dem 24. Dezember", "Christmas Eve". Every word must fit.
    private static func date(_ words: [String], _ german: Bool) -> Day? {
        var w = words, year: Int?
        if w.count > 1, let last = w.last, last.count == 4, let y = Int(last), (1900...2199).contains(y) { year = y; w.removeLast() }
        if w.count > 1, w.last == "in" { w.removeLast() }
        let name = w.joined(separator: " ")
        // "New Year 2027" may mean either end of the year.
        if let feast = feasts[name] { return feast == (1, 1) && year != nil && name != "new year's day" ? nil : Day(month: feast.0, day: feast.1, year: year) }
        if german {
            if ["der", "dem", "den"].contains(w.first), w.count > 1 { w.removeFirst() }
            guard w.count == 2, let day = Int(w[0]), let month = germanMonths.firstIndex(of: w[1]) else { return nil }
            return (1...31).contains(day) ? Day(month: month + 1, day: day, year: year) : nil
        }
        guard let at = w.firstIndex(where: months.contains) else { return nil }
        let month = months.firstIndex(of: w[at])! + 1
        var rest: [String]
        if at == 0 {
            rest = Array(w.dropFirst())
            if rest.count > 1, rest[0] == "the" { rest.removeFirst() }
        } else {
            guard at == w.count - 1 else { return nil }
            rest = Array(w[..<at])
            if rest.last == "of" { rest.removeLast() }
            if rest.first == "the" { rest.removeFirst() }
        }
        guard !rest.isEmpty else { return nil }
        guard let day = ordinals[rest.joined(separator: " ")] ?? SpokenNumber.parse(rest).flatMap({ $0 == $0.rounded() && abs($0) < 32 ? Int($0) : nil }), (1...31).contains(day) else { return nil }
        return Day(month: month, day: day, year: year)
    }
}
