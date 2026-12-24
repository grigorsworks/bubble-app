import CoreGraphics
import Foundation

// Minesweeper: reads the cells by their colours, opens everything that is certainly safe, and guesses only when it must.

extension GamePlayer {
    static func minesweeper(_ t: GameTable) async throws -> String {
        var (s, eye) = try await t.find("I can't find the Minesweeper board.") { EyeMines($0) }
        var cells = eye.read(s), moves = 0
        if cells.contains(EyeMines.mine) { throw BrainError("This game is already over.") }
        let mines = eye.mines, w = eye.cols, h = eye.rows
        func result(_ risk: Double) -> String { "Lost: a mine on move \(moves)" + (risk > 0.005 ? ", on a guess with \(Int((risk * 100).rounded()))% risk." : ".") }

        while !t.over {
            var picks: [Int], risk = 0.0
            if cells.allSatisfy({ $0 < 0 }) {
                picks = [h / 2 * w + w / 2]
            } else {
                switch SolverMines(cells: cells, w: w, h: h, mines: mines).next() {
                case .won: return "Won Minesweeper in \(moves) moves."
                case .safe(let p): picks = p
                case .guess(let p, let r): picks = [p]; risk = r
                case .impossible:
                    // Read during an animation: look again for a moment.
                    let limit = ContinuousClock.now + .seconds(2)
                    var fresh = cells
                    while .now < limit, fresh == cells { fresh = eye.read(try await t.look()) }
                    if fresh == cells { throw BrainError("I can't read the board: the numbers don't fit together.") }
                    cells = fresh
                    if cells.contains(EyeMines.mine) { return result(risk) }
                    continue
                }
            }
            // Near ones first: a short way for the mouse.
            var from = picks[0], order: [Int] = []
            var rest = Set(picks)
            while let p = rest.min(by: { dist($0, from, w) < dist($1, from, w) }) { rest.remove(p); order.append(p); from = p }
            for p in order {
                let c = eye.middle(p)
                if cells[p] == EyeMines.flag { try await t.click(c.x, c.y, in: s, right: true) }   // a flag of the player blocks the click
                try await t.click(c.x, c.y, in: s)
                moves += 1
            }
            // Wait until all of them are open and two pictures agree (openings are often animated).
            var before: [Int] = [], asked = ContinuousClock.now, mineSince: ContinuousClock.Instant?, again = false
            let hidden = cells.count { $0 < 0 }
            while true {
                s = try await t.look()
                let now = eye.read(s)
                let closed = order.filter { now[$0] < 0 }
                if now.contains(EyeMines.mine) {
                    // Pieces flying away can look odd for a moment. A mine stays.
                    if mineSince == nil { mineSince = .now }
                    if .now - mineSince! > .milliseconds(700) {
                        // The last safe cell also ends the game, with pictures all over the board.
                        if mines != nil, hidden - order.count == mines { return "Won Minesweeper in \(moves) moves." }
                        return result(risk)
                    }
                } else {
                    mineSince = nil
                    if closed.isEmpty, now == before { cells = now; break }
                }
                before = now
                if .now - asked > .milliseconds(1500), mineSince == nil {
                    if again { throw BrainError("The board doesn't react to clicks.") }
                    again = true; asked = .now
                    for p in closed { let c = eye.middle(p); try await t.click(c.x, c.y, in: s) }
                }
                if t.over { break }
            }
        }
        return "Time was up after \(moves) moves."
    }
    private static func dist(_ a: Int, _ b: Int, _ w: Int) -> Int { abs(a % w - b % w) + abs(a / w - b / w) }
}

/// Where the cells are and what is in them: 0...8 open, -1 closed, -2 flag, 9 mine.
struct EyeMines {
    static let closed = -1, flag = -2, mine = 9
    private enum Look { case google, classic }
    private let look: Look
    private var x0 = 0.0, y0 = 0.0, pitch = 0.0
    private(set) var cols = 0, rows = 0
    private let digits: [GameColor]

