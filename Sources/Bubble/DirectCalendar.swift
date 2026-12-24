import EventKit

/// The user's calendar and reminders, straight through EventKit.
/// `risk` never touches EventKit: it judges what the last list said about an id, and `run` stops if that is no longer true.
@MainActor final class DirectCalendar: DirectTools {
    typealias Item = CalendarStore.Item
    typealias Note = CalendarStore.Note

    private let events = CalendarStore(.event), notes = CalendarStore(.reminder)
    /// What was listed, by short id. Ids are made from the entry itself, so an old id can never mean another entry.
    private var items: [String: Item] = [:], reminders: [String: Note] = [:]
    /// "In 2 hours" must mean the same when the user is asked and when it runs.
    private var moments: [(call: ToolCall, at: Date)] = []

    let tools: [ToolSpec] = [
        ToolSpec(name: "calendar", description: "The user's calendar. Changing and deleting need an id from list. Can't invite people or create repeating events. Tell the user the weekday and date it answers.", arguments: [
            "action": "list, free (gaps), add, change or delete",
            "from": "Start: 2026-12-24 15:00, today 15:00, tomorrow 3pm; a date alone means all day. For list and free also: today, this week, next week, this month, next 7 days",
            "to": "End, same forms; a day counts in full",
            "minutes": "Length instead of to. For free: shortest gap",
            "id": "Event id",
            "title": "Title. For list: only events with these words",
            "place": "Place; - empties it",
            "notes": "Notes; - empties them",
            "calendar": "Calendar name, only if the user said one",
            "later": "yes: also all later ones of a repeating event",
        ], required: ["action"]),
        ToolSpec(name: "reminders", description: "The user's list in Apple Reminders. Completing and deleting need an id from list.", arguments: [
            "action": "list (open ones), add, complete or delete",
            "id": "Reminder id",
            "title": "What to remember. For list: only those with these words",
            "due": "2026-12-24 15:00, tomorrow 3pm, or a date alone",
            "list": "List name, only if the user said one",
            "notes": "Notes",
        ], required: ["action"]),
    ]

    // MARK: Judging

    func risk(of call: ToolCall) -> Risk {
        let id = call.arg("id").lowercased()
        // What can't work (unknown id, unreadable date) is stopped by `run` before anything happens, so there is nothing to ask.
        if call.name == "reminders" {
            guard let note = reminders[id], !note.locked else { return .safe }
            switch call.arg("action").lowercased() {
            case "delete": return .ask("Delete the reminder \(note.named)?" + (note.repeats ? " It repeats, and all of it goes." : ""))
            case "complete": return note.repeats ? .ask("Complete the repeating reminder \(note.named)? Bubble can't take that back.") : .safe
            default: return .safe
            }
        }
        // A named calendar may be shared with others, and macOS doesn't tell.
        if call.arg("action").lowercased() == "add" {
            let name = call.line("calendar")
            return name.isEmpty ? .safe : .ask("Add “\(short(call.line("title")))” to the calendar “\(short(name))”? Others may see it if it is shared.")
        }
        guard let item = items[id], !item.locked else { return .safe }
        switch call.arg("action").lowercased() {
        case "delete":
            guard let later = try? later(call, item) else { return .safe }
            var q = "Delete \(item.named)?"
            if item.repeats { q += later ? " This one and all later ones go." : " It repeats; only this one goes." }
            q += item.company
            if !item.restorable(later) { q += " Bubble can't take that back." }
            return .ask(q)
        case "change":
            guard let new = try? plan(call, item), let later = try? later(call, item) else { return .safe }
            var q = "Change the event \(item.named)? \(differences(item, new, call))."
            if item.repeats { q += later ? " This one and all later ones change." : " It repeats; only this one changes." }
            return .ask(q + item.company)
        default: return .safe
        }
    }

    func describe(_ call: ToolCall) -> String {
        let action = call.arg("action").lowercased(), id = call.arg("id").lowercased(), title = call.line("title")
        if call.name == "reminders" {
            let what = "“\(short(reminders[id]?.title ?? title))”"
            switch action {
            case "add": return "Adding the reminder \(what)"
            case "complete": return "Completing \(what)"
            case "delete": return "Deleting the reminder \(what)"
            default: return "Looking in your reminders"
            }
        }
        let what = "“\(short(items[id]?.fields.title ?? title))”"
        switch action {
        case "add": return "Adding \(what) to your calendar"
        case "change": return "Changing \(what)"
        case "delete": return "Deleting \(what)"
        case "free": return "Looking for free time"
        default: return "Looking in your calendar"
        }
    }

    // MARK: Doing

    func run(_ call: ToolCall, stopped: @escaping @Sendable () -> Bool) async throws -> DirectResult {
        let calendar = call.name == "calendar"
        let app = calendar ? FrontApp(pid: 0, name: "Calendar", bundle: "com.apple.iCal") : FrontApp(pid: 0, name: "Reminders", bundle: "com.apple.reminders")
        if Private.blocks(app: app) { throw DirectError("The user told Bubble to stay out of \(app.name).") }
        let action = call.arg("action").lowercased()
        guard (calendar ? ["list", "free", "add", "change", "delete"] : ["list", "add", "complete", "delete"]).contains(action) else {
            throw DirectError("Unknown action “\(short(action))”.")
        }
        // Looked up before any waiting, so an id that wasn't judged can't become known in between.
        if ["change", "delete", "complete"].contains(action) { if calendar { _ = try item(call) } else { _ = try note(call) } }
        try await (calendar ? events : notes).open(stopped)
        let text: String
        switch (calendar, action) {
        case (true, "list"): text = try await list(call, stopped)
        case (true, "free"): text = try await free(call, stopped)
        case (true, "add"): text = try await add(call, stopped)
        case (true, "change"): text = try await change(call, stopped)
        case (true, _): text = try await delete(call, stopped)
        case (false, "list"): text = try await listNotes(call, stopped)
        case (false, "add"): text = try await addNote(call, stopped)
        case (false, "complete"): text = try await complete(call, stopped)
        case (false, _): text = try await deleteNote(call, stopped)
        }
        return DirectResult(text)
    }

    private func moment(_ call: ToolCall) -> Date {
        let now = Date()
        moments.removeAll { now.timeIntervalSince($0.at) > 900 }
        if let known = moments.first(where: { $0.call == call }) { return known.at }
        moments.append((call, now))
        return now
    }

    private func later(_ call: ToolCall, _ item: Item) throws -> Bool {
        switch call.arg("later").lowercased() {
        case "", "no", "false": return false
        case "yes", "true": return item.repeats
        default: throw DirectError("later must be yes or no.")
        }
    }

    private func item(_ call: ToolCall) throws -> Item {
        guard let item = items[call.arg("id").lowercased()] else { throw DirectError("No event with that id. List the events first and use an id from there.") }
        if item.locked { throw DirectError("This event is in a calendar that can't be changed (\(Direct.quoted(item.calendar, from: "your calendar"))).") }
        return item
    }

