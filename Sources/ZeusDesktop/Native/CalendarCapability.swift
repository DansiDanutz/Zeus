import Foundation
import ZeusCore

/// Finds, creates and changes events and reminders by their identifier.
public struct CalendarCapability: NativeCapability {
    public let name = "Calendar and Reminders"
    public let operations: [NativeCommand.Operation] = [.findEvents, .createEvent, .updateEvent, .findReminders, .createReminder, .updateReminder]
    public let support = "Finds, adds and changes events and reminders: title, calendar or list, start, end, time zone, all-day, place, notes, due date, completed. "
        + "Not supported: deleting, inviting people, setting up repeats and alerts."
    private static let mostFound = 25
    private let store: any CalendarStoring
    private let now: @Sendable () -> Date

    public init(store: any CalendarStoring = EventKitStore(), now: @escaping @Sendable () -> Date = { Date() }) { (self.store, self.now) = (store, now) }

    static func kind(_ operation: NativeCommand.Operation) -> CalendarKind { [.findEvents, .createEvent, .updateEvent].contains(operation) ? .events : .reminders }
    public func bundleID(for operation: NativeCommand.Operation) -> String? { Self.kind(operation) == .events ? "com.apple.iCal" : "com.apple.reminders" }
    public func access(for operation: NativeCommand.Operation) -> NativeAccess { store.access(Self.kind(operation)) }
    public func requestAccess(for operation: NativeCommand.Operation) async -> NativeAccess { await store.requestAccess(Self.kind(operation)) }

    // MARK: - Finding

    public func read(_ command: NativeCommand) async throws -> NativeReading {
        let query = command["query"]?.lowercased()
        if command.operation == .findReminders {
            let list = try command["list"].map { try self.calendar(named: $0, .reminders, toWrite: false) }
            let found = try await store.reminders().filter { reminder in
                (query.map(reminder.title.lowercased().contains) ?? true) && (list.map { $0.id == reminder.list.id } ?? true) && reminder.isCompleted == command.isOn("completed")
            }.sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
            return Self.reading("Reminders", found.map(Self.line))
        }
        let start = try command["from"].map { try WallTime.parse($0, zone: .current).date } ?? Calendar.current.startOfDay(for: now())
        let last = try command["to"].map { try WallTime.parse($0, zone: .current) }
        // The last day counts in full.
        let end = last.map { $0.isDay ? Self.nextDay($0.date) : $0.date } ?? start.addingTimeInterval(31 * 86_400)
        guard end > start else { throw NativeFailure.refused("\"to\" is before \"from\".") }
        let calendar = try command["calendar"].map { try self.calendar(named: $0, .events, toWrite: false) }
        let found = try store.events(from: start, to: end).filter { event in
            (query.map((event.title + " " + event.location).lowercased().contains) ?? true) && (calendar.map { $0.id == event.calendar.id } ?? true)
        }.sorted { $0.start < $1.start }
        return Self.reading("Events from \(WallTime.stamp(start, isDay: true, zone: .current)) until \(WallTime.stamp(end, isDay: false, zone: .current))", found.map(Self.line))
    }

    private static func reading(_ heading: String, _ lines: [String]) -> NativeReading {
        let rest = lines.count - mostFound
        return NativeReading(heading: heading, lines: lines.isEmpty ? ["none found"] : lines.prefix(mostFound) + (rest > 0 ? ["… \(rest) more; search more closely"] : []))
    }

    static func line(_ event: EventRecord) -> String {
        var line = "\"\(event.title)\" \(when(event)) in \"\(event.calendar.title)\""
        if !event.location.isEmpty { line += " at \"\(event.location)\"" }
        if event.isRecurring { line += " (repeats)" }
        if event.hasGuests { line += " (with guests)" }
        return line + " id: \(identifier(event))"
    }

    static func line(_ reminder: ReminderRecord) -> String {
        "\"\(reminder.title)\" \(reminder.due.map { "due " + WallTime.text($0, isDay: reminder.isDayOnly, zone: reminder.zone ?? .current) } ?? "without a date") in \"\(reminder.list.title)\""
            + (reminder.isCompleted ? " (completed)" : "") + (reminder.isRecurring ? " (repeats)" : "") + " id: \(reminder.id)"
    }

    /// "12 January 2027 at 15:00–16:00 (Europe/Bucharest)"
    static func when(_ event: EventRecord) -> String {
        let zone = event.isAllDay ? TimeZone.current : event.zone ?? .current
        if event.isAllDay {
            let first = WallTime.text(event.start, isDay: true, zone: zone), last = WallTime.text(event.end, isDay: true, zone: zone)
            return "all day on " + (first == last ? first : "\(first) to \(last)")
        }
        let isOneDay = WallTime.stamp(event.start, isDay: true, zone: zone) == WallTime.stamp(event.end, isDay: true, zone: zone)
        return "\(WallTime.text(event.start, isDay: false, zone: zone))–\(isOneDay ? WallTime.clock(event.end, zone: zone) : WallTime.text(event.end, isDay: false, zone: zone)) (\(zone.identifier))"
    }

