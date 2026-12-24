import CoreGraphics
import Foundation

// The games that are only about being quick: see it, click it.

extension GamePlayer {
    /// What a click was aimed at. Until it is gone from the picture it isn't clicked again, unless the click clearly missed.
    private struct Shot { var x: Int, y: Int, size: Int, look: GameColor, at: ContinuousClock.Instant, tries: Int }

    static func aim(_ t: GameTable, area: CGRect?, color: String?) async throws -> String {
        let wanted = color.flatMap(GameColor.init(hex:))
        if wanted != nil, area == nil { throw BrainError("I need to know where the targets appear.") }
        var zone = GameBox(x0: 0, y0: 0, x1: 0, y1: 0), bench = false

        /// The targets in a picture, biggest first.
        func targets(_ s: GameSight) -> [GameBox] {
            if bench {
                // A disc of half-see-through white with white rings on blue. Text has the same colours, but not that shape.
                let ground = s.modes(zone)[0], disc = ground.mixed(.white, 0.5), step = max(2, zone.h / 220)
                return s.blobs(zone, step: step) { $0.r > ground.r + 45 && $0.g > ground.g + 20 && $0.b >= ground.b - 8 }.filter { b in
                    let edge = b.x0 <= zone.x0 || b.x1 >= zone.x1 || b.y0 <= zone.y0 || b.y1 >= zone.y1, d = Int(Double(max(b.w, b.h)) * 0.17)
                    guard max(b.w, b.h) * 16 > zone.h, b.w * 4 < zone.w, b.h * 2 < zone.h, edge || (b.aspect > 0.8 && b.aspect < 1.25 && b.fill(step) > 0.6 && b.fill(step) < 0.95) else { return false }
                    return [(-d, -d), (d, -d), (-d, d), (d, d)].filter { s.at(b.midX + $0.0, b.midY + $0.1).off(disc) < 30 }.count >= 3
                }.sorted { $0.n > $1.n }
            }
            let step = max(1, min(zone.w, zone.h) / 300), least = max(5, min(zone.w, zone.h) / 80)
            let ground = s.modes(zone)[0], hue = wanted.map(s.web)
            return s.blobs(zone, step: step) { c in hue.map { c.off($0) < 40 } ?? (c.off(ground) > 40) }.filter {
                min($0.w, $0.h) >= least && $0.w * 5 < zone.w * 4 && $0.h * 5 < zone.h * 4
                    && $0.fill(step) > (hue == nil ? 0.6 : 0.3) && $0.aspect > (hue == nil ? 0.7 : 0.4) && $0.aspect < (hue == nil ? 1.4 : 2.5)
            }.sorted { $0.n > $1.n }
        }

        var (s, seen) = try await t.find("I can't see a target to click.") { s -> [GameBox]? in
            if let area { zone = s.box(area) } else if let h = s.hero() { zone = h; bench = true } else { return nil }
            let found = zone.w > 20 && zone.h > 20 ? targets(s) : []
            return found.isEmpty ? nil : found
        }
        var shots: [Shot] = [], hits = 0, last = ContinuousClock.now
        while !t.over {
            let now = ContinuousClock.now
            func isShot(_ b: GameBox, _ q: Shot) -> Bool { max(abs(b.midX - q.x), abs(b.midY - q.y)) * 4 < max(b.w, q.size) }
            // Gone from the picture: that was a hit.
            shots.removeAll { q in
                if seen.contains(where: { isShot($0, q) }) { return false }
                hits += 1
                return true
            }
            if !seen.isEmpty { last = now }
            for b in seen {
                let look = s.at(b.midX + b.w / 6, b.midY + b.h / 6)
                if let i = shots.firstIndex(where: { isShot(b, $0) }) {
                    // Still there after a while and not shrinking or fading: the click missed.
                    let q = shots[i], fading = max(b.w, b.h) * 20 < q.size * 19 || look.off(q.look) > 14
                    guard now - q.at > (fading ? .milliseconds(1500) : .milliseconds(350)), q.tries < 4 else { continue }
                    shots[i].at = now; shots[i].tries += 1; shots[i].size = max(b.w, b.h); shots[i].look = look
                } else {
                    shots.append(Shot(x: b.midX, y: b.midY, size: max(b.w, b.h), look: look, at: now, tries: 1))
                }
                try await t.click(b, in: s)
            }
            // The first click only starts the test, then come 30.
            if seen.isEmpty, bench, now - last > .milliseconds(150), !s.buttons(zone).isEmpty { break }
            if now - last > .seconds(3) { break }
            s = try await t.look()
            seen = targets(s)
        }
        // The result page only comes after all 30, also when this program joined later or counted one too few.
        if bench, seen.isEmpty, !s.buttons(zone).isEmpty {
            let ms = await t.score(s, zone, "ms")
            return "Hit all 30 targets" + (ms.map { ", \($0) ms each." } ?? ".")
        }
        if hits == 0 { throw BrainError("I clicked the target, but nothing happened.") }
        return "Hit \(hits) target\(hits == 1 ? "" : "s")."
    }