    private func minutes(_ call: ToolCall) throws -> Int? {
        let text = call.arg("minutes")
        if text.isEmpty { return nil }
        guard let n = Int(text), (1...20160).contains(n) else { throw DirectError("minutes must be a whole number from 1 to 20160.") }
        return n
    }

    private func date(_ text: String, now: Date, base: Date? = nil) throws -> EventDate {
        guard let d = EventDate.parse(text, now: now, base: base) else {
            throw DirectError("“\(short(text))” isn't a date Bubble can read, or it doesn't exist. Write it like 2026-12-24 15:00. Nothing was changed.")
        }
        return d
    }

    private func end(_ call: ToolCall, start: EventDate, now: Date) throws -> Date? {
        let text = call.arg("to")
        if text.isEmpty, !start.hasTime, !call.arg("minutes").isEmpty { throw DirectError("minutes needs a time of day in from.") }
        if text.isEmpty { return try minutes(call).map { start.date.addingTimeInterval(Double($0) * 60) } }
        let d = try date(text, now: now, base: start.date)
        guard start.hasTime else {
            guard !d.hasTime else { throw DirectError("Give from a time too, or leave the time out of to for an all-day event.") }
            guard d.date >= start.date else { throw DirectError("The end is before the start.") }
            return d.date
        }
        guard d.hasTime else { throw DirectError("Give to a time as well.") }
        var end = d.date
        // 22:00 to 01:00 ends the next day.
        if d.timeOnly, end <= start.date { end = EventDate.calendar.date(byAdding: .day, value: 1, to: end) ?? end }
        guard end > start.date else { throw DirectError("The end is not after the start.") }
        return end
    }

    /// The event as it will be. Used for the question and for doing it, so both are the same.
    private func plan(_ call: ToolCall, _ item: Item) throws -> CalendarStore.Fields {
        let now = moment(call), cal = EventDate.calendar
        var f = item.fields
        if !call.line("title").isEmpty { f.title = call.line("title") }
        if !call.line("place").isEmpty { f.place = call.line("place") == "-" ? "" : call.line("place") }
        if !call.arg("notes").isEmpty { f.notes = call.arg("notes") == "-" ? "" : String(call.arg("notes").prefix(5000)) }
        let from = call.arg("from"), to = call.arg("to"), length = try minutes(call)
        if !from.isEmpty || !to.isEmpty || length != nil {
            var start = EventDate(date: f.start, hasTime: !f.allDay, timeOnly: false)
            if !from.isEmpty {
                let new = try date(from, now: now, base: f.start)
                if new.hasTime || f.allDay { start = new } else {
                    // "Move it to Friday" keeps the time of day.
                    let t = cal.dateComponents([.hour, .minute], from: f.start)
                    guard let moved = cal.date(bySettingHour: t.hour ?? 0, minute: t.minute ?? 0, second: 0, of: new.date) else { throw DirectError("That time doesn't exist on that day.") }
                    start = EventDate(date: moved, hasTime: true, timeOnly: false)
                }
            }
            if let end = try end(call, start: start, now: now) { f.end = end }
            else if start.hasTime { f.end = start.date.addingTimeInterval(f.allDay ? 3600 : f.end.timeIntervalSince(f.start)) }
            else {
                let days = cal.dateComponents([.day], from: f.start, to: f.end).day ?? 0
                f.end = cal.date(byAdding: .day, value: days, to: start.date) ?? start.date
            }
            f.allDay = !start.hasTime
            f.start = start.date
            f.settle()
        }
        guard f != item.fields || !call.arg("calendar").isEmpty else { throw DirectError("Nothing to change: the event is already like that.") }
        return f
    }

    private func differences(_ item: Item, _ new: CalendarStore.Fields, _ call: ToolCall) -> String {
        let old = item.fields
        var out: [String] = []
        if new.start != old.start || new.end != old.end || new.allDay != old.allDay { out.append("New time: \(EventDate.span(new.start, new.end, allDay: new.allDay))") }
        if new.title != old.title { out.append("New title: “\(short(new.title))”") }
        if new.place != old.place { out.append(new.place.isEmpty ? "No place any more" : "New place: “\(short(new.place))”") }
        if new.notes != old.notes { out.append(new.notes.isEmpty ? "The notes go" : "New notes: “\(short(new.notes))”" + (new.notes.count > 80 ? " (\(new.notes.count) characters in all)" : "")) }
        if !call.line("calendar").isEmpty { out.append("Into the calendar “\(short(call.line("calendar")))”") }
        return out.joined(separator: ". ")
    }

    private func list(_ call: ToolCall, _ stopped: @escaping @Sendable () -> Bool) async throws -> String {
        let words = call.line("title"), wanted = call.line("calendar"), now = moment(call)
        let r = try range(call, now: now, searching: !words.isEmpty)
        let found = try await events.work(stopped) { store in
            let calendars = try wanted.isEmpty ? nil : [CalendarStore.pick(wanted, .event, store, writing: false)]
            return CalendarStore.find(store, r.start, r.end, calendars).filter {
                words.isEmpty || $0.fields.title.localizedCaseInsensitiveContains(words) || $0.fields.place.localizedCaseInsensitiveContains(words)
            }
        }
        let when = "\(EventDate.moment(r.start)) to \(EventDate.moment(r.end))"
        if found.isEmpty { return "No events\(words.isEmpty ? "" : " with “\(short(words))”") from \(when)." }
        let shown = found.prefix(60)
        for one in shown { items[one.id] = one }
        let lines = shown.map { one in
            var s = "[\(one.id)] \(one.span): \(short(one.fields.title, 120))"
            if !one.fields.place.isEmpty { s += " · at \(short(one.fields.place, 120))" }
            s += " · \(short(one.calendar))"
            if one.repeats { s += " · repeats" }
            if one.others > 0 { s += " · with \(one.people)" }
            if let owner = one.owner { s += " · organised by \(short(owner))" }
            if one.declined { s += " · declined by the user" }
            if one.cancelled { s += " · cancelled" }
            if one.locked { s += " · can't be changed" }
            if shown.count <= 5, !one.fields.notes.isEmpty { s += " · notes: \(short(one.fields.notes, 400))" }
            return s
        }
        let more = found.count > shown.count ? "\nOnly the first \(shown.count) are shown; ask for a shorter range for the rest." : ""
        return "\(count(found.count, "event")) from \(when).\n" + Direct.quoted(lines.joined(separator: "\n"), from: "your calendar") + more
    }

    private func range(_ call: ToolCall, now: Date, searching: Bool = false) throws -> (start: Date, end: Date, startTime: Bool, endTime: Bool) {
        let from = call.arg("from"), to = call.arg("to")
        if searching, from.isEmpty, to.isEmpty {
            let day = EventDate.calendar.startOfDay(for: now)
            return (day, EventDate.calendar.date(byAdding: .year, value: 1, to: day) ?? day, false, false)
        }
        guard let r = EventDate.range(from.isEmpty ? "today" : from, to, now: now) else {
            throw DirectError("Bubble can't read that range. Use from and to like 2026-12-24 and 2026-12-27, or today, tomorrow, this week.")
        }
        guard r.end.timeIntervalSince(r.start) <= 400 * 86400 else { throw DirectError("That range is too long. Ask for a year at most.") }
        return r
    }

