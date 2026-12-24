import SwiftUI
import AppKit

enum Status: String, CaseIterable {
    case ready = "Ready", listening = "Listening", thinking = "Thinking"
    case working = "Working", needsOK = "Needs permission", paused = "Paused"
    var isActive: Bool { self != .ready }
}

extension Animation {
    // Wayzerr's curves and times, from its motion.css: a quick start, a soft landing, no bounce.
    private static func out(_ seconds: Double) -> Animation { .timingCurve(0.23, 1, 0.32, 1, duration: seconds) }
    /// Big changes: the bubble growing into the window and back, lists opening.
    static let morph = out(0.3)
    /// Something new, such as a message.
    static let enter = out(0.25)
    /// Small changes, and pages fading in.
    static let pop = out(0.2)
    /// Colours under the mouse.
    static let tone = out(0.15)
    /// A switch's knob.
    static let slide = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.18)
    /// Down at once, then back with the only little spring there is.
    static func press(_ down: Bool) -> Animation {
        down ? .timingCurve(0.23, 1, 0.32, 1, duration: 0.06) : .timingCurve(0.34, 1.4, 0.5, 1, duration: 0.18)
    }
}

/// Everything about where the bubble is and what shape it has.
/// Points are measured from the top left of the screen the bubble is on.
@MainActor @Observable
final class BubbleModel {
    /// How far outside the open window its edges can still be grabbed.
    static let windowGrab: CGFloat = 5

    /// How large the closed bubble is; 1 is normal. Everything in it is laid out at its real size, never stretched.
    private(set) var scale: CGFloat = 1
    /// The size the user gave the window, or nil for the normal one.
    private(set) var windowSize: CGSize?
    /// The bubble's corner is being dragged.
    var sizing = false
    /// What the Dock takes from the left, bottom and right of the screen.
    var dock = NSEdgeInsets()
    var logoSize: CGFloat { 60 * scale }
    private var pillScale: CGFloat { SizeRules.pillScale(scale) }

    var status: Status = .ready
    /// The microphone is on for talking to Bubble through the pill.
    var listening = false
    /// What Bubble says, for the black box under the pill. It fills while the answer is being written.
    var answer: String? { didSet { if answer == nil, overAnswer { overAnswer = false } } }
    /// The mouse is on the answer box, so it should stay.
    var overAnswer = false
    /// What the pill and the character show.
    var shownStatus: Status { status == .ready && listening ? .listening : status }
    var hovering = false
    var isOpen = false
    /// Goes up with every new answer, so each gets a box of its own.
    var answerNumber = 0
    var showSettings = false
    var dragging = false
    var screenSize = CGSize(width: 1440, height: 900)
    var topInset: CGFloat = 30
    /// Centre of the logo.
    var anchor = CGPoint(x: 720, y: 80)
    var openOrigin = CGPoint.zero
    /// The mouse while it is over the closed bubble. The logo reads it on every frame it draws,
    /// so moving the mouse must not (and does not) re-render anything by itself.
    @ObservationIgnored var pointer: CGPoint?
    /// Set by the open window while something inside it should get Escape first.
    @ObservationIgnored var escapeHook: (() -> Void)?

    init() {
        let saved = UserDefaults.standard
        if let s = saved.object(forKey: "bubbleScale") as? Double { scale = SizeRules.scale(s) }
        if let s = saved.string(forKey: "windowSize").map(NSSizeFromString), s.width > 0, s.height > 0 { windowSize = s }
    }

    func setScale(_ s: CGFloat) {
        scale = SizeRules.scale(s)
        anchor = clampAnchor(anchor)
    }

    func saveScale() { UserDefaults.standard.set(Double(scale), forKey: "bubbleScale") }

    /// Where the window may be made larger: the screen without the menu bar and the Dock.
    var room: CGRect {
        CGRect(x: dock.left + 12, y: topInset + 8, width: max(200, screenSize.width - dock.left - dock.right - 24),
               height: max(200, screenSize.height - topInset - dock.bottom - 20))
    }

    func setWindow(_ rect: CGRect) {
        windowSize = rect.size
        openOrigin = rect.origin
    }

    func saveWindow() {
        if let windowSize { UserDefaults.standard.set(NSStringFromSize(windowSize), forKey: "windowSize") }
        else { UserDefaults.standard.removeObject(forKey: "windowSize") }
    }

    func resetWindow() {
        windowSize = nil
        openOrigin = clampOpen(openOrigin)
        saveWindow()
    }

