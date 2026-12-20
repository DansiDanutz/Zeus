import CoreGraphics
import Foundation
import ZeusCore
import ZeusDesktop
import ZeusVoice

public struct SpeedBenchmarkOptions: Sendable {
    public var live: Bool = false
    public var trials: Int = 10
    public var json: Bool = false
    public var provider: ProviderKind?
    public var model: String?
    public var coordinateGridOverride: Bool?
    public var useStreamCapture: Bool = true
    public var captureDimension: Int = 1280

    public init(
        live: Bool = false,
        trials: Int = 10,
        json: Bool = false,
        provider: ProviderKind? = nil,
        model: String? = nil,
        coordinateGridOverride: Bool? = nil,
        useStreamCapture: Bool = true,
        captureDimension: Int = 1280
    ) {
        self.live = live
        self.trials = max(1, min(50, trials))
        self.json = json
        self.provider = provider
        self.model = model
        self.coordinateGridOverride = coordinateGridOverride
        self.useStreamCapture = useStreamCapture
        self.captureDimension = captureDimension
    }

    public static func parse(_ args: [String]) -> SpeedBenchmarkOptions {
        var opts = SpeedBenchmarkOptions()
        opts.live = args.contains("--live")
        opts.json = args.contains("--json")
        if args.contains("--screenshot-capture") {
            opts.useStreamCapture = false
        }
        if args.contains("--grid") {
            opts.coordinateGridOverride = true
        } else if args.contains("--no-grid") {
            opts.coordinateGridOverride = false
        }
        if let rawTrials = flagValue("--trials", in: args), let n = Int(rawTrials) {
            opts.trials = max(1, min(50, n))
        }
        if let rawProv = flagValue("--provider", in: args), let prov = ProviderKind(rawValue: rawProv) {
            opts.provider = prov
        }
        if let rawModel = flagValue("--model", in: args), !rawModel.isEmpty {
            opts.model = rawModel
        }
        if let rawDim = flagValue("--max-dim", in: args), let dim = Int(rawDim), dim >= 640 {
            opts.captureDimension = min(3840, dim)
        }
        return opts
    }

    private static func flagValue(_ flag: String, in args: [String]) -> String? {
        if let idx = args.firstIndex(of: flag), idx + 1 < args.count {
            return args[idx + 1]
        }
        let prefix = "\(flag)="
        if let match = args.first(where: { $0.hasPrefix(prefix) }) {
            return String(match.dropFirst(prefix.count))
        }
        return nil
    }
}

public struct LocalMicrobenchResult: Codable, Sendable {
    public let coordNorm10kMs: Double
    public let actionParser2kMs: Double
    public let screenRecordingGranted: Bool
    public let skippedForCI: Bool
    public let coldCaptureMs: Double?
    public let coldCaptureWidth: Int?
    public let coldCaptureHeight: Int?
    public let coldCaptureJPEGBytes: Int?
    public let warmStreamCaptureMs: LatencyStats?
    public let warmStreamCachedMs: LatencyStats?
    public let lumaFingerprintExtractMs: Double?
    public let lumaDiff160x100Ms: Double?
    public let lazyJPEGEncodeMs: Double?
    public let visionOCRMs: Double?
    public let visionOCRP95Ms: Double?
    public let ocrTokenCount: Int?
    public let axSnapshotMs: Double?
    public let axSnapshotP95Ms: Double?
    public let axElementCount: Int?

    public init(
        coordNorm10kMs: Double,
        actionParser2kMs: Double,
        screenRecordingGranted: Bool,
        skippedForCI: Bool,
        coldCaptureMs: Double?,
        coldCaptureWidth: Int?,
        coldCaptureHeight: Int?,
        coldCaptureJPEGBytes: Int?,
        warmStreamCaptureMs: LatencyStats?,
        warmStreamCachedMs: LatencyStats? = nil,
        lumaFingerprintExtractMs: Double? = nil,
        lumaDiff160x100Ms: Double?,
        lazyJPEGEncodeMs: Double?,
        visionOCRMs: Double?,
        visionOCRP95Ms: Double? = nil,
        ocrTokenCount: Int?,
        axSnapshotMs: Double?,
        axSnapshotP95Ms: Double? = nil,
        axElementCount: Int?
    ) {
        self.coordNorm10kMs = coordNorm10kMs
        self.actionParser2kMs = actionParser2kMs
        self.screenRecordingGranted = screenRecordingGranted
        self.skippedForCI = skippedForCI
        self.coldCaptureMs = coldCaptureMs
        self.coldCaptureWidth = coldCaptureWidth
        self.coldCaptureHeight = coldCaptureHeight
        self.coldCaptureJPEGBytes = coldCaptureJPEGBytes
        self.warmStreamCaptureMs = warmStreamCaptureMs
        self.warmStreamCachedMs = warmStreamCachedMs
        self.lumaFingerprintExtractMs = lumaFingerprintExtractMs
        self.lumaDiff160x100Ms = lumaDiff160x100Ms
        self.lazyJPEGEncodeMs = lazyJPEGEncodeMs
        self.visionOCRMs = visionOCRMs
        self.visionOCRP95Ms = visionOCRP95Ms
        self.ocrTokenCount = ocrTokenCount
        self.axSnapshotMs = axSnapshotMs
        self.axSnapshotP95Ms = axSnapshotP95Ms
        self.axElementCount = axElementCount
    }
}

public struct FastPathBenchSummary: Codable, Sendable {
    public let trials: Int
    public let effectiveTrials: Int
    public let firstActionMs: LatencyStats
    public let totalStepMs: LatencyStats

    public init(
        trials: Int,
        effectiveTrials: Int? = nil,
        firstActionMs: LatencyStats,
        totalStepMs: LatencyStats
    ) {
        self.trials = trials
        self.effectiveTrials = effectiveTrials ?? trials
        self.firstActionMs = firstActionMs
        self.totalStepMs = totalStepMs
    }
}

public struct LiveWarmSummary: Codable, Sendable {
    public let trialsRequested: Int
    public let trialsCompleted: Int
    public let errors: [String]
    public let firstActionMs: LatencyStats
    public let ttftMs: LatencyStats
    public let captureMs: LatencyStats
    public let diffMs: LatencyStats
    public let encodeMs: LatencyStats
    public let requestBuildMs: LatencyStats
    public let safetyMs: LatencyStats
    public let dispatchMs: LatencyStats
    public let settledChangeMs: LatencyStats
    public let totalStepMs: LatencyStats
    public let meanPromptTokens: Double
    public let meanCachedTokens: Double
    public let meanOutputTokens: Double
    public let overallCacheHitPercent: Int
}

public struct MultiTurnStepMetric: Codable, Sendable {
    public let step: Int
    public let modelUsed: String
    public let ttftMs: Double?
    public let firstActionMs: Double?
    public let settledChangeMs: Double
    public let totalStepMs: Double
    public let promptTokens: Int
    public let cachedTokens: Int
    public let outputTokens: Int
    public let cacheHitPercent: Int
}

public struct SpeculativeBenchSummary: Codable, Sendable {
    public let casesTested: Int
    public let preFinalInputCalls: Int
    public let compatibleCases: Int
    public let compatibleReuseHits: Int
    public let reuseHitPercent: Int
    public let negatedCases: Int
    public let negatedDiscards: Int
    public let avgReuseFirstActionMs: Double
    public let liveParkedDispatchMs: Double?
    public let methodologyNote: String