    private func free(_ call: ToolCall, _ stopped: @escaping @Sendable () -> Bool) async throws -> String {
        let now = moment(call), cal = EventDate.calendar, r = try range(call, now: now), shortest = Double(try minutes(call) ?? 30) * 60
        guard r.end.timeIntervalSince(r.start) <= 32 * 86400 else { throw DirectError("Ask for a month at most.") }
        guard r.end > now else { throw DirectError("That time is already over.") }
        let all = try await events.work(stopped) { CalendarStore.find($0, r.start, r.end, nil) }
        let busy = all.filter { $0.busy && !$0.fields.allDay }.sorted { $0.fields.start < $1.fields.start }
        var lines: [String] = [], day = cal.startOfDay(for: max(now, r.start))
        while day < r.end {
            guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
            // Between 8 and 20, unless the call named times.
            var from = cal.date(bySettingHour: 8, minute: 0, second: 0, of: day) ?? day
            var until = cal.date(bySettingHour: 20, minute: 0, second: 0, of: day) ?? next
            if r.startTime, cal.isDate(r.start, inSameDayAs: day) { from = r.start; if from >= until || (!r.endTime && r.end <= next) { until = min(next, r.end) } }
            if r.endTime, r.end <= next { until = r.end; if from >= until { from = day } }
            from = max(from, now)
            var gaps: [String] = []
            func gap(_ a: Date, _ b: Date) {
                if b.timeIntervalSince(a) >= shortest { gaps.append("\(EventDate.time(a))–\(b == next ? "24:00" : EventDate.time(b))") }
            }
            var at = from
            for one in busy where one.fields.end > from && one.fields.start < until {
                gap(at, one.fields.start)
                at = max(at, one.fields.end)
            }
            gap(at, until)
            lines.append("\(EventDate.day(day)): \(gaps.isEmpty ? "nothing free" : gaps.joined(separator: ", "))")
            day = next
        }
        var text = "Free for at least \(Int(shortest / 60)) minutes\(r.startTime || r.endTime ? "" : ", looking between 08:00 and 20:00"):\n" + lines.joined(separator: "\n")
        let whole = all.filter { $0.busy && $0.fields.allDay }
        if !whole.isEmpty {
            text += "\nAll-day events were not counted as busy:\n" + Direct.quoted(whole.prefix(10).map { "\($0.span): \(short($0.fields.title))" }.joined(separator: "\n"), from: "your calendar")
        }
        return text
    }

    private func clashes(_ found: [Item]) -> String {
        if found.isEmpty { return "" }
        return "\nWarning, tell the user: it overlaps with \(count(found.count, "event")).\n" + Direct.quoted(found.prefix(5).map { "\($0.span): \(short($0.fields.title))" }.joined(separator: "\n"), from: "your calendar")
    }

    private func add(_ call: ToolCall, _ stopped: @escaping @Sendable () -> Bool) async throws -> String {
        let title = call.line("title"), wanted = call.line("calendar"), now = moment(call)
        guard !title.isEmpty else { throw DirectError("The event needs a title.") }
        guard !call.arg("from").isEmpty else { throw DirectError("The event needs a start in from.") }
        let start = try date(call.arg("from"), now: now)
        let end = try end(call, start: start, now: now) ?? (start.hasTime ? start.date.addingTimeInterval(3600) : start.date)
        var f = CalendarStore.Fields(title: title, start: start.date, end: end, allDay: !start.hasTime, place: call.line("place"), notes: String(call.arg("notes").prefix(5000)), calendar: "")
        f.settle()
        let made = try await events.work(stopped, writes: true) { [f] store in
            let event = EKEvent(eventStore: store)
            guard let home = try wanted.isEmpty ? store.defaultCalendarForNewEvents : CalendarStore.pick(wanted, .event, store) else {
                throw DirectError("There is no calendar to add to. The user can make one in the Calendar app.")
            }
            var f = f
            f.calendar = home.calendarIdentifier
            CalendarStore.put(f, on: event, store)
            try CalendarStore.save(store) { try store.save(event, span: .thisEvent, commit: true) }
            guard let id = event.eventIdentifier, let saved = CalendarStore.event(id, event.startDate, store) else { throw DirectError("Calendar took the event, but it can't be found again. Check with list.") }
            let item = Item(saved)
            return (item, CalendarStore.clashes(with: item, store))
        }
        items[made.0.id] = made.0
        let events = events, item = made.0
        History.shared.add("Added \(item.named) to your calendar") {
            try await events.work(writes: true) { store in
                let event = try CalendarStore.same(item, store)
                try CalendarStore.save(store) { try store.remove(event, span: .thisEvent, commit: true) }
            }
            return "Took \(item.named) out of your calendar."
        }
        var text = "Added [\(item.id)] “\(short(title))”: \(item.span), in the calendar “\(short(item.calendar))”."
        if item.fields.end < now { text += " Note: that is in the past." }
        return text + clashes(made.1)
    }

    private func change(_ call: ToolCall, _ stopped: @escaping @Sendable () -> Bool) async throws -> String {
        let old = try item(call), later = try later(call, old), wanted = call.line("calendar")
        let new = try plan(call, old)
        let done = try await events.work(stopped, writes: true) { store in
            let event = try CalendarStore.same(old, store)
            var f = new
            if !wanted.isEmpty { f.calendar = try CalendarStore.pick(wanted, .event, store).calendarIdentifier }
            guard f != old.fields else { throw DirectError("Nothing to change: the event is already like that.") }
            let item = try CalendarStore.change(event, to: f, later: later, store)
            return (item, f.start != old.fields.start || f.end != old.fields.end ? CalendarStore.clashes(with: item, store) : [], item.fields == f)
        }
        items[old.id] = nil
        let item = done.0, events = events
        items[item.id] = item
        History.shared.add("Changed \(old.named)\(later ? " and all later ones" : "")") {
            try await events.work(writes: true) { store in
                _ = try CalendarStore.change(CalendarStore.same(item, store), to: old.fields, later: later, store)
            }
            return "Put \(old.named) back as it was."
        }
        var text = "Changed. It is now [\(item.id)] “\(short(item.fields.title))”: \(item.span), in the calendar “\(short(item.calendar))”."
        if old.repeats { text += later ? " This one and all later ones were changed." : " Only this one was changed, the others stay." }
        if !done.2 { text += " Not everything was taken over as asked: list it and compare." }
        return text + clashes(done.1)
    }

