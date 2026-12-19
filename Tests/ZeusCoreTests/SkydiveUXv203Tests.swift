import CoreGraphics
import Foundation
import Testing
import ZeusBrain
import ZeusCore
@testable import ZeusDesktop
import ZeusMCP
@testable import ZeusUI
@testable import ZeusVoice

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
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("m1.json")),
            screenLockChecker: { false }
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
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("m2.json")),
            screenLockChecker: { false }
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
        let deadline = ContinuousClock.now + .seconds(10)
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
        let clearDeadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < clearDeadline && (controller.companionPoint != nil || controller.buddy.isVisible) {
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(controller.companionPoint == nil)
        #expect(controller.buddy.isVisible == false)

        // 3) Failed relaunch preserves .installedReadyToRelaunch and surfaces error separately.
        let installedState = UpdateCheckStatus.installedReadyToRelaunch(version: "2.0.3", bundlePath: "/nonexistent/Zeus-Missing.app")
        controller.updateStatus = installedState
        controller.relaunchApp(bundlePath: "/nonexistent/Zeus-Missing.app")
        let errDeadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < errDeadline && controller.lastUpdateErrorMessage == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(controller.updateStatus == installedState)
        #expect(controller.lastUpdateErrorMessage?.contains("Could not relaunch Zeus") == true)
    }

    @Test("Low-contrast full-frame transition plus blinking caret is not suppressed as caret-only")
    func lowContrastTransitionWithCaretNotSuppressed() {
        let base = [UInt8](repeating: 0, count: FrameLumaFingerprint.byteCount)
        var changed = [UInt8](repeating: 17, count: FrameLumaFingerprint.byteCount)
        for y in 40..<54 {
            let row = y * FrameLumaFingerprint.width
            for x in 50..<52 {
                changed[row + x] = 255
            }
        }
        #expect(FrameLumaFingerprint.isCaretBlinkOnly(base, changed) == false)
        #expect(FrameLumaFingerprint.effectiveMeanAbsoluteDifference(base, changed) > 0.06)
    }

    @Test("Dry-run AgentSession succeeds even when screenLockChecker reports locked")
    func dryRunExemptFromScreenLockStop() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-dryrun-lock-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var config = ZeusConfig()
        config.provider = .deepseek
        config.interactionMode = .act
        config.reviewMode = .dryRun
        config.includeAccessibilityContext = false
        config.selfLearningEnabled = false
        config.speedProfile = .fastest
        config.useStreamingCommands = false

        let planner = ScriptedPlanner(replies: [
            PlannerResponse(toolCalls: [ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Dry run complete"}"#)], assistantText: nil, modelUsed: "mock", latencyMs: 1),
        ])
        let session = AgentSession(
            goal: "Inspect screen",
            config: config,
            planner: planner,
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl")),
            sessionsDirectory: tempDir.appendingPathComponent("sessions"),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json")),
            screenLockChecker: { true }
        )
        let result = await session.run(autoDenyConfirmations: true)
        guard case let .success(summary) = result else {
            Issue.record("Expected dry-run session to succeed on locked screen, got \(result)")
            return
        }
        #expect(summary == "Dry run complete")
        #expect(await planner.callCount == 1)
    }

    @Test("Empty plan on final step of budget fails closed instead of reporting max steps reached")
    func finalStepEmptyPlanFailsClosed() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-final-empty-\(UUID().uuidString)", isDirectory: true)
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
        config.maxSteps = 2

        let clickReply = PlannerResponse(toolCalls: [ToolCallPayload(name: "click", argumentsJSON: #"{"target":{"x":500,"y":500}}"#)], assistantText: nil, modelUsed: "mock", latencyMs: 1)
        let emptyReply = PlannerResponse(toolCalls: [], assistantText: nil, modelUsed: "mock", latencyMs: 1)

        let planner = ScriptedPlanner(replies: [clickReply, emptyReply, emptyReply, emptyReply])
        let session = AgentSession(
            goal: "Click then stall",
            config: config,
            planner: planner,
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl")),
            sessionsDirectory: tempDir.appendingPathComponent("sessions"),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json")),
            screenLockChecker: { false }
        )
        let result = await session.run(autoDenyConfirmations: true)
        guard case .failure = result else {
            Issue.record("Expected final-step empty plan to fail closed, got \(result)")
            return
        }
    }

    @Test("Legacy ScreenAnnotation JSON normalizes annotationID on decode and erases via @step")
    @MainActor
    func legacyAnnotationIDNormalizedOnDecodeAndErase() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-legacy-ann-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let json = #"{"id":"ann-1","style":"circle","logicalX":100,"logicalY":120,"label":"Step 1","annotationID":"@step","keep":true}"#
        let decoded = try JSONDecoder().decode(ScreenAnnotation.self, from: Data(json.utf8))
        #expect(decoded.annotationID == "step")

        let controller = AppController(
            configStore: ConfigStore(configURL: tempDir.appendingPathComponent("config.json")),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json"))
        )
        controller.config.showCompanionPointer = false
        #expect(controller.applyExternalAnnotation(decoded) == 1)
        #expect(controller.eraseExternalAnnotation(id: "@step") == 0)
    }

    @Test("CoreGraphicsInputDriver clears held pointer state when screen lock blocks releaseAllHeld")
    func releaseAllHeldClearsStateWhenLocked() async {
        let driver = CoreGraphicsInputDriver(mouseSpeed: .instant, screenLockChecker: { true })
        driver.setHeldPointerButtonForTesting(.left)
        #expect(driver.heldPointerButtonForTesting == .left)
        await driver.releaseAllHeld()
        #expect(driver.heldPointerButtonForTesting == nil)
    }

    @Test("AppController retains recorded external frontmost PID when confirmation opens while Zeus is frontmost")
    @MainActor
    func confirmationRestoresRecordedExternalFrontmostPID() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-frontmost-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let controller = AppController(
            configStore: ConfigStore(configURL: tempDir.appendingPathComponent("config.json")),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json"))
        )
        var currentPID: pid_t = 55555
        var activatedPIDs: [pid_t] = []
        controller.frontmostAppPIDProvider = { currentPID }
        controller.activateAppHandler = { pid in
            activatedPIDs.append(pid)
            return true
        }

        // Capture external app PID before HUD activates Zeus.
        controller.recordExternalFrontmostAppIfNeeded()
        // Zeus is now frontmost when confirmation appears.
        currentPID = ProcessInfo.processInfo.processIdentifier
        controller.presentConfirmation(
            step: 1,
            action: .click(target: .point(.init(x: 400, y: 400)), button: .left, clicks: 1),
            reason: "Restore external focus",
            armDelayMs: 0
        )
        controller.denyConfirmation()
        #expect(activatedPIDs == [55555])

        // Allow also restores the previously captured external PID.
        controller.presentConfirmation(
            step: 2,
            action: .click(target: .point(.init(x: 400, y: 400)), button: .left, clicks: 1),
            reason: "Restore on allow",
            armDelayMs: 0
        )
        controller.approveConfirmation(sessionWide: false, fromUserClick: true)
        #expect(activatedPIDs == [55555, 55555])
    }

    @Test("HUDDodgePolicy tries above-target placement before clamping to the bottom edge")
    func hudDodgePrefersAboveTargetBeforeBottomFallback() {
        let visible = CGRect(x: 0, y: 0, width: 768, height: 1000)
        let hud = CGRect(x: 192, y: 16, width: 384, height: 52)
        // AppKit target y=40 -> logical CG y = 1000 - 40 = 960
        let dodged = HUDDodgePolicy.dodgedFrame(
            forTargetLogicalPoint: CGPoint(x: 384, y: 960),
            hudFrameAppKit: hud,
            visibleFrameAppKit: visible,
            primaryScreenHeight: 1000
        )
        #expect(dodged != nil)
        if let dodged {
            #expect(dodged.origin.y == 58)
            #expect(!dodged.contains(CGPoint(x: 384, y: 40)))
            #expect(visible.contains(dodged))
        }
    }

    @Test("OverlayWindowController.resolvedAnchor preserves zero and negative multi-display coordinates")
    @MainActor
    func resolvedAnchorPreservesNegativeAndZeroCoordinates() {
        let fallback = CGRect(x: 100, y: 200, width: 300, height: 52)
        let negative = OverlayWindowController.resolvedAnchor(
            anchoredCenterX: -400,
            anchoredTopY: -8,
            fallbackFrame: fallback
        )
        #expect(negative.centerX == -400)
        #expect(negative.topY == -8)

        let zero = OverlayWindowController.resolvedAnchor(
            anchoredCenterX: 0,
            anchoredTopY: 0,
            fallbackFrame: fallback
        )
        #expect(zero.centerX == 0)
        #expect(zero.topY == 0)

        let unset = OverlayWindowController.resolvedAnchor(
            anchoredCenterX: nil,
            anchoredTopY: nil,
            fallbackFrame: fallback
        )
        #expect(unset.centerX == fallback.midX)
        #expect(unset.topY == fallback.maxY)
    }

    @Test("VADOnsetBuffer retains first speech frame across nine 21ms bursts separated by eight 42ms gaps")
    func vadOnsetBufferRetainsFirstSpeechFrameAcrossGaps() {
        var machine = VADStateMachine(config: VADConfig.forSpeedProfile(.careful))
        var onsetBuffer = VADOnsetBuffer<Int>(leadCapacityMs: 300, maxPendingMs: 2500)
        var clock = 0
        var frameID = 0
        var triggeredOn: Int?

        // Push a lead-in silence frame first.
        frameID += 1
        clock += 21
        #expect(machine.processFrame(rms: 0.005, durationMs: 21, totalElapsedMs: clock) == .none)
        onsetBuffer.recordIdle(frameID, durationMs: 21)

        var firstSpeechFrameID: Int?
        for burst in 0..<9 {
            frameID += 1
            if firstSpeechFrameID == nil { firstSpeechFrameID = frameID }
            clock += 21
            let speechAction = machine.processFrame(rms: 0.1, durationMs: 21, totalElapsedMs: clock)
            if case .speechStarted = speechAction {
                triggeredOn = frameID
                break
            }
            #expect(machine.phase == .pendingSpeech)
            onsetBuffer.recordPending(frameID, durationMs: 21)

            if burst < 8 {
                for _ in 0..<2 {
                    frameID += 1
                    clock += 21
                    #expect(machine.processFrame(rms: 0.01, durationMs: 21, totalElapsedMs: clock) == .none)
                    #expect(machine.phase == .pendingSpeech)
                    onsetBuffer.recordPending(frameID, durationMs: 21)
                }
            }
        }

        #expect(triggeredOn != nil)
        let drained = onsetBuffer.drainOnSpeechStarted()
        #expect(firstSpeechFrameID != nil)
        if let firstSpeechFrameID {
            #expect(drained.contains(firstSpeechFrameID))
        }
    }

    @Test("AudioRecorder.runCancellableStartWithFallback aborts raw-mic fallback when stopped concurrently")
    func cancellableStartWithFallbackAbortsAfterStop() throws {
        var isCurrent = true
        var cleanupPrimaryCalled = false
        var fallbackCalled = false
        var cleanupAllCalled = false

        let started = try AudioRecorder.runCancellableStartWithFallback(
            isCurrentGeneration: { isCurrent },
            startPrimary: {
                // Simulate stopContinuousVAD() firing while VoiceProcessingIO fails to start.
                isCurrent = false
                throw AudioRecorderError.engineStartFailed("VPIO failed")
            },
            shouldFallback: { _ in true },
            cleanupPrimary: { cleanupPrimaryCalled = true },
            startFallback: { fallbackCalled = true },
            cleanupAll: { cleanupAllCalled = true }
        )

        #expect(started == false)
        #expect(cleanupPrimaryCalled == true)
        #expect(fallbackCalled == false)
        #expect(cleanupAllCalled == true)
    }

    @Test("Disconnected vertical strokes inside a 4x24 box are not suppressed as a caret blink")
    func disconnectedVerticalStrokesNotSuppressed() {
        let base = [UInt8](repeating: 0, count: FrameLumaFingerprint.byteCount)
        var changed = base
        for y in 40..<64 {
            let row = y * FrameLumaFingerprint.width
            changed[row + 50] = 255
            changed[row + 53] = 255
        }
        #expect(FrameLumaFingerprint.isCaretBlinkOnly(base, changed) == false)
        #expect(FrameLumaFingerprint.effectiveMeanAbsoluteDifference(base, changed) > 0.0)
    }

    @Test("VADStateMachine resets pre-playback pending speech so playback start cannot trigger a premature barge-in")
    func prePlaybackPendingSpeechDoesNotTriggerBargeIn() {
        var machine = VADStateMachine(config: VADConfig.forSpeedProfile(.careful))
        #expect(machine.processFrame(rms: 0.10, durationMs: 43, totalElapsedMs: 43) == .none)
        #expect(machine.processFrame(rms: 0.10, durationMs: 43, totalElapsedMs: 86) == .none)
        #expect(machine.phase == .pendingSpeech)

        machine.setSpeakerActive(true, elapsedMs: 86)
        #expect(machine.phase == .idle)
        #expect(machine.processFrame(rms: 0.10, durationMs: 43, totalElapsedMs: 129) == .none)
        #expect(machine.processFrame(rms: 0.30, durationMs: 43, totalElapsedMs: 172) == .none)
        #expect(machine.phase == .pendingSpeech)
    }

    @Test("VADOnsetBuffer sized for custom 3000ms speechMinDurationMs retains frame 1 across 70x43ms speech frames")
    func vadOnsetBufferScalesForLongSpeechMinDuration() {
        let config = VADConfig(speechMinDurationMs: 3000)
        var onsetBuffer = VADOnsetBuffer<Int>(
            leadCapacityMs: 300,
            maxPendingMs: VADOnsetBuffer<Int>.pendingBufferCapacityMs(for: config)
        )
        for frame in 1...69 {
            onsetBuffer.recordPending(frame, durationMs: 43)
        }
        let drained = onsetBuffer.drainOnSpeechStarted()
        #expect(drained.first == 1)
        #expect(drained.count == 69)
    }

    @Test("VADOnsetBuffer.clear discards stale pending frames after a failed open")
    func vadOnsetBufferClearDropsStalePendingFrames() {
        var onsetBuffer = VADOnsetBuffer<Int>(leadCapacityMs: 300, maxPendingMs: 2500)
        onsetBuffer.recordPending(101, durationMs: 40)
        onsetBuffer.recordPending(102, durationMs: 40)
        onsetBuffer.clear()
        onsetBuffer.recordPending(201, durationMs: 40)
        let drained = onsetBuffer.drainOnSpeechStarted()
        #expect(drained == [201])
    }

    @Test("AudioRecorder.shouldTearDown refuses to tear down a newer start generation")
    func shouldTearDownProtectsNewerStartGeneration() {
        #expect(AudioRecorder.shouldTearDown(currentGeneration: 3, stopGeneration: 2) == false)
        #expect(AudioRecorder.shouldTearDown(currentGeneration: 2, stopGeneration: 2) == true)
        #expect(AudioRecorder.shouldTearDown(currentGeneration: 1, stopGeneration: 2) == true)
    }
}
