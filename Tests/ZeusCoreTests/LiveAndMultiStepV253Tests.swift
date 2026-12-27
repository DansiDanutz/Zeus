import CoreGraphics
import Foundation
import os
import Testing
@testable import ZeusBrain
import ZeusCore
import ZeusDesktop

@Suite("LiveAndMultiStepV253")
struct LiveAndMultiStepV253Tests {
    @Test func decision2ActModeContinuesMultiStepSession() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-v253-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let btn7 = UIElementSummary(
            elementID: 1,
            role: "AXButton",
            title: "7",
            frameX: 100,
            frameY: 120,
            frameWidth: 60,
            frameHeight: 40,
            normalizedCenterX: 130,
            normalizedCenterY: 140
        )
        let btnEq = UIElementSummary(
            elementID: 2,
            role: "AXButton",
            title: "Equals",
            frameX: 220,
            frameY: 120,
            frameWidth: 60,
            frameHeight: 40,
            normalizedCenterX: 250,
            normalizedCenterY: 140
        )

        let judge = StatefulDecision2Judge(sequence: [
            ("el_1", 1.92),
            ("el_2", 1.92),
            ("step_complete", 1.95),
        ])
        let planner = FailIfCalledV253Planner()
        let driver = DryRunInputDriver()

        var config = ZeusConfig()
        config.provider = .deepseek
        config.interactionMode = .act
        config.reviewMode = .never
        config.fastCommandRoutingEnabled = false
        config.selfLearningEnabled = false
        config.useStreamingCommands = false
        config.maxSteps = 4

        let session = AgentSession(
            goal: "Compute 7 then press equals",
            config: config,
            planner: planner,
            capturer: StaticV253Capturer(),
            inputDriver: driver,
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in
                AccessibilitySnapshot(
                    windowContext: WindowContextSnapshot(
                        frontmostAppName: "Calculator",
                        frontmostBundleID: "com.apple.calculator"
                    ),
                    elements: [btn7, btnEq]
                )
            },
            sessionsDirectory: tempDir,
            closeButtonInspector: { _ in nil },
            screenLockChecker: { false },
            decision2Judge: judge
        )

        let result = await session.run(autoDenyConfirmations: true)
        guard case let .success(summary) = result else {
            Issue.record("Expected multi-step Decision 2 session to succeed, got \(result)")
            return
        }

        #expect(summary.contains("The screen shows what you asked for"))
        #expect(!summary.hasPrefix("Fast-path:"))
        #expect(await planner.callCount == 0)

        let previousActions = await judge.recordedPreviousActions
        #expect(previousActions.count == 3)
        #expect(previousActions[0] == nil)
        let prev2 = previousActions[1] ?? ""
        #expect(prev2.contains("Step 1:"))
        #expect(prev2.contains("7") || prev2.contains("#1"))
        let prev3 = previousActions[2] ?? ""
        #expect(prev3.contains("Step 1:"))
        #expect(prev3.contains("Step 2:"))

        let ops = await driver.recordedOperations
        #expect(ops.contains { $0.contains("click(130, 140") })
        #expect(ops.contains { $0.contains("click(250, 140") })
    }

    @Test func geminiLiveSetupUsesAudioAndOutputTranscriptionWhenSilent() throws {
        let payload = GeminiLiveMultimodalClient.buildSetupPayload(
            model: "gemini-4-live",
            interactionMode: .guide,
            speakAudio: false
        )
        let setup = try #require(payload["setup"] as? [String: Any])
        let genCfg = try #require(setup["generationConfig"] as? [String: Any])
        #expect(genCfg["responseModalities"] as? [String] == ["AUDIO"])
        #expect(setup["outputAudioTranscription"] != nil)
    }

    @Test func geminiLiveParsesOutputTranscription() {
        let json = #"{"serverContent":{"outputTranscription":{"text":"READY"}}}"#
        let events = GeminiLiveMultimodalClient.parseServerMessage(data: Data(json.utf8))
        #expect(events == [.outputText("READY")])
    }

    @Test func webSocketCloseReasonFormatting() {
        let fallback = URLError(.networkConnectionLost)
        let withReason = GeminiLiveMultimodalClient.formatCloseReason(
            code: .policyViolation,
            reasonData: Data("bad field".utf8),
            fallbackError: fallback
        )
        #expect(withReason.contains("code=1008"))
        #expect(withReason.contains("bad field"))

        let invalid = GeminiLiveMultimodalClient.formatCloseReason(
            code: .invalid,
            reasonData: nil,
            fallbackError: fallback
        )
        #expect(invalid == fallback.localizedDescription)
    }
}

private actor StatefulDecision2Judge: Decision2Judging {
    private let sequence: [(String, Double)]
    private var index = 0
    private(set) var recordedPreviousActions: [String?] = []

    init(sequence: [(String, Double)]) {
        self.sequence = sequence
    }

    func judgeStep(
        goal: String,
        elements: [UIElementSummary],
        windowContext: WindowContextSnapshot,
        previousAction: String?,
        screenshotJPEG: Data?
    ) async throws -> Decision2StepVerdict {
        recordedPreviousActions.append(previousAction)
        let item = index < sequence.count ? sequence[index] : ("step_complete", 1.95)
        index += 1
        return Decision2StepVerdict(
            targetAction: item.0,
            confidence: 0.96,
            isDestructiveOrExternal: 0.01,
            promptInjectionDetected: 0.01,
            previousStepSucceeded: 1.0,
            clarityScore: item.1,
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

private actor FailIfCalledV253Planner: VisionPlannerClient {
    private(set) var callCount = 0

    func ping() async throws -> PingResult {
        callCount += 1
        return PingResult(ok: true, provider: .demo, model: "mock", latencyMs: 1, message: "OK")
    }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        callCount += 1
        throw NSError(domain: "v253-test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unexpected planner call"])
    }

    nonisolated func streamNextStep(request: PlannerRequest) -> AsyncThrowingStream<PlannerStreamEvent, Error> {
        AsyncThrowingStream { cont in
            Task {
                await self.recordUnexpectedCall()
                cont.finish(throwing: NSError(domain: "v253-test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unexpected stream call"]))
            }
        }
    }

    private func recordUnexpectedCall() {
        callCount += 1
    }
}

private actor StaticV253Capturer: ScreenCapturing {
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
