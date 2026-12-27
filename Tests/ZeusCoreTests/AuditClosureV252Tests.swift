import CoreGraphics
import Foundation
import os
import Testing
@testable import ZeusBrain
import ZeusCore
import ZeusDesktop
import ZeusUI
import ZeusVoice

@Suite("AuditClosureV252")
struct AuditClosureV252Tests {
    @Test(arguments: [ProviderKind.ollama, ProviderKind.lmstudio, ProviderKind.demo])
    func localOnlyDisablesDecision2InAgentSession(_ provider: ProviderKind) async {
        var config = ZeusConfig()
        config.provider = provider
        config.decision2Enabled = true

        let session = AgentSession(
            goal: "check privacy",
            config: config,
            planner: MockV252Planner(turns: [[]]),
            capturer: MockV252Capturer(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: makeTempDir().appendingPathComponent("audit.jsonl")),
            sessionsDirectory: makeTempDir()
        )
        #expect(await session.hasDecision2Judge == false)
    }

    @MainActor
    @Test(arguments: [ProviderKind.ollama, ProviderKind.lmstudio, ProviderKind.demo])
    func localOnlyDisablesDecision2InAppControllerSpeech(_ provider: ProviderKind) async throws {
        let tempDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let utterance = "open the notes app"
        let rules = SpeechDecisionModel.evaluate(utterance, isRunning: false, hasPendingConfirmation: false)
        #expect(rules.addressedConfidence > 0.25 && rules.addressedConfidence < 0.80)

        let cfgStore = ConfigStore(configURL: tempDir.appendingPathComponent("config.json"))
        let learnStore = SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json"))
        let controller = AppController(configStore: cfgStore, learningStore: learnStore)
        controller.config.provider = provider
        controller.config.decisionModelEnabled = true
        controller.config.decisionModelUseOllama = false
        controller.config.decision2Enabled = true
        controller.config.decision2ForVoiceIntent = true
        controller.isLiveVoiceMode = true
        controller.isRunning = false
        controller.isPaused = false
        controller.statusLabel = "Live Voice…"

        let callCount = OSAllocatedUnfairLock(initialState: 0)
        controller.decision2SpeechClassifier = { _, _, _, _ in
            callCount.withLock { $0 += 1 }
            return SpeechDecision(
                kind: .background,
                addressedConfidence: 0.1,
                isAddressedToMe: false,
                isDone: false,
                isRisky: false,
                reasons: ["test"],
                source: "decision2"
            )
        }

        controller.processVoiceTranscriptForTesting(utterance)
        try await Task.sleep(for: .milliseconds(150))
        #expect(callCount.withLock { $0 } == 0)
    }

