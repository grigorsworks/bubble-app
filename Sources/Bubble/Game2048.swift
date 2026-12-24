import CoreGraphics
import Foundation

// 2048: reads the board by the colours of the tiles and looks a few moves ahead.

extension GamePlayer {
    static func play2048(_ t: GameTable) async throws -> String {
        var eye = Eye2048()
        var (_, cells) = try await t.find("I can't find the 2048 board.") { s -> [Int]? in
            guard eye.find(s) else { return nil }
            // Twice the same, so nothing is still sliding.
            guard let a = await eye.read(s, learn: true) else { return nil }
            try await t.rest(40)
            return await eye.read(try await t.look(), learn: true) == a && a.contains { $0 > 0 } ? a : nil
        }
        let solver = Solver2048()
        var moves = 0, lost = 0
        let names = ["up", "down", "left", "right"]
        func best() -> Int { 1 << (cells.max() ?? 0) }
        while !t.over {
            guard let (dir, after) = solver.move(cells) else { return "Game over. The best tile is \(best())." }
            try await t.body.press(names[dir])
            var asked = ContinuousClock.now, presses = 1, odd: (cells: [Int], at: ContinuousClock.Instant)?
            let since = asked
            while true {
                let s = try await t.look()
                if let now = await eye.read(s, expecting: after) {
                    // Every tile where it must be, plus one new 2 or 4: the move is done.
                    let new = now.indices.filter { now[$0] != after[$0] }
                    if new.count == 1, after[new[0]] == 0, now[new[0]] <= 2 { cells = now; moves += 1; break }
                    if now == cells {
                        if .now - asked > .milliseconds(450) {
                            if presses == 4 { throw BrainError(moves == 0 ? "The board doesn't react to the arrow keys." : "The board stopped reacting. The best tile is \(best()).") }
                            try await t.body.press(names[dir]); presses += 1; asked = .now
                        }
                    } else if odd?.cells != now { odd = (now, .now) } else if .now - odd!.at > .milliseconds(500), now.contains(where: { $0 > 0 }) {
                        // Someone else moved, or a press counted twice: go on from what is there.
                        cells = now; break
                    }
                }
                if .now - since > .seconds(3), lost < 3, best() < 2048 {
                    // The page scrolled, a message came and went, or a colour was new: find the board again and go on from what is there.
                    lost += 1
                    var fresh = Eye2048()
                    if fresh.find(s), let now = await fresh.read(s, learn: true), now.contains(where: { $0 > 0 }) {
                        try await t.rest(150)
                        if await fresh.read(try await t.look(), learn: true) == now { eye = fresh; cells = now; break }
                    }
                }
                if .now - since > .seconds(6) {
                    return best() >= 2048 || after.contains { $0 >= 11 } ? "Reached 2048! A message now covers the board." : "Stopped after \(moves) moves: I can't read the board any more. The best tile is \(best())."
                }
                if t.over { break }
            }
        }
        return "Time was up after \(moves) moves. The best tile is \(best())."
    }
}

/// Where the board is and which colour means which tile. Tiles are powers of two: 0 empty, 1 for 2, 2 for 4, ...
struct Eye2048 {
    private var box = GameBox(x0: 0, y0: 0, x1: 0, y1: 0), pitch = 0.0
    private var known: [(color: GameColor, value: Int)] = []
    /// A colour seen once that isn't known yet: read only when it is there again, so not in the middle of a movement.
    private var waiting: [GameColor?] = Array(repeating: nil, count: 16)

