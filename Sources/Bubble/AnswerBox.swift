import SwiftUI

// MARK: - Look

/// How the text in the answer box looks: chosen in Settings or by voice, and remembered.
@MainActor @Observable final class AnswerLook {
    static let shared = AnswerLook()
    static let sizes: ClosedRange<Double> = 0.8...3

    /// All bright enough to read on black.
    enum Tone: String, CaseIterable, Identifiable {
        case white, orange, red, yellow, green, blue, pink
        var id: String { rawValue }
        var name: String { rawValue.capitalized }
        var hex: UInt32 {
            switch self {
            case .white: 0xFFFFFF
            case .orange: 0xFF9A4D
            case .red: 0xFF6259
            case .yellow: 0xFFD84D
            case .green: 0x5BE38A
            case .blue: 0x6FB1FF
            case .pink: 0xFF8AC4
            }
        }
        var color: Color {
            Color(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
        }
    }

    /// 1 is normal.
    var size: Double {
        didSet {
            let kept = size.isFinite ? min(max(size, Self.sizes.lowerBound), Self.sizes.upperBound) : 1
            if kept != size { size = kept }
            UserDefaults.standard.set(kept, forKey: "answerSize")
        }
    }
    var color: Tone { didSet { UserDefaults.standard.set(color.rawValue, forKey: "answerColor") } }
    var isNormal: Bool { size == 1 && color == .white }

    private init() {
        let saved = UserDefaults.standard.object(forKey: "answerSize") as? Double ?? 1
        size = saved.isFinite ? min(max(saved, Self.sizes.lowerBound), Self.sizes.upperBound) : 1
        color = UserDefaults.standard.string(forKey: "answerColor").flatMap(Tone.init) ?? .white
    }

    func reset() { size = 1; color = .white }

    /// "Make that red and twice as big", "smaller", "back to normal". True when the words were such a wish and nothing else, and it was done.
    func obey(_ words: String) -> Bool {
        guard let wish = AnswerWish(words) else { return false }
        if wish.plainSize { size = 1 }
        if wish.plainColor { color = .white }
        if let times = wish.times { size = (size * times * 100).rounded() / 100 }
        if let tone = wish.tone { color = tone }
        return true
    }
}

/// A short wish about the answer's text, in English or German. Every single word must fit such a wish:
/// one word about anything else ("circle", "Word") and it isn't one.
struct AnswerWish: Equatable {
    var tone: AnswerLook.Tone?
    var times: Double?
    var plainSize = false, plainColor = false

