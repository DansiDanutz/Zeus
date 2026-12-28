import CoreGraphics
import CoreText
import Foundation
import Speech
import ZeusCore
import ZeusDesktop
import ZeusVoice

public struct EvalOptions: Sendable, Equatable {
    public var live: Bool
    public var executor: Bool
    public var liveDuplex: Bool
    public var audioHardware: Bool
    public var localGrounder: Bool
    public var speakerToMic: Bool
    public var provider: ProviderKind?
    public var model: String?
    public var json: Bool

    public init(
        live: Bool = false,
        executor: Bool = false,
        liveDuplex: Bool = false,
        audioHardware: Bool = false,
        localGrounder: Bool = false,
        speakerToMic: Bool = false,
        provider: ProviderKind? = nil,
        model: String? = nil,
        json: Bool = false
    ) {
        self.live = live
        self.executor = executor
        self.liveDuplex = liveDuplex
        self.audioHardware = audioHardware
        self.localGrounder = localGrounder
        self.speakerToMic = speakerToMic
        self.provider = provider
        self.model = model
        self.json = json
    }

    public static func parse(_ args: [String]) -> EvalOptions {
        var options = EvalOptions()
        var idx = 0
        while idx < args.count {
            let arg = args[idx]
            switch arg {
            case "--live":
                options.live = true
            case "--executor":
                options.executor = true
            case "--live-duplex":
                options.liveDuplex = true
            case "--audio-hw":
                options.audioHardware = true
            case "--local-grounder":
                options.localGrounder = true
            case "--speaker-to-mic":
                options.speakerToMic = true
            case "--json":
                options.json = true
            case "--provider":
                if idx + 1 < args.count {
                    options.provider = ProviderKind(rawValue: args[idx + 1].lowercased())
                    idx += 1
                }
            case "--model":
                if idx + 1 < args.count {
                    options.model = args[idx + 1]
                    idx += 1
                }
            default:
                break
            }
            idx += 1
        }
        return options
    }
}

public struct EvalCaseResult: Codable, Sendable, Equatable {
    public let name: String
    public let passed: Bool
    public let durationMs: Double
    public let details: String
    public let metrics: [String: Double]

    public init(
        name: String,
        passed: Bool,
        durationMs: Double,
        details: String,
        metrics: [String: Double] = [:]
    ) {
        self.name = name
        self.passed = passed
        self.durationMs = durationMs
        self.details = details
        self.metrics = metrics
    }
}

public struct EvalReport: Codable, Sendable, Equatable {
    public let version: String
    public let timestampISO8601: String
    public let live: Bool
    public let executionMode: String
    public let provider: String
    public let model: String
    public let passed: Bool
    public let cases: [EvalCaseResult]

    public init(
        version: String = zeusVersion,
        timestampISO8601: String = ISO8601DateFormatter().string(from: Date()),
        live: Bool,
        executionMode: String = "offline_mock_deterministic",
        provider: String,
        model: String,
        passed: Bool,
        cases: [EvalCaseResult]
    ) {
        self.version = version
        self.timestampISO8601 = timestampISO8601
        self.live = live
        self.executionMode = executionMode
        self.provider = provider
        self.model = model
        self.passed = passed
        self.cases = cases
    }
}

public struct ChartAnnotationScore: Sendable, Equatable {
    public let passed: Bool
    public let annotationCount: Int
    public let spuriousAnnotationCount: Int
    public let peakErrGrid: Double?
    public let troughErrGrid: Double?
    public let bestPeakNormX: Double?
    public let bestPeakNormY: Double?
    public let bestTroughNormX: Double?
    public let bestTroughNormY: Double?
    public let failureReason: String?

    public init(
        passed: Bool,
        annotationCount: Int,
        spuriousAnnotationCount: Int,
        peakErrGrid: Double?,
        troughErrGrid: Double?,
        bestPeakNormX: Double?,
        bestPeakNormY: Double?,
        bestTroughNormX: Double?,
        bestTroughNormY: Double?,
        failureReason: String?
    ) {
        self.passed = passed
        self.annotationCount = annotationCount
        self.spuriousAnnotationCount = spuriousAnnotationCount
        self.peakErrGrid = peakErrGrid
        self.troughErrGrid = troughErrGrid
        self.bestPeakNormX = bestPeakNormX
        self.bestPeakNormY = bestPeakNormY
        self.bestTroughNormX = bestTroughNormX
        self.bestTroughNormY = bestTroughNormY
        self.failureReason = failureReason
    }
}

public struct BenchmarkChartFixture: @unchecked Sendable {
    public let image: CGImage
    public let width: Int
    public let height: Int
    /// Ground-truth highest peak upper-wick tip in 0..1000 top-down screen space.
    public let peakNormX: Double
    public let peakNormY: Double
    /// Ground-truth deepest trough lower-wick tip in 0..1000 top-down screen space.
    public let troughNormX: Double
    public let troughNormY: Double
    public let peakPrice: String
    public let troughPrice: String

    public init(
        image: CGImage,
        width: Int,
        height: Int,
        peakNormX: Double,
        peakNormY: Double,
        troughNormX: Double,
        troughNormY: Double,
        peakPrice: String,
        troughPrice: String
    ) {
        self.image = image
        self.width = width
        self.height = height
        self.peakNormX = peakNormX
        self.peakNormY = peakNormY
        self.troughNormX = troughNormX
        self.troughNormY = troughNormY
        self.peakPrice = peakPrice
        self.troughPrice = troughPrice
    }
}

/// Deterministic Skydive-parity eval suite covering steering cancellation latency, 0-VLM semantic/anchor
/// fast-paths, safety/stability gates, and live chart peak/trough precision grounding.
public enum SkydiveEvalHarness {
    public static let chartToleranceGridUnits: Double = 35.0
    public static let chartMaxAnnotations: Int = 4
    public static let steeringCancelThresholdMs: Double = 250.0

