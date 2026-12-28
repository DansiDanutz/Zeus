import Foundation
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop

private actor ColdPlanner: VisionPlannerClient {
    private let action: DesktopAction

    init(action: DesktopAction) {
        self.action = action
    }

    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .demo, model: "cold-v274", latencyMs: 1, message: "OK")
    }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        PlannerResponse(toolCalls: [], assistantText: nil, modelUsed: "cold-v274", latencyMs: 1)
    }

    nonisolated func streamNextStep(request: PlannerRequest) -> AsyncThrowingStream<PlannerStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.action(.wait(seconds: 0.01)))
            continuation.yield(.action(action))
            continuation.yield(.completed(modelUsed: "cold-v274", latencyMs: 1, ttftMs: 1, usage: nil, rawAssistantText: nil))
            continuation.finish()
        }
    }
}

@Suite("Cold planning and incomplete outcomes")
struct ColdPlanningAndIncompleteOutcomeV274Tests {
    private func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-cold-v274-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func terminalGuidanceIsActOnly() {
        let act = PlannerPrompt.streamingSystemPrompt(interactionMode: .act)
        let guide = PlannerPrompt.streamingSystemPrompt(interactionMode: .guide)
        #expect(PlannerPrompt.systemPrompt(interactionMode: .act).contains("prefer Terminal over browsing files one by one in Finder"))
        #expect(act.contains("Terminal, not Finder"))
        #expect(act.count < 1500)
        #expect(guide.count < 1500)
        #expect(!guide.contains("Terminal, not Finder"))
        #expect(!PlannerPrompt.systemPrompt(interactionMode: .guide).contains("prefer Terminal over"))
    }

    @Test func incompleteSummaries() {
        let regression = """
        Not completed: I am at step 18 of 20, too few steps to finish. I have not verified any invoice or ledger amounts, written reconciliation.csv, or created the email draft. Nothing was sent. To finish, rerun with a larger step budget, starting from the inputs folder (invoices and ledger.csv).
        """
        #expect(SelfLearningStore.isIncompleteDoneSummary(regression))
        #expect(SelfLearningStore.isIncompleteDoneSummary("I have not completed the task."))
        for text in ["Not possible: Zeus may not use Calendar.", "Not possible.", "Unfortunately, this is not possible because the file is locked.", "I could not open the file.", "Zeus cannot send that."] {
            #expect(SelfLearningStore.isIncompleteDoneSummary(text), "\(text)")
        }
        for text in ["I could not find any errors.", "I couldn't use the menu, so I pressed the button instead.", "It is not possible to lose the file now. Saved.", "Saved. The old name was not allowed."] {
            #expect(!SelfLearningStore.isIncompleteDoneSummary(text), "\(text)")
        }
        #expect(SelfLearningStore.isIncompleteDoneSummary("I haven’t finished the reconciliation."))
        #expect(SelfLearningStore.isIncompleteDoneSummary("I couldn’t complete the task."))
        #expect(SelfLearningStore.isIncompleteDoneSummary("I didn’t finish."))
        #expect(SelfLearningStore.isIncompleteDoneSummary("I can’t complete this."))
        #expect(SelfLearningStore.isIncompleteDoneSummary("Incomplete: stopped before drafting email."))
        #expect(SelfLearningStore.isIncompleteDoneSummary("I couldn't complete the task before running out of turns."))
        #expect(SelfLearningStore.isIncompleteDoneSummary("Step budget reached: 20 of 20 steps."))
        for phrase in [
            "not completed", "too few steps to finish", "could not complete", "couldn't complete",
            "did not complete", "did not finish", "unable to complete", "cannot complete",
            "can't complete", "step budget reached", "failed to complete"
        ] {
            #expect(SelfLearningStore.isIncompleteDoneSummary(phrase.uppercased()))
            #expect(!SelfLearningStore.isHealthyPlaybook(goal: "Reconcile", steps: ["done: " + phrase]))
        }
        for summary in [
            "Draft saved, not sent",
            "Nothing was sent",
            "The file missing-invoice.txt does not exist.",
            "Created reconciliation.csv containing all rows marked 'not completed'.",
            "Filtered 4 invoices with status not completed into report.csv.",
            "Incomplete rows were written to report.csv.",
            "Created reconciliation.csv containing all rows marked ‘not completed’.",
            "Exported rows labeled \"failed to complete\" to report.csv."
        ] {
            #expect(!SelfLearningStore.isIncompleteDoneSummary(summary))
        }
        #expect(SelfLearningStore.isHealthyPlaybook(
            goal: "Export status rows",
            steps: ["open app Terminal", "done: Created reconciliation.csv containing all rows marked 'not completed'."]
        ))
        #expect(!SelfLearningStore.isHealthyPlaybook(
            goal: "Export status rows",
            steps: ["open app Finder", "done: Not completed: I am at step 18 of 20, too few steps to finish."]
        ))
    }

    @Test(arguments: [
        ("Not completed: I am at step 18 of 20, too few steps to finish.", "stopped", 0),
        ("Anna hasn't finished the report.", "stopped", 0),
        ("reconciliation.csv written; draft saved and not sent.", "completed", 1)
    ])
    func doneOutcome(summary: String, outcome: String, count: Int) async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        var config = ZeusConfig()
        config.provider = .demo
        config.interactionMode = .act
        config.reviewMode = .never
        config.fastCommandRoutingEnabled = false
        config.selfLearningEnabled = true
        config.useStreamingCommands = true
        config.enableVisualActionVerifier = false
        config.historyBackend = .jsonl

        let sessionID = "outcome-\(UUID().uuidString)"
        let store = SelfLearningStore(memoryURL: directory.appendingPathComponent("memory.json"))
        let session = AgentSession(
            sessionID: sessionID,
            goal: "Outcome check",
            config: config,
            planner: ColdPlanner(action: .done(summary: summary)),
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: directory.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            ocrProvider: { _, _ in [] },
            sessionsDirectory: directory,
            learningStore: store,
            notesStore: NotesStore(rootURL: directory.appendingPathComponent("notes")),
            taskQueueStore: TaskQueueStore(fileURL: directory.appendingPathComponent("tasks.json")),
            screenLockChecker: { false }
        )
        let result = await session.run(autoDenyConfirmations: true)
        if outcome == "stopped" {
            guard case let .failure(error) = result,
                  case let .stopped(reason) = error as? AgentSessionError else {
                Issue.record("Expected AgentSessionError.stopped for incomplete summary, got \(result)")
                return
            }
            #expect(reason == summary)
        } else {
            guard case let .success(returned) = result else {
                Issue.record("Expected .success for completed summary, got \(result)")
                return
            }
            #expect(returned == summary)
        }
        var spoken: [String] = []
        for await event in session.events {
            if case let .spoke(text) = event { spoken.append(text) }
        }
        #expect(spoken == (outcome == "stopped" ? [summary] : []))
        let transcript = try SessionTranscript.load(sessionID: sessionID, from: directory)
        #expect(transcript.outcome == outcome)
        #expect(transcript.finalSummary == summary)
        #expect(store.load().playbooks.count == count)
    }
}
