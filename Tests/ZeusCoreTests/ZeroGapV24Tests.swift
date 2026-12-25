import CoreGraphics
import Foundation
import simd
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop
@testable import ZeusUI
@testable import ZeusVoice

@Suite("ZeroGapV24")
struct ZeroGapV24Tests {
    // MARK: - 1. KeychainStore non-interactive resolution & cache

    @Test("KeychainStore supports non-interactive lookup, cache invalidation, and OpenCode fallback without prompting")
    func keychainStoreNonInteractiveAndCache() throws {
        let store = KeychainStore(service: "dev.danslab.zeus.test.\(UUID().uuidString)")
        // Clear cache works cleanly on empty store
        store.clearCache()

        // Non-interactive lookup on nonexistent item returns nil without throwing/prompting
        #expect(store.loadKey(for: .deepseek, allowInteractiveUI: false) == nil)
        #expect(store.loadSecret(account: "nonexistent_secret", allowInteractiveUI: false) == nil)

        // Env fallback wins without touching interactive Keychain UI
        let resolved = store.resolveCredential(
            for: .openai,
            environment: ["OPENAI_API_KEY": "sk-test-env-key"],
            allowKeychain: true,
            allowInteractiveUI: false
        )
        #expect(resolved.apiKey == "sk-test-env-key")
        #expect(resolved.source == "env:OPENAI_API_KEY")

        // FreeLLMAPI falls back to env cleanly when non-interactive
        let freeRes = store.resolveCredential(
            for: .freellmapi,
            environment: ["FREELLMAPI_API_KEY": "fl-test-key"],
            allowKeychain: true,
            allowInteractiveUI: false
        )
        #expect(freeRes.apiKey == "fl-test-key")
        #expect(freeRes.source == "env:FREELLMAPI_API_KEY")

        // Google decision key helper routes through .gemini
        let gemRes = store.resolveGoogleDecisionKey(
            environment: ["GOOGLE_API_KEY": "gem-test-key"],
            allowKeychain: false,
            allowInteractiveUI: false
        )
        #expect(gemRes.apiKey == "gem-test-key")
        #expect(gemRes.source == "env:GOOGLE_API_KEY")
    }

    // MARK: - 2. WarmCodexAppServerPool JSON-RPC builders, parser & mock multi-turn