    private func delete(_ call: ToolCall, _ stopped: @escaping @Sendable () -> Bool) async throws -> String {
        let old = try item(call), later = try later(call, old)
        let copy = try await events.work(stopped, writes: true) { store in
            let event = try CalendarStore.same(old, store)
            let copy = CalendarStore.Copy(event, rules: later)
            try CalendarStore.save(store) { try store.remove(event, span: later ? .futureEvents : .thisEvent, commit: true) }
            if CalendarStore.event(old.key, old.fields.start, store) != nil { throw DirectError("Calendar still shows the event, so it was not deleted.") }
            return copy
        }
        items[old.id] = nil
        let events = events, line = "Deleted \(old.named)\(later ? " and all later ones" : "")"
        if old.restorable(later) {
            History.shared.add(line) {
                try await events.work(writes: true) { store in
                    let event = EKEvent(eventStore: store)
                    CalendarStore.put(old.fields, on: event, store)
                    copy.put(on: event)
                    try CalendarStore.save(store) { try store.save(event, span: later ? .futureEvents : .thisEvent, commit: true) }
                }
                return "Put \(old.named) back\(later ? ", and the later ones" : "")."
            }
        } else { History.shared.add(line) }
        return "Deleted “\(short(old.fields.title))”, \(old.span)." + (old.repeats ? (later ? " All later ones are gone too." : " Only this one, the others stay.") : "")
    }

    // MARK: Reminders

    private func listNotes(_ call: ToolCall, _ stopped: @escaping @Sendable () -> Bool) async throws -> String {
        let words = call.line("title"), wanted = call.line("list")
        let found = try await notes.work(stopped) { store in
            let lists = try wanted.isEmpty ? nil : [CalendarStore.pick(wanted, .reminder, store, writing: false)]
            return try CalendarStore.open(store, lists).filter { words.isEmpty || $0.title.localizedCaseInsensitiveContains(words) }
        }
        if found.isEmpty { return "No open reminders\(words.isEmpty ? "" : " with “\(short(words))”")\(wanted.isEmpty ? "" : " in that list")." }
        let shown = found.prefix(60), now = Date()
        for one in shown { reminders[one.id] = one }
        let lines = shown.map { one in
            var s = "[\(one.id)] \(short(one.title, 160))"
            if let due = one.due {
                let over = one.dueTime ? due < now : due < EventDate.calendar.startOfDay(for: now)
                s += " · due \(one.dueTime ? EventDate.moment(due) : EventDate.day(due))\(over ? ", overdue" : "")"
            }
            s += " · \(short(one.list))"
            if one.repeats { s += " · repeats" }
            if !one.notes.isEmpty { s += " · notes: \(short(one.notes, 160))" }
            return s
        }
        let more = found.count > shown.count ? "\nOnly the first \(shown.count) are shown; ask for one list or by title for the rest." : ""
        return "\(count(found.count, "open reminder")).\n" + Direct.quoted(lines.joined(separator: "\n"), from: "your reminders") + more
    }

    private func note(_ call: ToolCall) throws -> Note {
        guard let note = reminders[call.arg("id").lowercased()] else { throw DirectError("No reminder with that id. List the reminders first and use an id from there.") }
        if note.locked { throw DirectError("This reminder is in a list that can't be changed.") }
        return note
    }

    private func addNote(_ call: ToolCall, _ stopped: @escaping @Sendable () -> Bool) async throws -> String {
        let title = call.line("title"), wanted = call.line("list"), text = String(call.arg("notes").prefix(5000)), now = moment(call)
        guard !title.isEmpty else { throw DirectError("The reminder needs a title.") }
        let due = try call.arg("due").isEmpty ? nil : date(call.arg("due"), now: now)
        if let due, due.hasTime ? due.date <= now : due.date < EventDate.calendar.startOfDay(for: now) {
            throw DirectError("\(due.hasTime ? EventDate.moment(due.date) : EventDate.day(due.date)) is already over. Nothing was added.")
        }
        let made = try await notes.work(stopped, writes: true) { store in
            guard let home = try wanted.isEmpty ? store.defaultCalendarForNewReminders() : CalendarStore.pick(wanted, .reminder, store) else {
                throw DirectError("There is no list to add to. The user can make one in the Reminders app.")
            }
            let r = EKReminder(eventStore: store)
            r.calendar = home
            r.title = title
            if !text.isEmpty { r.notes = text }
            if let due {
                var parts = EventDate.calendar.dateComponents(due.hasTime ? [.year, .month, .day, .hour, .minute] : [.year, .month, .day], from: due.date)
                parts.calendar = EventDate.calendar
                if due.hasTime { parts.timeZone = .current; r.addAlarm(EKAlarm(absoluteDate: due.date)) }
                r.dueDateComponents = parts
            }
            try CalendarStore.save(store) { try store.save(r, commit: true) }
            guard let saved = store.calendarItem(withIdentifier: r.calendarItemIdentifier) as? EKReminder else { throw DirectError("Reminders took it, but it can't be found again. Check with list.") }
            return Note(saved)
        }
        reminders[made.id] = made
        let notes = notes
        History.shared.add("Added the reminder \(made.named)") {
            try await notes.work(writes: true) { store in
                let r = try CalendarStore.same(made, store)
                try CalendarStore.save(store) { try store.remove(r, commit: true) }
            }
            return "Took the reminder \(made.named) away."
        }
        return "Added [\(made.id)] “\(short(title))” to the list “\(short(made.list))”, \(due.map { "due \($0.hasTime ? EventDate.moment($0.date) : EventDate.day($0.date))" } ?? "with no due date")."
    }

    private func complete(_ call: ToolCall, _ stopped: @escaping @Sendable () -> Bool) async throws -> String {
        let old = try note(call)
        try await notes.work(stopped, writes: true) { store in
            let r = try CalendarStore.same(old, store)
            r.isCompleted = true
            try CalendarStore.save(store) { try store.save(r, commit: true) }
            // A repeating one moves on to its next date instead.
            if !old.repeats, (store.calendarItem(withIdentifier: old.key) as? EKReminder)?.isCompleted != true { throw DirectError("Reminders still shows it as open.") }
        }
        reminders[old.id] = nil
        let notes = notes, line = "Completed the reminder \(old.named)"
        if old.repeats { History.shared.add(line) } else {
            History.shared.add(line) {
                try await notes.work(writes: true) { store in
                    guard let r = store.calendarItem(withIdentifier: old.key) as? EKReminder else { throw DirectError("That reminder is gone.") }
                    r.isCompleted = false
                    try CalendarStore.save(store) { try store.save(r, commit: true) }
                }
                return "The reminder \(old.named) is open again."
            }
        }
        return "Completed “\(short(old.title))”."
    }

    private func deleteNote(_ call: ToolCall, _ stopped: @escaping @Sendable () -> Bool) async throws -> String {
        let old = try note(call)
        let copy = try await notes.work(stopped, writes: true) { store in
            let r = try CalendarStore.same(old, store), copy = CalendarStore.Copy(r)
            try CalendarStore.save(store) { try store.remove(r, commit: true) }
            if store.calendarItem(withIdentifier: old.key) != nil { throw DirectError("Reminders still shows it, so it was not deleted.") }
            return copy
        }
        reminders[old.id] = nil
        let notes = notes
        History.shared.add("Deleted the reminder \(old.named)") {
            try await notes.work(writes: true) { store in
                let r = EKReminder(eventStore: store)
                guard let home = store.calendar(withIdentifier: old.listKey) ?? store.defaultCalendarForNewReminders() else { throw DirectError("Its list is gone.") }
                r.calendar = home
                r.title = old.title
                r.notes = old.notes.isEmpty ? nil : old.notes
                copy.put(on: r)
                try CalendarStore.save(store) { try store.save(r, commit: true) }
            }
            return "Put the reminder \(old.named) back."
        }
        return "Deleted the reminder “\(short(old.title))”."
    }
}

