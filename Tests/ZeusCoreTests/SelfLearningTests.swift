import Foundation
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop

@Suite("SelfLearning")
struct SelfLearningTests {
    @Test("SelfLearningStore distills playbooks, scores relevance, tracks UI anchor confidence, and redacts secrets")
    func storeDistillsAndRedacts() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-learning-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json"))

        let summary = store.recordSessionOutcome(
            goal: "Compute 42 + 58 using key sk-secretapikeyvalue1234567890",
            appBundleID: "com.apple.calculator",
            appName: "Calculator",
            succeeded: true,
            steps: ["click \"4\"", "click \"2\"", "click \"+\"", "type \"Bearer secretToken998877\""],
            avgLatencyMs: 250,
            steeringDirectives: ["Prefer clicking Calculator buttons directly"],
            recoveredFromStuckLoop: true
        )
        #expect(summary?.contains("Calculator") == true)

        store.recordUIAnchor(
            appBundleID: "com.apple.calculator",
            label: "Equals",
            normalizedX: 820,
            normalizedY: 880,
            strategy: "query",
            succeeded: true
        )
        store.recordUIAnchor(
            appBundleID: "com.apple.calculator",
            label: "Equals",
            normalizedX: 822,
            normalizedY: 882,
            strategy: "query",
            succeeded: true
        )
        store.recordUIAnchor(
            appBundleID: "com.apple.calculator",
            label: "OldButton",
            normalizedX: 100,
            normalizedY: 100,
            strategy: "point",
            succeeded: false
        )

        let rawSaved = try String(contentsOf: tempDir.appendingPathComponent("memory.json"), encoding: .utf8)
        #expect(!rawSaved.contains("sk-secretapikeyvalue"))
        #expect(!rawSaved.contains("secretToken998877"))
        #expect(rawSaved.contains("[REDACTED]"))

