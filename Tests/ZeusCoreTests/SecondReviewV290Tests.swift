import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop

/// The second review of 2.9.0, each point with what must keep working.
@Suite("Second review of 2.9.0")
struct SecondReviewV290Tests {
    // MARK: - Forms

    @Test func returnFromTheNextFieldIsHeldAsWell() async throws {
        let field = Mutex("First name")
        let form = ["First name: Ana", "Last name: empty", "City: empty", "Phone: empty", "Notes: empty"]
        func run(_ next: String, _ second: ScriptedCall) async throws -> [String] {
            field.withLock { $0 = "First name" }
            var run = ScriptedRun(goal: "Fill in the form", page: { _ in WindowText(fields: form) }, onHint: { if $0.contains("Return can send") { field.withLock { $0 = next } } })
            run.focusedRole = "AXTextField"
            run.focusedLabelNow = { field.withLock { $0 } }
            return try await run.start([.write("Ana"), second, .done("Done.")]).operations
        }
        func sent(_ operations: [String]) -> Bool { operations.contains { $0.hasSuffix("submit:true)") || $0.hasPrefix("hotkey") } }
        let other = try await run("Last name", .write("Pop"))
        #expect(!sent(other), "Another field is no second try: \(other)")
        #expect(sent(try await run("First name", .keys(["return"]))), "The same field is")
    }

    // MARK: - Interrupted text

