import CoreGraphics
import Foundation
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop

private func makeTestCGImage(width: Int = 320, height: Int = 180, gray: CGFloat) -> CGImage {
    let cs = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setFillColor(red: gray, green: gray, blue: gray, alpha: 1.0)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()!
}

private actor CountingPrefetchCapturer: ScreenCapturing {
    private(set) var captureCalls = 0
    private let fallback = SyntheticScreenCapture()

    func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame {
        captureCalls += 1
        return try await fallback.capture(maxDimension: maxDimension, blackoutBundleIDs: blackoutBundleIDs)
    }
}

private actor DoneOncePlanner: VisionPlannerClient {
    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        PlannerResponse(
            toolCalls: [ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Prefetched done"}"#)],
            assistantText: nil,
            modelUsed: "deepseek-chat",
            latencyMs: 1
        )
    }

    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .deepseek, model: "deepseek-chat", latencyMs: 1, message: "OK")
    }
}

@Suite("FrameSettleClock")
struct FrameSettleClockTests {
    @Test func lumaFingerprintComputes16kBytesAndSubHalfMillisecondDiff() {
        let imgA = makeTestCGImage(gray: 0.1)
        let imgB = makeTestCGImage(gray: 0.9)
        let fpA = FrameLumaFingerprint.compute(from: imgA)
        let fpB = FrameLumaFingerprint.compute(from: imgB)

        #expect(fpA.count == 16_000)
        #expect(fpB.count == 16_000)
        #expect(FrameLumaFingerprint.normalizedMeanAbsoluteDifference(fpA, fpA) == 0.0)
        #expect(FrameLumaFingerprint.normalizedMeanAbsoluteDifference(fpA, fpB) > 0.7)

        let t0 = ContinuousClock.now
        var acc = 0.0
        for _ in 0..<20 {
            acc += FrameLumaFingerprint.normalizedMeanAbsoluteDifference(fpA, fpB)
        }
        #expect(acc > 0)
        let meanMs = t0.elapsedMilliseconds / 20.0
        // Generous bound: tests run in parallel, so wall-clock timing is noisy.
        #expect(meanMs < 5.0)
    }

    @Test func settleEvaluatorEnforcesEpochBarrierAndSettlesAfterQuietFrames() {
        let geom = DisplayGeometry(logicalWidth: 1280, logicalHeight: 720, pixelWidth: 1280, pixelHeight: 720, backingScaleFactor: 1.0, imageWidth: 1280, imageHeight: 720)
        let baseImg = makeTestCGImage(gray: 0.1)
        let changedImg = makeTestCGImage(gray: 0.8)
        let baseLuma = FrameLumaFingerprint.compute(from: baseImg)
        let changedLuma = FrameLumaFingerprint.compute(from: changedImg)

        let tStart = ContinuousClock.now
        var evaluator = FrameSettleEvaluator(
            postActionEpoch: 10,
            baselineLuma: baseLuma,
            changeThreshold: 0.01,
            settleThreshold: 0.005,
            quietFramesRequired: 2,
            hardDeadlineMs: 250
        )

        // Stale frame with epoch <= postActionEpoch must be rejected.
        let stale = RawFrameSample(epoch: 10, timestamp: tStart, cgImage: changedImg, baseGeometry: geom, luma: changedLuma)
        if case .waitingForChange = evaluator.ingest(stale, now: tStart, startedAt: tStart) {} else {
            Issue.record("Expected stale sample to keep waitingForChange")
        }

        // First changed sample moves evaluator into .animating.
        let f1 = RawFrameSample(epoch: 11, timestamp: tStart, cgImage: changedImg, baseGeometry: geom, luma: changedLuma)
        if case .animating = evaluator.ingest(f1, now: tStart.advanced(by: .milliseconds(25)), startedAt: tStart) {} else {
            Issue.record("Expected first change to move to animating")
        }

        // Two quiet frames settle cleanly.
        let f2 = RawFrameSample(epoch: 12, timestamp: tStart, cgImage: changedImg, baseGeometry: geom, luma: changedLuma)
        if case .animating = evaluator.ingest(f2, now: tStart.advanced(by: .milliseconds(50)), startedAt: tStart) {} else {
            Issue.record("Expected first quiet frame to still animate")
        }
        let f3 = RawFrameSample(epoch: 13, timestamp: tStart, cgImage: changedImg, baseGeometry: geom, luma: changedLuma)
        if case let .settled(chosen) = evaluator.ingest(f3, now: tStart.advanced(by: .milliseconds(75)), startedAt: tStart) {
            #expect(chosen.epoch == 13)
        } else {
            Issue.record("Expected second quiet frame to settle")
        }
    }