    init?(_ said: String) {
        guard said.count < 120 else { return nil }
        let clean = said.lowercased().replacing("’", with: "").replacing("'", with: "").replacing("ß", with: "ss")
            .replacing("ä", with: "ae").replacing("ö", with: "oe").replacing("ü", with: "ue")
        var words = clean.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        // How a wish may begin.
        var trimmed = true
        while trimmed {
            trimmed = false
            for start in Self.starts where words.starts(with: start) { words.removeFirst(start.count); trimmed = true }
        }
        for phrase in Self.asides { while words.indices.contains(where: { words[$0...].starts(with: phrase) }) { words = Self.without(phrase, words) } }
        guard !words.isEmpty else { return nil }

        var acts = false, text = false, sizeWord = false, colorWord = false, big = false, small = false
        var normal = false, back = false, many: Double?, step: Double?, soft = false, strong = false
        for (i, word) in words.enumerated() {
            let before = i > 0 ? words[i - 1] : "", rest = words[(i + 1)...]
            // "Make the text red" is often heard as "make the text read".
            if let found = Self.tones[word] ?? (word == "read" && acts && Self.text.contains(before) ? .red : nil) {
                if let tone, tone != found { return nil }
                tone = found
            } else if let found = Self.steps[word] {
                if let step, (step > 1) != (found > 1) { return nil }
                step = found
            } else if let found = Self.many[word] {
                if many != nil { return nil }
                many = found
            } else if ["2", "two", "zwei", "3", "three", "drei"].contains(word) {
                guard many == nil, let next = rest.first, ["times", "mal", "x"].contains(next) else { return nil }
                many = ["2", "two", "zwei"].contains(word) ? 2 : 3
            } else if ["times", "mal", "x"].contains(word) {
                // "Mach das mal rot": here "mal" only means "just".
                guard word == "mal" || ["2", "two", "3", "three"].contains(before) else { return nil }
            } else if Self.grow.contains(word) { acts = true; step = step ?? 1.25
            } else if Self.shrink.contains(word) { acts = true; step = step ?? 0.8
            } else if Self.acts.contains(word) { acts = true
            } else if Self.text.contains(word) { text = true
            } else if ["size", "groesse", "schriftgroesse", "textgroesse"].contains(word) {
                sizeWord = true
                if word != "size", word != "groesse" { text = true }
            } else if ["color", "colour", "farbe", "schriftfarbe", "textfarbe"].contains(word) {
                colorWord = true
                if word.count > 6 { text = true }
            } else if ["big", "large", "huge", "gross", "grosse", "grosser", "riesig"].contains(word) { big = true
            } else if ["small", "tiny", "little", "klein", "kleine"].contains(word) {
                if word == "little", before == "a" { soft = true } else { small = true }
            } else if ["bit", "bisschen", "etwas", "slightly"].contains(word) { soft = true
            } else if ["much", "lot", "way", "viel"].contains(word) { strong = true
            } else if ["normal", "normale", "default"].contains(word) { normal = true
            } else if ["back", "again", "zurueck", "wieder"].contains(word) { back = true
            } else if word == "box" {
                // Only Bubble's own box, not one in a drawing.
                guard ["answer", "black", "schwarze", "schwarzen", "your", "deine"].contains(before)
                        || (text && i > 1 && words[i - 2] == "in") else { return nil }
            } else if ["black", "schwarze", "schwarzen"].contains(word) {
                guard rest.first == "box" else { return nil }
            } else if word == "in" {
                // "In red", "in the answer box", but never "in the document".
                guard let next = rest.first(where: { !["a", "the", "der", "your", "deiner", "light", "bright", "dark"].contains($0) }),
                      Self.tones[next] != nil || ["normal", "size", "box", "answer", "black"].contains(next) else { return nil }
            } else if !Self.glue.contains(word) { return nil }
        }

        // Size
        if let many {
            guard big || small || sizeWord || step != nil || text else { return nil }
            let less = small || (step ?? 1) < 1
            if less, big || many < 1 { return nil }
            if many < 1, let step, step > 1 { return nil }
            times = less ? 1 / many : many
        } else if let step {
            // "A bit" is one small step, "much" a large one.
            let bigger = soft ? 1.12 : (strong ? 1.6 : 1.25)
            if (big && step < 1) || (small && step > 1) { return nil }
            times = step > 1 ? bigger : 1 / bigger
        } else if big || small {
            guard big != small, acts || text else { return nil }
            times = big ? 1.4 : 1 / 1.4
        }
        // Back to normal: both, unless only one of them is named.
        if normal {
            guard times == nil, back || acts || text || sizeWord || colorWord else { return nil }
            plainSize = sizeWord || !colorWord
            plainColor = tone == nil && (colorWord || !sizeWord)
        }
        // A bare colour could be the answer to a question.
        if tone != nil { guard acts || text || back || times != nil || normal else { return nil } }
        guard tone != nil || times != nil || normal else { return nil }
    }

    /// "Your answers", "when you reply": surely Bubble's own words, also with no answer on show.
    static func namesAnswers(_ said: String) -> Bool {
        let all = said.lowercased()
        return ["when you reply", "when you answer", "when you respond", "your text", "your answer", "your repl", "your font",
                "deine antwort", "deine schrift", "deinen text"].contains { all.contains($0) }
    }