    /// The number of mines of the usual sizes; nil for others.
    var mines: Int? {
        switch (look, cols, rows) {
        case (.google, 10, 8): 10
        case (.google, 18, 14): 40
        case (.google, 24, 20): 99
        case (.classic, 9, 9), (.classic, 8, 8): 10
        case (.classic, 16, 16): 40
        case (.classic, 30, 16): 99
        default: nil
        }
    }

    func middle(_ i: Int) -> (x: Int, y: Int) { (Int(x0 + (Double(i % cols) + 0.5) * pitch), Int(y0 + (Double(i / cols) + 0.5) * pitch)) }

    private static func grass(_ c: GameColor) -> Bool { c.g > 170 && c.g >= c.r + 12 && c.g > c.b + 60 }
    private static func sand(_ c: GameColor) -> Bool { c.r > 195 && c.r > c.g + 8 && c.g > c.b + 14 && c.r - c.b > 38 && c.r - c.b < 100 && c.b > 120 }

    init?(_ s: GameSight) {
        let step = max(2, s.w / 500)
        if let b = s.blobs(s.all, step: step, { Self.grass($0) || Self.sand($0) }).filter({ $0.w > 120 && $0.h > 100 && $0.fill(step) > 0.75 }).max(by: { $0.n < $1.n }) {
            look = .google
            digits = [(0x19, 0x76, 0xD2), (0x38, 0x8E, 0x3C), (0xD3, 0x2F, 0x2F), (0x7B, 0x1F, 0xA2), (0xFF, 0x8F, 0x00), (0x00, 0x97, 0xA7), (0x42, 0x42, 0x42), (0x9E, 0x9E, 0x9E)].map { s.web(GameColor($0.0, $0.1, $0.2)) }
            // The blob was measured in steps: find its exact edges.
            func on(_ x: Int, _ y: Int) -> Bool { x >= 0 && y >= 0 && x < s.w && y < s.h && (Self.grass(s.at(x, y)) || Self.sand(s.at(x, y))) }
            func edge(_ from: Int, _ d: Int, _ hit: (Int) -> Bool) -> Int { var v = from; while hit(v + d), abs(v - from) < 3 * step { v += d }; while !hit(v), abs(v - from) < 3 * step { v -= d }; return v }
            let ys = (1...15).map { b.y0 + b.h * $0 / 16 }, xs = (1...15).map { b.x0 + b.w * $0 / 16 }
            let l = edge(b.x0, -1) { x in ys.filter { on(x, $0) }.count > 7 }, r = edge(b.x1 - 1, 1) { x in ys.filter { on(x, $0) }.count > 7 } + 1
            let u = edge(b.y0, -1) { y in xs.filter { on($0, y) }.count > 7 }, d = edge(b.y1 - 1, 1) { y in xs.filter { on($0, y) }.count > 7 } + 1
            // The checkered ground changes its tone a little at every border between two cells.
            func faint(_ a: GameColor, _ b: GameColor) -> Bool { let o = a.off(b); return o >= 5 && o <= 22 && (Self.grass(a) && Self.grass(b) || Self.sand(a) && Self.sand(b)) }
            var px = [Int](repeating: 0, count: r - l + 8), py = [Int](repeating: 0, count: d - u + 8)
            for k in 1..<80 {
                let y = u + (d - u) * k / 80, x = l + (r - l) * k / 80
                for i in 3..<max(4, r - l - 3) where faint(s.at(l + i - 2, y), s.at(l + i + 1, y)) { px[i] += 1 }
                for i in 3..<max(4, d - u - 3) where faint(s.at(x, u + i - 2), s.at(x, u + i + 1)) { py[i] += 1 }
            }
            func cells(_ p: [Int], _ size: Int) -> Int? {
                let score = (5...60).map { n -> (n: Int, v: Double) in
                    let c = Double(size) / Double(n)
                    guard c >= 9 else { return (n, 0) }
                    return (n, (1..<n).map { k in let x = Int((Double(k) * c).rounded()); return Double(p[max(0, x - 1)...min(p.count - 1, x + 2)].max()!) }.reduce(0, +) / Double(n - 1))
                }
                let top = score.map(\.v).max() ?? 0
                // Half as many cells fits as well as the right number, so the largest good one counts.
                return top > 8 ? score.last { $0.v > top * 0.75 }?.n : nil
            }
            guard let nx = cells(px, r - l), let ny = cells(py, d - u) else { return nil }
            let pw = Double(r - l) / Double(nx), ph = Double(d - u) / Double(ny)
            guard abs(pw - ph) < pw * 0.08 else { return nil }
            (cols, rows, pitch, x0, y0) = (nx, ny, (pw + ph) / 2, Double(l), Double(u))
            return
        }

        // The Windows look: grey cells with a white edge at the left and top and a dark one at the right and bottom.
        look = .classic
        digits = [(0, 0, 255), (0, 128, 0), (255, 0, 0), (0, 0, 128), (128, 0, 0), (0, 128, 128), (0, 0, 0), (128, 128, 128)].map { s.web(GameColor($0.0, $0.1, $0.2)) }
        func grey(_ c: GameColor) -> Bool { c.r > 178 && c.r < 210 && c.off(GameColor(c.g, c.g, c.g)) < 8 }
        func dim(_ c: GameColor) -> Bool { c.light > 90 && c.light < 160 && c.off(GameColor(c.g, c.g, c.g)) < 10 }
        /// A cell starts at `i`: dark then white (closed), or a thin dark line between grey and grey (open).
        func starts(_ i: Int, _ c: (Int) -> GameColor) -> Bool {
            let here = c(i), a = c(i - 1)
            if here.light > 238 { return a.light <= 238 && (dim(a) || dim(c(i - 2))) }
            guard dim(here), !dim(a), grey(a) || grey(c(i - 2)) else { return false }
            var k = i + 1
            while k < i + 4, dim(c(k)) { k += 1 }
            return grey(c(k)) || grey(c(k + 1)) && c(k).light < 212
        }
        var px = [Int](repeating: 0, count: s.w), py = [Int](repeating: 0, count: s.h)
        for y in stride(from: 1, to: s.h, by: 3) { for x in 4..<s.w - 6 where starts(x, { s.at($0, y) }) { px[x] += 1 } }
        for x in stride(from: 1, to: s.w, by: 3) { for y in 4..<s.h - 6 where starts(y, { s.at(x, $0) }) { py[y] += 1 } }
        /// The longest row of equally spaced strong lines.
        func chain(_ p: [Int], _ want: Double?) -> (first: Double, pitch: Double, n: Int)? {
            let top = p.max() ?? 0
            guard top >= 12 else { return nil }
            var peaks: [Int] = []
            for i in 1..<p.count - 1 where p[i] * 4 >= top && p[i] >= p[i - 1] && p[i] > p[i + 1] { if let l = peaks.last, i - l < 4 { if p[i] > p[l] { peaks[peaks.count - 1] = i } } else { peaks.append(i) } }
            var best: (sum: Int, first: Int, last: Int, n: Int)?
            for i in peaks.indices { for j in i + 1..<min(peaks.count, i + 6) where j < peaks.count {
                let d = Double(peaks[j] - peaks[i])
                guard d >= 9, want.map({ abs($0 - d) < 1.6 }) ?? true else { continue }
                var at = peaks[i], sum = p[at], n = 1
                while let next = peaks.first(where: { abs(Double($0) - (n > 1 ? Double(peaks[i]) + Double(at - peaks[i]) * Double(n) / Double(n - 1) : Double(at) + d)) <= 1.6 }) { at = next; sum += p[at]; n += 1 }
                if n >= 5, sum > best?.sum ?? 0 { best = (sum, peaks[i], at, n) }
            } }
            return best.map { (Double($0.first), Double($0.last - $0.first) / Double($0.n - 1), $0.n) }
        }
        guard let a = chain(px, nil), let b = chain(py, a.pitch) else { return nil }
        (cols, rows, x0, y0, pitch) = (a.n, b.n, a.first, b.first, (a.pitch + b.pitch) / 2)
        // The frame at the right and below also looks like the start of a cell. A real one has grey in its middle and an end.
        func real(_ i: Int, _ j: Int) -> Bool {
            let y = y0 + (Double(j) + 0.5) * pitch, x = x0 + Double(i) * pitch
            let open = dim(s.at(Int(x), Int(y))) || dim(s.at(Int(x) + 1, Int(y)))
            let end = (1...max(2, Int(pitch * 0.12))).contains { dim(s.at(Int(x + pitch) - $0, Int(y))) }
            let raised = s.at(Int(x) + 1, Int(y)).light > 235 && end
            let inside = grey(s.at(Int(x + pitch * 0.2), Int(y + pitch * 0.32)))
            return (open || raised) && inside
        }
        while cols > 5, (0..<rows).filter({ real(cols - 1, $0) }).count * 2 < rows { cols -= 1 }
        while rows > 5, (0..<cols).filter({ real($0, rows - 1) }).count * 2 < cols { rows -= 1 }
        guard (0..<rows * cols).filter({ real($0 % cols, $0 / cols) }).count * 4 > rows * cols * 3 else { return nil }
    }