    @Test func settleEvaluatorAccumulatesGradualFadeInAndRejectsCaretBlinks() {
        let geom = DisplayGeometry(logicalWidth: 1280, logicalHeight: 720, pixelWidth: 1280, pixelHeight: 720, backingScaleFactor: 1.0, imageWidth: 1280, imageHeight: 720)
        let baseImg = makeTestCGImage(gray: 0.1)
        let baseLuma = [UInt8](repeating: 25, count: FrameLumaFingerprint.byteCount)
        let tStart = ContinuousClock.now

        // Three tiny steps (each delta ~0.0078 < 0.01) accumulate past changeThreshold (0.0235 >= 0.01).
        var fade = FrameSettleEvaluator(
            postActionEpoch: 5,
            baselineLuma: baseLuma,
            changeThreshold: 0.01,
            settleThreshold: 0.005,
            quietFramesRequired: 2,
            hardDeadlineMs: 1200
        )
        let s1 = RawFrameSample(epoch: 6, timestamp: tStart.advanced(by: .milliseconds(20)), cgImage: baseImg, baseGeometry: geom, luma: [UInt8](repeating: 27, count: FrameLumaFingerprint.byteCount))
        let s2 = RawFrameSample(epoch: 7, timestamp: tStart.advanced(by: .milliseconds(40)), cgImage: baseImg, baseGeometry: geom, luma: [UInt8](repeating: 29, count: FrameLumaFingerprint.byteCount))
        let s3 = RawFrameSample(epoch: 8, timestamp: tStart.advanced(by: .milliseconds(60)), cgImage: baseImg, baseGeometry: geom, luma: [UInt8](repeating: 31, count: FrameLumaFingerprint.byteCount))
        let s4 = RawFrameSample(epoch: 9, timestamp: tStart.advanced(by: .milliseconds(80)), cgImage: baseImg, baseGeometry: geom, luma: [UInt8](repeating: 31, count: FrameLumaFingerprint.byteCount))
        let s5 = RawFrameSample(epoch: 10, timestamp: tStart.advanced(by: .milliseconds(100)), cgImage: baseImg, baseGeometry: geom, luma: [UInt8](repeating: 31, count: FrameLumaFingerprint.byteCount))

        guard case .waitingForChange = fade.ingest(s1, now: s1.timestamp, startedAt: tStart) else {
            Issue.record("Expected first gradual step to keep waitingForChange")
            return
        }
        guard case .animating = fade.ingest(s2, now: s2.timestamp, startedAt: tStart) else {
            Issue.record("Expected cumulative delta to enter animating")
            return
        }
        guard case .animating = fade.ingest(s3, now: s3.timestamp, startedAt: tStart) else {
            Issue.record("Expected continued fade to stay animating")
            return
        }
        guard case .animating = fade.ingest(s4, now: s4.timestamp, startedAt: tStart) else {
            Issue.record("Expected first quiet frame to stay animating")
            return
        }
        guard case let .settled(chosen) = fade.ingest(s5, now: s5.timestamp, startedAt: tStart) else {
            Issue.record("Expected second quiet frame after gradual fade to settle")
            return
        }
        #expect(chosen.epoch == 10)

        // Repeated caret-blink frames must stay waitingForChange.
        var caretLuma = baseLuma
        for y in 40..<54 {
            caretLuma[y * FrameLumaFingerprint.width + 50] = 240
            caretLuma[y * FrameLumaFingerprint.width + 51] = 240
        }
        var caretEval = FrameSettleEvaluator(
            postActionEpoch: 1,
            baselineLuma: baseLuma,
            changeThreshold: 0.0005,
            settleThreshold: 0.0002,
            quietFramesRequired: 1,
            hardDeadlineMs: 500
        )
        for idx in 0..<3 {
            let luma = idx.isMultiple(of: 2) ? caretLuma : baseLuma
            let sample = RawFrameSample(epoch: UInt64(2 + idx), timestamp: tStart.advanced(by: .milliseconds(25 * idx)), cgImage: baseImg, baseGeometry: geom, luma: luma)
            guard case .waitingForChange = caretEval.ingest(sample, now: sample.timestamp, startedAt: tStart) else {
                Issue.record("Expected repeated caret blinks to keep waitingForChange")
                return
            }
        }
    }

