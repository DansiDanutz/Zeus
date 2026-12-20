import CoreGraphics
import Foundation
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop

private actor DelayedFastPathInputDriver: DesktopInputDriver {
    let delayMs: Int
    private(set) var scrollCount: Int = 0

    init(delayMs: Int = 25) {
        self.delayMs = delayMs
    }

    func click(at point: CGPoint, button: MouseButton, clicks: Int) async throws {}
    func move(to point: CGPoint) async throws {}
    func drag(from: CGPoint, to: CGPoint) async throws {}
    func drawPath(_ points: [CGPoint]) async throws {}
    func holdMouse(button: MouseButton) async throws {}
    func releaseMouse(button: MouseButton) async throws {}
    func typeText(_ text: String, submit: Bool) async throws {}
    func hotkey(_ keys: [String]) async throws {}
    func scroll(at point: CGPoint?, deltaX: Double, deltaY: Double) async throws {
        try await Task.sleep(for: .milliseconds(delayMs))
        scrollCount += 1
    }
    func openApp(_ name: String) async throws {}
    func openURL(_ urlString: String) async throws {}
    func spotlight(_ query: String) async throws {}
    func pasteText(_ text: String) async throws {}
    func releaseAllHeld() async {}
}

private actor SingleClickPlanner: VisionPlannerClient {
    let x: Double
    let y: Double
    private var called = false

    init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        if !called {
            called = true
            return PlannerResponse(
                toolCalls: [
                    ToolCallPayload(
                        name: "click",
                        argumentsJSON: #"{"target":{"point":{"x":\#(Int(x)),"y":\#(Int(y))}}}"#
                    ),
                ],
                assistantText: nil,
                modelUsed: "mock",
                latencyMs: 1
            )
        }
        return PlannerResponse(
            toolCalls: [ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"ok"}"#)],
            assistantText: nil,
            modelUsed: "mock",
            latencyMs: 1
        )
    }

    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .demo, model: "mock", latencyMs: 1, message: "ok")
    }
}

private final class ConcurrencyOverlapTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var inFlight: Int = 0
    private var maxConcurrent: Int = 0
    private var totalCalls: Int = 0

    func enterAndHold(milliseconds: UInt32) {
        lock.withLock {
            inFlight += 1
            totalCalls += 1
            if inFlight > maxConcurrent {
                maxConcurrent = inFlight
            }
        }
        usleep(milliseconds * 1000)
        lock.withLock {
            inFlight -= 1
        }
    }

    var peakConcurrency: Int { lock.withLock { maxConcurrent } }
    var callCount: Int { lock.withLock { totalCalls } }
}

@Suite("Benchmark Integrity & Stricter Eval Harness v2.5.0")
struct BenchmarkIntegrityV25Tests {
    @Test("Fast-path trace measures routing + safety + dispatch honestly (firstActionMs >= dispatchMs and > 0)")
    func fastPathTimingNeverSubtractsDispatch() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-v25-fast-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var cfg = ZeusConfig()
        cfg.provider = .demo
        cfg.model = "mock"
        cfg.interactionMode = .act
        cfg.reviewMode = .never
        cfg.fastCommandRoutingEnabled = true
        cfg.selfLearningEnabled = false
        cfg.maxSteps = 1

        let driver = DelayedFastPathInputDriver(delayMs: 25)
        let session = AgentSession(
            goal: "scroll down",
            config: cfg,
            planner: DemoScriptedClient(),
            capturer: SyntheticScreenCapture(),
            inputDriver: driver,
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl")),
            sessionsDirectory: tempDir,
            screenLockChecker: { false }
        )

        let outcome = await session.run(autoDenyConfirmations: true)
        if case let .failure(err) = outcome {
            Issue.record("Expected fast-path success, got error: \(err.localizedDescription)")
        }

        let trace = await session.lastTranscript?.latencyTraces.first
        #expect(trace != nil)
        #expect(trace?.usedFastPath == true)
        #expect(trace?.modelUsed == "fast-path")

        let firstActionMs = trace?.firstActionMs ?? 0
        let dispatchMs = trace?.dispatchMs ?? 0
        let totalStepMs = trace?.totalStepMs ?? 0