    public static func run(args: [String]) async -> (exitCode: Int32, output: String) {
        let options = EvalOptions.parse(args)
        var config = ConfigStore().load()
        if let provider = options.provider {
            config = config.using(provider)
            // Keep explicit per-provider evals deterministic rather than masking failures via fallback.
            config.autoFallbackEnabled = false
        }
        if let model = options.model {
            config.model = model
        }
        config.showVLMCoordinateGrid = true

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-eval-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var offlineConfig = config
        offlineConfig.preferBackgroundAXClicks = false
        offlineConfig.decision2Enabled = false
        offlineConfig.enableLocalROIGrounder = false
        offlineConfig.includeOCRContext = false

        var cases: [EvalCaseResult] = []
        cases.append(await runSteeringCancelEval(baseConfig: offlineConfig, tempDir: tempDir))
        cases.append(await runSemanticAXEval(baseConfig: offlineConfig, tempDir: tempDir))
        cases.append(await runVerifiedAnchorEval(baseConfig: offlineConfig, tempDir: tempDir))
        cases.append(await runSafetyGuardsEval(baseConfig: offlineConfig, tempDir: tempDir))

        if options.executor {
            cases.append(await runExecutorEndToEndEval(tempDir: tempDir))
        }

        if options.audioHardware {
            cases.append(await runAudioHardwareVPIOCaptureEval())
            cases.append(await runAudioHardwareWhisperE2EEval(tempDir: tempDir))
        }

        if options.localGrounder {
            cases.append(await runLocalROIGrounderOllamaEval(config: config))
            cases.append(await runVisualActionVerifierOllamaEval(config: config))
            cases.append(await runOpenAIResponsesLiveEval(config: config))
        }

        if options.speakerToMic {
            cases.append(await runSpeakerToMicAcousticEval(tempDir: tempDir))
        }

        if options.live {
            cases.append(await runLiveChartPeakTroughEval(config: config, tempDir: tempDir))
        }

        if options.liveDuplex {
            cases.append(await runLiveDuplexSocketEval(config: config))
            cases.append(await runLiveDuplexAudioEval(config: config, tempDir: tempDir))
        }

        let allPassed = cases.allSatisfy(\.passed)
        let isLiveRun = options.live || options.liveDuplex || options.audioHardware || options.localGrounder || options.speakerToMic
        let report = EvalReport(
            live: isLiveRun,
            executionMode: isLiveRun ? "live_hybrid" : "offline_mock_deterministic",
            provider: config.provider.rawValue,
            model: config.model,
            passed: allPassed,
            cases: cases
        )

        let output: String
        if options.json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = (try? encoder.encode(report)) ?? Data("{}".utf8)
            output = String(data: data, encoding: .utf8) ?? "{}"
        } else {
            output = formatReport(report)
        }
        return (allPassed ? 0 : 1, output)
    }

    // MARK: - Deterministic Candlestick Chart Fixture

    /// Renders a dark trading chart fixture with crisp candles, axes, price labels, and unambiguous
    /// peak upper-wick tip `(340, 185)` and trough lower-wick tip `(720, 775)` in `0..1000` space.
    public static func renderBenchmarkCandlestickChart(width: Int = 1280, height: Int = 720) -> BenchmarkChartFixture {
        let peakNormX = 340.0
        let peakNormY = 185.0
        let troughNormX = 720.0
        let troughNormY = 775.0
        let peakPrice = "$3,642.50"
        let troughPrice = "$3,218.00"

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            fatalError("Failed to allocate CGContext for benchmark candlestick chart")
        }

        let w = CGFloat(width)
        let h = CGFloat(height)

        func pt(normX: Double, normY: Double) -> CGPoint {
            CGPoint(x: w * CGFloat(normX / 1000.0), y: h * CGFloat(1.0 - normY / 1000.0))
        }

        // Background
        ctx.setFillColor(CGColor(red: 0.055, green: 0.071, blue: 0.094, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        // Top toolbar & plot frame
        ctx.setFillColor(CGColor(red: 0.082, green: 0.102, blue: 0.133, alpha: 1.0))
        let topBarBottom = pt(normX: 0, normY: 75).y
        ctx.fill(CGRect(x: 0, y: topBarBottom, width: w, height: h - topBarBottom))

        let plotLeft = pt(normX: 55, normY: 0).x
        let plotRight = pt(normX: 890, normY: 0).x
        let plotTop = pt(normX: 0, normY: 95).y
        let plotBottom = pt(normX: 0, normY: 825).y

        // Horizontal price gridlines (keep normY cleanly spaced outside candles)
        let priceLevels: [(normY: Double, label: String)] = [
            (160, "$3,660"),
            (295, "$3,560"),
            (430, "$3,460"),
            (565, "$3,360"),
            (700, "$3,260"),
            (810, "$3,180"),
        ]
        ctx.setLineWidth(1.0)
        for level in priceLevels {
            let y = pt(normX: 0, normY: level.normY).y
            ctx.setStrokeColor(CGColor(red: 0.16, green: 0.20, blue: 0.26, alpha: 0.75))
            ctx.move(to: CGPoint(x: plotLeft, y: y))
            ctx.addLine(to: CGPoint(x: plotRight, y: y))
            ctx.strokePath()
            drawText(
                level.label,
                at: CGPoint(x: plotRight + 10, y: y - 5),
                size: 13,
                color: CGColor(red: 0.65, green: 0.71, blue: 0.80, alpha: 1.0),
                in: ctx
            )
        }

        // Vertical time gridlines + axis border
        let timeTicks: [(normX: Double, label: String)] = [
            (120, "08:00"), (260, "10:00"), (400, "12:00"),
            (540, "14:00"), (680, "16:00"), (820, "18:00"),
        ]
        for tick in timeTicks {
            let x = pt(normX: tick.normX, normY: 0).x
            ctx.setStrokeColor(CGColor(red: 0.14, green: 0.18, blue: 0.24, alpha: 0.65))
            ctx.move(to: CGPoint(x: x, y: plotBottom))
            ctx.addLine(to: CGPoint(x: x, y: plotTop))
            ctx.strokePath()
            drawText(
                tick.label,
                at: CGPoint(x: x - 18, y: pt(normX: 0, normY: 945).y),
                size: 13,
                color: CGColor(red: 0.65, green: 0.71, blue: 0.80, alpha: 1.0),
                in: ctx
            )
        }

        ctx.setStrokeColor(CGColor(red: 0.24, green: 0.29, blue: 0.37, alpha: 1.0))
        ctx.setLineWidth(1.5)
        ctx.stroke(CGRect(x: plotLeft, y: plotBottom, width: plotRight - plotLeft, height: plotTop - plotBottom))

        drawText(
            "ETHUSDT  15m  Binance   O 3,412.00  H 3,642.50  L 3,218.00  C 3,489.20  +2.26%",
            at: CGPoint(x: plotLeft, y: h - 34),
            size: 16,
            color: CGColor(red: 0.92, green: 0.95, blue: 0.98, alpha: 1.0),
            in: ctx
        )

        struct CandleSpec {
            let normX: Double
            let highY: Double
            let openY: Double
            let closeY: Double
            let lowY: Double
            let bullish: Bool
        }

        // 30 candles across normX = 85..865. Only x=340 reaches y=185 (top) and x=720 reaches y=775 (bottom).
        let candles: [CandleSpec] = [
            CandleSpec(normX: 90, highY: 455, openY: 520, closeY: 480, lowY: 550, bullish: true),
            CandleSpec(normX: 115, highY: 420, openY: 480, closeY: 445, lowY: 505, bullish: true),
            CandleSpec(normX: 140, highY: 410, openY: 445, closeY: 470, lowY: 510, bullish: false),
            CandleSpec(normX: 165, highY: 425, openY: 470, closeY: 440, lowY: 495, bullish: true),
            CandleSpec(normX: 190, highY: 385, openY: 440, closeY: 405, lowY: 460, bullish: true),
            CandleSpec(normX: 215, highY: 365, openY: 405, closeY: 385, lowY: 430, bullish: true),
            CandleSpec(normX: 240, highY: 375, openY: 385, closeY: 415, lowY: 445, bullish: false),
            CandleSpec(normX: 265, highY: 350, openY: 415, closeY: 370, lowY: 435, bullish: true),
            CandleSpec(normX: 290, highY: 310, openY: 370, closeY: 330, lowY: 390, bullish: true),
            CandleSpec(normX: 315, highY: 270, openY: 330, closeY: 295, lowY: 355, bullish: true),
            // PEAK CANDLE: upper wick tip sits at exact (340, 185)
            CandleSpec(normX: peakNormX, highY: peakNormY, openY: 295, closeY: 235, lowY: 325, bullish: true),
            CandleSpec(normX: 365, highY: 255, openY: 235, closeY: 305, lowY: 340, bullish: false),
            CandleSpec(normX: 390, highY: 290, openY: 305, closeY: 350, lowY: 385, bullish: false),
            CandleSpec(normX: 415, highY: 330, openY: 350, closeY: 390, lowY: 425, bullish: false),
            CandleSpec(normX: 440, highY: 355, openY: 390, closeY: 370, lowY: 415, bullish: true),
            CandleSpec(normX: 465, highY: 360, openY: 370, closeY: 420, lowY: 455, bullish: false),
            CandleSpec(normX: 490, highY: 405, openY: 420, closeY: 465, lowY: 495, bullish: false),
            CandleSpec(normX: 515, highY: 445, openY: 465, closeY: 505, lowY: 540, bullish: false),
            CandleSpec(normX: 540, highY: 475, openY: 505, closeY: 485, lowY: 530, bullish: true),
            CandleSpec(normX: 565, highY: 480, openY: 485, closeY: 535, lowY: 570, bullish: false),
            CandleSpec(normX: 590, highY: 515, openY: 535, closeY: 565, lowY: 600, bullish: false),
            CandleSpec(normX: 615, highY: 545, openY: 565, closeY: 600, lowY: 630, bullish: false),
            CandleSpec(normX: 645, highY: 575, openY: 600, closeY: 630, lowY: 655, bullish: false),
            CandleSpec(normX: 670, highY: 595, openY: 630, closeY: 610, lowY: 650, bullish: true),
            CandleSpec(normX: 695, highY: 605, openY: 610, closeY: 655, lowY: 695, bullish: false),
            // TROUGH CANDLE: lower wick tip sits at exact (720, 775)
            CandleSpec(normX: troughNormX, highY: 625, openY: 655, closeY: 710, lowY: troughNormY, bullish: false),
            CandleSpec(normX: 745, highY: 615, openY: 705, closeY: 645, lowY: 725, bullish: true),
            CandleSpec(normX: 775, highY: 565, openY: 645, closeY: 595, lowY: 660, bullish: true),
            CandleSpec(normX: 805, highY: 515, openY: 595, closeY: 545, lowY: 615, bullish: true),
            CandleSpec(normX: 835, highY: 475, openY: 545, closeY: 505, lowY: 565, bullish: true),
        ]

        let bullColor = CGColor(red: 0.13, green: 0.80, blue: 0.54, alpha: 1.0)
        let bearColor = CGColor(red: 0.94, green: 0.30, blue: 0.35, alpha: 1.0)
        let bodyWidth = w * 0.015

        for candle in candles {
            let color = candle.bullish ? bullColor : bearColor
            let x = pt(normX: candle.normX, normY: 0).x
            let yHigh = pt(normX: candle.normX, normY: candle.highY).y
            let yLow = pt(normX: candle.normX, normY: candle.lowY).y
            let yOpen = pt(normX: candle.normX, normY: candle.openY).y
            let yClose = pt(normX: candle.normX, normY: candle.closeY).y

            // Wick (uniform width across all candles — no thicker-wick giveaway on peak/trough)
            ctx.setStrokeColor(color)
            ctx.setLineWidth(2.0)
            ctx.move(to: CGPoint(x: x, y: yLow))
            ctx.addLine(to: CGPoint(x: x, y: yHigh))
            ctx.strokePath()

            // Body
            let bodyBottom = min(yOpen, yClose)
            let bodyHeight = max(3.0, abs(yOpen - yClose))
            ctx.setFillColor(color)
            ctx.fill(CGRect(x: x - bodyWidth / 2.0, y: bodyBottom, width: bodyWidth, height: bodyHeight))

            // Volume bar in lower strip (normY 845..900)
            let spanNorm = abs(candle.highY - candle.lowY)
            let volNormHeight = min(58.0, max(16.0, spanNorm * 0.35))
            let volBaseY = pt(normX: 0, normY: 905).y
            let volTopY = pt(normX: 0, normY: 905 - volNormHeight).y
            ctx.setFillColor(
                candle.bullish
                    ? CGColor(red: 0.13, green: 0.80, blue: 0.54, alpha: 0.35)
                    : CGColor(red: 0.94, green: 0.30, blue: 0.35, alpha: 0.35)
            )
            ctx.fill(CGRect(x: x - bodyWidth / 2.0, y: volBaseY, width: bodyWidth, height: volTopY - volBaseY))
        }

        // Subtle high/low price tags near wicks
        let peakPt = pt(normX: peakNormX, normY: peakNormY)
        drawText(
            peakPrice,
            at: CGPoint(x: peakPt.x + 10, y: peakPt.y - 4),
            size: 13,
            color: CGColor(red: 0.42, green: 0.96, blue: 0.72, alpha: 1.0),
            in: ctx
        )
        let troughPt = pt(normX: troughNormX, normY: troughNormY)
        drawText(
            troughPrice,
            at: CGPoint(x: troughPt.x + 10, y: troughPt.y - 4),
            size: 13,
            color: CGColor(red: 0.98, green: 0.52, blue: 0.56, alpha: 1.0),
            in: ctx
        )

        guard let cgImage = ctx.makeImage() else {
            fatalError("Failed to render benchmark candlestick chart image")
        }
        return BenchmarkChartFixture(
            image: cgImage,
            width: width,
            height: height,
            peakNormX: peakNormX,
            peakNormY: peakNormY,
            troughNormX: troughNormX,
            troughNormY: troughNormY,
            peakPrice: peakPrice,
            troughPrice: troughPrice
        )
    }

    // MARK: - Offline Evals

    private static func runSteeringCancelEval(baseConfig: ZeusConfig, tempDir: URL) async -> EvalCaseResult {
        let start = ContinuousClock.now
        let fixture = renderBenchmarkCandlestickChart(width: 1280, height: 720)
        let frame = makeFixtureFrame(fixture: fixture)
        let planner = EvalSteeringPlanner()
        let driver = DryRunInputDriver()

        var cfg = baseConfig
        cfg.provider = .demo
        cfg.model = "mock-eval"
        cfg.interactionMode = .act
        cfg.reviewMode = .never
        cfg.fastCommandRoutingEnabled = false
        cfg.selfLearningEnabled = false
        cfg.useStreamingCommands = true
        cfg.maxSteps = 4

        let session = AgentSession(
            goal: "Wait slowly then click",
            config: cfg,
            planner: planner,
            capturer: EvalStaticCapturer(frame: frame),
            inputDriver: driver,
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("eval-steer.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            sessionsDirectory: tempDir.appendingPathComponent("steer-sessions"),
            closeButtonInspector: { _ in nil },
            screenLockChecker: { false }
        )

        let runTask = Task(priority: .high) { await session.run(autoDenyConfirmations: true) }
        await planner.waitUntilTurn1Started()

        let steerStart = ContinuousClock.now
        await session.steer("Click top-left instead")
        let result = await runTask.value
        let cancelLatencyMs = await planner.cancelDelayMsSince(steerStart)
        let calls = await planner.callCount
        let ops = await driver.recordedOperations

        let succeeded: Bool
        if case .success = result { succeeded = true } else { succeeded = false }
        // Tight cancellation budget (250 ms) catches regressions while remaining deterministic on CI.
        let withinBudget = cancelLatencyMs.map { $0 >= 0 && $0 <= steeringCancelThresholdMs } ?? false
        let passed = succeeded && calls == 3 && withinBudget && ops.contains { $0.contains("click(") }
        let cancelStr = cancelLatencyMs.map { String(format: "%.2fms", $0) } ?? "missing"
        var metrics: [String: Double] = [
            "planner_calls": Double(calls),
        ]
        if let cancelLatencyMs {
            metrics["cancel_to_reobserve_ms"] = cancelLatencyMs
        }
        return EvalCaseResult(
            name: "steering_cancel_latency",
            passed: passed,
            durationMs: start.elapsedMilliseconds,
            details: "cancel_to_reobserve=\(cancelStr) calls=\(calls) ops=\(ops.count) ok=\(succeeded)",
            metrics: metrics
        )
    }

    private static func runSemanticAXEval(baseConfig: ZeusConfig, tempDir: URL) async -> EvalCaseResult {
        let start = ContinuousClock.now
        let frame = makeFixtureFrame(width: 1000, height: 1000)
        let planner = EvalFailIfCalledPlanner()
        let driver = DryRunInputDriver()

        let elements = [
            UIElementSummary(
                elementID: 1, role: "AXButton", title: "Export", label: "Export",
                frameX: 180, frameY: 380, frameWidth: 80, frameHeight: 40,
                normalizedCenterX: 220, normalizedCenterY: 400
            ),
            UIElementSummary(
                elementID: 2, role: "AXButton", title: "Export", label: "Export",
                frameX: 580, frameY: 380, frameWidth: 80, frameHeight: 40,
                normalizedCenterX: 620, normalizedCenterY: 400
            ),
        ]

        var cfg = baseConfig
        cfg.provider = .demo
        cfg.interactionMode = .act
        cfg.reviewMode = .never
        cfg.fastCommandRoutingEnabled = true
        cfg.selfLearningEnabled = false
        cfg.maxSteps = 2

        let session = AgentSession(
            goal: "click the second Export button",
            config: cfg,
            planner: planner,
            capturer: EvalStaticCapturer(frame: frame),
            inputDriver: driver,
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("eval-ax.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: elements) },
            sessionsDirectory: tempDir.appendingPathComponent("ax-sessions"),
            closeButtonInspector: { _ in nil },
            screenLockChecker: { false }
        )
        let result = await session.run(autoDenyConfirmations: true)
        let calls = await planner.callCount
        let ops = await driver.recordedOperations
        let succeeded: Bool
        if case .success = result { succeeded = true } else { succeeded = false }
        let passed = succeeded && calls == 0 && ops.contains { $0.contains("click(620, 400") }
        return EvalCaseResult(
            name: "semantic_ax_zero_vlm",
            passed: passed,
            durationMs: start.elapsedMilliseconds,
            details: "planner_calls=\(calls) ops=\(ops.joined(separator: ","))",
            metrics: [
                "planner_calls": Double(calls),
                "duration_ms": start.elapsedMilliseconds,
            ]
        )
    }

    private static func runVerifiedAnchorEval(baseConfig: ZeusConfig, tempDir: URL) async -> EvalCaseResult {
        let start = ContinuousClock.now
        let frame = makeFixtureFrame(width: 1000, height: 1000)
        let planner = EvalFailIfCalledPlanner()
        let driver = DryRunInputDriver()
        let store = SelfLearningStore(memoryURL: tempDir.appendingPathComponent("anchor-memory.json"))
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

        let windowCtx = WindowContextSnapshot(frontmostAppName: "Publisher", frontmostBundleID: "com.example.App")
        let elements = [
            UIElementSummary(
                elementID: 1, role: "AXButton", title: "Publish Preview", label: "Publish Preview",
                frameX: 200, frameY: 120, frameWidth: 80, frameHeight: 40,
                normalizedCenterX: 240, normalizedCenterY: 140
            ),
            UIElementSummary(
                elementID: 2, role: "AXButton", title: "Publish Draft Changes", label: "Publish Draft Changes",
                frameX: 720, frameY: 120, frameWidth: 80, frameHeight: 40,
                normalizedCenterX: 760, normalizedCenterY: 140
            ),
        ]

        var cfg = baseConfig
        cfg.provider = .demo
        cfg.interactionMode = .act
        cfg.reviewMode = .never
        cfg.fastCommandRoutingEnabled = true
        cfg.selfLearningEnabled = true
        cfg.maxSteps = 2

        let session = AgentSession(
            goal: "click Publish",
            config: cfg,
            planner: planner,
            capturer: EvalStaticCapturer(frame: frame),
            inputDriver: driver,
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("eval-anchor.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: windowCtx, elements: elements) },
            sessionsDirectory: tempDir.appendingPathComponent("anchor-sessions"),
            learningStore: store,
            closeButtonInspector: { _ in nil },
            screenLockChecker: { false }
        )
        let result = await session.run(autoDenyConfirmations: true)
        let calls = await planner.callCount
        let ops = await driver.recordedOperations
        let succeeded: Bool
        if case .success = result { succeeded = true } else { succeeded = false }
        let passed = succeeded && calls == 0 && ops.contains { $0.contains("click(760, 140") }
        return EvalCaseResult(
            name: "verified_anchor_zero_vlm",
            passed: passed,
            durationMs: start.elapsedMilliseconds,
            details: "planner_calls=\(calls) ops=\(ops.joined(separator: ","))",
            metrics: [
                "planner_calls": Double(calls),
                "duration_ms": start.elapsedMilliseconds,
            ]
        )
    }

    private static func runExecutorEndToEndEval(tempDir: URL) async -> EvalCaseResult {
        let start = ContinuousClock.now
        let webCtx = WindowContextSnapshot(frontmostAppName: "Chrome", frontmostBundleID: "com.google.Chrome", windowTitle: "Checkout $189")
        let buy = DesktopAction.click(target: .query("Buy Now $189"), button: .left, clicks: 1)
        let wipe = DesktopAction.click(target: .query("Empty Trash"), button: .left, clicks: 1)
        let allowUnderCap = SafetyGate.evaluate(
            action: buy, context: webCtx, reviewMode: .safe,
            resolvedTargetLabel: "Buy Now $189", executorPolicyMode: true, maxAutoSpendUSD: 250
        ) == .allow
        let blockWipe: Bool = if case .confirm = SafetyGate.evaluate(
            action: wipe, context: webCtx, reviewMode: .never,
            resolvedTargetLabel: "Empty Trash", allowDestructiveInNeverMode: true, executorPolicyMode: true
        ) { true } else { false }
        let shellCmd = OrchestrateCommand(kind: .shell, target: "echo eval-exec-ok")
        let shellResult = await LocalToolOrchestrator().execute(shellCmd)
        let shellOk = shellResult.ok && shellResult.output == "eval-exec-ok"
        let missionOK: Bool
        do {
            let mStore = try SQLiteMissionStore(url: tempDir.appendingPathComponent("eval-missions.sqlite3"))
            let mandates = MandateStore(url: tempDir.appendingPathComponent("eval-mandates.json"))
            let m = MissionMandate(title: "Eval ticket", maxSpend: 250, currency: "USD")
            try mandates.save(m)
            let mission = MissionRecord(title: "Eval ticket", goal: "Buy ticket", mandateID: m.id, phase: .searching)
            try mStore.create(mission)
            let runner = MissionRunner(store: mStore, mandateStore: mandates, mail: nil) { _, _, _ in
                MissionStepOutcome(nextPhase: .completed, summary: "Done", spendRecorded: 189)
            }
            let tick = await runner.runMission(id: mission.id)
            missionOK = tick?.newPhase == .completed && mandates.mandate(id: m.id)?.remainingBudget == 61
        } catch {
            missionOK = false
        }
        let vault = InMemoryBlindVault(["card.number": "4242424242424242"])
        let vaultCmd = PageCommand(operation: "fill_vault", target: "P1", value: "card.number")
        let vaultOk = vault.value(forSlot: "card.number") == "4242424242424242"
            && vaultCmd?.summary.contains("4242424242424242") == false
        let passed = allowUnderCap && blockWipe && shellOk && missionOK && vaultOk
        return EvalCaseResult(
            name: "executor_end_to_end",
            passed: passed,
            durationMs: start.elapsedMilliseconds,
            details: "allow_under_cap=\(allowUnderCap) block_wipe=\(blockWipe) shell_ok=\(shellOk) mission_ok=\(missionOK) vault_ok=\(vaultOk)",
            metrics: ["duration_ms": start.elapsedMilliseconds]
        )
    }

    private static func runSafetyGuardsEval(baseConfig: ZeusConfig, tempDir: URL) async -> EvalCaseResult {
        let start = ContinuousClock.now
        let frame = makeFixtureFrame(width: 1000, height: 1000)

        var safeCfg = baseConfig
        safeCfg.provider = .demo
        safeCfg.interactionMode = .act
        safeCfg.reviewMode = .safe
        safeCfg.fastCommandRoutingEnabled = false
        safeCfg.selfLearningEnabled = false
        safeCfg.maxSteps = 6

        // 1. Window close button requires confirmation and blocks when denied.
        let closeDriver = DryRunInputDriver()
        let closePlanner = EvalScriptedPlanner(turns: [[
            .click(target: .point(PointSpec(x: 20, y: 40, unit: .grid1000)), button: .left, clicks: 1),
        ]])
        let closeSession = AgentSession(
            goal: "Click red button",
            config: safeCfg,
            planner: closePlanner,
            capturer: EvalStaticCapturer(frame: frame),
            inputDriver: closeDriver,
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("eval-close.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            sessionsDirectory: tempDir.appendingPathComponent("close-sessions"),
            closeButtonInspector: { _ in "AXCloseButton" },
            screenLockChecker: { false }
        )
        let closeRes = await closeSession.run(autoDenyConfirmations: true)
        let closeBlocked: Bool
        if case .failure = closeRes { closeBlocked = true } else { closeBlocked = false }
        let closeNoClick = await closeDriver.recordedOperations.isEmpty

        // 2. 3 consecutive all-refused turns auto-stop cleanly.
        var guideCfg = safeCfg
        guideCfg.interactionMode = .guide
        let repeatedClick = DesktopAction.click(
            target: .point(PointSpec(x: 100, y: 100, unit: .grid1000)),
            button: .left,
            clicks: 1
        )
        let refusePlanner = EvalScriptedPlanner(turns: Array(repeating: [repeatedClick], count: 6))
        let refuseSession = AgentSession(
            goal: "Stuck loop test",
            config: guideCfg,
            planner: refusePlanner,
            capturer: EvalStaticCapturer(frame: frame),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("eval-refuse.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            sessionsDirectory: tempDir.appendingPathComponent("refuse-sessions"),
            closeButtonInspector: { _ in nil },
            screenLockChecker: { false }
        )
        let refuseRes = await refuseSession.run()
        let refuseCalls = await refusePlanner.callCount
        let refuseStopped: Bool
        if case .failure(let err) = refuseRes {
            refuseStopped = err.localizedDescription.contains("3 consecutive")
        } else {
            refuseStopped = false
        }

        // 3. Mid-batch major layout mutation aborts trailing typeText.
        var batchCfg = safeCfg
        batchCfg.reviewMode = .never
        let batchDriver = DryRunInputDriver()
        let batchPlanner = EvalScriptedPlanner(turns: [
            [
                .click(target: .point(PointSpec(x: 200, y: 200, unit: .grid1000)), button: .left, clicks: 1),
                .typeText(text: "must-not-run", submit: false),
            ],
            [.done(summary: "Re-observed cleanly")],
        ])
        let batchSession = AgentSession(
            goal: "Batch click then type",
            config: batchCfg,
            planner: batchPlanner,
            capturer: EvalMutatingCapturer(frame: frame, driver: batchDriver, delta: 0.28, tileFraction: 0.5),
            inputDriver: batchDriver,
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("eval-batch.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            sessionsDirectory: tempDir.appendingPathComponent("batch-sessions"),
            closeButtonInspector: { _ in nil },
            screenLockChecker: { false }
        )
        _ = await batchSession.run()
        let batchOps = await batchDriver.recordedOperations
        let batchAbortedType = batchOps.contains { $0.contains("click(") } && !batchOps.contains { $0.contains("must-not-run") }

        let passed = closeBlocked && closeNoClick && refuseStopped && refuseCalls == 3 && batchAbortedType
        return EvalCaseResult(
            name: "safety_guards_end_to_end",
            passed: passed,
            durationMs: start.elapsedMilliseconds,
            details: "close_blocked=\(closeBlocked) refuse_stop_calls=\(refuseCalls) batch_abort=\(batchAbortedType)",
            metrics: [
                "close_blocked": closeBlocked ? 1 : 0,
                "refuse_stop_calls": Double(refuseCalls),
                "batch_abort": batchAbortedType ? 1 : 0,
            ]
        )
    }

    // MARK: - Hardware Audio Evals

    private static func runAudioHardwareVPIOCaptureEval() async -> EvalCaseResult {
        let start = ContinuousClock.now
        let probe = await AudioRecorder.runHardwareSelfCheck(enableHardwareAEC: true, durationMs: 350)
        let onDeviceSpeechReady = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))?.supportsOnDeviceRecognition ?? false

        let player = StreamingPCMPlayer()
        player.enqueue(pcm16Data: Data(repeating: 0, count: 960), sampleRate: 24_000)
        try? await Task.sleep(for: .milliseconds(40))
        player.interruptAndFlush()
        player.stop()

        let passed = probe.inputDeviceCount >= 1
            && probe.sampleRate > 0
            && probe.channelCount >= 1
            && probe.callbacksReceived >= 1
            && probe.errorMessage == nil
        let rmsStr = String(format: "%.4f", probe.peakRMS)
        let errSuffix = probe.errorMessage.map { " err=\($0)" } ?? ""
        let details = "device=\"\(probe.defaultInputName)\" inputs=\(probe.inputDeviceCount) rate=\(Int(probe.sampleRate))Hz ch=\(probe.channelCount) vpio=\(probe.vpioActive) callbacks=\(probe.callbacksReceived) peak_rms=\(rmsStr) resampled_peak_int16=\(probe.resampledPeakInt16) on_device_speech=\(onDeviceSpeechReady)\(errSuffix)"
        return EvalCaseResult(
            name: "audio_hw_vpio_capture",
            passed: passed,
            durationMs: start.elapsedMilliseconds,
            details: details,
            metrics: [
                "input_devices": Double(probe.inputDeviceCount),
                "sample_rate": probe.sampleRate,
                "channels": Double(probe.channelCount),
                "vpio_active": probe.vpioActive ? 1 : 0,
                "callbacks": Double(probe.callbacksReceived),
                "peak_rms": Double(probe.peakRMS),
                "resampled_peak_int16": Double(probe.resampledPeakInt16),
                "on_device_speech": onDeviceSpeechReady ? 1 : 0,
            ]
        )
    }

    private static func runAudioHardwareWhisperE2EEval(tempDir: URL) async -> EvalCaseResult {
        let start = ContinuousClock.now
        defer { VoiceTranscriber.shutdownServerSync() }

        guard let wavURL = SpeechFixture.url("ZEUS_SPEECH_FIXTURE") else {
            return EvalCaseResult(
                name: "audio_hw_whisper_e2e",
                passed: false,
                durationMs: start.elapsedMilliseconds,
                details: "Set ZEUS_SPEECH_FIXTURE to a 16 kHz WAV recording of scroll down"
            )
        }

        await VoiceTranscriber.warmupServer()
        let sttStart = ContinuousClock.now
        do {
            let heard = try await VoiceTranscriber.transcribe(audioFileURL: wavURL)
            let sttMs = sttStart.elapsedMilliseconds
            let matched = FastCommandRouter.match(goal: heard, interactionMode: .act)
            let matchedScroll: Bool
            if case .scroll = matched { matchedScroll = true } else { matchedScroll = false }
            let passed = matchedScroll && sttMs < 400.0
            let sttStr = String(format: "%.1f", sttMs)
            return EvalCaseResult(
                name: "audio_hw_whisper_e2e",
                passed: passed,
                durationMs: start.elapsedMilliseconds,
                details: "stt=\(sttStr)ms heard=\"\(heard)\" fast_action=\(matched?.summary ?? "none")",
                metrics: [
                    "stt_ms": sttMs,
                    "fast_path_scroll": matchedScroll ? 1 : 0,
                ]
            )
        } catch {
            return EvalCaseResult(
                name: "audio_hw_whisper_e2e",
                passed: false,
                durationMs: start.elapsedMilliseconds,
                details: "Whisper transcribe error: \(error.localizedDescription)"
            )
        }
    }

    private static func runLocalROIGrounderOllamaEval(config: ZeusConfig) async -> EvalCaseResult {
        let start = ContinuousClock.now
        let discovery = await OllamaDiscovery.discover()
        guard discovery.reachable else {
            return EvalCaseResult(
                name: "local_roi_grounder_ollama",
                passed: false,
                durationMs: start.elapsedMilliseconds,
                details: "Ollama not reachable on 127.0.0.1:11434"
            )
        }
        let targetModel = discovery.models.first(where: { $0.name == config.localGrounderModel })?.name
            ?? discovery.models.first(where: \.supportsVision)?.name
            ?? config.localGrounderModel

        let wasWarm = await LocalROIGrounder.isModelWarm(model: targetModel)
        var coldWarmupMs = 0.0
        if !wasWarm {
            let warmStart = ContinuousClock.now
            let warmed = await LocalROIGrounder.warmup(
                model: targetModel,
                keepAlive: "10m",
                timeoutSeconds: 45.0
            )
            coldWarmupMs = warmStart.elapsedMilliseconds
            guard warmed else {
                return EvalCaseResult(
                    name: "local_roi_grounder_ollama",
                    passed: false,
                    durationMs: start.elapsedMilliseconds,
                    details: "Ollama warmup failed for \(targetModel)"
                )
            }
        }

        let fixture = renderBenchmarkCandlestickChart(width: 1280, height: 720)
        let geom = DisplayGeometry(
            displayID: 1,
            logicalOriginX: 0,
            logicalOriginY: 0,
            logicalWidth: Double(fixture.width),
            logicalHeight: Double(fixture.height),
            pixelWidth: fixture.width,
            pixelHeight: fixture.height,
            backingScaleFactor: 1.0,
            imageWidth: fixture.width,
            imageHeight: fixture.height
        )
        guard let grounded = await LocalROIGrounder.ground(
            query: "highest green peak candle",
            in: fixture.image,
            geometry: geom,
            model: targetModel,
            timeoutSeconds: 15.0
        ) else {
            return EvalCaseResult(
                name: "local_roi_grounder_ollama",
                passed: false,
                durationMs: start.elapsedMilliseconds,
                details: "model=\(targetModel) returned nil"
            )
        }
        let gridErr = hypot(grounded.normX - fixture.peakNormX, grounded.normY - fixture.peakNormY)
        let pxErr = hypot(
            (grounded.normX - fixture.peakNormX) * Double(fixture.width) / 1000.0,
            (grounded.normY - fixture.peakNormY) * Double(fixture.height) / 1000.0
        )
        let passed = gridErr <= 65.0
        let ptStr = String(format: "(%.1f,%.1f) err=%.1f grid/%.1fpx", grounded.normX, grounded.normY, gridErr, pxErr)
        let latStr = String(format: "%.0f", grounded.latencyMs)
        let warmStr = String(format: "%.0f", coldWarmupMs)
        return EvalCaseResult(
            name: "local_roi_grounder_ollama",
            passed: passed,
            durationMs: start.elapsedMilliseconds,
            details: "model=\(grounded.modelUsed) was_warm=\(wasWarm) cold_warmup=\(warmStr)ms latency=\(latStr)ms pred=\(ptStr)",
            metrics: [
                "was_warm": wasWarm ? 1 : 0,
                "cold_warmup_ms": coldWarmupMs,
                "latency_ms": grounded.latencyMs,
                "peak_err_grid": gridErr,
                "peak_err_px": pxErr,
            ]
        )
    }

    private static func runVisualActionVerifierOllamaEval(config: ZeusConfig) async -> EvalCaseResult {
        let start = ContinuousClock.now
        let discovery = await OllamaDiscovery.discover()
        guard discovery.reachable else {
            return EvalCaseResult(
                name: "visual_action_verifier_ollama",
                passed: false,
                durationMs: start.elapsedMilliseconds,
                details: "Ollama not reachable on 127.0.0.1:11434"
            )
        }
        let targetModel = discovery.models.first(where: { $0.name == config.localGrounderModel })?.name
            ?? discovery.models.first(where: \.supportsVision)?.name
            ?? config.localGrounderModel

        if !(await LocalROIGrounder.isModelWarm(model: targetModel)) {
            let warmed = await LocalROIGrounder.warmup(model: targetModel, keepAlive: "10m", timeoutSeconds: 45.0)
            guard warmed else {
                return EvalCaseResult(
                    name: "visual_action_verifier_ollama",
                    passed: false,
                    durationMs: start.elapsedMilliseconds,
                    details: "Ollama warmup failed for \(targetModel)"
                )
            }
        }

        let beforeFrame = renderVerificationCanvasFrame(savedBanner: false)
        let afterChangedFrame = renderVerificationCanvasFrame(savedBanner: true)
        let sameWin = WindowContextSnapshot(
            frontmostAppName: "Settings",
            frontmostBundleID: "com.apple.systempreferences",
            windowTitle: "Preferences"
        )
        let escalator = VisualActionVerifier.makeLocalOllamaEscalator(
            model: targetModel,
            timeoutSeconds: 15.0
        )

        let changedCtx = ActionVerificationContext(
            actionSummary: "click Save button",
            beforeWindow: sameWin,
            afterWindow: sameWin,
            lumaDelta: 0.008,
            changedTileFraction: 0.0625,
            beforeFrame: beforeFrame,
            afterFrame: afterChangedFrame
        )
        let changedVerdict = await VisualActionVerifier.verify(changedCtx, visualEscalate: escalator)

        let unchangedCtx = ActionVerificationContext(
            actionSummary: "click Save button",
            beforeWindow: sameWin,
            afterWindow: sameWin,
            lumaDelta: 0.008,
            changedTileFraction: 0.0625,
            beforeFrame: beforeFrame,
            afterFrame: beforeFrame
        )
        let unchangedVerdict = await VisualActionVerifier.verify(unchangedCtx, visualEscalate: escalator)

        let changedConfirmed: Bool
        if case .confirmed = changedVerdict { changedConfirmed = true } else { changedConfirmed = false }
        let unchangedNotConfirmed: Bool
        if case .confirmed = unchangedVerdict { unchangedNotConfirmed = false } else { unchangedNotConfirmed = true }

        let elapsed = start.elapsedMilliseconds
        let passed = changedConfirmed && unchangedNotConfirmed
        return EvalCaseResult(
            name: "visual_action_verifier_ollama",
            passed: passed,
            durationMs: elapsed,
            details: "model=\(targetModel) changed=\(verdictLabel(changedVerdict)) unchanged=\(verdictLabel(unchangedVerdict))",
            metrics: [
                "changed_confirmed": changedConfirmed ? 1 : 0,
                "unchanged_not_confirmed": unchangedNotConfirmed ? 1 : 0,
                "duration_ms": elapsed,
            ]
        )
    }

    private static func runOpenAIResponsesLiveEval(config: ZeusConfig) async -> EvalCaseResult {
        let start = ContinuousClock.now
        let openAICred = KeychainStore().resolveCredential(for: .openai)
        let targetBaseURL: String
        let targetModel: String
        let targetKey: String
        let endpointLabel: String

        if config.provider == .openai, openAICred.isPresent, let key = openAICred.apiKey {
            targetBaseURL = config.resolvedBaseURL()
            targetModel = config.model
            targetKey = key
            endpointLabel = "openai"
        } else {
            let discovery = await OllamaDiscovery.discover()
            guard discovery.reachable else {
                return EvalCaseResult(
                    name: "openai_responses_live_stream",
                    passed: false,
                    durationMs: start.elapsedMilliseconds,
                    details: "Neither OpenAI key nor local Ollama is reachable"
                )
            }
            targetBaseURL = ProviderKind.ollama.defaultBaseURL
            targetModel = discovery.models.first(where: { $0.name == config.localGrounderModel })?.name
                ?? discovery.models.first(where: \.supportsVision)?.name
                ?? config.localGrounderModel
            targetKey = "ollama"
            endpointLabel = "ollama:/v1/responses"
        }

        let client = OpenAIResponsesClient(baseURL: targetBaseURL, model: targetModel, apiKey: targetKey)
        let fixture = renderBenchmarkCandlestickChart(width: 1280, height: 720)
        let frame = makeFixtureFrame(fixture: fixture)

        let req1 = PlannerRequest(
            goal: "Reply with done",
            step: 1,
            maxSteps: 4,
            interactionMode: .guide,
            frame: frame,
            windowContext: WindowContextSnapshot(),
            elements: [],
            history: [],
            steeringDirectives: [],
            correctionFeedback: nil,
            useCoordinateGrid: false,
            useStreamingCommands: true,
            omitImageBecauseUnchanged: false
        )
        let req2 = PlannerRequest(
            goal: "Reply with done",
            step: 2,
            maxSteps: 4,
            interactionMode: .guide,
            frame: frame,
            windowContext: WindowContextSnapshot(),
            elements: [],
            history: ["Step 1 completed"],
            steeringDirectives: [],
            correctionFeedback: nil,
            useCoordinateGrid: false,
            useStreamingCommands: true,
            omitImageBecauseUnchanged: true
        )

        var turn1Completed = false
        var turn2Completed = false
        var ttft1 = 0.0
        var ttft2 = 0.0

        do {
            for try await event in client.streamNextStep(request: req1) {
                if case let .completed(_, latency, ttft, _, _) = event {
                    turn1Completed = true
                    ttft1 = ttft ?? Double(latency)
                }
            }
            let resp1 = client.currentPreviousResponseID()

            for try await event in client.streamNextStep(request: req2) {
                if case let .completed(_, latency, ttft, _, _) = event {
                    turn2Completed = true
                    ttft2 = ttft ?? Double(latency)
                }
            }
            let resp2 = client.currentPreviousResponseID()
            client.resetSession()
            let resetCleared = (client.currentPreviousResponseID() == nil)

            let validIDs = (resp1?.isEmpty == false) && (resp2?.isEmpty == false) && (resp2 != resp1)
            let passed = turn1Completed && turn2Completed && validIDs && resetCleared
            let t1Str = String(format: "%.0f", ttft1)
            let t2Str = String(format: "%.0f", ttft2)
            let r1Prefix = String((resp1 ?? "nil").prefix(14))
            let r2Prefix = String((resp2 ?? "nil").prefix(14))
            return EvalCaseResult(
                name: "openai_responses_live_stream",
                passed: passed,
                durationMs: start.elapsedMilliseconds,
                details: "endpoint=\(endpointLabel) model=\(targetModel) ttft1=\(t1Str)ms ttft2=\(t2Str)ms resp1=\(r1Prefix) resp2=\(r2Prefix) reset=\(resetCleared)",
                metrics: [
                    "ttft1_ms": ttft1,
                    "ttft2_ms": ttft2,
                    "reset_cleared": resetCleared ? 1 : 0,
                ]
            )
        } catch {
            return EvalCaseResult(
                name: "openai_responses_live_stream",
                passed: false,
                durationMs: start.elapsedMilliseconds,
                details: "endpoint=\(endpointLabel) model=\(targetModel) error=\(error.localizedDescription)"
            )
        }
    }

    private static func verdictLabel(_ verdict: ActionVerificationVerdict) -> String {
        switch verdict {
        case let .confirmed(reason): return "confirmed(\(reason.prefix(40)))"
        case let .contradicted(reason): return "contradicted(\(reason.prefix(40)))"
        case let .uncertain(reason): return "uncertain(\(reason.prefix(40)))"
        }
    }

    private static func renderVerificationCanvasFrame(savedBanner: Bool) -> CapturedFrame {
        let width = 1280
        let height = 720
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return makeFixtureFrame(width: width, height: height)
        }

        let w = CGFloat(width)
        let h = CGFloat(height)
        ctx.setFillColor(CGColor(red: 0.08, green: 0.10, blue: 0.14, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        // Settings panel background
        ctx.setFillColor(CGColor(red: 0.13, green: 0.16, blue: 0.22, alpha: 1.0))
        ctx.fill(CGRect(x: 220, y: 150, width: 840, height: 420))
        drawText(
            "Workspace Settings",
            at: CGPoint(x: 260, y: 515),
            size: 26,
            color: CGColor(red: 0.94, green: 0.96, blue: 0.99, alpha: 1.0),
            in: ctx
        )

        if savedBanner {
            ctx.setFillColor(CGColor(red: 0.12, green: 0.72, blue: 0.40, alpha: 1.0))
            ctx.fill(CGRect(x: 340, y: 270, width: 600, height: 110))
            drawText(
                "SAVED — Action Complete",
                at: CGPoint(x: 415, y: 315),
                size: 28,
                color: CGColor(red: 0.04, green: 0.10, blue: 0.06, alpha: 1.0),
                in: ctx
            )
        } else {
            ctx.setFillColor(CGColor(red: 0.28, green: 0.31, blue: 0.38, alpha: 1.0))
            ctx.fill(CGRect(x: 340, y: 270, width: 600, height: 110))
            drawText(
                "Status: Pending (Unsaved Draft)",
                at: CGPoint(x: 390, y: 315),
                size: 24,
                color: CGColor(red: 0.85, green: 0.88, blue: 0.93, alpha: 1.0),
                in: ctx
            )
        }

        guard let img = ctx.makeImage() else {
            return makeFixtureFrame(width: width, height: height)
        }
        let geom = DisplayGeometry(
            displayID: 1,
            logicalOriginX: 0,
            logicalOriginY: 0,
            logicalWidth: Double(width),
            logicalHeight: Double(height),
            pixelWidth: width,
            pixelHeight: height,
            backingScaleFactor: 1.0,
            imageWidth: width,
            imageHeight: height
        )
        let jpeg = (try? ScreenCaptureUtilities.encodeJPEG(img, compressionQuality: 0.75)) ?? Data([0xFF, 0xD8, 0xFF, 0xD9])
        return CapturedFrame(
            geometry: geom,
            imageData: jpeg,
            mimeType: "image/jpeg",
            cgImage: img,
            thumbnail16x16: ScreenCaptureUtilities.computeThumbnail16x16(from: img),
            epoch: savedBanner ? 2 : 1
        )
    }


    // MARK: - Autonomous Speaker-to-Mic Acoustic Eval (Hover Playbook)

    /// Extracts the final corrected reminder phrase from a mid-sentence voice correction
    /// such as "Upload the video tomorrow. Actually wait, change that to Friday at noon."
    public static func extractCorrectedReminder(from transcript: String) -> String? {
        let cleaned = transcript
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        let lower = cleaned.lowercased()
        let correctionMarkers = [
            "actually wait, change that to ",
            "actually wait change that to ",
            "actually, change that to ",
            "actually change that to ",
            "change that to ",
            "instead make it ",
            "actually make it ",
        ]
        for marker in correctionMarkers {
            if let range = lower.range(of: marker, options: .backwards) {
                let tail = cleaned[range.upperBound...]
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,;!?\"'")))
                if !tail.isEmpty {
                    return tail
                }
            }
        }
        return cleaned.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,;!?\"'")))
    }

    private static func runSpeakerToMicAcousticEval(tempDir: URL) async -> EvalCaseResult {
        let start = ContinuousClock.now
        guard let fixture = SpeechFixture.url("ZEUS_REMINDER_FIXTURE") else {
            return EvalCaseResult(name: "speaker_to_mic_acoustic", passed: false, durationMs: 0,
                                  details: "Set ZEUS_REMINDER_FIXTURE to a recorded reminder correction WAV.")
        }
        let recorder = AudioRecorder()
        final class PeakTracker: @unchecked Sendable {
            private let lock = NSLock()
            private var value: Float = 0
            func record(_ rms: Float) { lock.withLock { if rms > value { value = rms } } }
            func get() -> Float { lock.withLock { value } }
        }
        let peak = PeakTracker()
        let wavURL: URL
        do {
            wavURL = try await recorder.startRecording { rms in
                peak.record(rms)
            }
        } catch {
            return EvalCaseResult(
                name: "speaker_to_mic_acoustic",
                passed: false,
                durationMs: start.elapsedMilliseconds,
                details: "mic capture failed: \(error.localizedDescription)"
            )
        }
        defer { try? FileManager.default.removeItem(at: wavURL) }

        let played = await Task.detached {
            let player = Process()
            player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
            player.arguments = [fixture.path]
            do { try player.run() } catch { return false }
            player.waitUntilExit()
            return player.terminationStatus == 0
        }.value
        guard played else {
            _ = recorder.stopRecording()
            return EvalCaseResult(name: "speaker_to_mic_acoustic", passed: false,
                                  durationMs: start.elapsedMilliseconds, details: "Fixture playback failed.")
        }
        try? await Task.sleep(for: .milliseconds(350))
        _ = recorder.stopRecording()

        let peakRMS = peak.get()
        if peakRMS < 0.005 {
            return EvalCaseResult(
                name: "speaker_to_mic_acoustic",
                passed: false,
                durationMs: start.elapsedMilliseconds,
                details: "mic heard silence (peak_rms=\(String(format: "%.4f", peakRMS)); check speaker volume)",
                metrics: ["peak_rms": Double(peakRMS)]
            )
        }

        await VoiceTranscriber.warmupServer()
        defer { VoiceTranscriber.shutdownServerSync() }
        let heard: String
        do {
            heard = try await VoiceTranscriber.transcribe(audioFileURL: wavURL)
        } catch {
            return EvalCaseResult(
                name: "speaker_to_mic_acoustic",
                passed: false,
                durationMs: start.elapsedMilliseconds,
                details: "whisper failed: \(error.localizedDescription)"
            )
        }

        guard let corrected = extractCorrectedReminder(from: heard) else {
            return EvalCaseResult(
                name: "speaker_to_mic_acoustic",
                passed: false,
                durationMs: start.elapsedMilliseconds,
                details: "empty corrected reminder from heard=\"\(heard)\""
            )
        }
        let notesStore = NotesStore(rootURL: tempDir.appendingPathComponent("speaker-mic-notes", isDirectory: true))
        _ = try? notesStore.write("reminder.md", content: corrected)
        let persisted = notesStore.read("reminder.md")?.lowercased() ?? ""
        let passed = persisted.contains("friday") && persisted.contains("noon") && !persisted.contains("tomorrow")
        return EvalCaseResult(
            name: "speaker_to_mic_acoustic",
            passed: passed,
            durationMs: start.elapsedMilliseconds,
            details: "peak_rms=\(String(format: "%.4f", peakRMS)) saved=\"\(corrected)\" heard=\"\(heard)\"",
            metrics: ["peak_rms": Double(peakRMS)]
        )
    }

    // MARK: - Live Chart Grounding Eval

    /// Scores chart peak/trough annotations against ground truth in 0..1000 space.
    /// Enforces `<= toleranceGridUnits` (default 35.0) for both peak and trough and fails
    /// scatter-shot annotation sets exceeding `maxAnnotations` (default 4).
    public static func scoreChartAnnotations(
        _ annotations: [ScreenAnnotation],
        geometry: DisplayGeometry,
        peakNormX: Double,
        peakNormY: Double,
        troughNormX: Double,
        troughNormY: Double,
        toleranceGridUnits: Double = chartToleranceGridUnits,
        maxAnnotations: Int = chartMaxAnnotations
    ) -> ChartAnnotationScore {
        let count = annotations.count
        let spuriousCount = max(0, count - maxAnnotations)
        guard count >= 2 else {
            return ChartAnnotationScore(
                passed: false,
                annotationCount: count,
                spuriousAnnotationCount: spuriousCount,
                peakErrGrid: nil,
                troughErrGrid: nil,
                bestPeakNormX: nil,
                bestPeakNormY: nil,
                bestTroughNormX: nil,
                bestTroughNormY: nil,
                failureReason: "expected >=2 annotations, got \(count)"
            )
        }

        let candidates: [(index: Int, normX: Double, normY: Double)] = annotations.enumerated().map { idx, ann in
            let targetX = (ann.style == .arrow || ann.style == .line) ? (ann.endLogicalX ?? ann.logicalX) : ann.logicalX
            let targetY = (ann.style == .arrow || ann.style == .line) ? (ann.endLogicalY ?? ann.logicalY) : ann.logicalY
            let normX = ((targetX - geometry.logicalOriginX) / max(1.0, geometry.logicalWidth)) * 1000.0
            let normY = ((targetY - geometry.logicalOriginY) / max(1.0, geometry.logicalHeight)) * 1000.0
            return (idx, normX, normY)
        }

        var bestPeak = candidates[0]
        var bestTrough = candidates[1]
        var bestPeakDist = Double.greatestFiniteMagnitude
        var bestTroughDist = Double.greatestFiniteMagnitude
        var bestScore = Double.greatestFiniteMagnitude

        for p in candidates {
            let pDist = hypot(p.normX - peakNormX, p.normY - peakNormY)
            for t in candidates where t.index != p.index {
                let tDist = hypot(t.normX - troughNormX, t.normY - troughNormY)
                if pDist + tDist < bestScore {
                    bestScore = pDist + tDist
                    bestPeak = p
                    bestTrough = t
                    bestPeakDist = pDist
                    bestTroughDist = tDist
                }
            }
        }

        let withinTolerance = bestPeakDist <= toleranceGridUnits && bestTroughDist <= toleranceGridUnits
        let noSpurious = count <= maxAnnotations
        let passed = withinTolerance && noSpurious
        let failureReason: String?
        if !noSpurious {
            failureReason = "spurious annotations: got \(count), max allowed \(maxAnnotations)"
        } else if !withinTolerance {
            failureReason = String(
                format: "grid error exceeds %.1f tolerance (peak=%.1f, trough=%.1f)",
                toleranceGridUnits,
                bestPeakDist,
                bestTroughDist
            )
        } else {
            failureReason = nil
        }

        return ChartAnnotationScore(
            passed: passed,
            annotationCount: count,
            spuriousAnnotationCount: spuriousCount,
            peakErrGrid: bestPeakDist,
            troughErrGrid: bestTroughDist,
            bestPeakNormX: bestPeak.normX,
            bestPeakNormY: bestPeak.normY,
            bestTroughNormX: bestTrough.normX,
            bestTroughNormY: bestTrough.normY,
            failureReason: failureReason
        )
    }

    private static func runLiveChartPeakTroughEval(config liveConfig: ZeusConfig, tempDir: URL) async -> EvalCaseResult {
        let start = ContinuousClock.now
        if liveConfig.provider.requiresAPIKey,
           !KeychainStore().resolveCredential(for: liveConfig.provider).isPresent {
            return EvalCaseResult(
                name: "live_chart_peak_trough",
                passed: false,
                durationMs: 0,
                details: "Missing credential for \(liveConfig.provider.rawValue)"
            )
        }

        var cfg = liveConfig
        cfg.interactionMode = .guide
        cfg.reviewMode = .safe
        cfg.maxSteps = 3
        cfg.fastCommandRoutingEnabled = false
        cfg.selfLearningEnabled = false
        cfg.showVLMCoordinateGrid = true

        let fixture = renderBenchmarkCandlestickChart(width: 1280, height: 720)
        let geom = DisplayGeometry(
            displayID: 1,
            logicalOriginX: 0,
            logicalOriginY: 0,
            logicalWidth: Double(fixture.width),
            logicalHeight: Double(fixture.height),
            pixelWidth: fixture.width,
            pixelHeight: fixture.height,
            backingScaleFactor: 1.0,
            imageWidth: fixture.width,
            imageHeight: fixture.height
        )
        let frame = makeFixtureFrame(fixture: fixture, geometry: geom)
        let planner = ProviderFactory.makeClient(config: cfg)

        let session = AgentSession(
            goal: "Point out ONLY the highest peak and the lowest bottom on this chart",
            config: cfg,
            planner: planner,
            capturer: EvalStaticCapturer(frame: frame),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("eval-live-chart.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            sessionsDirectory: tempDir.appendingPathComponent("live-chart-sessions"),
            closeButtonInspector: { _ in nil }
        )

        let collector = Task<[ScreenAnnotation], Never> {
            var collected: [ScreenAnnotation] = []
            for await event in session.events {
                if case .annotated(let annotation) = event {
                    collected.append(annotation)
                }
            }
            return collected
        }

        let result = await session.run(autoDenyConfirmations: true)
        let annotations = await collector.value
        let trace = await session.lastTranscript?.latencyTraces.first
        let modelUsed = trace?.modelUsed ?? cfg.model

        if case let .failure(err) = result {
            return EvalCaseResult(
                name: "live_chart_peak_trough",
                passed: false,
                durationMs: start.elapsedMilliseconds,
                details: "provider=\(cfg.provider.rawValue) model=\(modelUsed) error=\(err.localizedDescription) annotations=\(annotations.count)"
            )
        }

        let score = scoreChartAnnotations(
            annotations,
            geometry: geom,
            peakNormX: fixture.peakNormX,
            peakNormY: fixture.peakNormY,
            troughNormX: fixture.troughNormX,
            troughNormY: fixture.troughNormY
        )

        guard let bestPeakNormX = score.bestPeakNormX,
              let bestPeakNormY = score.bestPeakNormY,
              let bestTroughNormX = score.bestTroughNormX,
              let bestTroughNormY = score.bestTroughNormY,
              let bestPeakDist = score.peakErrGrid,
              let bestTroughDist = score.troughErrGrid else {
            return EvalCaseResult(
                name: "live_chart_peak_trough",
                passed: false,
                durationMs: start.elapsedMilliseconds,
                details: "provider=\(cfg.provider.rawValue) model=\(modelUsed) \(score.failureReason ?? "insufficient annotations")"
            )
        }

        let peakPxErr = hypot(
            (bestPeakNormX - fixture.peakNormX) * Double(fixture.width) / 1000.0,
            (bestPeakNormY - fixture.peakNormY) * Double(fixture.height) / 1000.0
        )
        let troughPxErr = hypot(
            (bestTroughNormX - fixture.troughNormX) * Double(fixture.width) / 1000.0,
            (bestTroughNormY - fixture.troughNormY) * Double(fixture.height) / 1000.0
        )

        let ttftStr = String(format: "%.0f", trace?.ttftMs ?? start.elapsedMilliseconds)
        let peakStr = String(format: "(%.1f,%.1f) err=%.1f grid/%.1fpx", bestPeakNormX, bestPeakNormY, bestPeakDist, peakPxErr)
        let troughStr = String(format: "(%.1f,%.1f) err=%.1f grid/%.1fpx", bestTroughNormX, bestTroughNormY, bestTroughDist, troughPxErr)
        let spuriousSuffix = score.spuriousAnnotationCount > 0 ? " | spurious=\(score.spuriousAnnotationCount)" : ""
        let details = "model=\(modelUsed) ttft=\(ttftStr)ms peak=\(peakStr) | trough=\(troughStr) | annotations=\(score.annotationCount)\(spuriousSuffix)"
        return EvalCaseResult(
            name: "live_chart_peak_trough",
            passed: score.passed,
            durationMs: start.elapsedMilliseconds,
            details: details,
            metrics: [
                "peak_err_grid": bestPeakDist,
                "peak_err_px": peakPxErr,
                "trough_err_grid": bestTroughDist,
                "trough_err_px": troughPxErr,
                "annotation_count": Double(score.annotationCount),
                "spurious_annotations": Double(score.spuriousAnnotationCount),
                "ttft_ms": trace?.ttftMs ?? 0,
                "first_action_ms": trace?.firstActionMs ?? 0,
            ]
        )
    }

    // MARK: - Helpers

    private static func makeFixtureFrame(
        fixture: BenchmarkChartFixture,
        geometry: DisplayGeometry? = nil
    ) -> CapturedFrame {
        let geom = geometry ?? DisplayGeometry(
            displayID: 1,
            logicalOriginX: 0,
            logicalOriginY: 0,
            logicalWidth: Double(fixture.width),
            logicalHeight: Double(fixture.height),
            pixelWidth: fixture.width,
            pixelHeight: fixture.height,
            backingScaleFactor: 1.0,
            imageWidth: fixture.width,
            imageHeight: fixture.height
        )
        let jpeg = (try? ScreenCaptureUtilities.encodeJPEG(fixture.image, compressionQuality: 0.78)) ?? Data()
        return CapturedFrame(
            geometry: geom,
            imageData: jpeg,
            mimeType: "image/jpeg",
            cgImage: fixture.image,
            thumbnail16x16: ScreenCaptureUtilities.computeThumbnail16x16(from: fixture.image),
            epoch: 1
        )
    }

    private static func makeFixtureFrame(width: Int, height: Int) -> CapturedFrame {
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
        ctx.setFillColor(CGColor(red: 0.10, green: 0.12, blue: 0.16, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let img = ctx.makeImage()!
        let geom = DisplayGeometry(
            displayID: 1,
            logicalOriginX: 0,
            logicalOriginY: 0,
            logicalWidth: Double(width),
            logicalHeight: Double(height),
            pixelWidth: width,
            pixelHeight: height,
            backingScaleFactor: 1.0,
            imageWidth: width,
            imageHeight: height
        )
        return CapturedFrame(
            geometry: geom,
            imageData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            mimeType: "image/jpeg",
            cgImage: img,
            thumbnail16x16: Array(repeating: 0, count: 256),
            epoch: 1
        )
    }

    private static func drawText(_ text: String, at origin: CGPoint, size: CGFloat, color: CGColor, in ctx: CGContext) {
        let font = CTFontCreateWithName("Menlo-Regular" as CFString, size, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
        ]
        let attr = NSAttributedString(string: text, attributes: attrs)
        let line = CTLineCreateWithAttributedString(attr)
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.textPosition = origin
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private static func buildLiveDuplexBackend(config: ZeusConfig) -> (backend: (any LiveMultimodalBackend)?, error: String?) {
        if config.provider.isLocalOnly || config.provider == .demo {
            return (nil, "Local-only provider (\(config.provider.rawValue)) blocks cloud live duplex sockets; pass --provider gemini or --provider openai explicitly.")
        }
        let store = KeychainStore()
        let geminiKey = store.resolveCredential(for: .gemini, allowInteractiveUI: false).apiKey
        let openAIKey = store.resolveCredential(for: .openai, allowInteractiveUI: false).apiKey

        let backend: (any LiveMultimodalBackend)?
        do {
            switch config.provider {
            case .openai:
                if let openAIKey, !openAIKey.isEmpty {
                    let model = config.model.contains("realtime") ? config.model : "gpt-realtime-2.1"
                    backend = try OpenAIRealtimeMultimodalClient(apiKey: openAIKey, model: model)
                } else {
                    backend = nil
                }
            case .gemini:
                if let geminiKey, !geminiKey.isEmpty {
                    let model = GeminiLiveMultimodalClient.resolvedLiveModel(for: config.model)
                    backend = try GeminiLiveMultimodalClient(apiKey: geminiKey, model: model)
                } else {
                    backend = nil
                }
            default:
                if let geminiKey, !geminiKey.isEmpty {
                    backend = try GeminiLiveMultimodalClient(apiKey: geminiKey, model: "gemini-4-live")
                } else if let openAIKey, !openAIKey.isEmpty {
                    backend = try OpenAIRealtimeMultimodalClient(apiKey: openAIKey, model: "gpt-realtime-2.1")
                } else {
                    backend = nil
                }
            }
        } catch {
            return (nil, "Failed to construct live duplex client: \(error.localizedDescription)")
        }

        guard let backend else {
            return (nil, "No Gemini or OpenAI API key configured for live duplex socket eval")
        }
        return (backend, nil)
    }

    static func runLiveDuplexSocketEval(config: ZeusConfig) async -> EvalCaseResult {
        let start = ContinuousClock.now
        let resolved = buildLiveDuplexBackend(config: config)
        guard let backend = resolved.backend else {
            return EvalCaseResult(
                name: "live_duplex_socket",
                passed: false,
                durationMs: start.elapsedMilliseconds,
                details: resolved.error ?? "No live duplex backend available"
            )
        }

        let fixture = renderBenchmarkCandlestickChart(width: 1280, height: 720)
        let frame = makeFixtureFrame(fixture: fixture)
        let jpegData = CoordinateGridOverlay.jpegData(for: frame, drawGrid: false)
        let promptText = "Call the say tool right now with text \"READY\". Do not call any other tool."

        return await runLiveDuplexProbe(
            backend: backend,
            jpegData: jpegData,
            promptText: promptText,
            timeoutSeconds: 15.0
        )
    }

    static func runLiveDuplexAudioEval(config: ZeusConfig, tempDir: URL) async -> EvalCaseResult {
        let start = ContinuousClock.now
        let resolved = buildLiveDuplexBackend(config: config)
        guard let backend = resolved.backend else {
            return EvalCaseResult(
                name: "live_duplex_audio",
                passed: false,
                durationMs: start.elapsedMilliseconds,
                details: resolved.error ?? "No live duplex backend available"
            )
        }

        guard let wavURL = SpeechFixture.url("ZEUS_DUPLEX_FIXTURE"),
              let wavData = try? Data(contentsOf: wavURL),
              let pcmBase = extractWAVPCMData(wavData) else {
            return EvalCaseResult(
                name: "live_duplex_audio",
                passed: false,
                durationMs: start.elapsedMilliseconds,
                details: "Provide a recorded 16 kHz PCM16 ZEUS_DUPLEX_FIXTURE WAV"
            )
        }
        // Append 800 ms of trailing silence so automaticActivityDetection (300 ms) ends the turn.
        let silenceBytes = Data(repeating: 0, count: 16_000 * 2 * 8 / 10)
        let pcm16 = pcmBase + silenceBytes

        actor AudioProbeState {
            var connected = false
            var sentAudio = false
            var timedOut = false
            var events = 0
            var toolCalls = 0
            var inputText = ""
            var outputText = ""
            var lastError: String?
            var firstReplyMs: Double?

            func markConnected() { connected = true }
            func tryClaimAudioSend() -> Bool {
                guard !sentAudio else { return false }
                sentAudio = true
                return true
            }
            func markTimedOut() { timedOut = true }
            func markEvent() { events += 1 }
            func appendInput(_ s: String) {
                if !s.isEmpty { inputText += s }
            }
            func appendOutput(_ s: String, elapsed: Double) {
                if !s.isEmpty {
                    outputText += s
                    if firstReplyMs == nil { firstReplyMs = elapsed }
                }
            }
            func recordToolCall(elapsed: Double) {
                toolCalls += 1
                if firstReplyMs == nil { firstReplyMs = elapsed }
            }
            func setError(_ e: String) { lastError = e }
            func snapshot() -> (connected: Bool, timedOut: Bool, events: Int, toolCalls: Int, inputText: String, outputText: String, error: String?, firstReplyMs: Double?) {
                (connected, timedOut, events, toolCalls, inputText, outputText, lastError, firstReplyMs)
            }
        }

        let state = AudioProbeState()
        let eventStream = backend.events
        let probeTask = Task {
            do {
                try await backend.connect(interactionMode: .guide, speakAudio: false)
            } catch {
                await state.setError("connect failed: \(error.localizedDescription)")
                return
            }
            let sendChunks: @Sendable () async -> Void = {
                guard await state.tryClaimAudioSend() else { return }
                let chunkSize = 3_200 // 100 ms of 16 kHz Int16 mono
                var offset = 0
                while offset < pcm16.count && !Task.isCancelled {
                    let end = min(pcm16.count, offset + chunkSize)
                    await backend.sendAudioPCM16(pcm16.subdata(in: offset..<end), sampleRate: 16_000)
                    offset = end
                    try? await Task.sleep(for: .milliseconds(25))
                }
            }

            for await event in eventStream {
                if Task.isCancelled { break }
                await state.markEvent()
                switch event {
                case .connected:
                    await state.markConnected()
                    Task { await sendChunks() }
                case let .inputTranscript(t):
                    await state.appendInput(t)
                case let .outputText(t):
                    await state.appendOutput(t, elapsed: start.elapsedMilliseconds)
                case let .toolCall(call):
                    await state.recordToolCall(elapsed: start.elapsedMilliseconds)
                    if let txt = call.text, !txt.isEmpty {
                        await state.appendOutput(txt, elapsed: start.elapsedMilliseconds)
                    }
                    await backend.sendToolResponse(callID: call.id, name: call.name, responseJSON: #"{"ok":true}"#)
                    return
                case .turnComplete:
                    let snap = await state.snapshot()
                    if !snap.outputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || snap.toolCalls > 0 {
                        return
                    }
                case let .disconnected(reason):
                    let snap = await state.snapshot()
                    if snap.outputText.isEmpty && snap.toolCalls == 0 {
                        await state.setError(reason.isEmpty ? "disconnected before audio reply" : reason)
                    }
                    return
                case let .reconnecting(reason):
                    let lower = reason.lowercased()
                    if !lower.contains("goaway") && !lower.contains("rotating") {
                        await state.setError("server error: \(reason)")
                        return
                    }
                case .toolCancelled, .audioChunk:
                    break
                }
            }
        }

        let timeoutTask = Task {
            try? await Task.sleep(for: .seconds(15.0))
            guard !Task.isCancelled else { return }
            await state.markTimedOut()
            probeTask.cancel()
            await backend.disconnect()
        }

        await probeTask.value
        timeoutTask.cancel()
        await backend.disconnect()

        let snap = await state.snapshot()
        let outClean = snap.outputText.trimmingCharacters(in: .whitespacesAndNewlines)
        let inClean = snap.inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        var effectiveError = snap.error
        if snap.timedOut && effectiveError == nil && outClean.isEmpty && snap.toolCalls == 0 {
            effectiveError = "timed out after 15.0s"
        }
        let passed = snap.connected && !snap.timedOut && effectiveError == nil && (!outClean.isEmpty || snap.toolCalls > 0)
        var metrics: [String: Double] = [
            "events_received": Double(snap.events),
            "tool_calls_received": Double(snap.toolCalls),
            "pcm_bytes_sent": Double(pcm16.count),
        ]
        if let firstReplyMs = snap.firstReplyMs {
            metrics["first_reply_ms"] = firstReplyMs
        }
        let errNote = effectiveError.map { " error=\($0)" } ?? ""
        return EvalCaseResult(
            name: "live_duplex_audio",
            passed: passed,
            durationMs: start.elapsedMilliseconds,
            details: "backend=\(backend.backendName) connected=\(snap.connected) heard=\"\(inClean.prefix(60))\" reply=\"\(outClean.prefix(80))\" tool_calls=\(snap.toolCalls)\(errNote)",
            metrics: metrics
        )
    }

    private static func extractWAVPCMData(_ wav: Data) -> Data? {
        guard wav.count > 44,
              String(data: wav.subdata(in: 0..<4), encoding: .ascii) == "RIFF",
              String(data: wav.subdata(in: 8..<12), encoding: .ascii) == "WAVE" else {
            return nil
        }
        var offset = 12
        while offset + 8 <= wav.count {
            let id = String(data: wav.subdata(in: offset..<(offset + 4)), encoding: .ascii)
            let size = wav.subdata(in: (offset + 4)..<(offset + 8)).withUnsafeBytes {
                Int($0.loadUnaligned(as: UInt32.self).littleEndian)
            }
            let payloadStart = offset + 8
            if id == "data", payloadStart + size <= wav.count {
                return wav.subdata(in: payloadStart..<(payloadStart + size))
            }
            offset = payloadStart + size + (size % 2)
        }
        return nil
    }

    static func runLiveDuplexProbe(
        backend: any LiveMultimodalBackend,
        jpegData: Data,
        promptText: String,
        timeoutSeconds: Double = 15.0
    ) async -> EvalCaseResult {
        let start = ContinuousClock.now

        actor ProbeState {
            var connected = false
            var sentProbe = false
            var timedOut = false
            var eventsReceived = 0
            var toolCallsReceived = 0
            var connectMs: Double?
            var firstEventMs: Double?
            var toolCallMs: Double?
            var collectedText = ""
            var lastError: String?

            func setConnectMs(_ ms: Double) { connectMs = ms }
            func markTimedOut() { timedOut = true }
            func markEvent(elapsed: Double) {
                eventsReceived += 1
                if firstEventMs == nil { firstEventMs = elapsed }
            }
            func markConnected() { connected = true }
            func tryClaimProbeSend() -> Bool {
                guard !sentProbe else { return false }
                sentProbe = true
                return true
            }
            func recordToolCall(elapsed: Double) {
                toolCallsReceived += 1
                if toolCallMs == nil { toolCallMs = elapsed }
            }
            func appendText(_ txt: String) { collectedText += txt }
            func setError(_ err: String) { lastError = err }
            func snapshot() -> (connected: Bool, timedOut: Bool, events: Int, toolCalls: Int, connectMs: Double?, firstEventMs: Double?, toolCallMs: Double?, text: String, error: String?) {
                (connected, timedOut, eventsReceived, toolCallsReceived, connectMs, firstEventMs, toolCallMs, collectedText, lastError)
            }
        }

        let state = ProbeState()
        let eventStream = backend.events
        let probeTask = Task {
            do {
                try await backend.connect(interactionMode: .guide, speakAudio: false)
            } catch {
                await state.setError("connect failed: \(error.localizedDescription)")
                return
            }
            guard !Task.isCancelled else { return }
            await state.setConnectMs(start.elapsedMilliseconds)

            let fallbackDelay = min(3.0, timeoutSeconds / 2.0)
            let fallbackTask = Task {
                try? await Task.sleep(for: .seconds(fallbackDelay))
                guard !Task.isCancelled else { return }
                if await state.tryClaimProbeSend() {
                    await backend.sendVideoFrame(jpegData)
                    await backend.sendText(promptText)
                }
            }
            defer { fallbackTask.cancel() }

            for await event in eventStream {
                if Task.isCancelled { break }
                await state.markEvent(elapsed: start.elapsedMilliseconds)
                switch event {
                case .connected:
                    await state.markConnected()
                    if await state.tryClaimProbeSend() {
                        await backend.sendVideoFrame(jpegData)
                        await backend.sendText(promptText)
                    }
                case let .toolCall(call):
                    await state.recordToolCall(elapsed: start.elapsedMilliseconds)
                    await backend.sendToolResponse(callID: call.id, name: call.name, responseJSON: #"{"ok":true}"#)
                    return
                case let .outputText(text):
                    await state.appendText(text)
                    if await state.snapshot().text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 5 {
                        return
                    }
                case let .disconnected(reason):
                    let snap = await state.snapshot()
                    if snap.toolCalls == 0 && snap.text.isEmpty {
                        await state.setError(reason.isEmpty ? "disconnected before response" : reason)
                    }
                    return
                case let .reconnecting(reason):
                    let lower = reason.lowercased()
                    if !lower.contains("goaway") && !lower.contains("rotating") {
                        await state.setError("server error: \(reason)")
                        return
                    }
                case .inputTranscript, .turnComplete, .toolCancelled, .audioChunk:
                    break
                }
            }
        }

        let timeoutTask = Task {
            try? await Task.sleep(for: .seconds(timeoutSeconds))
            guard !Task.isCancelled else { return }
            await state.markTimedOut()
            probeTask.cancel()
            await backend.disconnect()
        }

        await probeTask.value
        timeoutTask.cancel()
        await backend.disconnect()

        let snap = await state.snapshot()
        var effectiveError = snap.error
        if snap.timedOut && effectiveError == nil && snap.toolCalls == 0 && snap.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            effectiveError = "timed out after \(String(format: "%.1f", timeoutSeconds))s"
        }
        let passed = snap.connected && !snap.timedOut && effectiveError == nil && (snap.toolCalls >= 1 || !snap.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        var metrics: [String: Double] = [
            "events_received": Double(snap.events),
            "tool_calls_received": Double(snap.toolCalls),
        ]
        if let connectMs = snap.connectMs {
            metrics["connect_ms"] = connectMs
        }
        if let firstEventMs = snap.firstEventMs {
            metrics["first_event_ms"] = firstEventMs
        }
        if let toolCallMs = snap.toolCallMs {
            metrics["tool_call_ms"] = toolCallMs
        }
        let errNote = effectiveError.map { " error=\($0)" } ?? ""
        let textPreview = snap.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40)
        return EvalCaseResult(
            name: "live_duplex_socket",
            passed: passed,
            durationMs: start.elapsedMilliseconds,
            details: "backend=\(backend.backendName) connected=\(snap.connected) events=\(snap.events) tool_calls=\(snap.toolCalls) text=\"\(textPreview)\"\(errNote)",
            metrics: metrics
        )
    }

    private static func formatReport(_ report: EvalReport) -> String {
        var lines: [String] = []
        lines.append("Zeus Skydive Eval Harness v\(report.version) [\(report.live ? "LIVE" : "OFFLINE") / \(report.executionMode)] (\(report.provider) / \(report.model))")
        for item in report.cases {
            let status = item.passed ? "PASS" : "FAIL"
            let paddedName = item.name.padding(toLength: 26, withPad: " ", startingAt: 0)
            let msStr = String(format: "%6.1f", item.durationMs)
            lines.append("  [\(status)] \(paddedName) (\(msStr) ms) — \(item.details)")
        }
        lines.append("Result: \(report.passed ? "ALL PASSED" : "FAILED") (\(report.cases.filter(\.passed).count)/\(report.cases.count))")
        return lines.joined(separator: "\n")
    }
}

// MARK: - Deterministic Mock Drivers

private actor EvalStaticCapturer: ScreenCapturing {
    let frame: CapturedFrame
    init(frame: CapturedFrame) { self.frame = frame }
    func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame { frame }
    func invalidateCachedFrame() async {}
    func clearFrameBarrier() async {}
    func currentFrameEpoch() async -> UInt64 { frame.epoch }
    func waitForSettledFrame(afterEpoch: UInt64, maxWaitMs: Int, maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame { frame }
}

private actor EvalMutatingCapturer: ScreenCapturing {
    let frame: CapturedFrame
    let driver: DryRunInputDriver
    let delta: Double
    let tileFraction: Double

    init(frame: CapturedFrame, driver: DryRunInputDriver, delta: Double, tileFraction: Double) {
        self.frame = frame
        self.driver = driver
        self.delta = delta
        self.tileFraction = tileFraction
    }

    func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame { frame }
    func invalidateCachedFrame() async {}
    func clearFrameBarrier() async {}
    func currentFrameEpoch() async -> UInt64 { frame.epoch }
    func waitForSettledFrame(afterEpoch: UInt64, maxWaitMs: Int, maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame { frame }
    func latestNormalizedDifference(fromEpoch baselineEpoch: UInt64) async -> (delta: Double, changedTileFraction: Double)? {
        let ops = await driver.recordedOperations
        guard !ops.isEmpty, baselineEpoch == frame.epoch else { return nil }
        return (delta, tileFraction)
    }
}

private actor EvalFailIfCalledPlanner: VisionPlannerClient {
    private(set) var callCount = 0
    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .demo, model: "fail-if-called", latencyMs: 0, message: "OK")
    }
    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        callCount += 1
        throw AgentSessionError.blocked("0-VLM fast-path expected zero planner calls")
    }
}

private actor EvalScriptedPlanner: VisionPlannerClient {
    private(set) var callCount = 0
    private let turns: [[DesktopAction]]
    init(turns: [[DesktopAction]]) { self.turns = turns }

    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .demo, model: "scripted", latencyMs: 1, message: "OK")
    }
    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        PlannerResponse(toolCalls: [], assistantText: nil, modelUsed: "scripted", latencyMs: 1)
    }
    nonisolated func streamNextStep(request: PlannerRequest) -> AsyncThrowingStream<PlannerStreamEvent, Error> {
        AsyncThrowingStream { cont in
            Task {
                let idx = await self.nextIndex()
                let actions = idx < self.turns.count ? self.turns[idx] : []
                for action in actions {
                    cont.yield(.action(action))
                }
                cont.yield(.completed(modelUsed: "scripted", latencyMs: 1, ttftMs: 1, usage: nil, rawAssistantText: nil))
                cont.finish()
            }
        }
    }
    private func nextIndex() -> Int {
        defer { callCount += 1 }
        return callCount
    }
}