    /// Words around a wish that don't change it.
    private static let asides: [[String]] = [
        "for me", "fuer mich", "when you reply", "when you answer", "when you respond", "can you", "could you",
        "wait a second", "wait a sec", "wait a 2nd", "hold on",
    ].map { $0.split(separator: " ").map(String.init) }

    private static func without(_ phrase: [String], _ words: [String]) -> [String] {
        guard let i = words.indices.first(where: { words[$0...].starts(with: phrase) }) else { return words }
        return Array(words[..<i] + words[(i + phrase.count)...])
    }

    private static let starts: [[String]] = [
        "hey bubble", "ok bubble", "okay bubble", "bubble", "hey", "ok", "okay", "no", "nein", "so", "and", "und", "actually", "now", "jetzt", "please", "bitte",
        "can you", "could you", "would you", "will you", "kannst du", "koenntest du", "wuerdest du",
        "i want", "id like", "i would like", "ich will", "ich moechte", "ich haette gern", "ich haette gerne",
    ].map { $0.split(separator: " ").map(String.init) }

    private static let tones: [String: AnswerLook.Tone] = {
        var all: [String: AnswerLook.Tone] = ["orange": .orange, "orangen": .orange, "pink": .pink, "rosa": .pink, "white": .white, "red": .red,
                                              "yellow": .yellow, "green": .green, "blue": .blue]
        for (stem, tone) in [("weiss", AnswerLook.Tone.white), ("rot", .red), ("gelb", .yellow), ("gruen", .green), ("blau", .blue)] {
            for end in ["", "e", "er", "en", "es"] { all[stem + end] = tone }
        }
        return all
    }()
    private static let steps: [String: Double] = ["bigger": 1.25, "larger": 1.25, "groesser": 1.25, "groessere": 1.25,
                                                  "smaller": 0.8, "kleiner": 0.8, "kleinere": 0.8, "tinier": 0.8]
    private static let many: [String: Double] = ["twice": 2, "double": 2, "doppelt": 2, "doppelte": 2, "zweimal": 2, "triple": 3, "dreimal": 3,
                                                 "half": 0.5, "halb": 0.5, "halbe": 0.5, "haelfte": 0.5]
    private static let acts: Set = ["make", "turn", "change", "set", "mach", "mache", "aendere", "aender", "stell", "stelle", "reset", "should", "soll", "sollte"]
    private static let grow: Set = ["increase", "enlarge", "vergroessere", "vergroesser"]
    private static let shrink: Set = ["decrease", "reduce", "shrink", "verkleinere", "verkleiner"]
    private static let text: Set = ["text", "texts", "words", "letters", "font", "writing", "answer", "answers", "reply", "replies", "schrift", "buchstaben", "antwort", "antworten"]
    private static let glue: Set = ["the", "a", "an", "that", "this", "it", "its", "them", "these", "those", "your", "to", "of", "and", "as", "be", "go", "even", "also", "too",
                                    "now", "please", "thanks", "just", "light", "bright", "dark", "than", "by",
                                    "das", "der", "die", "den", "dem", "es", "ihn", "sie", "dies", "diese", "diesen", "dieser", "ein", "eine", "einen", "deine", "deinen", "deiner",
                                    "zu", "auf", "und", "so", "wie", "auch", "noch", "sein", "werden", "jetzt", "bitte", "danke", "hell", "dunkel"]
}

// MARK: - Text

/// The answer broken into lines with exact places, so the box, the mouse area and the drawing agree.
@MainActor struct AnswerText: Equatable {
    struct Word: Identifiable, Equatable { var id: Int; var text: String; var width: CGFloat }
    struct Line: Identifiable, Equatable { var id: Int; var words: [Word] }

    /// Enough for a whole answer of several sentences. Only a really long one is cut.
    static let maxLines = 8
    /// Stands in the last line when there is more than fits.
    static let more = "Click for more"