    func read(_ s: GameSight) -> [Int] { (0..<cols * rows).map { cell(s, $0) } }

    private func cell(_ s: GameSight, _ i: Int) -> Int {
        let cx = x0 + Double(i % cols) * pitch, cy = y0 + Double(i / cols) * pitch
        let n = 14
        // A raster over the middle of the cell, away from its borders.
        var c: [GameColor] = []
        c.reserveCapacity(n * n)
        for b in 0..<n { for a in 0..<n { c.append(s.at(Int(cx + pitch * (0.18 + 0.66 * Double(a) / Double(n - 1))), Int(cy + pitch * (0.18 + 0.66 * Double(b) / Double(n - 1))))) } }
        func red(_ c: GameColor) -> Bool { c.r > 170 && c.g < 90 && c.b < 90 }
        let reds = c.count(where: red)

        let isGround: (GameColor) -> Bool
        if look == .google {
            let green = c.count(where: Self.grass), open = c.count(where: Self.sand)
            if green * 2 > c.count || green > open && reds > 8 { return reds > 8 ? Self.flag : Self.closed }
            if open * 10 < c.count * 4 { return Self.mine }
            isGround = Self.sand
        } else {
            let edge = [0.3, 0.5, 0.7].filter { k in (0...max(1, Int(pitch * 0.08))).contains { s.at(Int(cx.rounded()) + $0, Int(cy + pitch * k)).light > 235 } }.count
            if edge >= 2 { return reds > 6 ? Self.flag : Self.closed }
            isGround = { $0.r > 175 && $0.r < 212 && $0.off(GameColor($0.g, $0.g, $0.g)) < 10 }
            // A mine: black over much of the cell, or a red ground.
            if c.count(where: isGround) * 10 < c.count * 3 || c.count(where: { $0.light < 40 && $0.off(GameColor($0.g, $0.g, $0.g)) < 12 }) * 100 > c.count * 36 { return Self.mine }
        }
        let g = c.filter(isGround), ground = GameColor(g.map(\.r).reduce(0, +) / g.count, g.map(\.g).reduce(0, +) / g.count, g.map(\.b).reduce(0, +) / g.count)
        let far = c.map { $0.off(ground) }, most = far.max()!
        guard most > 34 else { return 0 }
        // The strongest pixels are the ink itself; the others are its soft edges.
        let ink = c.indices.filter { far[$0] * 100 > most * 80 }.map { c[$0] }
        let mean = GameColor(ink.map(\.r).reduce(0, +) / ink.count, ink.map(\.g).reduce(0, +) / ink.count, ink.map(\.b).reduce(0, +) / ink.count)
        func away(_ a: GameColor) -> Int { let r = a.r - mean.r, g = a.g - mean.g, b = a.b - mean.b; return r * r + g * g + b * b }
        return digits.indices.min { away(digits[$0]) < away(digits[$1]) }! + 1
    }
}

