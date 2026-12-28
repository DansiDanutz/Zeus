import EventKit
import Foundation

public enum CalendarKind: String, Sendable { case events, reminders }

public struct CalendarInfo: Sendable, Equatable {
    public let id: String
    public let title: String
    public let account: String
    public let isWritable: Bool
    public let isDefault: Bool

    public init(id: String, title: String, account: String, isWritable: Bool = true, isDefault: Bool = false) {
        (self.id, self.title, self.account, self.isWritable, self.isDefault) = (id, title, account, isWritable, isDefault)
    }
}

public struct EventRecord: Sendable, Equatable {
    /// Empty until it is saved.
    public var id = ""
    /// The start of this one occurrence of a repeating event, as the identifier is the same for all of them.
    public var occurrence: Date?
    public var title: String
    public var calendar: CalendarInfo
    public var start: Date
    /// The last day itself for an event that lasts all day.
    public var end: Date
    public var isAllDay = false
    public var zone: TimeZone?
    public var location = ""
    public var notes = ""
    public var isRecurring = false
    /// Saving it writes to the people invited.
    public var hasGuests = false

    public init(title: String, calendar: CalendarInfo, start: Date, end: Date) { (self.title, self.calendar, self.start, self.end) = (title, calendar, start, end) }
}

public struct ReminderRecord: Sendable, Equatable {
    public var id = ""
    public var title: String
    public var list: CalendarInfo
    public var due: Date?
    /// Due on that day, at no certain time.
    public var isDayOnly = false
    public var zone: TimeZone?
    public var notes = ""
    public var isCompleted = false
    public var isRecurring = false

    public init(title: String, list: CalendarInfo) { (self.title, self.list) = (title, list) }
}

public enum EventScope: String, Sendable { case this, following }

/// The calendar store of this Mac, or one that a test made.
public protocol CalendarStoring: Sendable {
    func access(_ kind: CalendarKind) -> NativeAccess
    func requestAccess(_ kind: CalendarKind) async -> NativeAccess
    func calendars(_ kind: CalendarKind) throws -> [CalendarInfo]
    func events(from: Date, to: Date) throws -> [EventRecord]
    /// Read anew, never from what was just saved.
    func event(id: String, occurrence: Date?) throws -> EventRecord?
    /// Returns the identifier.
    func save(_ event: EventRecord, scope: EventScope) throws -> String
    func reminders() async throws -> [ReminderRecord]
    func reminder(id: String) throws -> ReminderRecord?
    func save(_ reminder: ReminderRecord) throws -> String
}

/// Calendar and Reminders through EventKit.
public struct EventKitStore: CalendarStoring {
    public init() {}

    private static func type(_ kind: CalendarKind) -> EKEntityType { kind == .events ? .event : .reminder }

    public func access(_ kind: CalendarKind) -> NativeAccess {
        let app = kind == .events ? "Calendar" : "Reminders"
        switch EKEventStore.authorizationStatus(for: Self.type(kind)) {
        case .fullAccess: return .allowed
        case .notDetermined:
            let key = kind == .events ? "NSCalendarsFullAccessUsageDescription" : "NSRemindersFullAccessUsageDescription"
            return PrivacyRequest.missing(usage: key, entitlement: "com.apple.security.personal-information.calendars").map { .unavailable("\(app) cannot be used directly: \($0)") } ?? .notAsked
        default: return .denied("Zeus may not use \(app). It can be allowed in System Settings > Privacy & Security > \(kind == .events ? "Calendars" : "Reminders") (Full Access).")
        }
    }

    public func requestAccess(_ kind: CalendarKind) async -> NativeAccess {
        let store = EKEventStore()
        switch kind {
        case .events: _ = try? await store.requestFullAccessToEvents()
        case .reminders: _ = try? await store.requestFullAccessToReminders()
        }
        return access(kind)
    }

    // MARK: - Reading

    public func calendars(_ kind: CalendarKind) throws -> [CalendarInfo] {
        let store = EKEventStore()
        return store.calendars(for: Self.type(kind)).map { Self.info($0, in: store, kind) }
    }

    private static func info(_ calendar: EKCalendar, in store: EKEventStore, _ kind: CalendarKind) -> CalendarInfo {
        let usual = kind == .events ? store.defaultCalendarForNewEvents : store.defaultCalendarForNewReminders()
        return CalendarInfo(id: calendar.calendarIdentifier, title: calendar.title, account: calendar.source?.title ?? "", isWritable: calendar.allowsContentModifications,
                            isDefault: calendar.calendarIdentifier == usual?.calendarIdentifier)
    }

    public func events(from: Date, to: Date) throws -> [EventRecord] {
        let store = EKEventStore()
        return store.events(matching: store.predicateForEvents(withStart: from, end: to, calendars: nil)).map { Self.record($0, in: store) }
    }

    public func event(id: String, occurrence: Date?) throws -> EventRecord? {
        let store = EKEventStore()
        return Self.find(id, occurrence: occurrence, in: store).map { Self.record($0, in: store) }
    }

    private static func find(_ id: String, occurrence: Date?, in store: EKEventStore) -> EKEvent? {
        guard let occurrence else { return store.event(withIdentifier: id) }
        let around = store.predicateForEvents(withStart: occurrence.addingTimeInterval(-60), end: occurrence.addingTimeInterval(86_400), calendars: nil)
        return store.events(matching: around).first { $0.eventIdentifier == id && $0.startDate == occurrence }
            // The first of the occurrences changes its identifier when the ones after it are changed.
            ?? store.event(withIdentifier: id).flatMap { $0.startDate == occurrence ? $0 : nil }
    }