    public init(
        casesTested: Int,
        preFinalInputCalls: Int,
        compatibleCases: Int,
        compatibleReuseHits: Int,
        reuseHitPercent: Int,
        negatedCases: Int,
        negatedDiscards: Int,
        avgReuseFirstActionMs: Double,
        liveParkedDispatchMs: Double?,
        methodologyNote: String = "synthetic_guard_probe_mock_planner"
    ) {
        self.casesTested = casesTested
        self.preFinalInputCalls = preFinalInputCalls
        self.compatibleCases = compatibleCases
        self.compatibleReuseHits = compatibleReuseHits
        self.reuseHitPercent = reuseHitPercent
        self.negatedCases = negatedCases
        self.negatedDiscards = negatedDiscards
        self.avgReuseFirstActionMs = avgReuseFirstActionMs
        self.liveParkedDispatchMs = liveParkedDispatchMs
        self.methodologyNote = methodologyNote
    }
}

public struct RealPTTBenchSummary: Codable, Sendable {
    public let serverAvailable: Bool
    public let modelName: String?
    public let trials: Int
    public let effectiveTrials: Int
    public let emptyOrErrorCount: Int
    public let transcriptMatchRate: Double
    public let whisperWarmMs: LatencyStats
    public let fastPathPTTMs: LatencyStats
    public let liveVLMPTTMs: LatencyStats?
    public let transcribedFastSample: String?
    public let transcribedLiveSample: String?
    public let parakeetE2EMs: LatencyStats?
    public let parakeetTranscriptMatchRate: Double?

    public init(
        serverAvailable: Bool,
        modelName: String?,
        trials: Int,
        effectiveTrials: Int? = nil,
        emptyOrErrorCount: Int = 0,
        transcriptMatchRate: Double = 0.0,
        whisperWarmMs: LatencyStats,
        fastPathPTTMs: LatencyStats,
        liveVLMPTTMs: LatencyStats?,
        transcribedFastSample: String?,
        transcribedLiveSample: String?,
        parakeetE2EMs: LatencyStats? = nil,
        parakeetTranscriptMatchRate: Double? = nil
    ) {
        self.serverAvailable = serverAvailable
        self.modelName = modelName
        self.trials = trials
        self.effectiveTrials = effectiveTrials ?? trials
        self.emptyOrErrorCount = emptyOrErrorCount
        self.transcriptMatchRate = transcriptMatchRate
        self.whisperWarmMs = whisperWarmMs
        self.fastPathPTTMs = fastPathPTTMs
        self.liveVLMPTTMs = liveVLMPTTMs
        self.transcribedFastSample = transcribedFastSample
        self.transcribedLiveSample = transcribedLiveSample
        self.parakeetE2EMs = parakeetE2EMs
        self.parakeetTranscriptMatchRate = parakeetTranscriptMatchRate
    }
}

public struct SpeedBenchmarkReport: Codable, Sendable {
    public let version: String
    public let timestampISO8601: String
    public let provider: String
    public let model: String
    public let coordinateGridEnabled: Bool
    public let useStreamingCommands: Bool
    public let captureMode: String
    public let captureMaxDimension: Int
    public let localMicrobench: LocalMicrobenchResult
    public let fastPath: FastPathBenchSummary
    public let speculativeVoice: SpeculativeBenchSummary
    public let realPTT: RealPTTBenchSummary?
    public let liveColdTurn: LatencyTrace?
    public let liveWarmSummary: LiveWarmSummary?
    public let multiTurnCacheProbe: [MultiTurnStepMetric]
    public let notes: [String]
}