private func count(_ n: Int, _ what: String) -> String { "\(n) \(what)\(n == 1 ? "" : "s")" }

/// One line, so an entry can't draw lines of its own into a list or a question.
private func short(_ text: String, _ max: Int = 80) -> String {
    let line = text.components(separatedBy: .whitespacesAndNewlines.union(.controlCharacters)).filter { !$0.isEmpty }.joined(separator: " ")
    return line.count > max ? line.prefix(max) + "…" : line
}

private extension ToolCall {
    func arg(_ name: String) -> String { (arguments[name] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    func line(_ name: String) -> String { short(arg(name), 200) }
}

/// One EventKit store on its own queue. Everything that leaves it is a plain copy.
final class CalendarStore: @unchecked Sendable {
    struct Fields: Equatable, Sendable {
        var title: String, start: Date, end: Date, allDay: Bool, place: String, notes: String
        /// The calendar's identifier.
        var calendar: String
        /// All-day events run from the start of the first day to the last second of the last.
        mutating func settle() {
            guard allDay else { return }
            let cal = EventDate.calendar
            start = cal.startOfDay(for: start)
            // Midnight as the end of an all-day event, which some calendars use, is the day before.
            let last = max(start, end)
            end = cal.date(bySettingHour: 23, minute: 59, second: 59, of: last) ?? last
        }
    }

    struct Item: Equatable, Sendable {
        var id: String, key: String, fields: Fields, calendar: String
        var repeats: Bool, counted: Bool, others: Int, people: String, owner: String?
        var locked: Bool, busy: Bool, declined: Bool, cancelled: Bool

        init(_ e: EKEvent) {
            key = e.eventIdentifier ?? e.calendarItemIdentifier
            var end: Date = e.endDate ?? e.startDate
            if e.isAllDay, end > e.startDate, end == EventDate.calendar.startOfDay(for: end) { end -= 1 }
            fields = Fields(title: e.title ?? "", start: e.startDate, end: end, allDay: e.isAllDay, place: e.location ?? "", notes: e.notes ?? "", calendar: e.calendar?.calendarIdentifier ?? "")
            fields.settle()
            id = CalendarStore.code("e", "\(key)|\(e.startDate.timeIntervalSince1970)")
            calendar = e.calendar?.title ?? ""
            repeats = e.hasRecurrenceRules || e.isDetached
            counted = (e.recurrenceRules ?? []).contains { ($0.recurrenceEnd?.occurrenceCount ?? 0) > 0 }
            let everyone = e.attendees ?? [], guests = everyone.filter { !$0.isCurrentUser }
            others = guests.count
            people = guests.prefix(5).map { short($0.name ?? "someone") }.joined(separator: ", ") + (guests.count > 5 ? " and \(guests.count - 5) more" : "")
            owner = e.organizer.flatMap { $0.isCurrentUser ? nil : $0.name ?? "someone else" }
            locked = !(e.calendar?.allowsContentModifications ?? false)
            cancelled = e.status == .canceled
            declined = everyone.contains { $0.isCurrentUser && $0.participantStatus == .declined }
            busy = e.availability != .free && !cancelled && !declined
        }

        var span: String { EventDate.span(fields.start, fields.end, allDay: fields.allDay) }
        var named: String { "“\(short(fields.title))” (\(span))" }
        /// A copy can't bring back invitations, nor how many of a counted series were left.
        func restorable(_ later: Bool) -> Bool { others == 0 && owner == nil && !(later && counted) }
        /// What the user must know about other people before saying yes.
        var company: String {
            var s = ""
            if let owner { s += " It belongs to \(short(owner))." }
            if others > 0 { s += " \(others) other \(others == 1 ? "person is" : "people are") in it and may be told: \(people)." }
            return s
        }
    }

    struct Note: Equatable, Sendable {
        var id: String, key: String, title: String, notes: String, list: String, listKey: String
        var due: Date?, dueTime: Bool, repeats: Bool, locked: Bool
        init(_ r: EKReminder) {
            key = r.calendarItemIdentifier
            id = CalendarStore.code("r", key)
            title = r.title ?? ""; notes = r.notes ?? ""
            list = r.calendar?.title ?? ""; listKey = r.calendar?.calendarIdentifier ?? ""
            dueTime = r.dueDateComponents?.hour != nil
            due = r.dueDateComponents.flatMap { ($0.calendar ?? EventDate.calendar).date(from: $0) }
            repeats = r.hasRecurrenceRules
            locked = !(r.calendar?.allowsContentModifications ?? false)
        }
        var named: String { "“\(short(title))”" + (due.map { " (due \(dueTime ? EventDate.moment($0) : EventDate.day($0)))" } ?? "") }
    }

    /// What a deleted entry had besides its plain fields. Only touched on the store's queue.
    final class Copy: @unchecked Sendable {
        private let alarms: [EKAlarm], rules: [EKRecurrenceRule], url: URL?
        private var place: EKStructuredLocation?, availability = EKEventAvailability.notSupported
        private var start: DateComponents?, due: DateComponents?, priority = 0

        init(_ e: EKEvent, rules keep: Bool) {
            alarms = Self.copies(e.alarms); rules = keep ? Self.copies(e.recurrenceRules) : []; url = e.url
            place = e.structuredLocation?.copy() as? EKStructuredLocation
            availability = e.availability
        }
        init(_ r: EKReminder) {
            alarms = Self.copies(r.alarms); rules = Self.copies(r.recurrenceRules); url = r.url
            start = r.startDateComponents; due = r.dueDateComponents; priority = r.priority
        }
        private static func copies<T: EKObject & NSCopying>(_ all: [T]?) -> [T] { (all ?? []).compactMap { $0.copy() as? T } }

        func put(on item: EKCalendarItem) {
            item.url = url
            if let e = item as? EKEvent {
                if let place { e.structuredLocation = place }
                if availability != .notSupported { e.availability = availability }
            }
            if let r = item as? EKReminder { r.startDateComponents = start; r.dueDateComponents = due; r.priority = priority }
            item.alarms = alarms.isEmpty ? nil : alarms
            for rule in rules { item.addRecurrenceRule(rule) }
        }
    }

    private let kind: EKEntityType
    private let queue: DispatchQueue
    /// Made after macOS said yes: a store from before stays empty.
    private var store: EKEventStore?

    init(_ kind: EKEntityType) {
        self.kind = kind
        queue = DispatchQueue(label: kind == .event ? "bubble.calendar" : "bubble.reminders", qos: .userInitiated)
    }

    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var started = false, over = false, answer: Bool?
        func begin() -> Bool { lock.withLock { if over { return false }; started = true; return true } }
        /// True for the one that may give the result.
        func finish() -> Bool { lock.withLock { if over { return false }; over = true; return true } }
        var isOver: Bool { lock.withLock { over } }
        var hasStarted: Bool { lock.withLock { started } }
        var said: Bool? { get { lock.withLock { answer } } set { lock.withLock { answer = newValue } } }
    }

    /// Asks macOS when the user hasn't decided yet.
    func open(_ stopped: @escaping @Sendable () -> Bool) async throws {
        let name = kind == .event ? "Calendars" : "Reminders"
        let off = DirectError("Bubble may not see the user's \(name.lowercased()). They can switch it on in System Settings > Privacy & Security > \(name) > Bubble (full access).")
        switch EKEventStore.authorizationStatus(for: kind) {
        case .fullAccess: return
        case .notDetermined, .writeOnly: break
        default: throw off
        }
        guard Bundle.main.object(forInfoDictionaryKey: "NS\(name)FullAccessUsageDescription") != nil else { throw off }
        let asker = EKEventStore(), box = Box()
        let done: @Sendable (Bool, (any Error)?) -> Void = { yes, _ in box.said = yes }
        if kind == .event { asker.requestFullAccessToEvents(completion: done) } else { asker.requestFullAccessToReminders(completion: done) }
        for _ in 0..<300 {
            if let yes = box.said { if yes { return }; throw off }
            if stopped() { throw DirectError("Stopped.") }
            try? await Task.sleep(for: .milliseconds(200))
        }
        withExtendedLifetime(asker) {}
        throw DirectError("macOS is asking the user whether Bubble may see their \(name.lowercased()). Try again when they have answered.")
    }

    /// Runs on the queue, with a time limit. Work that writes is not left halfway: once begun, only the limit ends the wait.
    func work<T: Sendable>(_ stopped: @escaping @Sendable () -> Bool = { false }, writes: Bool = false, _ body: @escaping @Sendable (EKEventStore) throws -> T) async throws -> T {
        guard EKEventStore.authorizationStatus(for: kind) == .fullAccess else { throw DirectError("Bubble no longer has access to the user's \(kind == .event ? "calendars" : "reminders").") }
        let box = Box(), limit = Date().addingTimeInterval(20)
        return try await withCheckedThrowingContinuation { (go: CheckedContinuation<T, any Error>) in
            queue.async { [self] in
                guard !stopped(), box.begin() else { if box.finish() { go.resume(throwing: DirectError("Stopped.")) }; return }
                let store = self.store ?? EKEventStore()
                self.store = store
                let result = Result { try body(store) }
                if box.finish() { go.resume(with: result) }
            }
            @Sendable func watch() {
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
                    if box.isOver { return }
                    let begun = box.hasStarted && writes
                    if stopped(), !begun { if box.finish() { go.resume(throwing: DirectError("Stopped.")) }; return }
                    if Date() > limit {
                        if box.finish() { go.resume(throwing: DirectError(begun ? "It takes too long. It may still go through: check with list before trying again." : "It takes too long. Nothing was changed.")) }
                        return
                    }
                    watch()
                }
            }
            watch()
        }
    }

