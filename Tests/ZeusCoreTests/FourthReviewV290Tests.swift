import Foundation
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop

struct FourthReviewV290Tests {
    private let new = DesktopAction.hotkey(keys: ["cmd", "n"])

    // MARK: - New documents

    @Test func afterATakeoverADocumentIsMadeAgain() {
        var check = EmptyNewDocument()
        check.record(new, app: "a", window: 1)
        check.forget()
        #expect(check.verdict(on: new, app: "a", window: 3, request: "") == nil)
    }

    @Test func anotherWindowIsNotTheNewDocument() {
        var check = EmptyNewDocument()
        check.record(new, app: "a", window: 1)
        check.record(.hotkey(keys: ["cmd", "b"]), app: "a", window: 2)
        #expect(check.verdict(on: new, app: "a", window: 3, request: "") == nil)
        #expect(check.verdict(on: new, app: "a", window: 2, request: "") == .startsOver)
    }

    @Test func oneDocumentForEachIsSeveral() {
        func verdict(_ request: String) -> EmptyNewDocument.Verdict? {
            var check = EmptyNewDocument()
            check.record(new, app: "a", window: 1)
            return check.verdict(on: new, app: "a", window: 2, request: request)
        }
        #expect(verdict("Make a new document for Alice and a new document for Bob") == nil)
        #expect(verdict("Make a new document\nMake a new document") == .alreadyThere, "The same request, given twice")
    }

    @Test func theSessionForgetsWhenThePersonTakesOver() async throws {
        let session = SessionBox()
        var run = ScriptedRun(goal: "Make a new document and turn on Bold", app: "com.apple.TextEdit")
        let window = SessionBox.Counter()
        run.windowNow = { window.value }
        run.onSession = { made in session.set(made) }
        run.driver = CountsNew { count in
            window.add()
            if count == 1 { Task { await session.get()?.pause(reason: "test") } }
        }
        _ = try await run.start([.keys(["cmd", "n"]), .longWait, .keys(["cmd", "n"]), .done("Done.")])
        #expect(window.value == 3, "The person may be in a document of their own now")
    }

    // MARK: - Menus

    @Test func aClickedCommandIsAlsoRecognised() {
        let wrap = AppMenuCommand(path: ["Format", "Wrap to Page"], keys: ["cmd", "shift", "w"])
        let click = DesktopAction.click(target: .elementID(1), button: .left, clicks: 1)
        #expect(AppMenu.command(for: click, label: "Wrap to Page", in: [wrap]) == wrap)
        #expect(AppMenu.command(for: click, label: "", in: [wrap]) == nil && AppMenu.command(for: click, label: "Wrap", in: [wrap]) == nil)
    }

    @Test func theMenusAreReadAgainAfterAClickInThem() async throws {
        let item = UIElementSummary(elementID: 1, role: "AXMenuItem", title: "Wrap to Page", frameX: 300, frameY: 300, frameWidth: 100, frameHeight: 20, normalizedCenterX: 350, normalizedCenterY: 310)
        let reads = SessionBox.Counter()
        var run = ScriptedRun(goal: "Turn on Wrap to Page", elements: [item])
        run.menuNow = { reads.add(); return [AppMenuCommand(path: ["Format", reads.value == 2 ? "Wrap to Page" : "Wrap to Window"], keys: ["cmd", "shift", "w"])] }
        let outcome = try await run.start([.click, .wait, .done("Wrap to Page is on.")])
        #expect(outcome.memorySections.dropFirst().first??.contains("[DONE]") == true, "\(outcome.memorySections)")
    }

    // MARK: - Names

    @Test(arguments: [("Book a table at \"The Inn at Little Washington\" for 4 people", "The Inn at Little Washington"),
                      ("Book a table at The Inn at Little Washington for 4 people", "Little Washington"), ("Book a table at \"Dinner at Eight\", sorry, at Bistro Blue", "Bistro Blue")])
    func aPlaceWithAtInItsNameIsRead(request: String, place: String) { #expect(OrderPlace.asked(in: [request]) == place) }

    @Test func aNameWithNotInItCanBeReplaced() {
        func check(_ shown: String, _ correction: String) -> SavedEntryCheck.Result {
            SavedEntryCheck.check(request: "Add an event called \"Do Not Disturb\" at 16:00", corrections: [correction], typed: [], shown: [shown], bundleID: "com.apple.iCal")
        }
        #expect(check("Focus. Starts at 16:00.", "rename \"Do Not Disturb\" to \"Focus\"") == .right)
        #expect(check("Do Not Disturb. Starts at 16:00.", "do not rename \"Do Not Disturb\" to \"Focus\"") == .right)
    }

    @Test func appsThatAreNotTheOneAskedForStayClosed() throws {
        func closest(_ app: String) -> String? { CoreGraphicsInputDriver.closestAppName(to: "Paintbox", among: [app]) }
        #expect(closest("Paintbox Update") == nil && closest("Paintbox Remove") == nil && closest("Paintbox Pro") == "Paintbox Pro")

        let files = FileManager.default, root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        func add(_ folder: String, id: String) throws {
            let contents = root.appendingPathComponent("\(folder)/Acmezeus Editor.app/Contents")
            try files.createDirectory(at: contents, withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id], format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
        }
        func found(_ folders: String...) -> URL? {
            CoreGraphicsInputDriver.closestInstalledApp(to: "Acmezeus", environment: ["ZEUS_EXTRA_APP_DIRS": folders.map { root.appendingPathComponent($0).path }.joined(separator: ":")])
        }
        try add("one", id: "test.a"); try add("two", id: "test.b"); try add("three", id: "test.a")
        #expect(found("one") != nil && found("one", "three") != nil, "Two copies of one app")
        #expect(found("one", "two") == nil, "Two different apps")
    }
}

private final class SessionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var session: AgentSession?
    func set(_ new: AgentSession) { lock.withLock { session = new } }
    func get() -> AgentSession? { lock.withLock { session } }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count: UInt32 = 1
        var value: UInt32 { lock.withLock { count } }
        func add() { lock.withLock { count += 1 } }
    }
}

private actor CountsNew: DesktopInputDriver {
    private let base = DryRunInputDriver()
    private let made: @Sendable (Int) -> Void
    private var count = 0
    init(_ made: @escaping @Sendable (Int) -> Void) { self.made = made }
    func hotkey(_ keys: [String]) async throws { if keys.contains("n") { count += 1; made(count) } }
    func typeText(_ text: String, submit: Bool) async throws { try await base.typeText(text, submit: submit) }
    func click(at point: CGPoint, button: MouseButton, clicks: Int) async throws { try await base.click(at: point, button: button, clicks: clicks) }
    func move(to point: CGPoint) async throws { try await base.move(to: point) }
    func holdMouse(button: MouseButton) async throws { try await base.holdMouse(button: button) }
    func releaseMouse(button: MouseButton) async throws { try await base.releaseMouse(button: button) }
    func drag(from start: CGPoint, to end: CGPoint) async throws { try await base.drag(from: start, to: end) }
    func scroll(at point: CGPoint?, deltaX: Double, deltaY: Double) async throws { try await base.scroll(at: point, deltaX: deltaX, deltaY: deltaY) }
    func openApp(_ name: String) async throws { try await base.openApp(name) }
    func openURL(_ urlString: String) async throws { try await base.openURL(urlString) }
    func spotlight(_ query: String) async throws { try await base.spotlight(query) }
    func pasteText(_ text: String) async throws { try await base.pasteText(text) }
}
