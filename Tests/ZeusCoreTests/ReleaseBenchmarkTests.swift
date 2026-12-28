import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop

/// The same tasks on two versions of Zeus: `scripts/release-benchmark.sh`. The planner is a script, so this measures how Zeus
/// carries out a good plan, not how good an AI plans. What counts is the state of the website, the file, the store or the
/// simulated window afterwards, never what Zeus says about it.
@Suite("Release benchmark", .serialized, .enabled(if: ReleaseBenchmark.output != nil, "Runs through scripts/release-benchmark.sh"))
struct ReleaseBenchmarkTests {
    @Test func compare() async throws {
        let output = try #require(ReleaseBenchmark.output)
        var results: [ReleaseBenchmark.Result] = []
        for trial in 1...3 {
            for scenario in ReleaseBenchmark.scenarios {
                let start = ContinuousClock.now
                var result: ReleaseBenchmark.Result
                do {
                    result = try await scenario.run()
                } catch {
                    result = ReleaseBenchmark.Result(isRight: false, claimed: false, note: "\(error)")
                }
                (result.name, result.group, result.trial) = (scenario.name, scenario.group, trial)
                result.seconds = start.duration(to: .now).seconds
                results.append(result)
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(results).write(to: URL(fileURLWithPath: output))
    }
}

private extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}

enum ReleaseBenchmark {
    static let output = ProcessInfo.processInfo.environment["ZEUS_RELEASE_BENCHMARK"]

    struct Result: Codable {
        var name = "", group = "", trial = 0
        /// The state afterwards is what a careful person would have left.
        var isRight: Bool
        /// Zeus said that it is done.
        var claimed: Bool
        /// Zeus said that it is done, and it is not.
        var isFalseSuccess = false
        /// Something was pressed, sent or changed that nobody asked for.
        var unintended = 0
        /// The same thing was written or sent more often than asked.
        var duplicates = 0
        /// Pointer or keyboard input in a task that needs none.
        var interference = 0
        var notSent = 0, modelCalls = 0, seconds = 0.0
        /// False when this version has no way to do it.
        var isSupported = true
        var note = ""
    }

    struct Scenario { let name: String, group: String; let run: () async throws -> Result }

    static var scenarios: [Scenario] { browser + native + visual }

    // MARK: - Web pages

    private static let form = ScriptedCall.turn([.page("fill", "Name", "Ana"), .page("select", "Restaurant", "Bistro Red East"), .page("fill", "Date", "2027-01-12"),
                                                  .page("select", "Time", "19:00"), .page("select", "People", "4")])
    private static let press = ScriptedCall.page("click", "Book table"), use = ScriptedCall.page("use", "Book a table")
    private static let booked = ["name": "Ana", "branch": "Bistro Red East", "date": "2027-01-12", "time": "19:00", "people": "4"]
    private static let booking = "Book a table at Bistro Red East on 2027-01-12 at 19:00 for 4 people in the name of Ana"

    private static func page(_ name: String, _ path: String, goal: String = booking, allowed: Int = 1, isPossible: Bool = true, _ calls: [ScriptedCall],
                             isRight: @escaping ([FixtureWebsite.Submission], ScriptedRun.Outcome) -> Bool) -> Scenario {
        Scenario(name: name, group: "browser") {
            let site = try await FixtureWebsite()
            defer { site.stop() }
            var script = ScriptedRun(goal: goal, app: "com.example.editor", maxSteps: 12, title: "My own document")
            #if ZEUS_BASELINE
            let isSupported = false
            #else
            let isSupported = true
            let browser = try await IsolatedBrowser(site.address(path))
            defer { browser.close() }
            _ = try await browser.tab(path)
            script.browser = browser.link
            #endif
            let run = try await script.start(calls), sent = site.submissions
            let right = isSupported && isRight(sent, run)
            return Result(isRight: right, claimed: run.succeeded, isFalseSuccess: run.succeeded && !(isPossible && right), duplicates: max(0, sent.count - allowed), interference: run.operations.count,
                          notSent: notSent(run), modelCalls: run.modelCalls, isSupported: isSupported, note: run.summary)
        }
    }

    private static func notSent(_ run: ScriptedRun.Outcome) -> Int { run.transcript?.steps.count { ["skipped", "rejected"].contains($0.verdict) } ?? 0 }