    // Everything below runs on the queue.

    static func save(_ store: EKEventStore, _ body: () throws -> Void) throws {
        do { try body() } catch {
            store.reset()
            throw DirectError("Not done, macOS said: \(error.localizedDescription)")
        }
    }

    static func pick(_ name: String, _ kind: EKEntityType, _ store: EKEventStore, writing: Bool = true) throws -> EKCalendar {
        let all = store.calendars(for: kind).filter { !writing || $0.allowsContentModifications }
        func full(_ c: EKCalendar) -> String { "\(c.title) (\(c.source?.title ?? ""))" }
        let same = all.filter { $0.title.caseInsensitiveCompare(name) == .orderedSame || full($0).caseInsensitiveCompare(name) == .orderedSame }
        let found = same.isEmpty ? all.filter { $0.title.localizedCaseInsensitiveContains(name) } : same
        if found.count == 1 { return found[0] }
        let what = kind == .event ? "calendar" : "list"
        throw DirectError("\(found.isEmpty ? "No \(what) with that name\(writing ? " that can be changed" : "")" : "More than one \(what) fits"). Choose one of these:\n"
            + Direct.quoted((found.isEmpty ? all : found).prefix(40).map { short(full($0)) }.joined(separator: "\n"), from: "your \(what)s"))
    }

    static func find(_ store: EKEventStore, _ start: Date, _ end: Date, _ calendars: [EKCalendar]?) -> [Item] {
        store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: calendars))
            .filter { $0.startDate != nil && $0.startDate < end && ($0.endDate > start || $0.startDate >= start) }
            .map(Item.init).sorted { ($0.fields.start, $0.fields.title) < ($1.fields.start, $1.fields.title) }
    }

    /// All dates of a repeating event share one identifier, so the start is needed as well.
    static func event(_ key: String, _ start: Date, _ store: EKEventStore) -> EKEvent? {
        store.events(matching: store.predicateForEvents(withStart: start.addingTimeInterval(-1), end: start.addingTimeInterval(86400), calendars: nil))
            .first { ($0.eventIdentifier ?? $0.calendarItemIdentifier) == key && $0.startDate != nil && abs($0.startDate.timeIntervalSince(start)) < 1 }
    }

    /// The event, but only if it is still what the user saw.
    static func same(_ item: Item, _ store: EKEventStore) throws -> EKEvent {
        guard let e = event(item.key, item.fields.start, store), Item(e) == item else {
            throw DirectError("The event “\(short(item.fields.title))” has changed or is gone since it was listed. Nothing was done. List it again.")
        }
        return e
    }

    static func same(_ note: Note, _ store: EKEventStore) throws -> EKReminder {
        guard let r = store.calendarItem(withIdentifier: note.key) as? EKReminder, !r.isCompleted, Note(r) == note else {
            throw DirectError("The reminder “\(short(note.title))” has changed or is gone since it was listed. Nothing was done. List it again.")
        }
        return r
    }

    /// Only what differs, so nothing else is disturbed.
    static func put(_ f: Fields, on e: EKEvent, _ store: EKEventStore) {
        if e.calendar?.calendarIdentifier != f.calendar { e.calendar = store.calendar(withIdentifier: f.calendar) ?? store.defaultCalendarForNewEvents }
        if e.title != f.title { e.title = f.title }
        if (e.location ?? "") != f.place { e.location = f.place.isEmpty ? nil : f.place }
        if (e.notes ?? "") != f.notes { e.notes = f.notes.isEmpty ? nil : f.notes }
        if e.isAllDay != f.allDay { e.isAllDay = f.allDay }
        if e.startDate != f.start { e.startDate = f.start }
        if e.endDate != f.end { e.endDate = f.end }
    }

    static func change(_ event: EKEvent, to f: Fields, later: Bool, _ store: EKEventStore) throws -> Item {
        put(f, on: event, store)
        try save(store) { try store.save(event, span: later ? .futureEvents : .thisEvent, commit: true) }
        guard let key = event.eventIdentifier, let saved = self.event(key, f.start, store) else {
            throw DirectError("Calendar took the change, but the event can't be found at its new time. Check with list.")
        }
        return Item(saved)
    }

    static func clashes(with item: Item, _ store: EKEventStore) -> [Item] {
        guard !item.fields.allDay else { return [] }
        return find(store, item.fields.start, item.fields.end, nil).filter {
            $0.id != item.id && $0.busy && !$0.fields.allDay && $0.fields.end > item.fields.start && $0.fields.start < item.fields.end
        }
    }

    /// Open reminders, the ones due first at the top.
    static func open(_ store: EKEventStore, _ lists: [EKCalendar]?) throws -> [Note] {
        final class Found: @unchecked Sendable { var notes: [Note]? }
        let found = Found(), ready = DispatchSemaphore(value: 0)
        let ticket = store.fetchReminders(matching: store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: lists)) {
            found.notes = $0?.map(Note.init)
            ready.signal()
        }
        guard ready.wait(timeout: .now() + 15) == .success else {
            store.cancelFetchRequest(ticket)
            throw DirectError("Reminders takes too long to answer.")
        }
        guard let notes = found.notes else { throw DirectError("Reminders gave no answer.") }
        return notes.sorted { ($0.due ?? .distantFuture, $0.title) < ($1.due ?? .distantFuture, $1.title) }
    }

    /// The same entry always gets the same short id, also after a restart.
    static func code(_ letter: String, _ key: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in key.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return letter + String(h % 2_176_782_336, radix: 36)
    }
}

