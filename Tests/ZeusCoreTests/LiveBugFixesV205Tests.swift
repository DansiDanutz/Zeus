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
            sleep 30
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
        #expect(hangElapsed < 3_000.0)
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
            sleep 30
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
        #expect(lingerStart.elapsedMilliseconds < 2_000.0)
        #expect(lingerActions == [.done(summary: "fast")])
    }

    @Test("ChatGPTCodexCLIClient terminates subprocess promptly when stream consumer cancels")
    func codexCancellationTerminatesSubprocess() async throws {
        let dir = try makeSafeScriptDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sleepScript = try writeExecutableScript(
            """
            #!/bin/sh
            sleep 30
            """,
            name: "mock-codex-sleep",
            in: dir
        )
        let client = ChatGPTCodexCLIClient(
            model: "gpt-6-luna",
            turnTimeoutSeconds: 10.0,
            executablePathOverride: sleepScript.path
        )
        let start = ContinuousClock.now
        let consumer = Task {
            do {
                for try await _ in client.streamNextStep(request: makePlannerRequestV205()) {}
            } catch {
                // CancellationError expected
            }
        }
        try await Task.sleep(for: .milliseconds(100))
        consumer.cancel()
        await consumer.value
        #expect(start.elapsedMilliseconds < 2_000.0)
    }

    @Test("AgentSession dry-run skips post-preview wait/inspect and rewrites unqualified done summaries")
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
            cfg.maxSteps = 3
            return cfg
        }()

        // 1. Batched wait 5.0 + inspect skipped, unqualified done rewritten
        let driver1 = DryRunInputDriver()
        let session1 = AgentSession(
            goal: "Open Calculator and compute 42 * 17",
            config: baseCfg,
            planner: ScriptedStreamPlannerV205(actions: [
                .openApp(name: "Calculator"),
                .wait(seconds: 5.0),
                .inspect(reason: "screenshot"),
                .done(summary: "Opened Calculator; next step is entering 42 * 17."),
            ]),
            capturer: StaticCapturerV205(frame: frame),
            inputDriver: driver1,
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit1.jsonl")),
            sessionsDirectory: tempDir.appendingPathComponent("sessions1"),
            closeButtonInspector: { _ in nil }
        )
        let start = ContinuousClock.now
        let res1 = await session1.run(autoDenyConfirmations: true)
        #expect(start.elapsedMilliseconds < 1_500.0)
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
            sessionsDirectory: tempDir.appendingPathComponent("sessions2"),
            closeButtonInspector: { _ in nil }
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
            sessionsDirectory: tempDir.appendingPathComponent("sessions3"),
            closeButtonInspector: { _ in nil }
        )
        let res3 = await session3.run(autoDenyConfirmations: true)
        if case let .success(summary) = res3 {
            #expect(summary == "Opened Calculator.")
        } else {
            Issue.record("Expected live safe summary success, got \(res3)")
        }
    }
}