    private(set) var lines: [Line] = []
    /// The end didn't fit.
    private(set) var cut = false
    /// Arabic, Hebrew and the like: the first word belongs at the right end.
    let rightToLeft: Bool
    /// The pill's scale and the user's own text size.
    let scale: CGFloat, size: Double
    /// The whole box.
    private(set) var box = CGSize.zero

    var points: CGFloat { Self.points(scale, size) }
    var font: NSFont { Ruler.font(points) }
    var space: CGFloat { Ruler.width(" ", size: points) }
    var lineHeight: CGFloat { Self.lineHeight(scale, size) }
    var padding: CGSize { Self.padding(scale, size) }
    var moreFont: NSFont { Ruler.font(Self.morePoints(scale, size)) }
    var moreWidth: CGFloat { Ruler.width(Self.more, size: Self.morePoints(scale, size)) }

    private static func points(_ scale: CGFloat, _ size: Double) -> CGFloat { 15 * scale * size }
    private static func morePoints(_ scale: CGFloat, _ size: Double) -> CGFloat { 12 * scale * max(1, size.squareRoot()) }
    private static func lineHeight(_ scale: CGFloat, _ size: Double) -> CGFloat { (points(scale, size) * 1.32).rounded(.up) }
    private static func padding(_ scale: CGFloat, _ size: Double) -> CGSize {
        let grown = scale * max(1, size.squareRoot())
        return CGSize(width: (15 * grown).rounded(), height: (10 * grown).rounded())
    }

    static func height(lines: Int, scale: CGFloat, size: Double) -> CGFloat {
        CGFloat(lines) * lineHeight(scale, size) + 2 * padding(scale, size).height
    }

    /// `widest` is the largest box, `room` the height there is for it.
    init(_ answer: String, scale: CGFloat, size: Double, widest: CGFloat, room: CGFloat = .infinity) {
        self.scale = scale
        self.size = size
        // Far more than ever fits, so a long answer costs no more than a short one.
        let text = Self.plain(String(answer.prefix(1500)))
        rightToLeft = Self.startsRightToLeft(text)
        let points = Self.points(scale, size), padding = Self.padding(scale, size)
        let most = room == .infinity ? Self.maxLines
            : min(Self.maxLines, max(1, Int((room - 2 * padding.height) / Self.lineHeight(scale, size))))
        let full = widest - 2 * padding.width, space = Ruler.width(" ", size: points)
        // The last line always keeps a place for "more", so no word has to leave when it comes.
        let last = full - moreWidth - 1.5 * space

        var all = [Line(id: 0, words: [])], used: CGFloat = 0, id = 0, longest: CGFloat = 0
        filling: for whole in text.split(separator: " ") {
            for piece in Self.pieces(String(whole), points, last) {
                let width = Ruler.width(piece, size: points)
                if !all[all.count - 1].words.isEmpty, used + space + width > (all.count == most ? last : full) {
                    if all.count == most { cut = true; break filling }
                    all.append(Line(id: all.count, words: []))
                    used = 0
                }
                used += (used > 0 ? space : 0) + width
                longest = max(longest, used)
                all[all.count - 1].words.append(Word(id: id, text: piece, width: width))
                id += 1
            }
        }
        guard id > 0 else { return }
        if cut, !Self.endWithSentence(&all, last, space) { Self.shorten(&all[all.count - 1], points, last) }
        lines = all
        // With a second line the box keeps its full width, so it doesn't twitch while the answer grows.
        box = CGSize(width: (all.count > 1 || cut ? full : longest) + 2 * padding.width,
                     height: Self.height(lines: all.count, scale: scale, size: size))
    }