    var openSize: CGSize {
        if let windowSize { return SizeRules.window(windowSize, room: room.size) }
        return CGSize(width: min(SizeRules.normalWindow.width, screenSize.width - 40),
               height: min(SizeRules.normalWindow.height, screenSize.height - topInset - 40))
    }

    /// What the pill shows: a word, volume bars while the microphone is on, or both.
    var pillText: PillText {
        let bars = !listening || status == .needsOK ? 0 : (status == .ready ? PillText.manyBars : PillText.fewBars)
        return PillText(word: listening && status == .ready ? nil : shownStatus.rawValue, bars: bars, scale: pillScale)
    }

    var pillSize: CGSize {
        let text = pillText, s = text.scale
        var width = text.width + 26 * s
        if shownStatus.isActive { width += 22 * s }
        if hovering { width += 40 * s }
        return CGSize(width: width, height: (hovering ? 32 : 26) * s)
    }

    var pillRect: CGRect {
        let s = pillSize
        // Longer labels are wider than the logo's margin, so keep them on the screen.
        let x = min(max(anchor.x - s.width / 2, 8), max(8, screenSize.width - s.width - 8))
        return CGRect(x: x, y: anchor.y + logoSize / 2 + 5 * scale, width: s.width, height: s.height)
    }

    // MARK: Answer box

    /// The answer, already broken into lines, or nil when there is no box to show.
    var answerText: AnswerText? {
        guard !isOpen, status != .needsOK, let answer else { answerMemory = nil; return nil }
        let size = AnswerLook.shared.size, side = answerSide
        // Larger text gets a wider box too, or only two words would fit in a line.
        let widest = min(380 * pillScale * max(1, size).squareRoot(), screenSize.width - 16)
        let text: AnswerText
        if let old = answerMemory, old.answer == answer, old.text.scale == pillScale, old.text.size == size,
           old.widest == widest, old.room == side.room { text = old.text } else {
            text = AnswerText(answer, scale: pillScale, size: size, widest: widest, room: side.room)
            answerMemory = (answer, widest, side.room, text)
        }
        return text.lines.isEmpty ? nil : text
    }
    @ObservationIgnored private var answerMemory: (answer: String, widest: CGFloat, room: CGFloat, text: AnswerText)?

    /// Which side of the bubble the box is on, where it starts there, and how tall it may get.
    /// Chosen for the tallest box, so it never changes sides while the answer grows.
    var answerSide: (above: Bool, edge: CGFloat, room: CGFloat) {
        // Measured from the pill at its tallest, so the box stays still when the mouse reaches the pill.
        let below = anchor.y + logoSize / 2 + 5 * scale + 32 * pillScale + 6 * scale
        let above = anchor.y - logoSize / 2 - 10 * scale
        let roomBelow = screenSize.height - dock.bottom - 8 - below, roomAbove = above - topInset - 4
        let tallest = AnswerText.height(lines: AnswerText.maxLines, scale: pillScale, size: AnswerLook.shared.size)
        return roomBelow >= tallest || roomBelow >= roomAbove ? (false, below, roomBelow) : (true, above, roomAbove)
    }

    /// The black box, or nil when there is none.
    var answerRect: CGRect? {
        guard let box = answerText?.box else { return nil }
        let side = answerSide
        let x = min(max(anchor.x - box.width / 2, 8), max(8, screenSize.width - box.width - 8))
        let y = min(max(side.above ? side.edge - box.height : side.edge, topInset + 4), max(topInset + 4, screenSize.height - box.height - 8))
        return CGRect(x: x, y: y, width: box.width, height: box.height)
    }

    var openRect: CGRect { CGRect(origin: openOrigin, size: openSize) }
    var glassRect: CGRect { isOpen ? openRect : pillRect }
    var cornerRadius: CGFloat { isOpen ? 10 : 8 * pillScale }

    var logoRect: CGRect {
        CGRect(x: anchor.x - logoSize / 2, y: anchor.y - logoSize / 2,
               width: logoSize, height: logoSize)
    }

    /// Where the mouse should reach us; everywhere else clicks go to the app below.
    func isInteractive(_ p: CGPoint) -> Bool {
        if dragging || sizing { return true }
        if isOpen { return isOnWindow(p) }
        return isOnBubble(p) || answerRect?.contains(p) == true
    }