struct SolverMines {
    enum Next { case safe([Int]), guess(Int, Double), won, impossible }
    let cells: [Int], w: Int, h: Int, mines: Int?

    private func around(_ i: Int) -> [Int] {
        var out: [Int] = []
        for y in max(0, i / w - 1)...min(h - 1, i / w + 1) { for x in max(0, i % w - 1)...min(w - 1, i % w + 1) where y * w + x != i { out.append(y * w + x) } }
        return out
    }

    func next() -> Next {
        let closed = cells.indices.filter { cells[$0] < 0 }
        if closed.isEmpty || closed.count == mines { return .won }

        // What the open numbers say: "among these cells are n mines".
        var facts: [Set<Int>: Int] = [:], work: [(Set<Int>, Int)] = []
        func learn(_ s: Set<Int>, _ n: Int) -> Bool {
            if n < 0 || n > s.count { return false }
            if s.isEmpty { return true }
            if let old = facts[s] { return old == n }
            facts[s] = n; work.append((s, n))
            return true
        }
        for i in cells.indices where cells[i] >= 0 && cells[i] <= 8 {
            guard learn(Set(around(i).filter { cells[$0] < 0 }), cells[i]) else { return .impossible }
        }
        let given = facts
        // Sure things: a fact inside another one splits it. Repeated until nothing new comes out.
        var safe: Set<Int> = [], bombs: Set<Int> = [], at: [Int: [Set<Int>]] = [:], rounds = 0
        while let (s, n) = work.popLast(), rounds < 20000 {
            rounds += 1
            if n == 0 { safe.formUnion(s) } else if n == s.count { bombs.formUnion(s) }
            var near: Set<Set<Int>> = []
            for c in s { for o in at[c] ?? [] { near.insert(o) } }
            for o in near {
                let m = facts[o]!
                if s.isSubset(of: o) { guard learn(o.subtracting(s), m - n) else { return .impossible } }
                else if o.isSubset(of: s) { guard learn(s.subtracting(o), n - m) else { return .impossible } }
            }
            for c in s { at[c, default: []].append(s) }
        }
        if !safe.isDisjoint(with: bombs) { return .impossible }
        if !safe.isEmpty { return .safe(safe.sorted()) }
        if bombs.count == closed.count { return .won }
        return count(given, closed: closed)
    }

