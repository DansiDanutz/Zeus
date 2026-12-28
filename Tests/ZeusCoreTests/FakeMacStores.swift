import Foundation
import Synchronization
@testable import ZeusDesktop

/// What can go wrong at the destination, so that a test can see whether Zeus notices.
enum Mishap { case none, denied, notSaved, changedOnSaving, lostAnswer }

final class FakeCalendar: CalendarStoring {
    struct State { var events: [EventRecord] = []; var reminders: [ReminderRecord] = []; var saves = 0; var asked = 0; var mishap: Mishap }
    static let work = CalendarInfo(id: "w", title: "Work", account: "iCloud"), home = CalendarInfo(id: "h", title: "Home", account: "iCloud", isDefault: true)
    static let club = CalendarInfo(id: "c1", title: "Club", account: "iCloud"), otherClub = CalendarInfo(id: "c2", title: "Club", account: "Google")
    static let holidays = CalendarInfo(id: "x", title: "Holidays", account: "Other", isWritable: false)
    static let lists = [CalendarInfo(id: "l1", title: "Errands", account: "iCloud", isDefault: true), CalendarInfo(id: "l2", title: "Office", account: "iCloud")]
    let state: Mutex<State>

    init(_ mishap: Mishap = .none, events: [EventRecord] = [], reminders: [ReminderRecord] = []) { state = Mutex(State(events: events, reminders: reminders, mishap: mishap)) }

    var events: [EventRecord] { state.withLock { $0.events } }
    var savedReminders: [ReminderRecord] { state.withLock { $0.reminders } }
    var saves: Int { state.withLock { $0.saves } }

    func access(_ kind: CalendarKind) -> NativeAccess { state.withLock { $0.mishap == .denied ? $0.asked == 0 ? .notAsked : .denied("Zeus may not use Calendar.") : .allowed } }
    func requestAccess(_ kind: CalendarKind) async -> NativeAccess { state.withLock { $0.asked += 1 }; return access(kind) }
    func calendars(_ kind: CalendarKind) -> [CalendarInfo] { kind == .events ? [Self.work, Self.home, Self.club, Self.otherClub, Self.holidays] : Self.lists }
    func events(from: Date, to: Date) -> [EventRecord] { events.filter { $0.start < to && $0.end >= from } }
    func event(id: String, occurrence: Date?) -> EventRecord? { events.first { $0.id == id && (occurrence == nil || $0.occurrence == occurrence) } }

    func save(_ event: EventRecord, scope: EventScope) throws -> String {
        try state.withLock { state in
            state.saves += 1
            var event = event
            if event.id.isEmpty { event.id = "event-\(state.saves)" }
            if state.mishap == .notSaved { return event.id }
            if state.mishap == .changedOnSaving { event.start += 3_600; event.end += 3_600 }
            if event.isRecurring { event.occurrence = event.start }
            state.events = state.events.filter { $0.id != event.id } + [event]
            if state.mishap == .lostAnswer { state.mishap = .none; throw NativeFailure.uncertain("Calendar did not answer.") }
            return event.id
        }
    }

    func reminders() async -> [ReminderRecord] { savedReminders }
    func reminder(id: String) -> ReminderRecord? { savedReminders.first { $0.id == id } }
    func save(_ reminder: ReminderRecord) throws -> String {
        state.withLock { state in
            state.saves += 1
            var reminder = reminder
            if reminder.id.isEmpty { reminder.id = "reminder-\(state.saves)" }
            if state.mishap != .notSaved { state.reminders = state.reminders.filter { $0.id != reminder.id } + [reminder] }
            return reminder.id
        }
    }
}

struct FakeContacts: ContactStoring {
    var people: [ContactRecord] = []
    var isDenied = false
    func access() -> NativeAccess { isDenied ? .denied("Zeus may not use Contacts.") : .allowed }
    func requestAccess() async -> NativeAccess { access() }
    func contacts(matching name: String) -> [ContactRecord] { people.filter { $0.name.localizedCaseInsensitiveContains(name) } }
}

final class FakeMail: MailDrafting {
    struct State { var drafts: [String: MailDraft] = [:]; var made = 0 }
    let state = Mutex(State())
    let mishap: Mishap
    init(_ mishap: Mishap = .none) { self.mishap = mishap }
    var drafts: [MailDraft] { state.withLock { Array($0.drafts.values) } }

    func access() -> NativeAccess { mishap == .denied ? .denied("Zeus may not control Mail.") : .allowed }
    func requestAccess() async -> NativeAccess { access() }

    func create(_ draft: MailDraft) async throws -> String {
        let id = state.withLock { state in
            state.made += 1
            state.drafts["\(state.made)"] = kept(draft)
            return "\(state.made)"
        }
        if mishap == .lostAnswer { throw NativeFailure.uncertain("Mail did not answer.") }
        return id
    }
    func update(_ id: String, to draft: MailDraft, adding attachments: [String]) async throws { state.withLock { $0.drafts[id] = kept(draft) } }
    func draft(_ id: String) async throws -> MailDraft? { state.withLock { $0.drafts[id] } }

    private func kept(_ draft: MailDraft) -> MailDraft {
        var draft = draft
        draft.attachments = draft.attachments?.map { ($0 as NSString).lastPathComponent }
        // Mail can put one of its own suggestions in place of an address.
        if mishap == .changedOnSaving { draft.to = ["someone.else@example.com"] }
        return draft
    }
}

/// A folder that is gone after the test, with a Trash of its own.
struct TestFolder {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("zeus-files-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url.appendingPathComponent("Trash"), withIntermediateDirectories: true)
    }
    func remove() { try? FileManager.default.removeItem(at: url) }
    var trash: @Sendable (URL) throws -> Void { Self.trash(in: url) }
    /// As in the real one, a second file with the same name gets another.
    static func trash(in folder: URL) -> @Sendable (URL) throws -> Void {
        { file in
            let place = folder.appendingPathComponent("Trash/\(file.lastPathComponent)")
            let isTaken = FileManager.default.fileExists(atPath: place.path)
            try FileManager.default.moveItem(at: file, to: isTaken ? place.deletingLastPathComponent().appendingPathComponent(FilePolicy.freeName(for: place)) : place)
        }
    }
    func path(_ name: String) -> String { url.appendingPathComponent(name).path }
    func text(_ name: String) -> String? { try? String(contentsOfFile: path(name), encoding: .utf8) }
    func names(_ folder: String = "") -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: path(folder))) ?? []).filter { $0 != "Trash" }.sorted() }

    @discardableResult func write(_ name: String, _ text: String = "text") throws -> String {
        try FileManager.default.createDirectory(at: url.appendingPathComponent(name).deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(toFile: path(name), atomically: true, encoding: .utf8)
        return path(name)
    }

    @discardableResult func fixture(_ name: String) throws -> String {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/Documents/\(name)")
        try FileManager.default.copyItem(at: source, to: url.appendingPathComponent(name))
        return path(name)
    }
}