    @Test("WarmCodexAppServerPool builds locked-down JSON-RPC payloads and fails closed on tool items/requests")
    func warmCodexJSONRPCBuildersAndParser() {
        let initMsg = WarmCodexAppServerPool.buildInitializePayload(id: 1)
        #expect(initMsg["method"] as? String == "initialize")
        #expect(initMsg["id"] as? Int == 1)

        let threadMsg = WarmCodexAppServerPool.buildThreadStartPayload(
            id: 2,
            model: "gpt-6-luna",
            cwd: "/tmp/zeus-test",
            systemPrompt: "Be fast"
        )
        let threadParams = threadMsg["params"] as? [String: Any]
        #expect(threadParams?["sandbox"] as? String == "read-only")
        #expect(threadParams?["approvalPolicy"] as? String == "never")
        #expect(threadParams?["ephemeral"] as? Bool == true)

        let turnMsg = WarmCodexAppServerPool.buildTurnStartPayload(
            id: 3,
            threadId: "t-1",
            text: "open Safari",
            imageDataURL: "data:image/jpeg;base64,AAAA",
            effort: "low"
        )
        let turnParams = turnMsg["params"] as? [String: Any]
        let input = turnParams?["input"] as? [[String: Any]]
        #expect(input?.count == 2)

        #expect(
            WarmCodexAppServerPool.parseServerMessage(#"{"id":1,"result":{"ok":true}}"#)
                == .response(id: 1, resultJSON: #"{"ok":true}"#, errorMessage: nil)
        )
        #expect(
            WarmCodexAppServerPool.parseServerMessage(#"{"method":"item/started","params":{"threadId":"t-1","item":{"type":"agentMessage"}}}"#)
                == .itemStarted(threadID: "t-1", itemType: "agentMessage", allowed: true)
        )
        #expect(
            WarmCodexAppServerPool.parseServerMessage(#"{"method":"item/started","params":{"threadId":"t-1","item":{"type":"commandExecution"}}}"#)
                == .itemStarted(threadID: "t-1", itemType: "commandExecution", allowed: false)
        )
        #expect(
            WarmCodexAppServerPool.parseServerMessage(#"{"id":99,"method":"item/commandExecution/requestApproval","params":{}}"#)
                == .serverRequest(id: 99, method: "item/commandExecution/requestApproval")
        )
        #expect(
            WarmCodexAppServerPool.parseServerMessage(#"{"method":"item/agentMessage/delta","params":{"threadId":"t-1","delta":"click 10,20"}}"#)
                == .textDelta(threadID: "t-1", delta: "click 10,20")
        )
        #expect(
            WarmCodexAppServerPool.parseServerMessage(#"{"method":"turn/completed","params":{"threadId":"t-1","turn":{"status":"completed"}}}"#)
                == .turnCompleted(threadID: "t-1", status: "completed", errorMessage: nil)
        )

        let args = WarmCodexAppServerPool.appServerArguments(
            extraDisabledFlags: ["custom_tool"],
            disabledMCPServers: ["chrome-devtools"]
        )
        #expect(args.contains("custom_tool"))
        #expect(args.contains("mcp_servers.chrome-devtools.enabled=false"))
    }

    @Test("WarmCodexAppServerPool executes multi-turn warm JSON-RPC against a mock server and rejects unauthorized items")
    func warmCodexMockMultiTurn() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-mock-codex-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let scriptURL = dir.appendingPathComponent("mock-codex")
        let script = """
        #!/usr/bin/env python3
        import json, sys
        args = sys.argv[1:]
        if args == ["features", "list"]:
            print("shell_tool stable true")
            print("apps stable true")
            sys.exit(0)
        if args == ["--version"]:
            print("codex-cli 0.178.0")
            sys.exit(0)
        if "features" in args and "list" in args:
            print("shell_tool stable false")
            print("apps stable false")
            sys.exit(0)
        if "mcp" in args and "list" in args:
            print("[]")
            sys.exit(0)
        if args and args[0] == "app-server":
            turn_count = 0
            for raw in sys.stdin:
                msg = json.loads(raw)
                method = msg.get("method")
                mid = msg.get("id")
                if method == "initialize":
                    print(json.dumps({"id": mid, "result": {}}), flush=True)
                elif method == "account/read":
                    print(json.dumps({"id": mid, "result": {"account": {"type": "chatgpt"}}}), flush=True)
                elif method == "thread/start":
                    print(json.dumps({"id": mid, "result": {"thread": {"id": "thr-1"}, "approvalPolicy": "never", "sandbox": {"type": "readOnly"}}}), flush=True)
                elif method == "turn/start":
                    turn_count += 1
                    print(json.dumps({"id": mid, "result": {"turn": {"id": f"turn-{turn_count}"}}}), flush=True)
                    print(json.dumps({"method": "item/started", "params": {"threadId": "thr-1", "item": {"type": "agentMessage"}}}), flush=True)
                    print(json.dumps({"method": "item/agentMessage/delta", "params": {"threadId": "thr-1", "delta": f"ok-{turn_count}"}}), flush=True)
                    print(json.dumps({"method": "turn/completed", "params": {"threadId": "thr-1", "turn": {"status": "completed"}}}), flush=True)
            sys.exit(0)
        sys.exit(1)
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        // Not what is tested; starting the mock takes over 10 s on a busy 3-core CI runner.
        let pool = WarmCodexAppServerPool()
        let first = await pool.runTurn(
            binaryPath: scriptURL.path,
            model: "gpt-6-luna",
            systemPrompt: "sys",
            userText: "hello",
            imageDataURL: nil,
            timeoutSeconds: 60,
            onDelta: { _ in }
        )
        #expect(first?.text == "ok-1")
        #expect(await pool.isWarm(for: scriptURL.path) == true)

        let second = await pool.runTurn(
            binaryPath: scriptURL.path,
            model: "gpt-6-luna",
            systemPrompt: "sys",
            userText: "again",
            imageDataURL: nil,
            timeoutSeconds: 60,
            onDelta: { _ in }
        )
        #expect(second?.text == "ok-2")
        await pool.shutdownAll()
        #expect(await pool.isWarm(for: scriptURL.path) == false)
    }

    // MARK: - 3. AgentSession AX-first zero-capture fast path

    private actor CaptureCounter: ScreenCapturing {
        var count = 0
        func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame {
            try await capture(maxDimension: maxDimension, blackoutBundleIDs: blackoutBundleIDs, incognitoShieldEnabled: true)
        }
        func capture(maxDimension: Int, blackoutBundleIDs: [String], incognitoShieldEnabled: Bool) async throws -> CapturedFrame {
            count += 1
            let geo = DisplayManager.primaryDisplay()
            return CapturedFrame(geometry: geo, imageData: Data([0xFF, 0xD8, 0xFF]), mimeType: "image/jpeg", cgImage: nil, thumbnail16x16: [])
        }
    }

    private final class DoneOncePlanner: VisionPlannerClient, @unchecked Sendable {
        func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
            PlannerResponse(
                toolCalls: [ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"done"}"#)],
                assistantText: "done",
                modelUsed: "mock",
                latencyMs: 1
            )
        }
        func ping() async throws -> PingResult {
            PingResult(ok: true, provider: .demo, model: "mock", latencyMs: 1, message: "ok")
        }
    }

    @Test("AgentSession skips screen capture on step 1 in AX-first mode when >=2 elements exist, but captures for charts")
    func axFirstZeroCaptureAndChartGuard() async {
        let richAX: @Sendable (DisplayGeometry) -> AccessibilitySnapshot = { _ in
            AccessibilitySnapshot(
                windowContext: WindowContextSnapshot(frontmostAppName: "Notes", frontmostBundleID: "com.apple.Notes", windowTitle: "Notes"),
                elements: [
                    UIElementSummary(elementID: 1, role: "AXButton", title: "New", label: "New", value: "", frameX: 10, frameY: 10, frameWidth: 60, frameHeight: 24, normalizedCenterX: 50, normalizedCenterY: 50),
                    UIElementSummary(elementID: 2, role: "AXTextArea", title: "Body", label: "Body", value: "", frameX: 10, frameY: 50, frameWidth: 400, frameHeight: 300, normalizedCenterX: 250, normalizedCenterY: 250),
                ]
            )
        }

        var cfg = ZeusConfig()
        cfg.provider = .demo
        cfg.reviewMode = .dryRun
        cfg.fastCommandRoutingEnabled = false
        cfg.useStreamingCommands = false
        cfg.preferAXFirstOnDemandVision = true
        cfg.includeAccessibilityContext = true
        cfg.maxSteps = 1

        let counter1 = CaptureCounter()
        let axSession = AgentSession(
            goal: "click the New button",
            config: cfg,
            planner: DoneOncePlanner(),
            capturer: counter1,
            inputDriver: DryRunInputDriver(),
            contextProvider: richAX
        )
        _ = await axSession.run(autoDenyConfirmations: true)
        #expect(await counter1.count == 0)

        let counter2 = CaptureCounter()
        let chartSession = AgentSession(
            goal: "point the top and bottom on this chart",
            config: cfg,
            planner: DoneOncePlanner(),
            capturer: counter2,
            inputDriver: DryRunInputDriver(),
            contextProvider: richAX
        )
        _ = await chartSession.run(autoDenyConfirmations: true)
        #expect(await counter2.count == 1)
    }

    // MARK: - 4. AgentSession + ConcurrentTaskArbiter serialization

    @Test("ConcurrentTaskArbiter serializes overlapping input across two concurrent lanes")
    func concurrentArbiterSerializesTwoSessions() async throws {
        let arbiter = ConcurrentTaskArbiter(maxConcurrentLanes: 3)
        actor OverlapProbe {
            var active = 0
            var maxObserved = 0
            func run() async {
                active += 1
                if active > maxObserved { maxObserved = active }
                try? await Task.sleep(for: .milliseconds(25))
                active -= 1
            }
        }
        let probe = OverlapProbe()
        #expect(await arbiter.tryAcquireLane(id: "a", targetApp: "Safari") == true)
        #expect(await arbiter.tryAcquireLane(id: "b", targetApp: "Notes") == true)

        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await arbiter.withInputLock(laneID: "a") {
                    await probe.run()
                }
            }
            group.addTask {
                try await arbiter.withInputLock(laneID: "b") {
                    await probe.run()
                }
            }
            try await group.waitForAll()
        }
        await arbiter.releaseLane(id: "a")
        await arbiter.releaseLane(id: "b")
        #expect(await probe.maxObserved == 1)
        #expect(await arbiter.activeLaneCount == 0)
    }

    // MARK: - 5. AppController multi-lane state & emergency stop

    @MainActor
    @Test("AppController exposes activeLaneCount and emergencyStop resets all lanes cleanly")
    func appControllerMultiLaneAndStop() async {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-ctrl-v24-\(UUID().uuidString)")
        let store = ConfigStore(configURL: tempDir.appendingPathComponent("config.json"))
        var cfg = ZeusConfig()
        cfg.provider = .demo
        cfg.allowConcurrentLanes = true
        cfg.reviewMode = .dryRun
        try? store.save(cfg)

        let controller = AppController(configStore: store)
        #expect(controller.activeLaneCount == 0)
        controller.startSession(goal: "Demo step", useFakeDemo: true)
        #expect(controller.activeLaneCount == 1)
        controller.emergencyStop()
        #expect(controller.activeLaneCount == 0)
        #expect(controller.isRunning == false)

        let smoke = controller.smokeSummarySnapshot()
        #expect(smoke["activeLaneCount"] as? Int == 0)
        #expect(smoke["version"] as? String == zeusVersion)
    }

    // MARK: - 6. GazeTracker reset/summary & GazeCalibrationModel 9-dot state machine

    @MainActor
    @Test("GazeCalibrationModel steps cleanly through all 9 dots and GazeTracker resets cleanly")
    func gazeCalibrationStateMachine() {
        GazeTracker.shared.resetCalibration()
        #expect(GazeTracker.shared.calibrationSummary == "Not calibrated")
        #expect(GazeTracker.shared.captureCurrentFeatureVector() == nil)

        let model = GazeCalibrationModel()
        #expect(model.currentDotIndex == 0)
        #expect(model.isComplete == false)
        let dummyFeatures = [Double](repeating: 0.01, count: GazeFit.minimumScales.count)
        var finished = false
        let totalSamples = GazeCalibrationModel.dotPositions.count * GazeCalibrationModel.samplesPerDot
        for i in 0..<totalSamples {
            finished = model.recordSample(dummyFeatures)
            if i < totalSamples - 1 {
                #expect(finished == false)
            }
        }
        #expect(finished == true)
        #expect(model.isComplete == true)
        #expect(model.progressFraction == 1.0)
        model.reset()
        #expect(model.currentDotIndex == 0)
        #expect(model.isComplete == false)
    }

    // MARK: - 7. Borrowed shortcut conflict filter

    @Test("Borrowed shortcut IDs are excluded from active conflict warnings while unborrowed conflicts stay visible")
    func borrowedShortcutConflictFiltering() {
        let borrowed = [
            HelperBorrowedShortcut(symbolID: 60, name: "Select the previous input source", shortcut: "ctrl+space"),
        ]
        let reported = [
            ShortcutConflict(shortcut: "ctrl+space", zeusAction: "Voice", systemOwner: "Select the previous input source", symbolID: 60),
            ShortcutConflict(shortcut: "opt+space", zeusAction: "Command bar", systemOwner: "Spotlight", symbolID: 64),
        ]
        let borrowedIDs = Set(borrowed.map(\.symbolID))
        let active = reported.filter { !borrowedIDs.contains($0.symbolID) }
        #expect(active.count == 1)
        #expect(active.first?.symbolID == 64)
    }

    // MARK: - 8. PR #12 Codex Review Regression Tests

    @MainActor
    @Test("AppController.shouldSpeculativelyLaunchApp enforces Guide, Dry Run, and Always Confirm policies")
    func earlyLaunchSafetyPolicy() {
        var cfg = ZeusConfig()
        cfg.interactionMode = .act
        cfg.reviewMode = .safe
        #expect(AppController.shouldSpeculativelyLaunchApp("Safari", config: cfg) == true)

        cfg.reviewMode = .never
        #expect(AppController.shouldSpeculativelyLaunchApp("Safari", config: cfg) == true)

        cfg.reviewMode = .dryRun
        #expect(AppController.shouldSpeculativelyLaunchApp("Safari", config: cfg) == false)

        cfg.reviewMode = .always
        #expect(AppController.shouldSpeculativelyLaunchApp("Safari", config: cfg) == false)

        cfg.reviewMode = .safe
        cfg.interactionMode = .guide
        #expect(AppController.shouldSpeculativelyLaunchApp("Safari", config: cfg) == false)

        cfg.interactionMode = .act
        #expect(AppController.shouldSpeculativelyLaunchApp("   ", config: cfg) == false)
    }

    @Test("WarmCodexAppServerPool serializes concurrent runTurn calls on a single warm subprocess")
    func warmCodexConcurrentTurnsSerialized() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-mock-codex-par-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let scriptURL = dir.appendingPathComponent("mock-codex")
        let script = """
        #!/usr/bin/env python3
        import json, sys, time
        args = sys.argv[1:]
        if args == ["features", "list"]:
            print("shell_tool stable true")
            sys.exit(0)
        if args == ["--version"]:
            print("codex-cli 0.178.0")
            sys.exit(0)
        if "features" in args and "list" in args:
            print("shell_tool stable false")
            sys.exit(0)
        if "mcp" in args and "list" in args:
            print("[]")
            sys.exit(0)
        if args and args[0] == "app-server":
            seq = 0
            for raw in sys.stdin:
                msg = json.loads(raw)
                method = msg.get("method")
                mid = msg.get("id")
                if method == "initialize":
                    print(json.dumps({"id": mid, "result": {}}), flush=True)
                elif method == "account/read":
                    print(json.dumps({"id": mid, "result": {"account": {"type": "chatgpt"}}}), flush=True)
                elif method == "thread/start":
                    seq += 1
                    tid = f"thr-{seq}"
                    print(json.dumps({"id": mid, "result": {"thread": {"id": tid}, "approvalPolicy": "never", "sandbox": {"type": "readOnly"}}}), flush=True)
                elif method == "turn/start":
                    tid = msg["params"]["threadId"]
                    label = msg["params"]["input"][-1]["text"]
                    time.sleep(0.05)
                    print(json.dumps({"id": mid, "result": {"turn": {"id": f"turn-{tid}"}}}), flush=True)
                    print(json.dumps({"method": "item/started", "params": {"threadId": tid, "item": {"type": "agentMessage"}}}), flush=True)
                    print(json.dumps({"method": "item/agentMessage/delta", "params": {"threadId": tid, "delta": f"reply:{label}"}}), flush=True)
                    print(json.dumps({"method": "turn/completed", "params": {"threadId": tid, "turn": {"status": "completed"}}}), flush=True)
            sys.exit(0)
        sys.exit(1)
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let pool = WarmCodexAppServerPool()
        async let r1 = pool.runTurn(
            binaryPath: scriptURL.path,
            model: "gpt-6-luna",
            systemPrompt: "sys",
            userText: "first",
            imageDataURL: nil,
            timeoutSeconds: 10,
            onDelta: { _ in }
        )
        async let r2 = pool.runTurn(
            binaryPath: scriptURL.path,
            model: "gpt-6-luna",
            systemPrompt: "sys",
            userText: "second",
            imageDataURL: nil,
            timeoutSeconds: 10,
            onDelta: { _ in }
        )
        let (first, second) = await (r1, r2)
        #expect(first?.text == "reply:first")
        #expect(second?.text == "reply:second")
        await pool.shutdownAll()
    }

