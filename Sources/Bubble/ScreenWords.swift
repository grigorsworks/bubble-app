import AppKit
@preconcurrency import Vision

/// Reads the words out of a picture on this Mac, for windows that name almost nothing: games, remote desktops, drawn apps.
/// The picture never leaves the Mac. Whoever calls this has blacked out private fields before.
enum ScreenWords {
    /// A line of words. `box` in thousandths of the picture, from its top left corner.
    struct Word: Equatable, Sendable {
        var text: String
        var box: CGRect
        var sure: Float = 1
    }

    /// Too few names to work with. A long text in one field, or a small dialog, is fine as it is.
    static func isThin(_ s: ScreenSnapshot) -> Bool {
        if RiskRules.isPasswordManager(s.app) || s.notes.contains("This app has no open window") { return false }
        let frameButtons = ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton"]
        var names = 0, letters = 0
        for e in s.elements where e.offscreen == nil && e.role != "AXMenuBarItem" && !frameButtons.contains(e.subrole) {
            if e.secret { names += 1; continue }
            let said = e.label.count + (e.value ?? "").count
            if said > 0 { names += 1; letters += said }
        }
        return names < (s.dialog ? 2 : 5) && letters < 200
    }

    /// What is found within `limit` seconds, top to bottom. Empty when nothing is there or it takes longer.
    static func read(_ image: CGImage, limit: TimeInterval) async -> [Word] {
        let request = make()
        let answer = FirstAnswer<[Word]>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                answer.wait(done)
                line.async {
                    if answer.isGiven { return }
                    guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { answer.give([]); return }
                    answer.give(words(request.results ?? [], CGSize(width: image.width, height: image.height)))
                }
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + max(0.05, limit)) {
                    if answer.give([]) { request.cancel() }
                }
            }
        } onCancel: {
            if answer.give([]) { request.cancel() }
        }
    }

    /// One place per line, the middle of the words: "412,300 Start game".
    static func text(_ words: [Word], limit: Int = 6000) -> String {
        var out = "", left = words.count
        for w in words {
            let next = "\(Int(w.box.midX.rounded())),\(Int(w.box.midY.rounded())) \(w.text)"
            if out.count + next.count > limit { return out + "\n(\(left) more lines left out)" }
            out += (out.isEmpty ? "" : "\n") + next
            left -= 1
        }
        return out
    }

    /// The first reading after a start loads Apple's models and is slow. Call it early, at a quiet moment.
    static func warmUp() {
        Task.detached(priority: .utility) {
            guard let c = CGContext(data: nil, width: 320, height: 60, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return }
            c.setFillColor(gray: 1, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: 320, height: 60))
            c.setFillColor(gray: 0, alpha: 1)
            let word = CTLineCreateWithAttributedString(NSAttributedString(string: "Start game", attributes: [.font: NSFont.systemFont(ofSize: 28)]))
            c.textPosition = CGPoint(x: 20, y: 20)
            CTLineDraw(word, c)
            if let image = c.makeImage() { _ = await read(image, limit: 60) }
        }
    }

    // MARK: Inside

    /// One picture at a time: two at once only slow each other down.
    private static let line = DispatchQueue(label: "bubble.words", qos: .userInitiated)

    /// Measured at 1400 px: accurate 60-140 ms with 98% of lines right, fast 10-40 ms with half of the small print wrong.
    /// Finding out the language costs up to 200 ms more, and only these need it: Latin and Cyrillic are read without.
    private static let otherLetters = Locale.preferredLanguages.contains { l in ["zh", "ja", "ko", "yue", "ar", "th"].contains { l.hasPrefix($0) } }

    static func make(_ level: VNRequestTextRecognitionLevel = .accurate, correct: Bool = false, detect: Bool = otherLetters) -> VNRecognizeTextRequest {
        let r = VNRecognizeTextRequest()
        r.recognitionLevel = level
        r.usesLanguageCorrection = correct
        r.automaticallyDetectsLanguage = detect
        return r
    }

    /// Vision's lines, cut where a wide gap shows that two things only happen to stand side by side.
    static func words(_ found: [VNRecognizedTextObservation], _ size: CGSize) -> [Word] {
        var out: [Word] = []
        func place(_ b: CGRect) -> CGRect { CGRect(x: b.minX * 1000, y: (1 - b.maxY) * 1000, width: b.width * 1000, height: b.height * 1000) }
        for seen in found {
            guard let best = seen.topCandidates(1).first, best.confidence >= 0.3 else { continue }
            let text = best.string, whole = place(seen.boundingBox)
            // Gaps are compared in pixels: thousandths differ between the two directions.
            let gap = whole.height / 1000 * size.height * 1.3
            var parts: [(Range<String.Index>, CGRect)] = []
            text.enumerateSubstrings(in: text.startIndex..., options: [.byWords, .substringNotRequired]) { _, r, _, _ in
                guard let b = try? best.boundingBox(for: r)?.boundingBox else { return }
                let box = place(b)
                if let last = parts.last, (box.minX - last.1.maxX) / 1000 * size.width < gap { parts[parts.count - 1] = (last.0.lowerBound..<r.upperBound, last.1.union(box)) }
                else { parts.append((r, box)) }
            }
            if parts.count < 2 { parts = [(text.startIndex..<text.endIndex, whole)] }
            for (i, p) in parts.enumerated() {
                // Signs between two parts, such as "$", stay with the part they stand in front of or behind.
                let from = i == 0 ? text.startIndex : text[parts[i - 1].0.upperBound...].firstIndex(where: \.isWhitespace) ?? p.0.lowerBound
                let to = i == parts.count - 1 ? text.endIndex : text[p.0.upperBound...].firstIndex(where: \.isWhitespace) ?? p.0.upperBound
                guard from < to else { continue }
                let clean = ScreenText.clean(String(text[from..<to]), max: 200)
                if !clean.isEmpty { out.append(Word(text: clean, box: p.1, sure: best.confidence)) }
            }
        }
        return out.sorted { a, b in
            // The same row when the middles lie closer than half a line; a coarse row number keeps the order consistent.
            let ra = (a.box.midY / 12).rounded(), rb = (b.box.midY / 12).rounded()
            return ra != rb ? ra < rb : a.box.minX < b.box.minX
        }
    }
}

/// An answer that is given once, whoever is first: the work, the clock or the stop.
final class FirstAnswer<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T?
    private var waiting: CheckedContinuation<T, Never>?
    var isGiven: Bool { lock.withLock { value != nil } }

    func wait(_ c: CheckedContinuation<T, Never>) {
        let now: T? = lock.withLock { if value == nil { waiting = c }; return value }
        if let now { c.resume(returning: now) }
    }
    @discardableResult func give(_ v: T) -> Bool {
        let (first, c): (Bool, CheckedContinuation<T, Never>?) = lock.withLock {
            guard value == nil else { return (false, nil) }
            value = v
            defer { waiting = nil }
            return (true, waiting)
        }
        c?.resume(returning: v)
        return first
    }
}
