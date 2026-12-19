import CoreGraphics
import Foundation
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop
import ZeusMCP
import ZeusUI
import ZeusVoice

@Suite("SkydiveUXv203")
struct SkydiveUXv203Tests {
    private actor ScriptedPlanner: VisionPlannerClient {
        private(set) var callCount = 0
        private(set) var lastRequest: PlannerRequest?
        private let replies: [PlannerResponse]

        init(replies: [PlannerResponse]) {
            self.replies = replies
        }

        func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
            lastRequest = request
            let reply = replies[min(callCount, replies.count - 1)]
            callCount += 1
            return reply
        }

        func ping() async throws -> PingResult {
            PingResult(ok: true, provider: .deepseek, model: "mock", latencyMs: 1, message: "OK")
        }
    }

    private func makeLumaFrame(blocks: [(x: Int, y: Int, w: Int, h: Int)], value: UInt8 = 240) -> [UInt8] {
        var frame = [UInt8](repeating: 10, count: FrameLumaFingerprint.byteCount)
        for block in blocks {
            for y in block.y..<(block.y + block.h) {
                let row = y * FrameLumaFingerprint.width
                for x in block.x..<(block.x + block.w) {
                    frame[row + x] = value
                }
            }
        }
        return frame
    }

    private func feedVAD(
        _ machine: inout VADStateMachine,
        clock: inout Int,
        rms: Float,
        milliseconds: Int
    ) -> [VADAction] {
        var actions: [VADAction] = []
        for _ in 0..<(milliseconds / 10) {
            clock += 10
            let action = machine.processFrame(rms: rms, durationMs: 10, totalElapsedMs: clock)
            if action != .none { actions.append(action) }
        }
        return actions
    }

    @Test("ScreenAnnotation.normalizeID is idempotent on mixed whitespace and @ tokens")
    func annotationIDNormalizationIsIdempotent() {
        let cases: [(input: String, expected: String)] = [
            ("@step", "step"),
            ("@ @step@ @", "step"),
            ("  @@alpha-1@@ \n ", "alpha-1"),
            ("step", "step"),
            ("@  @", ""),
            ("   ", ""),
        ]
        for item in cases {
            let once = ScreenAnnotation.normalizeID(item.input)
            let twice = ScreenAnnotation.normalizeID(once)
            #expect(once == item.expected)
            #expect(twice == once)
        }
    }

    @Test("CoreGraphicsInputDriver types Calculator expressions per-char and keeps grapheme clusters intact")
    func typingUTF16Chunking() {
        #expect(CoreGraphicsInputDriver.isCalculatorOrShortInput("38*12-17") == true)
        #expect(CoreGraphicsInputDriver.isCalculatorOrShortInput("line1\nline2") == false)
        #expect(CoreGraphicsInputDriver.isCalculatorOrShortInput(String(repeating: "a", count: 50)) == false)
        #expect(CoreGraphicsInputDriver.isCalculatorOrShortInput(String(repeating: "12+34*", count: 8)) == true)

        let calcChunks = CoreGraphicsInputDriver.typingUTF16Chunks(for: "38*12-17", preferPerCharacter: true)
        #expect(calcChunks.count == 8)
        #expect(calcChunks.map { String(utf16CodeUnits: $0, count: $0.count) }.joined() == "38*12-17")

        let emojiShort = "Hi 🚀 café"
        let emojiChunks = CoreGraphicsInputDriver.typingUTF16Chunks(for: emojiShort, preferPerCharacter: true)
        #expect(emojiChunks.count == emojiShort.count)
        #expect(emojiChunks.map { String(utf16CodeUnits: $0, count: $0.count) }.joined() == emojiShort)

        let longEmoji = String(repeating: "a", count: 15) + "🚀" + "b"
        let longChunks = CoreGraphicsInputDriver.typingUTF16Chunks(for: longEmoji, preferPerCharacter: false)
        #expect(longChunks.count == 2)
        #expect(longChunks.allSatisfy { $0.count <= 16 })
        #expect(longChunks.map { String(utf16CodeUnits: $0, count: $0.count) }.joined() == longEmoji)
    }

    @Test("VAD fastest profile catches short 100ms words and bridges inter-syllable dips")
    func vadShortWordOnsetAndGapTolerance() {
        var machine = VADStateMachine(config: VADConfig.forSpeedProfile(.fastest))
        var clock = 0

        // Short 100ms word triggers onset immediately.
        let shortStart = feedVAD(&machine, clock: &clock, rms: 0.1, milliseconds: 100)
        #expect(shortStart == [.speechStarted(bargeIn: false)])

        // Two-syllable word with an 80ms plosive dip (<= 100ms maxOnsetGapMs) preserves pendingMs.
        machine.reset()
        #expect(feedVAD(&machine, clock: &clock, rms: 0.1, milliseconds: 60).isEmpty)
        #expect(feedVAD(&machine, clock: &clock, rms: 0.01, milliseconds: 80).isEmpty)
        #expect(machine.phase == .pendingSpeech)
        let bridged = feedVAD(&machine, clock: &clock, rms: 0.1, milliseconds: 40)
        #expect(bridged == [.speechStarted(bargeIn: false)])

        // Gap longer than 100ms resets pending speech.
        machine.reset()
        #expect(feedVAD(&machine, clock: &clock, rms: 0.1, milliseconds: 60).isEmpty)
        #expect(feedVAD(&machine, clock: &clock, rms: 0.01, milliseconds: 120).isEmpty)
        #expect(machine.phase == .idle)
    }

    @Test("ScreenLockInspector checks CGSSessionScreenIsLocked only and blocks AgentSession and MCP live actions")
    func screenLockGuardsDesktopControl() async throws {
        #expect(ScreenLockInspector.evaluateSessionDictionary(nil) == false)
        #expect(ScreenLockInspector.evaluateSessionDictionary(["kCGSSessionOnConsoleKey": false]) == false)
        #expect(ScreenLockInspector.evaluateSessionDictionary(["CGSSessionScreenIsLocked": false]) == false)
        #expect(ScreenLockInspector.evaluateSessionDictionary(["CGSSessionScreenIsLocked": true]) == true)
        #expect(ScreenLockInspector.evaluateSessionDictionary(["CGSSessionScreenIsLocked": NSNumber(value: 1)]) == true)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-lock-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var config = ZeusConfig()
        config.provider = .deepseek
        config.interactionMode = .act
        config.reviewMode = .safe
        config.includeAccessibilityContext = false
        config.selfLearningEnabled = false
        config.speedProfile = .fastest
        let store = ConfigStore(configURL: tempDir.appendingPathComponent("config.json"))
        try store.save(config)

        let planner = ScriptedPlanner(replies: [
            PlannerResponse(toolCalls: [ToolCallPayload(name: "click", argumentsJSON: #"{"target":{"x":500,"y":500}}"#)], assistantText: nil, modelUsed: "mock", latencyMs: 1),
        ])
        let driver = DryRunInputDriver()
        let session = AgentSession(
            goal: "Click button",
            config: config,
            planner: planner,
            capturer: SyntheticScreenCapture(),
            inputDriver: driver,
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl")),
            sessionsDirectory: tempDir.appendingPathComponent("sessions"),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json")),
            screenLockChecker: { true }
        )
        let result = await session.run(autoDenyConfirmations: true)
        guard case let .failure(err) = result else {
            Issue.record("Expected locked session to abort.")
            return
        }
        #expect(err.localizedDescription.contains("locked"))
        #expect(await planner.callCount == 0)
        #expect(await driver.recordedOperations.isEmpty)

        let mcp = MCPServer(
            configStore: store,
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl")),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json")),
            screenLockChecker: { true },
            dryRunByDefault: false
        )
        let clickResp = await mcp.handleLine(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"zeus_click","arguments":{"x":200,"y":200}}}"#)
        #expect(clickResp?.contains("\"isError\":true") == true)
        #expect(clickResp?.contains("locked") == true)
    }

    @Test("FrameLumaFingerprint suppresses contiguous vertical caret blinks while counting real dot and glyph edits")
    func caretBlinkFlickerSuppression() throws {
        let base = makeLumaFrame(blocks: [])
        let caret = makeLumaFrame(blocks: [(x: 50, y: 40, w: 2, h: 14)])
        let dot4x4 = makeLumaFrame(blocks: [(x: 50, y: 40, w: 4, h: 4)])
        let glyphI = makeLumaFrame(blocks: [(x: 50, y: 40, w: 2, h: 2), (x: 50, y: 44, w: 2, h: 10)])

        #expect(FrameLumaFingerprint.isCaretBlinkOnly(base, caret) == true)
        #expect(FrameLumaFingerprint.effectiveMeanAbsoluteDifference(base, caret) == 0.0)
        #expect(FrameLumaFingerprint.isCaretBlinkOnly(base, dot4x4) == false)
        #expect(FrameLumaFingerprint.effectiveMeanAbsoluteDifference(base, dot4x4) > 0.0)
        #expect(FrameLumaFingerprint.isCaretBlinkOnly(base, glyphI) == false)
        #expect(FrameLumaFingerprint.effectiveMeanAbsoluteDifference(base, glyphI) > 0.0)

        let geom = DisplayGeometry(logicalOriginX: 0, logicalOriginY: 0, logicalWidth: 1440, logicalHeight: 900, pixelWidth: 1440, pixelHeight: 900, backingScaleFactor: 1)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        let img = try #require(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 16, space: colorSpace, bitmapInfo: 0)?.makeImage())
        var evaluator = FrameSettleEvaluator(postActionEpoch: 1, baselineLuma: base, changeThreshold: 0.0005, settleThreshold: 0.0002, quietFramesRequired: 1, hardDeadlineMs: 500)
        let sample = RawFrameSample(epoch: 2, cgImage: img, baseGeometry: geom, luma: caret)
        let outcome = evaluator.ingest(sample, now: .now, startedAt: .now)
        guard case .waitingForChange = outcome else {
            Issue.record("Expected caret blink alone to remain waitingForChange, got \(outcome)")
            return
        }
    }

    @Test("HUDDodgePolicy dodges targets under the HUD pill cleanly within visible screen bounds")
    func hudDodgePolicyAvoidsTargets() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let topHUD = CGRect(x: 520, y: 815, width: 400, height: 52)

        // Target far from top HUD needs no dodge.
        #expect(HUDDodgePolicy.dodgedFrame(
            forTargetLogicalPoint: CGPoint(x: 720, y: 500),
            hudFrameAppKit: topHUD,
            visibleFrameAppKit: visible,
            primaryScreenHeight: 900
        ) == nil)

        // Target underneath top HUD (CG y=60 -> AppKit y=840) dodges below target inside visible frame.
        let dodgedTop = HUDDodgePolicy.dodgedFrame(
            forTargetLogicalPoint: CGPoint(x: 720, y: 60),
            hudFrameAppKit: topHUD,
            visibleFrameAppKit: visible,
            primaryScreenHeight: 900
        )
        #expect(dodgedTop != nil)
        if let dodgedTop {
            #expect(!dodgedTop.contains(CGPoint(x: 720, y: 840)))
            #expect(visible.contains(dodgedTop))
        }

        // Target under bottom HUD dodges horizontally rather than leaving visible bounds.
        let bottomHUD = CGRect(x: 520, y: 16, width: 400, height: 52)
        let dodgedBottom = HUDDodgePolicy.dodgedFrame(
            forTargetLogicalPoint: CGPoint(x: 720, y: 860),
            hudFrameAppKit: bottomHUD,
            visibleFrameAppKit: visible,
            primaryScreenHeight: 900
        )
        #expect(dodgedBottom != nil)
        if let dodgedBottom {
            #expect(!dodgedBottom.contains(CGPoint(x: 720, y: 40)))
            #expect(visible.contains(dodgedBottom))
        }
    }

    @Test("AgentSession performs one bounded re-look for mid-task empty plans while step 1 fails closed")
    func midTaskEmptyPlanRelook() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-relook-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var config = ZeusConfig()
        config.provider = .deepseek
        config.interactionMode = .act
        config.reviewMode = .safe
        config.includeAccessibilityContext = false
        config.selfLearningEnabled = false
        config.speedProfile = .fastest
        config.useStreamingCommands = false
        config.maxSteps = 5

        let emptyReply = PlannerResponse(toolCalls: [], assistantText: nil, modelUsed: "mock", latencyMs: 1)
        let clickReply = PlannerResponse(toolCalls: [ToolCallPayload(name: "click", argumentsJSON: #"{"target":{"x":500,"y":500}}"#)], assistantText: nil, modelUsed: "mock", latencyMs: 1)
        let doneReply = PlannerResponse(toolCalls: [ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Loaded and done"}"#)], assistantText: nil, modelUsed: "mock", latencyMs: 1)

        // Step 1 empty fails closed.
        let step1EmptyPlanner = ScriptedPlanner(replies: [emptyReply])
        let step1Session = AgentSession(
            goal: "Do thing",
            config: config,
            planner: step1EmptyPlanner,
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit1.jsonl")),
            sessionsDirectory: tempDir.appendingPathComponent("s1"),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("m1.json"))
        )
        let failRes = await step1Session.run(autoDenyConfirmations: true)
        guard case .failure = failRes else {
            Issue.record("Expected step-1 empty plan to fail closed.")
            return
        }

        // Step 1 click -> Step 2 empty (all 3 parse attempts) -> bounded re-look on Step 3 -> done!
        let midTaskPlanner = ScriptedPlanner(replies: [clickReply, emptyReply, emptyReply, emptyReply, doneReply])
        let midTaskSession = AgentSession(
            goal: "Click and wait",
            config: config,
            planner: midTaskPlanner,
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit2.jsonl")),
            sessionsDirectory: tempDir.appendingPathComponent("s2"),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("m2.json"))
        )
        let okRes = await midTaskSession.run(autoDenyConfirmations: true)
        guard case let .success(summary) = okRes else {
            Issue.record("Expected mid-task empty-plan re-look to recover, got \(okRes)")
            return
        }
        #expect(summary == "Loaded and done")
        #expect(await midTaskPlanner.callCount == 5)
    }

    @Test("AppController enforces ASK-9 click guard, re-evaluates live voice on buddy cleanup, and preserves relaunch state")
    @MainActor
    func appControllerConfirmationAndBuddyAndRelaunchState() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-v203-ui-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let controller = AppController(
            configStore: ConfigStore(configURL: tempDir.appendingPathComponent("config.json")),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json"))
        )
        var activatedPIDs: [pid_t] = []
        var resignCount = 0
        controller.frontmostAppPIDProvider = { 42424 }
        controller.activateAppHandler = { pid in
            activatedPIDs.append(pid)
            return true
        }
        controller.onResignHUDFocus = {
            resignCount += 1
        }
        controller.openApplicationForRelaunchHandler = { _, completion in
            completion(NSError(domain: "ZeusTest", code: 2, userInfo: [NSLocalizedDescriptionKey: "Bundle missing"]))
        }

        // 1) ASK-9 400ms accidental-click guard blocks premature click approvals, and focus returns to previous app.
        let now = ContinuousClock.now
        #expect(AppController.isConfirmationApprovalArmed(appearedAt: nil, now: now) == false)
        #expect(AppController.isConfirmationApprovalArmed(appearedAt: now, now: now.advanced(by: .milliseconds(250))) == false)
        #expect(AppController.isConfirmationApprovalArmed(appearedAt: now, now: now.advanced(by: .milliseconds(410))) == true)

        controller.presentConfirmation(step: 1, action: .click(target: .point(.init(x: 500, y: 500)), button: .left, clicks: 1), reason: "Test guard", armDelayMs: 60)
        #expect(controller.isConfirmationAllowArmed == false)
        controller.approveConfirmation(sessionWide: false, fromUserClick: true)
        #expect(controller.pendingConfirmation != nil)
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline && !controller.isConfirmationAllowArmed {
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(controller.isConfirmationAllowArmed == true)
        controller.denyConfirmation()
        #expect(controller.pendingConfirmation == nil)
        #expect(activatedPIDs == [42424])
        #expect(resignCount == 1)

        // Armed approveConfirmation also restores focus and clears confirmation state.
        controller.presentConfirmation(step: 2, action: .click(target: .point(.init(x: 500, y: 500)), button: .left, clicks: 1), reason: "Approve test", armDelayMs: 0)
        #expect(controller.isConfirmationAllowArmed == true)
        controller.approveConfirmation(sessionWide: false, fromUserClick: true)
        #expect(controller.pendingConfirmation == nil)
        #expect(activatedPIDs == [42424, 42424])
        #expect(resignCount == 2)

        // 2) MCP annotation arriving during live voice still hides buddy if user mutes before clear fires.
        controller.config.showCompanionPointer = true
        controller.isLiveVoiceMode = true
        let annotation = ScreenAnnotation(style: .circle, logicalX: 300, logicalY: 300, label: "Watch", keep: true)
        _ = controller.applyExternalAnnotation(annotation, companionClearDelayMs: 50)
        #expect(controller.buddy.isVisible == true)
        controller.isLiveVoiceMode = false
        let clearDeadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < clearDeadline && (controller.companionPoint != nil || controller.buddy.isVisible) {
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(controller.companionPoint == nil)
        #expect(controller.buddy.isVisible == false)

        // 3) Failed relaunch preserves .installedReadyToRelaunch and surfaces error separately.
        let installedState = UpdateCheckStatus.installedReadyToRelaunch(version: "2.0.3", bundlePath: "/nonexistent/Zeus-Missing.app")
        controller.updateStatus = installedState
        controller.relaunchApp(bundlePath: "/nonexistent/Zeus-Missing.app")
        let errDeadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < errDeadline && controller.lastUpdateErrorMessage == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(controller.updateStatus == installedState)
        #expect(controller.lastUpdateErrorMessage?.contains("Could not relaunch Zeus") == true)
    }
}
