import Foundation
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop

private actor OutcomePlannerV271: VisionPlannerClient {
    private let action: DesktopAction

    init(action: DesktopAction) {
        self.action = action
    }

    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .demo, model: "outcome-v271", latencyMs: 1, message: "OK")
    }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        PlannerResponse(toolCalls: [], assistantText: nil, modelUsed: "outcome-v271", latencyMs: 1)
    }

    nonisolated func streamNextStep(request: PlannerRequest) -> AsyncThrowingStream<PlannerStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.action(action))
            continuation.yield(.completed(modelUsed: "outcome-v271", latencyMs: 1, ttftMs: 1, usage: nil, rawAssistantText: nil))
            continuation.finish()
        }
    }
}

@Suite("Session outcomes v2.7.1")
struct SessionOutcomeV271Tests {
    private func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-outcome-v271-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func runSession(
        action: DesktopAction,
        maxSteps: Int = 3
    ) async throws -> (result: Result<String, Error>, transcript: SessionTranscript) {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        var config = ZeusConfig()
        config.provider = .demo
        config.interactionMode = .act
        config.reviewMode = .never
        config.fastCommandRoutingEnabled = false
        config.selfLearningEnabled = false
        config.useStreamingCommands = true
        config.enableVisualActionVerifier = false
        config.historyBackend = .jsonl
        config.maxSteps = maxSteps

        let sessionID = "outcome-\(UUID().uuidString)"
        let session = AgentSession(
            sessionID: sessionID,
            goal: "Outcome check",
            config: config,
            planner: OutcomePlannerV271(action: action),
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: directory.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            ocrProvider: { _, _ in [] },
            sessionsDirectory: directory,
            learningStore: SelfLearningStore(memoryURL: directory.appendingPathComponent("memory.json")),
            notesStore: NotesStore(rootURL: directory.appendingPathComponent("notes")),
            taskQueueStore: TaskQueueStore(fileURL: directory.appendingPathComponent("tasks.json")),
            screenLockChecker: { false }
        )
        let result = await session.run(autoDenyConfirmations: true)
        let transcript = try SessionTranscript.load(sessionID: sessionID, from: directory)
        return (result, transcript)
    }

    private func makeTranscript(lastVerdict: String? = nil) -> SessionTranscript {
        var transcript = SessionTranscript(
            sessionID: "outcome-\(UUID().uuidString)",
            goal: "Outcome check",
            provider: .demo,
            model: "outcome-v271",
            interactionMode: .act,
            reviewMode: .safe
        )
        if let lastVerdict {
            transcript.append(TranscriptStep(step: 1, actionSummary: "step", risk: "low", verdict: lastVerdict))
        }
        return transcript
    }

    @Test("Ending with askUser persists asked_user")
    func askUserOutcome() async throws {
        let run = try await runSession(action: .askUser(question: "Need permission?"))
        #expect(run.transcript.outcome == "asked_user")
        #expect(run.transcript.finalSummary?.contains("Need permission?") == true)
    }

    @Test("Ending with done persists completed")
    func doneOutcome() async throws {
        let run = try await runSession(action: .done(summary: "All set"))
        #expect(run.transcript.outcome == "completed")
    }

    @Test("Exhausting max steps persists stopped")
    func maxStepsOutcome() async throws {
        let run = try await runSession(action: .wait(seconds: 0.01), maxSteps: 1)
        #expect(run.transcript.outcome == "stopped")
        #expect(run.transcript.finalSummary?.contains("max steps") == true)
    }

    @Test("finalize(with:) distinguishes questions from completions")
    func finalizeOutcomes() {
        var byVerdict = makeTranscript(lastVerdict: "ask_user")
        byVerdict.finalize(with: .success("q"))
        #expect(byVerdict.outcome == "asked_user")

        var byFlag = makeTranscript()
        byFlag.finalize(with: .success("q"), askedUser: true)
        #expect(byFlag.outcome == "asked_user")

        var plain = makeTranscript(lastVerdict: "done")
        plain.finalize(with: .success("q"))
        #expect(plain.outcome == "completed")
    }

    @Test("SQLite history round-trips asked_user")
    func sqliteRoundTrip() throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try SQLiteHistoryStore(url: directory.appendingPathComponent("history.sqlite"))
        defer { store.close() }

        var transcript = makeTranscript(lastVerdict: "ask_user")
        transcript.finalize(with: .success("Need permission?"))
        try store.upsert(transcript)

        #expect(try store.transcript(sessionID: transcript.sessionID).outcome == "asked_user")
        #expect(store.recent(limit: 1).first?.outcome == "asked_user")
    }
}
