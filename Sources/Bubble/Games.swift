import AppKit
import CoreGraphics
import CoreText
import Vision

/// What a game program may see and do. Places are 0...1 of the game window, origin top left.
struct GameBody: Sendable {
    var picture: @Sendable () async throws -> CGImage            // the newest live picture of the window (waits for a new frame)
    var click: @Sendable (CGPoint, _ right: Bool) async throws -> Void
    var press: @Sendable (String) async throws -> Void           // "left", "up", "return", ...
    var type: @Sendable (String) async throws -> Void
    var text: @Sendable () async -> String                       // the window's text from the accessibility tree; may lack the board
}

enum Game: String, CaseIterable, Sendable {
    case aim, reaction, tiles, g2048 = "2048", minesweeper, sequence, visual, chimp, number, typing

    var title: String {
        switch self {
        case .aim: "Aim trainer"
        case .reaction: "Reaction time"
        case .tiles: "Piano tiles"
        case .g2048: "2048"
        case .minesweeper: "Minesweeper"
        case .sequence: "Sequence memory"
        case .visual: "Visual memory"
        case .chimp: "Chimp test"
        case .number: "Number memory"
        case .typing: "Typing test"
        }
    }

    /// Phrases that name a game, as whole words.
    private var phrases: [String] {
        switch self {
        case .aim: ["aim trainer", "aim training", "aim test", "aim", "aimtrainer", "aimlab", "aimbooster"]
        case .reaction: ["reaction time", "reaction test", "reaction speed", "reaction", "reactiontime", "reflex test"]
        case .tiles: ["piano tiles", "piano tile", "magic tiles", "pianotiles", "don t tap the white tile", "white tile"]
        case .g2048: ["2048", "twenty forty eight", "two thousand forty eight", "two thousand and forty eight", "20 48", "twenty 48", "2 048"]
        case .minesweeper: ["minesweeper", "mine sweeper", "minesweepers", "mines sweeper"]
        case .sequence: ["sequence memory", "sequence test", "sequence"]
        case .visual: ["visual memory", "visual test"]
        case .chimp: ["chimp test", "chimp", "chimpanzee test", "chimpanzee"]
        case .number: ["number memory", "numbers memory", "number test"]
        case .typing: ["typing test", "typing speed", "type test", "typing game", "speed typing", "typing"]
        }
    }

    private static func plain(_ s: String) -> String {
        " " + s.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ") + " "
    }

    private static func only(_ text: String, counts: (String) -> Bool) -> Game? {
        let text = plain(text)
        let hits = allCases.filter { game in game.phrases.contains { counts($0) && text.contains(" \($0) ") } }
        return hits.count == 1 ? hits[0] : nil
    }

    static func named(_ said: String) -> Game? { only(said) { _ in true } }

    /// The whole text is the game's name and nothing else, so "typing sounds" or a song called "Aim" is no game.
    static func exactly(_ said: String) -> Game? {
        var words = plain(said).split(separator: " ").map(String.init)
        while let last = words.last, words.count > 1, ["game", "me", "for", "now", "please", "here", "again"].contains(last) { words.removeLast() }
        while let first = words.first, words.count > 1, ["the", "a", "some", "game"].contains(first) { words.removeFirst() }
        let name = words.joined(separator: " ")
        return allCases.first { $0.phrases.contains(name) && (name.contains(" ") || ["2048", "minesweeper", "aimtrainer", "chimp"].contains(name)) }
    }

    /// Titles name all sorts of things ("Typing indicators – GitHub"), so single everyday words don't count here.
    static func shown(in windowTitle: String) -> Game? {
        only(windowTitle) { $0.contains(" ") || ["2048", "minesweeper", "aimtrainer", "aimbooster", "pianotiles"].contains($0) }
    }
}

