import CoreGraphics
import Foundation
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop
import ZeusVoice

private func makeSolidImageP8(width: Int = 1280, height: Int = 720) -> CGImage {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setFillColor(CGColor(red: 0.05, green: 0.06, blue: 0.08, alpha: 1.0))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()!
}

private func rgbaBytesP8(from image: CGImage) -> [UInt8] {
    let w = image.width
    let h = image.height
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    bytes.withUnsafeMutableBytes { buf in
        guard let ptr = buf.baseAddress,
              let ctx = CGContext(
                  data: ptr,
                  width: w,
                  height: h,
                  bitsPerComponent: 8,
                  bytesPerRow: w * 4,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    return bytes
}

private struct FirstTurnP8: Sendable {
    private let started = AsyncStream<Void>.makeStream()
    private let cancelled = AsyncStream<ContinuousClock.Instant>.makeStream()

    func waitForSteering() async throws {
        try await withTaskCancellationHandler {
            started.continuation.yield(())
            try await Task.sleep(for: .seconds(30))
            cancelled.continuation.finish() // The slow turn completed without cancellation.
        } onCancel: {
            // Timestamp cancellation here, before either task has to be scheduled again.
            cancelled.continuation.yield(.now)
            cancelled.continuation.finish()
        }
    }

    func runAndSteer(_ session: AgentSession) async throws -> Result<String, Error> {
        let task = Task {
            // Release the startup wait even if the session never invokes the planner.
            defer { started.continuation.finish() }
            return await session.run(autoDenyConfirmations: true)
        }
        defer { task.cancel() }
        let didStart = await started.stream.first { _ in true } != nil
        try Task.checkCancellation()
        try #require(didStart, "Session ended before the first planner turn")

        let steeredAt = ContinuousClock.now
        await session.steer("Click top-left instead")
        let timestamp = await cancelled.stream.first { _ in true }
        let cancelledAt = try #require(timestamp, "First planner turn was not cancelled")
        let latency = steeredAt.duration(to: cancelledAt)
        #expect(latency >= .zero && latency < .seconds(5))
        return await task.value
    }
}

private actor SlowSteerableStreamPlannerP8: VisionPlannerClient {
    nonisolated let firstTurn = FirstTurnP8()
    private(set) var callCount = 0

    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .demo, model: "slow-stream-p8", latencyMs: 1, message: "OK")
    }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        PlannerResponse(toolCalls: [], assistantText: nil, modelUsed: "slow-stream-p8", latencyMs: 1)
    }

    nonisolated func streamNextStep(request: PlannerRequest) -> AsyncThrowingStream<PlannerStreamEvent, Error> {
        AsyncThrowingStream { cont in
            let task = Task {
                let idx = await self.nextTurnIndex()
                if idx == 0 {
                    do {
                        try await firstTurn.waitForSteering()
                        cont.yield(.action(.done(summary: "Unsteered slow stream")))
                        cont.yield(.completed(modelUsed: "slow-stream-p8", latencyMs: 30_000, ttftMs: 30_000, usage: nil, rawAssistantText: nil))
                        cont.finish()
                    } catch {
                        cont.finish(throwing: error)
                    }
                } else {
                    // The first `done` came before the click could be seen, so it is asked for again.
                    if idx == 1 { cont.yield(.action(.click(target: .point(PointSpec(x: 80, y: 80, unit: .grid1000)), button: .left, clicks: 1))) }
                    cont.yield(.action(.done(summary: "Steered stream done")))
                    cont.yield(.completed(modelUsed: "slow-stream-p8", latencyMs: 1, ttftMs: 1, usage: nil, rawAssistantText: nil))
                    cont.finish()
                }
            }
            cont.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private func nextTurnIndex() -> Int {
        let idx = callCount
        callCount += 1
        return idx
    }
}

private actor SlowSteerableNonStreamPlannerP8: VisionPlannerClient {
    nonisolated let firstTurn = FirstTurnP8()
    private(set) var callCount = 0

    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .demo, model: "slow-nonstream-p8", latencyMs: 1, message: "OK")
    }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        let idx = callCount
        callCount += 1
        if idx == 0 {
            try await firstTurn.waitForSteering()
            return PlannerResponse(
                toolCalls: [ToolCallPayload(name: "done", argumentsJSON: "{\"summary\":\"Slow\"}")],
                assistantText: nil,
                modelUsed: "slow-nonstream-p8",
                latencyMs: 30_000
            )
        }
        return PlannerResponse(
            toolCalls: (idx == 1 ? [ToolCallPayload(name: "click", argumentsJSON: "{\"x\":80,\"y\":80}")] : [])
                + [ToolCallPayload(name: "done", argumentsJSON: "{\"summary\":\"Steered nonstream done\"}")],
            assistantText: nil,
            modelUsed: "slow-nonstream-p8",
            latencyMs: 1
        )
    }
}