    /// The board is a square in one colour that shows between 4 by 4 cells of other colours.
    mutating func find(_ s: GameSight) -> Bool {
        let step = max(1, s.w / 700)
        for c in s.modes(s.all, top: 16) {
            for b in s.blobs(s.all, step: step, { $0.off(c) < 14 }) where b.w > 110 && abs(b.w - b.h) * 100 < b.w * 6 && b.fill(step) > 0.08 && b.fill(step) < 0.6 {
                let w = Double(b.w)
                // The outer gap, measured at the middle of each row of cells.
                let gaps = (0..<4).map { k -> Double in
                    let y = b.y0 + Int(w * (0.135 + 0.243 * Double(k)))
                    var x = b.x0 + 1
                    while x < b.x1, s.at(x, y).off(c) < 14 { x += 1 }
                    return Double(x - b.x0)
                }.sorted()
                let gap = gaps[1], p = (w - gap) / 4
                guard gap > w * 0.008, gap < w * 0.06 else { continue }
                var lines = 0, holes = 0
                for k in 1...3 { for m in 0..<4 {
                    let on = Int(gap / 2 + p * Double(k)), mid = Int(gap / 2 + p * (Double(m) + 0.5))
                    if s.at(b.x0 + on, b.y0 + mid).off(c) < 18 { lines += 1 }
                    if s.at(b.x0 + mid, b.y0 + on).off(c) < 18 { lines += 1 }
                } }
                for i in 0..<16 {
                    let x = b.x0 + Int(gap / 2 + p * (Double(i % 4) + 0.5)), y = b.y0 + Int(gap / 2 + p * (Double(i / 4) + 0.2))
                    if s.at(x, y).off(c) >= 14 { holes += 1 }
                }
                guard lines >= 20, holes >= 15 else { continue }
                box = b; pitch = p
                return true
            }
        }
        return false
    }

    private func middle(_ i: Int) -> (x: Double, y: Double) {
        let gap = Double(box.w) - 4 * pitch
        return (Double(box.x0) + gap / 2 + pitch * (Double(i % 4) + 0.5), Double(box.y0) + gap / 2 + pitch * (Double(i / 4) + 0.5))
    }

    /// The colour of a cell above its number; nil while something moves through it.
    /// Tiles may be shaded from top to bottom (play2048.co, strongly from 32 up), so only points at the same height are compared.
    private func color(_ s: GameSight, _ i: Int) -> GameColor? {
        let m = middle(i), d = pitch * 0.3
        func row(_ dy: Double) -> GameColor? {
            let c = [-d, 0, d].map { s.at(Int(m.x + $0), Int(m.y + dy)) }
            guard c[0].off(c[1]) < 8, c[1].off(c[2]) < 8, c[0].off(c[2]) < 8 else { return nil }
            return GameColor((c[0].r + c[1].r + c[2].r) / 3, (c[0].g + c[1].g + c[2].g) / 3, (c[0].b + c[1].b + c[2].b) / 3)
        }
        // The lower row only shows that the whole cell is one tile. It may be darker, never something else entirely.
        guard let top = row(-d), let low = row(d), top.off(low) < 60 else { return nil }
        return top
    }

    /// The board, or nil when a cell can't be told (yet).
    mutating func read(_ s: GameSight, expecting: [Int]? = nil, learn: Bool = false) async -> [Int]? {
        var out = [Int](repeating: 0, count: 16)
        for i in 0..<16 {
            if expecting?[i] == 0, let v = growing(s, i) { out[i] = v; continue }
            guard let c = color(s, i) else { return nil }
            let near = known.filter { $0.color.off(c) <= 7 }
            if let e = expecting?[i], near.contains(where: { $0.value == e }) { out[i] = e; continue }
            // Nearest colour; colours shared by several tiles (some boards paint everything above 2048 alike) are read again.
            let least = near.map { $0.color.off(c) }.min() ?? 0
            let same = Set(near.filter { $0.color.off(c) <= least + 1 }.map(\.value))
            if same.count == 1 { out[i] = same.first!; continue }
            guard learn || waiting[i].map({ $0.off(c) <= 2 }) == true else { waiting[i] = c; return nil }
            waiting[i] = nil
            guard let v = await number(s, i, on: c, expected: expecting?[i]) else { return nil }
            known.append((c, v))
            out[i] = v
        }
        return out
    }