        let guidance = store.retrieveGuidance(
            goal: "Compute 42 + 58",
            appBundleID: "com.apple.calculator",
            windowTitle: "Calculator"
        )
        #expect(guidance.playbooks.count == 1)
        #expect(guidance.anchors.contains { $0.label == "Equals" })
        #expect(!guidance.anchors.contains { $0.label == "OldButton" })
        #expect(guidance.lessons.count == 2)
        #expect(guidance.formattedPromptSection().contains("[LEARNED SELF-MEMORY"))
    }

    @Test("AgentSession learns from Run 1 and injects learned memory into Run 2")
    func endToEndTwoRunAgentLearning() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-learning-e2e-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json"))
        let sessionsDir = tempDir.appendingPathComponent("sessions")

        actor LearningTestPlanner: VisionPlannerClient {
            var observedLearnedSections: [String?] = []

            func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
                observedLearnedSections.append(request.learnedMemorySection)
                if request.step == 1 {
                    return PlannerResponse(
                        toolCalls: [ToolCallPayload(name: "click", argumentsJSON: "{\"target\":{\"x\":500,\"y\":500}}")],
                        assistantText: nil,
                        modelUsed: "mock-deepseek",
                        latencyMs: 25
                    )
                }
                return PlannerResponse(
                    toolCalls: [ToolCallPayload(name: "done", argumentsJSON: "{\"summary\":\"Calculated result.\"}")],
                    assistantText: "Done",
                    modelUsed: "mock-deepseek",
                    latencyMs: 20
                )
            }

            func ping() async throws -> PingResult {
                PingResult(ok: true, provider: .deepseek, model: "deepseek-flash", latencyMs: 1, message: "OK")
            }
        }

        var config = ZeusConfig()
        config.provider = .deepseek
        config.interactionMode = .act
        config.reviewMode = .safe
        config.selfLearningEnabled = true

        let calcContext = WindowContextSnapshot(
            frontmostAppName: "Calculator",
            frontmostBundleID: "com.apple.calculator",
            windowTitle: "Calculator"
        )
        let calcElements = [
            UIElementSummary(
                elementID: 1,
                role: "AXButton",
                title: "Equals",
                frameX: 700,
                frameY: 430,
                frameWidth: 80,
                frameHeight: 60,
                normalizedCenterX: 500,
                normalizedCenterY: 500
            )
        ]

        let planner1 = LearningTestPlanner()
        let session1 = AgentSession(
            goal: "Compute 12 + 8 in Calculator",
            config: config,
            planner: planner1,
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: calcContext, elements: calcElements) },
            sessionsDirectory: sessionsDir,
            learningStore: store
        )
        await session1.steer("Use exact keypad clicks")

        var learnedEvent: String?
        let listener = Task {
            for await event in session1.events {
                if case let .learned(msg) = event {
                    learnedEvent = msg
                }
            }
            return learnedEvent
        }

        let res1 = await session1.run(autoDenyConfirmations: true)
        let capturedLearnedEvent = await listener.value
        #expect((try? res1.get()) == "Calculated result.")
        #expect(capturedLearnedEvent?.contains("Calculator") == true)

        // Run 2 should automatically inject Run 1's playbook + steering lesson into PlannerRequest.learnedMemorySection
        let planner2 = LearningTestPlanner()
        let session2 = AgentSession(
            goal: "Compute 15 + 25 in Calculator",
            config: config,
            planner: planner2,
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: calcContext, elements: calcElements) },
            sessionsDirectory: sessionsDir,
            learningStore: store
        )
        let res2 = await session2.run(autoDenyConfirmations: true)
        #expect((try? res2.get()) == "Calculated result.")
        let run2Sections = await planner2.observedLearnedSections
        let step1Memory = run2Sections.first ?? nil
        #expect(step1Memory?.contains("[LEARNED SELF-MEMORY") == true)
        #expect(step1Memory?.contains("Use exact keypad clicks") == true)
        #expect(step1Memory?.contains("Compute 12 + 8 in Calculator") == true)
    }

    @Test("ZeusConfig preserves backwards compatibility when selfLearningEnabled key is omitted")
    func configBackwardsCompatibility() throws {
        let legacyJSON = """
        {
          "provider": "deepseek",
          "model": "deepseek-flash",
          "interactionMode": "act",
          "reviewMode": "safe"
        }
        """
        let decoded = try JSONDecoder().decode(ZeusConfig.self, from: Data(legacyJSON.utf8))
        #expect(decoded.provider == .deepseek)
        #expect(decoded.selfLearningEnabled == true)
    }

    @Test("Dry-run mode injects preview guidance, stops duplicate repeats cleanly, and never pollutes SelfLearningStore")
    func dryRunPreventsRepeatLoopsAndMemoryPollution() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-dryrun-guard-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json"))
        let sessionsDir = tempDir.appendingPathComponent("sessions")

        actor AlwaysClickPlanner: VisionPlannerClient {
            var observedReviewModes: [ReviewMode] = []
            var observedRecoveryHints: [String?] = []
            var callCount = 0

            func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
                callCount += 1
                observedReviewModes.append(request.reviewMode)
                observedRecoveryHints.append(request.recoveryHint)
                return PlannerResponse(
                    toolCalls: [ToolCallPayload(name: "click", argumentsJSON: "{\"target\":{\"element_id\":1}}")],
                    assistantText: nil,
                    modelUsed: "mock-deepseek",
                    latencyMs: 15
                )
            }

            func ping() async throws -> PingResult {
                PingResult(ok: true, provider: .deepseek, model: "deepseek-flash", latencyMs: 1, message: "OK")
            }
        }

        var config = ZeusConfig()
        config.provider = .deepseek
        config.interactionMode = .act
        config.reviewMode = .dryRun
        config.maxSteps = 10
        config.selfLearningEnabled = true

        let calcContext = WindowContextSnapshot(
            frontmostAppName: "Calculator",
            frontmostBundleID: "com.apple.calculator",
            windowTitle: "Calculator"
        )
        let calcElements = [
            UIElementSummary(
                elementID: 1,
                role: "AXButton",
                title: "7",
                frameX: 580,
                frameY: 720,
                frameWidth: 50,
                frameHeight: 50,
                normalizedCenterX: 500,
                normalizedCenterY: 500
            )
        ]

        let planner = AlwaysClickPlanner()
        let session = AgentSession(
            goal: "Click the 7 button in Calculator",
            config: config,
            planner: planner,
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: calcContext, elements: calcElements) },
            sessionsDirectory: sessionsDir,
            learningStore: store
        )

        let result = await session.run(autoDenyConfirmations: true)
        let summary = try result.get()
        #expect(summary.contains("Dry run previewed:"))

        let calls = await planner.callCount
        let modes = await planner.observedReviewModes
        let hints = await planner.observedRecoveryHints
        #expect(calls == 2)
        #expect(modes == [.dryRun, .dryRun])
        #expect(hints.count == 2)
        #expect(hints[0] == nil)
        #expect(hints[1]?.contains("DRY RUN PREVIEW MODE") == true)

        let transcriptFiles = try FileManager.default.contentsOfDirectory(at: sessionsDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "json" }
        #expect(transcriptFiles.count == 1)
        let transcriptData = try String(contentsOf: transcriptFiles[0], encoding: .utf8)
        #expect(transcriptData.contains("\"verdict\" : \"dry_run\"") || transcriptData.contains("\"verdict\":\"dry_run\""))

        let mem = store.load()
        #expect(mem.playbooks.isEmpty)
        #expect(mem.totalSessionsLearned == 0)
    }

    @Test("Max-step exhaustion never records a junk playbook into SelfLearningStore")
    func maxStepExhaustionSkipsPlaybookRecording() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-maxstep-guard-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json"))
        let sessionsDir = tempDir.appendingPathComponent("sessions")

        actor NeverDonePlanner: VisionPlannerClient {
            func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
                PlannerResponse(
                    toolCalls: [ToolCallPayload(name: "click", argumentsJSON: "{\"target\":{\"x\":500,\"y\":500}}")],
                    assistantText: nil,
                    modelUsed: "mock-deepseek",
                    latencyMs: 10
                )
            }

            func ping() async throws -> PingResult {
                PingResult(ok: true, provider: .deepseek, model: "deepseek-flash", latencyMs: 1, message: "OK")
            }
        }

        var config = ZeusConfig()
        config.provider = .deepseek
        config.interactionMode = .act
        config.reviewMode = .safe
        config.maxSteps = 2
        config.selfLearningEnabled = true
        config.includeAccessibilityContext = false

        let session = AgentSession(
            goal: "Click twice and never call done",
            config: config,
            planner: NeverDonePlanner(),
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in
                AccessibilitySnapshot(
                    windowContext: WindowContextSnapshot(
                        frontmostAppName: "Calculator",
                        frontmostBundleID: "com.apple.calculator",
                        windowTitle: "Calculator"
                    ),
                    elements: []
                )
            },
            sessionsDirectory: sessionsDir,
            learningStore: store
        )

        let result = await session.run(autoDenyConfirmations: true)
        guard case let .failure(error) = result else {
            Issue.record("Step exhaustion reported success")
            return
        }
        #expect(error.localizedDescription.contains("Reached max steps (2)"))
        let mem = store.load()
        #expect(mem.playbooks.isEmpty)
    }
}
