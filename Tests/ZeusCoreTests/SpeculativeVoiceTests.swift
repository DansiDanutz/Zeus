import CoreGraphics
import Foundation
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop
import ZeusVoice

private actor SpeculativeVerifyPlanner: VisionPlannerClient {
    private(set) var callCount = 0

    func increment() { callCount += 1 }
    func resetCalls() { callCount = 0 }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        callCount += 1
        return PlannerResponse(
            toolCalls: [ToolCallPayload(name: "click", argumentsJSON: #"{"target":{"point":{"x":500,"y":300}}}"#)],
            assistantText: "click 500 300\n",
            modelUsed: "deepseek-flash",
            latencyMs: 3
        )
    }

    nonisolated func streamNextStep(request: PlannerRequest) -> AsyncThrowingStream<PlannerStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            Task {
                await self.increment()
                continuation.yield(.action(.click(target: .point(PointSpec(x: 500, y: 300)), button: .left, clicks: 1)))
                continuation.yield(.completed(
                    modelUsed: "deepseek-flash",
                    latencyMs: 3,
                    ttftMs: 2,
                    usage: TokenUsage(inputTokens: 1200, cachedTokens: 600, outputTokens: 5),
                    rawAssistantText: "click 500 300\n"
                ))
                continuation.finish()
            }
        }
    }

    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .deepseek, model: "deepseek-flash", latencyMs: 1, message: "OK")
    }
}

private actor EpochMutableCapturer: ScreenCapturing {
    var epoch: UInt64 = 10
    private let inner = SyntheticScreenCapture()

    func advanceEpoch() { epoch += 1 }
    func currentFrameEpoch() async -> UInt64 { epoch }

    func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame {
        let base = try await inner.capture(maxDimension: maxDimension, blackoutBundleIDs: blackoutBundleIDs)
        return CapturedFrame(
            geometry: base.geometry,
            imageData: base.imageData,
            mimeType: base.mimeType,
            cgImage: base.cgImage,
            thumbnail16x16: base.thumbnail16x16,
            excludedAppCount: base.excludedAppCount,
            epoch: epoch
        )
    }
}

@Suite("SpeculativeVoice")
struct SpeculativeVoiceTests {
    @Test func stablePartialDetectorRequiresTwoMatchingPrefixesAndBlocksHesitation() {
        var detector = StablePartialClauseDetector()
        // Short / single noisy partial never fires.
        #expect(detector.ingest(partial: "click") == nil)
        #expect(detector.ingest(partial: "click the inbox") == nil)
        // Second identical stable partial >= 3 words & >= 12 chars fires once.
        #expect(detector.ingest(partial: "click the inbox button") == "click the inbox")
        // Same stable prefix doesn't re-fire spuriously.
        #expect(detector.ingest(partial: "click the inbox button now") == nil)

        var negationDetector = StablePartialClauseDetector()
        #expect(negationDetector.ingest(partial: "click the send button wait") == nil)
        #expect(negationDetector.ingest(partial: "click the send button wait") == nil)
    }

    @Test func isFinalCompatibleAcceptsCleanExtensionsAndRejectsNegations() {
        #expect(LiveSpeechRecognizer.isFinalCompatible(
            speculative: "click the inbox button",
            final: "click the inbox button please"
        ))
        #expect(LiveSpeechRecognizer.isFinalCompatible(
            speculative: "point out the chart peak",
            final: "Point out the chart peak!"
        ))

        // Late negations or pivots MUST fail closed.
        #expect(!LiveSpeechRecognizer.isFinalCompatible(
            speculative: "click the send button",
            final: "click the send button actually don't"
        ))
        #expect(!LiveSpeechRecognizer.isFinalCompatible(
            speculative: "open safari window",
            final: "open safari window no wait cancel"
        ))
        #expect(!LiveSpeechRecognizer.isFinalCompatible(
            speculative: "click the save icon",
            final: "click the archive folder instead"
        ))
    }

    @Test func speculativePreplanHasZeroPreFinalDispatchReusesCompatibleAndDiscardsNegatedOrStaleEpoch() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-p4-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var cfg = ZeusConfig()
        cfg.provider = .deepseek
        cfg.model = "deepseek-flash"
        cfg.interactionMode = .act
        cfg.reviewMode = .safe
        cfg.deepSeekFastMode = true
        cfg.useStreamingCommands = true
        cfg.selfLearningEnabled = false
        cfg.maxSteps = 1

        let planner = SpeculativeVerifyPlanner()
        let capturer = EpochMutableCapturer()

        // 1. Prepare speculative plan (structurally impossible to execute input).
        let preplan = await AgentSession.prepareSpeculativePlan(
            partialTranscript: "click the inbox icon",
            config: cfg,
            planner: planner,
            capturer: capturer
        )
        let validPlan = try #require(preplan)
        #expect(validPlan.actions.count == 1)
        #expect(validPlan.frameEpoch == 10)
        #expect(await planner.callCount == 1)

        // 2. Compatible final utterance reuses preplan with 0 additional planner calls!
        await planner.resetCalls()
        let hitDriver = DryRunInputDriver()
        let hitSession = AgentSession(
            goal: "click the inbox icon please",
            config: cfg,
            planner: planner,
            capturer: capturer,
            inputDriver: hitDriver,
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit-hit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            sessionsDirectory: tempDir,
            closeButtonInspector: { _ in nil },
            prefetchedPlan: validPlan
        )
        _ = await hitSession.run(autoDenyConfirmations: true)
        #expect(await planner.callCount == 0)
        let ops = await hitDriver.recordedOperations
        #expect(ops.count == 1 && ops[0].hasPrefix("click("))

        // 3. Late-negated final discards preplan and forces fresh planning.
        await planner.resetCalls()
        let negDriver = DryRunInputDriver()
        let negSession = AgentSession(
            goal: "click the inbox icon actually cancel",
            config: cfg,
            planner: planner,
            capturer: capturer,
            inputDriver: negDriver,
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit-neg.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            sessionsDirectory: tempDir,
            closeButtonInspector: { _ in nil },
            prefetchedPlan: validPlan
        )
        _ = await negSession.run(autoDenyConfirmations: true)
        #expect(await planner.callCount == 1)

        // 4. Screen change (frame epoch advance) invalidates parked plan cleanly.
        await capturer.advanceEpoch()
        await planner.resetCalls()
        let staleSession = AgentSession(
            goal: "click the inbox icon please",
            config: cfg,
            planner: planner,
            capturer: capturer,
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit-stale.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            sessionsDirectory: tempDir,
            closeButtonInspector: { _ in nil },
            prefetchedPlan: validPlan
        )
        _ = await staleSession.run(autoDenyConfirmations: true)
        #expect(await planner.callCount == 1)
    }
}
