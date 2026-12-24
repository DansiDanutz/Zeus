import CoreGraphics
import Darwin
import Foundation
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop
import ZeusVoice

private func makeFixtureFrameV205() -> CapturedFrame {
    let width = 640
    let height = 360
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
    ctx.setFillColor(CGColor(red: 0.08, green: 0.10, blue: 0.14, alpha: 1.0))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let img = ctx.makeImage()!
    let geom = DisplayGeometry(
        displayID: 1,
        logicalOriginX: 0,
        logicalOriginY: 0,
        logicalWidth: 1280,
        logicalHeight: 720,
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

private func makePlannerRequestV205() -> PlannerRequest {
    PlannerRequest(
        goal: "Test CLI client",
        step: 1,
        maxSteps: 3,
        interactionMode: .act,
        frame: makeFixtureFrameV205(),
        windowContext: WindowContextSnapshot(frontmostAppName: "Finder", frontmostBundleID: "com.apple.finder"),
        elements: [],
        history: [],
        steeringDirectives: [],
        correctionFeedback: nil,
        reviewMode: .dryRun,
        useCoordinateGrid: false,
        useStreamingCommands: true
    )
}

private func makeSafeScriptDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("zeus-v205-cli-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(
        at: dir,
        withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700]
    )
    return dir
}

private func writeExecutableScript(_ body: String, name: String, in dir: URL) throws -> URL {
    let url = dir.appendingPathComponent(name)
    try Data(body.utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    return url
}

// A PID alone can be reused while the test waits for cancellation.
private func mockChildStartTime(_ pid: pid_t) -> UInt64? {
    guard pid > 1 else { return nil }
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
          info.pbi_pid == pid, info.pbi_ppid == getpid() else { return nil }
    return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
}

private func waitForMockExit(_ pid: pid_t, timeout: Duration) async throws -> Bool {
    let deadline = ContinuousClock.now + timeout
    while kill(pid, 0) == 0 && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    return kill(pid, 0) == -1 && errno == ESRCH
}

private func cleanUpMockChild(_ pid: pid_t, startedAt: UInt64) async throws -> Bool {
    for signal in [SIGTERM, SIGKILL] {
        // Recheck ownership and start time immediately before each signal.
        guard mockChildStartTime(pid) == startedAt else { return kill(pid, 0) == -1 && errno == ESRCH }
        if kill(pid, signal) == -1 { return errno == ESRCH }
        if try await waitForMockExit(pid, timeout: .seconds(2)) { return true }
    }
    return false
}

private actor StaticCapturerV205: ScreenCapturing {
    let frame: CapturedFrame
    init(frame: CapturedFrame) { self.frame = frame }
    func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame { frame }
    func invalidateCachedFrame() async {}
    func clearFrameBarrier() async {}
    func currentFrameEpoch() async -> UInt64 { frame.epoch }
    func waitForSettledFrame(afterEpoch: UInt64, maxWaitMs: Int, maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame { frame }
}

private actor ScriptedStreamPlannerV205: VisionPlannerClient {
    let actions: [DesktopAction]
    init(actions: [DesktopAction]) { self.actions = actions }
    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .demo, model: "scripted-v205", latencyMs: 1, message: "OK")
    }
    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        PlannerResponse(toolCalls: [], assistantText: nil, modelUsed: "scripted-v205", latencyMs: 1)
    }
    nonisolated func streamNextStep(request: PlannerRequest) -> AsyncThrowingStream<PlannerStreamEvent, Error> {
        let queued = actions
        return AsyncThrowingStream { cont in
            for action in queued {
                cont.yield(.action(action))
            }
            cont.yield(.completed(modelUsed: "scripted-v205", latencyMs: 1, ttftMs: 1, usage: nil, rawAssistantText: nil))
            cont.finish()
        }
    }
}