    // MARK: Reaction time

    static func reaction(_ t: GameTable, area: CGRect?, color: String?) async throws -> String {
        enum Light { case go, stop, idle }
        let wanted = color.flatMap(GameColor.init(hex:))
        if (area == nil) != (wanted == nil) { throw BrainError("I need both the place and the colour to wait for.") }
        var (s, zone) = try await t.find("I can't find the reaction test.") { s in
            area.map(s.box) ?? s.hero([GameSight.hbBlue, GameSight.hbRed, GameSight.hbGreen])
        }
        let go = s.web(wanted ?? GameSight.hbGreen), stop = s.web(GameSight.hbRed), idle = s.web(GameSight.hbBlue)
        /// Most of 63 places decide, so words and icons don't matter.
        func light(_ s: GameSight) -> Light? {
            var n = (go: 0, stop: 0, idle: 0)
            for j in 1...7 { for i in 1...9 {
                let c = s.at(zone.x0 + zone.w * i / 10, zone.y0 + zone.h * j / 8)
                if c.off(go) < 40 { n.go += 1 } else if c.off(stop) < 40 { n.stop += 1 } else if c.off(idle) < 40 { n.idle += 1 }
            } }
            return n.go > 31 ? .go : wanted != nil ? .stop : n.stop > 31 ? .stop : n.idle > 31 ? .idle : nil
        }
        // Away from the middle, where "Save score" appears at the end.
        let x = wanted == nil ? zone.x0 + zone.w * 7 / 100 : zone.midX, y = wanted == nil ? zone.y0 + zone.h * 3 / 10 : zone.midY
        var tries = 0, clicked: (light: Light, at: ContinuousClock.Instant)?, change = ContinuousClock.now
        while !t.over {
            let now = light(s)
            if let c = clicked, c.light != now { if c.light == .go { tries += 1 }; clicked = nil; change = .now }
            if clicked == nil || .now - clicked!.at > .milliseconds(1200) {
                if now == .go {
                    try await t.click(x, y, in: s); clicked = (.go, .now)
                } else if now == .idle {
                    if tries >= 5 || !s.buttons(zone).isEmpty { break }
                    try await t.click(x, y, in: s); clicked = (.idle, .now)
                }
            }
            if .now - change > .seconds(wanted == nil ? 15 : 8), tries > 0 || wanted == nil { break }
            s = try await t.look()
        }
        guard tries > 0 else { throw BrainError("The light never turned green.") }
        if tries >= 5, wanted == nil {
            try await t.rest(150)
            let ms = await t.score(try t.look(), zone, "ms")
            return "Did all 5 tries" + (ms.map { ", \($0) ms on average." } ?? ".")
        }
        return "Did \(tries) tr\(tries == 1 ? "y" : "ies")."
    }

    // MARK: Piano tiles

