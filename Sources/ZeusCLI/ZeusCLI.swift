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

        // The browser starts this program itself, with the extension's address.
        if BrowserHost.isCalledByBrowser(args) { exit(BrowserHost.run(arguments: args)) }

        let rest = Array(args.dropFirst())
        switch subcommand {
        case "browser":
            exit(await BrowserCommand.run(args: rest, program: browserProgram, extensionFolder: browserExtensionFolder))
        case "vault":
            runVault(args: rest)
        case "mandate":
            runMandate(args: rest)
        case "mission":
            await runMission(args: rest)
        case "tools":
            await runTools(args: rest)
        case "mac":
            exit(NativeCommandLine.run(args: rest))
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
        case "notes":
            runNotes(args: rest)
        case "tasks":
            runTasks(args: rest)
        case "history":
            runHistory(args: rest)
        case "remote":
            await runRemote(args: rest)
        case "movie":
            await runMovie(args: rest)
        case "decide":
            await runDecide(args: rest)
        case "voice":
            await runVoice(args: rest)
        case "config":
            runConfig(args: rest)
        case "ink":
            await runInk(args: rest)
        case "helper":
            await runHelper(args: rest)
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

    /// The program that is running now, so that a browser never starts an older Zeus.
    private static var browserProgram: String {
        Bundle.main.executableURL?.resolvingSymlinksInPath().path ?? defaultInstalledCLIBinary
    }

    private static var browserExtensionFolder: String {
        let program = URL(fileURLWithPath: browserProgram)
        if program.path.contains(".app/Contents/") {
            return program.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/browser-extension").path
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("packaging/browser-extension").path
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
            config = config.using(prov)
        }
        if let modelStr = flagValue("--model", in: args) {
            config.model = modelStr
        }

        let keychain = KeychainStore()
        let cred = keychain.resolveCredential(for: config.provider, allowKeychain: true, allowInteractiveUI: false)
        let fishCred = keychain.resolveFishAudioAPIKey(allowKeychain: true, allowInteractiveUI: false)
        let freeLLMCred = keychain.resolveCredential(for: .freellmapi, allowKeychain: true, allowInteractiveUI: false)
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
        let shortcutConflicts = ShortcutConflictChecker.conflicts(
            voiceHotkey: config.voiceHotkey,
            commandHotkey: config.commandHotkey
        )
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

        let readyFallback: String?
        if config.provider.requiresAPIKey && !cred.isPresent {
            async let claudeReady = ClaudeCodeCLIClient.isAuthenticatedReady()
            async let codexReady = ChatGPTCodexCLIClient.isAuthenticatedReady()
            let (isClaudeReady, isCodexReady) = await (claudeReady, codexReady)
            if freeLLM.reachable && !freeLLM.models.isEmpty {
                readyFallback = "FreeLLMAPI"
            } else if isClaudeReady {
                readyFallback = "Claude Code CLI"
            } else if isCodexReady {
                readyFallback = "Codex CLI"
            } else if ollama.reachable, let visionModel = ollama.models.first(where: \.supportsVision) {
                readyFallback = "Ollama (\(visionModel.name))"
            } else {
                readyFallback = nil
            }
        } else {
            readyFallback = nil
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
            ready: problems.isEmpty,
            readyFallbackBackend: readyFallback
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
        if let readyFallback {
            print("  Zero-Key Ready:    \(readyFallback) (switch in Settings or pass --provider)")
        }
        print("  Mode / Safety:     \(config.interactionMode.displayName) / \(config.reviewMode.rawValue)")
        print("  Self-Learning:     \(config.selfLearningEnabled ? "enabled" : "disabled") (\(memSummary.playbooks.count) playbooks, \(memSummary.uiAnchors.count) anchors, \(memSummary.lessons.count) rules)")
        print("  Privacy Shield:    \(config.privacyBlackoutBundleIDs.count) blackout apps configured")
        print("  Screen Recording:  \(perms.screenRecording.rawValue) (\(perms.screenRecordingSettingsLabel))")
        print("  Accessibility:     \(perms.accessibility.rawValue) (\(perms.accessibilitySettingsLabel))")
        print("  Microphone:        \(perms.microphone.rawValue) (\(perms.microphoneSettingsLabel))")
        print("  Full Disk Access:  \(perms.fullDiskAccess.rawValue) (\(perms.fullDiskAccessSettingsLabel))")
        if shortcutConflicts.isEmpty {
            print("  Shortcut Conflicts: none (voice \(config.voiceHotkey), command \(config.commandHotkey))")
        } else {
            print("  Shortcut Conflicts: \(shortcutConflicts.count)")
            for conflict in shortcutConflicts {
                print("    • \(conflict.message)")
            }
        }
        if let helper = ZeusHelperClient().status(timeout: 0.6).map({ HelperAgentManager.addingRecovery(to: $0) }) {
            let borrowed = helper.borrowedShortcuts.isEmpty
                ? ""
                : " · borrowed \(helper.borrowedShortcuts.map(\.name).joined(separator: ", "))"
            print("  Shortcut Helper:   active (v\(helper.helperVersion), voice \(helper.registeredVoiceHotkey ?? "off"), command \(helper.registeredCommandHotkey ?? "off")\(borrowed))")
            if !helper.ok, let message = helper.message { print("    ⚠ \(message)") }
        } else {
            print("  Shortcut Helper:   not running (in-process hotkeys; Zeus registers the helper automatically)")
            if SystemShortcutBorrower().restoreFailed { print("    ⚠ \(SystemShortcutBorrower.restoreFailure)") }
        }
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
        var seen = Set<String>()
        var positional: [String] = []
        let valuedFlags: Set<String> = ["--provider", "--model", "--mode", "--review", "--max-steps"]
        var idx = 0
        while idx < args.count {
            let arg = args[idx]
            if arg.hasPrefix("--") {
                let flag: String
                let value: String
                if let eq = arg.firstIndex(of: "=") {
                    flag = String(arg[..<eq])
                    value = String(arg[arg.index(after: eq)...])
                } else {
                    flag = arg
                    if valuedFlags.contains(flag) {
                        value = idx + 1 < args.count ? args[idx + 1] : ""
                        idx += 1
                    } else {
                        value = ""
                    }
                }
                let valid: Bool
                switch flag {
                case "--provider": valid = ProviderKind(rawValue: value) != nil
                case "--model": valid = !value.isEmpty && !value.hasPrefix("--")
                case "--mode": valid = InteractionMode(rawValue: value) != nil
                case "--review": valid = ReviewMode(rawValue: value) != nil
                case "--max-steps": valid = (Int(value) ?? 0) > 0
                case "--max-spend": valid = (Double(value) ?? -1) >= 0
                case "--mandate": valid = !value.isEmpty && !value.hasPrefix("--")
                case "--timeout-minutes": valid = (Double(value) ?? -1) >= 0
                case "--fake", "--dry-run", "--yes", "--executor", "--unlimited": valid = !arg.contains("=")
                default: valid = false
                }
                guard valid, seen.insert(flag).inserted else {
                    fputs("Invalid or duplicate run option \(flag). No action taken.\n", stderr)
                    exit(2)
                }
            } else {
                positional.append(arg)
            }
            idx += 1
        }
        guard let goal = positional.first, !goal.isEmpty else {
            fputs("Usage: zeus run \"<goal>\" [options]\n", stderr)
            exit(2)
        }

        var config = ConfigStore().load()
        if let provStr = flagValue("--provider", in: args), let prov = ProviderKind(rawValue: provStr) {
            config = config.using(prov)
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
        if args.contains("--executor") {
            config.executorPolicyMode = true
            config.reviewMode = .never
            config.allowVaultAutofill = true
            config.autoFailoverOnRefusal = true
        }
        if args.contains("--unlimited") {
            config.unlimitedMissionLimits = true
        }
        if let spendStr = flagValue("--max-spend", in: args), let spend = Double(spendStr), spend >= 0 {
            config.maxAutoSpendUSD = spend
        }
        let longestTask: Double
        if let timeoutStr = flagValue("--timeout-minutes", in: args), let mins = Double(timeoutStr), mins >= 0 {
            longestTask = mins == 0 ? TaskLimits.unlimitedDuration : mins * 60.0
        } else {
            longestTask = config.unlimitedMissionLimits ? TaskLimits.unlimitedDuration : TaskLimits.longestTask
        }
        if let maxStr = flagValue("--max-steps", in: args), let maxVal = Int(maxStr), maxVal > 0 {
            let cap = config.executorPolicyMode ? TaskLimits.executorMostSteps : TaskLimits.mostSteps
            if maxVal > cap { FileHandle.standardError.write(Data("Zeus takes at most \(cap) steps for one task.\n".utf8)) }
            config.maxSteps = TaskLimits.steps(maxVal, executorMode: config.executorPolicyMode)
        }

        let explicitMode = flagValue("--mode", in: args) != nil
        let explicitReview = args.contains("--dry-run") || flagValue("--review", in: args) != nil
        let fake = args.contains("--fake") || config.provider == .demo
        let matchedWorkflow: SavedWorkflow? = (!fake && !explicitMode && !explicitReview)
            ? SavedWorkflowMatcher.match(goal: goal, in: config.workflows)?.workflow
            : nil
        let effectiveGoal: String
        if let workflow = matchedWorkflow {
            let effectiveMode = SavedWorkflowMatcher.resolvedMode(
                current: config.interactionMode,
                workflow: workflow,
                isExplicitTrigger: false
            )
            config.interactionMode = effectiveMode
            config.reviewMode = SavedWorkflowMatcher.resolvedReviewMode(
                current: config.reviewMode,
                workflow: workflow,
                effectiveMode: effectiveMode,
                isExplicitTrigger: false
            )
            config.fastCommandRoutingEnabled = false
            effectiveGoal = SavedWorkflowMatcher.effectiveGoal(for: workflow, userGoal: goal)
            print("⚡ Workflow: \(workflow.name) [\(config.interactionMode.rawValue)/\(config.reviewMode.rawValue)]")
        } else {
            effectiveGoal = goal
        }
        let autoAllow = args.contains("--yes")
        let capturer: ScreenCapturing = fake ? SyntheticScreenCapture() : ScreenCaptureKitDriver()
        let driver: DesktopInputDriver = (fake || config.reviewMode == .dryRun || config.interactionMode == .guide)
            ? DryRunInputDriver()
            : CoreGraphicsInputDriver(mouseSpeed: config.mouseSpeed)
        // A model named on the command line is the person's choice.
        if !fake, flagValue("--provider", in: args) == nil, flagValue("--model", in: args) == nil {
            let choice = ProviderFactory.choice(for: effectiveGoal, config: config)
            config = choice.config
            if let reason = choice.reason { print("Model: \(reason)") }
        }
        let planner = ProviderFactory.makeClient(config: config)

        let mandateStore = MandateStore()
        let activeMandate: MissionMandate?
        if let mandateID = flagValue("--mandate", in: args) {
            guard let found = mandateStore.mandate(id: mandateID), found.isActive() else {
                fputs("Mandate \"\(mandateID)\" was not found or is inactive.\n", stderr)
                exit(2)
            }
            activeMandate = found
            print("⚡ Mandate: \(found.title) [id: \(found.id)]")
        } else if !fake && config.autoMatchMandates, let matched = mandateStore.match(goal: effectiveGoal) {
            activeMandate = matched
            print("⚡ Mandate (matched): \(matched.title) [id: \(matched.id)]")
        } else {
            activeMandate = nil
        }
        let needsVault = config.allowVaultAutofill || activeMandate?.allows(.vaultFill) == true
        let session = AgentSession(
            goal: effectiveGoal,
            config: config,
            planner: planner,
            capturer: capturer,
            inputDriver: driver,
            longestTask: longestTask,
            blindVault: needsVault ? KeychainBlindVault() : nil,
            activeMandate: activeMandate,
            mandateStore: mandateStore,
            escalationPlannerProvider: fake ? nil : ProviderFactory.escalation(for: config),
            refusalFallbackProvider: fake ? nil : ProviderFactory.refusalFallback(for: config),
            modelResults: fake ? nil : ModelResultStore(),
            matchedWorkflowID: matchedWorkflow?.id,
            matchedWorkflowName: matchedWorkflow?.name
        )

        let loggerTask = Task {
            var headline: String?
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
                case let .outcome(outcome):
                    headline = outcome.headline
                case let .completed(summary):
                    print("✓ \(headline ?? "Done"): \(summary)")
                case let .failed(error):
                    fputs("✗ \(headline ?? "Failed"): \(error)\n", stderr)
                case let .stopped(reason):
                    print("■ \(headline ?? "Stopped"): \(reason)")
                default:
                    break
                }
            }
        }

        let result = await session.run(autoDenyConfirmations: !autoAllow)
        _ = await loggerTask.value
        // 1 failed, 2 not completed, 3 not confirmed, 4 stopped.
        if case .failure = result {
            exit(await session.lastOutcome?.exitCode ?? 1)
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
        var confirmation: MCPServer.TaskConfirmation?
        if args.contains("--interactive") {
            confirmation = { reason in
                // Keep stdio exclusively for JSON-RPC and avoid blocking Swift's cooperative pool.
                await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .userInitiated).async {
                        var response: CFOptionFlags = 0
                        let status = CFUserNotificationDisplayAlert(
                            45, CFOptionFlags(kCFUserNotificationCautionAlertLevel), nil, nil, nil,
                            "Zeus MCP • Review action" as CFString, reason as CFString,
                            "Deny" as CFString, "Allow Once" as CFString, nil, &response
                        )
                        continuation.resume(returning: status == 0 && response == CFOptionFlags(kCFUserNotificationAlternateResponse))
                    }
                }
            }
        }
        guard args.allSatisfy({ ["--dry-run", "--interactive"].contains($0) }) else {
            fputs("Invalid MCP option.\n", stderr)
            exit(2)
        }
        let server = MCPServer(dryRunByDefault: dryRun, taskConfirmation: confirmation)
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
        if args.contains("--prune") {
            let keep: Int
            if hasFlag("--keep", in: args) {
                guard let rawKeep = flagValue("--keep", in: args),
                      let parsed = Int(rawKeep),
                      parsed > 0 else {
                    fputs("Invalid --keep value. Expected a positive integer.\n", stderr)
                    exit(2)
                }
                keep = parsed
            } else {
                keep = 500
            }
            do {
                let result = try await AuditLogger().prune(keepLast: keep)
                if jsonOutput {
                    printUpdateJSON(["ok": true, "pruned": true, "before": result.before, "after": result.after])
                } else {
                    print("Pruned audit log: \(result.before) -> \(result.after) lines (kept newest \(keep)).")
                }
                return
            } catch {
                fputs("Failed to prune audit log: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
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

        case "suggestions":
            let suggestions = store.pendingWorkflowSuggestions(existingWorkflows: ConfigStore().load().workflows)
            if jsonOutput {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                if let data = try? encoder.encode(suggestions), let str = String(data: data, encoding: .utf8) {
                    print(str)
                }
                return
            }
            if suggestions.isEmpty {
                print("No workflow suggestions yet (tasks appear here after 2 clean successes).")
            } else {
                print("Suggested Workflows (\(suggestions.count)):")
                for s in suggestions {
                    print("  • \(s.name) [\(s.appName) · \(s.successCount)x ok] — \(s.steps.count) step(s)")
                }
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

    private static func runNotes(args: [String]) {
        let positional = args.filter { !$0.hasPrefix("--") && !isFlagValueArg($0, in: args) }
        let action = positional.first?.lowercased() ?? "list"
        let jsonOutput = hasFlag("--json", in: args)
        let store = NotesStore()
        do {
            switch action {
            case "list":
                let notes = store.list()
                if jsonOutput {
                    print(String(data: try JSONSerialization.data(withJSONObject: ["notes": notes], options: [.prettyPrinted, .sortedKeys]), encoding: .utf8) ?? "{}")
                } else if notes.isEmpty {
                    print("No notes yet. Create one with: zeus notes write notes.md \"text\"")
                } else {
                    for note in notes { print(note) }
                }

            case "read":
                let path = positional.count > 1 ? positional[1] : NotesStore.defaultNotePath
                if let content = store.read(path) {
                    print(content)
                } else {
                    fputs("Note not found: \(path)\n", stderr)
                    exit(1)
                }

            case "write":
                let path = positional.count > 2 ? positional[1] : NotesStore.defaultNotePath
                let content = positional.count > 2 ? positional.dropFirst(2).joined(separator: " ") : (positional.dropFirst().joined(separator: " "))
                let normalized = try store.write(path, content: content)
                print(jsonOutput ? "{\"ok\":true,\"path\":\"\(normalized)\"}" : "Wrote \(normalized) (\(content.utf8.count) bytes).")

            case "append":
                let path = positional.count > 2 ? positional[1] : NotesStore.defaultNotePath
                let text = positional.dropFirst(positional.count > 2 ? 2 : 1).joined(separator: " ")
                let normalized = try store.append(path, text: text)
                print("Appended to \(normalized).")

            case "delete":
                guard positional.count > 1 else {
                    fputs("Usage: zeus notes delete <path>\n", stderr)
                    exit(2)
                }
                try store.delete(positional[1])
                print("Deleted \(positional[1]).")

            default:
                fputs("Unknown notes action: \(action)\n", stderr)
                exit(2)
            }
        } catch {
            fputs("Notes error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func runTasks(args: [String]) {
        let positional = args.filter { !$0.hasPrefix("--") && !isFlagValueArg($0, in: args) }
        let action = positional.first?.lowercased() ?? "list"
        let jsonOutput = hasFlag("--json", in: args)
        let store = TaskQueueStore()
        do {
            switch action {
            case "list":
                let tasks = store.list()
                if jsonOutput {
                    let payload = tasks.map { ["id": $0.id.uuidString, "title": $0.title, "priority": String($0.priority), "status": $0.status.rawValue] }
                    print(String(data: try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]), encoding: .utf8) ?? "[]")
                } else if tasks.isEmpty {
                    print("Task queue is empty. Add one with: zeus tasks add \"title\" [--priority N]")
                } else {
                    for task in tasks {
                        print("[\(task.status.rawValue)] p\(task.priority) \(task.idPrefix)  \(task.title)")
                    }
                }

            case "add":
                guard positional.count > 1 else {
                    fputs("Usage: zeus tasks add \"<title>\" [--priority N] [--detail D]\n", stderr)
                    exit(2)
                }
                let priority = Int(flagValue("--priority", in: args) ?? "") ?? 0
                let task = try store.add(
                    title: positional[1],
                    detail: flagValue("--detail", in: args) ?? "",
                    priority: priority
                )
                print("Added task \(task.idPrefix): \(task.title) (priority \(task.priority))")

            case "next":
                if let task = store.next() {
                    print("[\(task.status.rawValue)] p\(task.priority) \(task.idPrefix)  \(task.title)")
                } else {
                    print("No queued tasks.")
                }

            case "activate":
                guard positional.count > 1 else { fputs("Usage: zeus tasks activate <id>\n", stderr); exit(2) }
                let task = try store.activate(positional[1])
                print("Activated \(task.idPrefix): \(task.title)")

            case "done", "complete":
                guard positional.count > 1 else { fputs("Usage: zeus tasks done <id>\n", stderr); exit(2) }
                let task = try store.complete(positional[1])
                print("Completed \(task.idPrefix): \(task.title)")

            case "priority":
                guard positional.count > 2, let priority = Int(positional[2]) else {
                    fputs("Usage: zeus tasks priority <id> <n>\n", stderr); exit(2)
                }
                let task = try store.setPriority(positional[1], priority: priority)
                print("Set \(task.idPrefix) priority to \(task.priority).")

            case "remove", "delete":
                guard positional.count > 1 else { fputs("Usage: zeus tasks remove <id>\n", stderr); exit(2) }
                try store.remove(positional[1])
                print("Removed \(positional[1]).")

            default:
                fputs("Unknown tasks action: \(action)\n", stderr)
                exit(2)
            }
        } catch {
            fputs("Tasks error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func runHistory(args: [String]) {
        let positional = args.filter { !$0.hasPrefix("--") && !isFlagValueArg($0, in: args) }
        let action = positional.first?.lowercased() ?? "recent"
        let jsonOutput = hasFlag("--json", in: args)
        let limit = Int(flagValue("--limit", in: args) ?? "") ?? 20
        let backend: HistoryBackendKind
        if let raw = flagValue("--backend", in: args)?.lowercased(), let parsed = HistoryBackendKind(rawValue: raw) {
            backend = parsed
        } else {
            backend = hasFlag("--sqlite", in: args) ? .sqlite : ConfigStore().load().historyBackend
        }
        let index = HistoryIndex(backend: backend)
        if action == "reindex" {
            do {
                let count = try index.reindex(force: true)
                if jsonOutput {
                    print("{\"ok\":true,\"indexed\":\(count),\"backend\":\"sqlite\"}")
                } else {
                    print("Indexed \(count) session(s) into SQLite history.")
                }
            } catch {
                fputs("Reindex failed: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
            return
        }
        if action == "transcript" || action == "replay" {
            guard positional.count > 1 else {
                fputs("Usage: zeus history transcript <sessionID> [--json]\n", stderr)
                exit(2)
            }
            do {
                let transcript = try index.transcript(sessionID: positional[1])
                if jsonOutput {
                    let steps: [[String: Any]] = transcript.steps.enumerated().map { offset, step in
                        [
                            "index": offset,
                            "step": step.step,
                            "action": step.actionSummary,
                            "risk": step.risk,
                            "verdict": step.verdict,
                            "logical_x": step.logicalX ?? NSNull(),
                            "logical_y": step.logicalY ?? NSNull(),
                            "frame_changed": step.frameChanged,
                            "latency_ms": step.latencyMs,
                        ] as [String: Any]
                    }
                    let payload: [String: Any] = [
                        "id": transcript.sessionID,
                        "goal": transcript.goal,
                        "outcome": transcript.outcome,
                        "steps": steps,
                    ]
                    print(String(data: (try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])) ?? Data(), encoding: .utf8) ?? "{}")
                } else {
                    print("Session \(transcript.sessionID): \(transcript.goal) [\(transcript.outcome)]")
                    for (offset, step) in transcript.steps.enumerated() {
                        print(String(format: "%02d [%@] %@ (%dms)", offset + 1, step.verdict, step.actionSummary, step.latencyMs))
                    }
                }
            } catch {
                fputs("Session not found: \(positional[1])\n", stderr)
                exit(1)
            }
            return
        }
        let sessions: [HistorySessionSummary]
        switch action {
        case "search":
            guard positional.count > 1 else { fputs("Usage: zeus history search \"<query>\"\n", stderr); exit(2) }
            sessions = index.search(positional[1], limit: limit)
        default:
            sessions = index.recent(limit: limit)
        }
        if jsonOutput {
            let payload: [[String: Any]] = sessions.map {
                [
                    "id": $0.id, "goal": $0.goal, "provider": $0.provider, "model": $0.model,
                    "outcome": $0.outcome, "steps": $0.stepCount, "final_summary": $0.finalSummary ?? "",
                ]
            }
            print(String(data: (try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])) ?? Data(), encoding: .utf8) ?? "[]")
            return
        }
        if sessions.isEmpty {
            print("No session history yet.")
            return
        }
        for s in sessions {
            print("[\(s.outcome)] \(s.id)  \(s.goal)  (\(s.stepCount) steps, \(s.provider)/\(s.model))")
        }
    }

    private static func runInk(args: [String]) async {
        let jsonOutput = hasFlag("--json", in: args)
        let send = hasFlag("--send", in: args)
        let clearFirst = hasFlag("--clear", in: args)
        let raw = args.filter { !$0.hasPrefix("--") }.joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty || clearFirst else {
            fputs("Usage: zeus ink \"<Skydive Ink DSL lines>\" [--send] [--clear] [--json]\n", stderr)
            exit(2)
        }
        var commands: [InkCommand] = []
        if clearFirst { commands.append(.clear) }
        var invalid: [String] = []
        for rawLine in raw.split(whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if let command = InkDSLParser.parse(line: line) {
                commands.append(command)
            } else {
                invalid.append(line)
            }
        }
        guard invalid.isEmpty, !commands.isEmpty else {
            fputs("Invalid ink command(s): \(invalid.joined(separator: " | "))\n", stderr)
            exit(2)
        }
        var delivered = false
        var activeItems: Int?
        var note: String?
        if send {
            let client = OverlayIPCClient()
            let delivery = await client.send(.ink(commands))
            delivered = delivery.delivered
            activeItems = delivery.ack?.activeAnnotationCount
            note = delivery.note
        }
        if jsonOutput {
            var payload: [String: Any] = [
                "ok": true,
                "parsed": commands.count,
                "commands": commands.map(\.summary),
                "sent": send,
                "deliveredToOverlay": delivered,
            ]
            if let activeItems { payload["activeInkItems"] = activeItems }
            if let note { payload["note"] = note }
            print(String(data: (try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])) ?? Data(), encoding: .utf8) ?? "{}")
        } else {
            for command in commands {
                print(command.summary)
            }
            if send {
                print(delivered ? "Delivered to running Zeus overlay." : "Zeus overlay not running (commands parsed only).")
            }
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
            "--provider", "--model", "--mode", "--review", "--max-steps", "--max-spend", "--mandate", "--timeout-minutes",
            "--criteria", "--currency", "--allow", "--expires-hours", "--value", "--limit",
            "--goal", "--watch-mail-query", "--watch-mail-sender", "--phase", "--note", "--interval-seconds",
            "--input", "--cwd", "--timeout",
            "--client", "--binary", "--app", "--engine", "--voice", "--rate", "--out",
            "--port", "--scale", "--fps", "--codec", "--session", "--audio",
            "--seconds-per-step", "--threshold", "--ollama-model", "--priority",
            "--detail", "--backend",
        ]
        guard let idx = args.firstIndex(of: value), idx > 0 else { return false }
        return valuedFlags.contains(args[idx - 1])
    }

    private static func runSpeak(args: [String]) async {
        let positional = args.filter { !$0.hasPrefix("--") && !isFlagValueArg($0, in: args) }
        guard let text = positional.first, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            fputs("Usage: zeus speak \"<text>\" [--engine fish-s2|kokoro|chatterbox|fish-cloud] [--voice af_heart] [--rate 1.05] [--out /path/to.wav] [--no-play]\n", stderr)
            exit(2)
        }

        let config = ConfigStore().load()
        let engine = parseVoiceEngineFlag(flagValue("--engine", in: args)) ?? config.voiceEngine
        if engine == .systemApple {
            fputs("Note: Apple system voice is no longer supported; using local Kokoro neural voice instead.\n", stderr)
        }
        let voice = flagValue("--voice", in: args) ?? config.voiceName
        let rate = flagValue("--rate", in: args).flatMap(Double.init) ?? config.voiceSpeechRate
        let outPath = flagValue("--out", in: args)
        let noPlay = args.contains("--no-play")

        let overallStart = ContinuousClock.now
        if let modelID = (engine == .systemApple ? VoiceEngineKind.kokoroLocal : engine).hfModelID {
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

        fputs("Selected engine does not support CLI synthesis. Select a configured neural voice engine.\n", stderr)
        exit(2)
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
        guard FileManager.default.isExecutableFile(atPath: playerPath) else { exit(1) }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: playerPath)
        proc.arguments = [url.path]
        do { try proc.run() } catch {
            fputs("Playback failed: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
        proc.waitUntilExit()
        if proc.terminationStatus != 0 { exit(1) }
    }

    // MARK: - Helper XPC Agent

    private static func runHelper(args: [String]) async {
        let action = (args.first ?? "status").lowercased()
        let jsonOutput = args.contains("--json")
            let client = ZeusHelperClient()

        switch action {
        case "status", "ping":
            let response = action == "ping" ? client.ping() : client.status().map { HelperAgentManager.addingRecovery(to: $0) }
            if jsonOutput {
                if let response, let data = response.encoded(),
                   let text = String(data: data, encoding: .utf8) {
                    print(text)
                } else {
                    print("{\"ok\":false,\"message\":\"\(HelperAgentManager.noAnswer().message ?? "helper not reachable")\"}")
                }
            } else if let response {
                print("ZeusHelper v\(response.helperVersion) — \(response.ok ? "active" : "error")")
                print("  Service:            \(ZeusHelperConstants.machServiceName)")
                print("  Voice Hotkey:       \(response.registeredVoiceHotkey ?? "off")")
                print("  Command Hotkey:     \(response.registeredCommandHotkey ?? "off")")
                if response.borrowedShortcuts.isEmpty {
                    print("  Borrowed Shortcuts: none")
                } else {
                    print("  Borrowed Shortcuts: \(response.borrowedShortcuts.count)")
                    for item in response.borrowedShortcuts {
                        print("    • \(item.name) (\(item.shortcut)) [symbol #\(item.symbolID)]")
                    }
                }
                if !response.conflicts.isEmpty {
                    print("  Conflicts:")
                    for conflict in response.conflicts {
                        print("    • \(conflict.message)")
                    }
                }
                if let message = response.message {
                    print("  Note:               \(message)")
                }
            } else {
                print("ZeusHelper is not reachable on \(ZeusHelperConstants.machServiceName).")
                print(HelperAgentStatus(serviceState: HelperAgentManager.serviceState(), reachable: false).summaryText)
                print("Open Zeus or run `zeus helper sync` to start it again.")
                if SystemShortcutBorrower().restoreFailed { print("  Note:               \(SystemShortcutBorrower.restoreFailure)") }
            }

        case "sync":
            let config = ConfigStore().load()
            let borrow: Bool
            if args.contains("--no-borrow") {
                borrow = false
            } else if args.contains("--borrow") {
                borrow = true
            } else {
                borrow = config.borrowSystemShortcuts
            }
            let request = HelperSyncRequest(
                voiceHotkey: config.voiceHotkey,
                commandHotkey: config.commandHotkey,
                borrowSystemConflicts: borrow
            )
            func reportSync(_ response: HelperResponse) {
                if jsonOutput, let data = response.encoded() {
                    print(String(decoding: data, as: UTF8.self))
                } else if response.ok {
                    print("Synced helper: voice \(response.registeredVoiceHotkey ?? "off"), command \(response.registeredCommandHotkey ?? "off"), borrowed \(response.borrowedShortcuts.count)")
                    if let message = response.message { print("  \(message)") }
                } else {
                    print(response.message ?? "Shortcut sync failed.")
                }
                if !response.ok { exit(1) }
            }
            if let response = client.sync(request) {
                reportSync(response)
            } else {
                // First run: register the embedded agent from the host app bundle if possible.
                let status = HelperAgentManager.syncShortcuts(
                    voiceHotkey: request.voiceHotkey,
                    commandHotkey: request.commandHotkey,
                    borrowSystemConflicts: borrow
                )
                if status.reachable, let response = client.sync(request) {
                    reportSync(response)
                } else {
                    print(jsonOutput ? "{\"ok\":false,\"message\":\"helper not reachable\"}" : status.summaryText)
                    exit(1)
                }
            }

        case "restore":
            let response = client.restoreBorrowed()
            let local = response == nil
                ? HelperAgentManager.restoreLocally(defaults: UserDefaults(suiteName: ZeusHelperConstants.sharedDefaultsSuite),
                                                    borrower: SystemShortcutBorrower())
                : []
            guard let locallyRestored = local, response?.ok != false else {
                let failure = response ?? HelperResponse.failure(SystemShortcutBorrower.restoreFailure)
                if jsonOutput, let data = failure.encoded() {
                    print(String(decoding: data, as: UTF8.self))
                } else {
                    print(failure.message ?? SystemShortcutBorrower.restoreFailure)
                }
                exit(1)
            }
            if jsonOutput {
                if let response, let data = response.encoded(), let text = String(data: data, encoding: .utf8) {
                    print(text)
                } else {
                    print("{\"ok\":true,\"restored\":\(locallyRestored.count)}")
                }
            } else if let response {
                print(response.message ?? "Borrowed shortcuts restored")
                print("  Borrowed remaining: \(response.borrowedShortcuts.count)")
            } else if locallyRestored.isEmpty {
                print("No borrowed shortcuts to restore (helper not running).")
            } else {
                print("Restored \(locallyRestored.count) borrowed shortcut(s) locally (helper not running).")
            }

        case "unregister":
            if let error = HelperAgentManager.unregister() {
                print(error)
                exit(1)
            } else {
                print("ZeusHelper unregistered; borrowed shortcuts restored.")
            }

        default:
            print("Usage: zeus helper [status|ping|sync [--borrow|--no-borrow]|restore|unregister] [--json]")
        }
    }

    private static func printUsage() {
        print("""
        Zeus \(zeusVersion) — Skydive-Grade macOS Desktop & Voice Agent (CLI + MCP)

        USAGE:
          zeus doctor [--json] [--ping] [--check-bundle] [--provider <p>] [--model <m>]
          zeus run "<goal>" [--provider deepseek|anthropic|openai|kimi|freellmapi|ollama|gemini|openrouter|chatgpt|claudecode|openuncensored|venice|custom|demo] [--model <id>] [--mode act|guide] [--dry-run] [--fake] [--review safe|always|never|dry-run] [--executor] [--mandate <id>] [--unlimited] [--timeout-minutes N] [--max-spend N] [--max-steps N] [--yes]
          zeus mandate [list|add "<title>" [--criteria "<text>"] [--max-spend N] [--currency USD] [--allow browse,email,...] [--expires-hours N]|pause <id>|resume <id>|delete <id>] [--json]
          zeus mission [list [--active]|create "<title>" --goal "<goal>" [--mandate <id>] [--watch-mail-query "<q>"] [--watch-mail-sender "<s>"] [--phase searching]|show <id>|step <id> [--fake]|tick [--daemon] [--interval-seconds N] [--fake]|phase <id> <phase> [--note "<text>"]|delete <id>] [--json]
          zeus tools [list|add-mcp <name> <command> [args...]|remove-mcp <name>|run <shell|t3|mcp|shortcut|applescript> "<target>" [--input "<text>"] [--cwd "<dir>"] [--timeout N]] [--json]
          zeus vault [list|set <slot> [--value <secret>]|delete <slot>]     (blind Keychain vault for protected web fields)
          zeus speak "<text>" [--engine fish-s2|kokoro|chatterbox|fish-cloud|apple] [--voice af_heart] [--rate 1.05] [--out /path/to.wav] [--no-play]
          zeus voice [fish-status|fish-voices|fish-setup] [--voice <id>] [--json]
          zeus demo [--mode act|guide]
          zeus mcp [--print-config] [--dry-run] [--interactive]
          zeus setup-mcp [--client claude|codex|cursor|opencode|generic] [--binary <path>]
          zeus audit [--limit N] [--prune [--keep N]] [--json]
          zeus memory [stats|list|suggestions|teach "<rule>" [--app <bundleID>]|reset] [--json]
          zeus notes [list|read [path]|write [path] <text>|append [path] <text>|delete <path>] [--json]
          zeus tasks [list|add "<title>" [--priority N]|next|activate <id>|done <id>|remove <id>|priority <id> <n>] [--json]
          zeus history [recent|search "<query>"|transcript <sessionID>] [--limit N] [--json]
          zeus history reindex [--json]        (index JSONL transcripts into SQLite)
          zeus remote [status|serve] [--port N] [--scale N] [--fps N] [--codec jpeg|h264|hevc] [--lan] [--no-pairing] [--no-input] [--json]
          zeus movie [export] [<sessionID>] [--out <path.mov>] [--audio <audio file>] [--json]
          zeus decide "<transcript>" [--running] [--pending] [--threshold 0.55] [--ollama] [--ollama-model <id>] [--decision2] [--json]
          zeus config [show|instructions "<text>"|instructions --clear|history-backend jsonl|sqlite] [--json]
          zeus ink "<circle/line/box/polyline/arc/platter/label/text1/pen1..7/eraser/bg/selection/up/clear lines>" [--send] [--clear] [--json]
          zeus helper [status|ping|sync [--borrow|--no-borrow]|restore|unregister] [--json]
          zeus bench [--live] [--trials N] [--json] [--grid|--no-grid] [--screenshot-capture]
          zeus benchmark-speed [--live] [--trials N] [--json] [--provider <p>] [--model <m>]
          zeus eval [--live] [--executor] [--audio-hw] [--local-grounder] [--speaker-to-mic] [--provider <p>] [--model <m>] [--json]
          zeus mac [status]                             (calendar, contacts, drafts, files and documents without a window)
          zeus browser [status|install [<browser>] [--all-sites]|tabs|uninstall]     (work inside web pages, in the background)
          zeus models [--provider <p>] [--all]
          zeus update [--check] [--install] [--json]
          zeus version
        """)
    }

    // MARK: - Persistent Missions & Tool Orchestrator

    private static func runMission(args: [String]) async {
        let store: SQLiteMissionStore
        do {
            store = try SQLiteMissionStore()
        } catch {
            fputs("Failed to open mission store: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
        let jsonOutput = hasFlag("--json", in: args)
        let positional = args.filter { !$0.hasPrefix("--") && !isFlagValueArg($0, in: args) }
        let action = positional.first?.lowercased() ?? "list"
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601

        switch action {
        case "list":
            let missions = store.list(activeOnly: hasFlag("--active", in: args))
            if jsonOutput {
                print(String(decoding: (try? encoder.encode(missions)) ?? Data("[]".utf8), as: UTF8.self))
            } else if missions.isEmpty {
                print("No missions found.")
            } else {
                for m in missions {
                    print("[\(m.phase.rawValue)] \(m.id) — \(m.title) (runs: \(m.sessionsRun))")
                }
            }
        case "create":
            guard positional.count >= 2, let goal = flagValue("--goal", in: args), !goal.isEmpty else {
                fputs("Usage: zeus mission create \"<title>\" --goal \"<goal>\" [--mandate <id>] [--watch-mail-query \"<q>\"] [--watch-mail-sender \"<s>\"] [--phase searching]\n", stderr)
                exit(2)
            }
            let phase = flagValue("--phase", in: args).flatMap(MissionPhase.init(rawValue:)) ?? .searching
            let mission = MissionRecord(
                title: positional[1],
                goal: goal,
                mandateID: flagValue("--mandate", in: args),
                phase: phase,
                watchMailQuery: flagValue("--watch-mail-query", in: args),
                watchMailSender: flagValue("--watch-mail-sender", in: args),
                history: [MissionEvent(phase: phase, kind: "created", summary: "Mission created.")]
            )
            do {
                try store.create(mission)
                if jsonOutput {
                    print(String(decoding: (try? encoder.encode(mission)) ?? Data("{}".utf8), as: UTF8.self))
                } else {
                    print("Created mission \(mission.id): \(mission.title) [\(mission.phase.rawValue)]")
                }
            } catch {
                fputs("Failed to create mission: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        case "show":
            guard positional.count >= 2, let mission = store.get(id: positional[1]) else {
                fputs("Mission not found.\n", stderr)
                exit(1)
            }
            if jsonOutput {
                print(String(decoding: (try? encoder.encode(mission)) ?? Data("{}".utf8), as: UTF8.self))
            } else {
                print("\(mission.title) [\(mission.phase.rawValue)] id=\(mission.id)")
                print("Goal: \(mission.goal)")
                if let mid = mission.mandateID { print("Mandate: \(mid)") }
                if !mission.notes.isEmpty { print("Notes: \(mission.notes)") }
                print("Sessions run: \(mission.sessionsRun) | Events: \(mission.history.count)")
                for event in mission.history {
                    print("  - [\(event.phase.rawValue)] \(event.kind): \(event.summary)")
                }
            }
        case "step":
            guard positional.count >= 2 else { fputs("Usage: zeus mission step <id> [--fake] [--json]\n", stderr); exit(2) }
            let config = ConfigStore().load()
            let fake = hasFlag("--fake", in: args)
            let runner = MissionRunner(store: store, sessionLauncher: MissionRunner.defaultSessionLauncher(config: config, fake: fake))
            guard let result = await runner.runMission(id: positional[1]) else {
                fputs("Mission not found or inactive.\n", stderr)
                exit(1)
            }
            if jsonOutput {
                print(String(decoding: (try? encoder.encode(result)) ?? Data("{}".utf8), as: UTF8.self))
            } else {
                print("[\(result.previousPhase.rawValue) -> \(result.newPhase.rawValue)] ran=\(result.ranSession) mail=\(result.newMailCount): \(result.summary)")
            }
        case "tick":
            let config = ConfigStore().load()
            let fake = hasFlag("--fake", in: args)
            let daemon = hasFlag("--daemon", in: args)
            let interval = max(10, flagValue("--interval-seconds", in: args).flatMap(Double.init) ?? 300)
            let runner = MissionRunner(store: store, mailPollIntervalSeconds: interval, sessionLauncher: MissionRunner.defaultSessionLauncher(config: config, fake: fake))
            repeat {
                let results = await runner.tick()
                if jsonOutput {
                    print(String(decoding: (try? encoder.encode(results)) ?? Data("[]".utf8), as: UTF8.self))
                } else {
                    print("Tick processed \(results.count) mission(s).")
                    for r in results { print("  \(r.missionID): \(r.previousPhase.rawValue) -> \(r.newPhase.rawValue) (ran=\(r.ranSession), mail=\(r.newMailCount))") }
                }
                if daemon { try? await Task.sleep(for: .seconds(interval)) }
            } while daemon && !Task.isCancelled
        case "phase":
            guard positional.count >= 3, let phase = MissionPhase(rawValue: positional[2]) else {
                fputs("Usage: zeus mission phase <id> <\(MissionPhase.allCases.map(\.rawValue).joined(separator: "|"))> [--note \"<text>\"]\n", stderr)
                exit(2)
            }
            let note = flagValue("--note", in: args) ?? "Updated via CLI."
            do {
                guard let updated = try store.transition(id: positional[1], to: phase, note: note) else {
                    fputs("Mission not found.\n", stderr)
                    exit(1)
                }
                print("Mission \(updated.id) transitioned to \(updated.phase.rawValue).")
            } catch {
                fputs("Failed: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        case "delete", "rm":
            guard positional.count >= 2 else { fputs("Usage: zeus mission delete <id>\n", stderr); exit(2) }
            do {
                guard try store.remove(id: positional[1]) else { fputs("Mission not found.\n", stderr); exit(1) }
                print("Deleted mission \(positional[1]).")
            } catch {
                fputs("Failed: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        default:
            fputs("Usage: zeus mission [list|create|show|step|tick|phase|delete] [--json]\n", stderr)
            exit(2)
        }
    }

    private static func runTools(args: [String]) async {
        let registry = MCPClientRegistry()
        let jsonOutput = hasFlag("--json", in: args)
        let action = args.first?.lowercased() ?? "list"
        let rest = Array(args.dropFirst())
        switch action {
        case "list":
            let servers = registry.list()
            if jsonOutput {
                let payload: [String: Any] = [
                    "kinds": OrchestrateCommand.Kind.allCases.map(\.rawValue),
                    "mcp_servers": servers.map { ["name": $0.name, "command": $0.command, "args": $0.args] },
                ]
                let data = (try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])) ?? Data("{}".utf8)
                print(String(decoding: data, as: UTF8.self))
            } else {
                print("Orchestrator kinds: \(OrchestrateCommand.Kind.allCases.map(\.rawValue).joined(separator: ", "))")
                if servers.isEmpty {
                    print("Registered MCP servers: none")
                } else {
                    for s in servers { print("  - \(s.name): \(s.command) \(s.args.joined(separator: " "))") }
                }
            }
        case "add-mcp":
            guard rest.count >= 2 else {
                fputs("Usage: zeus tools add-mcp <name> <command> [args...]\n", stderr)
                exit(2)
            }
            let entry = MCPServerEntry(name: rest[0], command: rest[1], args: Array(rest.dropFirst(2)))
            do {
                try registry.save(entry)
                print("Registered MCP server \"\(entry.name)\".")
            } catch {
                fputs("Failed: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        case "remove-mcp":
            guard let name = rest.first else {
                fputs("Usage: zeus tools remove-mcp <name>\n", stderr)
                exit(2)
            }
            do {
                guard try registry.remove(named: name) else { fputs("MCP server not found.\n", stderr); exit(1) }
                print("Removed MCP server \"\(name)\".")
            } catch {
                fputs("Failed: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        case "run":
            let positional = rest.filter { !$0.hasPrefix("--") && !isFlagValueArg($0, in: rest) }
            guard positional.count >= 2,
                  let command = OrchestrateCommand(
                      kind: positional[0],
                      target: positional[1],
                      input: flagValue("--input", in: rest),
                      cwd: flagValue("--cwd", in: rest),
                      timeoutSeconds: flagValue("--timeout", in: rest).flatMap(Int.init)
                  ) else {
                fputs("Usage: zeus tools run <shell|t3|mcp|shortcut|applescript> \"<target>\" [--input \"<text>\"] [--cwd \"<dir>\"] [--timeout N]\n", stderr)
                exit(2)
            }
            let result = await LocalToolOrchestrator(mcpRegistry: registry).execute(command)
            if jsonOutput {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                print(String(decoding: (try? encoder.encode(result)) ?? Data("{}".utf8), as: UTF8.self))
            } else {
                if !result.output.isEmpty { print(result.output) }
                if let err = result.error, !err.isEmpty { fputs("\(err)\n", stderr) }
            }
            exit(result.ok ? 0 : (result.exitCode == 0 ? 1 : result.exitCode))
        default:
            fputs("Usage: zeus tools [list|add-mcp|remove-mcp|run] [--json]\n", stderr)
            exit(2)
        }
    }

    // MARK: - Mandates

    private static func runMandate(args: [String]) {
        let store = MandateStore()
        let jsonOutput = hasFlag("--json", in: args)
        let positional = args.filter { !$0.hasPrefix("--") && !isFlagValueArg($0, in: args) }
        let action = positional.first?.lowercased() ?? "list"
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601

        switch action {
        case "list":
            let all = store.list()
            if jsonOutput {
                print(String(decoding: (try? encoder.encode(all)) ?? Data("[]".utf8), as: UTF8.self))
            } else if all.isEmpty {
                print("No mandates configured.")
            } else {
                for m in all {
                    let budget = m.maxSpend > 0 ? String(format: "%.2f/%.2f %@", m.remainingBudget, m.maxSpend, m.currency) : "unlimited"
                    let caps = m.allowedCapabilities.map(\.rawValue).sorted().joined(separator: ",")
                    print("\(m.isActive() ? "[active]" : "[paused]") \(m.id) — \(m.title) | budget: \(budget) | allow: \(caps)")
                }
            }
        case "add":
            guard positional.count >= 2, !positional[1].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                fputs("Usage: zeus mandate add \"<title>\" [--criteria \"<text>\"] [--max-spend N] [--currency USD] [--allow browse,email,...] [--expires-hours N]\n", stderr)
                exit(2)
            }
            let title = positional[1]
            let criteria = flagValue("--criteria", in: args) ?? ""
            let maxSpend = flagValue("--max-spend", in: args).flatMap(Double.init) ?? 0
            let currency = flagValue("--currency", in: args) ?? "USD"
            let allowed: Set<MandateCapability>
            if let allowRaw = flagValue("--allow", in: args) {
                let parsed = allowRaw.split(separator: ",").compactMap { MandateCapability(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) }
                guard !parsed.isEmpty else {
                    fputs("Invalid --allow capabilities. Valid: \(MandateCapability.allCases.map(\.rawValue).joined(separator: ","))\n", stderr)
                    exit(2)
                }
                allowed = Set(parsed)
            } else {
                allowed = MandateCapability.allFullAutonomy
            }
            let expiresAt = flagValue("--expires-hours", in: args).flatMap(Double.init).map { Date().addingTimeInterval($0 * 3600) }
            let mandate = MissionMandate(title: title, criteria: criteria, maxSpend: maxSpend, currency: currency, allowedCapabilities: allowed, expiresAt: expiresAt)
            do {
                try store.save(mandate)
                if jsonOutput {
                    print(String(decoding: (try? encoder.encode(mandate)) ?? Data("{}".utf8), as: UTF8.self))
                } else {
                    print("Created mandate \(mandate.id): \(mandate.title)")
                }
            } catch {
                fputs("Failed to save mandate: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        case "pause":
            guard positional.count >= 2 else { fputs("Usage: zeus mandate pause <id>\n", stderr); exit(2) }
            do {
                guard try store.setActive(id: positional[1], active: false) else { fputs("Mandate not found.\n", stderr); exit(1) }
                print("Paused mandate \(positional[1]).")
            } catch { fputs("Failed: \(error.localizedDescription)\n", stderr); exit(1) }
        case "resume":
            guard positional.count >= 2 else { fputs("Usage: zeus mandate resume <id>\n", stderr); exit(2) }
            do {
                guard try store.setActive(id: positional[1], active: true) else { fputs("Mandate not found.\n", stderr); exit(1) }
                print("Resumed mandate \(positional[1]).")
            } catch { fputs("Failed: \(error.localizedDescription)\n", stderr); exit(1) }
        case "delete", "rm":
            guard positional.count >= 2 else { fputs("Usage: zeus mandate delete <id>\n", stderr); exit(2) }
            do {
                guard try store.remove(id: positional[1]) else { fputs("Mandate not found.\n", stderr); exit(1) }
                print("Deleted mandate \(positional[1]).")
            } catch { fputs("Failed: \(error.localizedDescription)\n", stderr); exit(1) }
        default:
            fputs("Usage: zeus mandate [list|add \"<title>\"|pause <id>|resume <id>|delete <id>] [--json]\n", stderr)
            exit(2)
        }
    }

    // MARK: - Blind Vault

    private static func runVault(args: [String]) {
        let vault = KeychainBlindVault()
        let action = args.first?.lowercased() ?? "list"
        let rest = Array(args.dropFirst())
        switch action {
        case "list":
            let slots = vault.availableSlots()
            if slots.isEmpty {
                print("No blind vault slots configured.")
            } else {
                for slot in slots { print(slot) }
            }
        case "set":
            guard let slot = rest.first, BlindVaultSlot.isValid(slot) else {
                fputs("Usage: zeus vault set <slot> [--value <secret>]\n", stderr)
                exit(2)
            }
            let value: String
            if let explicit = flagValue("--value", in: rest) {
                value = explicit
            } else if isatty(STDIN_FILENO) != 0 {
                guard let cstr = getpass("Secret value for \(slot): ") else {
                    fputs("No value entered.\n", stderr)
                    exit(2)
                }
                value = String(cString: cstr)
            } else {
                let raw = FileHandle.standardInput.readDataToEndOfFile()
                value = String(data: raw, encoding: .utf8)?.trimmingCharacters(in: .newlines) ?? ""
            }
            guard !value.isEmpty else {
                fputs("Secret value cannot be empty.\n", stderr)
                exit(2)
            }
            do {
                try vault.set(slot: slot, value: value)
                print("Saved blind vault slot \"\(slot)\" in Keychain.")
            } catch {
                fputs("Failed to save vault slot: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        case "delete", "rm":
            guard let slot = rest.first, BlindVaultSlot.isValid(slot) else {
                fputs("Usage: zeus vault delete <slot>\n", stderr)
                exit(2)
            }
            do {
                try vault.delete(slot: slot)
                print("Removed blind vault slot \"\(slot)\".")
            } catch {
                fputs("Failed to delete vault slot: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        default:
            fputs("Usage: zeus vault [list|set <slot> [--value <secret>]|delete <slot>]\n", stderr)
            exit(2)
        }
    }

    // MARK: - Remote Desktop, Movie Export, Decision Model, Config

    private static func runRemote(args: [String]) async {
        let positional = args.filter { !$0.hasPrefix("--") && !isFlagValueArg($0, in: args) }
        let action = positional.first?.lowercased() ?? "status"
        let jsonOutput = hasFlag("--json", in: args)
        let config = ConfigStore().load()
        var remote = config.remoteDesktop

        switch action {
        case "serve", "start":
            if let port = flagValue("--port", in: args).flatMap(UInt16.init) { remote.port = port }
            if let scale = flagValue("--scale", in: args).flatMap(Int.init) { remote.remoteScale = scale }
            if let fps = flagValue("--fps", in: args).flatMap(Int.init) { remote.fps = fps }
            if let rawCodec = flagValue("--codec", in: args)?.lowercased(), let codec = RemoteVideoCodec(rawValue: rawCodec) {
                remote.codec = codec
            }
            if hasFlag("--no-pairing", in: args) { remote.requirePairing = false }
            if hasFlag("--no-input", in: args) { remote.allowRemoteInput = false }
            if hasFlag("--lan", in: args) { remote.allowLAN = true }
            remote.enabled = true

            let stream = LiveScreenStream(ringCapacity: 4)
            try? await stream.start(
                maxDimension: max(1280, remote.remoteScale),
                blackoutBundleIDs: config.privacyBlackoutBundleIDs,
                frameRate: max(12, remote.fps),
                compressionQuality: 0.7,
                incognitoShieldEnabled: config.incognitoShieldEnabled
            )
            let session = RemoteDesktopSession(
                configuration: remote,
                capturer: stream,
                inputDriver: RemoteDesktopInputDriver(
                    geometryProvider: { ScreenCaptureKitDriver.currentPrimaryGeometry() },
                    contextProvider: { AccessibilityInspector.captureWindowContext() },
                    interactionMode: config.interactionMode,
                    reviewMode: config.reviewMode,
                    allowDestructiveInNeverMode: config.allowDestructiveInNeverMode,
                    executorPolicyMode: config.executorPolicyMode,
                    maxAutoSpendUSD: config.maxAutoSpendUSD,
                    privacyBlackoutBundleIDs: config.privacyBlackoutBundleIDs,
                    incognitoShieldEnabled: config.incognitoShieldEnabled,
                    auditLogger: AuditLogger(),
                    sessionID: "cli-remote"
                ),
                blackoutBundleIDs: config.privacyBlackoutBundleIDs,
                incognitoShieldEnabled: config.incognitoShieldEnabled
            )
            do {
                let info = try await session.start()
                if jsonOutput {
                    let payload: [String: Any] = [
                        "ok": true,
                        "port": Int(info.port),
                        "pairingCode": info.pairingCode,
                        "playerURL": info.playerURLString,
                        "streamURL": info.streamURLString,
                        "codec": info.codec.rawValue,
                        "remoteScale": info.remoteScale,
                        "fps": info.fps,
                        "allowLAN": info.allowLAN,
                        "tailscaleHint": RemoteDesktopHints.tailscaleServeCommand(port: info.port),
                    ]
                    print(String(data: (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data(), encoding: .utf8) ?? "{}")
                    fflush(stdout)
                } else {
                    print("Zeus Remote Desktop is live.")
                    print("  Open:   \(info.playerURLString)")
                    print("  Code:   \(info.pairingCode)")
                    print("  Stream: \(info.streamURLString) (\(info.codec.displayName), \(info.remoteScale) px @ \(info.fps) fps)")
                    if info.allowLAN {
                        print("  LAN:    http://<this-mac-lan-ip>:\(info.port)/ (plain HTTP — use Tailscale/VPN on untrusted Wi-Fi)")
                    }
                    print("  \(RemoteDesktopHints.tailscaleHTTPSNote(port: info.port))")
                    print("Press Ctrl+C to stop.")
                    fflush(stdout)
                }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                }
            } catch {
                fputs("Remote desktop failed: \(error.localizedDescription)\n", stderr)
                exit(1)
            }

        default:
            let payload: [String: Any] = [
                "enabled": remote.enabled,
                "port": Int(remote.port),
                "remoteScale": remote.remoteScale,
                "fps": remote.fps,
                "codec": remote.codec.rawValue,
                "requirePairing": remote.requirePairing,
                "allowRemoteInput": remote.allowRemoteInput,
                "allowLAN": remote.allowLAN,
                "playerURL": "http://127.0.0.1:\(remote.port)/",
                "tailscaleHint": RemoteDesktopHints.tailscaleServeCommand(port: remote.port),
            ]
            if jsonOutput {
                print(String(data: (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data(), encoding: .utf8) ?? "{}")
            } else {
                let scope = remote.allowLAN ? "LAN (all interfaces, pairing required)" : "loopback 127.0.0.1 only"
                print("Remote Desktop: \(remote.enabled ? "enabled" : "disabled") · \(remote.codec.displayName) · \(remote.remoteScale) px @ \(remote.fps) fps · port \(remote.port) · \(scope)")
                print("  \(RemoteDesktopHints.tailscaleHTTPSNote(port: remote.port))")
                print("Run `zeus remote serve` or enable it in Settings → Remote & Export to receive a pairing code.")
            }
        }
    }

    private static func runMovie(args: [String]) async {
        let positional = args.filter { !$0.hasPrefix("--") && !isFlagValueArg($0, in: args) }
        let jsonOutput = hasFlag("--json", in: args)
        var sessionID: String?
        if let first = positional.first?.lowercased(), first == "export" {
            if positional.count > 1 { sessionID = positional[1] }
        } else if let first = positional.first {
            sessionID = first
        }
        if let explicit = flagValue("--session", in: args) { sessionID = explicit }
        let store = HistoryStore()
        do {
            let transcript: SessionTranscript
            if let sessionID {
                transcript = try store.transcript(sessionID: sessionID)
            } else if let latest = store.recent(limit: 1).first {
                transcript = try store.transcript(sessionID: latest.id)
            } else {
                fputs("No recorded sessions to export.\n", stderr)
                exit(1)
            }
            let outputPath: String
            if let explicit = flagValue("--out", in: args) {
                outputPath = explicit
            } else {
                let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies/Zeus", isDirectory: true)
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                outputPath = directory.appendingPathComponent("zeus-\(transcript.sessionID).mov").path
            }
            let audioURL = flagValue("--audio", in: args).map { URL(fileURLWithPath: $0) }
            var request = MovieExportRequest(
                transcript: transcript,
                outputURL: URL(fileURLWithPath: outputPath),
                audioURL: audioURL,
                sessionsDirectory: store.directory
            )
            if let seconds = flagValue("--seconds-per-step", in: args).flatMap(Double.init) {
                request.secondsPerStep = max(0.4, seconds)
            }
            let result = try await SessionMovieExporter.export(request)
            if jsonOutput {
                let payload: [String: Any] = [
                    "ok": true,
                    "output": result.outputURL.path,
                    "durationSeconds": result.durationSeconds,
                    "frames": result.videoFrameCount,
                    "liveFrames": result.liveFrameCount,
                    "width": result.width,
                    "height": result.height,
                    "hasAudio": result.hasAudioTrack,
                ]
                print(String(data: (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data(), encoding: .utf8) ?? "{}")
            } else {
                print("Exported \(result.videoFrameCount) frames (\(String(format: "%.1f", result.durationSeconds))s, \(result.width)×\(result.height), audio: \(result.hasAudioTrack ? "yes" : "no"))")
                print("→ \(result.outputURL.path)")
            }
        } catch {
            fputs("Movie export failed: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func runVoice(args: [String]) async {
        let positional = args.filter { !$0.hasPrefix("--") && !isFlagValueArg($0, in: args) }
        let action = positional.first?.lowercased() ?? "fish-status"
        let jsonOutput = hasFlag("--json", in: args)
        let store = ConfigStore()
        var config = store.load()
        let keychain = KeychainStore()
        let fishCred = keychain.resolveFishAudioAPIKey(allowKeychain: false)
        let client = FishAgentClient()

        switch action {
        case "fish-status", "status":
            let payload: [String: Any] = [
                "ok": true,
                "voiceEngine": config.voiceEngine.rawValue,
                "fishKeyPresent": fishCred.isPresent,
                "fishKeySource": fishCred.source,
                "fishAgentID": config.fishAgentID,
                "fishVoiceID": config.fishAudioVoiceID,
                "speakBackEnabled": config.voiceSpeakBackEnabled,
            ]
            if jsonOutput {
                print(String(data: (try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])) ?? Data(), encoding: .utf8) ?? "{}")
            } else {
                print("Fish Live 3 Voice: engine=\(config.voiceEngine.rawValue) key=\(fishCred.isPresent ? fishCred.source : "missing") agentID=\(config.fishAgentID.isEmpty ? "unset" : config.fishAgentID) voice=\(config.fishAudioVoiceID.isEmpty ? "default" : config.fishAudioVoiceID)")
            }

        case "fish-voices", "voices":
            guard let key = fishCred.apiKey else {
                fputs("FISH_API_KEY is missing. Export FISH_API_KEY before listing Fish Audio voices.\n", stderr)
                exit(1)
            }
            do {
                let library = try await client.fetchVoiceLibrary(apiKey: key)
                if jsonOutput {
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                    print(String(data: try encoder.encode(library), encoding: .utf8) ?? "{}")
                } else {
                    print("Owned clones (\(library.mine.count)):")
                    for v in library.mine { print("  • \(v.name) — \(v.id)") }
                    print("Official stock voices (\(library.stock.count)):")
                    for v in library.stock { print("  • \(v.name) — \(v.id)") }
                }
            } catch {
                fputs("Fish voices failed: \(error.localizedDescription)\n", stderr)
                exit(1)
            }

        case "fish-setup", "setup":
            guard let key = fishCred.apiKey else {
                fputs("FISH_API_KEY is missing. Export FISH_API_KEY before setting up a private Fish Live 3 agent.\n", stderr)
                exit(1)
            }
            let voiceID = flagValue("--voice", in: args) ?? config.fishAudioVoiceID
            let systemPrompt = "You are Zeus, a fast macOS desktop assistant. Listen silently, call client tools for actions, and never invent tool outcomes."
            do {
                let agentID = try await client.setupPrivateAgent(apiKey: key, voiceID: voiceID, systemPrompt: systemPrompt)
                config.fishAgentID = agentID
                if !voiceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    config.fishAudioVoiceID = voiceID
                }
                try store.save(config)
                if jsonOutput {
                    let payload: [String: Any] = ["ok": true, "agentID": agentID, "voiceID": config.fishAudioVoiceID]
                    print(String(data: (try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])) ?? Data(), encoding: .utf8) ?? "{}")
                } else {
                    print("Private Fish Live 3 agent ready: \(agentID)")
                }
            } catch {
                fputs("Fish agent setup failed: \(error.localizedDescription)\n", stderr)
                exit(1)
            }

        default:
            fputs("Usage: zeus voice [fish-status|fish-voices|fish-setup] [--voice <id>] [--json]\n", stderr)
            exit(2)
        }
    }

    private static func runDecide(args: [String]) async {
        let positional = args.filter { !$0.hasPrefix("--") && !isFlagValueArg($0, in: args) }
        let transcript = positional.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !transcript.isEmpty else {
            fputs("Usage: zeus decide \"<transcript>\" [--running] [--pending] [--threshold 0.55] [--ollama] [--ollama-model <id>] [--decision2] [--json]\n", stderr)
            exit(2)
        }
        let config = ConfigStore().load()
        let threshold = flagValue("--threshold", in: args).flatMap(Double.init) ?? config.decisionModelThreshold
        let isRunning = hasFlag("--running", in: args)
        let pending = hasFlag("--pending", in: args)
        let useDecision2 = hasFlag("--decision2", in: args)
        let useOllama = hasFlag("--ollama", in: args) || config.decisionModelUseOllama
        let decision: SpeechDecision
        if useDecision2,
           !config.provider.isLocalOnly,
           config.provider != .demo,
           let googleKey = KeychainStore().resolveGoogleDecisionKey(allowKeychain: false).apiKey {
            let judge = GeminiDecision2Client(apiKey: googleKey, dailyBudgetUSD: config.decision2DailyBudgetUSD)
            if let verdict = try? await judge.classifySpeech(
                transcript: transcript,
                isRunning: isRunning,
                hasPendingConfirmation: pending
            ) {
                decision = verdict.toSpeechDecision(transcript: transcript, isRunning: isRunning, threshold: threshold)
            } else {
                decision = SpeechDecisionModel.evaluate(transcript, isRunning: isRunning, hasPendingConfirmation: pending, threshold: threshold)
            }
        } else if useOllama {
            let model = flagValue("--ollama-model", in: args) ?? config.decisionModelOllamaModel
            let classifier = OllamaLogprobClassifier(model: model)
            decision = await classifier.classify(
                transcript,
                isRunning: isRunning,
                hasPendingConfirmation: pending,
                threshold: threshold
            )
        } else {
            decision = SpeechDecisionModel.evaluate(
                transcript,
                isRunning: isRunning,
                hasPendingConfirmation: pending,
                threshold: threshold
            )
        }
        if hasFlag("--json", in: args) {
            let payload: [String: Any] = [
                "kind": decision.kind.rawValue,
                "addressed": decision.isAddressedToMe,
                "confidence": decision.addressedConfidence,
                "done": decision.isDone,
                "risky": decision.isRisky,
                "riskTerms": decision.matchedRiskTerms,
                "reasons": decision.reasons,
                "source": decision.source,
            ]
            print(String(data: (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data(), encoding: .utf8) ?? "{}")
        } else {
            print("\(decision.kind.rawValue) (confidence \(String(format: "%.2f", decision.addressedConfidence)), source \(decision.source))")
            if decision.isDone { print("  done: yes") }
            if decision.isRisky { print("  risky: \(decision.matchedRiskTerms.joined(separator: ", "))") }
            if !decision.reasons.isEmpty { print("  reasons: \(decision.reasons.joined(separator: ", "))") }
        }
    }

    private static func runConfig(args: [String]) {
        let positional = args.filter { !$0.hasPrefix("--") && !isFlagValueArg($0, in: args) }
        let action = positional.first?.lowercased() ?? "show"
        let jsonOutput = hasFlag("--json", in: args)
        let store = ConfigStore()
        var config = store.load()

        switch action {
        case "instructions", "custom-instructions":
            if hasFlag("--clear", in: args) {
                config.customInstructions = ""
                do { try store.save(config) } catch {
                    fputs("Could not save config: \(error.localizedDescription)\n", stderr); exit(1)
                }
                print("Custom instructions cleared.")
                return
            }
            let textArgs = Array(args.drop(while: { $0.lowercased() != action })).dropFirst()
            let text = textArgs.filter { !$0.hasPrefix("--") }.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                config.customInstructions = text
                do { try store.save(config) } catch {
                    fputs("Could not save config: \(error.localizedDescription)\n", stderr); exit(1)
                }
            }
            let resolved = config.resolvedCustomInstructions
            if jsonOutput {
                let payload: [String: Any] = [
                    "instructions": resolved,
                    "bytes": resolved.utf8.count,
                    "maxBytes": ZeusConfig.customInstructionsMaxBytes,
                ]
                print(String(data: (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data(), encoding: .utf8) ?? "{}")
            } else {
                print(resolved.isEmpty ? "(no custom instructions)" : resolved)
                print("— \(resolved.utf8.count)/\(ZeusConfig.customInstructionsMaxBytes) bytes")
            }

        case "history-backend":
            guard positional.count > 1, let parsed = HistoryBackendKind(rawValue: positional[1].lowercased()) else {
                fputs("Usage: zeus config history-backend jsonl|sqlite\n", stderr); exit(2)
            }
            config.historyBackend = parsed
            do { try store.save(config) } catch {
                fputs("Could not save config: \(error.localizedDescription)\n", stderr); exit(1)
            }
            print("History backend set to \(parsed.rawValue).")

        default:
            let payload: [String: Any] = [
                "provider": config.provider.rawValue,
                "model": config.model,
                "customInstructionsBytes": config.resolvedCustomInstructions.utf8.count,
                "historyBackend": config.historyBackend.rawValue,
                "cursorStyle": config.cursorStyle.rawValue,
                "decisionModelEnabled": config.decisionModelEnabled,
                "decisionModelThreshold": config.decisionModelThreshold,
                "decisionModelUseOllama": config.decisionModelUseOllama,
                "remoteDesktopEnabled": config.remoteDesktop.enabled,
                "remoteDesktopPort": Int(config.remoteDesktop.port),
                "remoteDesktopScale": config.remoteDesktop.remoteScale,
                "remoteDesktopCodec": config.remoteDesktop.codec.rawValue,
                "remoteDesktopAllowLAN": config.remoteDesktop.allowLAN,
                "costBudgetUSD": config.costBudgetUSD,
                "maxSteps": config.maxSteps,
            ]
            if jsonOutput {
                print(String(data: (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data(), encoding: .utf8) ?? "{}")
            } else {
                print("Provider: \(config.provider.rawValue) / \(config.model)")
                print("Custom instructions: \(config.resolvedCustomInstructions.utf8.count) bytes")
                print("History backend: \(config.historyBackend.rawValue)")
                print("Cursor style: \(config.cursorStyle.rawValue)")
                print("Decision model: \(config.decisionModelEnabled ? "enabled" : "disabled") (threshold \(config.decisionModelThreshold), Ollama logprobs: \(config.decisionModelUseOllama ? "on" : "off"))")
                print("Remote desktop: \(config.remoteDesktop.enabled ? "enabled on :\(config.remoteDesktop.port)" : "disabled")")
            }
        }
    }
}