private actor StaticCapturerP8: ScreenCapturing {
    let frame: CapturedFrame
    init(frame: CapturedFrame) { self.frame = frame }
    func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame { frame }
    func invalidateCachedFrame() async {}
    func clearFrameBarrier() async {}
    func currentFrameEpoch() async -> UInt64 { frame.epoch }
    func waitForSettledFrame(afterEpoch: UInt64, maxWaitMs: Int, maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame { frame }
}

@Suite("SkydivePhase8")
struct SkydivePhase8Tests {
    @Test("AgentSession cancels in-flight streaming and non-streaming planners immediately on steer()", .timeLimit(.minutes(1)))
    func inFlightSteeringCancellation() async throws {
        let geom = DisplayGeometry(
            displayID: 1, logicalOriginX: 0, logicalOriginY: 0,
            logicalWidth: 1000, logicalHeight: 1000, backingScaleFactor: 1.0,
            imageWidth: 1280, imageHeight: 720
        )
        let frame = CapturedFrame(
            geometry: geom, imageData: Data([0xFF, 0xD8, 0xFF, 0xD9]), mimeType: "image/jpeg",
            cgImage: makeSolidImageP8(), thumbnail16x16: Array(repeating: 0, count: 256), epoch: 1
        )

        // 1. Streaming cancellation
        var streamCfg = ZeusConfig()
        streamCfg.provider = .demo
        streamCfg.interactionMode = .act
        streamCfg.reviewMode = .never
        streamCfg.fastCommandRoutingEnabled = false
        streamCfg.selfLearningEnabled = false
        streamCfg.useStreamingCommands = true
        streamCfg.maxSteps = 4

        let streamPlanner = SlowSteerableStreamPlannerP8()
        let streamDriver = DryRunInputDriver()
        let streamTemp = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-p8-stream-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: streamTemp) }

        let streamSession = AgentSession(
            goal: "Slow stream turn",
            config: streamCfg,
            planner: streamPlanner,
            capturer: StaticCapturerP8(frame: frame),
            inputDriver: streamDriver,
            auditLogger: AuditLogger(logURL: streamTemp.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            sessionsDirectory: streamTemp,
            closeButtonInspector: { _ in nil },
            screenLockChecker: { false }
        )
        let streamRes = try await streamPlanner.firstTurn.runAndSteer(streamSession)

        if case .failure(let err) = streamRes {
            Issue.record("Streaming session should complete after steer cancel, got \(err)")
        }
        #expect(await streamPlanner.callCount == 3)
        #expect(await streamDriver.recordedOperations.contains { $0.contains("click(80, 80") })

        // 2. Non-streaming cancellation
        var nonStreamCfg = streamCfg
        nonStreamCfg.useStreamingCommands = false

        let nonStreamPlanner = SlowSteerableNonStreamPlannerP8()
        let nonStreamDriver = DryRunInputDriver()
        let nonStreamTemp = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-p8-nonstream-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: nonStreamTemp) }

        let nonStreamSession = AgentSession(
            goal: "Slow non-streaming turn",
            config: nonStreamCfg,
            planner: nonStreamPlanner,
            capturer: StaticCapturerP8(frame: frame),
            inputDriver: nonStreamDriver,
            auditLogger: AuditLogger(logURL: nonStreamTemp.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            sessionsDirectory: nonStreamTemp,
            closeButtonInspector: { _ in nil },
            screenLockChecker: { false }
        )
        let nonStreamRes = try await nonStreamPlanner.firstTurn.runAndSteer(nonStreamSession)

        if case .failure(let err) = nonStreamRes {
            Issue.record("Non-streaming session should complete after steer cancel, got \(err)")
        }
        #expect(await nonStreamPlanner.callCount == 3)
        #expect(await nonStreamDriver.recordedOperations.contains { $0.contains("click(80, 80") })
    }

    @Test("Tri-regime VADConfig and LiveSpeechEndpointTracker thresholds preserve defaults and accelerate Skydive fast profile")
    func voiceEndpointingProfiles() {
        #expect(VADConfig().endSilenceDurationMs == 1350)
        #expect(VADConfig.forSpeedProfile(.fastest).endSilenceDurationMs == 520)
        #expect(VADConfig.forSpeedProfile(.balanced).endSilenceDurationMs == 720)
        #expect(VADConfig.forSpeedProfile(.careful).endSilenceDurationMs == 1200)

        var legacy = LiveSpeechEndpointTracker()
        legacy.update(partial: "Open Safari", at: 0)
        #expect(!legacy.shouldFinalize(at: 0.949))
        #expect(legacy.shouldFinalize(at: 0.95))

        var legacyIncomplete = LiveSpeechEndpointTracker()
        legacyIncomplete.update(partial: "open the", at: 0)
        #expect(!legacyIncomplete.shouldFinalize(at: 1.649))
        #expect(legacyIncomplete.shouldFinalize(at: 1.65))

        var shortFast = LiveSpeechEndpointTracker.skydiveFast()
        shortFast.update(partial: "scroll down", at: 0)
        #expect(!shortFast.shouldFinalize(at: 0.419))
        #expect(shortFast.shouldFinalize(at: 0.42))

        var longCompleteFast = LiveSpeechEndpointTracker.skydiveFast()
        longCompleteFast.update(partial: "please open Safari and check GitHub notifications", at: 0)
        #expect(!longCompleteFast.shouldFinalize(at: 0.649))
        #expect(longCompleteFast.shouldFinalize(at: 0.65))

        var incompleteFast = LiveSpeechEndpointTracker.skydiveFast()
        incompleteFast.update(partial: "open the", at: 0)
        #expect(!incompleteFast.shouldFinalize(at: 1.349))
        #expect(incompleteFast.shouldFinalize(at: 1.35))
    }

    @Test("0-VLM FastCommandRouter semantic AX and verified learned-anchor resolution handle hit, disambiguation, and drift")
    func semanticAXAndVerifiedAnchors() {
        let elements = [
            UIElementSummary(
                elementID: 1, role: "AXButton", title: "Export", label: "Export",
                frameX: 160, frameY: 380, frameWidth: 80, frameHeight: 40,
                normalizedCenterX: 200, normalizedCenterY: 400
            ),
            UIElementSummary(
                elementID: 2, role: "AXButton", title: "Export", label: "Export",
                frameX: 560, frameY: 380, frameWidth: 80, frameHeight: 40,
                normalizedCenterX: 600, normalizedCenterY: 400
            ),
            UIElementSummary(
                elementID: 3, role: "AXSearchField", title: "Search", label: "Search",
                frameX: 400, frameY: 50, frameWidth: 200, frameHeight: 36,
                normalizedCenterX: 500, normalizedCenterY: 68
            ),
        ]

        let ordinalHit = FastCommandRouter.matchContextual(
            goal: "click the second Export button",
            interactionMode: .act,
            windowContext: WindowContextSnapshot(),
            elements: elements
        )
        #expect(ordinalHit == .click(target: .elementID(2), button: .left, clicks: 1))

        let roleHit = FastCommandRouter.matchContextual(
            goal: "click Search box",
            interactionMode: .act,
            windowContext: WindowContextSnapshot(),
            elements: elements
        )
        #expect(roleHit == .click(target: .elementID(3), button: .left, clicks: 1))

        let ambiguous = FastCommandRouter.matchContextual(
            goal: "click Export button",
            interactionMode: .act,
            windowContext: WindowContextSnapshot(),
            elements: elements
        )
        #expect(ambiguous == nil)

        // Verified anchor matching & drift rejection
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-p8-anchor-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = SelfLearningStore(memoryURL: tempDir.appendingPathComponent("mem.json"))
        store.recordUIAnchor(
            appBundleID: "com.example.App",
            label: "Publish",
            normalizedX: 760,
            normalizedY: 140,
            strategy: "ax",
            succeeded: true
        )
        store.recordUIAnchor(
            appBundleID: "com.example.App",
            label: "Publish",
            normalizedX: 760,
            normalizedY: 140,
            strategy: "ax",
            succeeded: true
        )

        let geom = DisplayGeometry(
            displayID: 1, logicalOriginX: 0, logicalOriginY: 0,
            logicalWidth: 1000, logicalHeight: 1000,
            pixelWidth: 1000, pixelHeight: 1000, backingScaleFactor: 1.0,
            imageWidth: 1000, imageHeight: 1000
        )
        let bundleCtx = WindowContextSnapshot(frontmostAppName: "Publisher", frontmostBundleID: "com.example.App")
        let nearAX = [
            UIElementSummary(
                elementID: 10, role: "AXButton", title: "Publish Draft", label: "Publish Draft",
                frameX: 720, frameY: 120, frameWidth: 80, frameHeight: 40,
                normalizedCenterX: 760, normalizedCenterY: 140
            ),
        ]
        let anchorHit = FastCommandRouter.matchVerifiedAnchor(
            goal: "click Publish",
            interactionMode: .act,
            windowContext: bundleCtx,
            geometry: geom,
            learningStore: store,
            elements: nearAX,
            ocrItems: []
        )
        #expect(anchorHit == .click(target: .point(PointSpec(x: 760, y: 140, unit: .grid1000)), button: .left, clicks: 1))

        let driftedAX = [
            UIElementSummary(
                elementID: 11, role: "AXButton", title: "Publish Draft", label: "Publish Draft",
                frameX: 120, frameY: 120, frameWidth: 80, frameHeight: 40,
                normalizedCenterX: 160, normalizedCenterY: 140
            ),
        ]
        let driftedHit = FastCommandRouter.matchVerifiedAnchor(
            goal: "click Publish",
            interactionMode: .act,
            windowContext: bundleCtx,
            geometry: geom,
            learningStore: store,
            elements: driftedAX,
            ocrItems: []
        )
        #expect(driftedHit == nil)

        let unrelatedMissing = FastCommandRouter.matchVerifiedAnchor(
            goal: "click Deploy",
            interactionMode: .act,
            windowContext: bundleCtx,
            geometry: geom,
            learningStore: store,
            elements: nearAX,
            ocrItems: []
        )
        #expect(unrelatedMissing == nil)
    }

    @Test("4-edge CoordinateGridOverlay, benchmark candlestick chart fixture, and offline SkydiveEvalHarness")
    func gridOverlayChartFixtureAndOfflineEval() async {
        let base = makeSolidImageP8(width: 1280, height: 720)
        let gridded = CoordinateGridOverlay.render(onto: base)
        #expect(gridded.width == 1280)
        #expect(gridded.height == 720)

        let baseBytes = rgbaBytesP8(from: base)
        let gridBytes = rgbaBytesP8(from: gridded)
        let w = 1280
        let h = 720

        func regionDiffers(xRange: Range<Int>, yRange: Range<Int>) -> Bool {
            for y in yRange {
                for x in xRange {
                    let i = (y * w + x) * 4
                    if abs(Int(gridBytes[i]) - Int(baseBytes[i])) > 12 ||
                       abs(Int(gridBytes[i + 1]) - Int(baseBytes[i + 1])) > 12 ||
                       abs(Int(gridBytes[i + 2]) - Int(baseBytes[i + 2])) > 12 {
                        return true
                    }
                }
            }
            return false
        }

        #expect(regionDiffers(xRange: 80..<1200, yRange: 0..<24))
        #expect(regionDiffers(xRange: 80..<1200, yRange: (h - 24)..<h))
        #expect(regionDiffers(xRange: 0..<28, yRange: 50..<(h - 50)))
        #expect(regionDiffers(xRange: (w - 28)..<w, yRange: 50..<(h - 50)))

        let fixture = SkydiveEvalHarness.renderBenchmarkCandlestickChart()
        #expect(fixture.width == 1280)
        #expect(fixture.height == 720)
        #expect(fixture.image.width == 1280)
        #expect(fixture.image.height == 720)
        #expect(fixture.peakNormX == 340.0)
        #expect(fixture.peakNormY == 185.0)
        #expect(fixture.troughNormX == 720.0)
        #expect(fixture.troughNormY == 775.0)

        let evalResult = await SkydiveEvalHarness.run(args: ["--json"])
        #expect(evalResult.exitCode == 0)
        if let data = evalResult.output.data(using: .utf8),
           let report = try? JSONDecoder().decode(EvalReport.self, from: data) {
            #expect(report.passed)
            #expect(report.cases.count == 4)
            #expect(report.cases.map(\.name) == [
                "steering_cancel_latency",
                "semantic_ax_zero_vlm",
                "verified_anchor_zero_vlm",
                "safety_guards_end_to_end",
            ])
            #expect(report.cases.allSatisfy { $0.passed })
            let steeringMetric = report.cases.first(where: { $0.name == "steering_cancel_latency" })?.metrics["cancel_to_reobserve_ms"]
            #expect(steeringMetric != nil)
        } else {
            Issue.record("Failed to decode JSON EvalReport: \(evalResult.output)")
        }
    }

    @Test("Codex CLI arguments disable internal CUA/MCP tools and parseCodexJSONLine skips commentary phase")
    func codexLockdownAndPhaseParsing() {
        let args = CLISubscriptionHelpers.codexArguments(framePath: "/tmp/f.jpg", model: "gpt-6-luna")
        for disabled in ["computer_use", "browser_use", "shell_tool", "apps", "unified_exec"] {
            if let idx = args.firstIndex(of: disabled), idx > 0 {
                #expect(args[idx - 1] == "--disable")
            } else {
                Issue.record("Missing --disable \(disabled) in codexArguments")
            }
        }
        #expect(args.contains("model_reasoning_effort=\"low\""))

        let commentary = CLISubscriptionHelpers.parseCodexJSONLine(
            #"{"type":"item.completed","item":{"type":"agent_message","phase":"commentary","text":"Checking..."}}"#
        )
        #expect(commentary.completedText == nil)
        #expect(commentary.textDelta == nil)

        let finalAnswer = CLISubscriptionHelpers.parseCodexJSONLine(
            #"{"type":"item.completed","item":{"type":"agent_message","phase":"final_answer","text":"done \"ok\""}}"#
        )
        #expect(finalAnswer.completedText == #"done "ok""#)

        let legacy = CLISubscriptionHelpers.parseCodexJSONLine(
            #"{"type":"item.completed","item":{"type":"agent_message","text":"circle 500 500 \"top\""}}"#
        )
        #expect(legacy.completedText == #"circle 500 500 "top""#)
    }
}
