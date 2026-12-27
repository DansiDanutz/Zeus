import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop

@Suite("Learned workflows")
struct LearnedWorkflowTests {
    private static let goal = "In Editor make a new page called \"Plan\" and save"
    private let done: [LearnedWorkflow.Done] = [.keys(["cmd", "n"]), .click(role: "AXTextField", name: "Title"), .type("Plan", submit: false), .keys(["cmd", "s"])]

    private static func learn(_ done: [LearnedWorkflow.Done], _ goal: String = goal) -> LearnedWorkflow? {
        let place = LearnedWorkflow.Place(WindowContextSnapshot(frontmostBundleID: "com.example.editor", windowTitle: "Window", focusedRole: "AXTextField"))
        return LearnedWorkflow.learn(from: done.map { ($0, place) }, goal: goal)
    }

    private func store() -> SelfLearningStore {
        SelfLearningStore(memoryURL: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json"))
    }

    private static let title = UIElementSummary(elementID: 4, role: "AXTextField", title: "Title", frameX: 100, frameY: 100, frameWidth: 80, frameHeight: 20, normalizedCenterX: 100, normalizedCenterY: 100)

    @Test func theSameWayFitsAnotherTextInQuotes() throws {
        let workflow = try #require(Self.learn(done))
        let other = "In Editor make a new page  called “Budget” and save."
        #expect(workflow.fits(other))
        #expect(workflow.text(for: .quote(0), goal: other) == "Budget")
        #expect(!workflow.fits("In Editor make a new page called \"Plan\" and delete it"))
        #expect(!workflow.fits("In Notes make a new page called \"Plan\" and save"))
    }

    @Test func aQuoteIsTypedExactlyAsWritten() throws {
        let workflow = try #require(Self.learn(done))
        let other = "In Editor make a new page called \"Two  lines\nhere\"  and save"
        #expect(workflow.fits(other))
        #expect(workflow.text(for: .quote(0), goal: other) == "Two  lines\nhere")
    }

    @Test func aPlaceIsNotClickedAfterItsWindowClosed() async throws {
        let clicked = Mutex(0)
        func run(closes: Bool) async throws -> ScriptedRun.Outcome {
            let isClosed = Mutex(false)
            var run = ScriptedRun(goal: "Make a new page", elements: [Self.title])
            run.windowNow = { closes && isClosed.withLock { $0 } ? 10 : 9 }
            run.driver = SlowDriver { clicked.withLock { $0 += 1 }; isClosed.withLock { $0 = true } }
            return try await run.start([.turn([.fill(4, "a"), .namedClick(x: 700, y: 700, "page")]), .done("The page is there.")])
        }
        _ = try await run(closes: true)
        #expect(clicked.withLock { $0 } == 1)
        _ = try await run(closes: false)
        #expect(clicked.withLock { $0 } == 3)
    }

    @Test func quotedWordsThatNoStepTypesMustBeTheSame() throws {
        let goal = "In \"Editor\" write \"Plan\""
        let workflow = try #require(Self.learn(done, goal))
        #expect(workflow.fits("In \"Editor\" write \"Budget\""))
        #expect(!workflow.fits("In \"Notes\" write \"Plan\""))
    }

    @Test func nothingTypedIsKept() throws {
        let goal = "Write secretphrase into the page"
        let steps: [LearnedWorkflow.Done] = [.keys(["cmd", "n"]), .type("secretphrase", submit: false)]
        let workflow = try #require(Self.learn(steps, goal))
        #expect(!String(decoding: try JSONEncoder().encode(workflow), as: UTF8.self).contains("secretphrase"))
        guard case let .type(slot, _) = workflow.steps[1] else { Issue.record("no text step"); return }
        #expect(workflow.text(for: slot, goal: goal) == "secretphrase")
    }

    @Test func whatNeedsJudgementIsNotLearned() {
        #expect(Self.learn(done + [.onlyByPlanning]) == nil)
        #expect(Self.learn([.keys(["cmd", "n"]), .type("a text the AI made up", submit: false)]) == nil)
        #expect(Self.learn([.keys(["cmd", "n"]), .click(role: "AXButton", name: "28")]) == nil)
        #expect(Self.learn(done, "In Editor make a page called \"Plan\" for tomorrow") == nil)
        #expect(Self.learn([.keys(["cmd", "n"])]) == nil)
        #expect(Self.learn([.keys(["cmd", "b"]), .keys(["cmd", "s"])], "make that bold and save") == nil)
        #expect(Self.learn([.keys(["cmd", "b"]), .keys(["cmd", "s"])], "Make it bold and save") == nil)
    }

    @Test func typedTextIsNotKeptInNamesOrKeys() {
        let typed = LearnedWorkflow.Done.type("Plan", submit: false)
        #expect(Self.learn([typed, .click(role: "AXButton", name: "Create page Plan")]) == nil)
        #expect(Self.learn([typed, .menu("Window > Plan")]) == nil)
        #expect(Self.learn([.keys(["cmd", "n"]), .keys(["p"])]) == nil)
        #expect(Self.learn([.keys(["cmd", "n"]), .keys(["tab"])]) != nil)
    }

    @Test func aSentMessageIsNotKeptInTheNameOfAButton() async throws {
        let memory = store()
        let bubble = UIElementSummary(elementID: 8, role: "AXButton", title: "Secret plan, delivered", frameX: 100, frameY: 100, frameWidth: 80, frameHeight: 20, normalizedCenterX: 100, normalizedCenterY: 100)
        var run = editorRun("Tell Ana about the meeting", memory, elements: [bubble])
        run.app = "com.tinyspeck.slackmacgap"
        run.focusedRole = "AXTextArea"
        _ = try await run.start([.write("Secret plan"), .fill(8, "ok"), .done("Ana knows about the meeting.")])
        let saved = String(decoding: try JSONEncoder().encode(memory.load()), as: UTF8.self)
        #expect(!saved.contains("Secret plan"))
    }

    @Test func aLongerQuoteNeverMovesTheTextOfAnotherStep() throws {
        let steps: [LearnedWorkflow.Done] = [.keys(["cmd", "n"]), .type("milk", submit: false), .type("Groceries", submit: false)]
        let workflow = try #require(Self.learn(steps, "Add \"milk\" and title it Groceries"))
        #expect(workflow.fits("Add \"milk\" and title it Groceries"))
        #expect(!workflow.fits("Add \"bread and eggs\" and title it Groceries"))
    }

    @Test func stepsAreOnlyRepeatedWhereTheyWereLearned() throws {
        let workflow = try #require(Self.learn(done))
        func next(_ app: String, _ title: String, _ role: String) -> WorkflowReplay.Next {
            var replay = WorkflowReplay(workflow: workflow, goal: Self.goal)
            return replay.next(elements: [Self.title], context: WindowContextSnapshot(frontmostBundleID: app, windowTitle: title, focusedRole: role)) { _ in false }
        }
        #expect(next("com.example.editor", "Other", "AXTextField") == .act(.hotkey(keys: ["cmd", "n"])))
        #expect(next("com.apple.mail", "Inbox", "AXTextField") == .giveUp("another app is in front"))
        #expect(next("com.example.editor", "", "AXTextField") == .wait)
        #expect(next("com.example.editor", "Window", "AXButton") == .wait)
    }

    @Test func aStepOfABurstNeedsOnlyTheRightApp() {
        func place(_ isSettled: Bool) -> LearnedWorkflow.Place {
            LearnedWorkflow.Place(WindowContextSnapshot(frontmostBundleID: "com.example.editor"), isSettled: isSettled)
        }
        func next(_ step: LearnedWorkflow.Step, _ isSettled: Bool, app: String = "com.example.editor") -> WorkflowReplay.Next {
            let workflow = LearnedWorkflow(key: "k", steps: [step], places: [place(isSettled)])
            var replay = WorkflowReplay(workflow: workflow, goal: Self.goal)
            return replay.next(elements: [], context: WindowContextSnapshot(frontmostBundleID: app, windowTitle: "Untitled", focusedRole: "AXTextArea")) { _ in false }
        }
        #expect(next(.keys(["cmd", "n"]), false) == .act(.hotkey(keys: ["cmd", "n"])))
        #expect(next(.type(.quote(0), submit: false), false) == .act(.typeText(text: "Plan", submit: false)))
        #expect(next(.type(.quote(0), submit: true), false) == .wait)
        #expect(next(.keys(["cmd", "w"]), false) == .wait)
        #expect(next(.keys(["cmd", "n"]), true) == .wait)
        #expect(next(.keys(["return"]), false) == .wait)
        #expect(next(.keys(["cmd", "n"]), false, app: "com.apple.mail") == .giveUp("another app is in front"))
    }

    @Test func aRememberedStepThatDeletesHereIsLeftToTheAI() async throws {
        let memory = store()
        let goal = "In Notes tidy the page and save"
        let place = LearnedWorkflow.Place(WindowContextSnapshot(frontmostBundleID: "com.apple.notes", windowTitle: "Window", focusedRole: "AXTextField"))
        let workflow = try #require(LearnedWorkflow.learn(from: [(.keys(["cmd", "backspace"]), place), (.keys(["cmd", "s"]), place)], goal: goal))
        for _ in 1...2 {
            _ = memory.recordSessionOutcome(goal: goal, appBundleID: "com.apple.notes", appName: "Notes", succeeded: true, steps: ["hotkey cmd+s"], avgLatencyMs: 1, workflow: workflow)
        }
        #expect(memory.provenWorkflow(for: goal) != nil)
        var run = editorRun(goal, memory)
        run.app = "com.apple.notes"
        let outcome = try await run.start([.keys(["cmd", "s"]), .done("The page is tidy and saved.")])
        #expect(!outcome.operations.contains { $0.contains("backspace") })
        #expect(memory.provenWorkflow(for: goal) == nil)
    }

    @Test func aPlaceASendOrARowIsLeftToTheAI() {
        let row = UIElementSummary(elementID: 5, role: "AXRow", title: "Ana", frameX: 0, frameY: 0, frameWidth: 50, frameHeight: 20, normalizedCenterX: 1, normalizedCenterY: 1)
        let elements = [Self.title, row]
        func done(_ action: DesktopAction, _ risk: RiskLevel = .low, at point: CGPoint? = nil) -> LearnedWorkflow.Done? {
            WorkflowReplay.done(action, risk: risk, at: point, elements: elements)
        }
        #expect(done(.click(target: .elementID(4), button: .left, clicks: 1)) == .click(role: "AXTextField", name: "Title"))
        let place = ActionTarget.point(PointSpec(x: 1, y: 1, unit: .grid1000))
        #expect(done(.click(target: place, button: .left, clicks: 1), at: CGPoint(x: 120, y: 110)) == .click(role: "AXTextField", name: "Title"))
        #expect(done(.click(target: place, button: .left, clicks: 1), at: CGPoint(x: 500, y: 500)) == .onlyByPlanning)
        #expect(done(.click(target: .elementID(5), button: .left, clicks: 1)) == .onlyByPlanning)
        #expect(done(.hotkey(keys: ["cmd", "shift", "d"]), .destructive) == .onlyByPlanning)
        #expect(done(.wait(seconds: 1)) == nil)
    }

    @Test func provenAfterTwoSuccessesAndForgottenAfterAFailure() throws {
        let memory = store()
        let workflow = try #require(Self.learn(done))
        func record(_ succeeded: Bool, _ workflow: LearnedWorkflow?, replayed: LearnedWorkflow? = nil) {
            _ = memory.recordSessionOutcome(goal: Self.goal, appBundleID: "com.example.editor", appName: "Editor", succeeded: succeeded,
                                            steps: ["hotkey cmd+n", "hotkey cmd+s"], avgLatencyMs: 1, workflow: workflow, replayed: replayed)
        }
        record(true, workflow)
        #expect(memory.provenWorkflow(for: Self.goal) == nil)
        record(true, workflow)
        let proven = try #require(memory.provenWorkflow(for: Self.goal))
        #expect(proven.successCount == 2)
        record(true, workflow, replayed: proven)
        #expect(memory.provenWorkflow(for: Self.goal)?.successCount == 3)
        record(false, nil, replayed: proven)
        #expect(memory.provenWorkflow(for: Self.goal) == nil)
    }

    @Test func twoSuccessesInDifferentWaysAreEnough() throws {
        let memory = store()
        func record(_ workflow: LearnedWorkflow?, replayed: LearnedWorkflow? = nil) {
            _ = memory.recordSessionOutcome(goal: Self.goal, appBundleID: "com.example.editor", appName: "Editor", succeeded: true,
                                            steps: ["hotkey cmd+n", "hotkey cmd+s"], avgLatencyMs: 1, workflow: workflow, replayed: replayed)
        }
        let short = try #require(Self.learn(done))
        let long = try #require(Self.learn([.keys(["cmd", "0"])] + done))
        record(long)
        #expect(memory.provenWorkflow(for: Self.goal) == nil)
        record(short)
        // The longer of two ways that worked equally often: the short one may have found a page open already.
        #expect(memory.provenWorkflow(for: Self.goal)?.steps == long.steps)
        record(short)
        #expect(memory.provenWorkflow(for: Self.goal)?.steps == short.steps)
        // A way that did not lead there again is dropped, the other one stays known.
        record(short, replayed: long)
        #expect(memory.provenWorkflow(for: Self.goal)?.steps == short.steps)
        #expect(memory.load().playbooks.flatMap(\.workflows).count == 1)
    }

    @Test func theOnlyPageOfAnEditorNeedsNoName() {
        #expect(Self.learn([.open("Editor"), .click(role: "AXButton", name: "New"), .click(role: "AXTextArea", name: ""), .type("Plan", submit: false)]) != nil)
        // Next time another document may be open there.
        #expect(Self.learn([.open("Editor"), .click(role: "AXTextArea", name: ""), .type("Plan", submit: false)]) == nil)
        #expect(Self.learn([.open("Editor"), .type("Plan", submit: false)]) == nil)
        #expect(Self.learn([.open("Editor"), .click(role: "AXButton", name: ""), .type("Plan", submit: false)]) == nil)
        let place = LearnedWorkflow.Place(WindowContextSnapshot(frontmostBundleID: "com.example.editor"))
        let page = LearnedWorkflow.Done.click(role: "AXTextArea", name: ""), next = LearnedWorkflow.Done.click(role: "AXButton", name: "Next")
        #expect(LearnedWorkflow.tidied([page, page, next, next].map { ($0, place) }, appNames: []).map(\.step) == [page, next, next])
        let area = UIElementSummary(elementID: 1, role: "AXTextArea", title: "", frameX: 0, frameY: 0, frameWidth: 50, frameHeight: 50, normalizedCenterX: 1, normalizedCenterY: 1)
        let click = DesktopAction.click(target: .elementID(1), button: .left, clicks: 1)
        #expect(WorkflowReplay.done(click, risk: .low, at: nil, elements: [area]) == page)
    }

    @Test func textOfAnEarlierTaskIsNotTyped() async throws {
        let talk = [ConversationTurn(role: .user, text: "Make a new page and write \"Blue river\" in it"), ConversationTurn(role: .assistant, text: "Done.")]
        func typed(_ goal: String, _ talk: [ConversationTurn]) async throws -> Bool {
            var run = ScriptedRun(goal: goal)
            run.conversation = talk
            return try await run.start([.type("Blue river"), .done("The page is there.")]).operations.contains { $0.contains("Blue river") }
        }
        #expect(try await !typed("Make a new page and turn on Wrap to Page", talk))
        #expect(try await typed("Make a new page and turn on Wrap to Page", []))
        #expect(try await typed("Do the same in Notes", talk))
        for goal in ["Use Notes", "Once more, please", "Retry", "Now open Notes and type the text"] { #expect(try await typed(goal, talk), "\(goal)") }
        #expect(try await typed("Write blue river into the page", talk))
        #expect(try await typed("In Notes, please", [talk[0], ConversationTurn(role: .assistant, text: "Where should I write?")]))
    }

    @Test func theQuickHelperClicksAFieldOnlyOnce() async throws {
        var run = ScriptedRun(goal: "Write Plan into the page", elements: [Self.title])
        run.focusedRole = "AXTextField"
        run.judge = ClickingJudge(id: 4)
        let outcome = try await run.start([.type("Plan"), .done("The page has Plan in it.")])
        #expect(outcome.clicks == 2 && outcome.hints.count >= 1, "\(outcome.operations)")
        #expect(outcome.operations.contains { $0.contains("Plan") })
    }

    @Test func theMenuIsReadAgainInAnotherWindow() async throws {
        let isDialogOpen = Mutex(true)
        var run = ScriptedRun(goal: "Make a new page and turn on Wrap to Page")
        run.menuNow = { [AppMenuCommand(path: ["Format", "Wrap to Page"], isEnabled: !isDialogOpen.withLock { $0 }), AppMenuCommand(path: ["File", "New"], keys: ["cmd", "n"])] }
        run.titleNow = { isDialogOpen.withLock { $0 } ? "Open" : "Untitled" }
        run.onHint = { _ in isDialogOpen.withLock { $0 = false } }
        let outcome = try await run.start([.keys(["cmd", "n"]), .wait, .done("Wrap to Page is on.")])
        #expect(outcome.memorySections.first??.contains("Wrap to Page") != true)
        #expect(outcome.memorySections.dropFirst().contains { $0?.contains("Wrap to Page") == true })
    }

    @Test func anAppThatIsNotThereDoesNotEndTheTask() async throws {
        var run = ScriptedRun(goal: "In Paintbox draw a line")
        run.driver = NoSuchAppDriver()
        let outcome = try await run.start([.open("Paintbox"), .done("Paintbox is not installed on this Mac.")])
        #expect(outcome.hints.count >= 2)
    }

    @Test func aShortAppNameFindsTheOneAppItFits() {
        let apps = ["Antigravity IDE", "Google Chrome", "Claude", "Claude Code URL Handler", "Visual Studio Code", "Final Cut Pro", "Mailbutler"]
        #expect(CoreGraphicsInputDriver.closestAppName(to: "antigravity", among: apps) == "Antigravity IDE")
        #expect(CoreGraphicsInputDriver.closestAppName(to: "Chrome", among: apps) == "Google Chrome")
        #expect(CoreGraphicsInputDriver.closestAppName(to: "Final Cut", among: apps) == "Final Cut Pro")
        #expect(CoreGraphicsInputDriver.closestAppName(to: "claude", among: apps) == "Claude")
        // Two fit, only a part of a word fits, or nothing does.
        #expect(CoreGraphicsInputDriver.closestAppName(to: "Studio", among: apps + ["Android Studio", "Studio One"]) == nil)
        #expect(CoreGraphicsInputDriver.closestAppName(to: "Mail", among: apps) == nil)
        #expect(CoreGraphicsInputDriver.closestAppName(to: "", among: apps) == nil)
        #expect(CoreGraphicsInputDriver.closestAppName(to: "App", among: ["App Store"]) == nil)
        #expect(CoreGraphicsInputDriver.closestAppName(to: "Paintbox", among: ["Uninstall Paintbox"]) == nil)
        #expect(CoreGraphicsInputDriver.closestAppName(to: "Uninstall Paintbox", among: ["Uninstall Paintbox Pro"]) == "Uninstall Paintbox Pro")
    }

    @Test func memoryFromAnOlderVersionStillLoads() throws {
        let playbook = LearnedPlaybook(appBundleID: "a", appName: "A", goalPattern: "g", keywords: ["g"], steps: ["hotkey cmd+n"])
        var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(playbook)) as? [String: Any])
        object["workflows"] = nil
        let old = try JSONDecoder().decode(LearnedPlaybook.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(old.workflows.isEmpty && old.steps == ["hotkey cmd+n"])
    }

    private func editorRun(_ goal: String, _ memory: SelfLearningStore, elements: [UIElementSummary] = [title]) -> ScriptedRun {
        var run = ScriptedRun(goal: goal, app: "com.example.editor", elements: elements)
        run.usesShortcuts = true
        run.focusedRole = "AXTextField"
        run.memory = memory
        return run
    }

    private let script: [ScriptedCall] = [.keys(["cmd", "n"]), .fill(4, "Plan"), .keys(["cmd", "s"]), .done("The page Plan is saved.")]

    @Test func theThirdTimeNeedsTheAIOnlyToCheckTheResult() async throws {
        let memory = store()
        for _ in 1...2 {
            let outcome = try await editorRun(Self.goal, memory).start(script)
            #expect(outcome.succeeded && outcome.hints.count >= 3)
        }
        let third = try await editorRun("In Editor make a new page called \"Budget\" and save", memory).start([.done("The page Budget is saved.")])
        #expect(third.succeeded)
        #expect(third.hints.count == 1)
        #expect(third.operations.contains { $0.contains("Budget") } && !third.operations.contains { $0.contains("Plan") })
        #expect(third.clicks == 1)
    }

    @Test func theAIReadsNamesInsteadOfNumbersInItsMemory() async throws {
        let memory = store()
        _ = try await editorRun(Self.goal, memory).start(script)
        let steps = try #require(memory.load().playbooks.first).steps
        #expect(steps.contains("click \"Title\"") && !steps.contains { $0.contains("#4") })
    }

    @Test func anEarlierTaskInTheTalkDoesNotPreventLearning() async throws {
        let memory = store()
        let goal = "In Editor make a new page and write \"Plan\" in it"
        for _ in 1...2 {
            var run = editorRun(goal, memory)
            run.conversation = [ConversationTurn(role: .user, text: "Open the calculator"), ConversationTurn(role: .assistant, text: "It is open.")]
            _ = try await run.start([.keys(["cmd", "n"]), .fill(4, "Plan"), .done("The page has Plan in it.")])
        }
        #expect(memory.provenWorkflow(for: "In Editor make a new page and write \"Budget\" in it") != nil)
    }

    @Test func whatItMeansMustStandInTheRequest() async throws {
        let memory = store(), goal = "In Editor open the settings and turn it off"
        for _ in 1...2 {
            var run = editorRun(goal, memory)
            run.conversation = [ConversationTurn(role: .user, text: "Is Bluetooth on?"), ConversationTurn(role: .assistant, text: "It is on.")]
            _ = try await run.start([.keys(["cmd", "n"]), .keys(["cmd", "j"]), .done("It is off now.")])
        }
        #expect(memory.provenWorkflow(for: goal) == nil)
    }

    @Test func openingAnAppTwiceOrThroughSpotlightIsOpeningIt() {
        func place(_ app: String) -> LearnedWorkflow.Place { LearnedWorkflow.Place(WindowContextSnapshot(frontmostBundleID: app)) }
        let finder = place("com.apple.finder"), editor = place("com.example.Editor"), names = [(id: "com.example.Editor", name: "Editor")]
        func tidy(_ steps: [(LearnedWorkflow.Done, LearnedWorkflow.Place)]) -> [LearnedWorkflow.Done] {
            LearnedWorkflow.tidied(steps.map { (step: $0.0, place: $0.1) }, appNames: names).map(\.step)
        }
        #expect(tidy([(.open("Editor"), finder), (.open("Editor"), finder), (.keys(["cmd", "n"]), editor)]) == [.open("Editor"), .keys(["cmd", "n"])])
        #expect(tidy([(.keys(["cmd", "space"]), finder), (.type("Edi", submit: false), finder), (.keys(["enter"]), finder), (.keys(["cmd", "j"]), editor)]) == [.open("Editor"), .keys(["cmd", "j"])])
        #expect(tidy([(.keys(["cmd", "space"]), finder), (.type("Budget", submit: true), finder), (.keys(["cmd", "j"]), editor)]).count == 3)
        // Looking something up without opening an app stays as it was.
        let search: [(LearnedWorkflow.Done, LearnedWorkflow.Place)] = [(.keys(["cmd", "space"]), finder), (.type("2+2", submit: false), finder), (.keys(["cmd", "c"]), finder)]
        #expect(tidy(search).count == 3)
    }

    @Test func aChangedScreenHandsOverToTheAI() async throws {
        let memory = store()
        for _ in 1...2 { _ = try await editorRun(Self.goal, memory).start(script) }
        let moved = try await editorRun(Self.goal, memory, elements: []).start([.keys(["cmd", "s"]), .done("The page Plan is saved.")])
        #expect(!moved.operations.contains { $0.contains("Plan") })
        #expect(moved.hints.count >= 2)
        #expect(memory.provenWorkflow(for: Self.goal) == nil)
    }
}

private actor NoSuchAppDriver: DesktopInputDriver {
    func click(at point: CGPoint, button: MouseButton, clicks: Int) async throws {}
    func move(to point: CGPoint) async throws {}
    func holdMouse(button: MouseButton) async throws {}
    func releaseMouse(button: MouseButton) async throws {}
    func drag(from start: CGPoint, to end: CGPoint) async throws {}
    func scroll(at point: CGPoint?, deltaX: Double, deltaY: Double) async throws {}
    func typeText(_ text: String, submit: Bool) async throws {}
    func hotkey(_ keys: [String]) async throws {}
    func openApp(_ name: String) async throws { throw InputExecutionError.appNotFound(name) }
    func openURL(_ urlString: String) async throws {}
    func spotlight(_ query: String) async throws {}
    func pasteText(_ text: String) async throws {}
}