    static func tiles(_ t: GameTable, area: CGRect?, color: String?) async throws -> String {
        let wanted = color.flatMap(GameColor.init(hex:))
        /// y0 and y1: the part in view. mid: the middle of the whole tile, also when an end of it is out of view.
        struct Tile { var col: Int, y0: Double, y1: Double, mid: Double }
        var zone = GameBox(x0: 0, y0: 0, x1: 0, y1: 0), high = 0.0

        func dark(_ s: GameSight) -> (GameColor) -> Bool {
            if let hue = wanted.map(s.web) { return { $0.off(hue) < 40 } }
            return { max($0.r, $0.g, $0.b) < 70 }
        }
        /// The dark runs along three lines of each column. Words on a tile hide at most one line.
        func see(_ s: GameSight) -> [Tile] {
            let on = dark(s)
            return (0..<4).flatMap { col -> [Tile] in
                let xs = [0.18, 0.5, 0.82].map { zone.x0 + Int((Double(col) + $0) * Double(zone.w) / 4) }
                var out: [Tile] = [], start: Int?
                for y in stride(from: zone.y0, through: zone.y1, by: 2) {
                    let hit = y < zone.y1 && xs.filter { on(s.at($0, y)) }.count >= 2
                    if hit, start == nil { start = y }
                    if !hit, let a = start {
                        start = nil
                        var (top, low) = (Double(a), Double(min(y, zone.y1)))
                        if high == 0 { out.append(Tile(col: col, y0: top, y1: low, mid: (top + low) / 2)); continue }
                        // Two tiles of one column may touch: cut the run into tiles, starting at an end that is a tile's real end.
                        if y < zone.y1 - 3 {
                            while low - top > 4 { out.append(Tile(col: col, y0: max(top, low - high), y1: low, mid: low - high / 2)); low -= high }
                        } else {
                            while low - top > 4 { out.append(Tile(col: col, y0: top, y1: min(low, top + high), mid: top + high / 2)); top += high }
                        }
                    }
                }
                return out.filter { $0.y1 - $0.y0 > Double(zone.w) / 16 }
            }
        }
        var (s, seen) = try await t.find("I can't find the four columns with dark tiles.") { s -> [Tile]? in
            guard let z = area.map(s.box) ?? tileBoard(s, dark(s)) else { return nil }
            zone = z; high = 0
            let found = see(s)
            // The usual height of one tile, from those that are fully in view.
            let whole = found.filter { $0.y0 > Double(z.y0) + 3 && $0.y1 < Double(z.y1) - 3 }.map { $0.y1 - $0.y0 }.sorted()
            guard let h = whole.first ?? found.map({ $0.y1 - $0.y0 }).max(), z.w > 60 else { return nil }
            high = h
            return see(s)
        }
        // The tiles move down together; `moved` says how far since the start, so a tapped tile keeps its place among them.
        var moved = 0.0, speed = 0.0, before = seen, time = ContinuousClock.now, last = time, taps = 0
        var tapped: [(col: Int, place: Double, at: ContinuousClock.Instant, tries: Int)] = []
        // Some boards roll on by themselves, others move one row after each tap. The first tap shows which;
        // in the second kind the next tap waits until the board stands still.
        var steps: Bool?, still = 0
        while !t.over {
            let now = ContinuousClock.now
            func isTapped(_ tile: Tile) -> Int? { tapped.firstIndex { $0.col == tile.col && abs($0.place - (tile.mid - moved)) < high * 0.45 } }
            if steps == nil, let first = tapped.first { if now - first.at > .milliseconds(400) { steps = still >= 2 } }
            let ready = tapped.isEmpty || steps == false || (steps == true && still >= 2 && (now - last > .milliseconds(350) || !seen.contains { isTapped($0) == tapped.count - 1 }))
            let next = seen.sorted { $0.y1 > $1.y1 }.first { tile in
                guard let i = isTapped(tile) else { return true }
                return now - tapped[i].at > .milliseconds(350)
            }
            // A tile that is only just coming in at the top can wait for the next picture.
            if ready, let tile = next, tile.y1 - Double(zone.y0) > high * 0.35 {
                let ahead = min(speed * 0.02, high * 0.3)
                let y = min(max((tile.y0 + tile.y1) / 2 + ahead, Double(zone.y0 + 2)), Double(zone.y1 - 3))
                if let i = isTapped(tile) {
                    if tapped[i].tries >= 3 { break }   // it doesn't react any more: the game is over
                    tapped[i].tries += 1; tapped[i].at = now
                } else {
                    tapped.append((tile.col, tile.mid - moved, now, 1)); taps += 1
                }
                last = now; still = 0
                try await t.click(zone.x0 + zone.w * (2 * tile.col + 1) / 8, Int(y), in: s)
            } else if now - last > .seconds(2) { break }
            if tapped.count > 40 { tapped.removeFirst(20) }

            s = try await t.look()
            seen = see(s)
            // How far did everything move? The shift that brings most of the old tiles onto new ones.
            let dt = max(0.001, (ContinuousClock.now - time) / .seconds(1)), guess = speed * dt, slack = high * 0.08
            var best = (fit: 0.0, d: guess)
            var shifts = [0.0]
            for b in before { for n in seen where n.col == b.col { shifts.append(n.mid - b.mid) } }
            for d in shifts where d > -high * 0.1 && d < high * 2.2 {
                var fit = -abs(d - guess) / high * 0.1   // of equally good ones, the expected one
                for b in before { if let miss = seen.filter({ $0.col == b.col }).map({ abs($0.mid - b.mid - d) }).min(), miss < slack { fit += 1 - miss / slack } }
                if fit > best.fit { best = (fit, d) }
            }
            still = best.fit > 0 && abs(best.d) < 1.5 ? still + 1 : 0
            moved += best.d
            if best.fit > 0 { speed = speed * 0.6 + min(best.d / dt, high * 20) * 0.4 }
            before = seen; time = .now
        }
        guard taps > 0 else { throw BrainError("I can't see a tile to tap.") }
        return "Tapped \(taps) tiles" + (t.over ? "." : ", then the game ended.")
    }