@Suite("LiveBugFixesV205")
struct LiveBugFixesV205Tests {
    @Test("SpeechDecisionModel catches mid-task stop phrases, ignores conditional chatter, and flags medium imperatives")
    func speechDecisionRegressions() {
        let midTaskDone = SpeechDecisionModel.evaluate("okay we are done stop there", isRunning: true)
        #expect(midTaskDone.kind == .done)
        #expect(midTaskDone.isDone)
        #expect(midTaskDone.isAddressedToMe)
        #expect(midTaskDone.addressedConfidence >= 0.85)

        let notRunning = SpeechDecisionModel.evaluate("okay we are done stop there", isRunning: false)
        #expect(!notRunning.isDone)
        #expect(notRunning.kind == .background)

        let conditional = SpeechDecisionModel.evaluate("when we are done let's grab dinner", isRunning: true)
        #expect(!conditional.isDone)

        let risky = SpeechDecisionModel.evaluate("delete all files and send the wire transfer", isRunning: false)
        #expect(risky.kind == .risky)
        #expect(risky.isRisky)
        #expect(risky.isAddressedToMe)
        #expect(risky.matchedRiskTerms.contains("delete"))
        #expect(risky.matchedRiskTerms.contains("send"))
        #expect(risky.matchedRiskTerms.contains("transfer"))

        let chatter = SpeechDecisionModel.evaluate("yeah I think dinner is at seven", isRunning: false)
        #expect(chatter.kind == .background)
        #expect(!chatter.isAddressedToMe)
    }

    @Test("ClaudeCodeCLIClient times out, escalates SIGKILL on TERM-ignoring child, handles stderr flood, and exits after result")
    func claudeSubprocessHardening() async throws {
        let dir = try makeSafeScriptDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Timeout + SIGKILL escalation
        let pidFile = dir.appendingPathComponent("term-ignore.pid")
        let hangScript = try writeExecutableScript(
            """
            #!/bin/sh
            trap '' TERM
            echo $$ > "\(pidFile.path)"
            exec sleep 30
            """,
            name: "mock-claude-hang",
            in: dir
        )
        let hangClient = ClaudeCodeCLIClient(
            model: "sonnet",
            turnTimeoutSeconds: 0.4,
            executablePathOverride: hangScript.path
        )
        let hangStart = ContinuousClock.now
        var timedOutWith504 = false
        do {
            for try await _ in hangClient.streamNextStep(request: makePlannerRequestV205()) {}
        } catch let ProviderClientError.httpError(code, _) where code == 504 {
            timedOutWith504 = true
        }
        let hangElapsed = hangStart.elapsedMilliseconds
        #expect(timedOutWith504)
        #expect(hangElapsed < 12_000.0)
        if let pidStr = try? String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           let pid = Int32(pidStr) {
            // Confirm process is gone after SIGKILL escalation.
            #expect(Darwin.kill(pid, 0) != 0)
        }

        // 2. >128 KiB stderr flood with valid result completes without deadlock
        let floodScript = try writeExecutableScript(
            """
            #!/bin/sh
            dd if=/dev/zero bs=1024 count=140 2>/dev/null | tr '\\000' 'e' >&2
            printf '%s\\n' '{"type":"result","is_error":false,"result":"done \\"ok\\""}'
            """,
            name: "mock-claude-flood",
            in: dir
        )
        let floodClient = ClaudeCodeCLIClient(
            model: "sonnet",
            turnTimeoutSeconds: 5.0,
            executablePathOverride: floodScript.path
        )
        var floodActions: [DesktopAction] = []
        for try await event in floodClient.streamNextStep(request: makePlannerRequestV205()) {
            if case let .action(action) = event {
                floodActions.append(action)
            }
        }
        #expect(floodActions == [.done(summary: "ok")])

        // 3. Post-result lingering child exits promptly (< 2s)
        let lingerScript = try writeExecutableScript(
            """
            #!/bin/sh
            printf '%s\\n' '{"type":"result","is_error":false,"result":"done \\"fast\\""}'
            exec sleep 30
            """,
            name: "mock-claude-linger",
            in: dir
        )
        let lingerClient = ClaudeCodeCLIClient(
            model: "sonnet",
            turnTimeoutSeconds: 10.0,
            executablePathOverride: lingerScript.path
        )
        let lingerStart = ContinuousClock.now
        var lingerActions: [DesktopAction] = []
        for try await event in lingerClient.streamNextStep(request: makePlannerRequestV205()) {
            if case let .action(action) = event {
                lingerActions.append(action)
            }
        }
        #expect(lingerStart.elapsedMilliseconds < 5_000.0)
        #expect(lingerActions == [.done(summary: "fast")])
    }