    @Test func decision2GuideModeEmitsAnnotationNotClick() async throws {
        let tempDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let element = UIElementSummary(
            elementID: 7,
            role: "AXButton",
            title: "All Clear",
            frameX: 100,
            frameY: 120,
            frameWidth: 80,
            frameHeight: 36,
            normalizedCenterX: 140,
            normalizedCenterY: 138
        )
        let judge = MockV252Decision2Judge(targetAction: "el_7", clarityScore: 1.95)
        let driver = DryRunInputDriver()
        var config = ZeusConfig()
        config.provider = .deepseek
        config.interactionMode = .guide
        config.reviewMode = .safe
        config.fastCommandRoutingEnabled = false
        config.selfLearningEnabled = false
        config.maxSteps = 2

        let session = AgentSession(
            goal: "Highlight the clear button",
            config: config,
            planner: MockV252Planner(turns: [[.done(summary: "unexpected planner call")]]),
            capturer: MockV252Capturer(),
            inputDriver: driver,
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(frontmostAppName: "Calculator"), elements: [element]) },
            sessionsDirectory: tempDir,
            closeButtonInspector: { _ in nil },
            screenLockChecker: { false },
            decision2Judge: judge
        )

        let collected = Task<(annotations: [ScreenAnnotation], dryRuns: Int), Never> {
            var anns: [ScreenAnnotation] = []
            var dryRuns = 0
            for await event in session.events {
                switch event {
                case let .annotated(ann): anns.append(ann)
                case .dryRunPreview: dryRuns += 1
                default: break
                }
            }
            return (anns, dryRuns)
        }

        let result = await session.run(autoDenyConfirmations: true)
        let observed = await collected.value
        let summary = try result.get()

        #expect(summary.contains("annotate"))
        #expect(observed.dryRuns == 0)
        #expect(observed.annotations.count == 1)
        #expect(observed.annotations.first?.style == .callout)
        #expect(observed.annotations.first?.label == "All Clear")
        #expect(await driver.recordedOperations.isEmpty)

        // Non-element mutating actions (scroll_down) must escalate to the Guide planner instead of executing.
        let scrollJudge = MockV252Decision2Judge(targetAction: "scroll_down", clarityScore: 1.95)
        let planner = MockV252Planner(turns: [[.done(summary: "escalated to guide planner")]])
        let scrollSession = AgentSession(
            goal: "Scroll down gently",
            config: config,
            planner: planner,
            capturer: MockV252Capturer(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit-scroll.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(frontmostAppName: "Calculator"), elements: [element]) },
            sessionsDirectory: tempDir,
            closeButtonInspector: { _ in nil },
            screenLockChecker: { false },
            decision2Judge: scrollJudge
        )
        let scrollResult = try await scrollSession.run(autoDenyConfirmations: true).get()
        #expect(scrollResult == "escalated to guide planner")
        #expect(await planner.callCount == 1)
    }

    @Test func fastPathPasteRespectsSecureTextField() async {
        let secureContext = WindowContextSnapshot(
            frontmostAppName: "1Password",
            frontmostBundleID: "com.1password.1password",
            focusedRole: "AXSecureTextField",
            isSecureTextFieldFocused: true
        )
        #expect(SafetyGate.classifyRisk(action: .hotkey(keys: ["cmd", "v"]), context: secureContext) == .destructive)

        let tempDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let contextCalls = OSAllocatedUnfairLock(initialState: 0)
        let driver = DryRunInputDriver()
        var config = ZeusConfig()
        config.provider = .demo
        config.interactionMode = .act
        config.reviewMode = .safe
        config.fastCommandRoutingEnabled = true
        config.selfLearningEnabled = false

        let pasteSession = AgentSession(
            goal: "paste",
            config: config,
            planner: MockV252Planner(turns: [[]]),
            capturer: MockV252Capturer(),
            inputDriver: driver,
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit-paste.jsonl")),
            contextProvider: { _ in
                contextCalls.withLock { $0 += 1 }
                return AccessibilitySnapshot(windowContext: secureContext, elements: [])
            },
            sessionsDirectory: tempDir,
            screenLockChecker: { false }
        )

        let pasteResult = await pasteSession.run(autoDenyConfirmations: true)
        if case .success = pasteResult {
            Issue.record("Expected fast-path paste into AXSecureTextField to be denied/blocked")
        }
        #expect(contextCalls.withLock { $0 } == 1)
        #expect(await driver.recordedOperations.isEmpty)

        // Scrolling asks once which app is in front, and never scrolls a protected one.
        let scrollDriver = DryRunInputDriver()
        let scrollCalls = OSAllocatedUnfairLock(initialState: 0)
        let scrollSession = AgentSession(
            goal: "scroll down",
            config: config,
            planner: MockV252Planner(turns: [[]]),
            capturer: MockV252Capturer(),
            inputDriver: scrollDriver,
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit-scroll.jsonl")),
            contextProvider: { _ in
                scrollCalls.withLock { $0 += 1 }
                return AccessibilitySnapshot(windowContext: secureContext, elements: [])
            },
            sessionsDirectory: tempDir,
            screenLockChecker: { false }
        )
        let scrollResult = await scrollSession.run(autoDenyConfirmations: true)
        if case .success = scrollResult {
            Issue.record("Expected scrolling a protected app to be blocked")
        }
        #expect(await scrollDriver.recordedOperations.isEmpty)
        #expect(scrollCalls.withLock { $0 } == 1)
    }

    @Test func speedBenchmarkScrollDirectionAndLivePromptFPS() {
        #expect(SpeedBenchmark.transcriptMatchesExpectedFastCommand("scroll down", expectedPhrase: "scroll down") == true)
        #expect(SpeedBenchmark.transcriptMatchesExpectedFastCommand("scroll up", expectedPhrase: "scroll down") == false)
        #expect(GeminiLiveMultimodalClient.compactLivePrompt(interactionMode: .act, maxVideoFPS: 2.0).contains("2 fps"))
        #expect(GeminiLiveMultimodalClient.compactLivePrompt(interactionMode: .act, maxVideoFPS: 1.0).contains("1 fps"))
        #expect(EvalOptions.parse(["--live-duplex", "--json"]).liveDuplex == true)
        #expect(EvalOptions.parse(["--live-duplex", "--json"]).json == true)
    }

    @Test func liveDuplexProbeEnforcesTimeoutDuringConnect() async {
        final class HangingConnectBackend: LiveMultimodalBackend, @unchecked Sendable {
            let backendName = "hanging-connect-test"
            let maxVideoFPS = 1.0
            let audioSampleRate = 16_000
            let stream = AsyncStream<LiveMultimodalEvent>.makeStream()
            var events: AsyncStream<LiveMultimodalEvent> { stream.stream }
            let disconnects = OSAllocatedUnfairLock(initialState: 0)

            func connect(interactionMode: InteractionMode, speakAudio: Bool) async throws {
                try await Task.sleep(for: .seconds(60))
            }
            func sendAudioPCM16(_ pcmData: Data, sampleRate: Int) async {}
            func sendVideoFrame(_ jpegData: Data) async {}
            func sendText(_ text: String) async {}
            func sendToolResponse(callID: String, name: String, responseJSON: String) async {}
            func disconnect() async {
                disconnects.withLock { $0 += 1 }
                stream.continuation.finish()
            }
        }

        let backend = HangingConnectBackend()
        let result = await SkydiveEvalHarness.runLiveDuplexProbe(
            backend: backend,
            jpegData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            promptText: "READY",
            timeoutSeconds: 0.25
        )
        #expect(!result.passed)
        #expect(result.durationMs < 15_000)
        #expect(backend.disconnects.withLock { $0 } >= 1)
        #expect(result.details.contains("timed out") || result.details.contains("connect failed"))
    }

    @Test(arguments: [ProviderKind.ollama, ProviderKind.lmstudio, ProviderKind.demo])
    func liveDuplexEvalRefusesLocalOnlyProviders(_ provider: ProviderKind) async {
        var cfg = ZeusConfig()
        cfg.provider = provider
        let result = await SkydiveEvalHarness.runLiveDuplexSocketEval(config: cfg)
        #expect(!result.passed)
        #expect(result.details.contains("Local-only provider"))
    }

    @Test func liveDuplexProbeFailsOnOpenAIServerError() async {
        final class ServerErrorBackend: LiveMultimodalBackend, @unchecked Sendable {
            let backendName = "openai-realtime:test"
            let maxVideoFPS = 1.0
            let audioSampleRate = 24_000
            let stream = AsyncStream<LiveMultimodalEvent>.makeStream()
            var events: AsyncStream<LiveMultimodalEvent> { stream.stream }

            func connect(interactionMode: InteractionMode, speakAudio: Bool) async throws {
                stream.continuation.yield(.connected(backend: "openai-realtime"))
                stream.continuation.yield(.reconnecting(reason: "Invalid image payload"))
                stream.continuation.yield(.outputText("READY"))
                stream.continuation.finish()
            }
            func sendAudioPCM16(_ pcmData: Data, sampleRate: Int) async {}
            func sendVideoFrame(_ jpegData: Data) async {}
            func sendText(_ text: String) async {}
            func sendToolResponse(callID: String, name: String, responseJSON: String) async {}
            func disconnect() async {
                stream.continuation.finish()
            }
        }

        let result = await SkydiveEvalHarness.runLiveDuplexProbe(
            backend: ServerErrorBackend(),
            jpegData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            promptText: "READY",
            timeoutSeconds: 2.0
        )
        #expect(!result.passed)
        #expect(result.details.contains("Invalid image payload"))
    }
}