        #expect(firstActionMs > 0)
        #expect(dispatchMs >= 20.0)
        #expect(firstActionMs >= dispatchMs)
        #expect(totalStepMs >= firstActionMs)
    }

    @Test("Concurrent background AX press serializes through ConcurrentTaskArbiter input lock")
    func concurrentBackgroundAXPressSerializesViaArbiter() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-v25-axlock-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let arbiter = ConcurrentTaskArbiter(maxConcurrentLanes: 3)
        let acquiredA = await arbiter.tryAcquireLane(id: "lane-a")
        let acquiredB = await arbiter.tryAcquireLane(id: "lane-b")
        #expect(acquiredA && acquiredB)

        var cfg = ZeusConfig()
        cfg.provider = .demo
        cfg.model = "mock"
        cfg.interactionMode = .act
        cfg.reviewMode = .never
        cfg.fastCommandRoutingEnabled = false
        cfg.preferBackgroundAXClicks = true
        cfg.selfLearningEnabled = false
        cfg.useStreamingCommands = false
        cfg.maxSteps = 2

        let tracker = ConcurrencyOverlapTracker()
        let bgPress: @Sendable (CGPoint, String?) -> Bool = { _, _ in
            tracker.enterAndHold(milliseconds: 45)
            return true
        }

        let sessionA = AgentSession(
            goal: "Click A",
            config: cfg,
            planner: SingleClickPlanner(x: 200, y: 200),
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit-a.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            sessionsDirectory: tempDir.appendingPathComponent("a"),
            backgroundPressProvider: bgPress,
            closeButtonInspector: { _ in nil },
            screenLockChecker: { false },
            taskArbiter: arbiter,
            laneID: "lane-a"
        )
        let sessionB = AgentSession(
            goal: "Click B",
            config: cfg,
            planner: SingleClickPlanner(x: 400, y: 400),
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit-b.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            sessionsDirectory: tempDir.appendingPathComponent("b"),
            backgroundPressProvider: bgPress,
            closeButtonInspector: { _ in nil },
            screenLockChecker: { false },
            taskArbiter: arbiter,
            laneID: "lane-b"
        )

        async let resA = sessionA.run(autoDenyConfirmations: true)
        async let resB = sessionB.run(autoDenyConfirmations: true)
        _ = await (resA, resB)

        await arbiter.releaseLane(id: "lane-a")
        await arbiter.releaseLane(id: "lane-b")

        #expect(tracker.callCount == 2)
        #expect(tracker.peakConcurrency == 1)
    }

    @Test("Steering cancel threshold is <= 250ms and offline eval report carries offline_mock_deterministic executionMode")
    func steeringThresholdAndOfflineExecutionMode() async {
        #expect(SkydiveEvalHarness.steeringCancelThresholdMs <= 250.0)
        #expect(SkydiveEvalHarness.steeringCancelThresholdMs == 250.0)

        let evalResult = await SkydiveEvalHarness.run(args: ["--json"])
        #expect(evalResult.exitCode == 0)

        guard let data = evalResult.output.data(using: .utf8),
              let report = try? JSONDecoder().decode(EvalReport.self, from: data) else {
            Issue.record("Failed to decode offline EvalReport JSON")
            return
        }

        #expect(report.passed)
        #expect(report.live == false)
        #expect(report.executionMode == "offline_mock_deterministic")
        let steeringCase = report.cases.first(where: { $0.name == "steering_cancel_latency" })
        #expect(steeringCase?.passed == true)
        if let cancelMs = steeringCase?.metrics["cancel_to_reobserve_ms"] {
            #expect(cancelMs <= SkydiveEvalHarness.steeringCancelThresholdMs)
        } else {
            Issue.record("Missing cancel_to_reobserve_ms metric")
        }
    }

    @Test("makePerturbedFingerprint produces strictly positive luma difference across flat and rendered inputs")
    func perturbedLumaFingerprintAlwaysDiffers() {
        let zeros = [UInt8](repeating: 0, count: FrameLumaFingerprint.byteCount)
        let perturbedZeros = SpeedBenchmark.makePerturbedFingerprint(zeros)
        #expect(perturbedZeros.count == zeros.count)
        #expect(FrameLumaFingerprint.normalizedMeanAbsoluteDifference(zeros, perturbedZeros) > 0.0)

        let maxWhite = [UInt8](repeating: 255, count: FrameLumaFingerprint.byteCount)
        let perturbedWhite = SpeedBenchmark.makePerturbedFingerprint(maxWhite)
        #expect(FrameLumaFingerprint.normalizedMeanAbsoluteDifference(maxWhite, perturbedWhite) > 0.0)

        let chart = SkydiveEvalHarness.renderBenchmarkCandlestickChart(width: 640, height: 360)
        let chartFP = FrameLumaFingerprint.compute(from: chart.image)
        let perturbedChart = SpeedBenchmark.makePerturbedFingerprint(chartFP)
        #expect(FrameLumaFingerprint.normalizedMeanAbsoluteDifference(chartFP, chartFP) == 0.0)
        #expect(FrameLumaFingerprint.normalizedMeanAbsoluteDifference(chartFP, perturbedChart) > 0.01)
    }

    @Test("Chart scoring helper enforces <= 35.0 grid-unit tolerance and rejects > 4 spurious annotations")
    func chartScoringToleranceAndSpuriousAnnotationRejection() {
        #expect(SkydiveEvalHarness.chartToleranceGridUnits <= 35.0)
        #expect(SkydiveEvalHarness.chartToleranceGridUnits == 35.0)
        #expect(SkydiveEvalHarness.chartMaxAnnotations == 4)

        let geom = DisplayGeometry(
            displayID: 1,
            logicalOriginX: 0,
            logicalOriginY: 0,
            logicalWidth: 1000,
            logicalHeight: 1000,
            pixelWidth: 1000,
            pixelHeight: 1000,
            backingScaleFactor: 1.0,
            imageWidth: 1000,
            imageHeight: 1000
        )

        let peak = ScreenAnnotation(style: .circle, logicalX: 340, logicalY: 185, label: "peak")
        let trough = ScreenAnnotation(style: .circle, logicalX: 720, logicalY: 775, label: "trough")

        // Exact 2-annotation hit passes.
        let exact = SkydiveEvalHarness.scoreChartAnnotations(
            [peak, trough],
            geometry: geom,
            peakNormX: 340,
            peakNormY: 185,
            troughNormX: 720,
            troughNormY: 775
        )
        #expect(exact.passed)
        #expect(exact.spuriousAnnotationCount == 0)

        // Boundary within 35.0 grid units passes.
        let nearPeak = ScreenAnnotation(style: .circle, logicalX: 340 + 34.0, logicalY: 185, label: "near peak")
        let nearPass = SkydiveEvalHarness.scoreChartAnnotations(
            [nearPeak, trough],
            geometry: geom,
            peakNormX: 340,
            peakNormY: 185,
            troughNormX: 720,
            troughNormY: 775
        )
        #expect(nearPass.passed)

        // Error of 36.0 grid units fails (previously passed at 55.0).
        let driftedPeak = ScreenAnnotation(style: .circle, logicalX: 340 + 36.0, logicalY: 185, label: "drifted peak")
        let driftedFail = SkydiveEvalHarness.scoreChartAnnotations(
            [driftedPeak, trough],
            geometry: geom,
            peakNormX: 340,
            peakNormY: 185,
            troughNormX: 720,
            troughNormY: 775
        )
        #expect(!driftedFail.passed)

        // Up to 4 annotations still passes when peak and trough are accurate.
        let extra1 = ScreenAnnotation(style: .callout, logicalX: 100, logicalY: 100, label: "note1")
        let extra2 = ScreenAnnotation(style: .callout, logicalX: 200, logicalY: 200, label: "note2")
        let fourOk = SkydiveEvalHarness.scoreChartAnnotations(
            [peak, trough, extra1, extra2],
            geometry: geom,
            peakNormX: 340,
            peakNormY: 185,
            troughNormX: 720,
            troughNormY: 775
        )
        #expect(fourOk.passed)
        #expect(fourOk.spuriousAnnotationCount == 0)

        // 5 annotations (even containing exact peak + trough) must fail for spurious scatter-shot spam.
        let extra3 = ScreenAnnotation(style: .callout, logicalX: 900, logicalY: 900, label: "spam")
        let fiveRejected = SkydiveEvalHarness.scoreChartAnnotations(
            [peak, trough, extra1, extra2, extra3],
            geometry: geom,
            peakNormX: 340,
            peakNormY: 185,
            troughNormX: 720,
            troughNormY: 775
        )
        #expect(!fiveRejected.passed)
        #expect(fiveRejected.spuriousAnnotationCount == 1)
    }

    @Test("SpeculativeBenchSummary carries synthetic_guard_probe_mock_planner methodology note")
    func speculativeBenchSummaryMethodologyNote() throws {
        let summary = SpeculativeBenchSummary(
            casesTested: 10,
            preFinalInputCalls: 0,
            compatibleCases: 7,
            compatibleReuseHits: 7,
            reuseHitPercent: 100,
            negatedCases: 3,
            negatedDiscards: 3,
            avgReuseFirstActionMs: 1.5,
            liveParkedDispatchMs: nil
        )
        #expect(summary.methodologyNote == "synthetic_guard_probe_mock_planner")

        let data = try JSONEncoder().encode(summary)
        let decoded = try JSONDecoder().decode(SpeculativeBenchSummary.self, from: data)
        #expect(decoded.methodologyNote == "synthetic_guard_probe_mock_planner")
        #expect(decoded.preFinalInputCalls == 0)
    }
}