    /// The character and the pill, without the answer box.
    func isOnBubble(_ p: CGPoint) -> Bool {
        if isOpen { return false }
        // Two areas, not one big box: beside the character, clicks still go to the app below.
        return logoRect.insetBy(dx: -6, dy: -6).contains(p) || pillRect.insetBy(dx: -6, dy: -6).contains(p)
    }

    /// The open window with the thin border that resizes it.
    func isOnWindow(_ p: CGPoint) -> Bool { openRect.insetBy(dx: -Self.windowGrab, dy: -Self.windowGrab).contains(p) }

    func clampAnchor(_ p: CGPoint) -> CGPoint {
        let half = logoSize / 2
        return CGPoint(x: min(max(p.x, half + 24), screenSize.width - half - 24),
                       y: min(max(p.y, topInset + half + 4), screenSize.height - half - 5 * scale - 32 * pillScale - 11))
    }

    func clampOpen(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, 12), max(12, screenSize.width - openSize.width - 12)),
                y: min(max(p.y, topInset + 8), max(topInset + 8, screenSize.height - openSize.height - 12)))
    }

    func open(settings: Bool = false) {
        // Grow out of the bubble, towards whichever side has room.
        if !isOpen {
            openOrigin = clampOpen(CGPoint(x: anchor.x - openSize.width / 2, y: anchor.y - logoSize / 2))
            // A window as tall as the screen allows must not reach under the Dock.
            if windowSize != nil {
                openOrigin.x = min(max(openOrigin.x, room.minX), room.maxX - openSize.width)
                openOrigin.y = min(max(openOrigin.y, room.minY), room.maxY - openSize.height)
            }
        }
        if settings { SettingsPage.current = .general }
        withAnimation(.morph) {
            showSettings = settings
            hovering = false
            overAnswer = false
            isOpen = true
        }
    }

    func close() {
        escapeHook = nil
        withAnimation(.morph) { isOpen = false; showSettings = false }
    }

    func setStatus(_ s: Status) { withAnimation(.pop) { status = s } }
}

/// What the pill holds and its exact width, so the glass, the mouse area and the drawing agree.
@MainActor struct PillText: Equatable {
    /// Bars while only listening, and next to a word.
    static let manyBars = 11, fewBars = 5

    var word: String?
    var bars: Int
    /// 1 is the normal size: a 12 point word in a line of 17.
    let scale: CGFloat
    let wordWidth: CGFloat

    init(word: String?, bars: Int = 0, scale: CGFloat = 1) {
        self.word = word
        self.bars = bars
        self.scale = scale
        wordWidth = word.map { Ruler.width($0, size: 12 * scale) } ?? 0
    }

    var lineHeight: CGFloat { 17 * scale }
    var gap: CGFloat { word != nil && bars > 0 ? 7 * scale : 0 }
    var barsWidth: CGFloat { bars == 0 ? 0 : (CGFloat(bars) * 5.5 - 2.5) * scale }
    var width: CGFloat { wordWidth + gap + barsWidth }
    var font: NSFont { Ruler.font(12 * scale) }
}

/// Measures words in the medium system font. The same ones come again with every new word, so it remembers them.
@MainActor enum Ruler {
    nonisolated static func font(_ size: CGFloat) -> NSFont { .systemFont(ofSize: size, weight: .medium) }

    /// Rounded up to half points, so words sit on whole pixels.
    static func width(_ text: String, size: CGFloat) -> CGFloat {
        if let known = widths[size]?[text] { return known }
        let width = ((text as NSString).size(withAttributes: [.font: font(size)]).width * 2).rounded(.up) / 2
        if widths.count > 6 || widths[size, default: [:]].count > 4000 { widths = [:] }
        widths[size, default: [:]][text] = width
        return width
    }
    private static var widths: [CGFloat: [String: CGFloat]] = [:]
}

struct Message: Codable, Identifiable, Equatable {
    var id = UUID()
    var fromUser: Bool
    var text: String
    /// What Bubble did while answering. Optional, so chats saved by older versions still open.
    var steps: [Step]?
    /// When it was sent, and how long the answer took. Older chats don't know.
    var sent: Date?
    var seconds: Double?
}