private func makeTempDir() -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-v252-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private actor MockV252Capturer: ScreenCapturing {
    private let frame: CapturedFrame
    init() {
        let geom = DisplayGeometry(
            displayID: 1,
            logicalOriginX: 0,
            logicalOriginY: 0,
            logicalWidth: 1000,
            logicalHeight: 1000,
            backingScaleFactor: 1.0,
            imageWidth: 100,
            imageHeight: 100
        )
        self.frame = CapturedFrame(
            geometry: geom,
            imageData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            mimeType: "image/jpeg",
            cgImage: nil,
            thumbnail16x16: Array(repeating: 0, count: 256)
        )
    }
    func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame { frame }
    func invalidateCachedFrame() async {}
    func clearFrameBarrier() async {}
    func currentFrameEpoch() async -> UInt64 { frame.epoch }
    func waitForSettledFrame(afterEpoch: UInt64, maxWaitMs: Int, maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame { frame }
}

private actor MockV252Planner: VisionPlannerClient {
    let turns: [[DesktopAction]]
    private(set) var callCount = 0
    init(turns: [[DesktopAction]]) { self.turns = turns }
    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .demo, model: "mock", latencyMs: 1, message: "OK")
    }
    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        PlannerResponse(toolCalls: [], assistantText: nil, modelUsed: "mock", latencyMs: 1)
    }
    nonisolated func streamNextStep(request: PlannerRequest) -> AsyncThrowingStream<PlannerStreamEvent, Error> {
        AsyncThrowingStream { cont in
            Task {
                let actions = await self.nextTurn()
                for action in actions {
                    cont.yield(.action(action))
                }
                cont.yield(.completed(modelUsed: "mock", latencyMs: 1, ttftMs: 1, usage: nil, rawAssistantText: nil))
                cont.finish()
            }
        }
    }
    private func nextTurn() -> [DesktopAction] {
        defer { callCount += 1 }
        return callCount < turns.count ? turns[callCount] : []
    }
}

private struct MockV252Decision2Judge: Decision2Judging {
    let targetAction: String
    let clarityScore: Double

    func judgeStep(
        goal: String,
        elements: [UIElementSummary],
        windowContext: WindowContextSnapshot,
        previousAction: String?,
        screenshotJPEG: Data?
    ) async throws -> Decision2StepVerdict {
        Decision2StepVerdict(
            targetAction: targetAction,
            confidence: 0.96,
            isDestructiveOrExternal: 0.01,
            promptInjectionDetected: 0.01,
            previousStepSucceeded: 0.95,
            clarityScore: clarityScore,
            usage: Decision2Usage(inputTokens: 120, outputTokens: 0, costUSD: 0.000012),
            latencyMs: 12
        )
    }

    func classifySpeech(
        transcript: String,
        isRunning: Bool,
        hasPendingConfirmation: Bool
    ) async throws -> Decision2SpeechVerdict {
        Decision2SpeechVerdict(
            intent: .command,
            confidence: 0.9,
            isRisky: 0.0,
            usage: Decision2Usage(inputTokens: 100, outputTokens: 0, costUSD: 0.00001),
            latencyMs: 10
        )
    }
}