enum GamePlayer {
    /// Plays until it's over, `until` passes, or the task is cancelled. Every body call throws when the user stops; that error goes through at once.
    static func play(_ game: Game, _ body: GameBody, area: CGRect?, color: String?, until: ContinuousClock.Instant) async throws -> String {
        let t = GameTable(body: body, until: until)
        switch game {
        case .aim: return try await aim(t, area: area, color: color)
        case .reaction: return try await reaction(t, area: area, color: color)
        case .tiles: return try await tiles(t, area: area, color: color)
        case .g2048: return try await play2048(t)
        case .minesweeper: return try await minesweeper(t)
        case .sequence: return try await sequence(t, area: area)
        case .visual: return try await visual(t, area: area)
        case .chimp: return try await chimp(t, area: area)
        case .number: return try await number(t, area: area)
        case .typing: return try await typing(t, area: area)
        }
    }
}

/// The body plus the clock, in picture pixels.
struct GameTable: Sendable {
    let body: GameBody
    let until: ContinuousClock.Instant
    var over: Bool { .now >= until }

    func look() async throws -> GameSight {
        try Task.checkCancellation()
        guard let s = GameSight(try await body.picture()) else { throw BrainError("I couldn't read the picture of the game.") }
        return s
    }
    /// Looks until `see` finds something. The page may still be loading, so it gets up to 6 seconds.
    func find<T>(_ missing: String, _ see: (GameSight) async throws -> T?) async throws -> (GameSight, T) {
        let limit = min(until, .now + .seconds(6))
        while true {
            let s = try await look()
            if let found = try await see(s) { return (s, found) }
            if .now >= limit { throw BrainError(missing) }
            try await rest(15)
        }
    }
    func click(_ x: Int, _ y: Int, in s: GameSight, right: Bool = false) async throws {
        try Task.checkCancellation()
        try await body.click(CGPoint(x: (Double(x) + 0.5) / Double(s.w), y: (Double(y) + 0.5) / Double(s.h)), right)
    }
    func click(_ b: GameBox, in s: GameSight) async throws { try await click(b.midX, b.midY, in: s) }
    /// The number in front of `unit` on a result page.
    func score(_ s: GameSight, _ zone: GameBox, _ unit: String) async -> Int? {
        func number(_ text: String) -> Int? {
            text.range(of: "[0-9]+\\s?\(unit)\\b", options: .regularExpression).flatMap { Int(text[$0].filter(\.isNumber)) }
        }
        if let n = number(await body.text()) { return n }
        return await s.words(zone).lazy.compactMap { number($0.text) }.first
    }
    func rest(_ ms: Int) async throws { try await Task.sleep(for: .milliseconds(ms)) }
}

// MARK: - Seeing

struct GameColor: Equatable, Sendable {
    var r: Int, g: Int, b: Int
    init(_ r: Int, _ g: Int, _ b: Int) { self.r = r; self.g = g; self.b = b }
    init?(hex: String) {
        let s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard s.count == 6, let v = Int(s, radix: 16) else { return nil }
        self.init(v >> 16, v >> 8 & 255, v & 255)
    }
    /// The largest difference of one channel.
    @inline(__always) func off(_ o: GameColor) -> Int { max(abs(r - o.r), abs(g - o.g), abs(b - o.b)) }
    @inline(__always) var light: Int { (r * 2 + g * 5 + b) / 8 }
    func mixed(_ o: GameColor, _ part: Double) -> GameColor {
        let m = { (a: Int, b: Int) in Int((Double(a) + Double(b - a) * part).rounded()) }
        return GameColor(m(r, o.r), m(g, o.g), m(b, o.b))
    }
    static let white = GameColor(255, 255, 255)
}

/// A box in picture pixels; x1 and y1 are just outside.
struct GameBox: Equatable, Sendable {
    var x0: Int, y0: Int, x1: Int, y1: Int
    var n = 0   // how many looked-at pixels belong to it
    var w: Int { x1 - x0 }
    var h: Int { y1 - y0 }
    var midX: Int { (x0 + x1) / 2 }
    var midY: Int { (y0 + y1) / 2 }
    var aspect: Double { Double(w) / Double(max(1, h)) }
    func fill(_ step: Int) -> Double { Double(n * step * step) / Double(max(1, w * h)) }
    func has(_ x: Int, _ y: Int) -> Bool { x >= x0 && x < x1 && y >= y0 && y < y1 }
    func grown(_ d: Int, in o: GameBox) -> GameBox { GameBox(x0: max(o.x0, x0 - d), y0: max(o.y0, y0 - d), x1: min(o.x1, x1 + d), y1: min(o.y1, y1 + d)) }
}