    /// Four equal columns around the dark tiles, bounded by where neither the light ground nor a tile goes on.
    static func tileBoard(_ s: GameSight, _ dark: (GameColor) -> Bool) -> GameBox? {
        let step = max(2, s.w / 500)
        let solid = s.blobs(s.all, step: step, dark).filter { $0.w > s.w / 40 && $0.fill(step) > 0.75 && $0.aspect > 0.1 && $0.aspect < 1.3 }
        // Most tiles have the same width; those are the ones.
        guard let kin = solid.map({ b in solid.filter { abs($0.w - b.w) <= 2 * step } }).max(by: { $0.count < $1.count }), kin.count >= 2 else { return nil }
        let wide = Double(kin.map(\.w).reduce(0, +)) / Double(kin.count), left = kin.map(\.x0).min()!
        guard kin.allSatisfy({ let k = Double($0.x0 - left) / wide; return abs(k - k.rounded()) < 0.15 && k < 3.5 }) else { return nil }
        let y0 = kin.map(\.y0).min()!, y1 = kin.map(\.y1).max()!
        let ground = s.modes(GameBox(x0: left, y0: y0, x1: kin.map(\.x1).max()!, y1: y1), top: 3).first { !dark($0) } ?? .white
        /// Whether column k (from the leftmost tile) looks like tiles on the same ground.
        func same(_ k: Int) -> Bool {
            let x = left + Int((Double(k) + 0.5) * wide)
            guard x > 0, x < s.w else { return false }
            let ys = Array(stride(from: y0 + 3, to: y1 - 3, by: max(1, (y1 - y0) / 40)))
            return ys.filter { let c = s.at(x, $0); return c.off(ground) < 25 || dark(c) }.count * 10 > ys.count * 8
        }
        /// Nothing but thin lines between the middles of two columns; a frame around the board would be wider.
        func open(_ k: Int, _ next: Int) -> Bool {
            let x0 = left + Int((Double(min(k, next)) + 0.5) * wide), x1 = x0 + Int(wide)
            return [0.2, 0.45, 0.7].filter { v in
                let y = y0 + Int(Double(y1 - y0) * v)
                return (x0..<x1).filter { let c = s.at($0, y); return c.off(ground) >= 25 && !dark(c) }.count <= max(4, Int(wide / 20))
            }.count >= 2
        }
        let used = Int((Double(kin.map(\.x0).max()! - left) / wide).rounded()) + 1
        var a = 0, b = used
        while a > -4, same(a - 1), open(a, a - 1) { a -= 1 }
        while b < 5, same(b), open(b - 1, b) { b += 1 }
        // Ground of the same colour beside the board: only tiles in both outer columns tell where it is.
        if b - a > 4, used == 4 { a = 0; b = 4 }
        guard b - a == 4 else { return nil }
        // Up and down as far as the ground or a tile goes, in all four columns.
        func row(_ y: Int) -> Bool { (0..<4).allSatisfy { k in let c = s.at(left + Int((Double(a + k) + 0.25) * wide), y); return c.off(ground) < 25 || dark(c) } }
        var top = y0 + 3, bottom = y1 - 3
        while top > 0, row(top - 1) { top -= 1 }
        while bottom < s.h, row(bottom) { bottom += 1 }
        return GameBox(x0: left + Int(Double(a) * wide), y0: top, x1: left + Int(Double(b) * wide), y1: bottom)
    }
}