    /// Counts all ways to place the mines that fit the numbers; from that the exact risk of every closed cell.
    private func count(_ facts: [Set<Int>: Int], closed: [Int]) -> Next {
        // Cells with the same neighbours among the numbers are alike: treat them as one group.
        let list = facts.map { (cells: $0.key, n: $0.value) }
        var by: [Int: [Int]] = [:]
        for (f, fact) in list.enumerated() { for c in fact.cells { by[c, default: []].append(f) } }
        var groups: [[Int]: [Int]] = [:]
        for (c, f) in by { groups[f, default: []].append(c) }
        let g = groups.map { (facts: $0.key, cells: $0.value.sorted()) }

        // Parts of the board that don't touch each other are counted one by one.
        var seen = Set<Int>(), parts: [[Int]] = []
        for start in g.indices where !seen.contains(start) {
            var part = [start], k = 0
            seen.insert(start)
            while k < part.count {
                for o in g.indices where !seen.contains(o) && !Set(g[o].facts).isDisjoint(with: g[part[k]].facts) { seen.insert(o); part.append(o) }
                k += 1
            }
            parts.append(part)
        }
        func choose(_ n: Int, _ k: Int) -> Double { k < 0 || k > n ? 0 : (0..<min(k, n - k)).reduce(1.0) { $0 * Double(n - $1) / Double($1 + 1) } }

        struct Count { var ways: [Double]; var mines: [[Double]] }   // by number of mines; mines[group] sums the mines of that group
        var counts: [Count] = [], steps = 0
        for part in parts {
            let size = part.reduce(0) { $0 + g[$1].cells.count }
            var c = Count(ways: Array(repeating: 0, count: size + 1), mines: Array(repeating: Array(repeating: 0, count: size + 1), count: part.count))
            var need = list.map(\.n), room = list.map { $0.cells.count }, set = [Int](repeating: 0, count: part.count)
            func go(_ k: Int, _ used: Int, _ ways: Double) {
                steps += 1
                if steps > 600_000 { return }
                if k == part.count {
                    c.ways[used] += ways
                    for j in part.indices { c.mines[j][used] += ways * Double(set[j]) }
                    return
                }
                let q = g[part[k]], n = q.cells.count
                for f in q.facts { room[f] -= n }
                for v in 0...n {
                    var fits = true
                    for f in q.facts { need[f] -= v; if need[f] < 0 || need[f] > room[f] { fits = false } }
                    if fits { set[k] = v; go(k + 1, used + v, ways * choose(n, v)) }
                    for f in q.facts { need[f] += v }
                }
                for f in q.facts { room[f] += n }
            }
            go(0, 0, 1)
            if c.ways.allSatisfy({ $0 == 0 }) { return .impossible }
            counts.append(c)
        }

        // Put the parts together with the cells no number touches.
        let outside = closed.filter { by[$0] == nil }
        func rest(_ used: Int) -> Double { mines.map { choose(outside.count, $0 - used) } ?? pow(0.2, Double(used)) }
        func join(_ a: [Double], _ b: [Double]) -> [Double] {
            var out = [Double](repeating: 0, count: a.count + b.count - 1)
            for i in a.indices where a[i] > 0 { for j in b.indices { out[i + j] += a[i] * b[j] } }
            return out
        }
        let whole = counts.reduce([1.0]) { join($0, $1.ways) }
        let total = whole.indices.reduce(0.0) { $0 + whole[$1] * rest($1) }
        guard total > 0 else { return .impossible }
        var risk: [(cell: Int, r: Double)] = []
        for (p, part) in parts.enumerated() {
            let others = counts.indices.filter { $0 != p }.reduce([1.0]) { join($0, counts[$1].ways) }
            let after = counts[p].ways.indices.map { a in others.indices.reduce(0.0) { $0 + others[$1] * rest(a + $1) } }
            for (j, group) in part.enumerated() {
                let r = after.indices.reduce(0.0) { $0 + counts[p].mines[j][$1] * after[$1] } / total / Double(g[group].cells.count)
                risk += g[group].cells.map { ($0, r) }
            }
        }
        if !outside.isEmpty {
            let r = mines.map { m in whole.indices.reduce(0.0) { $0 + whole[$1] * rest($1) * Double(m - $1) } / total / Double(outside.count) } ?? 0.17
            // Of cells that are alike, a corner opens a larger area most often.
            func sides(_ c: Int) -> Int { around(c).count }
            if let c = outside.min(by: { sides($0) < sides($1) }) { risk += outside.filter { r < 1e-9 || $0 == c }.map { ($0, r) } }
        }
        let sure = risk.filter { $0.r < 1e-9 }.map(\.cell)
        if !sure.isEmpty, steps <= 600_000 { return .safe(sure.sorted()) }
        guard let best = risk.min(by: { $0.r < $1.r }) else { return .won }
        return .guess(best.cell, best.r)
    }
}