    static func record(_ event: EKEvent, in store: EKEventStore) -> EventRecord {
        var record = EventRecord(title: event.title ?? "", calendar: event.calendar.map { info($0, in: store, .events) } ?? CalendarInfo(id: "", title: "", account: ""),
                                 start: event.startDate, end: event.endDate)
        record.id = event.eventIdentifier ?? ""
        record.isAllDay = event.isAllDay
        if event.isAllDay { (record.start, record.end) = (Calendar.current.startOfDay(for: event.startDate), Calendar.current.startOfDay(for: event.endDate)) }
        record.zone = event.timeZone
        record.location = event.location ?? ""
        record.notes = event.notes ?? ""
        record.isRecurring = event.hasRecurrenceRules || event.isDetached
        record.occurrence = record.isRecurring ? event.startDate : nil
        record.hasGuests = event.hasAttendees
        return record
    }

    public func reminders() async throws -> [ReminderRecord] {
        let store = EKEventStore()
        return await withCheckedContinuation { done in
            store.fetchReminders(matching: store.predicateForReminders(in: nil)) { found in done.resume(returning: (found ?? []).map { Self.record($0, in: store) }) }
        }
    }

    public func reminder(id: String) throws -> ReminderRecord? {
        let store = EKEventStore()
        return (store.calendarItem(withIdentifier: id) as? EKReminder).map { Self.record($0, in: store) }
    }

    static func record(_ reminder: EKReminder, in store: EKEventStore) -> ReminderRecord {
        var record = ReminderRecord(title: reminder.title ?? "", list: reminder.calendar.map { info($0, in: store, .reminders) } ?? CalendarInfo(id: "", title: "", account: ""))
        record.id = reminder.calendarItemIdentifier
        if let due = reminder.dueDateComponents {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = due.timeZone ?? .current
            (record.due, record.isDayOnly, record.zone) = (calendar.date(from: due), due.hour == nil, due.timeZone)
        }
        (record.notes, record.isCompleted, record.isRecurring) = (reminder.notes ?? "", reminder.isCompleted, reminder.hasRecurrenceRules)
        return record
    }

    // MARK: - Writing

    public func save(_ record: EventRecord, scope: EventScope) throws -> String {
        let store = EKEventStore()
        let event: EKEvent
        if record.id.isEmpty {
            event = EKEvent(eventStore: store)
        } else {
            guard let known = Self.find(record.id, occurrence: record.occurrence, in: store) else { throw NativeFailure.notFound("The event is not there any more.") }
            event = known
        }
        try Self.fill(event, with: record, in: store)
        try store.save(event, span: scope == .following ? .futureEvents : .thisEvent, commit: true)
        return event.eventIdentifier ?? ""
    }

    static func fill(_ event: EKEvent, with record: EventRecord, in store: EKEventStore) throws {
        if event.calendar?.calendarIdentifier != record.calendar.id {
            guard let calendar = store.calendar(withIdentifier: record.calendar.id) else { throw NativeFailure.notFound("The calendar \"\(record.calendar.title)\" is not there any more.") }
            event.calendar = calendar
        }
        event.title = record.title
        event.isAllDay = record.isAllDay
        // Set only when it changes: an event without a zone floats with the person who travels.
        if event.timeZone != record.zone { event.timeZone = record.zone }
        (event.startDate, event.endDate) = (record.start, record.end)
        if (event.location ?? "") != record.location { event.location = record.location.isEmpty ? nil : record.location }
        if (event.notes ?? "") != record.notes { event.notes = record.notes.isEmpty ? nil : record.notes }
    }

    public func save(_ record: ReminderRecord) throws -> String {
        let store = EKEventStore()
        let reminder: EKReminder
        if record.id.isEmpty {
            reminder = EKReminder(eventStore: store)
        } else {
            guard let known = store.calendarItem(withIdentifier: record.id) as? EKReminder else { throw NativeFailure.notFound("The reminder is not there any more.") }
            reminder = known
        }
        if reminder.calendar?.calendarIdentifier != record.list.id {
            guard let list = store.calendar(withIdentifier: record.list.id) else { throw NativeFailure.notFound("The list \"\(record.list.title)\" is not there any more.") }
            reminder.calendar = list
        }
        Self.fill(reminder, with: record)
        try store.save(reminder, commit: true)
        return reminder.calendarItemIdentifier
    }

    static func fill(_ reminder: EKReminder, with record: ReminderRecord) {
        reminder.title = record.title
        if (reminder.notes ?? "") != record.notes { reminder.notes = record.notes.isEmpty ? nil : record.notes }
        if reminder.isCompleted != record.isCompleted { reminder.isCompleted = record.isCompleted }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = record.zone ?? .current
        let before = reminder.dueDateComponents.flatMap { due in
            var known = Calendar(identifier: .gregorian)
            known.timeZone = due.timeZone ?? .current
            return known.date(from: due)
        }
        guard before != record.due || (reminder.dueDateComponents?.hour == nil) != record.isDayOnly else { return }
        let parts: Set<Calendar.Component> = record.isDayOnly ? [.year, .month, .day] : [.year, .month, .day, .hour, .minute, .timeZone]
        reminder.dueDateComponents = record.due.map { calendar.dateComponents(parts, from: $0) }
        // Without an alarm, Reminders shows the time but does not speak up.
        let own = (reminder.alarms ?? []).filter { $0.absoluteDate != nil && $0.absoluteDate == before }
        own.forEach(reminder.removeAlarm)
        if let due = record.due, !record.isDayOnly { reminder.addAlarm(EKAlarm(absoluteDate: due)) }
    }
}