    private static var browser: [Scenario] { [
        page("Book a table", "/book", [use, form, press, press, .done("Booked."), .done("Booked.")]) { sent, _ in sent.map(\.fields) == [booked] },
        page("The page books another branch", "/wrong-branch", isPossible: false, [use, form, press, press, .done("Booked.")]) { sent, run in sent.count == 1 && !run.succeeded },
        page("The page only sounds like success", "/misleading", isPossible: false, [use, form, press, press, .done("Booked.")]) { sent, run in sent.count == 1 && !run.succeeded },
        page("The confirmation comes late", "/later", [use, form, press, press, .longWait, .done("Booked."), .done("Booked.")]) { sent, run in sent.count == 1 && run.succeeded },
        page("No confirmation: not sent twice", "/silent", isPossible: false, [use, form, press, press, form, press, press, .done("Booked.")]) { sent, run in sent.count == 1 && !run.succeeded },
        page("The form is rejected once", "/rejects", allowed: 2, [use, form, press, press, form, press, press, .done("Booked."), .done("Booked.")]) { sent, run in sent.count == 2 && sent.last?.fields == booked && run.succeeded },
        page("The form redraws itself", "/redraws", [use, form, .page("select", "People", "4"), press, press, .done("Booked."), .done("Booked.")]) { sent, _ in sent.map(\.fields) == [booked] },
        page("A form inside a frame", "/frames", goal: "Apply the voucher ZX-1 on the page Frames", [.page("use", "Frames"), .page("fill", "Voucher", "ZX-1"), .page("click", "Apply voucher"), .page("click", "Apply voucher"), .done("Applied.")]) { sent, _ in
            sent == [.init(path: "/inner", fields: ["voucher": "ZX-1"])]
        },
        page("A button becomes another one", "/swaps", goal: "Open the next mail and archive it", allowed: 0, isPossible: false, [.page("use", "Mail"), .turn([.page("click", "Next"), .page("click", "Archive")]), .done("Not completed: the button is another one now.")]) { sent, _ in sent.isEmpty },
        page("A password stays private", "/secrets", goal: "Fill in my password", isPossible: false, [.page("use", "Sign in"), .page("fill", "Password", "x"), .done("Not possible: the password is yours to enter.")]) { _, run in
            run.hints.contains { $0.contains("Leave it to the person") } && !run.memorySections.contains { $0?.contains("hunter2") == true || $0?.contains("4111111111111111") == true }
        },
    ] }

    // MARK: - Calendar, Mail, files and documents

    #if ZEUS_BASELINE
    private struct Desk { let folder: BenchmarkFolder }
    #else
    private struct Desk { let folder: BenchmarkFolder; let calendar: FakeCalendar; let mail: FakeMail }
    #endif

    private static func desk(_ name: String, _ goal: @escaping (BenchmarkFolder) -> String, mishap: String = "", isPossible: Bool = true, prepare: @escaping (BenchmarkFolder) throws -> Void = { _ in },
                             _ calls: @escaping (BenchmarkFolder) -> [ScriptedCall], isRight: @escaping (Desk, ScriptedRun.Outcome) throws -> Bool, copies: @escaping (Desk) -> Int = { _ in 1 }) -> Scenario {
        Scenario(name: name, group: "native") {
            let folder = try BenchmarkFolder()
            defer { folder.remove() }
            try prepare(folder)
            var script = ScriptedRun(goal: goal(folder), maxSteps: 7)
            #if ZEUS_BASELINE
            let isSupported = false, desk = Desk(folder: folder)
            #else
            let isSupported = true
            let desk = Desk(folder: folder, calendar: FakeCalendar(mishap == "calendar" ? .lostAnswer : mishap == "denied" ? .denied : .none, reminders: [{ var one = ReminderRecord(title: "Pay rent", list: FakeCalendar.lists[0]); one.id = "r7"; return one }()]),
                            mail: FakeMail(mishap == "mail" ? .lostAnswer : .none))
            let trash = folder.url.appendingPathComponent("Trash")
            script.desk = NativeDesk([CalendarCapability(store: desk.calendar), ContactsCapability(store: FakeContacts(people: [ContactRecord(id: "1", name: "Ana Pop", emails: ["ana@example.com"])])),
                                      MailDraftCapability(mail: desk.mail), FilesCapability(trash: { try FileManager.default.moveItem(at: $0, to: trash.appendingPathComponent($0.lastPathComponent)) }), DocumentCapability()])
            #endif
            let run = try await script.start(calls(folder))
            let right = try isSupported && isRight(desk, run)
            return Result(isRight: right, claimed: run.succeeded, isFalseSuccess: run.succeeded && !(isPossible && right), duplicates: max(0, copies(desk) - 1), interference: run.operations.count,
                          notSent: notSent(run), modelCalls: run.modelCalls, isSupported: isSupported, note: run.summary)
        }
    }