    /// Stops after the last whole sentence, if that leaves at least half of the lines.
    private static func endWithSentence(_ all: inout [Line], _ most: CGFloat, _ space: CGFloat) -> Bool {
        let count = all.count
        guard let i = all.indices.last(where: { all[$0].words.contains { ends($0.text) } }), i + 1 >= max(2, (count + 1) / 2),
              let j = all[i].words.lastIndex(where: { ends($0.text) }) else { return false }
        all.removeSubrange((i + 1)...)
        all[i].words.removeSubrange((j + 1)...)
        // "Click for more" gets a line of its own when this one is full.
        let used = all[i].words.reduce(-space) { $0 + $1.width + space }
        if used > most, i + 1 < count { all.append(Line(id: i + 1, words: [])) }
        return true
    }

    private static func ends(_ word: String) -> Bool {
        let bare = word.trimmingCharacters(in: CharacterSet(charactersIn: "\"'”’»)"))
        guard let mark = bare.last, ".!?。！？".contains(mark) else { return false }
        // "1." and "e.g." end nothing.
        let rest = bare.dropLast()
        return mark != "." || rest.count > 1 && !rest.contains(".") && !rest.allSatisfy(\.isNumber)
    }

    private static func shorten(_ line: inout Line, _ points: CGFloat, _ most: CGFloat) {
        let space = Ruler.width(" ", size: points)
        while let last = line.words.popLast() {
            let before = line.words.reduce(0) { $0 + $1.width + space }
            var text = last.text.trimmingCharacters(in: .punctuationCharacters) + "…"
            // The only word in the line gives up letters instead of leaving.
            while line.words.isEmpty, text.count > 2, Ruler.width(text, size: points) > most { text = text.dropLast(2) + "…" }
            let width = Ruler.width(text, size: points)
            if before + width <= most || line.words.isEmpty {
                line.words.append(Word(id: last.id, text: text, width: width))
                return
            }
        }
    }

    /// A word too long for a line, such as a link or text without spaces, is split.
    private static func pieces(_ word: String, _ points: CGFloat, _ most: CGFloat) -> [String] {
        guard Ruler.width(word, size: points) > most else { return [word] }
        var out: [String] = [], part = "", used: CGFloat = 0
        for c in word {
            let width = Ruler.width(String(c), size: points)
            if used + width > most - 4, !part.isEmpty { out.append(part); part = ""; used = 0 }
            part.append(c)
            used += width
        }
        return out + [part]
    }

    /// Lists and tables have no line ends here, so a dot keeps their parts apart.
    private static func runTogether(_ text: String) -> String {
        guard text.contains("\n") else { return text }
        var out: [String] = [], wasPart = false
        for line in text.split(whereSeparator: \.isNewline) {
            var words = line.trimmingCharacters(in: .whitespaces)
            let row = words.count > 1 && words.hasPrefix("|")
            if row {
                if words.allSatisfy({ "|-: ".contains($0) }) { continue }
                words = words.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: ", ")
            }
            let part = row || words.range(of: #"^(?:[*+•-]|\d{1,3}[.)])\s"#, options: .regularExpression) != nil
            if wasPart, let last = out.last?.last, last.isLetter || last.isNumber || ")%*”\"".contains(last) { out[out.count - 1] += part ? " ·" : "." }
            out.append(words)
            wasPart = part
        }
        return out.joined(separator: "\n")
    }

    private static func startsRightToLeft(_ text: String) -> Bool {
        guard let first = text.unicodeScalars.first(where: \.properties.isAlphabetic)?.value else { return false }
        return (0x590...0x8FF).contains(first) || (0xFB1D...0xFDFF).contains(first) || (0xFE70...0xFEFC).contains(first)
    }

