import CoreGraphics
import Foundation
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop
import ZeusVoice

@Suite("SkydiveParity")
struct SkydiveParityTests {
    @Test("VoiceSpeaker.sanitizeForSpeech strips markdown formatting and caps speech length")
    func voiceSpeakerSanitization() {
        let raw = """
        # Task Complete
        - Clicked **Submit** inside `Calculator` via [Skydive Guide](https://example.com)
        - Line 2   with extra   spaces
        """
        let clean = VoiceSpeaker.sanitizeForSpeech(raw, maxChars: 220)
        #expect(!clean.contains("**"))
        #expect(!clean.contains("`"))
        #expect(!clean.contains("https://example.com"))
        #expect(!clean.contains("\n"))
        #expect(clean.contains("Clicked Submit inside Calculator via Skydive Guide"))

        let truncated = VoiceSpeaker.sanitizeForSpeech(String(repeating: "word ", count: 60), maxChars: 40)
        #expect(truncated.count <= 42)
        #expect(truncated.hasSuffix("…"))
    }

    @Test("FastCommandRouter matches single-intent Act commands and rejects compound/non-app goals")
    func fastCommandRouting() {
        let fakeAppExists: (String) -> Bool = { name in
            name.lowercased() == "calculator" || name.lowercased() == "notes"
        }

        #expect(FastCommandRouter.match(goal: "open Calculator", interactionMode: .act, appExists: fakeAppExists) == .openApp(name: "Calculator"))
        #expect(FastCommandRouter.match(goal: "launch Notes!", interactionMode: .act, appExists: fakeAppExists) == .openApp(name: "Notes"))
        #expect(FastCommandRouter.match(goal: "scroll down", interactionMode: .act, appExists: fakeAppExists) == .scroll(target: nil, deltaX: 0, deltaY: -360))
        #expect(FastCommandRouter.match(goal: "copy", interactionMode: .act, appExists: fakeAppExists) == .hotkey(keys: ["cmd", "c"]))
        #expect(FastCommandRouter.match(goal: "paste", interactionMode: .act, appExists: fakeAppExists) == .hotkey(keys: ["cmd", "v"]))
        #expect(FastCommandRouter.match(goal: "undo", interactionMode: .act, appExists: fakeAppExists) == .hotkey(keys: ["cmd", "z"]))
        #expect(FastCommandRouter.match(goal: "clear annotations", interactionMode: .act, appExists: fakeAppExists) == .clearAnnotations)

        // Reject compound/multi-step prompts, Guide mode, and UI buttons named "Open ..."
        #expect(FastCommandRouter.match(goal: "open Calculator and compute 42 + 58", interactionMode: .act, appExists: fakeAppExists) == nil)
        #expect(FastCommandRouter.match(goal: "Open Account Settings", interactionMode: .act, appExists: fakeAppExists) == nil)
        #expect(FastCommandRouter.match(goal: "open Calculator", interactionMode: .guide, appExists: fakeAppExists) == nil)
    }

