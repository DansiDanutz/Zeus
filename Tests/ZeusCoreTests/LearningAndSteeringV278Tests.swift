import Foundation
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop
import ZeusUI

private let pivot = "Stop, show me only the exceptions."
private let incomplete = "Not finished: I'm near the step limit and haven't verified the CSV or the draft, so don't rely on either yet."
private let preference = "Put all notes in Notes/Inbox from now on."
private let goal = "Read invoices from /Users/example/Documents/Invoices and prepare CSV and Mail draft"

struct LearningAndSteeringV278Tests {
    @Test func classification() {
        #expect(SelfLearningStore.isIncompleteDoneSummary(incomplete))
        #expect(SelfLearningStore.isDurablePreferenceDirective(preference))
        #expect(SelfLearningStore.isDurablePreferenceDirective("Always use UTF-8 CSV without currency symbols."))
        for directive in ["Use a bullet point for this note only.", "Use invoices on or after 2026-10-22.", pivot] {
            #expect(!SelfLearningStore.isDurablePreferenceDirective(directive))
        }
    }

    private func seed(_ store: SelfLearningStore) {
        _ = store.recordSessionOutcome(goal: goal, appBundleID: "com.apple.Terminal", appName: "Terminal",
            succeeded: true, steps: ["open app Terminal", "open app Mail"], avgLatencyMs: 1,
            steeringDirectives: [preference, "Use a bullet point for this note only.",
                                 "Use invoices on or after 2026-10-22.", pivot], sourceSessionID: "session-123")
    }

