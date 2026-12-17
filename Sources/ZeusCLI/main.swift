import CoreGraphics
import Foundation
import ZeusBrain
import ZeusCore
import ZeusDesktop
import ZeusMCP
import ZeusVoice

@main
struct ZeusCLI {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let subcommand = args.first else {
            printUsage()
            return
        }

        let rest = Array(args.dropFirst())
        switch subcommand {
        case "doctor":
            await runDoctor(args: rest)
        case "run":
            await runTask(args: rest)
        case "demo":
            await runDemo(args: rest)
        case "mcp":
            await runMCP(args: rest)
        case "bench":
            await runBench()
        case "models":
            await runModels(args: rest)
        case "version", "--version", "-v":
            print("zeus \(zeusVersion)")
        case "help", "--help", "-h":
            printUsage()
        default:
            fputs("Unknown command: \(subcommand)\n\n", stderr)
            printUsage()
            exit(2)
        }
    }

    // MARK: - Subcommands

    private static func runDoctor(args: [String]) async {
        let jsonOutput = args.contains("--json")
        let shouldPing = args.contains("--ping")

        let configStore = ConfigStore()
        var config = configStore.load()
        if let provStr = flagValue("--provider", in: args), let prov = ProviderKind(rawValue: provStr) {
            config.provider = prov
            config.model = prov.defaultModel
        }
        if let modelStr = flagValue("--model", in: args) {
            config.model = modelStr
        }

        let keychain = KeychainStore()
        let cred = keychain.resolveCredential(for: config.provider)
        let perms = PermissionInspector.currentStatus()
        let whisper = VoiceTranscriber.inspectStatus()
        let ollama = await OllamaDiscovery.discover()

        var problems: [String] = []
        if perms.screenRecording != .granted {
            problems.append("Screen Recording not granted (\(perms.screenRecordingSettingsLabel)).")
        }
        if perms.accessibility != .granted {
            problems.append("Accessibility not granted (\(perms.accessibilitySettingsLabel)).")
        }
        if config.provider.requiresAPIKey && !cred.isPresent {
            problems.append("Missing API key for \(config.provider.displayName) (set in Zeus app Keychain or \(config.provider.envVarName ?? "env")).")
        }
        if config.provider == .ollama && !ollama.reachable {
            problems.append("Local Ollama is not reachable at http://127.0.0.1:11434.")
        }

        let report = ReadinessReport(
            generatedAtISO8601: ISO8601DateFormatter().string(from: Date()),
            provider: config.provider,
            model: config.model,
            credentialPresent: cred.isPresent,
            credentialSource: cred.source,
            interactionMode: config.interactionMode,
            reviewMode: config.reviewMode,
            privacyBlackoutCount: config.privacyBlackoutBundleIDs.count,
            permissions: perms,
            ollamaReachable: ollama.reachable,
            ollamaModels: ollama.models,
            whisper: whisper,
            problems: problems,
            ready: problems.isEmpty
        )

        try? ReadinessStore.write(report)

        var pingStatus: String?
        if shouldPing {
            do {
                let client = ProviderFactory.makeClient(config: config, keychain: keychain)
                let ping = try await client.ping()
                pingStatus = ping.message
            } catch {
                pingStatus = "PING FAILED: \(error.localizedDescription)"
            }
        }

        if jsonOutput {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(report), let str = String(data: data, encoding: .utf8) {
                print(str)
            }
            if let pingStatus {
                fputs("\(pingStatus)\n", stderr)
            }
            return
        }

        print("Zeus Doctor v\(zeusVersion) — macOS \(perms.macOSVersion)")
        print("  Provider:          \(config.provider.displayName) (\(config.model))")
        print("  Credential:        \(cred.isPresent ? "present (\(cred.source))" : "missing")")
        print("  Mode / Safety:     \(config.interactionMode.displayName) / \(config.reviewMode.rawValue)")
        print("  Privacy Shield:    \(config.privacyBlackoutBundleIDs.count) blackout apps configured")
        print("  Screen Recording:  \(perms.screenRecording.rawValue) (\(perms.screenRecordingSettingsLabel))")
        print("  Accessibility:     \(perms.accessibility.rawValue) (\(perms.accessibilitySettingsLabel))")
        print("  Microphone:        \(perms.microphone.rawValue) (\(perms.microphoneSettingsLabel))")
        print("  Local Ollama:      \(ollama.reachable ? "reachable (\(ollama.models.count) models)" : "offline")")
        for m in ollama.models.prefix(5) {
            print("    - \(m.name) [\(m.supportsVision ? "vision" : "text")]")
        }
        print("  Local Whisper:     \(whisper.cliPath ?? "not found") (\(whisper.modelPaths.count) models, Apple Speech: \(whisper.appleSpeechAvailable))")
        if let pingStatus {
            print("  Live Ping:         \(pingStatus)")
        }
        if problems.isEmpty {
            print("Status: READY")
        } else {
            print("Status: NEEDS SETUP (\(problems.count) items)")
            for item in problems {
                print("  • \(item)")
            }
        }
    }

    private static func runTask(args: [String]) async {
        let positional = args.filter { !$0.hasPrefix("--") && !isFlagValueArg($0, in: args) }
        guard let goal = positional.first, !goal.isEmpty else {
            fputs("Usage: zeus run \"<goal>\" [options]\n", stderr)
            exit(2)
        }

        var config = ConfigStore().load()
        if let provStr = flagValue("--provider", in: args), let prov = ProviderKind(rawValue: provStr) {
            config.provider = prov
            config.model = prov.defaultModel
        }
        if let modelStr = flagValue("--model", in: args) {
            config.model = modelStr
        }
        if let modeStr = flagValue("--mode", in: args), let mode = InteractionMode(rawValue: modeStr) {
            config.interactionMode = mode
        }
        if let revStr = flagValue("--review", in: args), let rev = ReviewMode(rawValue: revStr) {
            config.reviewMode = rev
        }
        if args.contains("--dry-run") {
            config.reviewMode = .dryRun
        }
        if let maxStr = flagValue("--max-steps", in: args), let maxVal = Int(maxStr), maxVal > 0 {
            config.maxSteps = maxVal
        }

        let fake = args.contains("--fake") || config.provider == .demo
        let autoAllow = args.contains("--yes")
        let capturer: ScreenCapturing = fake ? SyntheticScreenCapture() : ScreenCaptureKitDriver()
        let driver: DesktopInputDriver = (fake || config.reviewMode == .dryRun) ? DryRunInputDriver() : CoreGraphicsInputDriver()
        let planner = ProviderFactory.makeClient(config: config)

        let session = AgentSession(
            goal: goal,
            config: config,
            planner: planner,
            capturer: capturer,
            inputDriver: driver
        )

        let loggerTask = Task {
            for await event in session.events {
                switch event {
                case let .started(_, goal, mode):
                    print("⚡ Zeus started [\(mode.displayName)]: \(goal)")
                case let .observing(step, geom):
                    print("  [step \(step)] captured \(geom.imageWidth)x\(geom.imageHeight) (logical \(Int(geom.logicalWidth))x\(Int(geom.logicalHeight)))")
                case let .planned(step, action, thought):
                    let thoughtSuffix = thought.isEmpty ? "" : " — \(thought)"
                    print("  [step \(step)] planned: \(action.summary)\(thoughtSuffix)")
                case let .resolvedTarget(step, lx, ly, label):
                    print("  [step \(step)] target: (\(Int(lx)), \(Int(ly))) [\(label)]")
                case let .annotated(ann):
                    print("  [annotate] \(ann.style.rawValue) @(\(Int(ann.logicalX)), \(Int(ann.logicalY))): \(ann.label)")
                case let .dryRunPreview(step, action, lx, ly, _):
                    let coord = (lx != nil && ly != nil) ? " @(\(Int(lx!)), \(Int(ly!)))" : ""
                    print("  [step \(step)] DRY RUN\(coord): \(action.summary)")
                case let .awaitingConfirmation(_, action, reason):
                    print("  [confirm] \(reason) -> \(action.summary)")
                    if autoAllow {
                        await session.resolveConfirmation(.allowOnce)
                    } else {
                        await session.resolveConfirmation(.deny)
                    }
                case let .completed(summary):
                    print("✓ Done: \(summary)")
                case let .failed(error):
                    fputs("✗ Failed: \(error)\n", stderr)
                case let .stopped(reason):
                    print("■ Stopped: \(reason)")
                default:
                    break
                }
            }
        }

        let result = await session.run(autoDenyConfirmations: !autoAllow)
        _ = await loggerTask.value
        if case .failure = result {
            exit(1)
        }
    }

    private static func runDemo(args: [String]) async {
        var mode: InteractionMode = .act
        if let modeStr = flagValue("--mode", in: args), let parsed = InteractionMode(rawValue: modeStr) {
            mode = parsed
        }
        var config = ZeusConfig()
        config.provider = .demo
        config.model = "demo-scripted"
        config.interactionMode = mode
        config.reviewMode = .dryRun
        config.includeAccessibilityContext = false

        let goal = mode == .guide
            ? "Show where to click without modifying anything"
            : "Preview safe click at target center"

        let session = AgentSession(
            goal: goal,
            config: config,
            planner: DemoScriptedClient(),
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver()
        )

        let printer = Task {
            for await event in session.events {
                switch event {
                case let .started(_, g, m):
                    print("⚡ Zeus Demo [\(m.displayName)]: \(g)")
                case let .observing(step, geom):
                    print("  [step \(step)] synthetic frame \(geom.imageWidth)x\(geom.imageHeight) -> logical \(Int(geom.logicalWidth))x\(Int(geom.logicalHeight))")
                case let .annotated(ann):
                    print("  [annotate] \(ann.style.rawValue) @(\(Int(ann.logicalX)), \(Int(ann.logicalY))): \(ann.label)")
                case let .dryRunPreview(step, action, lx, ly, _):
                    print("  [step \(step)] dry-run reticle @(\(Int(lx ?? 0)), \(Int(ly ?? 0))): \(action.summary)")
                case let .completed(summary):
                    print("✓ \(summary)")
                case let .failed(err):
                    fputs("✗ \(err)\n", stderr)
                default:
                    break
                }
            }
        }

        let res = await session.run(autoDenyConfirmations: true)
        _ = await printer.value
        if case .failure = res {
            exit(1)
        }
    }

    private static func runMCP(args: [String]) async {
        if args.contains("--print-config") {
            let exe = CommandLine.arguments.first ?? "/Volumes/XS1000/Applications/Zeus.app/Contents/Helpers/zeus"
            print(MCPServer.printClientConfigJSON(binaryPath: exe))
            return
        }
        let dryRun = args.contains("--dry-run")
        let server = MCPServer(dryRunByDefault: dryRun)
        await server.runStdioLoop()
    }

    private static func runBench() async {
        let geom = DisplayGeometry(
            logicalWidth: 2560,
            logicalHeight: 1440,
            pixelWidth: 5120,
            pixelHeight: 2880,
            backingScaleFactor: 2.0,
            imageWidth: 1440,
            imageHeight: 810
        )

        let normStart = ContinuousClock.now
        for i in 0..<10_000 {
            let pt = PointSpec(x: Double(i % 1000), y: Double((i * 7) % 1000), unit: .auto)
            _ = try? CoordinateNormalizer.resolve(point: pt, geometry: geom)
        }
        let normMs = durationMs(since: normStart)

        let parseStart = ContinuousClock.now
        let flatCall = ToolCallPayload(name: "click", argumentsJSON: "{\"target\":{\"x\":512,\"y\":384}}")
        for _ in 0..<2_000 {
            _ = try? ActionParser.parse(toolCalls: [flatCall], assistantText: nil)
        }
        let parseMs = durationMs(since: parseStart)

        print("Zeus Local Micro-Benchmarks:")
        print(String(format: "  CoordinateNormalizer (10,000 resolves): %.2f ms (%.4f ms/resolve)", normMs, normMs / 10_000.0))
        print(String(format: "  ActionParser flat-point (2,000 parses): %.2f ms (%.4f ms/parse)", parseMs, parseMs / 2_000.0))

        let perms = PermissionInspector.currentStatus()
        if perms.screenRecording == .granted {
            let capStart = ContinuousClock.now
            if let frame = try? await ScreenCaptureKitDriver().capture(maxDimension: 1440, blackoutBundleIDs: defaultPrivacyBlackoutBundleIDs) {
                let capMs = durationMs(since: capStart)
                print(String(format: "  ScreenCaptureKit live capture (%dx%d): %.2f ms", frame.geometry.imageWidth, frame.geometry.imageHeight, capMs))
                if let img = frame.cgImage {
                    let ocrStart = ContinuousClock.now
                    let items = (try? await VisionOCREngine.recognizeText(in: img, geometry: frame.geometry)) ?? []
                    let ocrMs = durationMs(since: ocrStart)
                    print(String(format: "  Apple Vision OCR (%d tokens): %.2f ms", items.count, ocrMs))
                }
            }
        } else {
            print("  ScreenCaptureKit / OCR live bench: skipped (Screen Recording not granted)")
        }
    }

    private static func runModels(args: [String]) async {
        let includeAll = args.contains("--all")
        let ollama = await OllamaDiscovery.discover()
        let filterProvider = flagValue("--provider", in: args).flatMap(ProviderKind.init(rawValue:))
        let providers = filterProvider.map { [$0] } ?? ProviderKind.allCases

        for provider in providers {
            print("\(provider.displayName) [\(provider.rawValue)] — default: \(provider.defaultModel)")
            let list = ModelCatalog.models(
                for: provider,
                includeNonVision: includeAll,
                discoveredOllamaModels: ollama.models
            )
            for item in list {
                let badge = item.supportsVision ? "vision" : "text-only"
                let def = item.isDefault ? " *default*" : ""
                print("  - \(item.id) [\(badge)\(def)] — \(item.displayName)")
            }
        }
    }

    private static func durationMs(since start: ContinuousClock.Instant) -> Double {
        let d = start.duration(to: .now)
        return Double(d.components.seconds) * 1000.0 + Double(d.components.attoseconds) / 1_000_000_000_000_000.0
    }

    private static func flagValue(_ flag: String, in args: [String]) -> String? {
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }

    private static func isFlagValueArg(_ value: String, in args: [String]) -> Bool {
        let valuedFlags: Set<String> = ["--provider", "--model", "--mode", "--review", "--max-steps"]
        guard let idx = args.firstIndex(of: value), idx > 0 else { return false }
        return valuedFlags.contains(args[idx - 1])
    }

    private static func printUsage() {
        print("""
        Zeus \(zeusVersion) — DeepSeek-first macOS Desktop Agent (CLI + MCP)

        USAGE:
          zeus doctor [--json] [--ping] [--provider <p>] [--model <m>]
          zeus run "<goal>" [--provider deepseek|ollama|openai|anthropic|gemini|openrouter|custom|demo] [--model <id>] [--mode act|guide] [--dry-run] [--fake] [--review safe|always|never|dry-run] [--max-steps N] [--yes]
          zeus demo [--mode act|guide]
          zeus mcp [--print-config] [--dry-run]
          zeus bench
          zeus models [--provider <p>] [--all]
          zeus version
        """)
    }
}