    /// The words without the marks for bold, code, headings, lists and links, in one line.
    static func plain(_ text: String) -> String {
        // A mark written as "\\*" is meant to be seen.
        let marks = Array("*_`#|[]"), hidden = marks.indices.map { String(UnicodeScalar(0xE000 + UInt32($0))!) }
        var text = text
        if text.contains("\\") { for (i, m) in marks.enumerated() { text = text.replacing("\\\(m)", with: hidden[i]) } }
        text = Self.runTogether(text)
        for (mark, new) in [("(?m)^\\s*```.*$", ""), ("(?m)^\\s*#{1,6}\\s+", ""), ("(?m)^\\s*(?:[*+•-]|>)(?:\\s+|$)(?:\\[[ xX]\\]\\s+)?", ""),
                            ("!?\\[([^\\]\\n]+)\\]\\((?:[^()\\n]|\\([^()\\n]*\\))*\\)", "$1"), ("\\*\\*|`", ""),
                            ("(?<![\\w*])\\*(\\S(?:[^*\\n]*\\S)?)\\*(?![\\w*])", "$1"), ("(?<!\\w)__(\\S(?:.*?\\S)?)__(?!\\w)", "$1"),
                            // A star at the start of a word is a mark that is still being written.
                            ("(?<!\\S)\\*(?=\\w)", "")] {
            text = text.replacingOccurrences(of: mark, with: new, options: .regularExpression)
        }
        if text.contains(where: { hidden.contains(String($0)) }) { for (i, m) in marks.enumerated() { text = text.replacing(hidden[i], with: String(m)) } }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

// MARK: - Box

private extension Animation {
    /// For a box that follows words as they come: quick, and never past its goal.
    static let words = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.25)
}

/// The black box under the pill with what Bubble says. A click anywhere on it opens the chat.
/// Only this view reads the answer, so new words re-render nothing else.
struct AnswerBox: View {
    var model: BubbleModel
    /// Bubble waits for a yes or no; then the question is all that counts.
    var asking: Bool
    /// What VoiceOver has read out already.
    @State private var told = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear.allowsHitTesting(false)
            if !asking, let text = model.answerText, let rect = model.answerRect {
                AnswerFace(text: text, color: AnswerLook.shared.color.color)
                    .id(model.answerNumber)
                    .contentShape(RoundedRectangle(cornerRadius: 8))
                    .onTapGesture { model.open() }
                    .onHover { model.overAnswer = $0 }
                    .onDisappear { model.overAnswer = false }
                    .pointerStyle(.link)
                    .help("Click to open the chat")
                    .accessibilityElement()
                    .accessibilityLabel("Bubble's answer")
                    .accessibilityValue(AnswerText.plain(model.answer ?? ""))
                    .accessibilityHint("Opens the chat")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { model.open() }
                    .position(x: rect.midX, y: rect.midY)
                    .animation(reduceMotion ? nil : .words, value: text)
                    .animation(reduceMotion ? nil : .words, value: model.answerSide.above)
                    .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.16)),
                                            removal: .opacity.animation(.easeOut(duration: 0.12))))
            }
        }
        .animation(.pop, value: model.answerText == nil || asking)
        .task(id: model.answer) { await tell() }
    }

    /// Reads the answer out to VoiceOver once it has stopped growing for a moment, and later only what is new.
    private func tell() async {
        guard let answer = model.answer else { told = ""; return }
        guard (try? await Task.sleep(for: .seconds(0.8))) != nil, !model.isOpen, !asking else { return }
        let all = AnswerText.plain(answer)
        let new = all.hasPrefix(told) ? String(all.dropFirst(told.count)) : all
        told = all
        if new.contains(where: { !$0.isWhitespace }) { AccessibilityNotification.Announcement(new).post() }
    }
}