    @MainActor @Test func promotionAndProvenance() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json"))
        seed(store)
        #expect(store.pendingWorkflowSuggestions(existingWorkflows: []).isEmpty)
        seed(store)
        let memory = store.load()
        #expect(memory.lessons.map(\.rule) == ["User preference: " + preference])
        #expect(memory.lessons.first?.sourceSessionID == "session-123")
        #expect(memory.playbooks.first?.sourceSessionID == "session-123")
        let controller = AppController(configStore: ConfigStore(configURL: dir.appendingPathComponent("config.json")),
                                       learningStore: store)
        controller.refreshWorkflowSuggestions()
        try #require(controller.pendingWorkflowSuggestions.count == 1)
        let suggestion = controller.pendingWorkflowSuggestions[0]
        #expect(suggestion.successCount == 2)
        #expect(suggestion.successRate == 1)
        #expect(suggestion.runnablePrompt == goal)
        #expect(!suggestion.runnablePrompt.contains("<input_dir"))
        controller.promoteWorkflowSuggestion(suggestion)
        #expect(controller.config.workflows.contains { $0.prompt == goal })
        #expect(controller.pendingWorkflowSuggestions.isEmpty)
        var legacy = memory
        legacy.playbooks[0].sampleGoal = nil
        legacy.playbooks[0].sourceSessionID = nil
        legacy.lessons[0].sourceSessionID = nil
        try store.save(legacy)
        #expect(store.load().playbooks == legacy.playbooks)
        #expect(store.load().lessons == legacy.lessons)
    }

    @Test func memoryCommands() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json"))
        seed(store)
        let other = try store.teachLesson("Always use UTF-8 CSV without currency symbols.")
        let planner = PivotPlanner()
        let inspection = try await run("What did you learn?", dir, store, planner)
        #expect(inspection.finalSummary?.contains("Notes/Inbox") == true)
        #expect(inspection.finalSummary?.contains("100% success") == true)
        let result = try await run("Please forget that rule about Notes/Inbox", dir, store, planner)
        #expect(result.steps.count == 1)
        #expect(result.outcome == "completed")
        #expect(result.finalSummary?.contains("Forgot 1 learned rule") == true)
        #expect(await planner.requests.isEmpty)
        #expect(store.load().lessons == [other])
        #expect(store.load().totalSessionsLearned == 1)
        #expect(store.load().playbooks.count == 1)
        for task in ["Delete old.txt from Desktop", "Remove duplicate rows from CSV", "Delete draft.txt in Finder"] {
            #expect(SelfLearningStore.parseMemoryCommand(task) == nil)
        }
    }

    @Test func deletionScope() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json"))
        seed(store)
        _ = try store.teachLesson("Keep invoices in the archive.")
        let books = try store.forgetMatchingMemory(query: "Delete the learned workflow about invoices")
        #expect(books.removedLessons.isEmpty)
        #expect(books.removedPlaybooks.count == 1)
        seed(store)
        let rules = try store.forgetMatchingMemory(query: "Forget all rules")
        #expect(rules.removedLessons.count == 2)
        #expect(rules.removedPlaybooks.isEmpty)
        seed(store)
        guard case .forget(let query) = SelfLearningStore.parseMemoryCommand("Forget everything you learned") else {
            Issue.record("Expected explicit memory reset")
            return
        }
        let removed = try store.forgetMatchingMemory(query: query)
        #expect(removed.removedLessons.count == 1)
        #expect(removed.removedPlaybooks.count == 1)
        #expect(store.describeLearnedMemory().contains("No learned rules"))
    }

    @Test func stoppedAndSteered() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json"))
        let result = try await run(goal, dir, store, PivotPlanner())
        #expect(result.outcome == "stopped")
        #expect(store.load().playbooks.isEmpty)
        seed(store)
        let planner = PivotPlanner()
        _ = try await run(goal, dir, store, planner, steer: true)
        let requests = await planner.requests
        try #require(requests.count >= 2)
        #expect(requests[0].learnedMemorySection?.contains("Successful past playbooks") == true)
        for request in requests.dropFirst() {
            #expect(request.steeringDirectives == [pivot])
            #expect(request.learnedMemorySection?.contains("Successful past playbooks") != true)
            let prompt = PlannerPrompt.frameUserMessage(goal: goal, step: request.step, maxSteps: 4,
                geometry: request.frame.geometry, windowContext: request.windowContext, elements: [],
                excludedBlackoutApps: 0, recentHistory: [], steeringDirectives: request.steeringDirectives,
                correctionFeedback: nil)
            #expect(prompt.contains("immediately abandon remaining original steps"))
            #expect(prompt.contains("never claim you created a file or draft"))
        }
    }

    private func run(_ task: String, _ dir: URL, _ store: SelfLearningStore, _ planner: PivotPlanner,
                     steer: Bool = false) async throws -> SessionTranscript {
        var config = ZeusConfig()
        config.provider = .demo
        config.reviewMode = .never
        config.interactionMode = .act
        config.fastCommandRoutingEnabled = false
        config.selfLearningEnabled = true
        config.useStreamingCommands = false
        config.enableVisualActionVerifier = false
        config.maxSteps = 4
        let id = UUID().uuidString
        let session = AgentSession(sessionID: id, goal: task, config: config, planner: planner,
            capturer: SyntheticScreenCapture(), inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: dir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            ocrProvider: { _, _ in [] }, sessionsDirectory: dir.appendingPathComponent("sessions"),
            learningStore: store, notesStore: NotesStore(rootURL: dir.appendingPathComponent("notes")),
            taskQueueStore: TaskQueueStore(fileURL: dir.appendingPathComponent("tasks.json")), screenLockChecker: { false })
        if steer { await planner.attach(session) }
        _ = await session.run(autoDenyConfirmations: true)
        return try SessionTranscript.load(sessionID: id, from: dir.appendingPathComponent("sessions"))
    }
}

private actor PivotPlanner: VisionPlannerClient {
    private(set) var requests: [PlannerRequest] = []
    private weak var session: AgentSession?
    func attach(_ session: AgentSession) { self.session = session }
    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .demo, model: "test", latencyMs: 1, message: "OK")
    }
    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        requests.append(request)
        if requests.count == 1 { await session?.steer(pivot) }
        let summary = session == nil ? incomplete : "No exceptions"
        let call = requests.count == 1
            ? ToolCallPayload(name: "wait", argumentsJSON: #"{"seconds":0.01}"#)
            : ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"\#(summary)"}"#)
        return PlannerResponse(toolCalls: [call], assistantText: nil, modelUsed: "test", latencyMs: 1)
    }
}