struct Chat: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    /// Only read from chats saved by versions before 1.1.6.
    var isMain = false
    var messages: [Message] = []
    var updated = Date()
    /// Missing in chats saved by versions before 1.2.1, so they must be able to be nil.
    var pinned: Bool?
    /// The user chose the title, so it no longer follows the first message.
    var named: Bool?
    var isPinned: Bool { pinned == true }

    /// The whole chat as plain text.
    var plainText: String {
        messages.filter { !$0.text.isEmpty }.map { ($0.fromUser ? "You: " : "Bubble: ") + $0.text }.joined(separator: "\n\n")
    }
}

@MainActor @Observable
final class ChatStore {
    private(set) var chats: [Chat] = []
    /// The chat the user is on, also with the window closed. Remembered after quitting.
    var selectedID: UUID? {
        didSet { if selectedID != oldValue { UserDefaults.standard.set(selectedID?.uuidString, forKey: Self.lastChat) } }
    }
    private static let lastChat = "lastChat"
    private var lastSave = Date.distantPast
    private(set) var saveError: String?
    /// The saved chats were damaged at launch. Stays until Bubble quits, so a later save can't hide it.
    private(set) var loadProblem: String?

    private let file: URL
    /// Writing thousands of chats takes a while, so it never happens on the main thread.
    private let disk = DispatchQueue(label: "bubble.chats", qos: .userInitiated)
    /// The newest chats still to be written, and whether a write is under way.
    @ObservationIgnored private var unsaved: [Chat]?
    @ObservationIgnored private var writing = false
    /// Set when the saved chats could be neither read nor moved aside, so they must not be overwritten.
    private var saveBlocked = false

