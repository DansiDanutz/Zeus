import Foundation
import Testing
@testable import ZeusBrain
import ZeusCore
import ZeusDesktop

private let guiGoal = "Use TextEdit and Mail only — do not open Terminal. Review the notes."

struct MultiAppStepBudgetV2710Tests {
    @Test func defaultsAndGuidance() throws {
        #expect(ZeusConfig().maxSteps == 30)
        #expect(try JSONDecoder().decode(ZeusConfig.self, from: Data("{}".utf8)).maxSteps == 30)
        let prompt = PlannerPrompt.systemPrompt(interactionMode: .act)
        #expect(prompt.contains("Cmd+O → Cmd+Shift+G, type the exact full file path"))
        #expect(prompt.contains("if prefixed with …/truncated, scroll and inspect the earlier visible sections on screen"))
        #expect(prompt.contains("before pressing Cmd+W"))
        for mode in InteractionMode.allCases {
            #expect(PlannerPrompt.streamingSystemPrompt(interactionMode: mode).count < 1_500)
        }
    }

    @Test func handoffLimits() {
        func limit(_ steps: Int, _ goal: String, output: Bool = false, draft: Bool = false) -> Int {
            AgentSession.effectiveStepLimit(configuredMaxSteps: steps, goal: goal,
                hasOutputFiles: output, needsDraft: draft)
        }
        #expect(limit(20, "Open Notes") == 20)
        #expect(limit(20, "Save notes", output: true) == 20)
        #expect(limit(20, "Draft a reply", draft: true) == 20)
        #expect(limit(20, "Save and attach", output: true, draft: true) == 32)
        let relativeGoal = "Save the results to out/reconciliation.csv, then create a draft email in Mail"
        #expect(AgentSession.goalRequestsOutputFile(relativeGoal))
        #expect(!AgentSession.goalRequestsOutputFile("Summarize notes"))
        #expect(limit(20, relativeGoal, output: AgentSession.goalRequestsOutputFile(relativeGoal), draft: true) == 32)
        for goal in [guiGoal, "don't open Terminal", "without Terminal", "no Terminal", "do not use shell"] {
            #expect(limit(20, goal) == 32)
        }
        for steps in [4, 10, 70] {
            #expect(limit(steps, guiGoal, output: true, draft: true) == steps)
        }
        #expect(limit(40, guiGoal, output: true, draft: false) == 40)
        #expect(limit(20, guiGoal, output: true, draft: true) == 70)
        #expect(limit(50, guiGoal, output: true, draft: true) == 70)
        #expect(limit(0, guiGoal) == 1)
    }

    @Test func continuesPastSavedLimit() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        var config = ZeusConfig()
        config.maxSteps = 20
        config.interactionMode = .act
        config.reviewMode = .safe
        config.fastCommandRoutingEnabled = false
        config.selfLearningEnabled = false
        config.useStreamingCommands = false
        config.enableLocalROIGrounder = false
        config.enableVisualActionVerifier = false
        config.decision2Enabled = false
        config.speedProfile = .fastest
        let planner = BudgetPlanner()
        let session = AgentSession(goal: guiGoal, config: config, planner: planner,
            capturer: SyntheticScreenCapture(), inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: dir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(
                frontmostAppName: "TextEdit", frontmostBundleID: "com.apple.TextEdit",
                windowTitle: "Notes", focusedRole: "AXTextArea"), elements: []) },
            ocrProvider: { _, _ in [] }, sessionsDirectory: dir, screenLockChecker: { false })
        let result = await session.run(autoDenyConfirmations: true)
        _ = try result.get()
        #expect(await planner.limits == Array(repeating: 32, count: 22))
        #expect(await session.lastTranscript?.outcome == "completed")
    }
}

private actor BudgetPlanner: VisionPlannerClient {
    private(set) var limits: [Int] = []
    func ping() async throws -> PingResult { throw CancellationError() }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        limits.append(request.maxSteps)
        let call = request.step == 22
            ? ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Finished"}"#)
            : ToolCallPayload(name: "type_text", argumentsJSON: #"{"text":"Note \#(request.step)"}"#)
        return PlannerResponse(toolCalls: [call], assistantText: nil, modelUsed: "deepseek-chat", latencyMs: 1)
    }
}