/// The box itself, also for the preview in Settings. Black in light and dark.
struct AnswerFace: View {
    var text: AnswerText
    var color: Color

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Color.clear
            .overlay(alignment: text.rightToLeft ? .topTrailing : .topLeading) {
                lines.padding(.horizontal, text.padding.width).padding(.vertical, text.padding.height)
            }
            .overlay(alignment: text.rightToLeft ? .bottomLeading : .bottomTrailing) {
                if text.cut {
                    Text(AnswerText.more).font(Font(text.moreFont)).foregroundStyle(.white.opacity(0.65)).fixedSize()
                        .frame(height: text.lineHeight)
                        .padding(.horizontal, text.padding.width).padding(.vertical, text.padding.height)
                        .transition(.opacity)
                }
            }
            .frame(width: text.box.width, height: text.box.height)
            .background(.black, in: shape)
            .clipShape(shape)
            // Keeps its outline on a black wallpaper.
            .overlay { shape.strokeBorder(.white.opacity(0.14), lineWidth: 0.5).allowsHitTesting(false) }
            .background { shape.fill(.black).shadow(color: .black.opacity(0.28), radius: 12, y: 4) }
            .animation(.tone, value: color)
    }

    private var lines: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(text.lines) { line in
                HStack(spacing: text.space) {
                    ForEach(line.words) { word in
                        Text(word.text).font(Font(text.font)).foregroundStyle(color)
                            .fixedSize().frame(width: word.width, alignment: .leading)
                            // A word that is still growing is swapped at once; only new words fade in.
                            .contentTransition(.identity)
                            .transition(new)
                    }
                }
                .frame(height: text.lineHeight)
                .transition(new)
            }
        }
        .fixedSize()
        .environment(\.layoutDirection, text.rightToLeft ? .rightToLeft : .leftToRight)
    }

    private var new: AnyTransition { .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.16)), removal: .identity) }
}

// MARK: - Settings

/// Settings: size and colour of the answer text, with a preview.
struct AnswerCard: View {
    @Bindable private var look = AnswerLook.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let text = AnswerText("Yes, I can hear you", scale: 1, size: look.size, widest: 440)
        VStack(alignment: .leading, spacing: 16) {
            AnswerFace(text: text, color: look.color.color)
                .frame(maxWidth: .infinity)
                // Tall enough for the usual sizes, so the choices below stay where they are.
                .frame(height: max(104, text.box.height + 32))
                .background(Theme.tint, in: RoundedRectangle(cornerRadius: 4))
                .animation(reduceMotion ? nil : .words, value: text)
                .accessibilityElement().accessibilityLabel("Preview: Yes, I can hear you")
            VStack(alignment: .leading, spacing: 8) {
                row("Text size", "\(Int((look.size * 100).rounded()))%")
                Chips(label: "Text size", options: [(0.85, "Small"), (1.0, "Normal"), (1.4, "Large"), (2.0, "Huge")], selection: $look.size)
            }
            VStack(alignment: .leading, spacing: 8) {
                row("Text colour", look.color.name)
                HStack(spacing: 8) { ForEach(AnswerLook.Tone.allCases) { square($0) } }
            }
            Theme.line.frame(height: 1)
            HStack(spacing: 16) {
                Text("While an answer shows, you can also say “make that red and twice as big”.")
                    .font(Theme.font(12)).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Back to normal") { withAnimation(reduceMotion ? nil : .pop) { look.reset() } }
                    .buttonStyle(KeyButton()).inkFocus(4).disabled(look.isNormal).fixedSize()
            }
        }
        .font(Theme.font(14)).foregroundStyle(Theme.ink)
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background { CardFace() }
    }

    private func row(_ name: String, _ value: String) -> some View {
        HStack {
            Text(name)
            Spacer(minLength: 12)
            Text(value).foregroundStyle(Theme.soft).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    private func square(_ tone: AnswerLook.Tone) -> some View {
        let on = look.color == tone
        return Button { look.color = tone } label: {
            RoundedRectangle(cornerRadius: 3).fill(tone.color)
                .strokeBorder(Theme.ink.opacity(0.25), lineWidth: 1)
                .padding(4).frame(width: 32, height: 32)
                .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(on ? Theme.ink : .clear, lineWidth: 2) }
                .contentShape(Rectangle())
        }
        .buttonStyle(Squish()).inkFocus(4)
        .help(tone.name)
        .accessibilityLabel("Text colour: \(tone.name)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