    /// A new tile grows from the middle of its cell. Its colour shows long before it is complete, which saves a tenth of a second a move.
    private func growing(_ s: GameSight, _ i: Int) -> Int? {
        guard let two = known.first(where: { $0.value == 1 })?.color, let four = known.first(where: { $0.value == 2 })?.color, two.off(four) > 10 else { return nil }
        let m = middle(i)
        var n = (0, 0)
        for y in -4...4 { for x in -4...4 {
            let c = s.at(Int(m.x + pitch * 0.05 * Double(x)), Int(m.y + pitch * 0.05 * Double(y)))
            if c.off(two) <= 5 { n.0 += 1 } else if c.off(four) <= 5 { n.1 += 1 }
        } }
        return max(n.0, n.1) >= 16 && min(n.0, n.1) * 6 < max(n.0, n.1) ? (n.0 > n.1 ? 1 : 2) : nil
    }

    /// Reads the number on a tile. 0 when there is none.
    private func number(_ s: GameSight, _ i: Int, on c: GameColor, expected: Int?) async -> Int? {
        let m = middle(i), r = pitch * 0.4
        let b = GameBox(x0: Int(m.x - r), y0: Int(m.y - r * 0.75), x1: Int(m.x + r), y1: Int(m.y + r * 0.75))
        func power(_ n: Int) -> Int? { n >= 2 && n <= 131072 && n & (n - 1) == 0 ? n.trailingZeroBitCount : nil }
        guard s.glyphs(b, on: c) != nil else { return expected ?? 0 }
        if let v = s.digits(b, on: c).flatMap({ power($0.reduce(0) { $0 * 10 + $1 }) }), expected == nil || expected == v || expected == 0 && v <= 2 { return v }
        if let v = await s.words(b.grown(b.h / 6, in: s.all)).compactMap({ Int($0.text.filter(\.isNumber)).flatMap(power) }).first { return v }
        return expected.flatMap { $0 > 0 ? $0 : nil }
    }
}

/// Looks ahead over the player's moves and the random new tiles. The board is 16 nibbles; each row's results are worked out once.
final class Solver2048 {
    private static let left: UnsafeMutablePointer<UInt16> = .allocate(capacity: 65536)
    private static let right: UnsafeMutablePointer<UInt16> = .allocate(capacity: 65536)
    private static let worth: UnsafeMutablePointer<Float> = .allocate(capacity: 65536)
    /// Worth of a row: many empty cells, chances to merge, and big tiles in order towards one side.
    private static let ready: Void = {
        for row in 0..<65536 {
            let t = (0..<4).map { row >> (4 * $0) & 15 }
            var sum = 0.0, empty = 0.0, merges = 0.0, run = 0.0, last = 0
            for v in t {
                sum += pow(Double(v), 3.5)
                if v == 0 { empty += 1 } else {
                    if last == v { run += 1 } else if run > 0 { merges += 1 + run; run = 0 }
                    last = v
                }
            }
            if run > 0 { merges += 1 + run }
            var up = 0.0, down = 0.0
            for i in 1..<4 {
                let a = pow(Double(t[i - 1]), 4), b = pow(Double(t[i]), 4)
                if a > b { up += a - b } else { down += b - a }
            }
            worth[row] = Float(200_000 + 270 * empty + 700 * merges - 47 * min(up, down) - 11 * sum)
            let line = slide(t)
            left[row] = UInt16(line.enumerated().reduce(0) { $0 | $1.element << (4 * $1.offset) })
            let back = slide(t.reversed())
            right[row] = UInt16(back.enumerated().reduce(0) { $0 | $1.element << (4 * (3 - $1.offset)) })
        }
    }()
    private static func slide(_ t: [Int]) -> [Int] {
        var out: [Int] = [], free = true
        for v in t where v > 0 {
            if free, let l = out.last, l == v, v < 15 { out[out.count - 1] = v + 1; free = false } else { out.append(v); free = true }
        }
        return out + Array(repeating: 0, count: 4 - out.count)
    }

    private static let slots = 1 << 16
    private let keys = UnsafeMutablePointer<UInt64>.allocate(capacity: slots), vals = UnsafeMutablePointer<Float>.allocate(capacity: slots), deep = UnsafeMutablePointer<Int32>.allocate(capacity: slots)
    private var nodes = 0, stop = false, end = ContinuousClock.now
    init() { _ = Self.ready }
    deinit { keys.deallocate(); vals.deallocate(); deep.deallocate() }

