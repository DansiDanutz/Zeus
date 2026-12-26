import AVFoundation
import Foundation
import Network
import os
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop
@testable import ZeusMCP
@testable import ZeusUI
@testable import ZeusVoice

@Suite("Zeus v2.6.1 Audit Closure (M-01..M-04, L-01..L-08)")
struct AuditClosureV261Tests {

    // MARK: - M-01: MCP zeus_run_task clamping & effective mode disclosure

    @Test("M-01: zeus_run_task rejects policy-weakening mode/dry_run arguments explicitly")
    func mcpRejectsPolicyClamping() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Case 1: Saved Guide mode rejects caller requesting "mode": "act"
        let guideStore = ConfigStore(configURL: dir.appendingPathComponent("guide.json"))
        var guideConfig = ZeusConfig()
        guideConfig.provider = .demo
        guideConfig.interactionMode = .guide
        guideConfig.reviewMode = .safe
        guideConfig.fastCommandRoutingEnabled = true
        try guideStore.save(guideConfig)
        let guideDriver = DryRunInputDriver()
        let guideServer = MCPServer(
            configStore: guideStore,
            capturer: SyntheticScreenCapture(),
            inputDriver: guideDriver,
            auditLogger: AuditLogger(logURL: dir.appendingPathComponent("guide-audit.jsonl")),
            screenLockChecker: { false },
            historyStore: HistoryStore(directory: dir.appendingPathComponent("guide-hist"))
        )
        let guideResp = try #require(await guideServer.handleLine(
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"zeus_run_task","arguments":{"goal":"scroll down","mode":"act"}}}"#
        ))
        #expect(guideResp.contains("Guide mode"))
        #expect(guideResp.contains("policy_clamped"))
        #expect(guideResp.contains(#"\"isError\":true"#) || guideResp.contains(#""isError":true"#))
        #expect(await guideDriver.recordedOperations.isEmpty)

        // Case 2: Non-boolean dry_run rejected cleanly
        let badDryRunResp = try #require(await guideServer.handleLine(
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"zeus_run_task","arguments":{"goal":"scroll down","dry_run":"no"}}}"#
        ))
        #expect(badDryRunResp.contains("dry_run"))
        #expect(badDryRunResp.contains("boolean"))

        // Case 3: Normal dry-run call succeeds and reports effective_mode / effective_review_mode / dry_run
        let okResp = try #require(await guideServer.handleLine(
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"zeus_run_task","arguments":{"goal":"scroll down","dry_run":true}}}"#
        ))
        let outer = try #require(JSONSerialization.jsonObject(with: Data(okResp.utf8)) as? [String: Any])
        let result = try #require(outer["result"] as? [String: Any])
        let content = try #require(result["content"] as? [[String: Any]])
        let payloadText = try #require(content.first?["text"] as? String)
        let payload = try #require(JSONSerialization.jsonObject(with: Data(payloadText.utf8)) as? [String: Any])
        #expect(payload["ok"] as? Bool == true)
        #expect(payload["effective_mode"] as? String == "guide")
        #expect(payload["effective_review_mode"] as? String == "dry-run")
        #expect(payload["dry_run"] as? Bool == true)
    }

    // MARK: - M-02: Bounded Keychain resolution & non-hanging smoke summary

    @Test("M-02: resolveCredentialBounded skips Keychain when allowKeychain is false")
    func boundedKeychainSkipsSecurityd() async {
        let store = KeychainStore(service: "dev.danslab.zeus.test.\(UUID().uuidString)")
        let resolved = await store.resolveCredentialBounded(
            for: .deepseek,
            environment: ["DEEPSEEK_API_KEY": "sk-test-bounded-123"],
            allowKeychain: false,
            timeoutSeconds: 0.5
        )
        #expect(resolved.apiKey == "sk-test-bounded-123")
        #expect(resolved.source == "env:DEEPSEEK_API_KEY")

        let fish = await store.resolveFishAudioAPIKeyBounded(
            environment: ["FISH_API_KEY": "fish-test-key"],
            allowKeychain: false,
            timeoutSeconds: 0.5
        )
        #expect(fish.apiKey == "fish-test-key")
        #expect(fish.source == "env:FISH_API_KEY")
    }

    @Test("M-02: runBounded returns fallback credential on timeout and keychain-timeout when absent")
    func boundedKeychainTimeoutPreservesFallback() async {
        let keychainMayAnswer = DispatchSemaphore(value: 0)
        defer { for _ in 0..<2 { keychainMayAnswer.signal() } }
        let withFallback = await KeychainStore.runBounded(
            timeoutSeconds: 0.05,
            operation: {
                // Answers only after the timeout has been reported, however slow the machine is.
                _ = keychainMayAnswer.wait(timeout: .now() + 30)
                return ResolvedCredential(apiKey: "late-key", source: "keychain")
            },
            fallback: {
                ResolvedCredential(apiKey: "env-fallback-key", source: "env:OPENAI_API_KEY")
            }
        )
        #expect(withFallback.apiKey == "env-fallback-key")
        #expect(withFallback.source == "env:OPENAI_API_KEY")

        let noFallback = await KeychainStore.runBounded(
            timeoutSeconds: 0.05,
            operation: {
                // Answers only after the timeout has been reported, however slow the machine is.
                _ = keychainMayAnswer.wait(timeout: .now() + 30)
                return ResolvedCredential(apiKey: "late-key", source: "keychain")
            },
            fallback: {
                ResolvedCredential(apiKey: nil, source: "missing")
            }
        )
        #expect(noFallback.apiKey == nil)
        #expect(noFallback.source == "keychain-timeout")
    }

    @Test("M-02: AppController.smokeSummaryJSON succeeds without touching Keychain")
    @MainActor
    func smokeSummaryJSONNoKeychain() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let configStore = ConfigStore(configURL: dir.appendingPathComponent("config.json"))
        let learningStore = SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json"))
        let controller = AppController(configStore: configStore, learningStore: learningStore)
        let jsonStr = await controller.smokeSummaryJSON(refreshingReadiness: true, allowKeychain: false)
        let obj = try #require(JSONSerialization.jsonObject(with: Data(jsonStr.utf8)) as? [String: Any])
        #expect(obj["ok"] as? Bool == true)
        #expect(obj["version"] as? String == zeusVersion)
        #expect(obj["liveMultimodalBackendReady"] is Bool)
    }

    // MARK: - M-03: DestructiveShellText blind spots & prose false positives

    @Test("M-03: Newly covered destructive shell commands are caught", arguments: [
        "git rm secret.txt",
        "sed -i '' 's/a/b/g' config.yml",
        "sed --in-place 's/a/b/' file.txt",
        "mv important.doc /tmp/gone.doc",
        "truncate -s 0 data.db",
        "rsync -av --delete src/ dst/",
        "tee ~/.zshrc",
        "cp /dev/null ~/.bashrc",
        "cp -f a.txt b.txt",
        "brew uninstall ffmpeg",
        "npm uninstall lodash",
        "yarn remove axios",
        "launchctl bootout gui/501/com.example.agent",
        "kill -9 1234",
        "kill 9876",
        "killall -9 Safari",
        "format /dev/disk2",
    ])
    func shellBlindSpotsFlagged(_ cmd: String) {
        let terminal = WindowContextSnapshot(frontmostBundleID: "com.apple.Terminal", focusedRole: "AXTextArea")
        #expect(SafetyGate.classifyRisk(action: .typeText(text: cmd, submit: false), context: terminal) == .destructive)
    }

    @Test("M-03: Prose sentences and read-only launchctl stay low risk outside terminal", arguments: [
        "Format this paragraph as JSON",
        "Kill the background task when ready",
        "Uninstall Slack from Applications",
        "launchctl list",
        "launchctl print system",
        "Tee off at 9 tomorrow",
        "Killall my doubts about the trip",
    ])
    func shellProseFalsePositivesCleared(_ text: String) {
        let notes = WindowContextSnapshot(frontmostBundleID: "com.apple.Notes", focusedRole: "AXTextArea")
        #expect(SafetyGate.classifyRisk(action: .typeText(text: text, submit: false), context: notes) == .low)
        #expect(SafetyGate.classifyRisk(action: .paste(text: text), context: notes) == .low)
    }

    // MARK: - M-04: Editor pane awareness & dialog-title narrowing

    @Test("M-04: Non-terminal editor code pane stays low risk while unknown/terminal fails closed")
    func editorCodePaneVsTerminalPane() {
        let codePane = WindowContextSnapshot(
            frontmostBundleID: "com.microsoft.VSCode",
            windowTitle: "App.swift",
            focusedRole: "AXTextArea",
            focusedElementLabel: "Editor Content"
        )
        let unknownPane = WindowContextSnapshot(
            frontmostBundleID: "com.microsoft.VSCode",
            windowTitle: "App.swift",
            focusedRole: "AXTextArea",
            focusedElementLabel: ""
        )
        let terminalPane = WindowContextSnapshot(
            frontmostBundleID: "com.microsoft.VSCode",
            windowTitle: "App.swift",
            focusedRole: "AXTextArea",
            focusedElementLabel: "Terminal 1, zsh"
        )
        #expect(SafetyGate.classifyRisk(action: .hotkey(keys: ["return"]), context: codePane) == .low)
        #expect(SafetyGate.classifyRisk(action: .hotkey(keys: ["cmd", "v"]), context: codePane) == .low)
        #expect(SafetyGate.classifyRisk(action: .hotkey(keys: ["return"]), context: unknownPane) == .destructive)
        #expect(SafetyGate.classifyRisk(action: .hotkey(keys: ["return"]), context: terminalPane) == .destructive)
        // Destructive commands inside code pane still get flagged by DestructiveShellText.
        #expect(SafetyGate.classifyRisk(action: .paste(text: "rm -rf ~/Documents"), context: codePane) == .destructive)
    }

    @Test("M-04: WindowContextSnapshot decodes legacy JSON missing focusedElementLabel")
    func windowContextBackwardCompatCodable() throws {
        let legacyJSON = Data(#"{"frontmostAppName":"Notes","frontmostBundleID":"com.apple.Notes","windowTitle":"Hi","focusedRole":"AXTextArea","isSecureTextFieldFocused":false,"focusedValuePreview":""}"#.utf8)
        let decoded = try JSONDecoder().decode(WindowContextSnapshot.self, from: legacyJSON)
        #expect(decoded.focusedElementLabel == "")
    }

    @Test("M-04: Transfer files window title is low risk while Transfer money dialog is destructive")
    func dialogTitleNarrowing() {
        let transferFiles = WindowContextSnapshot(frontmostBundleID: "com.apple.finder", windowTitle: "Transfer files")
        let transferMoney = WindowContextSnapshot(frontmostBundleID: "com.example.bank", windowTitle: "Transfer money")
        let textFieldTransfer = WindowContextSnapshot(
            frontmostBundleID: "com.example.bank",
            windowTitle: "Transfer money",
            focusedRole: "AXTextField"
        )
        #expect(SafetyGate.classifyRisk(action: .hotkey(keys: ["return"]), context: transferFiles) == .low)
        #expect(SafetyGate.classifyRisk(action: .hotkey(keys: ["return"]), context: transferMoney) == .destructive)
        #expect(SafetyGate.classifyRisk(action: .hotkey(keys: ["return"]), context: textFieldTransfer) == .low)
    }

    // MARK: - L-01 & L-02: Remote Desktop hardening & move AX dedup

    @Test("L-01: /status exposes requirePairing and rejects non-loopback peer extraction")
    func remoteDesktopStatusAndHostExtraction() async throws {
        #expect(RemoteDesktopServer.extractRemoteHost(from: .hostPort(host: .ipv4(.loopback), port: 8790)).isLoopback)
        #expect(RemoteDesktopServer.extractRemoteHost(from: .hostPort(host: .ipv6(.loopback), port: 8790)).isLoopback)
        let remotePeer = RemoteDesktopServer.extractRemoteHost(from: .hostPort(host: .name("192.168.1.50", .none), port: 8790))
        #expect(!remotePeer.isLoopback)
        #expect(RemoteDesktopServer.maximumClients == 8)
        #expect(RemoteDesktopServer.maximumQueuedInputsPerClient == 64)

        let server = RemoteDesktopServer(
            configuration: RemoteDesktopConfiguration(
                enabled: true, port: 0, remoteScale: 64, fps: 5, codec: .jpeg,
                requirePairing: true, allowRemoteInput: false
            ),
            pairingCode: RemotePairingCode(code: "654321")
        )
        let endpoint = try await server.start()
        defer { server.stop() }
        let (data, response) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(endpoint.port)/status")!)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["requirePairing"] as? Bool == true)

        let (htmlData, _) = try await URLSession.shared.data(from: URL(string: endpoint.playerURLString)!)
        let html = String(decoding: htmlData, as: UTF8.self)
        #expect(html.contains("case 'input_ack'"))
    }

    @Test("L-01: Per-host exponential backoff escalates across sequential expired lockouts")
    func remoteDesktopRetainsPerHostBackoff() async throws {
        let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_700_000_000))
        let server = RemoteDesktopServer(
            configuration: RemoteDesktopConfiguration(
                enabled: true, port: 0, remoteScale: 64, fps: 5, codec: .jpeg,
                requirePairing: true, allowRemoteInput: false
            ),
            pairingCode: RemotePairingCode(code: "111111"),
            maxFailedAuthAttempts: 2,
            lockoutBaseSeconds: 5,
            now: { clock.withLock { $0 } }
        )
        let endpoint = try await server.start()
        defer { server.stop() }
        let session = URLSession(configuration: .ephemeral)

        func readJSON(_ ws: URLSessionWebSocketTask) async throws -> [String: Any] {
            let msg = try await ws.receive()
            guard case let .string(text) = msg,
                  let obj = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
                return [:]
            }
            return obj
        }

        let ws1 = session.webSocketTask(with: URL(string: endpoint.streamURLString)!)
        ws1.resume()
        defer { ws1.cancel(with: .normalClosure, reason: nil) }
        _ = try await readJSON(ws1) // auth_required
        try await ws1.send(.string(#"{"type":"auth","code":"000000"}"#))
        _ = try await readJSON(ws1)
        try await ws1.send(.string(#"{"type":"auth","code":"000000"}"#))
        let firstLock = try await readJSON(ws1)
        #expect((firstLock["error"] as? String)?.contains("locked for 5s") == true)

        clock.withLock { $0 = $0.addingTimeInterval(6) }

        let ws2 = session.webSocketTask(with: URL(string: endpoint.streamURLString)!)
        ws2.resume()
        defer { ws2.cancel(with: .normalClosure, reason: nil) }
        _ = try await readJSON(ws2) // auth_required
        try await ws2.send(.string(#"{"type":"auth","code":"000000"}"#))
        _ = try await readJSON(ws2)
        try await ws2.send(.string(#"{"type":"auth","code":"000000"}"#))
        let secondLock = try await readJSON(ws2)
        #expect((secondLock["error"] as? String)?.contains("locked for 10s") == true)
    }

    @Test("L-02: RemoteDesktopSession skips duplicate AX/label lookups on pointer moves")
    func remoteDesktopMoveSkipsDuplicateAX() async {
        let contextCalls = OSAllocatedUnfairLock(initialState: 0)
        let labelCalls = OSAllocatedUnfairLock(initialState: 0)
        let driver = DryRunInputDriver()
        let inputDriver = RemoteDesktopInputDriver(
            geometryProvider: { DisplayGeometry(displayID: 1, logicalWidth: 1000, logicalHeight: 800, backingScaleFactor: 2.0) },
            driver: driver,
            contextProvider: {
                contextCalls.withLock { $0 += 1 }
                return WindowContextSnapshot(frontmostBundleID: "com.apple.Finder")
            },
            actionLabelProvider: { _ in
                labelCalls.withLock { $0 += 1 }
                return "Icon"
            },
            interactionMode: .act,
            reviewMode: .safe,
            auditLogger: AuditLogger(logURL: FileManager.default.temporaryDirectory.appendingPathComponent("rd-\(UUID().uuidString).jsonl"))
        )
        let ok = await inputDriver.handle(RemoteInputEvent(kind: .move, x: 0.5, y: 0.5))
        #expect(ok)
        #expect(contextCalls.withLock { $0 } == 1)
        #expect(labelCalls.withLock { $0 } == 0)
    }

    // MARK: - L-03: Audio route-change recovery guards

    @Test("L-03: AudioRecorder and LiveSpeechRecognizer recovery guards gate stale generations")
    @MainActor
    func audioRouteRecoveryGenerationGuards() {
        #expect(AudioRecorder.shouldAttemptConfigurationRecovery(isActive: true, expectedGeneration: 3, currentGeneration: 3))
        #expect(!AudioRecorder.shouldAttemptConfigurationRecovery(isActive: false, expectedGeneration: 3, currentGeneration: 3))
        #expect(!AudioRecorder.shouldAttemptConfigurationRecovery(isActive: true, expectedGeneration: 2, currentGeneration: 3))

        let session = UUID()
        let other = UUID()
        #expect(LiveSpeechRecognizer.shouldAttemptRouteRecovery(isListening: true, expectedSession: session, currentSession: session))
        #expect(!LiveSpeechRecognizer.shouldAttemptRouteRecovery(isListening: false, expectedSession: session, currentSession: session))
        #expect(!LiveSpeechRecognizer.shouldAttemptRouteRecovery(isListening: true, expectedSession: session, currentSession: other))
    }

    // MARK: - L-04: VoiceSpeaker .systemApple warmup parity

    @Test("L-04: VoiceSpeaker warmup accepts .systemApple without error")
    @MainActor
    func voiceSpeakerSystemAppleWarmup() async {
        let speaker = VoiceSpeaker()
        speaker.warmup(config: ZeusConfig(voiceEngine: .systemApple))
        await speaker.shutdown()
        #expect(!speaker.isSpeaking)
    }

    // MARK: - L-05: Loopback-aware privacy disclosure

    @Test("L-05: Remote Ollama and LM Studio endpoints disclose remote host")
    func remoteEndpointPrivacyDisclosure() {
        #expect(ProviderKind.isLoopbackEndpoint("http://127.0.0.1:11434/v1"))
        #expect(ProviderKind.isLoopbackEndpoint("http://localhost:1234/v1"))
        #expect(ProviderKind.isLoopbackEndpoint("http://[::1]:11434/v1"))
        #expect(!ProviderKind.isLoopbackEndpoint("https://ollama.example.com/v1"))

        let localOllama = ProviderKind.ollama.privacyDisclosure(baseURL: "http://127.0.0.1:11434/v1")
        let remoteOllama = ProviderKind.ollama.privacyDisclosure(baseURL: "https://ollama.example.com/v1")
        let remoteLM = ProviderKind.lmstudio.privacyDisclosure(baseURL: "http://10.0.0.5:1234/v1")
        #expect(localOllama.contains("100% Local on this Mac"))
        #expect(!remoteOllama.contains("100% Local on this Mac"))
        #expect(remoteOllama.contains("ollama.example.com"))
        #expect(!remoteLM.contains("100% Local on this Mac"))
        #expect(remoteLM.contains("10.0.0.5"))
    }

    // MARK: - L-07: includeOCRContext wired into AgentSession & PlannerRequest

    @Test("L-07: includeOCRContext invokes ocrProvider and includes [OCR] text in planner request")
    func includeOCRContextWired() async throws {
        final class CapturingPlanner: VisionPlannerClient, @unchecked Sendable {
            let lock = OSAllocatedUnfairLock(initialState: [String]())
            func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
                let text = request.formattedUserText()
                lock.withLock { $0.append(text) }
                return PlannerResponse(
                    toolCalls: [ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"ok"}"#)],
                    assistantText: nil,
                    modelUsed: "mock",
                    latencyMs: 1
                )
            }
            func streamNextStep(request: PlannerRequest) -> AsyncThrowingStream<PlannerStreamEvent, Error> {
                AsyncThrowingStream { continuation in
                    Task {
                        do {
                            let resp = try await self.planNextStep(request: request)
                            continuation.yield(.action(.done(summary: "ok")))
                            continuation.yield(.completed(modelUsed: resp.modelUsed, latencyMs: 1))
                            continuation.finish()
                        } catch {
                            continuation.finish(throwing: error)
                        }
                    }
                }
            }
            func ping() async throws -> PingResult {
                PingResult(ok: true, provider: .demo, model: "mock", latencyMs: 1, message: "ok")
            }
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        for enabled in [false, true] {
            let ocrCount = OSAllocatedUnfairLock(initialState: 0)
            let planner = CapturingPlanner()
            var cfg = ZeusConfig()
            cfg.provider = .demo
            cfg.includeOCRContext = enabled
            cfg.fastCommandRoutingEnabled = false
            cfg.useStreamingCommands = false
            cfg.selfLearningEnabled = false
            cfg.maxSteps = 2
            let session = AgentSession(
                goal: "describe the screen",
                config: cfg,
                planner: planner,
                capturer: SyntheticScreenCapture(),
                inputDriver: DryRunInputDriver(),
                auditLogger: AuditLogger(logURL: dir.appendingPathComponent("ocr-\(enabled).jsonl")),
                ocrProvider: { _, _ in
                    ocrCount.withLock { $0 += 1 }
                    return [OCRTextItem(
                        text: "Hello OCR World",
                        confidence: 0.99,
                        logicalX: 100,
                        logicalY: 100,
                        logicalWidth: 120,
                        logicalHeight: 24,
                        normalizedCenterX: 0.25,
                        normalizedCenterY: 0.25
                    )]
                },
                sessionsDirectory: dir.appendingPathComponent("hist-\(enabled)")
            )
            let result = await session.run(autoDenyConfirmations: true)
            if case .failure(let err) = result {
                Issue.record("Unexpected failure: \(err)")
            }
            let sentTexts = planner.lock.withLock { $0 }
            #expect(ocrCount.withLock { $0 } == (enabled ? 1 : 0))
            #expect((sentTexts.first?.contains("[OCR]") ?? false) == enabled)
            if enabled {
                #expect(sentTexts.first?.contains("Hello OCR World") == true)
            }
        }
    }

    // MARK: - L-08: ZeusVoice coverage expansion

    @Test("L-08: AdaptiveRoomNoiseFloor learns quiet floor and resets cleanly")
    func adaptiveRoomNoiseFloorBehavior() {
        var floor = AdaptiveRoomNoiseFloor()
        #expect(!floor.isLearned)
        #expect(floor.effectiveStartThreshold(base: 0.04) == 0.04)
        for _ in 0..<5 {
            floor.observe(rms: 0.02, durationMs: 50)
        }
        #expect(floor.isLearned)
        #expect(floor.floorRMS > 0.019 && floor.floorRMS < 0.021)
        #expect(floor.effectiveStartThreshold(base: 0.04) >= 0.059)
        #expect(floor.effectiveContinueThreshold(base: 0.01) >= 0.035)
        floor.reset()
        #expect(!floor.isLearned)
        #expect(floor.loudestPeak == 0)
    }

    @Test("L-08: VoiceTurnAssembler holds dangling clauses and dispatches reflexes immediately")
    func voiceTurnAssemblerBehavior() {
        var assembler = VoiceTurnAssembler(holdWaitSeconds: 1.5, maxFragments: 3, maxBufferedChars: 200)
        let now = Date()
        let first = assembler.ingest("Open Safari and go to", now: now)
        guard case .hold(let buffered, let wait) = first else {
            Issue.record("Expected hold for incomplete clause, got \(first)")
            return
        }
        #expect(buffered.contains("Open Safari"))
        #expect(wait == 1.5)
        #expect(assembler.currentBufferedText != nil)

        let second = assembler.ingest("github.com", now: now.addingTimeInterval(0.5))
        #expect(second == .dispatch("Open Safari and go to github.com"))
        #expect(assembler.currentBufferedText == nil)

        // Reflex always bypasses hold.
        _ = assembler.ingest("Search for", now: now.addingTimeInterval(2))
        let reflex = assembler.ingest("stop zeus!", isRunning: true, now: now.addingTimeInterval(2.2))
        #expect(reflex == .dispatch("stop zeus!"))
        #expect(assembler.flush() == nil)
    }

    @Test("L-08: VoiceIntentRouter classifies approvals, reflexes, mode switches, and strips noise")
    func voiceIntentRouterCoverage() {
        #expect(VoiceIntentRouter.stripNoiseTags("[BLANK_AUDIO] hello (music) *cough* world") == "hello world")
        #expect(VoiceIntentRouter.classify("[silence]", isRunning: false, isPaused: false, hasPendingConfirmation: false) == .ignore)
        #expect(VoiceIntentRouter.classify("a", isRunning: false, isPaused: false, hasPendingConfirmation: false) == .ignore)
        #expect(VoiceIntentRouter.classify("yes please", isRunning: true, isPaused: false, hasPendingConfirmation: true) == .approveOnce)
        #expect(VoiceIntentRouter.classify("allow always", isRunning: true, isPaused: false, hasPendingConfirmation: true) == .approveSession)
        #expect(VoiceIntentRouter.classify("nope", isRunning: true, isPaused: false, hasPendingConfirmation: true) == .denyConfirmation)
        #expect(VoiceIntentRouter.classify("pause zeus", isRunning: true, isPaused: false, hasPendingConfirmation: false) == .pause)
        #expect(VoiceIntentRouter.classify("resume", isRunning: true, isPaused: true, hasPendingConfirmation: false) == .resume)
        #expect(VoiceIntentRouter.classify("resume", isRunning: true, isPaused: false, hasPendingConfirmation: false) == .resume)
        #expect(VoiceIntentRouter.classify("abort task", isRunning: true, isPaused: false, hasPendingConfirmation: false) == .emergencyStop)
        #expect(VoiceIntentRouter.classify("guide mode", isRunning: false, isPaused: false, hasPendingConfirmation: false) == .switchMode(.guide))
        #expect(VoiceIntentRouter.classify("switch to act mode", isRunning: false, isPaused: false, hasPendingConfirmation: false) == .switchMode(.act))
    }

    @Test("L-08: VADStateMachine onset, barge-in cooldown, and utterance end transitions")
    func vadStateMachineTransitions() {
        var vad = VADStateMachine(config: VADConfig.forSpeedProfile(.fastest, adaptiveNoiseFloor: true))
        #expect(vad.phase == .idle)
        vad.setSpeakerActive(true, elapsedMs: 0)
        // Echo-level sound while speaker active should stay idle.
        #expect(vad.processFrame(rms: 0.08, durationMs: 50, totalElapsedMs: 50) == .none)
        // Loud barge-in sustained reaches activeSpeech.
        _ = vad.processFrame(rms: 0.35, durationMs: 60, totalElapsedMs: 110)
        #expect(vad.processFrame(rms: 0.35, durationMs: 60, totalElapsedMs: 170) == .speechStarted(bargeIn: true))
        #expect(vad.isSpeaking)
        vad.setSpeakerActive(false, elapsedMs: 200)
        // Trailing silence eventually finishes utterance.
        var ended = false
        for i in 1...20 {
            if vad.processFrame(rms: 0.001, durationMs: 50, totalElapsedMs: 200 + i * 50) == .utteranceEnded {
                ended = true
                break
            }
        }
        #expect(ended)
        #expect(vad.phase == .idle)
    }

    @Test("L-08: LiveSpeechEndpointTracker & LiveSpeechMath handle short/incomplete phrases")
    func liveSpeechTrackerAndMath() {
        #expect(LiveSpeechMath.perceptualLoudness(samples: []) == 0)
        #expect(LiveSpeechMath.perceptualLoudness(samples: [0, 0, 0]) == 0)
        #expect(LiveSpeechMath.perceptualLoudness(samples: [0.5, -0.5, 0.5]) > 0.8)

        var tracker = LiveSpeechEndpointTracker.skydiveFast()
        let firstUpdate = tracker.update(partial: "open safari", at: 1.0)
        #expect(firstUpdate)
        let dupUpdate = tracker.update(partial: "open safari", at: 1.1)
        #expect(!dupUpdate)
        #expect(!tracker.shouldFinalize(at: 1.2))
        #expect(tracker.shouldFinalize(at: 1.5))

        let incompleteUpdate = tracker.update(partial: "open safari and", at: 2.0)
        #expect(incompleteUpdate)
        #expect(!tracker.shouldFinalize(at: 2.8))
        #expect(tracker.shouldFinalize(at: 3.4))
    }
}