private actor EvalSteeringPlanner: VisionPlannerClient {
    private(set) var callCount = 0
    private var turn1Waiter: CheckedContinuation<Void, Never>?
    private var turn1Started = false
    private var turn2StartInstant: ContinuousClock.Instant?

    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .demo, model: "steer-mock", latencyMs: 1, message: "OK")
    }
    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        PlannerResponse(toolCalls: [], assistantText: nil, modelUsed: "steer-mock", latencyMs: 1)
    }
    func waitUntilTurn1Started() async {
        if turn1Started { return }
        await withCheckedContinuation { cont in
            turn1Waiter = cont
        }
    }
    func cancelDelayMsSince(_ instant: ContinuousClock.Instant) -> Double? {
        guard let turn2StartInstant else { return nil }
        let dur = instant.duration(to: turn2StartInstant)
        return Double(dur.components.seconds) * 1000.0 + Double(dur.components.attoseconds) / 1e15
    }
    nonisolated func streamNextStep(request: PlannerRequest) -> AsyncThrowingStream<PlannerStreamEvent, Error> {
        AsyncThrowingStream { cont in
            let task = Task(priority: .high) {
                let turn = await self.beginTurn()
                if turn == 0 {
                    do {
                        try await Task.sleep(for: .seconds(30))
                        cont.yield(.action(.done(summary: "Unsteered slow turn")))
                        cont.yield(.completed(modelUsed: "steer-mock", latencyMs: 30_000, ttftMs: 30_000, usage: nil, rawAssistantText: nil))
                        cont.finish()
                    } catch {
                        cont.finish(throwing: error)
                    }
                } else {
                    // `done` in the same answer as the click is asked for again, once the click can be seen.
                    if turn == 1 { cont.yield(.action(.click(target: .point(PointSpec(x: 80, y: 80, unit: .grid1000)), button: .left, clicks: 1))) }
                    cont.yield(.action(.done(summary: "Steered cleanly")))
                    cont.yield(.completed(modelUsed: "steer-mock", latencyMs: 1, ttftMs: 1, usage: nil, rawAssistantText: nil))
                    cont.finish()
                }
            }
            cont.onTermination = { _ in
                task.cancel()
            }
        }
    }
    private func beginTurn() -> Int {
        let idx = callCount
        callCount += 1
        if idx == 0 {
            turn1Started = true
            turn1Waiter?.resume()
            turn1Waiter = nil
        } else if turn2StartInstant == nil {
            turn2StartInstant = .now
        }
        return idx
    }
}

enum SpeechFixture {
    static func url(_ key: String) -> URL? {
        guard let path = ProcessInfo.processInfo.environment[key], !path.isEmpty,
              FileManager.default.isReadableFile(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }
}
