import EventKit
import Foundation
import Testing
@testable import ZeusCore
@testable import ZeusDesktop

/// The calendar adapter by itself, with a store made for the test.
struct CalendarCapabilityTests {
    private let bucharest = TimeZone(identifier: "Europe/Bucharest")!
    private func time(_ text: String, _ zone: String = "Europe/Bucharest") throws -> Date { try WallTime.parse(text, zone: TimeZone(identifier: zone)!).date }

    private func event(_ title: String, _ start: String, id: String, calendar: CalendarInfo = FakeCalendar.home, repeats: Bool = false, guests: Bool = false) throws -> EventRecord {
        var event = EventRecord(title: title, calendar: calendar, start: try time(start), end: try time(start).addingTimeInterval(3_600))
        (event.id, event.zone, event.isRecurring, event.hasGuests) = (id, bucharest, repeats, guests)
        event.occurrence = repeats ? event.start : nil
        return event
    }

    private func change(_ store: FakeCalendar, _ operation: String, _ fields: [String: String]) async throws -> (preview: String, effect: NativeCommand.Effect, check: NativeCheck) {
        let proposal = try await CalendarCapability(store: store).propose(NativeCommand(operation: operation, fields: fields))
        let before = store.saves
        let check = try await proposal.check(try await proposal.apply())
        #expect(store.saves == before + 1)
        return (proposal.command.summary, proposal.command.effect, check)
    }

    @Test func `a new event has exactly the title, calendar, times and zone that were asked for`() async throws {
        let store = FakeCalendar()
        let done = try await change(store, "create_event", ["title": "Dentist", "start": "2027-01-12T15:00", "end": "2027-01-12T15:45", "calendar": "work", "time_zone": "Europe/Bucharest", "location": "Cluj", "notes": "Bring x-ray"])
        let saved = try #require(store.events.first)
        #expect(done.check.problems.isEmpty && done.preview == "Add the event \"Dentist\" 12 January 2027 at 15:00–15:45 (Europe/Bucharest) to the calendar \"Work\"")
        #expect(saved.title == "Dentist" && saved.calendar == FakeCalendar.work && saved.location == "Cluj" && saved.notes == "Bring x-ray" && !saved.isAllDay)
        #expect(saved.start == Date(timeIntervalSince1970: 1_799_758_800) && saved.end == saved.start.addingTimeInterval(2_700) && saved.zone == bucharest)
    }

    @Test func `looking up what will be done changes nothing`() async throws {
        let store = FakeCalendar()
        _ = try await CalendarCapability(store: store).propose(NativeCommand(operation: "create_event", fields: ["title": "Dentist", "start": "2027-01-12T15:00"]))
        #expect(store.saves == 0 && store.events.isEmpty)
    }

    @Test func `the same event is not added twice`() async throws {
        let store = FakeCalendar(), fields = ["title": "Dentist", "start": "2027-01-12T15:00"]
        _ = try await change(store, "create_event", fields)
        await #expect(throws: NativeFailure.self) { try await change(store, "create_event", fields) }
        #expect(store.events.count == 1)
        _ = try await change(store, "create_event", fields.merging(["duplicate": "yes"]) { $1 })
        #expect(store.events.count == 2)
    }

