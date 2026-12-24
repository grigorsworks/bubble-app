import CoreGraphics
import Foundation

// The Human Benchmark memory and typing tests.

extension GamePlayer {
    private static func zone(_ s: GameSight, _ area: CGRect?) -> GameBox? { s.hero() ?? area.map(s.box) }

    /// A square grid of equal tiles, as the boxes of its tiles row by row.
    private static func grid(_ s: GameSight, _ zone: GameBox, least: Int) -> [GameBox]? {
        let ground = s.modes(zone)[0], step = zone.w > 700 && zone.h > 500 ? 2 : 1
        let all = s.blobs(zone, step: step) { $0.off(ground) >= 9 }.filter { $0.w * 40 > zone.h && $0.aspect > 0.85 && $0.aspect < 1.18 && $0.fill(step) > 0.85 }
        guard let kin = all.map({ b in all.filter { abs($0.w - b.w) <= 2 * step && abs($0.h - b.h) <= 2 * step } }).max(by: { $0.count < $1.count }) else { return nil }
        let n = Int(Double(kin.count).squareRoot().rounded())
        guard n >= least, n * n == kin.count else { return nil }
        let rows = kin.sorted { $0.y0 < $1.y0 }
        let out = (0..<n).flatMap { r in rows[r * n..<(r + 1) * n].sorted { $0.x0 < $1.x0 } }
        // Really in rows and columns?
        for i in out.indices where abs(out[i].x0 - out[i % n].x0) > 2 * step || abs(out[i].y0 - out[i / n * n].y0) > 2 * step { return nil }
        return out
    }

    /// Fully white tiles. A tile that fades away is already darker.
    private static func lit(_ s: GameSight, _ tiles: [GameBox]) -> Set<Int> {
        Set(tiles.indices.filter { let c = s.at(tiles[$0].midX, tiles[$0].midY); return min(c.r, c.g, c.b) > 238 })
    }

    // MARK: Sequence memory

    static func sequence(_ t: GameTable, area: CGRect?) async throws -> String {
        var starter = GameStarter(), place = GameBox(x0: 0, y0: 0, x1: 0, y1: 0)
        var (_, tiles) = try await t.find("I can't find the nine squares.") { s -> [GameBox]? in
            guard let z = zone(s, area) else { return nil }
            place = z
            if let g = grid(s, z, least: 3), g.count == 9 { return g }
            if try await starter.go(t, s, z) { try await t.rest(80) }
            return nil
        }
        var level = 0   // the length of the last sequence; 0 when joining a running game
        while !t.over {
            var order: [Int] = [], on: Set<Int> = [], dark = ContinuousClock.now
            // Squares light up one right after the other, never the same one twice in a row.
            while true {
                if t.over { return result(level, "Got through") }
                let s = try await t.look(), now = lit(s, tiles)
                let fresh = now.subtracting(on)
                if fresh.count == 1 { order.append(fresh.first!) }
                if now.isEmpty {
                    if !on.isEmpty { dark = .now }
                    // The known length saves the waiting; otherwise a pause means the end.
                    if level > 0, order.count == level + 1 { break }
                    if !order.isEmpty, .now - dark > .milliseconds(700) { break }
                    if order.isEmpty, .now - dark > .milliseconds(1800) {
                        if !s.buttons(place).isEmpty { return level > 0 ? "Lost after level \(level)." : "The test is already over." }
                        if .now - dark > .seconds(6) { throw BrainError("The squares don't light up.") }
                        if let g = grid(s, place, least: 3), g.count == 9 { tiles = g }
                    }
                }
                on = now
            }
            level = order.count
            let s = try await t.look()
            for i in order { try await t.click(tiles[i], in: s); try await t.rest(12) }
            // The next flash comes a second later. Until then the pressed squares may still glow.
            try await t.rest(450)
        }
        return result(level, "Got through")
    }

    private static func result(_ level: Int, _ start: String) -> String {
        level > 0 ? "\(start) \(level) level\(level == 1 ? "" : "s"), then time was up." : "Time was up before the first level."
    }

