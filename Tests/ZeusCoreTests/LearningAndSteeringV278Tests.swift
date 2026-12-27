import os
import Foundation
import Testing
@testable import ZeusBrain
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

    @Test func explicitOutputPaths() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let root = dir.path
        let task = """
        Read \(root)/input.csv, WRITE to \(root)/first.csv; save file "\(root)/second file.txt".
        Export into \(root)/first.csv. Create \(root)/folder. Generate \(root)/absent/report.csv.
        """
        #expect(AgentSession.goalOutputFilePaths(from: task) == ["\(root)/first.csv", "\(root)/second file.txt", "\(root)/absent/report.csv"])
    }

    @Test(arguments: ["missing", "empty", "unchanged", "retry", "steered"])
    func outputVerification(scenario: String) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let file = out.appendingPathComponent("report.csv")
        if scenario == "unchanged" { try Data("old".utf8).write(to: file) }
        if scenario == "empty" { try Data().write(to: file) }
        let store = SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json"))
        let steered = scenario == "steered"
        let task = "Write \(file.path)." + (steered ? " Create a draft email." : "")
        let planner = PivotPlanner(script: steered ? .original : .output(scenario == "retry" ? file : nil))
        let transcript = try await run(task, dir, store, planner, steer: steered)
        let requests = await planner.requests
        if steered {
            #expect(transcript.outcome == "completed")
            #expect(requests.count == 2)
            #expect(requests.last?.steeringDirectives == [pivot])
            #expect(!transcript.steps.contains { $0.verdict == "rejected" })
            return
        }
        try #require(requests.count >= 2)
        #expect(requests[1].recoveryHint?.contains("VERIFICATION FAILED") == true)
        #expect(transcript.steps.first?.verdict == "rejected")
        if scenario == "retry" {
            #expect(transcript.outcome == "completed")
            #expect(requests.count == 2)
            #expect(FileManager.default.fileExists(atPath: file.path))
        } else {
            #expect(requests.count == 3)
            #expect(transcript.outcome == "stopped")
            #expect(transcript.finalSummary?.hasPrefix("Not completed:") == true)
            #expect(store.load().playbooks.isEmpty)
        }
    }

    @Test func openingMailDoesNotCompose() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json"))
        let planner = PivotPlanner(script: .mail)
        let transcript = try await run("Prepare a new Mail draft", dir, store, planner)
        let requests = await planner.requests
        try #require(requests.count == 4)
        #expect(requests[2].recoveryHint?.contains("VERIFICATION FAILED") == true)
        #expect(transcript.steps.map(\.verdict) == ["executed", "rejected", "executed", "done"])
        #expect(transcript.outcome == "completed")
    }

    @Test(arguments: ["open -a Mail", "open -a \"Mail\" \"/tmp/report.csv\""])
    func terminalDraftRequiresAttachment(command: String) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json"))
        let planner = PivotPlanner(script: .terminal(command))
        let transcript = try await run("Create a draft email", dir, store, planner)
        #expect(transcript.outcome == (command.contains("report.csv") ? "completed" : "stopped"), "\(transcript.finalSummary ?? "")")
    }

    @Test func codexReviewEdgeCasesV278() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json"))
        store.recordSessionOutcome(
            goal: "Reconcile invoices in Terminal", appBundleID: "com.apple.Terminal",
            appName: "Terminal", succeeded: true, steps: ["type \"ls\""], avgLatencyMs: 10
        )
        let removed = try store.forgetMatchingMemory(query: "that rule about invoices")
        #expect(removed.removedLessons.isEmpty)
        #expect(removed.removedPlaybooks.isEmpty)
        #expect(store.load().playbooks.count == 1)

        #expect(!SelfLearningStore.isIncompleteDoneSummary(
            "The source file was incomplete; I repaired it and saved the completed report."
        ))
        #expect(!SelfLearningStore.isIncompleteDoneSummary("Completed the report near the step limit."))
        #expect(SelfLearningStore.isIncompleteDoneSummary(
            "Not finished: I'm near the step limit and haven't verified the CSV or the draft."
        ))

        let outlookPlanner = PivotPlanner(script: .outlookDone)
        let outlookTranscript = try await run("Create a draft email in Outlook", dir, store, outlookPlanner)
        #expect(outlookTranscript.outcome == "completed")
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
        // Opening an app with a command asks first, and nobody is there to answer.
        if case .terminal = planner.script { config.allowDestructiveInNeverMode = true }
        let id = UUID().uuidString
        let session = AgentSession(sessionID: id, goal: task, config: config, planner: planner,
            capturer: SyntheticScreenCapture(), inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: dir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in
                if case .terminal = planner.script {
                    return AccessibilitySnapshot(windowContext: WindowContextSnapshot(
                        frontmostAppName: "Terminal", frontmostBundleID: "com.apple.Terminal", focusedValuePreview: "me@mac ~ %"), elements: [])
                }
                let context = planner.mailOpen.withLock { $0 }
                    ? WindowContextSnapshot(frontmostAppName: "Mail", frontmostBundleID: "com.apple.mail")
                    : WindowContextSnapshot()
                return AccessibilitySnapshot(windowContext: context, elements: [])
            },
            ocrProvider: { _, _ in [] }, sessionsDirectory: dir.appendingPathComponent("sessions"),
            learningStore: store, notesStore: NotesStore(rootURL: dir.appendingPathComponent("notes")),
            taskQueueStore: TaskQueueStore(fileURL: dir.appendingPathComponent("tasks.json")), screenLockChecker: { false })
        if steer { await planner.attach(session) }
        let result = await session.run(autoDenyConfirmations: true)
        let transcript = try SessionTranscript.load(sessionID: id, from: dir.appendingPathComponent("sessions"))
        if transcript.outcome == "stopped" {
            guard case .failure(AgentSessionError.stopped) = result else {
                Issue.record("Expected a stopped session error")
                return transcript
            }
        }
        return transcript
    }
}