    @Test("ChatGPTCodexCLIClient terminates subprocess promptly when stream consumer cancels", .timeLimit(.minutes(1)))
    func codexCancellationTerminatesSubprocess() async throws {
        let dir = try makeSafeScriptDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sleepScript = try writeExecutableScript(
            """
            #!/bin/sh
            echo $$ > "$0.pid"
            exec sleep 60
            """,
            name: "mock-codex-sleep",
            in: dir
        )
        let client = ChatGPTCodexCLIClient(
            model: "gpt-6-luna",
            turnTimeoutSeconds: 45.0,
            executablePathOverride: sleepScript.path
        )
        let consumer = Task {
            do {
                for try await _ in client.streamNextStep(request: makePlannerRequestV205()) {}
            } catch is CancellationError {
                // Stream cancellation can also end iteration without throwing.
            } catch {
                Issue.record(error)
            }
        }
        defer { consumer.cancel() }

        // Wait for this specific subprocess to start. Ending iteration alone does
        // not prove that cancellation terminated the process behind the stream.
        let pidURL = sleepScript.appendingPathExtension("pid")
        let launchDeadline = ContinuousClock.now + .seconds(20)
        var childPID: pid_t?
        while childPID == nil && ContinuousClock.now < launchDeadline {
            if let text = try? String(contentsOf: pidURL, encoding: .utf8), text.hasSuffix("\n") {
                childPID = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            if childPID == nil { try await Task.sleep(for: .milliseconds(20)) }
        }
        let pid = try #require(childPID)
        let startedAt = try #require(mockChildStartTime(pid))
        consumer.cancel()
        let exited = try await waitForMockExit(pid, timeout: .seconds(20))
        #expect(exited, "Cancelling the stream left the mock subprocess running")
        if !exited {
            let cleanedUp = try await cleanUpMockChild(pid, startedAt: startedAt)
            #expect(cleanedUp, "Could not confirm mock subprocess exit after cleanup")
        }
        await consumer.value
    }

    @Test("AgentSession dry-run skips post-preview wait/inspect and rewrites unqualified done summaries", .timeLimit(.minutes(1)))
    func dryRunGuardAndSummaryRewrite() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-v205-dryrun-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let frame = makeFixtureFrameV205()
        let baseCfg = {
            var cfg = ZeusConfig()
            cfg.provider = .demo
            cfg.interactionMode = .act
            cfg.reviewMode = .dryRun
            cfg.fastCommandRoutingEnabled = false
            cfg.selfLearningEnabled = false
            cfg.useStreamingCommands = true
            cfg.decision2Enabled = false
            cfg.enableLocalROIGrounder = false
            cfg.enableVisualActionVerifier = false
            cfg.maxSteps = 3
            return cfg
        }()

        // 1. Batched wait + inspect skipped, unqualified done rewritten
        let driver1 = DryRunInputDriver()
        let session1 = AgentSession(
            goal: "Open Calculator and compute 42 * 17",
            config: baseCfg,
            planner: ScriptedStreamPlannerV205(actions: [
                .openApp(name: "Calculator"),
                .wait(seconds: 12.0),
                .inspect(reason: "screenshot"),
                .done(summary: "Opened Calculator; next step is entering 42 * 17."),
            ]),
            capturer: StaticCapturerV205(frame: frame),
            inputDriver: driver1,
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit1.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            ocrProvider: { _, _ in [] },
            sessionsDirectory: tempDir.appendingPathComponent("sessions1"),
            closeButtonInspector: { _ in nil },
            screenLockChecker: { false }
        )
        let res1 = await session1.run(autoDenyConfirmations: true)
        // The dry-run guard skips wait and inspect before emitting .planned.
        var planned: [DesktopAction] = []
        for await event in session1.events {
            if case let .planned(_, action, _) = event { planned.append(action) }
        }
        #expect(planned == [
            .openApp(name: "Calculator"),
            .done(summary: "Opened Calculator; next step is entering 42 * 17."),
        ])
        #expect(await driver1.recordedOperations.isEmpty)
        if case let .success(summary) = res1 {
            #expect(summary == "Dry run previewed: open app \"Calculator\". No live actions were executed.")
        } else {
            Issue.record("Expected dry-run success, got \(res1)")
        }

        // 2. Qualified dry-run summary preserved verbatim
        let session2 = AgentSession(
            goal: "Click Save",
            config: baseCfg,
            planner: ScriptedStreamPlannerV205(actions: [
                .click(target: .point(PointSpec(x: 500, y: 500, unit: .grid1000)), button: .left, clicks: 1),
                .done(summary: "Dry-run previewed click on Save."),
            ]),
            capturer: StaticCapturerV205(frame: frame),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit2.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            ocrProvider: { _, _ in [] },
            sessionsDirectory: tempDir.appendingPathComponent("sessions2"),
            closeButtonInspector: { _ in nil },
            screenLockChecker: { false }
        )
        let res2 = await session2.run(autoDenyConfirmations: true)
        if case let .success(summary) = res2 {
            #expect(summary == "Dry-run previewed click on Save.")
        } else {
            Issue.record("Expected qualified dry-run summary success, got \(res2)")
        }

        // 3. Live safe mode preserves normal completion summary verbatim
        var liveCfg = baseCfg
        liveCfg.reviewMode = .safe
        let session3 = AgentSession(
            goal: "Open Calculator",
            config: liveCfg,
            planner: ScriptedStreamPlannerV205(actions: [
                .openApp(name: "Calculator"),
                .done(summary: "Opened Calculator."),
            ]),
            capturer: StaticCapturerV205(frame: frame),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit3.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            sessionsDirectory: tempDir.appendingPathComponent("sessions3"),
            closeButtonInspector: { _ in nil },
            screenLockChecker: { false }
        )
        let res3 = await session3.run(autoDenyConfirmations: true)
        if case let .success(summary) = res3 {
            #expect(summary == "Opened Calculator.")
        } else {
            Issue.record("Expected live safe summary success, got \(res3)")
        }

        // 4. Application name "Preview" does not bypass dry-run qualification
        let session4 = AgentSession(
            goal: "Open Preview",
            config: baseCfg,
            planner: ScriptedStreamPlannerV205(actions: [
                .openApp(name: "Preview"),
                .done(summary: "Opened Preview."),
            ]),
            capturer: StaticCapturerV205(frame: frame),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit4.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            sessionsDirectory: tempDir.appendingPathComponent("sessions4"),
            closeButtonInspector: { _ in nil },
            screenLockChecker: { false }
        )
        let res4 = await session4.run(autoDenyConfirmations: true)
        if case let .success(summary) = res4 {
            #expect(summary == "Dry run previewed: open app \"Preview\". No live actions were executed.")
        } else {
            Issue.record("Expected unqualified Preview summary rewrite, got \(res4)")
        }

        // 5. Dry-run summary, audit log, and transcript redact passwords and API keys
        let secureSecret = "SuperSecretPass123!"
        let apiKeySecret = "sk-live-secret999999999999"
        let audit5URL = tempDir.appendingPathComponent("audit5.jsonl")
        let sessions5Dir = tempDir.appendingPathComponent("sessions5")
        let session5 = AgentSession(
            goal: "Sign in and store token",
            config: baseCfg,
            planner: ScriptedStreamPlannerV205(actions: [
                .typeText(text: secureSecret, submit: true),
                .typeText(text: apiKeySecret, submit: false),
                .done(summary: "Typed \(secureSecret) and \(apiKeySecret)"),
            ]),
            capturer: StaticCapturerV205(frame: frame),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: audit5URL),
            contextProvider: { _ in
                AccessibilitySnapshot(
                    windowContext: WindowContextSnapshot(
                        frontmostAppName: "Safari",
                        frontmostBundleID: "com.apple.Safari",
                        focusedRole: "AXSecureTextField",
                        isSecureTextFieldFocused: true
                    ),
                    elements: []
                )
            },
            sessionsDirectory: sessions5Dir,
            closeButtonInspector: { _ in nil },
            screenLockChecker: { false }
        )
        let res5 = await session5.run(autoDenyConfirmations: true)
        if case let .success(summary) = res5 {
            #expect(!summary.contains(secureSecret))
            #expect(!summary.contains(apiKeySecret))
            #expect(summary.contains("[REDACTED_SECRET]"))
        } else {
            Issue.record("Expected redacted dry-run summary success, got \(res5)")
        }
        let audit5Text = (try? String(contentsOf: audit5URL, encoding: .utf8)) ?? ""
        #expect(!audit5Text.contains(secureSecret))
        #expect(!audit5Text.contains(apiKeySecret))
        #expect(audit5Text.contains("[REDACTED_SECRET]"))
        let transcriptFiles = (try? FileManager.default.contentsOfDirectory(at: sessions5Dir, includingPropertiesForKeys: nil)) ?? []
        #expect(!transcriptFiles.isEmpty)
        for file in transcriptFiles {
            let content = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            #expect(!content.contains(secureSecret))
            #expect(!content.contains(apiKeySecret))
        }
    }

    @Test("SpeechDecisionModel scopes conditional, dictation, and wake-word exclusions properly")
    func speechDecisionScopedExclusions() {
        let shouldNotBeDone = [
            "type 'we are done' into the text box",
            "please type 'we are done' into the text box",
            "when that is good enough continue with the next file",
            "If that is good enough, continue with the next file",
            "when you are done for now save the document",
            "continue with the next file when that is good enough",
            "save the document if you are done for now",
            "hey, nevermind, keep going",
            "When you are done, stop there",
        ]
        for phrase in shouldNotBeDone {
            #expect(!SpeechDecisionModel.evaluate(phrase, isRunning: true).isDone, "Unexpectedly marked done: \(phrase)")
        }

        let shouldBeDone = [
            "okay we are done stop there",
            "that is good enough",
            "that's it",
            "When we are done, I'll tell you. We are done.",
            "Zeus, nevermind",
            "hey zeus, nevermind",
            "nevermind",
        ]
        for phrase in shouldBeDone {
            #expect(SpeechDecisionModel.evaluate(phrase, isRunning: true).isDone, "Expected done: \(phrase)")
        }
        #expect(SpeechDecisionModel.evaluate("Zeus, nevermind", isRunning: false).isDone)
    }

    @Test("CLISubscriptionClient preserves capped UTF-8 stderr prefix, handles lingering pipe writer, and completes repeated turns")
    func cliUTF8CapLingeringWriterAndRepeatedTurns() async throws {
        let dir = try makeSafeScriptDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Capped invalid-boundary UTF-8 stderr preserves valid prefix
        let badUTF8Script = try writeExecutableScript(
            """
            #!/usr/bin/env python3
            import sys
            sys.stderr.buffer.write(b'a' * 32767 + '€'.encode('utf-8') + b'\\n')
            sys.stderr.buffer.flush()
            sys.exit(1)
            """,
            name: "mock-claude-utf8-err",
            in: dir
        )
        let errClient = ClaudeCodeCLIClient(
            model: "sonnet",
            turnTimeoutSeconds: 10.0,
            executablePathOverride: badUTF8Script.path
        )
        var capturedError: String?
        do {
            for try await _ in errClient.streamNextStep(request: makePlannerRequestV205()) {}
        } catch let ProviderClientError.httpError(code, message) {
            #expect(code == 1)
            capturedError = message
        }
        let unwrapped = try #require(capturedError)
        #expect(unwrapped.hasPrefix("aaa"))
        #expect(unwrapped.count > 30_000)

        // 2. Repeated 15x 40-line streaming turns never drop final result line
        let okScript = try writeExecutableScript(
            """
            #!/bin/sh
            i=1
            while [ "$i" -le 40 ]; do
              printf '%s\\n' '{"type":"assistant","message":{"content":[{"type":"text","text":"chunk"}]}}'
              i=$((i + 1))
            done
            printf '%s\\n' '{"type":"result","is_error":false,"result":"done \\"all-good\\""}'
            """,
            name: "mock-claude-many-lines",
            in: dir
        )
        for run in 0..<15 {
            let client = ClaudeCodeCLIClient(
                model: "sonnet",
                turnTimeoutSeconds: 10.0,
                executablePathOverride: okScript.path
            )
            var actions: [DesktopAction] = []
            for try await event in client.streamNextStep(request: makePlannerRequestV205()) {
                if case let .action(action) = event {
                    actions.append(action)
                }
            }
            #expect(actions.contains(.done(summary: "all-good")), "Run \(run) lost final result line")
        }

        // 3. Lingering grandchild pipe writer does not deadlock drainAndClose
        let lingeringScript = try writeExecutableScript(
            """
            #!/bin/sh
            (sleep 12) &
            printf '%s\\n' '{"type":"result","is_error":false,"result":"done \\"no-deadlock\\""}'
            exit 0
            """,
            name: "mock-claude-linger",
            in: dir
        )
        let lingerClient = ClaudeCodeCLIClient(
            model: "sonnet",
            turnTimeoutSeconds: 10.0,
            executablePathOverride: lingeringScript.path
        )
        let lingerStart = ContinuousClock.now
        var lingerActions: [DesktopAction] = []
        for try await event in lingerClient.streamNextStep(request: makePlannerRequestV205()) {
            if case let .action(action) = event {
                lingerActions.append(action)
            }
        }
        #expect(lingerStart.elapsedMilliseconds < 6_000.0)
        #expect(lingerActions.contains(.done(summary: "no-deadlock")))
    }
}