    // MARK: Visual memory

    static func visual(_ t: GameTable, area: CGRect?) async throws -> String {
        var starter = GameStarter(), done = 0, quiet = ContinuousClock.now + .seconds(6)
        while !t.over {
            // Watch: the squares flash together, then all go blank.
            var tiles: [GameBox] = [], shown: Set<Int> = [], place: GameBox?
            while true {
                if t.over { return result(done, "Got through") }
                let s = try await t.look()
                if place == nil { place = zone(s, area) }
                guard let z = place else {
                    if .now > quiet { throw BrainError("I can't find the board.") }
                    try await t.rest(15); continue
                }
                let whole = grid(s, z, least: 3)
                if let g = whole {
                    // While they flash, a grid of another size means a new level.
                    if g.count != tiles.count { shown = [] }
                    tiles = g
                    quiet = .now + .seconds(6)
                } else if shown.isEmpty, !s.buttons(z).isEmpty {
                    if try await starter.go(t, s, z) { quiet = .now + .seconds(6); try await t.rest(80); continue }
                    if done > 0 { return "Lost after level \(done)." }
                }
                if .now > quiet { throw BrainError("I can't find the board.") }
                let now = lit(s, tiles)
                // While they turn over they are edge-on for a moment and seem gone. Blank means all squares there, none white.
                if now.count >= shown.count { shown = now } else if now.isEmpty, whole != nil { break }
            }
            guard shown.count < tiles.count else { throw BrainError("I can't tell the squares apart.") }
            let s = try await t.look()
            for i in shown.sorted() { try await t.click(tiles[i], in: s); try await t.rest(12) }
            done += 1
            // The pressed ones stay white for a moment. Only after they are gone comes the next flash.
            let pressed = ContinuousClock.now
            var white = false
            while .now < pressed + .seconds(3) {
                if !lit(try await t.look(), tiles).isEmpty { white = true } else if white || .now > pressed + .milliseconds(400) { break }
            }
        }
        return result(done, "Got through")
    }

    // MARK: Chimp test

    static func chimp(_ t: GameTable, area: CGRect?) async throws -> String {
        var starter = GameStarter(), best = 0, quiet = ContinuousClock.now + .seconds(6), before: [GameBox] = []
        while !t.over {
            let s = try await t.look()
            guard let z = zone(s, area) else {
                if .now > quiet { throw BrainError("I can't find the numbers.") }
                try await t.rest(15); continue
            }
            let ground = s.modes(z)[0], step = z.w > 700 && z.h > 500 ? 2 : 1
            // The squares have a faint line around them; everything inside belongs to them.
            let squares = s.blobs(z, step: step) { $0.off(ground) >= 9 }.filter { $0.w * 20 > z.h && $0.h * 3 < z.h && $0.aspect > 0.9 && $0.aspect < 1.1 }
            let kin = squares.map { b in squares.filter { abs($0.w - b.w) <= 2 * step && abs($0.h - b.h) <= 2 * step } }.max { $0.count < $1.count } ?? []
            guard kin.count >= 4 else {
                if try await starter.go(t, s, z) { quiet = .now + .seconds(6); try await t.rest(40); continue }
                if best > 0, s.buttons(z).count > 0 { return best >= 40 ? "Finished: all 40 numbers." : "Lost with \(best + 1) numbers." }
                if .now > quiet { throw BrainError("I can't find the numbers.") }
                continue
            }
            // The same squares twice, so nothing is still moving in.
            guard kin == before else { before = kin; continue }
            var place = [Int: GameBox]()
            for b in kin {
                let d = b.w / 7
                if let n = s.digits(GameBox(x0: b.x0 + d, y0: b.y0 + d, x1: b.x1 - d, y1: b.y1 - d), on: ground)?.reduce(0, { $0 * 10 + $1 }) { place[n] = b }
            }
            // Read right only when every number from 1 on is there exactly once.
            guard place.count == kin.count, place.keys.max() == kin.count, place.keys.min() == 1 else {
                if .now > quiet { throw BrainError("I can't read the numbers.") }
                continue
            }
            for n in 1...kin.count { try await t.click(place[n]!, in: s); try await t.rest(12) }
            best = kin.count; before = []; quiet = .now + .seconds(6)
            // Wait for the squares to go, so half-pressed boards aren't read.
            let limit = ContinuousClock.now + .milliseconds(1500)
            while .now < limit, try await t.look().buttons(z).isEmpty {}
        }
        return best > 0 ? "Got up to \(best) numbers, then time was up." : "Time was up before the first level."
    }

