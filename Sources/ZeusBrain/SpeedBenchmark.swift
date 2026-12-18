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
    public let lumaDiff160x100Ms: Double?
    public let lazyJPEGEncodeMs: Double?
    public let visionOCRMs: Double?
    public let ocrTokenCount: Int?
    public let axSnapshotMs: Double?
    public let axElementCount: Int?
}

public struct FastPathBenchSummary: Codable, Sendable {
    public let trials: Int
    public let firstActionMs: LatencyStats
    public let totalStepMs: LatencyStats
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
}

public struct RealPTTBenchSummary: Codable, Sendable {
    public let serverAvailable: Bool
    public let modelName: String?
    public let trials: Int
    public let whisperWarmMs: LatencyStats
    public let fastPathPTTMs: LatencyStats
    public let liveVLMPTTMs: LatencyStats?
    public let transcribedFastSample: String?
    public let transcribedLiveSample: String?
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
                lumaDiff160x100Ms: nil,
                lazyJPEGEncodeMs: nil,
                visionOCRMs: nil,
                ocrTokenCount: nil,
                axSnapshotMs: nil,
                axElementCount: nil
            )
        }

        var coldCaptureMs: Double?
        var coldW: Int?
        var coldH: Int?
        var coldBytes: Int?
        var lumaDiffMs: Double?
        var lazyEncodeMs: Double?
        var ocrMs: Double?
        var ocrCount: Int?
        var axMs: Double?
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
                let fpA = FrameLumaFingerprint.compute(from: img)
                let fpB = fpA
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

                let ocrStart = ContinuousClock.now
                let items = (try? await VisionOCREngine.recognizeText(in: img, geometry: frame.geometry)) ?? []
                ocrMs = ocrStart.elapsedMilliseconds
                ocrCount = items.count
            }
            let axStart = ContinuousClock.now
            let axSnap = AccessibilityInspector.captureSnapshot(geometry: frame.geometry)
            axMs = axStart.elapsedMilliseconds
            axCount = axSnap.elements.count
        }

        var warmStreamStats: LatencyStats?
        if useStreamCapture, coldCaptureMs != nil {
            let stream = LiveScreenStream(ringCapacity: 16)
            if (try? await stream.start(maxDimension: maxDimension, blackoutBundleIDs: blackoutBundleIDs)) != nil {
                try? await Task.sleep(for: .milliseconds(250))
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
            lumaDiff160x100Ms: lumaDiffMs,
            lazyJPEGEncodeMs: lazyEncodeMs,
            visionOCRMs: ocrMs,
            ocrTokenCount: ocrCount,
            axSnapshotMs: axMs,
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
            trials: firstActionSamples.count,
            firstActionMs: LatencyStats.summarize(firstActionSamples),
            totalStepMs: LatencyStats.summarize(totalStepSamples)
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

        guard modelName != nil, (serverAvailable || cliAvailable),
              let fastWav = await synthesize16kHzWAV(phrase: "scroll down", stem: "ptt-fast", in: tempDir) else {
            return RealPTTBenchSummary(
                serverAvailable: serverAvailable,
                modelName: modelName,
                trials: 0,
                whisperWarmMs: LatencyStats.summarize([]),
                fastPathPTTMs: LatencyStats.summarize([]),
                liveVLMPTTMs: nil,
                transcribedFastSample: nil,
                transcribedLiveSample: nil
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
        tempDir: URL
    ) async -> RealPTTBenchSummary {
        var singleConfig = config
        singleConfig.interactionMode = .act
        singleConfig.reviewMode = .safe
        singleConfig.fastCommandRoutingEnabled = true
        singleConfig.selfLearningEnabled = false
        singleConfig.maxSteps = 1

        let dummyPlanner = DemoScriptedClient()
        var whisperSamples: [Double] = []
        var fastSamples: [Double] = []
        var fastSampleText: String?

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
            if fastSampleText == nil, !recognized.isEmpty {
                fastSampleText = recognized
            }
            let session = AgentSession(
                goal: recognized.isEmpty ? "scroll down" : recognized,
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
            let trace = await session.lastTranscript?.latencyTraces.first
            let sessionFirst = trace?.firstActionMs ?? trace?.totalStepMs ?? 0
            fastSamples.append(preMs + sessionFirst)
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
                if liveSampleText == nil, !recognized.isEmpty {
                    liveSampleText = recognized
                }
                let session = AgentSession(
                    goal: recognized.isEmpty ? "click near the center of the top menu bar" : recognized,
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

        return RealPTTBenchSummary(
            serverAvailable: serverAvailable,
            modelName: modelName,
            trials: trialCount,
            whisperWarmMs: LatencyStats.summarize(whisperSamples),
            fastPathPTTMs: LatencyStats.summarize(fastSamples),
            liveVLMPTTMs: liveSamples.isEmpty ? nil : LatencyStats.summarize(liveSamples),
            transcribedFastSample: fastSampleText,
            transcribedLiveSample: liveSampleText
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
        specCfg.maxSteps = 1

        let planner = CountingMockPlanner()
        let capturer = SyntheticScreenCapture()
        var compatibleCount = 0
        var reuseHits = 0
        var negatedCount = 0
        var negatedDiscards = 0
        var reuseFirstActionSamples: [Double] = []
        var preFinalInputCount = 0

        for (idx, item) in cases.enumerated() {
            var detector = StablePartialClauseDetector()
            _ = detector.ingest(partial: item.partial)
            let clause = detector.ingest(partial: item.partial) ?? item.partial
            let preDriver = DryRunInputDriver()
            guard let preplan = await AgentSession.prepareSpeculativePlan(
                partialTranscript: clause,
                config: specCfg,
                planner: planner,
                capturer: capturer
            ) else { continue }
            preFinalInputCount += (await preDriver.recordedOperations.count)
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
            liveParkedDispatchMs: liveParkedDispatchMs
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
        if let warmStream = report.localMicrobench.warmStreamCaptureMs, warmStream.count > 0 {
            lines.append(String(format: "  LiveScreenStream warm (%d samples): p50=%.1f ms | p95=%.1f ms",
                                warmStream.count, warmStream.p50, warmStream.p95))
        }
        if let diffMs = report.localMicrobench.lumaDiff160x100Ms {
            lines.append(String(format: "  FrameLumaFingerprint 160x100 diff: %.4f ms/diff", diffMs))
        }
        if let encMs = report.localMicrobench.lazyJPEGEncodeMs {
            lines.append(String(format: "  Lazy JPEG encode (q=0.72): %.2f ms", encMs))
        }
        if let ocrMs = report.localMicrobench.visionOCRMs {
            lines.append(String(format: "  Apple Vision OCR (%d tokens): %.2f ms",
                                report.localMicrobench.ocrTokenCount ?? 0, ocrMs))
        }
        if let axMs = report.localMicrobench.axSnapshotMs {
            lines.append(String(format: "  AX bounded snapshot (%d elements): %.2f ms",
                                report.localMicrobench.axElementCount ?? 0, axMs))
        }
        if report.localMicrobench.skippedForCI {
            lines.append("  ScreenCaptureKit / OCR live bench: skipped (headless CI environment)")
        } else if !report.localMicrobench.screenRecordingGranted {
            lines.append("  ScreenCaptureKit / OCR live bench: skipped (Screen Recording not granted)")
        }

        lines.append("")
        lines.append(String(format: "Fast-Path Router (%d trials):", report.fastPath.trials))
        lines.append(String(format: "  first_action: p50=%.1f ms | p95=%.1f ms | max=%.1f ms",
                            report.fastPath.firstActionMs.p50, report.fastPath.firstActionMs.p95, report.fastPath.firstActionMs.max))
        lines.append(String(format: "  total_step:   p50=%.1f ms | p95=%.1f ms | max=%.1f ms",
                            report.fastPath.totalStepMs.p50, report.fastPath.totalStepMs.p95, report.fastPath.totalStepMs.max))

        let spec = report.speculativeVoice
        lines.append("")
        lines.append("Speculative Partial Pre-Fetch (\(spec.casesTested) cases):")
        lines.append("  pre_final_dispatches: \(spec.preFinalInputCalls) | reuse_hits: \(spec.compatibleReuseHits)/\(spec.compatibleCases) (\(spec.reuseHitPercent)%) | negated_discards: \(spec.negatedDiscards)/\(spec.negatedCases)")
        lines.append(String(format: "  reuse_first_action_mean: %.1f ms%@",
                            spec.avgReuseFirstActionMs,
                            spec.liveParkedDispatchMs.map { String(format: " | live_parked_to_action: %.1f ms", $0) } ?? ""))

        if let ptt = report.realPTT {
            lines.append("")
            lines.append("Real Whisper PTT Bench (server=\(ptt.serverAvailable ? "warm" : "cli/unavailable"), model=\(ptt.modelName ?? "n/a"), \(ptt.trials) trials):")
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