    @Test func interruptedTextIsNeitherLearnedNorNamed() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let session = Mutex<AgentSession?>(nil)
        let button = UIElementSummary(elementID: 1, role: "AXButton", title: "Create Project Falcon", frameX: 300, frameY: 300, frameWidth: 100, frameHeight: 20, normalizedCenterX: 350, normalizedCenterY: 310)
        var run = ScriptedRun(goal: "Create the project \"Project Falcon\"", elements: [button], memory: SelfLearningStore(memoryURL: url))
        run.driver = InterruptedDriver { await session.withLock { $0 }?.pause(reason: "test") }
        run.onSession = { made in session.withLock { $0 = made } }
        _ = try await run.start([.type("Project Falcon"), .click, .done("Created.")])
        let kept = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        #expect(!kept.contains("Create Project Falcon"), "\(kept)")
    }

    // MARK: - Names

    @Test func resolveIsAProgramAndAWord() {
        func names(_ request: String) -> [String] { AppGuides.guides(bundleID: "com.apple.finder", windowTitle: "", request: request).map(\.name) }
        for request in ["Start Resolve and export the video", "launch resolve", "Cut the clip in Resolve", "Open the project, Resolve is installed"] { #expect(names(request).contains("DaVinci Resolve"), "\(request)") }
        for request in ["resolve the merge conflict", "Resolve the merge conflict", "Try to resolve this bug", "click Resolve Conflicts"] { #expect(!names(request).contains("DaVinci Resolve"), "\(request)") }
    }

    @Test func aNamedButtonOutOfViewIsNoTarget() {
        func button(_ hidden: Bool) -> UIElementSummary {
            UIElementSummary(elementID: 1, role: "AXButton", title: "Save", frameX: 100, frameY: 710, frameWidth: 100, frameHeight: 20, normalizedCenterX: 150, normalizedCenterY: 720, isOutOfView: hidden)
        }
        func check(_ hidden: Bool) -> NamedClick.Verdict { NamedClick.check(name: "Save", at: CGPoint(x: 150, y: 690), in: [button(hidden)], screenWidth: 1000) { _ in nil } }
        #expect(check(true) == .keep && check(false) == .move(button(false)))
    }

    // MARK: - Mail

    @Test func aSubjectCountsAsTypedInAnyForm() {
        func missing(_ subject: String, _ entered: [String]) -> String? {
            MailDraftCheck.unwritten(goal: "Create a draft in Mail to ana@example.test with subject \"\(subject)\"", corrections: [], entered: entered, hasAttachment: false, isInFront: true)
        }
        #expect(missing("Report%20Q1", ["ana@example.test", "Report%20Q1"]) == nil)
        #expect(missing("Report Q1", ["mailto:ana@example.test?subject=Report%20Q1"]) == nil)
        #expect(missing("Report Q1", ["ana@example.test", "Report", " Q1"]) == nil)
        #expect(missing("Report Q1", ["ana@example.test", "Report"]) != nil)
    }

    // MARK: - Bookings

    @Test func aQuotedNameOrdersNothing() {
        #expect(OrderCheck.isAccountEnough(["Register an account named \"Book Club\""]) && !OrderCheck.isAccountEnough(["Register an account and book a table"]))
    }

    @Test func onlyTheAccountIsLeftOut() {
        func status(_ text: String) -> OrderOutcome.Status { OrderOutcome([[text]], isAccountEnough: false).status }
        for text in ["Your order was completed successfully using your account", "Account created and booking confirmed", "Your booking is confirmed and was added to your profile"] { #expect(status(text) == .confirmed, "\(text)") }
        for text in ["Your account for bookings was successfully created", "Successfully created your account", "You are now registered", "Registration confirmed", "Login successful"] { #expect(status(text) != .confirmed, "\(text)") }
    }

    @Test(arguments: [("Book a table at Bistro Red, no, at Bistro Blue instead, for 4 people at 19:00", "Bistro Blue"), ("Book a table at Bistro Red, sorry, at Bistro Blue", "Bistro Blue"),
                      ("Book a table at Bistro Red, no, at 20:00", "Bistro Red"), ("Book a table at Bistro Red, not at Bistro Blue", "Bistro Red"), ("Book a table at 19:00 at Bistro Red", "Bistro Red"),
                      ("Book a table at Bistro Red for Ana from Accounting", "Bistro Red"), ("Book a table at Bistro Red at Main Street", "Bistro Red")])
    func theLastWordAboutThePlaceCounts(request: String, place: String) { #expect(OrderPlace.asked(in: [request]) == place, "\(request)") }

    // MARK: - Entries

    @Test(arguments: ["rename it to Checkup", "call it Checkup instead", "change the title to Checkup, please", "rename the event to Checkup"])
    func aNewNameWithoutQuotesCounts(correction: String) {
        func check(_ shown: String) -> SavedEntryCheck.Result {
            SavedEntryCheck.check(request: "Add an event called \"Dentist\" at 16:00", corrections: [correction], typed: [], shown: [shown], bundleID: "com.apple.iCal")
        }
        #expect(check("Checkup. Starts at 16:00.") == .right && check("Dentist. Starts at 16:00.") != .right, "\(correction)")
    }

    // MARK: - Files and documents

    @Test func aFileThatIsCalledUntitledIsSaved() async throws {
        func saves(_ isFile: Bool) async throws -> Bool {
            var run = ScriptedRun(goal: "Fix the typo in the open document", app: "com.apple.TextEdit", title: "Untitled")
            run.showsAFile = isFile
            return try await run.start([.keys(["cmd", "s"]), .done("Fixed.")]).operations.contains { $0.contains("cmd") }
        }
        #expect(try await saves(true))
        #expect(try await !saves(false))
        #expect(AccessibilityInspector.isOwnFile("file:///Users/a/Documents/Untitled.txt"))
        #expect(!AccessibilityInspector.isOwnFile("file:///Users/a/Library/Autosave%20Information/Unsaved%20TextEdit%20Document.rtf") && !AccessibilityInspector.isOwnFile("https://example.com/a"))
    }

    @Test func aDocumentIsNamedByItsWholeName() throws {
        func context(_ title: String) -> WindowContextSnapshot { WindowContextSnapshot(frontmostAppName: "Editor", frontmostBundleID: "com.example.editor", windowTitle: title, focusedRole: "AXTextArea") }
        func learn(_ goal: String, in title: String) -> LearnedWorkflow? {
            LearnedWorkflow.learn(from: [LearnedWorkflow.Done.keys(["cmd", "a"]), .keys(["cmd", "b"])].map { ($0, LearnedWorkflow.Place(context(title))) }, goal: goal)
        }
        func next(_ workflow: LearnedWorkflow, _ goal: String, in title: String) -> WorkflowReplay.Next {
            var replay = WorkflowReplay(workflow: workflow, goal: goal)
            return replay.next(elements: [], context: context(title), isInFront: { _ in false })
        }
        let goal = "Make the text in the Annual Budget document bold"
        let workflow = try #require(learn(goal, in: "Annual Budget.rtf"))
        #expect(next(workflow, goal, in: "Budget.rtf") == .wait && next(workflow, goal, in: "annual budget.rtf") == .act(.hotkey(keys: ["cmd", "a"])))
        #expect(learn(goal, in: "Budget.rtf") == nil, "That was not the document that was named")
    }

    // MARK: - Menus, windows and apps

    @Test func onlyTheCommandThatWasFoundIsPressed() {
        let deeper = AppMenuCommand(path: ["File", "Export", "PDF"]), exact = AppMenuCommand(path: ["File", "PDF…"])
        #expect(AppMenu.exact("File > PDF…", in: [deeper]) == nil && AppMenu.exact("File > PDF…", in: [deeper, exact]) == exact)
        #expect(AppMenu.exact("File > PDF…", in: [AppMenuCommand(path: ["File", "PDF…"], isEnabled: false)]) == nil)
    }

    @Test func onlyTheCheckedWindowIsScrolled() {
        let frame = CGRect(x: 10, y: 20, width: 900, height: 700)
        let expected = WindowContextSnapshot(frontmostBundleID: "com.apple.Safari", windowTitle: "Sign up form")
        func isExpected(_ title: String, _ now: CGRect) -> Bool { WebPageControls.isExpected(title: title, frame: now, expected: expected, expectedFrame: frame) }
        #expect(isExpected("Sign up form", frame) && !isExpected("Bank account", frame) && !isExpected("Sign up form", frame.offsetBy(dx: 40, dy: 0)))
    }

    @Test func aShortNameLeadsToOneApp() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["Acmezeus Editor.app", "Spacedzeus Tool .app"] { try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true) }
        func app(_ name: String) -> String? { CoreGraphicsInputDriver.closestInstalledApp(to: name, environment: ["ZEUS_EXTRA_APP_DIRS": root.path])?.path }
        #expect(app("Acmezeus") == root.appendingPathComponent("Acmezeus Editor.app").path)
        #expect(app("Spacedzeus Tool") == root.appendingPathComponent("Spacedzeus Tool .app").path, "Opened as it is, not looked up again")
    }
}

/// The person pauses while the text is being typed.
private actor InterruptedDriver: DesktopInputDriver {
    private let base = DryRunInputDriver()
    private let interrupt: @Sendable () async -> Void
    private var isFirst = true
    init(_ interrupt: @escaping @Sendable () async -> Void) { self.interrupt = interrupt }
    func typeText(_ text: String, submit: Bool) async throws {
        guard isFirst else { return }
        isFirst = false
        Task { await interrupt() }
        try await Task.sleep(for: .seconds(2))
    }
    func click(at point: CGPoint, button: MouseButton, clicks: Int) async throws { try await base.click(at: point, button: button, clicks: clicks) }
    func move(to point: CGPoint) async throws { try await base.move(to: point) }
    func holdMouse(button: MouseButton) async throws { try await base.holdMouse(button: button) }
    func releaseMouse(button: MouseButton) async throws { try await base.releaseMouse(button: button) }
    func drag(from start: CGPoint, to end: CGPoint) async throws { try await base.drag(from: start, to: end) }
    func scroll(at point: CGPoint?, deltaX: Double, deltaY: Double) async throws { try await base.scroll(at: point, deltaX: deltaX, deltaY: deltaY) }
    func hotkey(_ keys: [String]) async throws { try await base.hotkey(keys) }
    func openApp(_ name: String) async throws { try await base.openApp(name) }
    func openURL(_ urlString: String) async throws { try await base.openURL(urlString) }
    func spotlight(_ query: String) async throws { try await base.spotlight(query) }
    func pasteText(_ text: String) async throws { try await base.pasteText(text) }
}