    @Test("AgentSession executes fast-path command with 0 VLM calls and respects Dry Run")
    func agentSessionFastPathAndDryRun() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-fastpath-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        actor CountingPlanner: VisionPlannerClient {
            var calls = 0
            func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
                calls += 1
                return PlannerResponse(toolCalls: [], assistantText: nil, modelUsed: "mock", latencyMs: 1)
            }
            func ping() async throws -> PingResult {
                PingResult(ok: true, provider: .deepseek, model: "deepseek-flash", latencyMs: 1, message: "OK")
            }
        }

        // 1. Live Act fast-path execution
        var liveConfig = ZeusConfig()
        liveConfig.provider = .deepseek
        liveConfig.interactionMode = .act
        liveConfig.reviewMode = .safe
        liveConfig.fastCommandRoutingEnabled = true

        let livePlanner = CountingPlanner()
        let liveDriver = DryRunInputDriver()
        let liveSession = AgentSession(
            goal: "open Calculator",
            config: liveConfig,
            planner: livePlanner,
            capturer: SyntheticScreenCapture(),
            inputDriver: liveDriver,
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl")),
            sessionsDirectory: tempDir.appendingPathComponent("sessions"),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json")),
            appExistsProvider: { $0.lowercased() == "calculator" }
        )

        let liveResult = try await liveSession.run(autoDenyConfirmations: true).get()
        #expect(liveResult.contains("Fast-path"))
        #expect(await livePlanner.calls == 0)
        #expect(await liveDriver.recordedOperations == ["openApp(Calculator)"])

        // 2. Dry-Run fast-path respects non-execution
        var dryConfig = liveConfig
        dryConfig.reviewMode = .dryRun
        let dryPlanner = CountingPlanner()
        let dryDriver = DryRunInputDriver()
        let drySession = AgentSession(
            goal: "open Calculator",
            config: dryConfig,
            planner: dryPlanner,
            capturer: SyntheticScreenCapture(),
            inputDriver: dryDriver,
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit-dry.jsonl")),
            sessionsDirectory: tempDir.appendingPathComponent("sessions-dry"),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory-dry.json")),
            appExistsProvider: { $0.lowercased() == "calculator" }
        )

        let dryResult = try await drySession.run(autoDenyConfirmations: true).get()
        #expect(dryResult.contains("Dry run previewed (fast-path)"))
        #expect(await dryPlanner.calls == 0)
        #expect(await dryDriver.recordedOperations.isEmpty)
    }

    @Test("Background AX click bypasses CGEvent click when successful and falls back seamlessly on miss")
    func backgroundAXClickAndFallback() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-bgax-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        actor SingleClickPlanner: VisionPlannerClient {
            func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
                if request.step == 1 {
                    return PlannerResponse(
                        toolCalls: [ToolCallPayload(name: "click", argumentsJSON: #"{"target":{"x":500,"y":500}}"#)],
                        assistantText: nil,
                        modelUsed: "mock",
                        latencyMs: 5
                    )
                }
                return PlannerResponse(
                    toolCalls: [ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Clicked"}"#)],
                    assistantText: nil,
                    modelUsed: "mock",
                    latencyMs: 5
                )
            }
            func ping() async throws -> PingResult {
                PingResult(ok: true, provider: .deepseek, model: "deepseek-flash", latencyMs: 1, message: "OK")
            }
        }

        final class Counter: @unchecked Sendable {
            var count = 0
        }

        var config = ZeusConfig()
        config.provider = .deepseek
        config.interactionMode = .act
        config.reviewMode = .safe
        config.includeAccessibilityContext = false
        config.preferBackgroundAXClicks = true
        config.fastCommandRoutingEnabled = false

        let hitCounter = Counter()
        let hitDriver = DryRunInputDriver()
        let hitSession = AgentSession(
            goal: "Click center via background AX",
            config: config,
            planner: SingleClickPlanner(),
            capturer: SyntheticScreenCapture(),
            inputDriver: hitDriver,
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit-hit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            sessionsDirectory: tempDir.appendingPathComponent("sessions-hit"),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory-hit.json")),
            backgroundPressProvider: { _, _ in
                hitCounter.count += 1
                return true
            },
            closeButtonInspector: { _ in nil }
        )
        _ = try await hitSession.run(autoDenyConfirmations: true).get()
        #expect(hitCounter.count == 1)
        #expect(await hitDriver.recordedOperations.isEmpty)

        let missCounter = Counter()
        let missDriver = DryRunInputDriver()
        let missSession = AgentSession(
            goal: "Click center falling back to CGEvent",
            config: config,
            planner: SingleClickPlanner(),
            capturer: SyntheticScreenCapture(),
            inputDriver: missDriver,
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit-miss.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            sessionsDirectory: tempDir.appendingPathComponent("sessions-miss"),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory-miss.json")),
            backgroundPressProvider: { _, _ in
                missCounter.count += 1
                return false
            },
            closeButtonInspector: { _ in nil }
        )
        _ = try await missSession.run(autoDenyConfirmations: true).get()
        #expect(missCounter.count == 1)
        #expect((await missDriver.recordedOperations).count == 1)
    }

    @Test("ZeusConfig decodes legacy JSON missing v0.4.0 fields with safe defaults")
    func legacyConfigV040Defaults() throws {
        let legacyJSON = """
        {
          "provider": "deepseek",
          "model": "deepseek-flash"
        }
        """
        let decoded = try JSONDecoder().decode(ZeusConfig.self, from: Data(legacyJSON.utf8))
        #expect(decoded.voiceSpeakBackEnabled == false)
        #expect(decoded.fastCommandRoutingEnabled == true)
        #expect(decoded.preferBackgroundAXClicks == false)
    }
}