    @Test func `a calendar name that two accounts use is asked about, and the full name settles it`() async throws {
        let store = FakeCalendar(), fields = ["title": "Match", "start": "2027-01-12T15:00", "calendar": "Club"]
        await #expect { try await change(store, "create_event", fields) } throws: { error in
            guard case let NativeFailure.ambiguous(_, choices) = error else { return false }
            return choices == ["Club (iCloud)", "Club (Google)"]
        }
        #expect(store.saves == 0)
        _ = try await change(store, "create_event", fields.merging(["calendar": "Club (Google)"]) { $1 })
        #expect(store.events.first?.calendar == FakeCalendar.otherClub)
    }

    @Test(arguments: [("Holidays", "can only be read"), ("Garden", "no calendar called")])
    func `an event does not end up in another calendar`(name: String, reason: String) async throws {
        let store = FakeCalendar()
        await #expect { try await change(store, "create_event", ["title": "A", "start": "2027-01-12T15:00", "calendar": name]) } throws: { $0.localizedDescription.contains(reason) }
        #expect(store.saves == 0)
    }

    @Test func `moving an event keeps its length, place and calendar`() async throws {
        var known = try event("Review", "2027-01-12T15:00", id: "e1", calendar: FakeCalendar.work)
        (known.location, known.end) = ("Room 4", known.start.addingTimeInterval(5_400))
        let store = FakeCalendar(events: [known, try event("Review", "2027-01-13T15:00", id: "e2")])
        let done = try await change(store, "update_event", ["id": "e1", "start": "2027-01-14T09:30"])
        let saved = try #require(store.events.first { $0.id == "e1" })
        let moved = try time("2027-01-14T09:30"), untouched = try time("2027-01-13T15:00")
        #expect(done.check.problems.isEmpty && saved.start == moved && saved.end.timeIntervalSince(saved.start) == 5_400)
        #expect(saved.location == "Room 4" && saved.calendar == FakeCalendar.work && store.events.first { $0.id == "e2" }?.start == untouched)
    }

    @Test func `a repeating event needs one of its days and how far the change goes`() async throws {
        let known = try event("Standup", "2027-01-12T09:00", id: "r1", repeats: true)
        let store = FakeCalendar(events: [known]), id = CalendarCapability.identifier(known)
        await #expect { try await change(store, "update_event", ["id": "r1", "title": "Daily", "scope": "this"]) } throws: { $0.localizedDescription.contains("the id with the @") }
        await #expect { try await change(store, "update_event", ["id": id, "title": "Daily"]) } throws: { $0.localizedDescription.contains("scope") }
        #expect(store.saves == 0)
        let done = try await change(store, "update_event", ["id": id, "title": "Daily", "scope": "this"])
        #expect(done.preview.contains("only on this day") && store.events.first?.title == "Daily" && done.check.problems.isEmpty)
    }

    @Test func `a change that guests hear about is marked for the person to confirm`() async throws {
        let store = FakeCalendar(events: [try event("Review", "2027-01-12T15:00", id: "e1", guests: true)])
        let done = try await change(store, "update_event", ["id": "e1", "title": "Audit"])
        #expect(done.effect == .tellsOthers && done.preview.hasSuffix("the guests get a message"))
        let command = try await CalendarCapability(store: store).propose(NativeCommand(operation: "update_event", fields: ["id": "e1", "title": "B"])).command
        #expect(SafetyGate.classifyRisk(action: .mac(command), context: WindowContextSnapshot(frontmostAppName: "", frontmostBundleID: "", windowTitle: "")) == .destructive)
    }

    @Test func `what the store saved differently is noticed`() async throws {
        let done = try await change(FakeCalendar(.changedOnSaving), "create_event", ["title": "Dentist", "start": "2027-01-12T15:00"])
        #expect(done.check.problems == ["Its start is not what was asked for.", "Its end is not what was asked for."])
        let lost = try await change(FakeCalendar(.notSaved), "create_event", ["title": "Dentist", "start": "2027-01-12T15:00"])
        #expect(lost.check.problems == ["The event is not in Calendar."])
    }

    // MARK: - Days and clocks

    @Test func `an event for whole days begins and ends with those days`() async throws {
        let store = FakeCalendar()
        _ = try await change(store, "create_event", ["title": "Fair", "start": "2027-03-27", "end": "2027-03-29"])
        let saved = try #require(store.events.first)
        #expect(saved.isAllDay && saved.zone == nil && WallTime.stamp(saved.start, isDay: true, zone: .current) == "2027-03-27" && WallTime.stamp(saved.end, isDay: true, zone: .current) == "2027-03-29")
    }

    @Test func `an hour that the clocks skip is refused and one that comes twice is asked about`() throws {
        // In Bucharest the clocks go from 03:00 to 04:00 on 28 March 2027, and from 04:00 back to 03:00 on 31 October.
        #expect(throws: NativeFailure.self) { try time("2027-03-28T03:30") }
        #expect { try time("2027-10-31T03:30") } throws: { error in
            guard case let NativeFailure.ambiguous(_, choices) = error else { return false }
            return choices == ["2027-10-31T03:30+03:00", "2027-10-31T03:30+02:00"]
        }
        #expect(try time("2027-10-31T03:30+02:00").timeIntervalSince(try time("2027-10-31T03:30+03:00")) == 3_600)
        for near in ["2027-03-28T02:59", "2027-03-28T04:00", "2027-10-31T02:59", "2027-10-31T04:00", "2027-10-30T03:30", "2027-11-01T03:30"] { _ = try time(near) }
        #expect(try time("2027-10-31T04:00").timeIntervalSince(try time("2027-10-31T02:00")) == 10_800)
    }

    @Test(arguments: ["2027-02-29", "2027-13-01", "tomorrow", "12/01/2027", "2027-01-12T25:00", ""])
    func `a date that is none is refused`(text: String) { #expect(throws: NativeFailure.self) { try WallTime.parse(text, zone: .current) } }

    @Test func `an event across a change of the clocks lasts as long as asked`() async throws {
        let store = FakeCalendar()
        _ = try await change(store, "create_event", ["title": "Night shift", "start": "2027-03-27T22:00", "end": "2027-03-28T06:00", "time_zone": "Europe/Bucharest"])
        let event = try #require(store.events.first)
        #expect(event.end.timeIntervalSince(event.start) == 25_200)
    }

    // MARK: - Reminders

    @Test func `a reminder keeps a day apart from a time`() async throws {
        let store = FakeCalendar()
        let day = try await change(store, "create_reminder", ["title": "Pay rent", "due": "2027-01-05"])
        let hour = try await change(store, "create_reminder", ["title": "Call Ana", "due": "2027-01-05T09:00", "list": "Office", "time_zone": "Europe/Bucharest"])
        #expect(day.check.problems.isEmpty && hour.check.problems.isEmpty && store.savedReminders.map(\.isDayOnly) == [true, false])
        #expect(store.savedReminders.map(\.list.title) == ["Errands", "Office"] && day.check.entry == .reminder("Incomplete, Pay rent, 5 January 2027"))
        let done = try await change(store, "update_reminder", ["id": "reminder-1", "completed": "yes", "due": "none"])
        #expect(done.check.problems.isEmpty && store.savedReminders.first { $0.id == "reminder-1" }?.isCompleted == true && store.savedReminders.first { $0.id == "reminder-1" }?.due == nil)
    }

    // MARK: - EventKit's own objects, which need no permission as long as nothing is saved

    @Test func `EventKit's events carry over every field in both directions`() throws {
        let store = EKEventStore(), event = EKEvent(eventStore: store)
        var record = EventRecord(title: "Dentist", calendar: CalendarInfo(id: "", title: "", account: ""), start: try time("2027-01-12T15:00"), end: try time("2027-01-12T16:00"))
        (record.zone, record.location, record.notes) = (TimeZone(identifier: "Asia/Tokyo"), "Cluj", "x-ray")
        event.title = record.title
        (event.startDate, event.endDate, event.timeZone, event.location, event.notes) = (record.start, record.end, record.zone, record.location, record.notes)
        #expect(EventKitStore.record(event, in: store) == record)
    }

    @Test func `EventKit's reminders keep the day, the time and the alarm that goes with it`() throws {
        let store = EKEventStore(), reminder = EKReminder(eventStore: store)
        var record = ReminderRecord(title: "Call Ana", list: CalendarInfo(id: "", title: "", account: ""))
        (record.due, record.zone, record.notes) = (try time("2027-01-05T09:00"), bucharest, "about the lease")
        EventKitStore.fill(reminder, with: record)
        record.id = reminder.calendarItemIdentifier
        #expect(EventKitStore.record(reminder, in: store) == record && reminder.alarms?.map(\.absoluteDate) == [record.due])
        (record.due, record.isDayOnly, record.zone) = (Calendar.current.startOfDay(for: record.due!), true, nil)
        EventKitStore.fill(reminder, with: record)
        #expect(EventKitStore.record(reminder, in: store) == record && reminder.alarms?.isEmpty != false)
    }
}
