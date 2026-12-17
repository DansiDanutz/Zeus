import Foundation
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop

private actor FlakyMockPlanner: VisionPlannerClient {
    private var step1Attempts = 0

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        if request.step == 1 {
            step1Attempts += 1
            if step1Attempts == 1 {
                // Intentionally malformed extra key on step 1 attempt 1 to test bounded parse-repair retry.
                return PlannerResponse(
                    toolCalls: [ToolCallPayload(name: "click", argumentsJSON: "{\"target\":{\"x\":500,\"y\":300,\"bogus\":1}}")],
                    assistantText: nil,
                    modelUsed: "mock-deepseek",
                    latencyMs: 10
                )
            }
            return PlannerResponse(
                toolCalls: [ToolCallPayload(name: "click", argumentsJSON: "{\"target\":{\"x\":500,\"y\":300}}")],
                assistantText: "Retried cleanly with flat point.",
                modelUsed: "mock-deepseek",
                latencyMs: 12
            )
        }
        return PlannerResponse(
            toolCalls: [ToolCallPayload(name: "done", argumentsJSON: "{\"summary\":\"Recovered and clicked.\"}")],
            assistantText: "Done",
            modelUsed: "mock-deepseek",
            latencyMs: 10
        )
    }

    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .deepseek, model: "deepseek-flash", latencyMs: 5, message: "OK")
    }
}

@Suite("ProviderAndSession")
struct ProviderAndSessionTests {
    @Test("ModelCatalog defaults to DeepSeek deepseek-flash and hides text-only models by default (Freefall #759)")
    func modelCatalogDefaultsAndFiltering() {
        let defaultCfg = ZeusConfig()
        #expect(defaultCfg.provider == .deepseek)
        #expect(defaultCfg.model == "deepseek-flash")

        let visibleDeepSeek = ModelCatalog.models(for: .deepseek, includeNonVision: false)
        #expect(visibleDeepSeek.contains { $0.id == "deepseek-flash" })
        #expect(!visibleDeepSeek.contains { $0.id == "deepseek-v4-pro" })
        #expect(!visibleDeepSeek.contains { $0.id == "deepseek-reasoner" })

        let allDeepSeek = ModelCatalog.models(for: .deepseek, includeNonVision: true)
        #expect(allDeepSeek.contains { $0.id == "deepseek-v4-pro" })
    }

    @Test("PlannerPrompt embeds submitted image and logical dimensions (Valen-Team PR #52)")
    func plannerPromptEmbedsImageAndLogicalGeometry() {
        let geom = DisplayGeometry(
            logicalOriginX: 0,
            logicalOriginY: 0,
            logicalWidth: 2560,
            logicalHeight: 1440,
            pixelWidth: 5120,
            pixelHeight: 2880,
            backingScaleFactor: 2.0,
            imageWidth: 1440,
            imageHeight: 810
        )
        let msg = PlannerPrompt.frameUserMessage(
            goal: "Open API Platform",
            step: 1,
            maxSteps: 10,
            geometry: geom,
            windowContext: WindowContextSnapshot(frontmostAppName: "Safari", frontmostBundleID: "com.apple.Safari"),
            elements: [],
            excludedBlackoutApps: 2,
            recentHistory: [],
            steeringDirectives: ["Focus on top bar"],
            correctionFeedback: nil
        )
        #expect(msg.contains("submitted_image_px: 1440x810"))
        #expect(msg.contains("logical_display_pt: 2560x1440"))
        #expect(msg.contains("LIVE STEERING FROM USER"))
        #expect(msg.contains("privacy_shield_excluded_apps: 2"))
    }

    @Test("AgentSession completes offline Guide annotation demo and live steering")
    func agentSessionGuideDemoAndSteering() async throws {
        var config = ZeusConfig()
        config.provider = .demo
        config.interactionMode = .guide
        config.reviewMode = .dryRun
        config.includeAccessibilityContext = false

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-pas-1-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let driver = DryRunInputDriver()
        let session = AgentSession(
            goal: "Show me where the button is",
            config: config,
            planner: DemoScriptedClient(),
            capturer: SyntheticScreenCapture(),
            inputDriver: driver,
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            sessionsDirectory: tempDir.appendingPathComponent("sessions"),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json"))
        )

        await session.steer("Circle the center panel")
        var sawAnnotation = false
        var sawSteer = false
        let collector = Task {
            for await event in session.events {
                if case .annotated = event { sawAnnotation = true }
                if case .steered = event { sawSteer = true }
            }
            return (sawAnnotation, sawSteer)
        }

        let result = await session.run(autoDenyConfirmations: true)
        let observed = await collector.value
        #expect((try? result.get()) != nil)
        #expect(observed.0)
        #expect(observed.1)
        let ops = await driver.recordedOperations
        #expect(ops.isEmpty)
    }

    @Test("AgentSession self-heals malformed tool calls via bounded retry")
    func agentSessionSelfHealsMalformedToolCall() async {
        var config = ZeusConfig()
        config.provider = .deepseek
        config.reviewMode = .safe
        config.includeAccessibilityContext = false

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-pas-2-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let driver = DryRunInputDriver()
        let session = AgentSession(
            goal: "Click center",
            config: config,
            planner: FlakyMockPlanner(),
            capturer: SyntheticScreenCapture(),
            inputDriver: driver,
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            sessionsDirectory: tempDir.appendingPathComponent("sessions"),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json"))
        )

        let result = await session.run(autoDenyConfirmations: true)
        let ops = await driver.recordedOperations
        #expect((try? result.get()) == "Recovered and clicked.")
        #expect(ops.count == 1)
    }
}
