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

    private func store() -> SelfLearningStore {
        SelfLearningStore(memoryURL: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json"))
    }

    private static let title = UIElementSummary(elementID: 4, role: "AXTextField", title: "Title", frameX: 100, frameY: 100, frameWidth: 80, frameHeight: 20, normalizedCenterX: 100, normalizedCenterY: 100)

    @Test func theSameWayFitsAnotherTextInQuotes() throws {
        let workflow = try #require(LearnedWorkflow.learn(from: done, goal: Self.goal, appBundleIDs: ["com.example.editor"]))
        let other = "In Editor make a new page  called “Budget” and save."
        #expect(workflow.fits(other))
        #expect(workflow.text(for: .quote(0), goal: other) == "Budget")
        #expect(!workflow.fits("In Editor make a new page called \"Plan\" and delete it"))
        #expect(!workflow.fits("In Notes make a new page called \"Plan\" and save"))
    }

    @Test func quotedWordsThatNoStepTypesMustBeTheSame() throws {
        let goal = "In \"Editor\" write \"Plan\""
        let workflow = try #require(LearnedWorkflow.learn(from: done, goal: goal, appBundleIDs: ["a"]))
        #expect(workflow.fits("In \"Editor\" write \"Budget\""))
        #expect(!workflow.fits("In \"Notes\" write \"Plan\""))
    }

    @Test func nothingTypedIsKept() throws {
        let goal = "Write secretphrase into the page"
        let steps: [LearnedWorkflow.Done] = [.keys(["cmd", "n"]), .type("secretphrase", submit: false)]
        let workflow = try #require(LearnedWorkflow.learn(from: steps, goal: goal, appBundleIDs: ["a"]))
        #expect(!String(decoding: try JSONEncoder().encode(workflow), as: UTF8.self).contains("secretphrase"))
        guard case let .type(slot, _) = workflow.steps[1] else { Issue.record("no text step"); return }
        #expect(workflow.text(for: slot, goal: goal) == "secretphrase")
    }

    @Test func whatNeedsJudgementIsNotLearned() {
        func learn(_ steps: [LearnedWorkflow.Done], _ goal: String = Self.goal) -> LearnedWorkflow? {
            LearnedWorkflow.learn(from: steps, goal: goal, appBundleIDs: ["a"])
        }
        #expect(learn(done + [.onlyByPlanning]) == nil)
        #expect(learn([.keys(["cmd", "n"]), .type("a text the AI made up", submit: false)]) == nil)
        #expect(learn([.keys(["cmd", "n"]), .click(role: "AXButton", name: "28")]) == nil)
        #expect(learn(done, "In Editor make a page called \"Plan\" for tomorrow") == nil)
        #expect(learn([.keys(["cmd", "n"])]) == nil)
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
        let workflow = try #require(LearnedWorkflow.learn(from: done, goal: Self.goal, appBundleIDs: ["com.example.editor"]))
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

    @Test func aChangedScreenHandsOverToTheAI() async throws {
        let memory = store()
        for _ in 1...2 { _ = try await editorRun(Self.goal, memory).start(script) }
        let moved = try await editorRun(Self.goal, memory, elements: []).start([.keys(["cmd", "s"]), .done("The page Plan is saved.")])
        #expect(!moved.operations.contains { $0.contains("Plan") })
        #expect(moved.hints.count >= 2)
        #expect(memory.provenWorkflow(for: Self.goal) == nil)
    }
}