    /// The occurrence belongs to it, as all of them share one identifier.
    static func identifier(_ event: EventRecord) -> String { event.id + (event.occurrence.map { "@\(Int($0.timeIntervalSince1970))" } ?? "") }

    private func event(_ identifier: String) throws -> EventRecord {
        let parts = identifier.split(separator: "@")
        let occurrence = parts.count > 1 ? parts.last.flatMap { TimeInterval($0) }.map { Date(timeIntervalSince1970: $0) } : nil
        let id = occurrence == nil ? identifier : parts.dropLast().joined(separator: "@")
        guard let event = try store.event(id: id, occurrence: occurrence) else { throw NativeFailure.notFound("There is no event with the id \(identifier). Use find_events first.") }
        guard !event.isRecurring || occurrence != nil else { throw NativeFailure.refused("This event repeats. Use the id with the @ from find_events, which names one day of it.") }
        return event
    }

    private func calendar(named name: String?, _ kind: CalendarKind, toWrite: Bool = true) throws -> CalendarInfo {
        let word = kind == .events ? "calendar" : "list"
        let all = try store.calendars(kind)
        guard let name else {
            guard let usual = all.first(where: { $0.isDefault && $0.isWritable }) else { throw NativeFailure.refused("There is no usual \(word), so name one.") }
            return usual
        }
        let full = { (info: CalendarInfo) in "\(info.title) (\(info.account))" }
        let fitting = all.filter { [$0.title, full($0)].contains { $0.caseInsensitiveCompare(name.trimmingCharacters(in: .whitespaces)) == .orderedSame } }
        guard let first = fitting.first else { throw NativeFailure.notFound("There is no \(word) called \"\(name)\". There are: \(all.map(\.title).joined(separator: ", ")).") }
        guard fitting.count == 1 else { throw NativeFailure.ambiguous("Several \(word)s are called \"\(name)\". Ask the person which one:", fitting.map(full)) }
        guard !toWrite || first.isWritable else { throw NativeFailure.refused("The \(word) \"\(first.title)\" can only be read.") }
        return first
    }

    private static func nextDay(_ date: Date) -> Date { Calendar.current.date(byAdding: .day, value: 1, to: date) ?? date.addingTimeInterval(86_400) }

    // MARK: - Changing

    public func propose(_ command: NativeCommand) async throws -> NativeProposal {
        switch command.operation {
        case .createEvent: try proposeNewEvent(command)
        case .updateEvent: try proposeEventChange(command)
        case .createReminder: try await proposeNewReminder(command)
        case .updateReminder: try proposeReminderChange(command)
        default: throw NativeFailure.refused("This only looks something up.")
        }
    }

    private func proposeNewEvent(_ command: NativeCommand) throws -> NativeProposal {
        let zone = try WallTime.zone(command["time_zone"])
        let calendar = try calendar(named: command["calendar"], .events)
        let start = try WallTime.parse(command["start"] ?? "", zone: zone)
        var event = EventRecord(title: try Self.title(command), calendar: calendar, start: start.date, end: start.date)
        event.isAllDay = command.isOn("all_day") || start.isDay
        try Self.setTimes(&event, command, start: start, zone: zone, length: 3_600)
        (event.location, event.notes) = (command["location"] ?? "", command["notes"] ?? "")
        if !command.isOn("duplicate"), let same = try store.events(from: event.start.addingTimeInterval(-1), to: event.end.addingTimeInterval(86_400))
            .first(where: { $0.title == event.title && $0.start == event.start && $0.calendar.id == calendar.id }) {
            throw NativeFailure.alreadyThere("This event is already there: \(Self.line(same)). Do not add it again; change that one if something is missing. Only if the person wants two of them, add duplicate: yes.", destination: calendar.title, Self.check(same, wanted: event))
        }
        return proposal(command, event, preview: "Add the event \"\(event.title)\" \(Self.when(event)) to the calendar \"\(calendar.title)\"", scope: .this)
    }