    init() {
        let dir = URL.applicationSupportDirectory.appending(path: "Bubble")
        file = dir.appending(path: "chats.json")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            chats = try JSONDecoder().decode([Chat].self, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile {
            // First launch.
        } catch {
            // Keep an unreadable file instead of overwriting it, and save every whole chat out of it.
            chats = (try? Data(contentsOf: file)).map(Self.rescue) ?? []
            do {
                try FileManager.default.moveItem(
                    at: file, to: dir.appending(path: "chats-unreadable-\(Int(Date().timeIntervalSince1970)).json"))
                loadProblem = (chats.isEmpty ? "Your saved chats couldn't be read." : "Some saved chats were damaged. The rest are here.")
                    + " The old file was kept in \(dir.path(percentEncoded: false))"
            } catch {
                saveBlocked = true
                saveError = Self.blockedMessage
            }
        }
        // Two chats with one id would confuse the list.
        var seen = Set<UUID>()
        for i in chats.indices {
            if !seen.insert(chats[i].id).inserted { chats[i].id = UUID() }
            // Older versions had one main chat. It is a chat like any other now, named after its first message.
            if chats[i].isMain {
                chats[i].isMain = false
                chats[i].title = chats[i].messages.first(where: \.fromUser).map { Self.title($0.text) } ?? "New chat"
            }
        }
        if chats.isEmpty { chats = [Chat(title: "New chat")] }
        let last = UserDefaults.standard.string(forKey: Self.lastChat).flatMap(UUID.init(uuidString:))
        selectedID = (chats.first { $0.id == last } ?? chats.max { $0.updated < $1.updated })?.id
    }

    /// The chats in a damaged file that are still whole: every complete { } at the top level is tried by itself.
    private static func rescue(_ data: Data) -> [Chat] {
        var found: [Chat] = [], depth = 0, start = 0, quoted = false, escaped = false
        for (i, byte) in data.enumerated() {
            if escaped { escaped = false; continue }
            switch byte {
            case UInt8(ascii: "\\"): escaped = quoted
            case UInt8(ascii: "\""): quoted.toggle()
            case UInt8(ascii: "{") where !quoted:
                if depth == 0 { start = i }
                depth += 1
            case UInt8(ascii: "}") where !quoted && depth > 0:
                depth -= 1
                if depth == 0, let chat = try? JSONDecoder().decode(Chat.self, from: data[start...i]) { found.append(chat) }
            default: break
            }
        }
        return found
    }

    var selected: Chat? { chats.first { $0.id == selectedID } }

    func found(_ query: String) -> [Chat] {
        chats.filter { matches($0, query) }.sorted { $0.updated > $1.updated }
    }

    func matches(_ chat: Chat, _ query: String) -> Bool {
        query.isEmpty || chat.title.localizedCaseInsensitiveContains(query)
            || chat.messages.contains { $0.text.localizedCaseInsensitiveContains(query) }
    }

    func newChat() {
        // Reuse an empty chat rather than piling them up.
        if let i = chats.firstIndex(where: { $0.messages.isEmpty && $0.named != true && !$0.isPinned }) {
            chats[i].updated = Date()
            selectedID = chats[i].id
            return
        }
        let chat = Chat(title: "New chat")
        chats.append(chat)
        selectedID = chat.id
        save()
    }

    func send(_ text: String) {
        guard let i = chats.firstIndex(where: { $0.id == selectedID }) else { return }
        if chats[i].messages.isEmpty, chats[i].named != true { chats[i].title = Self.title(text) }
        chats[i].messages.append(Message(fromUser: true, text: text, sent: Date()))
        chats[i].updated = Date()
        save()
    }

    /// The header and sidebar shorten it with an ellipsis where it doesn't fit.
    private static func title(_ text: String) -> String { text.count > 80 ? text.prefix(80) + "…" : text }

    /// The user went on talking: the same paragraph grows. False when the message isn't there.
    func extend(_ message: UUID, with text: String, in chat: UUID) -> Bool {
        guard let c = chats.firstIndex(where: { $0.id == chat }),
              let m = chats[c].messages.lastIndex(where: { $0.id == message && $0.fromUser }) else { return false }
        let old = chats[c].messages[m].text
        chats[c].messages[m].text = Self.joined(old, text)
        // A chat is named after its first message, so the name grows with it.
        if m == 0, chats[c].named != true, chats[c].title == Self.title(old) { chats[c].title = Self.title(chats[c].messages[m].text) }
        chats[c].updated = Date()
        save()
        return true
    }

    /// Two pieces of speech as running text. The recogniser ends every pause with a full stop.
    static func joined(_ a: String, _ b: String) -> String {
        guard !a.isEmpty, !b.isEmpty else { return a + b }
        let first = b.prefix { $0.isLetter }.lowercased()
        guard a.hasSuffix("."), !a.hasSuffix(".."), ["and", "then", "but", "or", "so", "because", "with", "to", "in", "on", "for", "und", "dann", "aber", "oder"].contains(first)
        else { return a + " " + b }
        return a.dropLast() + " " + b.prefix(1).lowercased() + b.dropFirst()
    }

    /// Adds or replaces one of Bubble's own messages. Written to disk every few seconds while it grows,
    /// and always when `final`.
    func putReply(_ message: Message, in chat: UUID, final: Bool) {
        guard let i = chats.firstIndex(where: { $0.id == chat }) else { return }
        if let j = chats[i].messages.lastIndex(where: { $0.id == message.id }) { chats[i].messages[j] = message }
        else { chats[i].messages.append(message) }
        guard final || Date().timeIntervalSince(lastSave) > 3 else { return }
        chats[i].updated = Date()
        save()
    }

    func pin(_ id: UUID, _ on: Bool) {
        guard let i = chats.firstIndex(where: { $0.id == id }) else { return }
        chats[i].pinned = on
        save()
    }

    func rename(_ id: UUID, _ title: String) {
        let title = title.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty, let i = chats.firstIndex(where: { $0.id == id }), chats[i].title != title else { return }
        chats[i].title = Self.title(title)
        chats[i].named = true
        save()
    }

    func delete(_ id: UUID) {
        chats.removeAll { $0.id == id }
        if chats.isEmpty { chats = [Chat(title: "New chat")] }
        if selected == nil { selectedID = chats.max { $0.updated < $1.updated }?.id }
        save()
    }

    private static let blockedMessage = "Your saved chats couldn't be read, so new messages aren't being saved."

    private func save() {
        lastSave = Date()
        guard !saveBlocked else { saveError = Self.blockedMessage; return }
        unsaved = chats
        if !writing { write() }
    }

    private func write() {
        guard let chats = unsaved else { return }
        unsaved = nil
        writing = true
        disk.async { [file] in
            let problem = Self.put(chats, in: file)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.writing = false
                    if self.saveError != problem { self.saveError = problem }
                    self.write()
                }
            }
        }
    }

    /// Waits until everything is on disk. For quitting.
    func flush() {
        disk.sync {}
        guard let chats = unsaved else { return }
        unsaved = nil
        saveError = Self.put(chats, in: file)
    }

    /// Returns what went wrong, if anything.
    private nonisolated static func put(_ chats: [Chat], in file: URL) -> String? {
        do {
            try JSONEncoder().encode(chats).write(to: file, options: .atomic)
            return nil
        } catch { return "Couldn't save chats: \(error.localizedDescription)" }
    }
}
