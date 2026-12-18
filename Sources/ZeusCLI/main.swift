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
        case "speak":
            await runSpeak(args: rest)
        case "demo":
            await runDemo(args: rest)
        case "mcp":
            await runMCP(args: rest)
        case "setup-mcp":
            runSetupMCP(args: rest)
        case "audit":
            await runAudit(args: rest)
        case "memory":
            runMemory(args: rest)
        case "bench", "benchmark-speed":
            await runBench(args: rest)
        case "eval":
            await runEval(args: rest)
        case "models":
            await runModels(args: rest)
        case "update":
            await runUpdate(args: rest)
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

    private static func resolveInstalledBundlePath(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        let fm = FileManager.default
        if let configured = environment["ZEUS_APP_BUNDLE"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !configured.isEmpty {
            return configured
        }
        if let arg0 = CommandLine.arguments.first {
            let exeURL = URL(fileURLWithPath: arg0).resolvingSymlinksInPath()
            if exeURL.path.contains(".app/Contents/") {
                let candidateApp = exeURL
                    .deletingLastPathComponent()
                    .deletingLastPathComponent()
                    .deletingLastPathComponent()
                if candidateApp.pathExtension == "app" && fm.fileExists(atPath: candidateApp.path) {
                    return candidateApp.path
                }
            }
        }
        let homeApp = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Zeus.app").path
        let candidates = [homeApp, "/Applications/Zeus.app"]
        for candidate in candidates where fm.fileExists(atPath: candidate) {
            return candidate
        }
        return homeApp
    }

    private static func resolveStableMCPBundlePath(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        let fm = FileManager.default
        if let configured = environment["ZEUS_APP_BUNDLE"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !configured.isEmpty {
            return configured
        }
        let homeApp = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Zeus.app").path
        let resolvedApp = resolveInstalledBundlePath(environment: environment)
        if fm.fileExists(atPath: homeApp) {
            let homeReal = URL(fileURLWithPath: homeApp).resolvingSymlinksInPath().path
            let targetReal = URL(fileURLWithPath: resolvedApp).resolvingSymlinksInPath().path
            if homeReal == targetReal {
                return homeApp
            }
        }
        return resolvedApp
    }

    private static var defaultInstalledGUIBinary: String {
        "\(resolveInstalledBundlePath())/Contents/MacOS/Zeus"
    }

    private static var defaultInstalledCLIBinary: String {
        "\(resolveStableMCPBundlePath())/Contents/Helpers/zeus"
    }

    private static func runDoctor(args: [String]) async {
        let jsonOutput = args.contains("--json")
        let shouldPing = args.contains("--ping")
        let checkBundle = args.contains("--check-bundle")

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
        let cred = keychain.resolveCredential(for: config.provider, allowKeychain: false)
        let fishCred = keychain.resolveFishAudioAPIKey(allowKeychain: false)
        let freeLLMCred = keychain.resolveCredential(for: .freellmapi, allowKeychain: false)
        let neuralVoice = LocalMLXVoiceBackend.inspectStatus(fishCloudKeyPresent: fishCred.isPresent)
        let perms = PermissionInspector.currentStatus()
        let whisper = VoiceTranscriber.inspectStatus()
        let ollama = await OllamaDiscovery.discover()
        let freeLLM = await FreeLLMAPIDiscovery.discover(
            baseURL: ProviderKind.freellmapi.defaultBaseURL,
            apiKey: freeLLMCred.apiKey
        )

        var problems: [String] = []
        if perms.screenRecording != .granted {
            problems.append("Screen Recording not granted (\(perms.screenRecordingSettingsLabel)).")
        }
        if perms.accessibility != .granted {
            problems.append("Accessibility not granted (\(perms.accessibilitySettingsLabel)).")
        }
        if config.provider == .chatgptCLI && ChatGPTCodexCLIClient.locateBinary() == nil {
            problems.append("Codex CLI (`codex`) not found in PATH or ~/.local/bin/codex.")
        }
        if config.provider == .claudeCodeCLI && ClaudeCodeCLIClient.locateBinary() == nil {
            problems.append("Claude Code CLI (`claude`) not found in PATH or ~/.local/bin/claude.")
        }
        if config.provider.requiresAPIKey && !cred.isPresent {
            problems.append("Missing API key for \(config.provider.displayName) (set in Zeus app Keychain or \(config.provider.envVarName ?? "env")).")
        }
        if config.provider == .ollama && !ollama.reachable {
            problems.append("Local Ollama is not reachable at http://127.0.0.1:11434.")
        }
        var bundleProblems: [String] = []
        let installedBundlePath = resolveInstalledBundlePath()
        if checkBundle {
            bundleProblems = checkInstalledBundleProblems()
            problems.append(contentsOf: bundleProblems)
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

        let memSummary = SelfLearningStore().load()
        print("Zeus Doctor v\(zeusVersion) — macOS \(perms.macOSVersion)")
        print("  Provider:          \(config.provider.displayName) (\(config.model))")
        print("  Credential:        \(cred.isPresent ? "present (\(cred.source))" : "missing")")
        print("  Mode / Safety:     \(config.interactionMode.displayName) / \(config.reviewMode.rawValue)")
        print("  Self-Learning:     \(config.selfLearningEnabled ? "enabled" : "disabled") (\(memSummary.playbooks.count) playbooks, \(memSummary.uiAnchors.count) anchors, \(memSummary.lessons.count) rules)")
        print("  Privacy Shield:    \(config.privacyBlackoutBundleIDs.count) blackout apps configured")
        print("  Screen Recording:  \(perms.screenRecording.rawValue) (\(perms.screenRecordingSettingsLabel))")
        print("  Accessibility:     \(perms.accessibility.rawValue) (\(perms.accessibilitySettingsLabel))")
        print("  Microphone:        \(perms.microphone.rawValue) (\(perms.microphoneSettingsLabel))")
        print("  Local Ollama:      \(ollama.reachable ? "reachable (\(ollama.models.count) models)" : "offline")")
        for m in ollama.models.prefix(5) {
            print("    - \(m.name) [\(m.supportsVision ? "vision" : "text")]")
        }
        print("  FreeLLMAPI Router: \(freeLLM.reachable ? "reachable (\(freeLLM.models.count) models @ :31415)" : "offline")")
        print("  Fallback Chain:    \(config.autoFallbackEnabled ? "enabled (\(config.fallbackChain.filter(\.enabled).count) active fallbacks)" : "disabled")")
        print("  Voice Engine:      \(config.voiceEngine.displayName) (voice: \(config.voiceName))")
        print("  Neural Voice SSD:  venv=\(neuralVoice.venvPythonPath != nil ? "ok" : "missing") | Fish S2=\(neuralVoice.fishS2Cached ? "cached" : "missing") | Kokoro=\(neuralVoice.kokoroCached ? "cached" : "missing") | Chatterbox=\(neuralVoice.chatterboxCached ? "cached" : "missing")")
        print("  Local Whisper:     \(whisper.cliPath ?? "not found") (\(whisper.modelPaths.count) models, Apple Speech: \(whisper.appleSpeechAvailable))")
        if checkBundle {
            let bundleStatus = bundleProblems.isEmpty
                ? "ok (\(installedBundlePath))"
                : "issues (\(bundleProblems.count))"
            print("  App Bundle:        \(bundleStatus)")
        }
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
        let driver: DesktopInputDriver = (fake || config.reviewMode == .dryRun)
            ? DryRunInputDriver()
            : CoreGraphicsInputDriver(mouseSpeed: config.mouseSpeed)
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
                case let .awaitingConfirmation(_, action, reason, _, _):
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
            let exe = CommandLine.arguments.first ?? defaultInstalledCLIBinary
            print(MCPServer.printClientConfigJSON(binaryPath: exe))
            return
        }
        let dryRun = args.contains("--dry-run")
        let server = MCPServer(dryRunByDefault: dryRun)
        await server.runStdioLoop()
    }

    private static func runSetupMCP(args: [String]) {
        let binaryPath = optionalFlagValue(
            "--binary",
            in: args,
            defaultValue: defaultInstalledCLIBinary,
            missingError: "Missing value for --binary <path>."
        )
        let client = optionalFlagValue(
            "--client",
            in: args,
            defaultValue: "generic",
            missingError: "Missing value for --client (claude|codex|cursor|opencode|generic)."
        ).lowercased()

        let jsonConfig = MCPServer.printClientConfigJSON(binaryPath: binaryPath)

        switch client {
        case "claude":
            print("""
            # Zeus MCP setup for Claude Code / Claude Desktop
            # 1) Claude Code CLI (stdio):
            claude mcp add --transport stdio zeus -- "\(binaryPath)" mcp

            # 2) Or add to ~/.claude.json / Claude Desktop config:
            \(jsonConfig)
            """)
        case "codex":
            let escapedBinary = binaryPath
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            print("""
            # Zeus MCP setup for OpenAI Codex CLI
            # 1) Codex CLI one-liner:
            codex mcp add zeus -- "\(binaryPath)" mcp

            # 2) Or add to ~/.codex/config.toml:
            [mcp_servers.zeus]
            command = "\(escapedBinary)"
            args = ["mcp"]
            """)
        case "cursor":
            print("""
            # Zeus MCP setup for Cursor
            # Add to ~/.cursor/mcp.json (or .cursor/mcp.json in your project):
            \(jsonConfig)
            """)
        case "opencode":
            let openCodePayload: [String: Any] = [
                "mcp": [
                    "zeus": [
                        "type": "local",
                        "command": [binaryPath, "mcp"],
                        "enabled": true,
                    ],
                ],
            ]
            let openCodeJSON: String
            if let data = try? JSONSerialization.data(
                   withJSONObject: openCodePayload,
                   options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
               ),
               let str = String(data: data, encoding: .utf8) {
                openCodeJSON = str
            } else {
                openCodeJSON = jsonConfig
            }
            print("""
            # Zeus MCP setup for OpenCode
            # Add to ~/.config/opencode/opencode.json (or opencode.json):
            \(openCodeJSON)
            """)
        case "generic":
            print("""
            # Zeus MCP stdio configuration (generic JSON)
            # Optional dry-run mode: append "--dry-run" to args.
            \(jsonConfig)
            """)
        default:
            fputs("Unsupported MCP client '\(client)'. Supported: claude, codex, cursor, opencode, generic.\n", stderr)
            exit(2)
        }
    }

    private struct SanitizedAuditEntry: Encodable {
        let timestampISO8601: String
        let sessionID: String
        let step: Int
        let action: String
        let risk: String
        let verdict: String
        let durationMs: Int
        let note: String
    }

    private static func runAudit(args: [String]) async {
        let jsonOutput = args.contains("--json")
        let limit: Int
        if hasFlag("--limit", in: args) {
            guard let rawLimit = flagValue("--limit", in: args),
                  let parsed = Int(rawLimit),
                  parsed > 0 else {
                fputs("Invalid --limit value. Expected a positive integer.\n", stderr)
                exit(2)
            }
            limit = min(500, parsed)
        } else {
            limit = 20
        }

        let entries = await AuditLogger().recentEntries(limit: limit)
        let sanitizedEntries = entries.map { entry in
            SanitizedAuditEntry(
                timestampISO8601: entry.timestampISO8601,
                sessionID: sanitizeAuditField(entry.sessionID),
                step: entry.step,
                action: sanitizeAuditField(entry.action),
                risk: sanitizeAuditField(entry.risk),
                verdict: sanitizeAuditField(entry.verdict),
                durationMs: entry.durationMs,
                note: sanitizeAuditField(entry.note)
            )
        }

        if jsonOutput {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(sanitizedEntries),
               let str = String(data: data, encoding: .utf8) {
                print(str)
            }
            return
        }

        guard !sanitizedEntries.isEmpty else {
            print("No audit entries found (\(ZeusPaths.auditLogURL.path)).")
            return
        }

        print("Zeus Audit Log (showing \(sanitizedEntries.count) most recent):")
        for entry in sanitizedEntries {
            let notePart = entry.note.isEmpty ? "" : " — \(entry.note)"
            print("  [\(entry.timestampISO8601)] \(entry.sessionID)#\(entry.step) [\(entry.risk)/\(entry.verdict)] (\(entry.durationMs)ms) \(entry.action)\(notePart)")
        }
    }

    private static func checkInstalledBundleProblems() -> [String] {
        let fm = FileManager.default
        let targets: [(label: String, path: String)] = [
            ("Zeus.app GUI binary", defaultInstalledGUIBinary),
            ("Zeus.app CLI helper", defaultInstalledCLIBinary),
        ]
        var bundleProblems: [String] = []
        for target in targets {
            if !fm.fileExists(atPath: target.path) {
                bundleProblems.append("Missing \(target.label) at \(target.path) (run ./scripts/build-app.sh).")
            } else if !fm.isExecutableFile(atPath: target.path) {
                bundleProblems.append("\(target.label) is not executable at \(target.path).")
            }
        }
        return bundleProblems
    }

    private static let auditSecretRegexes: [NSRegularExpression] = [
        "(?i)bearer\\s+[A-Za-z0-9._\\-]{8,}",
        "sk-[A-Za-z0-9_\\-]{8,}",
        "xai-[A-Za-z0-9_\\-]{8,}",
        "AIza[A-Za-z0-9_\\-]{12,}",
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    private static func optionalFlagValue(
        _ flag: String,
        in args: [String],
        defaultValue: String,
        missingError: String
    ) -> String {
        guard hasFlag(flag, in: args) else { return defaultValue }
        guard let raw = flagValue(flag, in: args) else {
            fputs("\(missingError)\n", stderr)
            exit(2)
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("--") else {
            fputs("\(missingError)\n", stderr)
            exit(2)
        }
        return trimmed
    }

    private static func sanitizeAuditField(_ raw: String) -> String {
        var cleaned = raw
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        for regex in auditSecretRegexes {
            let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
            cleaned = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "[REDACTED]")
        }
        return cleaned
    }

    private static func runBench(args: [String]) async {
        let result = await SpeedBenchmark.run(args: args)
        print(result.output)
        if result.exitCode != 0 {
            exit(result.exitCode)
        }
    }

    private static func runEval(args: [String]) async {
        let result = await SkydiveEvalHarness.run(args: args)
        print(result.output)
        if result.exitCode != 0 {
            exit(result.exitCode)
        }
    }

    private static func runModels(args: [String]) async {
        let includeAll = args.contains("--all")
        let ollama = await OllamaDiscovery.discover()
        let freeLLMKey = KeychainStore().resolveCredential(for: .freellmapi, allowKeychain: false).apiKey
        let freeLLM = await FreeLLMAPIDiscovery.discover(
            baseURL: ProviderKind.freellmapi.defaultBaseURL,
            apiKey: freeLLMKey
        )
        let filterProvider = flagValue("--provider", in: args).flatMap(ProviderKind.init(rawValue:))
        let providers = filterProvider.map { [$0] } ?? ProviderKind.allCases

        for provider in providers {
            print("\(provider.displayName) [\(provider.rawValue)] — default: \(provider.defaultModel)")
            let list = ModelCatalog.models(
                for: provider,
                includeNonVision: includeAll,
                discoveredOllamaModels: ollama.models,
                discoveredFreeLLMModels: freeLLM.models
            )
            for item in list {
                let badge = item.supportsVision ? "vision" : "text-only"
                let def = item.isDefault ? " *default*" : ""
                print("  - \(item.id) [\(badge)\(def)] — \(item.displayName)")
            }
        }
    }

    private static func printUpdateJSON(_ object: [String: Any]) {
        if let data = try? JSONSerialization.data(
            withJSONObject: object,
            options: [.sortedKeys, .withoutEscapingSlashes]
        ),
           let json = String(data: data, encoding: .utf8) {
            print(json)
        } else {
            print("{\"ok\":false}")
        }
    }

    private static func runUpdate(args: [String]) async {
        let shouldInstall = args.contains("--install")
        let jsonOutput = hasFlag("--json", in: args)
        let updater = ZeusUpdater()
        do {
            let status = try await updater.checkForUpdate(currentVersion: zeusVersion)
            switch status {
            case let .upToDate(current, latest):
                if jsonOutput {
                    printUpdateJSON([
                        "ok": true,
                        "status": "up_to_date",
                        "currentVersion": current,
                        "latestVersion": latest,
                    ])
                } else {
                    print("✓ Zeus v\(current) is up to date (latest release: v\(latest)).")
                }
            case let .updateAvailable(info):
                if shouldInstall {
                    let targetURL = URL(fileURLWithPath: resolveInstalledBundlePath())
                    let installedURL = try await updater.downloadVerifyAndInstall(info, targetBundleURL: targetURL)
                    if jsonOutput {
                        printUpdateJSON([
                            "ok": true,
                            "status": "installed",
                            "currentVersion": zeusVersion,
                            "installedVersion": info.version,
                            "bundlePath": installedURL.path,
                        ])
                    } else {
                        print("✓ Verified (SHA-256 + TeamID \(updater.expectedTeamIdentifier) + Gatekeeper) and installed Zeus v\(info.version) at \(installedURL.path)")
                    }
                } else if jsonOutput {
                    printUpdateJSON([
                        "ok": true,
                        "status": "update_available",
                        "currentVersion": zeusVersion,
                        "latestVersion": info.version,
                        "releaseURL": info.releaseURL.absoluteString,
                    ])
                } else {
                    print("⚡ Update available: Zeus v\(info.version) (current: v\(zeusVersion)) — \(info.releaseURL.absoluteString)")
                    print("Run `zeus update --install` or open Control Center → Software Updates to install.")
                }
            default:
                if jsonOutput {
                    printUpdateJSON([
                        "ok": true,
                        "status": status.summaryText,
                    ])
                } else {
                    print(status.summaryText)
                }
            }
        } catch {
            if jsonOutput {
                printUpdateJSON([
                    "ok": false,
                    "error": error.localizedDescription,
                ])
            } else {
                fputs("Update failed: \(error.localizedDescription)\n", stderr)
            }
            exit(1)
        }
    }

    private static func runMemory(args: [String]) {
        let store = SelfLearningStore()
        let action = args.first(where: { !$0.hasPrefix("--") }) ?? "stats"
        let jsonOutput = hasFlag("--json", in: args)

        switch action {
        case "reset":
            try? store.reset()
            print(jsonOutput ? "{\"ok\":true,\"reset\":true}" : "Zeus self-learning memory reset.")

        case "teach":
            let positional = args.filter { !$0.hasPrefix("--") && !isFlagValueArg($0, in: args) }
            guard positional.count >= 2 else {
                fputs("Usage: zeus memory teach \"<rule>\" [--app <bundleID>]\n", stderr)
                exit(2)
            }
            let rule = positional[1]
            let appScope = flagValue("--app", in: args)
            if let lesson = try? store.teachLesson(rule, appBundleID: appScope) {
                print("Learned rule [\(lesson.appBundleID ?? "global")]: \(lesson.rule)")
            }

        case "list":
            let mem = store.load()
            if jsonOutput {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                if let data = try? encoder.encode(mem), let str = String(data: data, encoding: .utf8) {
                    print(str)
                }
                return
            }
            print("Zeus Self-Learning Memory (\(mem.totalSessionsLearned) session(s) learned):")
            print("  Playbooks (\(mem.playbooks.count)):")
            for pb in mem.playbooks.prefix(15) {
                print("    • [\(pb.appName) | \(pb.successCount)ok/\(pb.failureCount)fail] \(pb.goalPattern)")
            }
            print("  UI Anchors (\(mem.uiAnchors.count)):")
            for a in mem.uiAnchors.prefix(15) {
                print("    • [\(a.appBundleID)] \"\(a.label)\" @(\(Int(a.normalizedX)),\(Int(a.normalizedY))) conf=\(Int((a.confidence * 100).rounded()))%")
            }
            print("  Lessons (\(mem.lessons.count)):")
            for l in mem.lessons.prefix(15) {
                print("    • [\(l.appBundleID ?? "global")] \(l.rule)")
            }

        default:
            let mem = store.load()
            if jsonOutput {
                let payload: [String: Any] = [
                    "totalSessionsLearned": mem.totalSessionsLearned,
                    "playbooks": mem.playbooks.count,
                    "uiAnchors": mem.uiAnchors.count,
                    "lessons": mem.lessons.count,
                    "updatedAtISO8601": mem.updatedAtISO8601,
                ]
                if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]),
                   let str = String(data: data, encoding: .utf8) {
                    print(str)
                }
                return
            }
            print("Zeus Memory Stats: \(mem.totalSessionsLearned) sessions learned | \(mem.playbooks.count) playbooks | \(mem.uiAnchors.count) UI anchors | \(mem.lessons.count) rules")
        }
    }

    private static func durationMs(since start: ContinuousClock.Instant) -> Double {
        let d = start.duration(to: .now)
        return Double(d.components.seconds) * 1000.0 + Double(d.components.attoseconds) / 1_000_000_000_000_000.0
    }

    private static func hasFlag(_ flag: String, in args: [String]) -> Bool {
        args.contains(flag) || args.contains { $0.hasPrefix("\(flag)=") }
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

    private static func isFlagValueArg(_ value: String, in args: [String]) -> Bool {
        let valuedFlags: Set<String> = [
            "--provider", "--model", "--mode", "--review", "--max-steps", "--limit",
            "--client", "--binary", "--app", "--engine", "--voice", "--rate", "--out",
        ]
        guard let idx = args.firstIndex(of: value), idx > 0 else { return false }
        return valuedFlags.contains(args[idx - 1])
    }

    private static func runSpeak(args: [String]) async {
        let positional = args.filter { !$0.hasPrefix("--") && !isFlagValueArg($0, in: args) }
        guard let text = positional.first, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            fputs("Usage: zeus speak \"<text>\" [--engine fish-s2|kokoro|chatterbox|fish-cloud|apple] [--voice af_heart] [--rate 1.05] [--out /path/to.wav] [--no-play]\n", stderr)
            exit(2)
        }

        let config = ConfigStore().load()
        let engine = parseVoiceEngineFlag(flagValue("--engine", in: args)) ?? config.voiceEngine
        let voice = flagValue("--voice", in: args) ?? config.voiceName
        let rate = flagValue("--rate", in: args).flatMap(Double.init) ?? config.voiceSpeechRate
        let outPath = flagValue("--out", in: args)
        let noPlay = args.contains("--no-play")

        let overallStart = ContinuousClock.now
        if let modelID = engine.hfModelID {
            let backend = LocalMLXVoiceBackend()
            var chunkURLs: [URL] = []
            var firstChunkMs: Double?
            do {
                let refAudio = config.voiceCustomReferenceAudioPath.isEmpty ? nil : config.voiceCustomReferenceAudioPath
                let refText = config.voiceCustomReferenceText.isEmpty ? nil : config.voiceCustomReferenceText
                for try await chunkURL in await backend.synthesizeStream(
                    modelID: modelID,
                    text: text,
                    voice: voice,
                    speed: rate,
                    refAudioPath: refAudio,
                    refText: refText,
                    stream: engine == .fishS2Local
                ) {
                    if firstChunkMs == nil {
                        firstChunkMs = durationMs(since: overallStart)
                    }
                    chunkURLs.append(chunkURL)
                }
            } catch {
                await backend.shutdown()
                fputs("Speech synthesis failed (\(engine.displayName)): \(error.localizedDescription)\n", stderr)
                exit(1)
            }
            await backend.shutdown()

            guard !chunkURLs.isEmpty else {
                fputs("Speech synthesis produced 0 audio chunks.\n", stderr)
                exit(1)
            }

            let targetURL: URL
            if let outPath, !outPath.isEmpty {
                targetURL = URL(fileURLWithPath: outPath)
                try? FileManager.default.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            } else {
                targetURL = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-speak-\(UUID().uuidString).wav")
            }

            do {
                try combineWAVChunks(chunkURLs, to: targetURL)
            } catch {
                fputs("Failed to write WAV output: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
            for url in chunkURLs where url != targetURL {
                try? FileManager.default.removeItem(at: url)
            }

            let totalMs = durationMs(since: overallStart)
            let attrs = (try? FileManager.default.attributesOfItem(atPath: targetURL.path)) ?? [:]
            let byteCount = (attrs[.size] as? NSNumber)?.intValue ?? 0
            print(String(
                format: "✓ %@ [voice=%@, chunks=%d, first_chunk=%.0fms, total=%.0fms, bytes=%d] -> %@",
                engine.displayName,
                voice,
                chunkURLs.count,
                firstChunkMs ?? totalMs,
                totalMs,
                byteCount,
                targetURL.path
            ))

            if !noPlay {
                playAudioFileSync(targetURL)
            }
            if outPath == nil {
                try? FileManager.default.removeItem(at: targetURL)
            }
            return
        }

        if engine == .fishStudioCloud {
            let cred = KeychainStore().resolveFishAudioAPIKey(allowKeychain: false)
            guard let apiKey = cred.apiKey, !apiKey.isEmpty else {
                fputs("Missing FISH_API_KEY / FISH_AUDIO_API_KEY environment variable for CLI Fish Studio Cloud TTS.\n", stderr)
                exit(1)
            }
            do {
                let refID = config.fishAudioVoiceID.isEmpty ? nil : config.fishAudioVoiceID
                let audioURL = try await FishAudioTTSClient().synthesize(
                    text: text,
                    apiKey: apiKey,
                    model: config.fishAudioModel,
                    referenceID: refID,
                    format: "mp3"
                )
                let finalURL: URL
                if let outPath, !outPath.isEmpty {
                    finalURL = URL(fileURLWithPath: outPath)
                    try? FileManager.default.removeItem(at: finalURL)
                    try FileManager.default.createDirectory(at: finalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try FileManager.default.moveItem(at: audioURL, to: finalURL)
                } else {
                    finalURL = audioURL
                }
                let totalMs = durationMs(since: overallStart)
                print(String(format: "✓ Fish Studio Cloud [%@, %.0fms] -> %@", config.fishAudioModel, totalMs, finalURL.path))
                if !noPlay {
                    playAudioFileSync(finalURL)
                }
                if outPath == nil {
                    try? FileManager.default.removeItem(at: finalURL)
                }
            } catch {
                fputs("Fish Studio Cloud TTS failed: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
            return
        }

        await MainActor.run {
            let speaker = VoiceSpeaker()
            speaker.speak(text, rate: Float(max(0.35, min(0.65, rate * 0.48))))
        }
        if !noPlay {
            try? await Task.sleep(for: .milliseconds(1600))
        }
        print("✓ Kokoro Neural Fallback spoken.")
    }

    private static func parseVoiceEngineFlag(_ raw: String?) -> VoiceEngineKind? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else {
            return nil
        }
        if let direct = VoiceEngineKind(rawValue: raw) {
            return direct
        }
        switch raw {
        case "fish-s2", "fish_s2", "s2", "s2-pro", "fish":
            return .fishS2Local
        case "kokoro", "kokoro-82m":
            return .kokoroLocal
        case "chatterbox", "cb":
            return .chatterboxLocal
        case "fish-cloud", "fish-studio", "cloud":
            return .fishStudioCloud
        case "fish-realtime", "realtime":
            return .fishRealtimeCloud
        case "apple", "system":
            return .systemApple
        default:
            return nil
        }
    }

    private static func combineWAVChunks(_ urls: [URL], to destination: URL) throws {
        guard let first = urls.first else { return }
        if urls.count == 1 {
            if first != destination {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.copyItem(at: first, to: destination)
            }
            return
        }

        let firstData = try Data(contentsOf: first)
        guard firstData.count > 44 else {
            try? FileManager.default.removeItem(at: destination)
            try firstData.write(to: destination, options: .atomic)
            return
        }

        var combinedPCM = Data()
        for url in urls {
            let data = try Data(contentsOf: url)
            if let dataMarker = "data".data(using: .ascii),
               let range = data.range(of: dataMarker),
               range.upperBound + 4 <= data.count {
                let pcmStart = range.upperBound + 4
                combinedPCM.append(data[pcmStart...])
            } else if data.count > 44 {
                combinedPCM.append(data.dropFirst(44))
            }
        }

        var header = firstData.prefix(44)
        var riffSize = UInt32(36 + combinedPCM.count).littleEndian
        header.replaceSubrange(4..<8, with: Data(bytes: &riffSize, count: 4))
        var dataSize = UInt32(combinedPCM.count).littleEndian
        header.replaceSubrange(40..<44, with: Data(bytes: &dataSize, count: 4))

        var merged = Data(header)
        merged.append(combinedPCM)
        try? FileManager.default.removeItem(at: destination)
        try merged.write(to: destination, options: .atomic)
    }

    private static func playAudioFileSync(_ url: URL) {
        let playerPath = "/usr/bin/afplay"
        guard FileManager.default.isExecutableFile(atPath: playerPath) else { return }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: playerPath)
        proc.arguments = [url.path]
        try? proc.run()
        proc.waitUntilExit()
    }

    private static func printUsage() {
        print("""
        Zeus \(zeusVersion) — Skydive-Grade macOS Desktop & Voice Agent (CLI + MCP)

        USAGE:
          zeus doctor [--json] [--ping] [--check-bundle] [--provider <p>] [--model <m>]
          zeus run "<goal>" [--provider deepseek|anthropic|openai|kimi|freellmapi|ollama|gemini|openrouter|chatgpt|claudecode|custom|demo] [--model <id>] [--mode act|guide] [--dry-run] [--fake] [--review safe|always|never|dry-run] [--max-steps N] [--yes]
          zeus speak "<text>" [--engine fish-s2|kokoro|chatterbox|fish-cloud|apple] [--voice af_heart] [--rate 1.05] [--out /path/to.wav] [--no-play]
          zeus demo [--mode act|guide]
          zeus mcp [--print-config] [--dry-run]
          zeus setup-mcp [--client claude|codex|cursor|opencode|generic] [--binary <path>]
          zeus audit [--limit N] [--json]
          zeus memory [stats|list|teach "<rule>" [--app <bundleID>]|reset] [--json]
          zeus bench [--live] [--trials N] [--json] [--grid|--no-grid] [--screenshot-capture]
          zeus benchmark-speed [--live] [--trials N] [--json] [--provider <p>] [--model <m>]
          zeus eval [--live] [--audio-hw] [--local-grounder] [--provider <p>] [--model <m>] [--json]
          zeus models [--provider <p>] [--all]
          zeus update [--check] [--install] [--json]
          zeus version
        """)
    }
}