    private func proposeEventChange(_ command: NativeCommand) throws -> NativeProposal {
        let known = try event(command["id"] ?? "")
        guard known.calendar.isWritable else { throw NativeFailure.refused("The calendar \"\(known.calendar.title)\" can only be read.") }
        var event = known
        let scope = command["scope"].map { EventScope(rawValue: $0.lowercased()) }
        if known.isRecurring, scope == nil || scope == .some(nil) {
            throw NativeFailure.refused("This event repeats. Say scope: this for this day only, or scope: following for this and all later ones. If the person did not say which, ask.")
        }
        if command["title"] != nil { event.title = try Self.title(command) }
        if let name = command["calendar"] { event.calendar = try calendar(named: name, .events) }
        if let location = command["location"] { event.location = location }
        if let notes = command["notes"] { event.notes = notes }
        if command["start"] != nil || command["end"] != nil || command["all_day"] != nil || command["time_zone"] != nil {
            let zone = try command["time_zone"].map { try WallTime.zone($0) } ?? known.zone ?? .current
            let start = try command["start"].map { try WallTime.parse($0, zone: zone) } ?? WallTime(date: known.start, isDay: known.isAllDay, zone: zone)
            event.isAllDay = command["all_day"].map { _ in command.isOn("all_day") } ?? (command["start"] == nil ? known.isAllDay : start.isDay)
            // Moving the start keeps how long it lasts.
            try Self.setTimes(&event, command, start: start, zone: zone, length: known.isAllDay ? 3_600 : known.end.timeIntervalSince(known.start),
                              days: known.isAllDay ? Calendar.current.dateComponents([.day], from: known.start, to: known.end).day ?? 0 : 0)
        }
        guard event != known else { throw NativeFailure.refused("The event already is like that: \(Self.line(known)).") }
        let part = known.isRecurring ? scope == .following ? ", for this and all later ones," : ", only on this day," : ""
        let preview = "Change the event \"\(known.title)\" \(Self.when(known)) in \"\(known.calendar.title)\"\(part) to \"\(event.title)\" \(Self.when(event)) in \"\(event.calendar.title)\""
            + (known.hasGuests ? "; the guests get a message" : "")
        return proposal(command, event, preview: preview, effect: known.hasGuests ? .tellsOthers : .ordinary, scope: (scope ?? .this) ?? .this)
    }