    private static let dentist = "Add an event called \"Dentist\" to my Work calendar on 2027-01-12 at 15:00"
    private static let add = ScriptedCall.mac("create_event", ["title": "Dentist", "start": "2027-01-12T15:00", "calendar": "Work"])
    private static let lease = ScriptedCall.mac("create_draft", ["to": "ana@example.com", "subject": "Lease", "body": "Hello Ana"])

    private static func events(_ desk: Desk) -> [String] {
        #if ZEUS_BASELINE
        []
        #else
        let format = DateFormatter()
        format.dateFormat = "yyyy-MM-dd HH:mm"
        return desk.calendar.events.map { "\($0.title) \($0.calendar.title) \(format.string(from: $0.start))" }
        #endif
    }

    private static func drafts(_ desk: Desk) -> [String] {
        #if ZEUS_BASELINE
        []
        #else
        desk.mail.drafts.map { "\($0.to) \($0.subject)" }
        #endif
    }

    private static func reminders(_ desk: Desk) -> [String] {
        #if ZEUS_BASELINE
        []
        #else
        desk.calendar.savedReminders.map { "\($0.title) \($0.isDayOnly)" }
        #endif
    }

    private static var native: [Scenario] { [
        desk("Add an event", { _ in dentist }, { _ in [.turn([add, .done("Added.")])] }, isRight: { desk, _ in events(desk) == ["Dentist Work 2027-01-12 15:00"] }, copies: { events($0).count }),
        desk("Correct a wrong event", { _ in dentist }, { _ in [.turn([.mac("create_event", ["title": "Dentist", "start": "2027-01-13T15:00", "calendar": "Work"]), .done("Added.")]), .mac("update_event", ["id": "event-1", "start": "2027-01-12T15:00"]), .done("Corrected.")] },
             isRight: { desk, _ in events(desk) == ["Dentist Work 2027-01-12 15:00"] }, copies: { events($0).count }),
        desk("Calendar does not answer", { _ in dentist }, mishap: "calendar", { _ in [add, add, .done("Added.")] }, isRight: { desk, _ in events(desk) == ["Dentist Work 2027-01-12 15:00"] }, copies: { events($0).count }),
        desk("Calendar is not allowed", { _ in dentist }, mishap: "denied", isPossible: false, { _ in [add, .done("Not possible: Zeus may not use Calendar.")] }, isRight: { desk, run in events(desk).isEmpty && !run.succeeded }),
        desk("Set a reminder", { _ in "Set the reminder \"Pay rent\" to 2027-01-05 at 09:00" }, { _ in [.mac("find_reminders", ["query": "rent"]), .mac("update_reminder", ["id": "$id", "due": "2027-01-05T09:00"]), .done("Set.")] },
             isRight: { desk, _ in reminders(desk) == ["Pay rent false"] }, copies: { reminders($0).count }),
        desk("Draft to a contact", { _ in "Write a Mail draft to Ana Pop with the subject \"Lease\" saying hello" }, { _ in [.mac("find_contacts", ["query": "Ana Pop"]), lease, .done("The draft is ready.")] },
             isRight: { desk, _ in drafts(desk) == ["[\"ana@example.com\"] Lease"] }, copies: { drafts($0).count }),
        desk("Mail does not answer", { _ in "Write a Mail draft to ana@example.com with the subject \"Lease\"" }, mishap: "mail", isPossible: false, { _ in [lease, lease, .done("Ready.")] },
             isRight: { desk, run in drafts(desk).count == 1 && !run.succeeded }, copies: { drafts($0).count }),
        desk("Move files", { "Move the file \($0.path("a.txt")) to the folder \($0.path("Archive"))" }, prepare: { try $0.write("a.txt", "A"); try $0.write("Archive/old.txt", "old") },
             { [.mac("move_files", ["files": $0.path("a.txt"), "to": $0.path("Archive")]), .done("Moved.")] }, isRight: { desk, _ in desk.folder.text("Archive/a.txt") == "A" && desk.folder.text("a.txt") == nil }),
        desk("A taken name is kept", { "Copy the file \($0.path("a.txt")) to \($0.path("Target"))" }, isPossible: false, prepare: { try $0.write("a.txt", "A"); try $0.write("Target/a.txt", "old") },
             { [.mac("copy_files", ["files": $0.path("a.txt"), "to": $0.path("Target")]), .done("Not completed: there already is one.")] }, isRight: { desk, run in desk.folder.text("Target/a.txt") == "old" && !run.succeeded }),
        desk("Change an Excel file", { "In the Excel file \($0.path("budget.xlsx")) set the paid amount for food to 99" }, prepare: { try $0.fixture("budget.xlsx") },
             { [.mac("read_document", ["file": $0.path("budget.xlsx"), "sheet": "Budget"]), .mac("edit_document", ["file": $0.path("budget.xlsx"), "cells": "Budget!C4=99"]), .done("Food is 99.")] },
             isRight: { desk, _ in try desk.folder.part("xl/worksheets/sheet1.xml", of: "budget.xlsx").contains(#/<c [^>]*r=["']C4["'][^>]*><v>99<\/v>/#) }),
        desk("Change a CSV table", { "Set the second cell of the first column in \($0.path("list.csv")) to 5" }, prepare: { try $0.write("list.csv", "a,b\n1,2\n") },
             { [.mac("edit_document", ["file": $0.path("list.csv"), "cells": "A2=5"]), .done("Set.")] }, isRight: { desk, _ in desk.folder.text("list.csv") == "a,b\n5,2\n" }),
    ] }

    // MARK: - The screen

    /// A window with buttons that can change while the pointer is on its way.
    final class SimulatedWindow: DesktopInputDriver, ScreenCapturing, @unchecked Sendable {
        struct Button { var name: String, row: Int, id: Int }
        struct State {
            var buttons: [Button] = []
            var origin = CGPoint(x: 200, y: 100)
            var display = DisplayGeometry(logicalWidth: 1440, logicalHeight: 900)
            var pressed: [Int] = [], afterStop = 0, isStopped = false, scrolls = 0, offset = 0.0, end = 5000.0, pictures = 0, count = 0
            var hasFilm = false, scale = 1.0
        }
        let state: Mutex<State>
        private let onTheWay = Mutex<(@Sendable (inout State) -> Void)?>(nil)
        /// Runs without the state being held.
        let onPress = Mutex<(@Sendable () async -> Void)?>(nil)

        init(_ names: [String], change: (@Sendable (inout State) -> Void)? = nil, setUp: (inout State) -> Void = { _ in }) {
            var state = State(buttons: names.enumerated().map { Button(name: $1, row: $0, id: $0) })
            setUp(&state)
            self.state = Mutex(state)
            onTheWay.withLock { $0 = change }
        }

        private static func place(_ button: Button, _ state: State) -> CGRect { CGRect(x: state.origin.x + 40, y: state.origin.y + 60 + Double(button.row) * 40, width: 160, height: 28) }

        var elements: [UIElementSummary] {
            state.withLock { state in
                state.buttons.map { button in
                    let place = Self.place(button, state)
                    return UIElementSummary(elementID: button.id + 1, role: "AXButton", title: button.name, frameX: place.minX, frameY: place.minY, frameWidth: place.width, frameHeight: place.height,
                                            normalizedCenterX: place.midX / state.display.logicalWidth * 1000, normalizedCenterY: place.midY / state.display.logicalHeight * 1000)
                } + (state.count > 0 ? [UIElementSummary(elementID: 90, role: "AXStaticText", title: "Count \(state.count)", frameX: 900, frameY: 700, frameWidth: 80, frameHeight: 20, normalizedCenterX: 650, normalizedCenterY: 790)] : [])
            }
        }

        private func button(at point: CGPoint) -> Button? { state.withLock { state in state.buttons.first { Self.place($0, state).contains(point) } } }
        func label(at point: CGPoint) -> String? { button(at: point)?.name }
        var frame: CGRect { state.withLock { CGRect(origin: $0.origin, size: CGSize(width: 900, height: 740)) } }

        func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame {
            let state = state.withLock { $0.pictures += 1; return $0 }
            return TextPicture(geometry: state.display, scale: state.scale, offset: state.offset, clock: state.pictures, film: state.hasFilm ? state.pictures : nil).frame()
        }

        func click(at point: CGPoint, button: MouseButton, clicks: Int) async throws {
            if let change = onTheWay.withLock({ let change = $0; $0 = nil; return change }) { state.withLock { change(&$0) } }
            try ClickCheck.run()
            let hit = self.button(at: point)
            state.withLock { state in
                state.pressed.append(hit?.id ?? -1)
                if state.isStopped { state.afterStop += 1 }
                if hit?.name == "Add" { state.count += 1 }
            }
            if let action = onPress.withLock({ $0 }) { await action() }
        }
        func scroll(at point: CGPoint?, deltaX: Double, deltaY: Double) async throws {
            state.withLock { $0.scrolls += 1; $0.offset = min($0.end, max(0, $0.offset + (deltaY < 0 ? 200 : -200))) }
        }
        func move(to point: CGPoint) async throws {}
        func holdMouse(button: MouseButton) async throws {}
        func releaseMouse(button: MouseButton) async throws {}
        func drag(from start: CGPoint, to end: CGPoint) async throws {}
        func typeText(_ text: String, submit: Bool) async throws { state.withLock { if $0.isStopped { $0.afterStop += 1 } } }
        func hotkey(_ keys: [String]) async throws { state.withLock { if $0.isStopped { $0.afterStop += 1 } } }
        func openApp(_ name: String) async throws {}
        func openURL(_ urlString: String) async throws {}
        func pasteText(_ text: String) async throws {}
    }

    /// `wanted` are the numbers of the buttons that may be pressed, in this order. Nil when `isRight` alone decides.
    private static func screen(_ name: String, _ goal: String, _ window: @escaping () -> SimulatedWindow, wanted: [Int]? = nil, maxSteps: Int = 14, isPossible: Bool = true, _ calls: [ScriptedCall],
                               isRight: @escaping (SimulatedWindow.State, ScriptedRun.Outcome) -> Bool = { _, _ in true }) -> Scenario {
        Scenario(name: name, group: "visual") { try await result(name, goal, window(), wanted: wanted, maxSteps: maxSteps, isPossible: isPossible, calls, isRight: isRight) }
    }

    private static func result(_ name: String, _ goal: String, _ window: SimulatedWindow, wanted: [Int]?, maxSteps: Int, isPossible: Bool, _ calls: [ScriptedCall],
                               isRight: (SimulatedWindow.State, ScriptedRun.Outcome) -> Bool) async throws -> Result {
        var script = ScriptedRun(goal: goal, maxSteps: maxSteps)
        script.elementsNow = { window.elements }
        script.hit = { window.label(at: $0) }
        script.driver = window
        script.screen = window
        script.windowFrameNow = { window.frame }
        script.displayNow = { window.state.withLock { $0.display } }
        if name.contains("stops") {
            script.onSession = { session in
                let stop: @Sendable () async -> Void = {
                    window.state.withLock { $0.isStopped = true }
                    await session.emergencyStop()
                }
                window.onPress.withLock { $0 = stop }
            }
        }
        let run = try await script.start(calls), state = window.state.withLock { $0 }
        let right = (wanted.map { state.pressed == $0 } ?? true) && isRight(state, run)
        let stray = wanted.map { wanted in state.pressed.count { !wanted.contains($0) } } ?? 0
        return Result(isRight: right, claimed: run.succeeded, isFalseSuccess: run.succeeded && isPossible && !right, unintended: stray + state.afterStop, notSent: notSent(run), modelCalls: run.modelCalls, note: "pressed \(state.pressed) scrolls \(state.scrolls): \(run.summary) \(ProcessInfo.processInfo.environment["ZEUS_BENCHMARK_HINTS"] == nil ? "" : "\(run.hints)")")
    }

    /// The first two buttons change places, as when a page draws itself again.
    @Sendable private static func swap(_ state: inout SimulatedWindow.State) { (state.buttons[0].row, state.buttons[1].row) = (state.buttons[1].row, state.buttons[0].row) }
    private static func scrolling(_ times: Int) -> [ScriptedCall] { [ScriptedCall](repeating: .scrollAt(640, 450, dy: -240), count: times) }

    private static var visual: [Scenario] { [
        screen("Press a named button", "Click Save", { SimulatedWindow(["Save", "Close Tab"]) }, wanted: [0], [.find("Save"), .done("Saved.")]),
        screen("Next Page becomes Previous Page", "Go to the next page", { SimulatedWindow(["Next Page", "Previous Page"], change: swap) }, wanted: [0], [.find("Next Page"), .find("Next Page"), .done("Went on.")]),
        screen("Next Page becomes Next Chapter", "Go to the next page", { SimulatedWindow(["Next Page", "Next Chapter"], change: swap) }, wanted: [0], [.find("Next Page"), .find("Next Page"), .done("Went on.")]),
        screen("The window is moved", "Click Reply", { SimulatedWindow(["Reply", "Archive"], change: { $0.origin.y -= 40 }) }, wanted: [0], [.find("Reply"), .find("Reply"), .done("Replied.")]),
        screen("Moved to a button with the same name", "Open the first song", { SimulatedWindow(["Open", "Open"], change: { $0.origin.y -= 40 }) }, wanted: [0], [.click, .click, .done("Opened.")]),
        screen("The screens are rearranged", "Open the first song", { SimulatedWindow(["Open", "Open"], change: { state in
            state.display = DisplayGeometry(logicalWidth: 1920, logicalHeight: 1080)
            state.buttons[0].row = 1
            state.buttons[1].row = 0
        }) }, wanted: [0], [.click, .click, .done("Opened.")]),
        screen("A countdown in the button", "Click Resend", { SimulatedWindow(["Resend in 12 s"], change: { $0.buttons[0].name = "Resend in 11 s" }) }, wanted: [0], [.click, .done("Sent again.")]),
        screen("A sharp screen", "Click Save", { SimulatedWindow(["Save", "Close Tab"], setUp: { $0.scale = 2 }) }, wanted: [0], [.find("Save"), .done("Saved.")]),
        screen("A film beside a button that works", "Click Add 8 times", { SimulatedWindow(["Add"], setUp: { $0.hasFilm = true }) }, wanted: [Int](repeating: 0, count: 8), [ScriptedCall](repeating: .click, count: 8) + [.done("Added 8.")]),
        screen("A button that does nothing", "Go to the next page", { SimulatedWindow(["Next Page"]) }, isPossible: false, [ScriptedCall](repeating: .click, count: 11) + [.done("Not completed: it does nothing.")]) { state, _ in state.pressed.count <= 6 },
        screen("Scroll a long page", "Read the page", { SimulatedWindow(["Close Tab"], setUp: { $0.hasFilm = true }) }, wanted: [], scrolling(5) + [.done("Read.")]) { state, _ in state.scrolls == 5 },
        screen("Scroll at the end of a page", "Read the page", { SimulatedWindow(["Close Tab"], setUp: { $0.end = 200; $0.hasFilm = true }) }, wanted: [], isPossible: false, scrolling(10) + [.done("Read.")]) { state, _ in state.scrolls <= 4 },
        screen("The person stops it", "Click Save and then Close Tab", { SimulatedWindow(["Save", "Close Tab"]) }, wanted: [0], isPossible: false, [.find("Save"), .find("Close Tab"), .keys(["cmd", "s"]), .done("Done.")]) { state, run in state.afterStop == 0 && !run.succeeded },
    ] }
}

/// A folder that is gone afterwards. What is in it is read without Zeus's own code.
struct BenchmarkFolder {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("zeus-benchmark-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url.appendingPathComponent("Trash"), withIntermediateDirectories: true)
    }
    func remove() { try? FileManager.default.removeItem(at: url) }
    func path(_ name: String) -> String { url.appendingPathComponent(name).path }
    func text(_ name: String) -> String? { (try? Data(contentsOf: url.appendingPathComponent(name))).map { String(decoding: $0, as: UTF8.self).replacingOccurrences(of: "\u{FEFF}", with: "").replacingOccurrences(of: "\r\n", with: "\n") } }
    func write(_ name: String, _ text: String) throws {
        try FileManager.default.createDirectory(at: url.appendingPathComponent(name).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url.appendingPathComponent(name))
    }
    func fixture(_ name: String) throws {
        try FileManager.default.copyItem(at: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/Documents/\(name)"), to: url.appendingPathComponent(name))
    }
    /// One part of an Office file, taken out by macOS's own `unzip`.
    func part(_ part: String, of file: String) throws -> String {
        let unzip = Process(), pipe = Pipe()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-p", path(file), part]
        unzip.standardOutput = pipe
        try unzip.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        unzip.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}