    @Test("OpenAIResponsesClient omits input_image when includeImage is false or preEncodedFrameData is empty")
    func openAIResponsesHonorsIncludeImage() {
        let geo = DisplayManager.primaryDisplay()
        let emptyFrame = CapturedFrame(geometry: geo, imageData: Data(), mimeType: "image/jpeg", cgImage: nil, thumbnail16x16: [])

        let reqOmit = PlannerRequest(
            goal: "click Save",
            step: 1,
            maxSteps: 5,
            interactionMode: .act,
            frame: emptyFrame,
            windowContext: WindowContextSnapshot(),
            elements: [],
            history: [],
            steeringDirectives: [],
            correctionFeedback: nil,
            reviewMode: .safe,
            preEncodedFrameData: Data(),
            preEncodedFrameMimeType: "image/jpeg",
            includeImage: false
        )
        let payloadOmit = OpenAIResponsesClient.buildResponsesPayload(
            request: reqOmit,
            model: "gpt-6-luna",
            previousResponseID: nil,
            streaming: true
        )
        let inputOmit = (payloadOmit["input"] as? [[String: Any]])?.first?["content"] as? [[String: Any]] ?? []
        #expect(inputOmit.contains(where: { $0["type"] as? String == "input_image" }) == false)

        // Even if includeImage is true, empty frameData must never emit a broken data:image/jpeg;base64, entry.
        let reqEmpty = PlannerRequest(
            goal: "click Save",
            step: 1,
            maxSteps: 5,
            interactionMode: .act,
            frame: emptyFrame,
            windowContext: WindowContextSnapshot(),
            elements: [],
            history: [],
            steeringDirectives: [],
            correctionFeedback: nil,
            reviewMode: .safe,
            preEncodedFrameData: Data(),
            preEncodedFrameMimeType: "image/jpeg",
            includeImage: true
        )
        let payloadEmpty = OpenAIResponsesClient.buildResponsesPayload(
            request: reqEmpty,
            model: "gpt-6-luna",
            previousResponseID: nil,
            streaming: true
        )
        let inputEmpty = (payloadEmpty["input"] as? [[String: Any]])?.first?["content"] as? [[String: Any]] ?? []
        #expect(inputEmpty.contains(where: { $0["type"] as? String == "input_image" }) == false)
    }