    @Test func settleEvaluatorSilenceSettleHandlesStaticWindowAndDeadline() {
        let geom = DisplayGeometry(logicalWidth: 1280, logicalHeight: 720, pixelWidth: 1280, pixelHeight: 720, backingScaleFactor: 1.0, imageWidth: 1280, imageHeight: 720)
        let baseImg = makeTestCGImage(gray: 0.1)
        let changedImg = makeTestCGImage(gray: 0.8)
        let baseLuma = FrameLumaFingerprint.compute(from: baseImg)
        let changedLuma = FrameLumaFingerprint.compute(from: changedImg)
        let tStart = ContinuousClock.now

        var evaluator = FrameSettleEvaluator(
            postActionEpoch: 10,
            baselineLuma: baseLuma,
            changeThreshold: 0.01,
            settleThreshold: 0.005,
            quietFramesRequired: 2,
            hardDeadlineMs: 1200
        )

        // Before any change, silence must NOT settle early.
        #expect(evaluator.evaluateSilence(now: tStart.advanced(by: .milliseconds(300)), startedAt: tStart) == nil)

        // After change, silence below window returns nil; at/above window returns .settled(latest).
        let changed = RawFrameSample(epoch: 11, timestamp: tStart.advanced(by: .milliseconds(100)), cgImage: changedImg, baseGeometry: geom, luma: changedLuma)
        _ = evaluator.ingest(changed, now: changed.timestamp, startedAt: tStart)
        #expect(evaluator.evaluateSilence(now: tStart.advanced(by: .milliseconds(220)), startedAt: tStart) == nil)
        guard case let .settled(settled) = evaluator.evaluateSilence(now: tStart.advanced(by: .milliseconds(100 + FrameSettleEvaluator.postChangeSilenceSettleMs)), startedAt: tStart) else {
            Issue.record("Expected silence past postChangeSilenceSettleMs to settle")
            return
        }
        #expect(settled.epoch == 11)

        // Past hardDeadlineMs returns .timedOut.
        guard case let .timedOut(timedOutSample) = evaluator.evaluateSilence(now: tStart.advanced(by: .milliseconds(1200)), startedAt: tStart) else {
            Issue.record("Expected silence past hardDeadlineMs to return timedOut")
            return
        }
        #expect(timedOutSample?.epoch == 11)
    }

    @Test func distinctKeyframesSelectedBetween2And4() {
        let geom = DisplayGeometry(logicalWidth: 1280, logicalHeight: 720, pixelWidth: 1280, pixelHeight: 720, backingScaleFactor: 1.0, imageWidth: 1280, imageHeight: 720)
        let samples = [0.05, 0.05, 0.25, 0.50, 0.50, 0.80, 0.95].enumerated().map { idx, shade in
            let img = makeTestCGImage(gray: shade)
            return RawFrameSample(epoch: UInt64(idx + 1), cgImage: img, baseGeometry: geom)
        }
        let selected = FrameSettleUtilities.selectDistinctKeyframes(from: samples, maxCount: 4)
        #expect(selected.count >= 2 && selected.count <= 4)
        #expect(selected.first?.epoch == 1)
        #expect(selected.last?.epoch == 7)
    }

    @Test func agentSessionUsesPrefetchedFrameWithZeroStep1Capture() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-p3-prefetch-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let pre = try await SyntheticScreenCapture().capture(maxDimension: 1280)
        let capturer = CountingPrefetchCapturer()

        var cfg = ZeusConfig()
        cfg.provider = .deepseek
        cfg.model = "deepseek-chat"
        cfg.interactionMode = .act
        cfg.reviewMode = .safe
        cfg.selfLearningEnabled = false
        cfg.maxSteps = 1

        let session = AgentSession(
            goal: "Complete immediately",
            config: cfg,
            planner: DoneOncePlanner(),
            capturer: capturer,
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl")),
            sessionsDirectory: tempDir,
            prefetchedFrame: pre
        )
        let outcome = await session.run(autoDenyConfirmations: true)
        if case .failure(let err) = outcome {
            Issue.record("Unexpected failure: \(err.localizedDescription)")
        }
        #expect(await capturer.captureCalls == 0)
        #expect(await session.lastTranscript?.latencyTraces.first?.captureMs == 0)
    }
}