public enum SpeedBenchmark {
    public static func run(args: [String]) async -> (exitCode: Int32, output: String) {
        let options = SpeedBenchmarkOptions.parse(args)
        var config = ConfigStore().load()
        if let provider = options.provider {
            config.provider = provider
            config.model = provider.defaultModel
        }
        if let model = options.model {
            config.model = model
        }
        if let grid = options.coordinateGridOverride {
            config.showVLMCoordinateGrid = grid
        }
        config.interactionMode = .act
        config.reviewMode = .safe
        config.selfLearningEnabled = false

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-bench-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var notes: [String] = []
        let localMicro = await runLocalMicrobench(
            useStreamCapture: options.useStreamCapture,
            maxDimension: options.captureDimension,
            blackoutBundleIDs: config.privacyBlackoutBundleIDs
        )
        var liveParkedDispatchMs: Double?
        var coldTrace: LatencyTrace?
        var warmSummary: LiveWarmSummary?
        var multiTurnMetrics: [MultiTurnStepMetric] = []
        var realPTTSummary: RealPTTBenchSummary?
        var exitCode: Int32 = 0

        let fastPath = await runFastPathTrials(
            config: config,
            trials: max(5, min(10, options.trials)),
            tempDir: tempDir
        )

        var pttCapturer: ScreenCapturing = SyntheticScreenCapture()
        var pttLiveClient: VisionPlannerClient?
        var activeStreamToStop: LiveScreenStream?

        if options.live {
            let credential = config.provider.requiresAPIKey
                ? KeychainStore().resolveCredential(for: config.provider)
                : nil
            if config.provider.requiresAPIKey, credential?.isPresent != true {
                exitCode = 1
                notes.append("Missing API key for \(config.provider.displayName) in Keychain or environment.")
            } else if localMicro.skippedForCI {
                notes.append("Headless CI environment detected; skipping live desktop capture benchmark.")
            } else if !localMicro.screenRecordingGranted {
                exitCode = 1
                notes.append("Screen Recording permission not granted; cannot run live desktop capture benchmark.")
            } else {
                let capturer: ScreenCapturing
                let stream: LiveScreenStream?
                if options.useStreamCapture {
                    let s = LiveScreenStream(ringCapacity: 16)
                    do {
                        try await s.start(
                            maxDimension: options.captureDimension,
                            blackoutBundleIDs: config.privacyBlackoutBundleIDs
                        )
                        try? await Task.sleep(for: .milliseconds(250))
                        capturer = s
                        stream = s
                    } catch {
                        notes.append("LiveScreenStream start failed (\(error.localizedDescription)); using ScreenCaptureKitDriver.")
                        capturer = ScreenCaptureKitDriver()
                        stream = nil
                    }
                } else {
                    capturer = ScreenCaptureKitDriver()
                    stream = nil
                }
                pttCapturer = capturer
                activeStreamToStop = stream

                let coldClient = ProviderFactory.makeClient(config: config)
                var singleConfig = config
                singleConfig.maxSteps = 1

                let coldSession = AgentSession(
                    goal: "Click the Apple menu icon near the top-left of the menu bar.",
                    config: singleConfig,
                    planner: coldClient,
                    capturer: capturer,
                    inputDriver: DryRunInputDriver(),
                    auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit-cold.jsonl")),
                    sessionsDirectory: tempDir,
                    learningStore: nil
                )
                let coldResult = await coldSession.run()
                if case let .failure(err) = coldResult {
                    notes.append("Cold trial failed: \(err.localizedDescription)")
                }
                coldTrace = await coldSession.lastTranscript?.latencyTraces.first

                // Prewarm persistent HTTP/2 transport before warm trials (cold trial stayed genuinely cold).
                await WarmHTTPTransport.prewarm(baseURL: config.resolvedBaseURL())
                let warmClient = ProviderFactory.makeClient(config: config)
                pttLiveClient = warmClient
                var warmTraces: [LatencyTrace] = []
                var warmErrors: [String] = []
                for idx in 1...options.trials {
                    let session = AgentSession(
                        goal: "Click near the center of the top menu bar.",
                        config: singleConfig,
                        planner: warmClient,
                        capturer: capturer,
                        inputDriver: DryRunInputDriver(),
                        auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit-warm-\(idx).jsonl")),
                        sessionsDirectory: tempDir,
                        learningStore: nil
                    )
                    let outcome = await session.run()
                    if case let .failure(err) = outcome {
                        warmErrors.append("trial \(idx): \(err.localizedDescription)")
                    }
                    if let trace = await session.lastTranscript?.latencyTraces.first {
                        warmTraces.append(trace)
                    }
                }
                warmSummary = summarizeWarmTrials(
                    requested: options.trials,
                    traces: warmTraces,
                    errors: warmErrors
                )
                if warmTraces.isEmpty {
                    exitCode = 1
                }

                // Multi-turn 4-step cache-hit probe inside one AgentSession.
                var multiConfig = config
                multiConfig.maxSteps = 4
                let multiGoal = "Execute ONLY ONE move action per turn (never batch multiple moves or done in one reply) until step 4: step 1 move to (220, 220), step 2 move to (420, 220), step 3 move to (420, 420), step 4 call done."
                let multiSession = AgentSession(
                    goal: multiGoal,
                    config: multiConfig,
                    planner: warmClient,
                    capturer: capturer,
                    inputDriver: DryRunInputDriver(),
                    auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit-multi.jsonl")),
                    sessionsDirectory: tempDir,
                    learningStore: nil
                )
                let multiOutcome = await multiSession.run()
                if case let .failure(err) = multiOutcome {
                    notes.append("Multi-turn probe failed: \(err.localizedDescription)")
                }
                if let traces = await multiSession.lastTranscript?.latencyTraces {
                    multiTurnMetrics = traces.map {
                        MultiTurnStepMetric(
                            step: $0.step,
                            modelUsed: $0.modelUsed,
                            ttftMs: $0.ttftMs,
                            firstActionMs: $0.firstActionMs,
                            settledChangeMs: $0.settledChangeMs,
                            totalStepMs: $0.totalStepMs,
                            promptTokens: $0.promptTokens,
                            cachedTokens: $0.cachedTokens,
                            outputTokens: $0.outputTokens,
                            cacheHitPercent: $0.cacheHitPercent
                        )
                    }
                }

                // Live speculative partial pre-fetch -> compatible final dispatch timing check.
                var specConfig = config
                specConfig.maxSteps = 1
                if let parked = await AgentSession.prepareSpeculativePlan(
                    partialTranscript: "click near the center",
                    config: specConfig,
                    planner: warmClient,
                    capturer: capturer
                ) {
                    let finalStart = ContinuousClock.now
                    let dispatchSession = AgentSession(
                        goal: "click near the center please",
                        config: specConfig,
                        planner: warmClient,
                        capturer: capturer,
                        inputDriver: DryRunInputDriver(),
                        auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit-spec-live.jsonl")),
                        sessionsDirectory: tempDir,
                        learningStore: nil,
                        prefetchedPlan: parked
                    )
                    _ = await dispatchSession.run()
                    liveParkedDispatchMs = finalStart.elapsedMilliseconds
                }
            }
        }

        realPTTSummary = await runRealPTTBenchmark(
            config: config,
            trials: options.trials,
            capturer: pttCapturer,
            liveClient: pttLiveClient,
            tempDir: tempDir
        )
        if let activeStreamToStop {
            await activeStreamToStop.stop()
        }

        let speculativeSummary = await runSpeculativeVoiceProbe(
            config: config,
            liveParkedDispatchMs: liveParkedDispatchMs,
            tempDir: tempDir
        )

        let report = SpeedBenchmarkReport(
            version: zeusVersion,
            timestampISO8601: SessionTranscript.iso8601String(from: Date()),
            provider: config.provider.rawValue,
            model: config.model,
            coordinateGridEnabled: config.showVLMCoordinateGrid,
            useStreamingCommands: config.useStreamingCommands,
            captureMode: options.useStreamCapture ? "LiveScreenStream" : "ScreenCaptureKitDriver",
            captureMaxDimension: options.captureDimension,
            localMicrobench: localMicro,
            fastPath: fastPath,
            speculativeVoice: speculativeSummary,
            realPTT: realPTTSummary,
            liveColdTurn: coldTrace,
            liveWarmSummary: warmSummary,
            multiTurnCacheProbe: multiTurnMetrics,
            notes: notes
        )

        let text: String
        if options.json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(report), let str = String(data: data, encoding: .utf8) {
                text = str
            } else {
                text = "{\"error\":\"json encode failed\"}"
            }
        } else {
            text = formatHumanReport(report)
        }
        return (exitCode, text)
    }

    // MARK: - Testable Helpers

    /// Returns a deterministic perturbed copy of a 160x100 luma fingerprint so diff micro-benchmarks
    /// exercise real non-zero vDSP deltas rather than comparing an array against itself.
    public static func makePerturbedFingerprint(_ fp: [UInt8]) -> [UInt8] {
        guard !fp.isEmpty else { return [] }
        var out = fp
        for i in stride(from: 0, to: out.count, by: 3) {
            let v = Int(out[i])
            out[i] = UInt8(v >= 128 ? v - 42 : v + 42)
        }
        return out
    }

    // MARK: - Benchmark Stages

    private static func runLocalMicrobench(
        useStreamCapture: Bool,
        maxDimension: Int,
        blackoutBundleIDs: [String]
    ) async -> LocalMicrobenchResult {
        let geom = DisplayGeometry(
            logicalWidth: 2560,
            logicalHeight: 1440,
            pixelWidth: 5120,
            pixelHeight: 2880,
            backingScaleFactor: 2.0,
            imageWidth: maxDimension,
            imageHeight: Int((Double(maxDimension) * 9.0 / 16.0).rounded())
        )

        let normStart = ContinuousClock.now
        for i in 0..<10_000 {
            let pt = PointSpec(x: Double(i % 1000), y: Double((i * 7) % 1000), unit: .auto)
            _ = try? CoordinateNormalizer.resolve(point: pt, geometry: geom)
        }
        let normMs = normStart.elapsedMilliseconds

        let parseStart = ContinuousClock.now
        let flatCall = ToolCallPayload(name: "click", argumentsJSON: #"{"target":{"x":512,"y":384}}"#)
        for _ in 0..<2_000 {
            _ = try? ActionParser.parse(toolCalls: [flatCall], assistantText: nil)
        }
        let parseMs = parseStart.elapsedMilliseconds

        let perms = PermissionInspector.currentStatus()
        let hasScreenRecording = (perms.screenRecording == .granted)
        let isCI = ProcessInfo.processInfo.environment["CI"]?.isEmpty == false
        guard hasScreenRecording, !isCI else {
            return LocalMicrobenchResult(
                coordNorm10kMs: normMs,
                actionParser2kMs: parseMs,
                screenRecordingGranted: hasScreenRecording,
                skippedForCI: isCI,
                coldCaptureMs: nil,
                coldCaptureWidth: nil,
                coldCaptureHeight: nil,
                coldCaptureJPEGBytes: nil,
                warmStreamCaptureMs: nil,
                warmStreamCachedMs: nil,
                lumaFingerprintExtractMs: nil,
                lumaDiff160x100Ms: nil,
                lazyJPEGEncodeMs: nil,
                visionOCRMs: nil,
                visionOCRP95Ms: nil,
                ocrTokenCount: nil,
                axSnapshotMs: nil,
                axSnapshotP95Ms: nil,
                axElementCount: nil
            )
        }

        var coldCaptureMs: Double?
        var coldW: Int?
        var coldH: Int?
        var coldBytes: Int?
        var lumaExtractMs: Double?
        var lumaDiffMs: Double?
        var lazyEncodeMs: Double?
        var ocrMs: Double?
        var ocrP95Ms: Double?
        var ocrCount: Int?
        var axMs: Double?
        var axP95Ms: Double?
        var axCount: Int?

        let coldStart = ContinuousClock.now
        if let frame = try? await ScreenCaptureKitDriver().capture(
            maxDimension: maxDimension,
            blackoutBundleIDs: blackoutBundleIDs
        ) {
            coldCaptureMs = coldStart.elapsedMilliseconds
            coldW = frame.geometry.imageWidth
            coldH = frame.geometry.imageHeight
            coldBytes = frame.imageData.count
            if let img = frame.cgImage {
                let extractT0 = ContinuousClock.now
                var fpA = FrameLumaFingerprint.compute(from: img)
                for _ in 1..<10 {
                    fpA = FrameLumaFingerprint.compute(from: img)
                }
                lumaExtractMs = extractT0.elapsedMilliseconds / 10.0

                let fpB = makePerturbedFingerprint(fpA)
                let diffT0 = ContinuousClock.now
                var diffAccum = 0.0
                for _ in 0..<100 {
                    diffAccum += FrameLumaFingerprint.normalizedMeanAbsoluteDifference(fpA, fpB)
                }
                _ = diffAccum
                lumaDiffMs = diffT0.elapsedMilliseconds / 100.0

                let encT0 = ContinuousClock.now
                for _ in 0..<10 {
                    _ = try? ScreenCaptureUtilities.encodeJPEG(img, compressionQuality: 0.72)
                }
                lazyEncodeMs = encT0.elapsedMilliseconds / 10.0

                var ocrSamples: [Double] = []
                for _ in 0..<5 {
                    let ocrStart = ContinuousClock.now
                    let items = (try? await VisionOCREngine.recognizeText(in: img, geometry: frame.geometry)) ?? []
                    ocrSamples.append(ocrStart.elapsedMilliseconds)
                    ocrCount = items.count
                }
                let ocrStats = LatencyStats.summarize(ocrSamples)
                ocrMs = ocrStats.p50
                ocrP95Ms = ocrStats.p95
            }
            var axSamples: [Double] = []
            for _ in 0..<5 {
                let axStart = ContinuousClock.now
                let axSnap = AccessibilityInspector.captureSnapshot(geometry: frame.geometry)
                axSamples.append(axStart.elapsedMilliseconds)
                axCount = axSnap.elements.count
            }
            let axStats = LatencyStats.summarize(axSamples)
            axMs = axStats.p50
            axP95Ms = axStats.p95
        }

        var warmStreamStats: LatencyStats?
        var warmStreamCachedStats: LatencyStats?
        if useStreamCapture, coldCaptureMs != nil {
            let stream = LiveScreenStream(ringCapacity: 16)
            if (try? await stream.start(maxDimension: maxDimension, blackoutBundleIDs: blackoutBundleIDs)) != nil {
                try? await Task.sleep(for: .milliseconds(250))

                var cachedSamples: [Double] = []
                for _ in 0..<5 {
                    let t0 = ContinuousClock.now
                    if (try? await stream.capture(maxDimension: maxDimension, blackoutBundleIDs: blackoutBundleIDs)) != nil {
                        cachedSamples.append(t0.elapsedMilliseconds)
                    }
                }
                warmStreamCachedStats = cachedSamples.isEmpty ? nil : LatencyStats.summarize(cachedSamples)

                var samples: [Double] = []
                for _ in 0..<5 {
                    await stream.invalidateCachedFrame()
                    let t0 = ContinuousClock.now
                    if (try? await stream.capture(maxDimension: maxDimension, blackoutBundleIDs: blackoutBundleIDs)) != nil {
                        samples.append(t0.elapsedMilliseconds)
                    }
                }
                warmStreamStats = samples.isEmpty ? nil : LatencyStats.summarize(samples)
                await stream.stop()
            }
        }

        return LocalMicrobenchResult(
            coordNorm10kMs: normMs,
            actionParser2kMs: parseMs,
            screenRecordingGranted: true,
            skippedForCI: false,
            coldCaptureMs: coldCaptureMs,
            coldCaptureWidth: coldW,
            coldCaptureHeight: coldH,
            coldCaptureJPEGBytes: coldBytes,
            warmStreamCaptureMs: warmStreamStats,
            warmStreamCachedMs: warmStreamCachedStats,
            lumaFingerprintExtractMs: lumaExtractMs,
            lumaDiff160x100Ms: lumaDiffMs,
            lazyJPEGEncodeMs: lazyEncodeMs,
            visionOCRMs: ocrMs,
            visionOCRP95Ms: ocrP95Ms,
            ocrTokenCount: ocrCount,
            axSnapshotMs: axMs,
            axSnapshotP95Ms: axP95Ms,
            axElementCount: axCount
        )
    }

    private static func runFastPathTrials(
        config: ZeusConfig,
        trials: Int,
        tempDir: URL
    ) async -> FastPathBenchSummary {
        var fastConfig = config
        fastConfig.interactionMode = .act
        fastConfig.reviewMode = .safe
        fastConfig.fastCommandRoutingEnabled = true
        fastConfig.selfLearningEnabled = false
        fastConfig.decision2Enabled = false // Synthetic probes should never request provider credentials.
        fastConfig.maxSteps = 1

        var firstActionSamples: [Double] = []
        var totalStepSamples: [Double] = []
        let dummyPlanner = DemoScriptedClient()
        let dummyCapture = SyntheticScreenCapture()

        for i in 1...trials {
            let session = AgentSession(
                goal: "scroll down",
                config: fastConfig,
                planner: dummyPlanner,
                capturer: dummyCapture,
                inputDriver: DryRunInputDriver(),
                auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit-fast-\(i).jsonl")),
                sessionsDirectory: tempDir,
                learningStore: nil
            )
            _ = await session.run()
            if let trace = await session.lastTranscript?.latencyTraces.first {
                if let first = trace.firstActionMs {
                    firstActionSamples.append(first)
                }
                totalStepSamples.append(trace.totalStepMs)
            }
        }

        return FastPathBenchSummary(
            trials: trials,
            effectiveTrials: firstActionSamples.count,
            firstActionMs: LatencyStats.summarize(firstActionSamples),
            totalStepMs: LatencyStats.summarize(totalStepSamples)
        )
    }

    static func transcriptMatchesExpectedFastCommand(
        _ transcript: String,
        expectedPhrase: String
    ) -> Bool {
        let normalized = transcript
            .lowercased()
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        if normalized.contains(expectedPhrase.lowercased()) {
            return true
        }
        if expectedPhrase.lowercased() == "scroll down",
           case let .scroll(_, _, deltaY) = FastCommandRouter.match(goal: transcript, interactionMode: .act),
           deltaY < 0 {
            return true
        }
        return false
    }

    private static func benchmarkParakeetE2E(
        wavURL: URL,
        trialCount: Int
    ) async -> (stats: LatencyStats?, matchRate: Double?) {
        guard ParakeetTranscriber.isInstalled() else {
            return (nil, nil)
        }
        await ParakeetTranscriber.shared.prewakeGPU()
        let readyDeadline = ContinuousClock.now.advanced(by: .seconds(15))
        var warmed = false
        while ContinuousClock.now < readyDeadline {
            if let probe = await ParakeetTranscriber.shared.transcribe(audioFileURL: wavURL),
               !probe.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                warmed = true
                break
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        guard warmed else {
            await ParakeetTranscriber.shared.shutdown()
            return (nil, 0.0)
        }

        var samples: [Double] = []
        var matched = 0
        for _ in 1...trialCount {
            let t0 = ContinuousClock.now
            let raw = await ParakeetTranscriber.shared.transcribe(audioFileURL: wavURL)
            let elapsed = t0.elapsedMilliseconds
            let cleaned = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !cleaned.isEmpty {
                samples.append(elapsed)
                if transcriptMatchesExpectedFastCommand(cleaned, expectedPhrase: "scroll down") {
                    matched += 1
                }
            }
        }
        await ParakeetTranscriber.shared.shutdown()
        return (
            samples.isEmpty ? nil : LatencyStats.summarize(samples),
            Double(matched) / Double(max(1, trialCount))
        )
    }

    private static func runRealPTTBenchmark(
        config: ZeusConfig,
        trials: Int,
        capturer: ScreenCapturing,
        liveClient: VisionPlannerClient?,
        tempDir: URL
    ) async -> RealPTTBenchSummary {
        let serverAvailable = VoiceTranscriber.locateWhisperServer() != nil
        let cliAvailable = VoiceTranscriber.locateWhisperCLI() != nil
        let modelName = VoiceTranscriber.locateWhisperModels().first
            .map { URL(fileURLWithPath: $0).lastPathComponent }
        let trialCount = max(5, min(10, trials))
        let hasWhisper = (modelName != nil) && (serverAvailable || cliAvailable)
        let hasParakeet = ParakeetTranscriber.isInstalled()

        guard (hasWhisper || hasParakeet),
              let fastWav = await synthesize16kHzWAV(phrase: "scroll down", stem: "ptt-fast", in: tempDir) else {
            return RealPTTBenchSummary(
                serverAvailable: serverAvailable,
                modelName: modelName,
                trials: 0,
                effectiveTrials: trialCount,
                emptyOrErrorCount: 0,
                transcriptMatchRate: 0.0,
                whisperWarmMs: LatencyStats.summarize([]),
                fastPathPTTMs: LatencyStats.summarize([]),
                liveVLMPTTMs: nil,
                transcribedFastSample: nil,
                transcribedLiveSample: nil,
                parakeetE2EMs: nil,
                parakeetTranscriptMatchRate: nil
            )
        }

        let parakeetResult = await benchmarkParakeetE2E(wavURL: fastWav, trialCount: trialCount)

        guard hasWhisper else {
            return RealPTTBenchSummary(
                serverAvailable: serverAvailable,
                modelName: modelName,
                trials: 0,
                effectiveTrials: trialCount,
                emptyOrErrorCount: 0,
                transcriptMatchRate: 0.0,
                whisperWarmMs: LatencyStats.summarize([]),
                fastPathPTTMs: LatencyStats.summarize([]),
                liveVLMPTTMs: nil,
                transcribedFastSample: nil,
                transcribedLiveSample: nil,
                parakeetE2EMs: parakeetResult.stats,
                parakeetTranscriptMatchRate: parakeetResult.matchRate
            )
        }

        let liveWav = liveClient != nil
            ? await synthesize16kHzWAV(phrase: "click near the center of the top menu bar", stem: "ptt-live", in: tempDir)
            : nil

        await VoiceTranscriber.warmupServer()
        let result = await runWarmPTTTrials(
            config: config,
            trialCount: trialCount,
            fastWav: fastWav,
            liveWav: liveWav,
            capturer: capturer,
            liveClient: liveClient,
            serverAvailable: serverAvailable,
            modelName: modelName,
            parakeetE2EMs: parakeetResult.stats,
            parakeetTranscriptMatchRate: parakeetResult.matchRate,
            tempDir: tempDir
        )
        await VoiceTranscriber.shutdownServer()
        return result
    }

    private static func runWarmPTTTrials(
        config: ZeusConfig,
        trialCount: Int,
        fastWav: URL,
        liveWav: URL?,
        capturer: ScreenCapturing,
        liveClient: VisionPlannerClient?,
        serverAvailable: Bool,
        modelName: String?,
        parakeetE2EMs: LatencyStats?,
        parakeetTranscriptMatchRate: Double?,
        tempDir: URL
    ) async -> RealPTTBenchSummary {
        var singleConfig = config
        singleConfig.interactionMode = .act
        singleConfig.reviewMode = .safe
        singleConfig.fastCommandRoutingEnabled = true
        singleConfig.selfLearningEnabled = false
        if liveClient == nil { singleConfig.decision2Enabled = false }
        singleConfig.maxSteps = 1

        let dummyPlanner = DemoScriptedClient()
        var whisperSamples: [Double] = []
        var fastSamples: [Double] = []
        var fastSampleText: String?
        var emptyOrErrorCount = 0
        var matchedFastCount = 0

        for i in 1...trialCount {
            let t0 = ContinuousClock.now
            async let sttTask: (String?, Double) = {
                let sttStart = ContinuousClock.now
                let txt = try? await VoiceTranscriber.transcribe(audioFileURL: fastWav)
                return (txt, sttStart.elapsedMilliseconds)
            }()
            async let capTask: CapturedFrame? = {
                try? await capturer.capture(maxDimension: 960, blackoutBundleIDs: singleConfig.privacyBlackoutBundleIDs)
            }()
            let (stt, prefetched) = await (sttTask, capTask)
            let preMs = t0.elapsedMilliseconds
            whisperSamples.append(stt.1)

            let recognized = stt.0?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !recognized.isEmpty else {
                emptyOrErrorCount += 1
                continue
            }
            if fastSampleText == nil {
                fastSampleText = recognized
            }
            if transcriptMatchesExpectedFastCommand(recognized, expectedPhrase: "scroll down") {
                matchedFastCount += 1
            }

            let session = AgentSession(
                goal: recognized,
                config: singleConfig,
                planner: dummyPlanner,
                capturer: capturer,
                inputDriver: DryRunInputDriver(),
                auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit-ptt-fast-\(i).jsonl")),
                sessionsDirectory: tempDir,
                learningStore: nil,
                prefetchedFrame: prefetched
            )
            _ = await session.run()
            if let trace = await session.lastTranscript?.latencyTraces.first,
               let sessionFirst = trace.firstActionMs {
                fastSamples.append(preMs + sessionFirst)
            } else {
                emptyOrErrorCount += 1
            }
        }

        var liveSamples: [Double] = []
        var liveSampleText: String?
        if let liveClient, let liveWav {
            for i in 1...trialCount {
                let t0 = ContinuousClock.now
                async let sttTask: (String?, Double) = {
                    let sttStart = ContinuousClock.now
                    let txt = try? await VoiceTranscriber.transcribe(audioFileURL: liveWav)
                    return (txt, sttStart.elapsedMilliseconds)
                }()
                async let capTask: CapturedFrame? = {
                    try? await capturer.capture(maxDimension: 960, blackoutBundleIDs: singleConfig.privacyBlackoutBundleIDs)
                }()
                let (stt, prefetched) = await (sttTask, capTask)
                let preMs = t0.elapsedMilliseconds
                whisperSamples.append(stt.1)

                let recognized = stt.0?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !recognized.isEmpty else {
                    emptyOrErrorCount += 1
                    continue
                }
                if liveSampleText == nil {
                    liveSampleText = recognized
                }
                let session = AgentSession(
                    goal: recognized,
                    config: singleConfig,
                    planner: liveClient,
                    capturer: capturer,
                    inputDriver: DryRunInputDriver(),
                    auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit-ptt-live-\(i).jsonl")),
                    sessionsDirectory: tempDir,
                    learningStore: nil,
                    prefetchedFrame: prefetched
                )
                _ = await session.run()
                if let trace = await session.lastTranscript?.latencyTraces.first,
                   let firstMs = trace.firstActionMs {
                    liveSamples.append(preMs + firstMs)
                }
            }
        }

        let matchRate = Double(matchedFastCount) / Double(max(1, trialCount))
        return RealPTTBenchSummary(
            serverAvailable: serverAvailable,
            modelName: modelName,
            trials: trialCount,
            effectiveTrials: fastSamples.count,
            emptyOrErrorCount: emptyOrErrorCount,
            transcriptMatchRate: matchRate,
            whisperWarmMs: LatencyStats.summarize(whisperSamples),
            fastPathPTTMs: LatencyStats.summarize(fastSamples),
            liveVLMPTTMs: liveSamples.isEmpty ? nil : LatencyStats.summarize(liveSamples),
            transcribedFastSample: fastSampleText,
            transcribedLiveSample: liveSampleText,
            parakeetE2EMs: parakeetE2EMs,
            parakeetTranscriptMatchRate: parakeetTranscriptMatchRate
        )
    }

    private static func synthesize16kHzWAV(phrase: String, stem: String, in dir: URL) async -> URL? {
        await Task.detached { () -> URL? in
            let aiffURL = dir.appendingPathComponent("\(stem).aiff")
            let wavURL = dir.appendingPathComponent("\(stem).wav")

            let sayProc = Process()
            sayProc.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            sayProc.arguments = ["-o", aiffURL.path, phrase]
            sayProc.standardOutput = FileHandle.nullDevice
            sayProc.standardError = FileHandle.nullDevice
            do {
                try sayProc.run()
                sayProc.waitUntilExit()
            } catch {
                return nil
            }
            guard sayProc.terminationStatus == 0 else { return nil }

            let convProc = Process()
            convProc.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
            convProc.arguments = ["-f", "WAVE", "-d", "LEI16@16000", "-c", "1", aiffURL.path, wavURL.path]
            convProc.standardOutput = FileHandle.nullDevice
            convProc.standardError = FileHandle.nullDevice
            do {
                try convProc.run()
                convProc.waitUntilExit()
            } catch {
                return nil
            }
            guard convProc.terminationStatus == 0,
                  FileManager.default.fileExists(atPath: wavURL.path) else {
                return nil
            }
            return wavURL
        }.value
    }

    private static func runSpeculativeVoiceProbe(
        config: ZeusConfig,
        liveParkedDispatchMs: Double?,
        tempDir: URL
    ) async -> SpeculativeBenchSummary {
        final actor CountingMockPlanner: VisionPlannerClient {
            private(set) var calls = 0
            func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
                calls += 1
                return PlannerResponse(
                    toolCalls: [ToolCallPayload(name: "click", argumentsJSON: #"{"target":{"point":{"x":500,"y":300}}}"#)],
                    assistantText: "click 500 300\n",
                    modelUsed: "deepseek-flash",
                    latencyMs: 2
                )
            }
            nonisolated func streamNextStep(request: PlannerRequest) -> AsyncThrowingStream<PlannerStreamEvent, Error> {
                AsyncThrowingStream { cont in
                    Task {
                        await self.increment()
                        cont.yield(.action(.click(target: .point(PointSpec(x: 500, y: 300)), button: .left, clicks: 1)))
                        cont.yield(.completed(modelUsed: "deepseek-flash", latencyMs: 2, ttftMs: 1, usage: nil, rawAssistantText: "click 500 300\n"))
                        cont.finish()
                    }
                }
            }
            private func increment() { calls += 1 }
            func resetCalls() { calls = 0 }
            func ping() async throws -> PingResult { PingResult(ok: true, provider: .deepseek, model: "deepseek-flash", latencyMs: 1, message: "OK") }
        }

        let cases: [(partial: String, final: String, expectCompatible: Bool)] = [
            ("click on the inbox tab", "click on the inbox tab please", true),
            ("point out the chart peak", "point out the chart peak", true),
            ("click the reply button now", "click the reply button now thanks", true),
            ("highlight the search field above", "highlight the search field above", true),
            ("scroll down in the document", "scroll down in the document", true),
            ("move cursor to top menu", "move cursor to top menu bar", true),
            ("highlight the send icon below", "highlight the send icon below", true),
            ("click the delete button now", "click the delete button now actually cancel", false),
            ("open the settings panel please", "open the settings panel please no wait don't", false),
            ("click on the archive folder", "click on the archive folder never mind stop", false),
        ]

        var specCfg = config
        specCfg.provider = .deepseek
        specCfg.model = "deepseek-flash"
        specCfg.interactionMode = .act
        specCfg.reviewMode = .safe
        specCfg.selfLearningEnabled = false
        specCfg.decision2Enabled = false
        specCfg.maxSteps = 1

        let planner = CountingMockPlanner()
        let capturer = SyntheticScreenCapture()
        var compatibleCount = 0
        var reuseHits = 0
        var negatedCount = 0
        var negatedDiscards = 0
        var reuseFirstActionSamples: [Double] = []
        // `AgentSession.prepareSpeculativePlan` accepts no `DesktopInputDriver` parameter, so
        // pre-final input dispatch is structurally impossible (0 dispatches by construction).
        let preFinalInputCount = 0

        for (idx, item) in cases.enumerated() {
            var detector = StablePartialClauseDetector()
            _ = detector.ingest(partial: item.partial)
            let clause = detector.ingest(partial: item.partial) ?? item.partial
            guard let preplan = await AgentSession.prepareSpeculativePlan(
                partialTranscript: clause,
                config: specCfg,
                planner: planner,
                capturer: capturer
            ) else { continue }
            await planner.resetCalls()

            let sessionDriver = DryRunInputDriver()
            let session = AgentSession(
                goal: item.final,
                config: specCfg,
                planner: planner,
                capturer: capturer,
                inputDriver: sessionDriver,
                auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit-spec-\(idx).jsonl")),
                sessionsDirectory: tempDir,
                learningStore: nil,
                prefetchedPlan: preplan
            )
            _ = await session.run(autoDenyConfirmations: true)
            let sessionCalls = await planner.calls
            if item.expectCompatible {
                compatibleCount += 1
                if sessionCalls == 0 {
                    reuseHits += 1
                }
                if let firstMs = await session.lastTranscript?.latencyTraces.first?.firstActionMs {
                    reuseFirstActionSamples.append(firstMs)
                }
            } else {
                negatedCount += 1
                if sessionCalls > 0 {
                    negatedDiscards += 1
                }
            }
        }

        let reusePct = compatibleCount > 0 ? Int(((Double(reuseHits) / Double(compatibleCount)) * 100.0).rounded()) : 0
        let avgReuseMs = LatencyStats.summarize(reuseFirstActionSamples).mean
        return SpeculativeBenchSummary(
            casesTested: cases.count,
            preFinalInputCalls: preFinalInputCount,
            compatibleCases: compatibleCount,
            compatibleReuseHits: reuseHits,
            reuseHitPercent: reusePct,
            negatedCases: negatedCount,
            negatedDiscards: negatedDiscards,
            avgReuseFirstActionMs: avgReuseMs,
            liveParkedDispatchMs: liveParkedDispatchMs,
            methodologyNote: "synthetic_guard_probe_mock_planner"
        )
    }

    private static func summarizeWarmTrials(
        requested: Int,
        traces: [LatencyTrace],
        errors: [String]
    ) -> LiveWarmSummary {
        let count = traces.count
        let promptTotal = traces.reduce(0) { $0 + $1.promptTokens }
        let cachedTotal = traces.reduce(0) { $0 + $1.cachedTokens }
        let outputTotal = traces.reduce(0) { $0 + $1.outputTokens }
        let cachePct = promptTotal > 0
            ? min(100, Int(((Double(cachedTotal) / Double(promptTotal)) * 100.0).rounded()))
            : 0
        let denom = max(1.0, Double(count))

        return LiveWarmSummary(
            trialsRequested: requested,
            trialsCompleted: count,
            errors: errors,
            firstActionMs: LatencyStats.summarize(traces.compactMap(\.firstActionMs)),
            ttftMs: LatencyStats.summarize(traces.compactMap(\.ttftMs)),
            captureMs: LatencyStats.summarize(traces.map(\.captureMs)),
            diffMs: LatencyStats.summarize(traces.map(\.diffMs)),
            encodeMs: LatencyStats.summarize(traces.map(\.encodeMs)),
            requestBuildMs: LatencyStats.summarize(traces.map(\.requestBuildMs)),
            safetyMs: LatencyStats.summarize(traces.map(\.safetyMs)),
            dispatchMs: LatencyStats.summarize(traces.map(\.dispatchMs)),
            settledChangeMs: LatencyStats.summarize(traces.map(\.settledChangeMs)),
            totalStepMs: LatencyStats.summarize(traces.map(\.totalStepMs)),
            meanPromptTokens: Double(promptTotal) / denom,
            meanCachedTokens: Double(cachedTotal) / denom,
            meanOutputTokens: Double(outputTotal) / denom,
            overallCacheHitPercent: cachePct
        )
    }

    // MARK: - Formatting

    private static func formatHumanReport(_ report: SpeedBenchmarkReport) -> String {
        var lines: [String] = []
        lines.append("Zeus Speed Benchmark (v\(report.version)) — \(report.provider)/\(report.model)")
        lines.append("  config: grid=\(report.coordinateGridEnabled), streamCmds=\(report.useStreamingCommands), capture=\(report.captureMode) (\(report.captureMaxDimension)px)")
        lines.append("")
        lines.append("Local Micro-Benchmarks:")
        lines.append(String(format: "  CoordinateNormalizer (10,000 resolves): %.2f ms (%.4f ms/resolve)",
                            report.localMicrobench.coordNorm10kMs, report.localMicrobench.coordNorm10kMs / 10_000.0))
        lines.append(String(format: "  ActionParser flat-point (2,000 parses): %.2f ms (%.4f ms/parse)",
                            report.localMicrobench.actionParser2kMs, report.localMicrobench.actionParser2kMs / 2_000.0))
        if let capMs = report.localMicrobench.coldCaptureMs,
           let w = report.localMicrobench.coldCaptureWidth,
           let h = report.localMicrobench.coldCaptureHeight {
            let kb = Double(report.localMicrobench.coldCaptureJPEGBytes ?? 0) / 1024.0
            lines.append(String(format: "  ScreenCaptureKit cold (%dx%d, %.1f KB): %.2f ms", w, h, kb, capMs))
        }
        if let warmCached = report.localMicrobench.warmStreamCachedMs, warmCached.count > 0 {
            lines.append(String(format: "  LiveScreenStream warm cached (%d samples): p50=%.2f ms | p95=%.2f ms",
                                warmCached.count, warmCached.p50, warmCached.p95))
        }
        if let warmStream = report.localMicrobench.warmStreamCaptureMs, warmStream.count > 0 {
            lines.append(String(format: "  LiveScreenStream warm next-frame (%d samples): p50=%.1f ms | p95=%.1f ms",
                                warmStream.count, warmStream.p50, warmStream.p95))
        }
        if let extractMs = report.localMicrobench.lumaFingerprintExtractMs {
            lines.append(String(format: "  FrameLumaFingerprint 160x100 extract: %.4f ms/frame", extractMs))
        }
        if let diffMs = report.localMicrobench.lumaDiff160x100Ms {
            lines.append(String(format: "  FrameLumaFingerprint 160x100 diff (perturbed): %.4f ms/diff", diffMs))
        }
        if let encMs = report.localMicrobench.lazyJPEGEncodeMs {
            lines.append(String(format: "  Lazy JPEG encode (q=0.72): %.2f ms", encMs))
        }
        if let ocrMs = report.localMicrobench.visionOCRMs {
            let p95Suffix = report.localMicrobench.visionOCRP95Ms.map { String(format: " | p95=%.2f ms", $0) } ?? ""
            lines.append(String(format: "  Apple Vision OCR (%d tokens, 5 samples): p50=%.2f ms%@",
                                report.localMicrobench.ocrTokenCount ?? 0, ocrMs, p95Suffix))
        }
        if let axMs = report.localMicrobench.axSnapshotMs {
            let p95Suffix = report.localMicrobench.axSnapshotP95Ms.map { String(format: " | p95=%.2f ms", $0) } ?? ""
            lines.append(String(format: "  AX bounded snapshot (%d elements, 5 samples): p50=%.2f ms%@",
                                report.localMicrobench.axElementCount ?? 0, axMs, p95Suffix))
        }
        if report.localMicrobench.skippedForCI {
            lines.append("  ScreenCaptureKit / OCR live bench: skipped (headless CI environment)")
        } else if !report.localMicrobench.screenRecordingGranted {
            lines.append("  ScreenCaptureKit / OCR live bench: skipped (Screen Recording not granted)")
        }

        lines.append("")
        lines.append(String(format: "Fast-Path Router (%d/%d effective trials):", report.fastPath.effectiveTrials, report.fastPath.trials))
        lines.append(String(format: "  first_action: p50=%.2f ms | p95=%.2f ms | max=%.2f ms",
                            report.fastPath.firstActionMs.p50, report.fastPath.firstActionMs.p95, report.fastPath.firstActionMs.max))
        lines.append(String(format: "  total_step:   p50=%.2f ms | p95=%.2f ms | max=%.2f ms",
                            report.fastPath.totalStepMs.p50, report.fastPath.totalStepMs.p95, report.fastPath.totalStepMs.max))

        let spec = report.speculativeVoice
        lines.append("")
        lines.append("Speculative Partial Pre-Fetch (\(spec.casesTested) cases, mode=\(spec.methodologyNote)):")
        lines.append("  pre_final_dispatches: \(spec.preFinalInputCalls) (structural) | reuse_hits: \(spec.compatibleReuseHits)/\(spec.compatibleCases) (\(spec.reuseHitPercent)%) | negated_discards: \(spec.negatedDiscards)/\(spec.negatedCases)")
        lines.append(String(format: "  reuse_first_action_mean: %.1f ms%@",
                            spec.avgReuseFirstActionMs,
                            spec.liveParkedDispatchMs.map { String(format: " | live_parked_to_action: %.1f ms", $0) } ?? ""))

        if let ptt = report.realPTT {
            lines.append("")
            let matchPct = Int((ptt.transcriptMatchRate * 100.0).rounded())
            lines.append("Real Whisper PTT Bench (server=\(ptt.serverAvailable ? "warm" : "cli/unavailable"), model=\(ptt.modelName ?? "n/a"), effective_trials=\(ptt.effectiveTrials), match=\(matchPct)%, empty_or_err=\(ptt.emptyOrErrorCount)):")
            lines.append(String(format: "  whisper_warm:     p50=%.0f ms | p95=%.0f ms | min=%.0f | max=%.0f",
                                ptt.whisperWarmMs.p50, ptt.whisperWarmMs.p95, ptt.whisperWarmMs.min, ptt.whisperWarmMs.max))
            lines.append(String(format: "  fast_path_ptt:    p50=%.0f ms | p95=%.0f ms | min=%.0f | max=%.0f%@",
                                ptt.fastPathPTTMs.p50, ptt.fastPathPTTMs.p95, ptt.fastPathPTTMs.min, ptt.fastPathPTTMs.max,
                                ptt.transcribedFastSample.map { " | heard=\"\($0)\"" } ?? ""))
            if let livePTT = ptt.liveVLMPTTMs {
                lines.append(String(format: "  live_vlm_ptt:     p50=%.0f ms | p95=%.0f ms | min=%.0f | max=%.0f%@",
                                    livePTT.p50, livePTT.p95, livePTT.min, livePTT.max,
                                    ptt.transcribedLiveSample.map { " | heard=\"\($0)\"" } ?? ""))
            }
            if let pk = ptt.parakeetE2EMs {
                let pkMatch = ptt.parakeetTranscriptMatchRate.map { String(format: " | match=%d%%", Int(($0 * 100.0).rounded())) } ?? ""
                lines.append(String(format: "  parakeet_e2e:     p50=%.0f ms | p95=%.0f ms | min=%.0f | max=%.0f%@",
                                    pk.p50, pk.p95, pk.min, pk.max, pkMatch))
            }
        }

        if let cold = report.liveColdTurn {
            lines.append("")
            lines.append("Live Cold Turn (\(cold.modelUsed)):")
            lines.append(String(
                format: "  capture=%.1fms | reqBuild=%.1fms | ttft=%@ | first_action=%@ | safety=%.1fms | dispatch=%.1fms | settle=%.1fms | total=%.1fms",
                cold.captureMs,
                cold.requestBuildMs,
                cold.ttftMs.map { String(format: "%.0fms", $0) } ?? "n/a",
                cold.firstActionMs.map { String(format: "%.0fms", $0) } ?? "n/a",
                cold.safetyMs,
                cold.dispatchMs,
                cold.settledChangeMs,
                cold.totalStepMs
            ))
            lines.append("  tokens: in=\(cold.promptTokens) cached=\(cold.cachedTokens) (\(cold.cacheHitPercent)%) out=\(cold.outputTokens)")
        }

        if let warm = report.liveWarmSummary {
            lines.append("")
            lines.append("Live Warm Trials (\(warm.trialsCompleted)/\(warm.trialsRequested) ok):")
            lines.append(String(format: "  ttft:         p50=%.0f ms | p95=%.0f ms | min=%.0f | max=%.0f",
                                warm.ttftMs.p50, warm.ttftMs.p95, warm.ttftMs.min, warm.ttftMs.max))
            lines.append(String(format: "  first_action: p50=%.0f ms | p95=%.0f ms | min=%.0f | max=%.0f",
                                warm.firstActionMs.p50, warm.firstActionMs.p95, warm.firstActionMs.min, warm.firstActionMs.max))
            lines.append(String(format: "  total_step:   p50=%.0f ms | p95=%.0f ms | min=%.0f | max=%.0f",
                                warm.totalStepMs.p50, warm.totalStepMs.p95, warm.totalStepMs.min, warm.totalStepMs.max))
            lines.append(String(format: "  stages p50:   cap=%.1fms diff=%.2fms enc=%.1fms build=%.1fms safety=%.2fms disp=%.1fms settle=%.1fms",
                                warm.captureMs.p50, warm.diffMs.p50, warm.encodeMs.p50, warm.requestBuildMs.p50,
                                warm.safetyMs.p50, warm.dispatchMs.p50, warm.settledChangeMs.p50))
            lines.append(String(format: "  tokens mean:  in=%.0f cached=%.0f (%d%%) out=%.0f",
                                warm.meanPromptTokens, warm.meanCachedTokens, warm.overallCacheHitPercent, warm.meanOutputTokens))
            if !warm.errors.isEmpty {
                lines.append("  errors: \(warm.errors.joined(separator: "; "))")
            }
        }

        if !report.multiTurnCacheProbe.isEmpty {
            lines.append("")
            lines.append("Multi-Turn KV-Cache Probe:")
            for row in report.multiTurnCacheProbe {
                lines.append(String(
                    format: "  step %d: ttft=%@ | first=%@ | settle=%.0fms | total=%.0fms | in=%d cached=%d (%d%%) out=%d",
                    row.step,
                    row.ttftMs.map { String(format: "%.0fms", $0) } ?? "n/a",
                    row.firstActionMs.map { String(format: "%.0fms", $0) } ?? "n/a",
                    row.settledChangeMs,
                    row.totalStepMs,
                    row.promptTokens,
                    row.cachedTokens,
                    row.cacheHitPercent,
                    row.outputTokens
                ))
            }
        }

        if !report.notes.isEmpty {
            lines.append("")
            for note in report.notes {
                lines.append("Note: \(note)")
            }
        }

        return lines.joined(separator: "\n")
    }
}