    // MARK: Number memory

    static func number(_ t: GameTable, area: CGRect?) async throws -> String {
        var starter = GameStarter(), level = 0, quiet = ContinuousClock.now + .seconds(6), value = "", place: GameBox?
        var asked = true   // false while the answer page shows: its numbers aren't the question
        while !t.over {
            let s = try await t.look()
            if place == nil { place = zone(s, area) }
            guard let z = place else {
                if .now > quiet { throw BrainError("I can't find the number test.") }
                try await t.rest(15); continue
            }
            let button = !s.buttons(z).isEmpty, ground = s.modes(z)[0]
            if value.isEmpty {
                // Only the number and its time bar are on the page now. Words or a second number mean another page.
                if asked, !button, let glyphs = s.glyphs(z, on: ground)?.0, level == 0 ? glyphs.count <= 40 : glyphs.count == level + 1,
                   let d = s.digits(z, on: ground), level > 0 || d.count == glyphs.count {
                    value = d.map(String.init).joined()
                    // Joined in the middle of a game, or a half-faded page: look again before trusting it.
                    try await t.rest(60)
                    let again = try await t.look().digits(z, on: ground)
                    if again != d { value = "" }
                    quiet = .now + .milliseconds(6000 + 900 * d.count)
                } else if button, try await starter.go(t, s, z) {
                    asked = true; quiet = .now + .seconds(6); try await t.rest(60)
                } else if button, level > 0, .now > quiet - .seconds(3) {
                    return "Lost at level \(level)."
                }
            } else if button {
                // The number is gone and the box waits for it; the box already has the keyboard.
                try await t.body.type(value)
                try await t.rest(40)
                try await t.body.press("return")
                level = value.count; value = ""; asked = false
                quiet = .now + .seconds(6)
                try await t.rest(250)
            }
            if .now > quiet { throw BrainError(level == 0 ? "I can't read the number." : "I lost sight of the number after level \(level).") }
        }
        return result(level, "Got through")
    }

    // MARK: Typing

