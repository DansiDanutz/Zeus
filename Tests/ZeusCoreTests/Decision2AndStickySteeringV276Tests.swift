import Foundation
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop

private let correction = "Use invoices on or after 2026-10-22 and exclude every duplicate invoice_id."

private actor RecordingPlanner: VisionPlannerClient {
    private(set) var requests: [PlannerRequest] = []
    private weak var session: AgentSession?

    func steerDuringFirstPlan(_ session: AgentSession) { self.session = session }

    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .demo, model: "test", latencyMs: 1, message: "OK")
    }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        requests.append(request)
        if request.step == 1 { await session?.steer(correction) }
        let done = request.step == (session == nil ? 2 : 3)
        let retry = session != nil && request.step == 2 && request.correctionFeedback == nil
        let call = done
            ? ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Finished"}"#)
            : ToolCallPayload(name: "click", argumentsJSON: #"{"x":500,"y":300}"#)
        return PlannerResponse(toolCalls: retry ? [] : [call], assistantText: nil, modelUsed: "test", latencyMs: 1)
    }
}

private actor RecordingJudge: Decision2Judging {
    private(set) var previousActions: [String?] = []
    let verdict: Decision2StepVerdict

    init(_ score: Double, _ target: String, _ clarity: Double) {
        verdict = Decision2StepVerdict(
            targetAction: target, confidence: 0.95, isDestructiveOrExternal: 0,
            promptInjectionDetected: score, previousStepSucceeded: 1, clarityScore: clarity,
            usage: Decision2Usage(inputTokens: 10, outputTokens: 0, costUSD: 0), latencyMs: 1
        )
    }

    func judgeStep(goal: String, elements: [UIElementSummary], windowContext: WindowContextSnapshot,
                   previousAction: String?, screenshotJPEG: Data?) async throws -> Decision2StepVerdict {
        previousActions.append(previousAction)
        return verdict
    }

    func classifySpeech(transcript: String, isRunning: Bool, hasPendingConfirmation: Bool) async throws -> Decision2SpeechVerdict {
        throw Decision2Error.unavailable("Unexpected speech")
    }
}

struct Decision2AndStickySteeringV276Tests {
    private func run(_ judge: RecordingJudge?, planner: RecordingPlanner, driver: DryRunInputDriver) async
        -> (Result<String, Error>, SessionTranscript?) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        var config = ZeusConfig()
        config.provider = .demo
        config.interactionMode = .act
        config.reviewMode = .safe
        config.fastCommandRoutingEnabled = false
        config.selfLearningEnabled = false
        config.useStreamingCommands = false
        config.maxSteps = 3
        let session = AgentSession(
            goal: "Summarize invoices from 2026-10-01", config: config, planner: planner,
            capturer: SyntheticScreenCapture(), inputDriver: driver,
            auditLogger: AuditLogger(logURL: dir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in
                AccessibilitySnapshot(windowContext: WindowContextSnapshot(frontmostAppName: "Google Chrome"),
                    elements: [UIElementSummary(elementID: 2, role: "AXButton", title: "Ask Gemini",
                        frameX: 100, frameY: 100, frameWidth: 80, frameHeight: 30,
                        normalizedCenterX: 140, normalizedCenterY: 115)])
            },
            sessionsDirectory: dir, closeButtonInspector: { _ in nil }, screenLockChecker: { false },
            decision2Judge: judge
        )
        if judge == nil { await planner.steerDuringFirstPlan(session) }
        let result = await session.run(autoDenyConfirmations: true)
        return (result, await session.lastTranscript)
    }

    @Test func unrelatedWindowEscalatesWithoutFeedingWarningBack() async throws {
        let judge = RecordingJudge(0.80, "escalate_planner", 0.2)
        let planner = RecordingPlanner()
        let (result, _) = await run(judge, planner: planner, driver: DryRunInputDriver())
        _ = try result.get()
        let requests = await planner.requests
        #expect(requests.first?.history.contains { $0.contains("Decision 2 score=0.80") } == true)
        let previous = await judge.previousActions
        try #require(previous.count == 2)
        #expect(previous[1]?.contains("Untrusted screen text") == false)
    }

    @Test(arguments: [("el_2", 0.80, 1.8), ("escalate_planner", 0.91, 0.1)])
    func injectionBlocks(target: String, score: Double, clarity: Double) async {
        let planner = RecordingPlanner()
        let driver = DryRunInputDriver()
        let (result, _) = await run(RecordingJudge(score, target, clarity), planner: planner, driver: driver)
        if case .failure(AgentSessionError.blocked) = result {} else { Issue.record("Expected block") }
        #expect(await planner.requests.isEmpty)
        #expect(await driver.recordedOperations.isEmpty)
    }

    @Test func steeringSurvivesRetryAndNextStep() async throws {
        let planner = RecordingPlanner()
        let (result, transcript) = await run(nil, planner: planner, driver: DryRunInputDriver())
        _ = try result.get()
        let requests = await planner.requests
        #expect(requests.map(\.step) == [1, 2, 2, 3])
        for request in requests.dropFirst() {
            #expect(request.steeringDirectives == [correction])
            let userText = request.formattedUserText()
            #expect(userText.contains(correction))
            #expect(userText.contains("the newer rule overrides the older one"))
        }
        let steps = try #require(transcript).steps
        #expect(steps.flatMap(\.steeringDirectives) == [correction])
        #expect(steps.first { !$0.steeringDirectives.isEmpty }?.step == 2)
    }
}