    @inline(__always) private func turned(_ x: UInt64) -> UInt64 {
        let a1 = x & 0xF0F0_0F0F_F0F0_0F0F, a2 = x & 0x0000_F0F0_0000_F0F0, a3 = x & 0x0F0F_0000_0F0F_0000
        let a = a1 | a2 << 12 | a3 >> 12
        return a & 0xFF00_FF00_00FF_00FF | (a & 0x00FF_00FF_0000_0000) >> 24 | (a & 0x0000_0000_FF00_FF00) << 24
    }
    @inline(__always) private func rows(_ b: UInt64, _ t: UnsafeMutablePointer<UInt16>) -> UInt64 {
        UInt64(t[Int(b & 0xFFFF)]) | UInt64(t[Int(b >> 16 & 0xFFFF)]) << 16 | UInt64(t[Int(b >> 32 & 0xFFFF)]) << 32 | UInt64(t[Int(b >> 48)]) << 48
    }
    /// 0 up, 1 down, 2 left, 3 right
    @inline(__always) private func moved(_ b: UInt64, _ turn: UInt64, _ dir: Int) -> UInt64 {
        switch dir {
        case 0: turned(rows(turn, Self.left))
        case 1: turned(rows(turn, Self.right))
        case 2: rows(b, Self.left)
        default: rows(b, Self.right)
        }
    }
    @inline(__always) private func value(_ b: UInt64) -> Float {
        let w = Self.worth
        return w[Int(b & 0xFFFF)] + w[Int(b >> 16 & 0xFFFF)] + w[Int(b >> 32 & 0xFFFF)] + w[Int(b >> 48)]
    }

    private func mine(_ b: UInt64, _ depth: Int, _ chance: Float) -> Float {
        let turn = turned(b)
        var best: Float = 0
        for d in 0..<4 { let n = moved(b, turn, d); if n != b { best = max(best, chanceOf(n, depth - 1, chance)) } }
        return best
    }
    private func chanceOf(_ b: UInt64, _ depth: Int, _ chance: Float) -> Float {
        nodes += 1
        if nodes & 1023 == 0, .now > end { stop = true }
        if stop { return 0 }
        if depth <= 0 || chance < 0.0008 { return value(b) + value(turned(b)) }
        let slot = Int(truncatingIfNeeded: (b &* 0x9E37_79B9_7F4A_7C15) >> 48)
        if keys[slot] == b, deep[slot] >= Int32(depth) { return vals[slot] }
        var free = 0, x = b
        for _ in 0..<16 { if x & 15 == 0 { free += 1 }; x >>= 4 }
        guard free > 0 else { return 0 }
        let part = chance / Float(free)
        var sum: Float = 0, tile: UInt64 = 1
        x = b
        for _ in 0..<16 {
            if x & 15 == 0 { sum += 0.9 * mine(b | tile, depth, part * 0.9) + 0.1 * mine(b | tile << 1, depth, part * 0.1) }
            x >>= 4; tile <<= 4
        }
        let v = sum / Float(free)
        if !stop { keys[slot] = b; vals[slot] = v; deep[slot] = Int32(depth) }
        return v
    }

    /// The best move and the board right after it, before the new tile. nil when no move is left.
    func move(_ cells: [Int], within ms: Int = 4) -> (dir: Int, after: [Int])? {
        let b = cells.enumerated().reduce(UInt64(0)) { $0 | UInt64(min($1.element, 15)) << (4 * UInt64($1.offset)) }
        let turn = turned(b), open = (0..<4).filter { moved(b, turn, $0) != b }
        guard var pick = open.first else { return nil }
        for i in 0..<Self.slots { keys[i] = 0; deep[i] = -1 }
        end = .now + .milliseconds(ms); stop = false; nodes = 0
        // Deeper and deeper until the time is used; an unfinished round doesn't count.
        for depth in 1...8 where open.count > 1 {
            var best: (Float, Int) = (-1, pick)
            for d in open { let v = chanceOf(moved(b, turn, d), depth, 1); if v > best.0 { best = (v, d) } }
            if stop { break }
            pick = best.1
        }
        let n = moved(b, turn, pick)
        return (pick, (0..<16).map { Int(n >> (4 * UInt64($0)) & 15) })
    }
}