/// Direct reading of a picture's pixels, without redrawing it when its layout is the usual one.
final class GameSight: @unchecked Sendable {
    let image: CGImage
    let w: Int, h: Int
    private let data: CFData
    private let p: UnsafePointer<UInt8>
    private let row: Int, ri: Int, gi: Int, bi: Int
    var all: GameBox { GameBox(x0: 0, y0: 0, x1: w, y1: h) }

    init?(_ picture: CGImage) {
        var image = picture
        func usual(_ i: CGImage) -> (Int, Int, Int)? {
            guard i.bitsPerComponent == 8, i.bitsPerPixel == 32, i.colorSpace?.model == .rgb, !i.bitmapInfo.contains(.floatComponents) else { return nil }
            let first = [.first, .premultipliedFirst, .noneSkipFirst].contains(i.alphaInfo)
            let little = i.bitmapInfo.intersection(.byteOrderMask) == .byteOrder32Little
            return little ? (first ? (2, 1, 0) : (3, 2, 1)) : (first ? (1, 2, 3) : (0, 1, 2))
        }
        if usual(image) == nil {
            guard let c = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
            c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            guard let redrawn = c.makeImage() else { return nil }
            image = redrawn
        }
        guard let order = usual(image), image.width > 40, image.height > 40, let d = image.dataProvider?.data, let base = CFDataGetBytePtr(d),
              CFDataGetLength(d) >= image.bytesPerRow * (image.height - 1) + image.width * 4 else { return nil }
        self.image = image
        w = image.width; h = image.height; row = image.bytesPerRow
        data = d; p = base
        (ri, gi, bi) = order
    }

    @inline(__always) func at(_ x: Int, _ y: Int) -> GameColor {
        let q = p + min(max(y, 0), h - 1) * row + min(max(x, 0), w - 1) * 4
        return GameColor(Int(q[ri]), Int(q[gi]), Int(q[bi]))
    }

    /// A web colour as it looks in this picture (screens of a Mac are usually P3, web colours sRGB).
    func web(_ c: GameColor) -> GameColor {
        guard let space = image.colorSpace,
              let k = CGColor(srgbRed: Double(c.r) / 255, green: Double(c.g) / 255, blue: Double(c.b) / 255, alpha: 1).converted(to: space, intent: .defaultIntent, options: nil)?.components, k.count >= 3
        else { return c }
        let v = k.map { Int((min(max($0, 0), 1) * 255).rounded()) }
        return GameColor(v[0], v[1], v[2])
    }

    func box(_ r: CGRect) -> GameBox {
        GameBox(x0: max(0, Int(r.minX * Double(w))), y0: max(0, Int(r.minY * Double(h))), x1: min(w, Int(r.maxX * Double(w))), y1: min(h, Int(r.maxY * Double(h))))
    }

    /// The most frequent colours of a box, most frequent first, averaged over nearly equal ones.
    func modes(_ b: GameBox, top: Int = 1) -> [GameColor] {
        let step = max(1, Int((Double(b.w * b.h) / (top == 1 ? 2500 : 60000)).squareRoot()))
        var count: [Int: (n: Int, r: Int, g: Int, b: Int)] = [:]
        for y in stride(from: b.y0 + step / 2, to: b.y1, by: step) {
            for x in stride(from: b.x0 + step / 2, to: b.x1, by: step) {
                let c = at(x, y), key = (c.r >> 3) << 10 | (c.g >> 3) << 5 | c.b >> 3
                var e = count[key] ?? (0, 0, 0, 0)
                e.n += 1; e.r += c.r; e.g += c.g; e.b += c.b
                count[key] = e
            }
        }
        return count.values.sorted { $0.n > $1.n }.prefix(top).map { GameColor($0.r / $0.n, $0.g / $0.n, $0.b / $0.n) }
    }