    static func typing(_ t: GameTable, area: CGRect?) async throws -> String {
        var panel = GameBox(x0: 0, y0: 0, x1: 0, y1: 0)
        let (s, read) = try await t.find("I can't find the text to type.") { s -> String? in
            guard let z = area.map(s.box) ?? s.hero() else { return nil }
            panel = z
            if area == nil {
                // The text stands on a light panel in the blue part.
                let ground = s.modes(z)[0], step = max(1, s.w / 700)
                guard let b = s.blobs(z, step: step, { $0.r > ground.r + 110 && $0.b > 200 }).filter({ $0.w * 2 > z.w || $0.w * 3 > s.w }).max(by: { $0.n < $1.n }), b.h > 30 else { return nil }
                panel = b
            }
            let lines = await s.words(panel, seconds: 30).sorted { $0.box.midY < $1.box.midY }
            // Pieces of one line, left to right.
            var rows: [[(text: String, box: CGRect)]] = []
            for l in lines { if let r = rows.last, l.box.midY < r[0].box.maxY { rows[rows.count - 1].append(l) } else { rows.append([l]) } }
            let text = rows.flatMap { $0.sorted { $0.box.minX < $1.box.minX }.map(\.text) }.joined(separator: " ")
            return text.count >= 10 ? text : nil
        }
        let text = Array(corrected(read, by: await t.body.text()))
        try await t.click(panel, in: s)

        // At most 250 words of 5 letters a minute.
        let start = ContinuousClock.now
        let ground = s.modes(panel)[0]
        var sent = 0, checked = false
        while sent < text.count, !t.over {
            try Task.checkCancellation()
            let part = min(5, text.count - sent)
            try await t.body.type(String(text[sent..<sent + part]))
            sent += part
            if !checked, sent >= 15 {
                checked = true
                // Something must have changed in the panel, or the keys go nowhere (or somewhere else).
                try await t.rest(80)
                let now = try await t.look()
                var changed = 0
                for y in stride(from: panel.y0, to: panel.y0 + panel.h / 2, by: 2) { for x in stride(from: panel.x0, to: panel.x1, by: 2) where now.at(x, y).off(s.at(x, y)) > 25 { changed += 1 } }
                if changed < 12 { throw BrainError("What I type doesn't arrive in the test.") }
            }
            try await Task.sleep(until: start + .milliseconds(48 * sent), clock: .continuous)
        }
        let minutes = (ContinuousClock.now - start) / .seconds(60), wpm = Int(Double(sent) / 5 / max(minutes, 0.001))
        if sent < text.count { return "Typed \(sent) of \(text.count) letters, then time was up." }
        try await t.rest(400)
        // Still on the panel means a wrong letter somewhere: the test only ends when all are right.
        let end = try await t.look()
        let wrong = end.modes(panel)[0].off(ground) < 40 && !end.blobs(panel, step: 2, { $0.r > 190 && $0.r > $0.g + 60 && $0.r > $0.b + 40 }).filter { $0.h > 8 && $0.w > 3 }.isEmpty
        return wrong ? "Typed it all, but a few letters are marked wrong." : "Typed it all at about \(wpm) words a minute."
    }

    /// The text as seen, with letters taken from the window's own text where that contains the same passage.
    /// (There every letter may stand alone and the spaces may be lost, so only letters are compared.)
    static func corrected(_ seen: String, by own: String) -> String {
        let plain: [Character: Character] = ["\u{2019}": "'", "\u{2018}": "'", "\u{201C}": "\"", "\u{201D}": "\"", "\u{2014}": "-", "\u{2013}": "-", "\u{2026}": "."]
        let text = seen.map { plain[$0] ?? $0 }
        let a = text.indices.filter { !text[$0].isWhitespace }, b = Array(own.filter { !$0.isWhitespace }.prefix(20000))
        guard a.count >= 10, b.count >= a.count / 2 else { return String(text) }
        // Edit distance, where the passage may start and end anywhere in the window's text.
        let w = b.count + 1
        var row = [Int32](repeating: 0, count: w), way = [UInt8](repeating: 0, count: (a.count + 1) * w)
        for i in 1...a.count {
            var corner = row[0]
            row[0] = Int32(i); way[i * w] = 1
            for j in 1..<w {
                let same = corner + (text[a[i - 1]] == b[j - 1] ? 0 : 1), up = row[j] + 1, left = row[j - 1] + 1
                corner = row[j]
                if same <= up, same <= left { row[j] = same; way[i * w + j] = 0 } else if up <= left { row[j] = up; way[i * w + j] = 1 } else { row[j] = left; way[i * w + j] = 2 }
            }
        }
        var j = row.indices.min { row[$0] < row[$1] }!, i = a.count
        guard Int(row[j]) * 12 <= a.count else { return String(text) }
        var out: [Character] = []
        while i > 0 {
            // A space in front of this letter in the picture.
            let gap = i > 1 && a[i - 1] - a[i - 2] > 1
            switch way[i * w + j] {
            case 0: out.append(b[j - 1]); if gap { out.append(" ") }; i -= 1; j -= 1
            case 1: if gap, out.last != " " { out.append(" ") }; i -= 1
            default: out.append(b[j - 1]); j -= 1
            }
        }
        return String(out.reversed())
    }
}