    @Test("AgentSession keeps Notification Center context consistent during preflight checks")
    func notificationCenterPreflightConsistency() async {
        final class ScriptedNCPlanner: VisionPlannerClient, @unchecked Sendable {
            private let lock = NSLock()
            private var step = 0
            func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
                let current = lock.withLock { () -> Int in
                    step += 1
                    return step
                }
                switch current {
                case 1:
                    return PlannerResponse(
                        toolCalls: [ToolCallPayload(name: "open_notification_center", argumentsJSON: "{}")],
                        assistantText: "opening notifications",
                        modelUsed: "mock",
                        latencyMs: 1
                    )
                case 2:
                    return PlannerResponse(
                        toolCalls: [ToolCallPayload(name: "hotkey", argumentsJSON: #"{"keys":["escape"]}"#)],
                        assistantText: "closing notifications",
                        modelUsed: "mock",
                        latencyMs: 1
                    )
                default:
                    return PlannerResponse(
                        toolCalls: [ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"closed"}"#)],
                        assistantText: "closed",
                        modelUsed: "mock",
                        latencyMs: 1
                    )
                }
            }
            func ping() async throws -> PingResult {
                PingResult(ok: true, provider: .demo, model: "mock", latencyMs: 1, message: "ok")
            }
        }

        final class RecordingDriver: DesktopInputDriver, @unchecked Sendable {
            let lock = NSLock()
            var hotkeys: [[String]] = []
            func click(at point: CGPoint, button: MouseButton, clicks: Int) async throws {}
            func move(to point: CGPoint) async throws {}
            func drag(from start: CGPoint, to end: CGPoint) async throws {}
            func drawPath(_ points: [CGPoint]) async throws {}
            func typeText(_ text: String, submit: Bool) async throws {}
            func hotkey(_ keys: [String]) async throws {
                lock.withLock { hotkeys.append(keys) }
            }
            func scroll(at point: CGPoint?, deltaX: Double, deltaY: Double) async throws {}
            func openApp(_ name: String) async throws {}
            func openURL(_ urlString: String) async throws {}
            func spotlight(_ query: String) async throws {}
            func pasteText(_ text: String) async throws {}
            func holdMouse(button: MouseButton) async throws {}
            func releaseMouse(button: MouseButton) async throws {}
            func releaseAllHeld() async {}
        }

        let safariCtx: @Sendable (DisplayGeometry) -> AccessibilitySnapshot = { _ in
            AccessibilitySnapshot(
                windowContext: WindowContextSnapshot(
                    frontmostAppName: "Safari",
                    frontmostBundleID: "com.apple.Safari",
                    windowTitle: "Home"
                ),
                elements: []
            )
        }
        let ncCtx: @Sendable (DisplayGeometry) -> AccessibilitySnapshot? = { _ in
            AccessibilitySnapshot(
                windowContext: WindowContextSnapshot(
                    frontmostAppName: "Notification Center",
                    frontmostBundleID: "com.apple.notificationcenterui",
                    windowTitle: "Notification Center"
                ),
                elements: []
            )
        }

        var cfg = ZeusConfig()
        cfg.provider = .demo
        cfg.reviewMode = .safe
        cfg.fastCommandRoutingEnabled = false
        cfg.useStreamingCommands = false
        cfg.includeAccessibilityContext = true
        cfg.maxSteps = 4

        let driver = RecordingDriver()
        let session = AgentSession(
            goal: "open notification center then close it",
            config: cfg,
            planner: ScriptedNCPlanner(),
            capturer: CaptureCounter(),
            inputDriver: driver,
            contextProvider: safariCtx,
            screenLockChecker: { false },
            notificationCenterSnapshotProvider: ncCtx,
            openNotificationCenterProvider: { true }
        )

        var sawPaused = false
        let eventsTask = Task {
            for await event in session.events {
                if case .paused = event {
                    sawPaused = true
                }
            }
            return sawPaused
        }
        let outcome = await session.run(autoDenyConfirmations: true)
        let paused = await eventsTask.value
        if case .failure(let err) = outcome {
            Issue.record("Expected Notification Center flow to succeed, got \(err)")
        }
        #expect(paused == false)
        #expect(driver.lock.withLock { driver.hotkeys } == [["escape"]])
    }
}