    /// Connected areas (side by side or above each other) of the pixels that `on` accepts, looking at every `step`th pixel.
    @inline(__always)
    func blobs(_ box: GameBox, step: Int, _ on: (GameColor) -> Bool) -> [GameBox] {
        var found: [GameBox] = [], parent: [Int] = []
        func root(_ i: Int) -> Int { var i = i; while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }; return i }
        var before: [(a: Int, b: Int, id: Int)] = [], now: [(a: Int, b: Int, id: Int)] = []
        for y in stride(from: box.y0, to: box.y1, by: step) {
            now.removeAll(keepingCapacity: true)
            var x = box.x0, k = 0
            while x < box.x1 {
                guard on(at(x, y)) else { x += step; continue }
                let a = x
                repeat { x += step } while x < box.x1 && on(at(x, y))
                var id = -1
                while k < before.count, before[k].b <= a { k += 1 }
                var j = k
                while j < before.count, before[j].a < x {
                    let r = root(before[j].id)
                    if id < 0 { id = r } else if r != id {
                        let (keep, gone) = (min(id, r), max(id, r))
                        parent[gone] = keep
                        let g = found[gone]
                        found[keep].x0 = min(found[keep].x0, g.x0); found[keep].y0 = min(found[keep].y0, g.y0)
                        found[keep].x1 = max(found[keep].x1, g.x1); found[keep].y1 = max(found[keep].y1, g.y1); found[keep].n += g.n
                        id = keep
                    }
                    j += 1
                }
                if id < 0 { id = found.count; parent.append(id); found.append(GameBox(x0: a, y0: y, x1: x, y1: y + step)) }
                found[id].x0 = min(found[id].x0, a); found[id].x1 = max(found[id].x1, x); found[id].y1 = y + step
                found[id].n += (x - a) / step
                now.append((a, x, id))
            }
            swap(&before, &now)
        }
        return found.indices.filter { parent[$0] == $0 }.map {
            var b = found[$0]; b.x1 = min(b.x1, box.x1); b.y1 = min(b.y1, box.y1); return b
        }
    }

    /// Words by Apple's text recognition: slow (0.1 s, and the very first time on a Mac many seconds), so only for the rare things.
    /// After `seconds` it gives up with nothing.
    func words(_ b: GameBox, seconds: Double = 3) async -> [(text: String, box: CGRect)] {
        guard b.w > 4, b.h > 4, let part = image.cropping(to: CGRect(x: b.x0, y: b.y0, width: b.w, height: b.h)) else { return [] }
        final class Once: @unchecked Sendable {
            private let lock = NSLock(); private var done: CheckedContinuation<[(text: String, box: CGRect)], Never>?
            init(_ d: CheckedContinuation<[(text: String, box: CGRect)], Never>) { done = d }
            func end(_ r: [(text: String, box: CGRect)]) { lock.withLock { done?.resume(returning: r); done = nil } }
        }
        return await withCheckedContinuation { waiting in
            let once = Once(waiting)
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { once.end([]) }
            DispatchQueue.global(qos: .userInitiated).async {
                let r = VNRecognizeTextRequest()
                r.recognitionLevel = .accurate
                r.usesLanguageCorrection = false
                r.recognitionLanguages = ["en-US"]
                try? VNImageRequestHandler(cgImage: part).perform([r])
                once.end((r.results ?? []).compactMap { o in
                    o.topCandidates(1).first.map { ($0.string, CGRect(x: o.boundingBox.minX, y: 1 - o.boundingBox.maxY, width: o.boundingBox.width, height: o.boundingBox.height)) }
                })
            }
        }
    }

    /// The very first reading of a newly built Bubble takes many seconds (24 were measured), also after an update, so it happens once in the background, long before a game needs it.
    static func warmReading() {
        let built = Bundle.main.executableURL.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date }?.timeIntervalSince1970 ?? 0
        let mark = "\(ProcessInfo.processInfo.operatingSystemVersionString) \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") ?? "") \(Int(built))"
        guard UserDefaults.standard.string(forKey: "readingReady") != mark else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 10) {
            guard let c = CGContext(data: nil, width: 320, height: 60, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 320, height: 60))
            c.textPosition = CGPoint(x: 10, y: 20)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Bubble reads this", attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 28, nil)])), c)
            guard let image = c.makeImage() else { return }
            let r = VNRecognizeTextRequest()
            r.recognitionLevel = .accurate
            r.usesLanguageCorrection = false
            r.recognitionLanguages = ["en-US"]
            // As games read, and as buttons are read. On a line of its own, so nothing waits behind it.
            if (try? VNImageRequestHandler(cgImage: image).perform([r, ScreenWords.make()])) != nil { UserDefaults.standard.set(mark, forKey: "readingReady") }
        }
    }

    // MARK: Digits

    /// How much of each part of a glyph's box is ink: a small picture that is the same at every size.
    private static let gw = 10, gh = 14
    struct Shape { var ink: [Float]; var aspect: Float }
    static func shape(_ b: GameBox, _ ink: (Int, Int) -> Float) -> Shape {
        var v = [Float](repeating: 0, count: gw * gh)
        for j in 0..<gh {
            let ya = Double(b.y0) + Double(b.h * j) / Double(gh), yb = Double(b.y0) + Double(b.h * (j + 1)) / Double(gh)
            for i in 0..<gw {
                let xa = Double(b.x0) + Double(b.w * i) / Double(gw), xb = Double(b.x0) + Double(b.w * (i + 1)) / Double(gw)
                var sum: Float = 0, all: Float = 0
                for y in Int(ya)..<max(Int(ya) + 1, Int(yb.rounded(.up))) {
                    let wy = Float(min(Double(y + 1), yb) - max(Double(y), ya))
                    for x in Int(xa)..<max(Int(xa) + 1, Int(xb.rounded(.up))) {
                        let k = wy * Float(min(Double(x + 1), xb) - max(Double(x), xa))
                        sum += k * ink(x, y); all += k
                    }
                }
                v[j * gw + i] = all > 0 ? sum / all : 0
            }
        }
        return Shape(ink: v, aspect: Float(b.w) / Float(max(1, b.h)))
    }

    /// The ten digits as many typefaces draw them.
    private static let digits: [(digit: Int, shape: Shape)] = {
        let names = ["HelveticaNeue", "HelveticaNeue-Bold", "Helvetica", "Helvetica-Bold", "ArialMT", "Arial-BoldMT", "Verdana", "Verdana-Bold", "AvenirNext-Medium",
                     "AvenirNext-Bold", "TrebuchetMS", "TrebuchetMS-Bold", "Georgia-Bold", "GillSans-Bold", "Tahoma", "ArialRoundedMTBold"]
        let fonts = names.compactMap { NSFont(name: $0, size: 64) } + [NSFont.systemFont(ofSize: 64), .systemFont(ofSize: 64, weight: .bold), .systemFont(ofSize: 64, weight: .heavy)]
        let side = 96
        return fonts.flatMap { font in (0...9).compactMap { digit -> (digit: Int, shape: Shape)? in
            var px = [UInt8](repeating: 0, count: side * side)
            let ok = px.withUnsafeMutableBytes { raw -> Bool in
                guard let c = CGContext(data: raw.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
                c.textPosition = CGPoint(x: 20, y: 20)
                CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "\(digit)", attributes: [.font: font, .foregroundColor: NSColor.white])), c)
                return true
            }
            let on = px.indices.filter { px[$0] > 127 }
            guard ok, let y0 = on.map({ $0 / side }).min(), let y1 = on.map({ $0 / side }).max(), let x0 = on.map({ $0 % side }).min(), let x1 = on.map({ $0 % side }).max() else { return nil }
            return (digit, shape(GameBox(x0: x0, y0: y0, x1: x1 + 1, y1: y1 + 1)) { Float(px[$1 * side + $0]) / 255 })
        } }
    }()

    /// The digit a shape shows; nil when it fits none, or two about equally.
    private static func digit(_ s: Shape) -> Int? {
        var best = [Float](repeating: 9, count: 10)
        for (d, t) in digits {
            var sum: Float = 0
            for i in 0..<s.ink.count { let e = s.ink[i] - t.ink[i]; sum += e * e }
            best[d] = min(best[d], (sum / Float(s.ink.count)).squareRoot() + 0.35 * abs(log(s.aspect / t.aspect)))
        }
        let order = best.indices.sorted { best[$0] < best[$1] }
        return best[order[0]] < 0.30 && best[order[1]] - best[order[0]] > 0.025 ? order[0] : nil
    }

    /// The digits in a box, line by line, in any clear colour on `ground`; nil when something in there isn't a clear digit.
    func digits(_ b: GameBox, on ground: GameColor) -> [Int]? {
        guard let (glyphs, most) = glyphs(b, on: ground), !glyphs.isEmpty else { return nil }
        var out: [Int] = []
        for g in glyphs {
            guard let d = Self.digit(Self.shape(g) { Float(min(self.at($0, $1).off(ground), most)) / Float(most) }) else { return nil }
            out.append(d)
        }
        return out
    }

    /// Letters and digits as boxes in reading order. Flat bars and specks are left out.
    func glyphs(_ b: GameBox, on ground: GameColor) -> ([GameBox], Int)? {
        var most = 0
        let look = max(1, min(b.w, b.h) / 60)
        for y in stride(from: b.y0, to: b.y1, by: look) { for x in stride(from: b.x0, to: b.x1, by: look) { most = max(most, at(x, y).off(ground)) } }
        guard most > 50 else { return nil }
        let all = blobs(b, step: 1) { $0.off(ground) * 2 > most }
        guard let tall = all.filter({ $0.aspect < 1.6 }).map(\.h).max(), tall >= 7 else { return nil }
        let big = all.filter { $0.h * 2 > tall && $0.aspect < 1.6 }.sorted { $0.y0 < $1.y0 }
        var lines: [[GameBox]] = []
        for g in big { if let l = lines.last, g.y0 < l[0].midY { lines[lines.count - 1].append(g) } else { lines.append([g]) } }
        return (lines.flatMap { $0.sorted { $0.x0 < $1.x0 } }, most)
    }

    // MARK: Human Benchmark pages

    static let hbBlue = GameColor(0x2B, 0x87, 0xD1), hbRed = GameColor(0xCE, 0x26, 0x36), hbGreen = GameColor(0x4B, 0xDB, 0x6A), hbButton = GameColor(0xFF, 0xD1, 0x54)

    /// The big coloured part of a Human Benchmark page, where everything of the test happens.
    func hero(_ colors: [GameColor] = [hbBlue]) -> GameBox? {
        let cs = colors.map(web), step = max(2, w / 400)
        return blobs(all, step: step) { c in cs.contains { $0.off(c) < 24 } }
            .filter { $0.w * 5 > w * 2 && $0.h * 6 > h && $0.fill(step) > 0.35 }.max { $0.n < $1.n }
    }

    /// The yellow buttons of a Human Benchmark page.
    func buttons(_ zone: GameBox) -> [GameBox] {
        let c = web(Self.hbButton), step = max(1, w / 900)
        return blobs(zone, step: step) { $0.off(c) < 34 }.filter { $0.w > 30 && $0.aspect > 1.5 && $0.aspect < 7 && $0.fill(step) > 0.5 }
    }
}

/// Clicks a test's own Start, Continue and Next. "Save score" and everything else is never touched.
struct GameStarter {
    private var known: [(w: Int, h: Int)] = []
    /// True when a button was clicked.
    mutating func go(_ t: GameTable, _ s: GameSight, _ zone: GameBox) async throws -> Bool {
        let all = s.buttons(zone)
        for b in all {
            // A button of the same size as one read before has the same word.
            if !(all.count == 1 && known.contains { abs($0.w - b.w) <= 1 && abs($0.h - b.h) <= 1 }) {
                // The window's own text is quicker than reading the picture.
                let page = await t.body.text().lowercased()
                if page.contains("save score") || page.contains("try again") || page.contains("submit") { return false }
                if all.count > 1 || !["start", "continue", "next"].contains(where: page.contains) {
                    let word = await s.words(b.grown(4, in: s.all)).map(\.text).joined(separator: " ").lowercased()
                    guard ["start", "start test", "continue", "next"].contains(word.trimmingCharacters(in: .whitespaces)) else { continue }
                }
                known.append((b.w, b.h))
            }
            try await t.click(b, in: s)
            return true
        }
        return false
    }
}
