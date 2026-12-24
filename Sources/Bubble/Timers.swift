import AppKit

/// Bubble's own timers and reminders. Each one counts down in a small note at the top right of the screen; when it
/// ends Bubble plays a sound, says so and leaves a note up for a while. They are kept, so they survive a restart.
@MainActor
final class Timers {
    static let shared = Timers()

    struct One: Codable, Equatable {
        var label: String
        var end: Date
        /// A reminder at a time of day, not a countdown someone watches.
        var reminder = false
    }

    private(set) var running: [One] = []
    private var tick: Timer?
    private static let key = "timers"
    static let most = 6

    /// Called once when the app starts: picks up what was running before.
    func start() {
        if let data = UserDefaults.standard.data(forKey: Self.key), let saved = try? JSONDecoder().decode([One].self, from: data) {
            running = saved
        }
        refresh()
    }

    /// Nil when there are too many already.
    @discardableResult
    func add(_ label: String, end: Date, reminder: Bool) -> One? {
        guard running.count < Self.most else { return nil }
        let one = One(label: label, end: end, reminder: reminder)
        running.append(one)
        running.sort { $0.end < $1.end }
        save()
        refresh()
        return one
    }

    /// Removes the ones whose label contains the words, or all of them for nil. Returns how many went.
    @discardableResult
    func cancel(_ words: String?) -> Int {
        let before = running.count
        if let words { let out = Self.picked(words, of: running.map(\.label)); running = running.enumerated().filter { !out.contains($0.offset) }.map(\.element) } else { running = [] }
        save()
        refresh()
        return before - running.count
    }

    /// The labels meant by these words: the one called exactly that, else those with the words in them. “tea” isn't “steak”.
    nonisolated static func picked(_ words: String, of labels: [String]) -> Set<Int> {
        func parts(_ s: String) -> [String] { s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        let w = parts(words), all = labels.map(parts)
        guard !w.isEmpty else { return [] }
        let same = all.indices.filter { all[$0] == w }
        if !same.isEmpty { return Set(same) }
        return Set(all.indices.filter { i in all[i].count >= w.count && (0...(all[i].count - w.count)).contains { Array(all[i][$0..<($0 + w.count)]) == w } })
    }

    /// "4:59", "1:02:03".
    nonisolated static func shown(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded(.up)))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    /// A time of day such as 17:00, 5pm, 5:30 pm or 9. The next time the clock shows it; a bare hour that has passed
    /// today means the afternoon if that is still to come. Nil for nonsense.
    nonisolated static func time(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> Date? {
        var t = text.lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: ".", with: ":")
        var half: String?
        for (dots, mark) in [("a:m:", "am"), ("p:m:", "pm"), ("a:m", "am"), ("p:m", "pm")] where t.hasSuffix(dots) { t = t.dropLast(dots.count) + mark }
        let whole = t.hasPrefix("0")    // 09:00 is written by a 24-hour clock
        for mark in ["am", "pm"] where t.hasSuffix(mark) { half = mark; t.removeLast(2) }
        let parts = t.split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
        guard (1...2).contains(parts.count), var hour = parts[0], let minute = parts.count == 2 ? parts[1] : 0,
              (0...59).contains(minute) else { return nil }
        if let half {
            guard (1...12).contains(hour) else { return nil }
            hour = hour % 12 + (half == "pm" ? 12 : 0)
        }
        guard (0...23).contains(hour) else { return nil }
        func next(_ h: Int) -> Date? {
            calendar.nextDate(after: now, matching: DateComponents(hour: h, minute: minute, second: 0), matchingPolicy: .nextTime)
        }
        guard let first = next(hour) else { return nil }
        // "at 5" said in the afternoon means 17:00 today, not 5 tomorrow morning.
        if half == nil, !whole, hour >= 1, hour <= 11, parts.count == 1 || hour < 12, let later = next(hour + 12), later < first { return later }
        return first
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(running), forKey: Self.key)
    }

    private func refresh() {
        let now = Date()
        let done = running.filter { $0.end <= now }
        if !done.isEmpty {
            running.removeAll { $0.end <= now }
            save()
            for one in done { finished(one, late: now.timeIntervalSince(one.end)) }
        }
        if running.isEmpty {
            tick?.invalidate(); tick = nil
            AgentCursor.shared.clock(nil)
            return
        }
        AgentCursor.shared.clock(running.map { one in
            let left = one.end.timeIntervalSince(now)
            // A reminder far off shows its time of day; the last ten minutes count down.
            let time = one.reminder && left > 600 ? one.end.formatted(date: .omitted, time: .shortened) : Self.shown(left)
            return one.label.isEmpty ? time : "\(one.label) \(time)"
        }.joined(separator: "   ·   "))
        if tick == nil {
            let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
            t.tolerance = 0.05
            RunLoop.main.add(t, forMode: .common)
            tick = t
        }
    }

    private func finished(_ one: One, late: TimeInterval) {
        let what = one.label.isEmpty ? (one.reminder ? "Reminder" : "Timer") : one.label
        var line = one.reminder ? "Reminder: \(what)" : (one.label.isEmpty ? "Your timer is done" : "\(what): time is up")
        if one.label.isEmpty, one.reminder { line = "Your reminder is due" }
        // Bubble wasn't running when it ended.
        if late > 90 { line += " (\(Int(late / 60)) min ago)" }
        NSSound(named: "Glass")?.play()
        Speaker.shared.say(line + ".")
        AgentCursor.shared.alert(line)
    }
}