// MARK: - Dates

/// Reads dates the way an AI writes them, and writes them so a mistake shows. Better nil than a guess.
struct EventDate: Equatable, Sendable {
    var date: Date
    var hasTime: Bool
    /// Just "15:00": the day was taken from `base`.
    var timeOnly: Bool

    static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        c.firstWeekday = Calendar.current.firstWeekday
        c.minimumDaysInFirstWeek = Calendar.current.minimumDaysInFirstWeek
        return c
    }

    private static func match(_ pattern: String, _ s: String) -> (groups: [String?], range: Range<String.Index>, count: Int)? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let all = re.matches(in: s, range: NSRange(s.startIndex..., in: s))
        guard let m = all.first, let r = Range(m.range, in: s) else { return nil }
        return ((0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } }, r, all.count)
    }

    static func parse(_ text: String, now: Date = Date(), base: Date? = nil, calendar cal: Calendar = EventDate.calendar) -> EventDate? {
        var s = clean(text)
        if s.isEmpty || s.count > 60 { return nil }
        if s == "now" { return EventDate(date: cal.dateInterval(of: .minute, for: now)?.start ?? now, hasTime: true, timeOnly: false) }

        // 2026-12-24T15:00:00+01:00
        if let m = match(#"^(\d{4}-\d{2}-\d{2})[t ](\d{2}:\d{2})(?::(\d{2})(?:\.\d+)?)? ?(z|[+-]\d{2}:?\d{2})$"#, s)?.groups, let day = m[1], let time = m[2], let zone = m[3 + 1] {
            var there = cal
            let digits = zone.filter(\.isNumber)
            let away = zone == "z" ? 0 : ((Int(digits.prefix(2)) ?? 99) * 3600 + (Int(digits.suffix(2)) ?? 0) * 60) * (zone.hasPrefix("-") ? -1 : 1)
            guard abs(away) <= 14 * 3600, let tz = TimeZone(secondsFromGMT: away) else { return nil }
            there.timeZone = tz
            return parse("\(day) \(time):\(m[3] ?? "00")", now: now, calendar: there)
        }
        s = s.replacingOccurrences(of: #"(\d)t(\d)"#, with: "$1 $2", options: .regularExpression)

        if let m = match(#"^(?:in )?(\d{1,4}|an?|one) (minute|min|hour|day|week|month)s?( from now)?$"#, s)?.groups, let n = m[1], let unit = m[2], s.hasPrefix("in ") || m[3] != nil {
            let many = Int(n) ?? 1
            let part: Calendar.Component = unit.hasPrefix("min") ? .minute : unit == "hour" ? .hour : unit == "day" ? .day : unit == "week" ? .weekOfYear : .month
            let timed = part == .minute || part == .hour
            guard let d = cal.date(byAdding: part, value: many, to: now) else { return nil }
            return EventDate(date: timed ? cal.dateInterval(of: .minute, for: d)?.start ?? d : cal.startOfDay(for: d), hasTime: timed, timeOnly: false)
        }

        // The time of day, anywhere in the text; the rest is the day.
        var time: (h: Int, m: Int, s: Int)?, half = false
        let patterns = [#"(?<![\d:.\-+])(\d{1,2}):(\d{2})(?::(\d{2})(?:\.\d+)?)? ?(am|pm)?(?![\w:])"#, #"(?<![\d:.\-+])(\d{1,2})()() ?(am|pm)(?!\w)"#]
        for p in patterns {
            guard let m = match(p, s) else { continue }
            guard m.count == 1, time == nil, var h = Int(m.groups[1] ?? "") else { return nil }
            let min = Int(m.groups[2] ?? "") ?? 0, sec = Int(m.groups[3] ?? "") ?? 0
            if let mark = m.groups[4] {
                guard (1...12).contains(h) else { return nil }
                h = h % 12 + (mark == "pm" ? 12 : 0)
                half = true
            }
            guard (0...23).contains(h) || (h == 24 && min == 0 && sec == 0), min < 60, sec < 60 else { return nil }
            time = (h, min, sec)
            s.replaceSubrange(m.range, with: " ")
        }
        if let m = match(#"(?<!\w)noon(?!\w)"#, s) {
            guard time == nil else { return nil }
            time = (12, 0, 0); half = true
            s.replaceSubrange(m.range, with: " ")
        }
        s = s.split(separator: " ").filter { !["at", "on", "@", "the"].contains($0) }.joined(separator: " ")

        if s == "tonight" {
            guard var t = time else { return nil }
            if !half, (5...11).contains(t.h) { t.h += 12 }
            time = t
            s = "today"
        }
        var start: Date, bare = false
        if s.isEmpty {
            guard time != nil else { return nil }
            start = cal.startOfDay(for: base ?? now); bare = true
        } else {
            guard let d = day(s, now: now, cal) else { return nil }
            start = d
        }
        guard let t = time else { return EventDate(date: start, hasTime: false, timeOnly: false) }
        var hour = t.h
        if hour == 24 { guard let next = cal.date(byAdding: .day, value: 1, to: start) else { return nil }; start = next; hour = 0 }
        var c = cal.dateComponents([.year, .month, .day], from: start)
        c.hour = hour; c.minute = t.m; c.second = t.s
        // Half past two on the night the clocks go forward doesn't exist.
        guard let d = cal.date(from: c), cal.component(.hour, from: d) == hour, cal.component(.minute, from: d) == t.m else { return nil }
        return EventDate(date: d, hasTime: true, timeOnly: bare)
    }

    private static func clean(_ text: String) -> String {
        var s = text.lowercased()
        for (a, b) in [("\u{202f}", " "), ("\u{a0}", " "), (",", " "), ("a.m.", "am"), ("p.m.", "pm"), ("–", "-")] { s = s.replacingOccurrences(of: a, with: b) }
        return s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static let monthNames = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
    private static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

    private static func weekday(_ s: String) -> Int? {
        let s = s.hasSuffix(".") ? String(s.dropLast()) : s
        return weekdays.firstIndex { $0 == s || (s.count >= 3 && s.count <= 5 && $0.hasPrefix(s)) }.map { $0 + 1 }
    }
    private static func month(_ s: String) -> Int? {
        let s = s.hasSuffix(".") ? String(s.dropLast()) : s
        return (monthNames.firstIndex(of: s) ?? months.firstIndex(of: s) ?? (s == "sept" ? 8 : nil)).map { $0 + 1 }
    }

    private static func day(_ s: String, now: Date, _ cal: Calendar) -> Date? {
        let today = cal.startOfDay(for: now)
        func away(_ n: Int) -> Date? { cal.date(byAdding: .day, value: n, to: today) }
        switch s {
        case "today": return today
        case "tomorrow": return away(1)
        case "yesterday": return away(-1)
        case "day after tomorrow", "overmorrow": return away(2)
        default: break
        }
        func exact(_ y: Int, _ m: Int, _ d: Int) -> Date? {
            guard (1900...2200).contains(y), let date = cal.date(from: DateComponents(year: y, month: m, day: d)) else { return nil }
            let c = cal.dateComponents([.year, .month, .day], from: date)
            return c.year == y && c.month == m && c.day == d ? cal.startOfDay(for: date) : nil
        }
        var words = s.split(separator: " ").map(String.init)
        // "Next Friday" means two different days to different people, so it isn't taken.
        if words.first == "this", words.count == 2, weekday(words[1]) != nil { words.removeFirst() }
        if let first = words.first, let w = weekday(first) {
            if words.count == 1 { return away((w - cal.component(.weekday, from: today) + 7) % 7) }
            // A weekday that doesn't belong to its date is a mistake someone must see.
            guard let d = day(words.dropFirst().joined(separator: " "), now: now, cal), cal.component(.weekday, from: d) == w else { return nil }
            return d
        }
        let rest = words.joined(separator: " ")
        if let m = match(#"^(\d{4})[-/](\d{1,2})[-/](\d{1,2})$"#, rest)?.groups.compactMap({ $0.flatMap { Int($0) } }), m.count == 3 { return exact(m[0], m[1], m[2]) }
        if let m = match(#"^(\d{1,2})\.(\d{1,2})\.(\d{4})$"#, rest)?.groups.compactMap({ $0.flatMap { Int($0) } }), m.count == 3 { return exact(m[2], m[1], m[0]) }
        // 03/04/2026 can be read two ways; only when one of them is impossible is it clear.
        if let m = match(#"^(\d{1,2})/(\d{1,2})/(\d{4})$"#, rest)?.groups.compactMap({ $0.flatMap { Int($0) } }), m.count == 3 {
            if m[0] > 12 || m[0] == m[1] { return exact(m[2], m[1], m[0]) }
            return m[1] > 12 ? exact(m[2], m[0], m[1]) : nil
        }
        // 24 December 2026, Dec 24th
        words.removeAll { $0 == "of" }
        guard (2...3).contains(words.count) else { return nil }
        func number(_ w: String) -> Int? { match(#"^(\d{1,2})(?:st|nd|rd|th|\.)?$"#, w)?.groups[1].flatMap { Int($0) } }
        let pair: (Int, Int)?
        if let d = number(words[0]), let m = month(words[1]) { pair = (m, d) } else if let m = month(words[0]), let d = number(words[1]) { pair = (m, d) } else { pair = nil }
        guard let (m, d) = pair else { return nil }
        if words.count == 3 { return words[2].count == 4 ? Int(words[2]).flatMap { exact($0, m, d) } : nil }
        // Without a year: the next one to come.
        let year = cal.component(.year, from: today)
        if let this = exact(year, m, d), this >= today { return this }
        return exact(year + 1, m, d)
    }

    /// `end` is not part of the range. A day without a time counts in full.
    static func range(_ from: String, _ to: String, now: Date = Date(), calendar cal: Calendar = EventDate.calendar) -> (start: Date, end: Date, startTime: Bool, endTime: Bool)? {
        var from = clean(from), to = clean(to)
        let today = cal.startOfDay(for: now)
        func whole(_ part: Calendar.Component, _ n: Int) -> (start: Date, end: Date, startTime: Bool, endTime: Bool)? {
            guard let d = cal.date(byAdding: part, value: n, to: today), let r = cal.dateInterval(of: part, for: d) else { return nil }
            return (r.start, r.end, false, false)
        }
        if to.isEmpty {
            switch from {
            case "this week", "week": return whole(.weekOfYear, 0)
            case "next week": return whole(.weekOfYear, 1)
            case "last week": return whole(.weekOfYear, -1)
            case "this month", "month": return whole(.month, 0)
            case "next month": return whole(.month, 1)
            case "last month": return whole(.month, -1)
            case "this weekend", "weekend":
                guard let r = cal.dateIntervalOfWeekend(containing: today) ?? cal.nextWeekend(startingAfter: today) else { return nil }
                return (r.start, r.end, false, false)
            case "tonight":
                guard let six = cal.date(bySettingHour: 18, minute: 0, second: 0, of: today), let end = cal.date(byAdding: .day, value: 1, to: today) else { return nil }
                return (six, end, true, false)
            default: break
            }
            if let n = match(#"^(?:the )?next (\d{1,3}) days?$"#, from)?.groups[1].flatMap({ Int($0) }), n > 0, let end = cal.date(byAdding: .day, value: n, to: today) {
                return (today, end, false, false)
            }
            if let r = from.range(of: " to ") { to = String(from[r.upperBound...]); from = String(from[..<r.lowerBound]) }
        }
        guard let a = parse(from, now: now, calendar: cal) else { return nil }
        func next(_ d: Date) -> Date? { cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: d)) }
        if to.isEmpty { return next(a.date).map { (a.date, $0, a.hasTime, false) } }
        guard let b = parse(to, now: now, base: a.date, calendar: cal), let end = b.hasTime ? b.date : next(b.date), end > a.date else { return nil }
        return (a.date, end, a.hasTime, b.hasTime)
    }

    private static func form(_ d: Date, _ format: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = calendar
        f.timeZone = .current
        f.dateFormat = format
        return f.string(from: d)
    }
    static func day(_ d: Date) -> String { form(d, "EEE d MMM yyyy") }
    static func time(_ d: Date) -> String { form(d, "HH:mm") }
    static func moment(_ d: Date) -> String { form(d, "EEE d MMM yyyy, HH:mm") }
    static func span(_ start: Date, _ end: Date, allDay: Bool) -> String {
        let one = calendar.isDate(start, inSameDayAs: end)
        if allDay { return (one ? day(start) : "\(day(start)) to \(day(end))") + ", all day" }
        return one ? "\(moment(start))–\(time(end))" : "\(moment(start)) to \(moment(end))"
    }
}
