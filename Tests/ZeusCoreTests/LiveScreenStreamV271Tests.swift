import CoreGraphics
import CoreVideo
import Foundation
import os
import Testing
import ZeusBrain
import ZeusCore
@testable import ZeusDesktop

@Suite
struct LiveScreenStreamV271Tests {
    private static let geometry = DisplayGeometry(
        logicalWidth: 64, logicalHeight: 64, pixelWidth: 64, pixelHeight: 64,
        backingScaleFactor: 1, imageWidth: 64, imageHeight: 64
    )

    private actor Recorder: ScreenCapturing {
        private(set) var dimensions: [Int] = []
        private(set) var invalidations = 0

        func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame {
            dimensions.append(maxDimension)
            return CapturedFrame(
                geometry: geometry, imageData: Data("fallback".utf8), mimeType: "image/jpeg",
                cgImage: nil, thumbnail16x16: [0], epoch: 7
            )
        }

        func invalidateCachedFrame() async { invalidations += 1 }
    }

    private struct Planner: VisionPlannerClient {
        func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
            PlannerResponse(
                toolCalls: [ToolCallPayload(name: "inspect", argumentsJSON: "{}")],
                assistantText: nil, modelUsed: "mock", latencyMs: 1
            )
        }

        func ping() async throws -> PingResult {
            PingResult(ok: true, provider: .deepseek, model: "mock", latencyMs: 1, message: "OK")
        }
    }

    @Test(arguments: [1, 2])
    func nonGridCaptureAndFocusChange(steps: Int) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let recorder = Recorder()
        let focus = OSAllocatedUnfairLock(initialState: 0)
        var config = ZeusConfig()
        config.showVLMCoordinateGrid = false
        config.maxSteps = steps
        config.reviewMode = .dryRun
        config.interactionMode = .act
        config.provider = .deepseek
        config.selfLearningEnabled = false
        config.fastCommandRoutingEnabled = false
        config.includeAccessibilityContext = true
        let session = AgentSession(
            goal: "Read the current text", config: config, planner: Planner(), capturer: recorder,
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: directory.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in
                let value = focus.withLock { $0 += 1; return String($0) }
                return AccessibilitySnapshot(windowContext: WindowContextSnapshot(
                    frontmostAppName: "Test", frontmostBundleID: "com.test", focusedValuePreview: value
                ), elements: [])
            },
            ocrProvider: { _, _ in [] }, sessionsDirectory: directory, learningStore: nil
        )
        _ = await session.run()
        #expect(await recorder.dimensions == Array(repeating: 1280, count: steps))
        #expect(await recorder.invalidations == steps - 1)
    }

    @Test
    func detachedPixelsOutliveBufferMutation() throws {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, 2, 1, kCVPixelFormatType_32BGRA,
                                         [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        try #require(status == kCVReturnSuccess)
        let pb = try #require(buffer)
        let pixels: [UInt8] = [0, 0, 255, 255, 255, 0, 0, 255]
        func write(_ bytes: [UInt8]) throws {
            let result = CVPixelBufferLockBaseAddress(pb, [])
            try #require(result == kCVReturnSuccess)
            defer { CVPixelBufferUnlockBaseAddress(pb, []) }
            let address = try #require(CVPixelBufferGetBaseAddress(pb))
            bytes.withUnsafeBytes { address.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        }
        try write(pixels)
        let baseline = CFGetRetainCount(pb)
        let detached = autoreleasepool { ScreenCaptureUtilities.detachedCGImage(from: pb) }
        let image = try #require(detached)
        let retained = CFGetRetainCount(pb)
        #expect(retained == baseline)
        try write(Array(repeating: 0, count: pixels.count))
        #expect(image.width == 2)
        #expect(image.height == 1)
        let data = try #require(image.dataProvider?.data)
        #expect(Array((data as Data).prefix(8)) == pixels)
    }

    @Test(arguments: [false, true], [false, true])
    func stalledStream(stale: Bool, settle: Bool) async throws {
        let recorder = Recorder()
        let stream = LiveScreenStream(ringCapacity: 16, privacyWindowIDsProvider: { _ in [] }) {
            dimension, ids, _, _ in
            try await recorder.capture(maxDimension: dimension, blackoutBundleIDs: ids)
        }
        let context = try #require(CGContext(
            data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let sample = RawFrameSample(
            epoch: 4, timestamp: .now - .seconds(stale ? 60 : 0),
            cgImage: try #require(context.makeImage()), baseGeometry: Self.geometry
        )
        await stream.seedForTesting(sample, stalenessThreshold: .seconds(30))
        let initial = try await stream.latestFrame()
        #expect(initial.epoch == 4)
        let frame: CapturedFrame
        if settle {
            frame = try await stream.waitForSettledFrame(
                afterEpoch: 4, maxWaitMs: 20, maxDimension: 1280,
                blackoutBundleIDs: LiveScreenStream.Configuration().blackoutBundleIDs
            )
        } else {
            await stream.invalidateCachedFrame()
            frame = try await stream.capture()
        }
        #expect(frame.epoch == (stale ? 7 : 4))
        #expect(await recorder.dimensions == (stale ? [1280] : []))
        #expect(await stream.hasCachedFrameOrBarrier == !stale)
        #expect(await stream.isStalled == stale)
        if stale {
            // A subsequent capture without invalidateCachedFrame() (or after clearFrameBarrier())
            // must stay on the fallback screenshot until a newer stream sample arrives.
            await stream.clearFrameBarrier()
            let repeated = try await stream.capture()
            #expect(repeated.epoch == 7)
            #expect(await recorder.dimensions == [1280, 1280])
            #expect(await stream.isStalled)

            let recovered = RawFrameSample(
                epoch: 5, timestamp: .now,
                cgImage: try #require(context.makeImage()), baseGeometry: Self.geometry
            )
            await stream.appendForTesting(recovered)
            let warm = try await stream.capture()
            #expect(warm.epoch == 5)
            #expect(await recorder.dimensions == [1280, 1280])
            #expect(await !stream.isStalled)
        }
    }

    @Test func waitForSettledFrameUsesExplicitBaselineAndSilenceSettlesBeforeHardDeadline() async throws {
        let recorder = Recorder()
        let stream = LiveScreenStream(ringCapacity: 16, privacyWindowIDsProvider: { _ in [] }) {
            dimension, ids, _, _ in
            try await recorder.capture(maxDimension: dimension, blackoutBundleIDs: ids)
        }
        func makeSolidImage(gray: CGFloat) throws -> CGImage {
            let ctx = try #require(CGContext(
                data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            ctx.setFillColor(red: gray, green: gray, blue: gray, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            return try #require(ctx.makeImage())
        }

        let darkImg = try makeSolidImage(gray: 0.1)
        let brightImg = try makeSolidImage(gray: 0.9)
        let preActionLuma = FrameLumaFingerprint.compute(from: darkImg)

        // 1. Pre-action baselineLuma + 2 quiet frames settle immediately (zero sleeps).
        let quietStream = LiveScreenStream(ringCapacity: 16, privacyWindowIDsProvider: { _ in [] }) {
            dimension, ids, _, _ in
            try await recorder.capture(maxDimension: dimension, blackoutBundleIDs: ids)
        }
        await quietStream.seedForTesting(
            RawFrameSample(epoch: 2, timestamp: .now, cgImage: brightImg, baseGeometry: Self.geometry),
            stalenessThreshold: .seconds(30)
        )
        await quietStream.appendForTesting(
            RawFrameSample(epoch: 3, timestamp: .now, cgImage: brightImg, baseGeometry: Self.geometry)
        )
        await quietStream.appendForTesting(
            RawFrameSample(epoch: 4, timestamp: .now, cgImage: brightImg, baseGeometry: Self.geometry)
        )
        let quietStart = ContinuousClock.now
        let quietSettled = try await quietStream.waitForSettledFrame(
            afterEpoch: 1,
            maxWaitMs: 60_000,
            maxDimension: 1280,
            blackoutBundleIDs: LiveScreenStream.Configuration().blackoutBundleIDs,
            incognitoShieldEnabled: true,
            baselineLuma: preActionLuma
        )
        let quietElapsedMs = quietStart.elapsedMilliseconds
        #expect(quietSettled.epoch == 4)
        #expect(quietElapsedMs < 15_000.0, "expected immediate quiet settle well below maxWaitMs=60000, got \(quietElapsedMs)ms")

        // 2a. Post-change sample already past the silence window settles immediately via evaluateSilence (zero sleeps).
        let expiredSilenceStream = LiveScreenStream(ringCapacity: 16, privacyWindowIDsProvider: { _ in [] }) {
            dimension, ids, _, _ in
            try await recorder.capture(maxDimension: dimension, blackoutBundleIDs: ids)
        }
        await expiredSilenceStream.seedForTesting(
            RawFrameSample(
                epoch: 2,
                timestamp: .now - .milliseconds(FrameSettleEvaluator.postChangeSilenceSettleMs + 20),
                cgImage: brightImg,
                baseGeometry: Self.geometry
            ),
            stalenessThreshold: .seconds(30)
        )
        let expiredStart = ContinuousClock.now
        let expiredSettled = try await expiredSilenceStream.waitForSettledFrame(
            afterEpoch: 1,
            maxWaitMs: 60_000,
            maxDimension: 1280,
            blackoutBundleIDs: LiveScreenStream.Configuration().blackoutBundleIDs,
            incognitoShieldEnabled: true,
            baselineLuma: preActionLuma
        )
        let expiredElapsedMs = expiredStart.elapsedMilliseconds
        #expect(expiredSettled.epoch == 2)
        #expect(expiredElapsedMs < 15_000.0, "expected immediate silence settle well below maxWaitMs=60000, got \(expiredElapsedMs)ms")

        // 2b. Fresh single changed sample with no further SCStream frames caps waitForSampleSignal well below maxWaitMs.
        let painted = RawFrameSample(epoch: 2, timestamp: .now, cgImage: brightImg, baseGeometry: Self.geometry)
        await stream.seedForTesting(painted, stalenessThreshold: .seconds(30))

        let start = ContinuousClock.now
        let settled = try await stream.waitForSettledFrame(
            afterEpoch: 1,
            maxWaitMs: 30_000,
            maxDimension: 1280,
            blackoutBundleIDs: LiveScreenStream.Configuration().blackoutBundleIDs,
            incognitoShieldEnabled: true,
            baselineLuma: preActionLuma
        )
        let elapsedMs = start.elapsedMilliseconds
        #expect(settled.epoch == 2)
        #expect(elapsedMs < 15_000.0, "expected silence settle well below maxWaitMs=30000, got \(elapsedMs)ms")
        #expect(await recorder.dimensions.isEmpty)

        // Without any change after afterEpoch, silence must NOT settle early.
        let unchangedStream = LiveScreenStream(ringCapacity: 16, privacyWindowIDsProvider: { _ in [] }) {
            dimension, ids, _, _ in
            try await recorder.capture(maxDimension: dimension, blackoutBundleIDs: ids)
        }
        let unchangedSample = RawFrameSample(epoch: 2, timestamp: .now, cgImage: darkImg, baseGeometry: Self.geometry)
        await unchangedStream.seedForTesting(unchangedSample, stalenessThreshold: .seconds(30))

        let unchangedStart = ContinuousClock.now
        let unchangedResult = try await unchangedStream.waitForSettledFrame(
            afterEpoch: 1,
            maxWaitMs: 260,
            maxDimension: 1280,
            blackoutBundleIDs: LiveScreenStream.Configuration().blackoutBundleIDs,
            incognitoShieldEnabled: true,
            baselineLuma: preActionLuma
        )
        let unchangedElapsedMs = unchangedStart.elapsedMilliseconds
        #expect(unchangedResult.epoch == 2)
        #expect(unchangedElapsedMs >= 240.0)
    }
}