private actor PivotPlanner: VisionPlannerClient {
    enum Script: Sendable { case original, output(URL?), mail, terminal(String), outlookDone }
    nonisolated let script: Script
    nonisolated let mailOpen = OSAllocatedUnfairLock(initialState: false)
    init(script: Script = .original) { self.script = script }
    private(set) var requests: [PlannerRequest] = []
    private weak var session: AgentSession?
    func attach(_ session: AgentSession) { self.session = session }
    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .demo, model: "test", latencyMs: 1, message: "OK")
    }
    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        requests.append(request)
        if requests.count == 1 { await session?.steer(pivot) }
        let call: ToolCallPayload
        switch script {
        case .original:
            let summary = session == nil ? incomplete : "Exceptions: none"
            call = requests.count == 1
                ? ToolCallPayload(name: "wait", argumentsJSON: #"{"seconds":0.01}"#)
                : ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"\#(summary)"}"#)
        case .output(let file):
            if request.step == 2, let file { try Data("new".utf8).write(to: file) }
            call = ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"CSV written"}"#)
        case .terminal(let command):
            let arguments = try JSONSerialization.data(withJSONObject: ["text": command, "submit": true] as [String: Any])
            call = request.step == 1
                ? ToolCallPayload(name: "type_text", argumentsJSON: String(decoding: arguments, as: UTF8.self))
                : ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Draft email created"}"#)
        case .outlookDone:
            call = ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Created the draft email in Outlook."}"#)
        case .mail:
            switch request.step {
            case 1:
                mailOpen.withLock { $0 = true }
                call = ToolCallPayload(name: "open_app", argumentsJSON: #"{"name":"Mail"}"#)
            case 3:
                call = ToolCallPayload(name: "hotkey", argumentsJSON: #"{"keys":["cmd","n"]}"#)
            default:
                call = ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Draft email created"}"#)
            }
        }
        return PlannerResponse(toolCalls: [call], assistantText: nil, modelUsed: "test", latencyMs: 1)
    }
}