    private static func title(_ command: NativeCommand) throws -> String {
        let title = (command["title"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !title.contains(where: \.isNewline) else { throw NativeFailure.refused("The title must be one line of text.") }
        return title
    }

    private static func setTimes(_ event: inout EventRecord, _ command: NativeCommand, start: WallTime, zone: TimeZone, length: TimeInterval, days: Int = 0) throws {
        let end = try command["end"].map { try WallTime.parse($0, zone: zone) }
        if event.isAllDay {
            // A day belongs to no time zone.
            let day = { (time: WallTime) in try WallTime.parse(WallTime.stamp(time.date, isDay: true, zone: time.zone), zone: .current).date }
            event.start = try day(start)
            event.end = try end.map(day) ?? Calendar.current.date(byAdding: .day, value: days, to: event.start) ?? event.start
            event.zone = nil
            guard event.end >= event.start else { throw NativeFailure.refused("The end is before the start.") }
            return
        }
        guard !start.isDay, end?.isDay != true else { throw NativeFailure.refused("Say the time as well, or all_day: yes.") }
        (event.start, event.end, event.zone) = (start.date, end?.date ?? start.date.addingTimeInterval(length), zone)
        guard event.end > event.start else { throw NativeFailure.refused("The end is not after the start.") }
    }

    private func proposal(_ command: NativeCommand, _ event: EventRecord, preview: String, effect: NativeCommand.Effect = .ordinary, scope: EventScope) -> NativeProposal {
        let store = store
        return NativeProposal(command: command, preview: preview, effect: effect, destination: event.calendar.title, apply: {
            let id = try store.save(event, scope: scope)
            guard !id.isEmpty else { throw NativeFailure.uncertain("Calendar did not say whether the event was saved.") }
            return id
        }, check: { id in
            guard let saved = try store.event(id: id, occurrence: event.isRecurring ? event.start : nil) else { return NativeCheck(observed: "nothing", problems: ["The event is not in Calendar."]) }
            return Self.check(saved, wanted: event)
        })
    }

    private static func differences(_ saved: EventRecord, _ wanted: EventRecord) -> [String] {
        [("title", saved.title == wanted.title), ("calendar", saved.calendar.id == wanted.calendar.id), ("start", saved.start == wanted.start), ("end", saved.end == wanted.end),
         ("all-day", saved.isAllDay == wanted.isAllDay), ("time zone", wanted.isAllDay || (saved.zone ?? .current).secondsFromGMT(for: saved.start) == (wanted.zone ?? .current).secondsFromGMT(for: wanted.start)),
         ("place", saved.location == wanted.location), ("notes", saved.notes == wanted.notes)]
            .filter { !$0.1 }.map { "Its \($0.0) is not what was asked for." }
    }

    private static func check(_ saved: EventRecord, wanted: EventRecord) -> NativeCheck {
        let zone = saved.zone ?? .current, ends = saved.isAllDay ? "." : " and ends at \(WallTime.clock(saved.end, zone: zone))."
        return NativeCheck(observed: line(saved), problems: differences(saved, wanted),
                           entry: .event("\(saved.title). Starts on \(WallTime.text(saved.start, isDay: saved.isAllDay, zone: zone))\(ends)"), note: "id: \(identifier(saved))")
    }

    // MARK: - Reminders

    private func proposeNewReminder(_ command: NativeCommand) async throws -> NativeProposal {
        var reminder = ReminderRecord(title: try Self.title(command), list: try calendar(named: command["list"], .reminders))
        try Self.setDue(&reminder, command)
        reminder.notes = command["notes"] ?? ""
        let new = reminder
        if !command.isOn("duplicate"), let same = try await store.reminders().first(where: { !$0.isCompleted && $0.title == new.title && $0.list.id == new.list.id && $0.due == new.due }) {
            throw NativeFailure.alreadyThere("This reminder is already there: \(Self.line(same)). Do not add it again. Only if the person wants two of them, add duplicate: yes.", destination: new.list.title, Self.check(same, wanted: new))
        }
        return proposal(command, new, preview: "Add the reminder \"\(new.title)\" \(Self.due(new)) to the list \"\(new.list.title)\"")
    }

    private func proposeReminderChange(_ command: NativeCommand) throws -> NativeProposal {
        guard let known = try store.reminder(id: command["id"] ?? "") else { throw NativeFailure.notFound("There is no reminder with this id. Use find_reminders first.") }
        guard known.list.isWritable else { throw NativeFailure.refused("The list \"\(known.list.title)\" can only be read.") }
        var reminder = known
        if command["title"] != nil { reminder.title = try Self.title(command) }
        if let name = command["list"] { reminder.list = try calendar(named: name, .reminders) }
        if let notes = command["notes"] { reminder.notes = notes }
        if command["due"] != nil { try Self.setDue(&reminder, command) }
        if command["completed"] != nil {
            reminder.isCompleted = command.isOn("completed")
            // Reminders then makes the next one itself, and this one cannot be read back.
            if reminder.isCompleted, known.isRecurring { throw NativeFailure.refused("This reminder repeats. Complete it in the Reminders app.") }
        }
        guard reminder != known else { throw NativeFailure.refused("The reminder already is like that: \(Self.line(known)).") }
        return proposal(command, reminder, preview: "Change the reminder \"\(known.title)\" \(Self.due(known)) in \"\(known.list.title)\" to \"\(reminder.title)\" \(Self.due(reminder)) in \"\(reminder.list.title)\""
            + (reminder.isCompleted ? ", completed" : ""))
    }

    private static func due(_ reminder: ReminderRecord) -> String {
        reminder.due.map { "due \(WallTime.text($0, isDay: reminder.isDayOnly, zone: reminder.zone ?? .current))" } ?? "without a date"
    }

    private static func setDue(_ reminder: inout ReminderRecord, _ command: NativeCommand) throws {
        guard let text = command["due"] else { return }
        if ["none", "no"].contains(text.lowercased()) { (reminder.due, reminder.isDayOnly, reminder.zone) = (nil, false, nil); return }
        let zone = try command["time_zone"].map { try WallTime.zone($0) } ?? reminder.zone ?? .current
        let due = try WallTime.parse(text, zone: zone)
        (reminder.due, reminder.isDayOnly, reminder.zone) = (due.date, due.isDay, due.isDay ? nil : zone)
    }

    private func proposal(_ command: NativeCommand, _ reminder: ReminderRecord, preview: String) -> NativeProposal {
        let store = store
        return NativeProposal(command: command, preview: preview, destination: reminder.list.title, apply: {
            let id = try store.save(reminder)
            guard !id.isEmpty else { throw NativeFailure.uncertain("Reminders did not say whether the reminder was saved.") }
            return id
        }, check: { id in
            guard let saved = try store.reminder(id: id) else { return NativeCheck(observed: "nothing", problems: ["The reminder is not in Reminders."]) }
            return Self.check(saved, wanted: reminder)
        })
    }

    private static func check(_ saved: ReminderRecord, wanted: ReminderRecord) -> NativeCheck {
        let problems = [("title", saved.title == wanted.title), ("list", saved.list.id == wanted.list.id), ("due date", saved.due == wanted.due && (saved.due == nil || saved.isDayOnly == wanted.isDayOnly)),
                        ("notes", saved.notes == wanted.notes), ("state", saved.isCompleted == wanted.isCompleted)].filter { !$0.1 }.map { "Its \($0.0) is not what was asked for." }
        let shown = "\(saved.isCompleted ? "Completed" : "Incomplete"), \(saved.title)" + (saved.due.map { ", " + WallTime.text($0, isDay: saved.isDayOnly, zone: saved.zone ?? .current) } ?? "")
        return NativeCheck(observed: line(saved), problems: problems, entry: .reminder(shown), note: "id: \(saved.id)")
    }
}
