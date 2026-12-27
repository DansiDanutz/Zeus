import CoreGraphics
import Foundation
import Network
import os
import SQLite3
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop
@testable import ZeusMCP
@testable import ZeusVoice

private struct AuditStubPlanner: VisionPlannerClient {
    let handler: @Sendable (PlannerRequest) async throws -> PlannerResponse

    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .demo, model: "stub", latencyMs: 1, message: "ok")
    }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        try await handler(request)
    }
}

private final class AuditStubLiveBackend: LiveMultimodalBackend, @unchecked Sendable {
    let backendName = "audit-stub"
    let maxVideoFPS = 1.0
    let audioSampleRate = 16_000
    let events: AsyncStream<LiveMultimodalEvent>
    private let continuation: AsyncStream<LiveMultimodalEvent>.Continuation
    private let responseLock = OSAllocatedUnfairLock<[String]>(initialState: [])

    var recordedResponses: [String] { responseLock.withLock { $0 } }

    init() {
        var cont: AsyncStream<LiveMultimodalEvent>.Continuation!
        self.events = AsyncStream { cont = $0 }
        self.continuation = cont
    }

    func emit(_ event: LiveMultimodalEvent) {
        continuation.yield(event)
    }

    func connect(interactionMode: InteractionMode, speakAudio: Bool) async throws {}
    func sendAudioPCM16(_ pcmData: Data, sampleRate: Int) async {}
    func sendVideoFrame(_ jpegData: Data) async {}
    func sendText(_ text: String) async {}
    func sendToolResponse(callID: String, name: String, responseJSON: String) async {
        responseLock.withLock { $0.append(responseJSON) }
    }
    func disconnect() async {
        continuation.finish()
    }
}

@Suite("AuditV2732Remediation")
struct AuditV2732RemediationTests {
    private static func tempDir(_ prefix: String = "zeus-audit-2732") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func httpExchange(port: UInt16, rawRequest: String) async throws -> String {
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        let connection = NWConnection(to: endpoint, using: .tcp)
        let queue = DispatchQueue(label: "zeus.audit.http.\(UUID().uuidString.prefix(8))")
        defer { connection.cancel() }

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let done = OSAllocatedUnfairLock(initialState: false)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if done.withLock({ let ok = !$0; $0 = true; return ok }) { cont.resume() }
                case let .failed(err):
                    if done.withLock({ let ok = !$0; $0 = true; return ok }) { cont.resume(throwing: err) }
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: Data(rawRequest.utf8), completion: .contentProcessed { err in
                if let err { cont.resume(throwing: err) } else { cont.resume() }
            })
        }

        var response = Data()
        for _ in 0..<16 {
            let chunk = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data?, Error>) in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, err in
                    if let err { cont.resume(throwing: err); return }
                    cont.resume(returning: isComplete && (data?.isEmpty ?? true) ? nil : data)
                }
            }
            guard let chunk, !chunk.isEmpty else { break }
            response.append(chunk)
            if response.count >= 4, let text = String(data: response, encoding: .utf8),
               text.contains("\r\n\r\n"),
               (text.contains("Connection: close") || text.contains("</html>")) {
                break
            }
        }
        return String(decoding: response, as: UTF8.self)
    }

    // MARK: - 1. SafetyGate

    @Test("SafetyGate detects protected windows, focused actions, fail-closed stability, and destructive dialogs/chords")
    func safetyGateProtections() {
        let vaultCtx = WindowContextSnapshot(frontmostAppName: "1Password", frontmostBundleID: "com.1password.1password", windowTitle: "Vault")
        let customBlackout = WindowContextSnapshot(frontmostAppName: "Secret", frontmostBundleID: "com.example.private", windowTitle: "Notes")
        let incognitoCtx = WindowContextSnapshot(frontmostAppName: "Chrome", frontmostBundleID: "com.google.Chrome", windowTitle: "New Tab - Incognito")
        let normalCtx = WindowContextSnapshot(frontmostAppName: "TextEdit", frontmostBundleID: "com.apple.TextEdit", windowTitle: "doc.txt")

        #expect(SafetyGate.isProtectedWindow(vaultCtx))
        #expect(SafetyGate.isProtectedWindow(customBlackout, blackoutBundleIDs: ["com.example.private"]))
        #expect(SafetyGate.isProtectedWindow(incognitoCtx, incognitoShieldEnabled: true))
        #expect(!SafetyGate.isProtectedWindow(incognitoCtx, incognitoShieldEnabled: false))
        #expect(!SafetyGate.isProtectedWindow(normalCtx))

        #expect(SafetyGate.targetsFocusedWindow(.click(target: .point(PointSpec(x: 10, y: 10)), button: .left, clicks: 1)))
        #expect(SafetyGate.targetsFocusedWindow(.typeText(text: "hi", submit: false)))
        #expect(!SafetyGate.targetsFocusedWindow(.openApp(name: "TextEdit")))
        #expect(!SafetyGate.targetsFocusedWindow(.openURL(url: "https://example.com")))
        #expect(!SafetyGate.targetsFocusedWindow(.wait(seconds: 0.1)))

        // targetIsStable hard-blocks when a known app becomes unknown; checkPreFlightStability keeps missing-bundle handling for dispatch.
        #expect(SafetyGate.checkPreFlightStability(expected: WindowContextSnapshot(), current: WindowContextSnapshot()) == .unchanged)
        #expect(SafetyGate.checkPreFlightStability(expected: WindowContextSnapshot(), current: normalCtx) == .unchanged)
        #expect(SafetyGate.targetIsStable(action: .typeText(text: "x", submit: false), expected: normalCtx, current: WindowContextSnapshot()) == false)
        let pidMismatch = WindowContextSnapshot(frontmostAppName: "TextEdit", frontmostBundleID: "com.apple.TextEdit", frontmostPID: 2)
        let pidOrig = WindowContextSnapshot(frontmostAppName: "TextEdit", frontmostBundleID: "com.apple.TextEdit", frontmostPID: 1)
        #expect(SafetyGate.checkPreFlightStability(expected: pidOrig, current: pidMismatch) == .appChanged(from: "com.apple.TextEdit", to: "com.apple.TextEdit"))

        // Empty-label clicks inside destructive dialog titles are destructive.
        let confirmDialog = WindowContextSnapshot(frontmostAppName: "Safari", frontmostBundleID: "com.apple.Safari", windowTitle: "Confirm Payment")
        #expect(SafetyGate.classifyRisk(action: .click(target: .point(PointSpec(x: 10, y: 10)), button: .left, clicks: 1), context: confirmDialog, resolvedTargetLabel: nil) == .destructive)

        // Mail send & Mail/Notes/Photos delete chords.
        let mailCtx = WindowContextSnapshot(frontmostAppName: "Mail", frontmostBundleID: "com.apple.mail", windowTitle: "New Message")
        let notesCtx = WindowContextSnapshot(frontmostAppName: "Notes", frontmostBundleID: "com.apple.notes", windowTitle: "Note")
        let photosCtx = WindowContextSnapshot(frontmostAppName: "Photos", frontmostBundleID: "com.apple.photos", windowTitle: "Library")
        let slackCtx = WindowContextSnapshot(frontmostAppName: "Slack", frontmostBundleID: "com.tinyspeck.slackmacgap", windowTitle: "general")
        #expect(SafetyGate.classifyRisk(action: .hotkey(keys: ["cmd", "shift", "d"]), context: mailCtx) == .destructive)
        #expect(SafetyGate.classifyRisk(action: .hotkey(keys: ["cmd", "return"]), context: slackCtx) == .destructive)
        #expect(SafetyGate.classifyRisk(action: .hotkey(keys: ["cmd", "backspace"]), context: mailCtx) == .destructive)
        #expect(SafetyGate.classifyRisk(action: .hotkey(keys: ["cmd", "backspace"]), context: notesCtx) == .destructive)
        #expect(SafetyGate.classifyRisk(action: .hotkey(keys: ["cmd", "backspace"]), context: photosCtx) == .destructive)
    }

    // MARK: - 2. RemoteDesktopInputDriver protected window blocking

    @Test("RemoteDesktopInputDriver blocks mutating input on protected/vault/incognito apps without naming them")
    func remoteDesktopBlocksProtectedWindows() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let auditURL = dir.appendingPathComponent("audit.jsonl")
        let driver = DryRunInputDriver()
        let contexts = [
            WindowContextSnapshot(frontmostAppName: "SecretVault", frontmostBundleID: "com.example.vault", windowTitle: "Main"),
            WindowContextSnapshot(frontmostAppName: "1Password", frontmostBundleID: "com.1password.1password", windowTitle: "Unlock"),
            WindowContextSnapshot(frontmostAppName: "Chrome", frontmostBundleID: "com.google.Chrome", windowTitle: "Bank - Incognito"),
        ]
        for ctx in contexts {
            let remote = RemoteDesktopInputDriver(
                driver: driver,
                contextProvider: { ctx },
                actionLabelProvider: { _ in "Button" },
                interactionMode: .act,
                reviewMode: .never,
                allowDestructiveInNeverMode: true,
                privacyBlackoutBundleIDs: ["com.example.vault"],
                incognitoShieldEnabled: true,
                auditLogger: AuditLogger(logURL: auditURL),
                sessionID: "remote-test"
            )
            for event in [
                RemoteInputEvent(kind: .click, x: 0.5, y: 0.5),
                RemoteInputEvent(kind: .type, text: "hello"),
                RemoteInputEvent(kind: .key, key: "a"),
                RemoteInputEvent(kind: .scroll, x: 0.5, y: 0.5, deltaY: 120),
            ] {
                #expect(await remote.handle(event) == false)
            }
        }
        #expect(await driver.recordedOperations.isEmpty)
        let auditText = try String(contentsOf: auditURL, encoding: .utf8)
        #expect(!auditText.contains("SecretVault"))
        #expect(!auditText.contains("1Password"))
        #expect(!auditText.contains("Bank - Incognito"))
    }

    // MARK: - 3. AgentSession protected window blocking & task cancellation

    @Test("AgentSession blocks pointer input on protected window and cancels cleanly while paused")
    func agentSessionBlocksProtectedAndCancelsWhenPaused() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let vault = WindowContextSnapshot(
            frontmostAppName: "SecretVault",
            frontmostBundleID: "com.example.secret",
            frontmostPID: 42,
            windowNumber: 9
        )
        var config = ZeusConfig()
        config.reviewMode = .safe
        config.interactionMode = .act
        config.fastCommandRoutingEnabled = false
        config.privacyBlackoutBundleIDs = ["com.example.secret"]
        config.maxSteps = 2

        let driver = DryRunInputDriver()
        let clickPlanner = AuditStubPlanner { _ in
            PlannerResponse(toolCalls: [ToolCallPayload(name: "click", argumentsJSON: #"{"x":100,"y":100}"#)], assistantText: nil, modelUsed: "stub", latencyMs: 1)
        }
        let session = AgentSession(
            goal: "Click the button",
            config: config,
            planner: clickPlanner,
            capturer: SyntheticScreenCapture(),
            inputDriver: driver,
            auditLogger: AuditLogger(logURL: dir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: vault, elements: []) },
            sessionsDirectory: dir,
            learningStore: SelfLearningStore(memoryURL: dir.appendingPathComponent("mem.json")),
            screenLockChecker: { false }
        )
        let result = await session.run(autoDenyConfirmations: true)
        if case .failure = result {} else { Issue.record("Expected blocked failure on protected window") }
        #expect(await driver.recordedOperations.isEmpty)

        // Task cancellation while paused must return instead of hanging.
        let pausingSession = AgentSession(
            goal: "Wait forever",
            config: config,
            planner: clickPlanner,
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: dir.appendingPathComponent("audit2.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(frontmostAppName: "TextEdit", frontmostBundleID: "com.apple.TextEdit"), elements: []) },
            sessionsDirectory: dir,
            learningStore: SelfLearningStore(memoryURL: dir.appendingPathComponent("mem2.json")),
            screenLockChecker: { false }
        )
        await pausingSession.pause(reason: "manual pause")
        let pausedTask = Task { await pausingSession.run(autoDenyConfirmations: true) }
        try await Task.sleep(for: .milliseconds(50))
        pausedTask.cancel()
        let cancelledResult = await pausedTask.value
        if case .failure = cancelledResult {} else { Issue.record("Expected cancelled task to return failure") }
    }

    // MARK: - 4. LiveMultimodalCoordinator protected window blocking

    @Test("LiveMultimodalCoordinator blocks act when a protected app is frontmost")
    func liveMultimodalBlocksProtectedApp() async throws {
        var config = ZeusConfig()
        config.interactionMode = .act
        config.reviewMode = .safe
        config.privacyBlackoutBundleIDs = ["com.example.vault"]
        let driver = DryRunInputDriver()
        let backend = AuditStubLiveBackend()
        let vault = WindowContextSnapshot(frontmostAppName: "Vault", frontmostBundleID: "com.example.vault", frontmostPID: 55)
        let coordinator = LiveMultimodalCoordinator(
            backend: backend,
            capturer: SyntheticScreenCapture(),
            inputDriver: driver,
            config: config,
            snapshotProvider: { _ in AccessibilitySnapshot(windowContext: vault, elements: []) }
        )
        try await coordinator.start()
        backend.emit(.toolCall(LiveToolCallPayload(id: "tc1", name: "act", lines: ["click 100 100"], argumentsJSON: "{}")))
        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline && backend.recordedResponses.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        await coordinator.stop()
        #expect(await driver.recordedOperations.isEmpty)
        let response = try #require(backend.recordedResponses.first)
        #expect(response.contains("Protected app"))
    }

    @Test("Live voice takes no screenshot while a protected window is in sight", arguments: [true, false])
    func liveMultimodalBlocksScreenshotOfProtectedWindow(isProtected: Bool) async throws {
        var config = ZeusConfig()
        config.interactionMode = .act
        config.reviewMode = .never
        let driver = DryRunInputDriver()
        let backend = AuditStubLiveBackend()
        let shown = WindowContextSnapshot(frontmostAppName: isProtected ? "1Password" : "Notes", windowTitle: "All items")
        let coordinator = LiveMultimodalCoordinator(
            backend: backend,
            capturer: SyntheticScreenCapture(),
            inputDriver: driver,
            config: config,
            snapshotProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(frontmostAppName: "Notes", frontmostBundleID: "com.apple.Notes", frontmostPID: 5), elements: []) },
            windowsInSight: { [shown] }
        )
        try await coordinator.start()
        backend.emit(.toolCall(LiveToolCallPayload(id: "tc1", name: "act", lines: ["press cmd+shift+3"], argumentsJSON: "{}")))
        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline && backend.recordedResponses.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        await coordinator.stop()
        let response = try #require(backend.recordedResponses.first)
        #expect(await driver.recordedOperations.isEmpty == isProtected, "\(response)")
        #expect(response.contains(WindowOwner.screenshotRefusal) == isProtected, "\(response)")
    }

    // MARK: - 5. MCPServer local-only provider pinning

    @Test("MCPServer zeus_run_task rejects cloud provider override when saved config is local-only")
    func mcpRejectsCloudProviderEscalation() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let configStore = ConfigStore(configURL: dir.appendingPathComponent("config.json"))
        var cfg = ZeusConfig()
        cfg.provider = .ollama
        cfg.model = "qwen3-vl:8b-instruct"
        try configStore.save(cfg)

        let server = MCPServer(
            configStore: configStore,
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: dir.appendingPathComponent("audit.jsonl")),
            learningStore: SelfLearningStore(memoryURL: dir.appendingPathComponent("mem.json")),
            historyStore: HistoryStore(directory: dir.appendingPathComponent("sessions"))
        )
        let line = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"zeus_run_task","arguments":{"goal":"hi","provider":"openai"}}}"#
        let reply = try #require(await server.handleLine(line))
        #expect(reply.contains("policy_clamped"))
        #expect(reply.contains("Local-only privacy policy active"))
    }

    // MARK: - 6. RemoteDesktopServer headers, Sec-Fetch rejection & double-start

    @Test("RemoteDesktopServer sends anti-clickjacking headers, rejects iframe/cross-site, closes on 400, and restarts cleanly")
    func remoteDesktopHeadersAndLifecycle() async throws {
        let server = RemoteDesktopServer(
            configuration: RemoteDesktopConfiguration(enabled: true, port: 0, requirePairing: false, allowLAN: false)
        )
        defer { server.stop() }
        let first = try await server.start()
        let second = try await server.start()
        #expect(second.port > 0)
        _ = first

        let indexResp = try await Self.httpExchange(
            port: second.port,
            rawRequest: "GET / HTTP/1.1\r\nHost: 127.0.0.1:\(second.port)\r\nConnection: close\r\n\r\n"
        )
        #expect(indexResp.contains("200 OK"))
        #expect(indexResp.contains("X-Frame-Options: DENY"))
        #expect(indexResp.contains("frame-ancestors 'none'"))
        #expect(indexResp.contains("X-Content-Type-Options: nosniff"))

        let iframeResp = try await Self.httpExchange(
            port: second.port,
            rawRequest: "GET / HTTP/1.1\r\nHost: 127.0.0.1:\(second.port)\r\nSec-Fetch-Dest: iframe\r\nConnection: close\r\n\r\n"
        )
        #expect(iframeResp.contains("403 Forbidden"))

        let crossSiteResp = try await Self.httpExchange(
            port: second.port,
            rawRequest: "GET / HTTP/1.1\r\nHost: 127.0.0.1:\(second.port)\r\nSec-Fetch-Site: cross-site\r\nConnection: close\r\n\r\n"
        )
        #expect(crossSiteResp.contains("403 Forbidden"))

        let badStream = try await Self.httpExchange(
            port: second.port,
            rawRequest: "GET /stream HTTP/1.1\r\nHost: 127.0.0.1:\(second.port)\r\n\r\n"
        )
        #expect(badStream.contains("400 Bad Request"))
        #expect(badStream.contains("Connection: close"))
    }

    // MARK: - 7. WarmCodexAppServerPool fail-closed sandbox check

    @Test("WarmCodexAppServerPool rejects missing or weak approvalPolicy/sandbox fields")
    func warmCodexSandboxFailClosed() {
        #expect(WarmCodexAppServerPool.hasValidReadOnlySandbox(["approvalPolicy": "never", "sandbox": ["type": "readOnly"]]))
        #expect(!WarmCodexAppServerPool.hasValidReadOnlySandbox([:]))
        #expect(!WarmCodexAppServerPool.hasValidReadOnlySandbox(["approvalPolicy": "never"]))
        #expect(!WarmCodexAppServerPool.hasValidReadOnlySandbox(["sandbox": ["type": "readOnly"]]))
        #expect(!WarmCodexAppServerPool.hasValidReadOnlySandbox(["approvalPolicy": "onRequest", "sandbox": ["type": "readOnly"]]))
        #expect(!WarmCodexAppServerPool.hasValidReadOnlySandbox(["approvalPolicy": "never", "sandbox": ["type": "workspaceWrite"]]))
    }

    // MARK: - 8. ConcurrentTaskArbiter.withInputLock pre-cancelled task

    @Test("ConcurrentTaskArbiter.withInputLock throws CancellationError without leaking waiter when already cancelled")
    func arbiterWithInputLockPreCancelled() async {
        let arbiter = ConcurrentTaskArbiter()
        let cancelledTask = Task<Bool, Never> {
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                _ = try await arbiter.withInputLock(laneID: "lane-x") { true }
                return false
            } catch is CancellationError {
                return true
            } catch {
                return false
            }
        }
        #expect(await cancelledTask.value)
        #expect(await arbiter.inputWaiterCountForTesting == 0)
    }

    // MARK: - 9. SQLiteHistoryStore frame_file persistence, migration, and totalSessions

    @Test("SQLiteHistoryStore persists frameFile, migrates legacy entries table, and serves HistoryIndex.totalSessions")
    func sqliteFrameFileAndMigration() throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("history.sqlite")

        // Create a legacy DB lacking entries.frame_file.
        var handle: OpaquePointer?
        #expect(sqlite3_open(dbURL.path, &handle) == SQLITE_OK)
        let legacySQL = """
        CREATE TABLE sessions (id TEXT PRIMARY KEY, goal TEXT NOT NULL, provider TEXT NOT NULL, model TEXT NOT NULL, interaction_mode TEXT NOT NULL, review_mode TEXT NOT NULL, started_at TEXT NOT NULL, ended_at TEXT, outcome TEXT NOT NULL, final_summary TEXT, step_count INTEGER NOT NULL DEFAULT 0, modified_at REAL NOT NULL);
        CREATE TABLE entries (id INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT NOT NULL, step INTEGER NOT NULL, timestamp TEXT, action TEXT NOT NULL, risk TEXT, verdict TEXT, logical_x REAL, logical_y REAL, frame_changed INTEGER NOT NULL DEFAULT 0, latency_ms INTEGER NOT NULL DEFAULT 0, steering TEXT);
        CREATE TABLE files (path TEXT PRIMARY KEY, session_id TEXT NOT NULL, modified_at REAL NOT NULL);
        """
        #expect(sqlite3_exec(handle, legacySQL, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(handle)

        let store = try SQLiteHistoryStore(url: dbURL)
        let step = TranscriptStep(step: 1, actionSummary: "click ok", risk: "low", verdict: "executed", frameChanged: true, latencyMs: 12, frameFile: "s1-frames/step-1.jpg")
        let transcript = SessionTranscript(sessionID: "s1", goal: "test", provider: .demo, model: "m", interactionMode: .act, reviewMode: .safe, outcome: "completed", steps: [step])
        try store.upsert(transcript)
        let reloaded = try store.transcript(sessionID: "s1")
        #expect(reloaded.steps.first?.frameFile == "s1-frames/step-1.jpg")
        store.close()

        let index = HistoryIndex(transcriptDirectory: dir.appendingPathComponent("empty-jsonl"), backend: .sqlite, sqliteURL: dbURL)
        defer { index.close() }
        #expect(index.totalSessions() == 1)
    }

    // MARK: - 10. DexterMotorClient TLS enforcement

    @Test("DexterMotorClient.validateURL rejects non-loopback ws:// while keeping loopback ws:// and remote wss://")
    func dexterValidateURLTLS() throws {
        #expect(try DexterMotorClient.validateURL("ws://127.0.0.1:8765").scheme == "ws")
        #expect(try DexterMotorClient.validateURL("wss://dexter.example.com/ws").scheme == "wss")
        #expect(throws: DexterClientError.self) {
            _ = try DexterMotorClient.validateURL("ws://dexter.example.com:8765/ws")
        }
    }

    // MARK: - 11. Transport TLS for authenticated cloud providers

    @Test("HTTPTransportHelper rejects non-loopback http:// with credentials or cloud provider, allows loopback and local-only LAN")
    func httpTransportTLS() throws {
        try HTTPTransportHelper.validateEndpointURL(URL(string: "http://127.0.0.1:11434/v1/chat/completions")!, hasCredentials: true, isLocalOnly: false)
        try HTTPTransportHelper.validateEndpointURL(URL(string: "https://api.openai.com/v1/chat/completions")!, hasCredentials: true, isLocalOnly: false)
        try HTTPTransportHelper.validateEndpointURL(URL(string: "http://10.0.0.5:11434/v1/chat/completions")!, hasCredentials: false, isLocalOnly: true)
        #expect(throws: ProviderClientError.self) {
            try HTTPTransportHelper.validateEndpointURL(URL(string: "http://api.example.com/v1/chat/completions")!, hasCredentials: true, isLocalOnly: false)
        }
        #expect(throws: ProviderClientError.self) {
            try HTTPTransportHelper.validateEndpointURL(URL(string: "http://api.example.com/v1/chat/completions")!, hasCredentials: false, isLocalOnly: false)
        }
    }

    // MARK: - 12. ZeusUpdater bundle identifier pinning

    @Test("ZeusUpdater.verifyBundleIdentity rejects mismatched CFBundleIdentifier")
    func updaterBundleIDPinning() throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let appURL = dir.appendingPathComponent("Zeus.app/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: appURL, withIntermediateDirectories: true)

        let badPlist: [String: Any] = ["CFBundleIdentifier": "com.evil.otherapp"]
        let badData = try PropertyListSerialization.data(fromPropertyList: badPlist, format: .xml, options: 0)
        try badData.write(to: appURL.appendingPathComponent("Info.plist"))
        #expect(throws: ZeusUpdaterError.self) {
            try ZeusUpdater.verifyBundleIdentity(at: dir.appendingPathComponent("Zeus.app"))
        }

        let goodPlist: [String: Any] = ["CFBundleIdentifier": zeusBundleIdentifier]
        let goodData = try PropertyListSerialization.data(fromPropertyList: goodPlist, format: .xml, options: 0)
        try goodData.write(to: appURL.appendingPathComponent("Info.plist"))
        try ZeusUpdater.verifyBundleIdentity(at: dir.appendingPathComponent("Zeus.app"))
    }

    // MARK: - 13. AudioRecorder.startContinuousVAD uses injected permission closure

    @Test("AudioRecorder.startContinuousVAD invokes injected requestMicrophoneAccess closure")
    func audioRecorderVADUsesInjectedPermission() async {
        let called = OSAllocatedUnfairLock(initialState: false)
        let recorder = AudioRecorder(requestMicrophoneAccess: {
            called.withLock { $0 = true }
            return false
        })
        do {
            try await recorder.startContinuousVAD(onUtteranceReady: { _ in })
            Issue.record("Expected permissionDenied error")
        } catch {
            #expect(called.withLock { $0 })
        }
    }

    // MARK: - 14. SystemShortcutBorrower no-op sync avoids rewriting plist

    @Test("SystemShortcutBorrower skips reload when already borrowed and state is unchanged")
    func shortcutBorrowerNoOpSync() {
        let suiteName = "zeus.audit.sym.\(UUID().uuidString)"
        let stateName = "zeus.audit.state.\(UUID().uuidString)"
        guard let symDefaults = UserDefaults(suiteName: suiteName),
              let stateDefaults = UserDefaults(suiteName: stateName) else {
            Issue.record("Could not create test UserDefaults suites")
            return
        }
        defer {
            symDefaults.removePersistentDomain(forName: suiteName)
            stateDefaults.removePersistentDomain(forName: stateName)
        }
        // Spotlight shortcut (symbol ID 64) = Cmd+Space; configure cmd+space as voiceHotkey.
        symDefaults.set([
            "64": [
                "enabled": 1,
                "value": ["parameters": [32, 49, 1048576], "type": "standard"],
            ],
        ], forKey: "AppleSymbolicHotKeys")

        let reloadCount = OSAllocatedUnfairLock(initialState: 0)
        let borrower = SystemShortcutBorrower(
            defaults: symDefaults,
            stateDefaults: stateDefaults,
            reloader: { reloadCount.withLock { $0 += 1 } }
        )
        _ = borrower.sync(voiceHotkey: "cmd+space", commandHotkey: "opt+space", borrowSystemConflicts: true)
        let afterFirst = reloadCount.withLock { $0 }
        _ = borrower.sync(voiceHotkey: "cmd+space", commandHotkey: "opt+space", borrowSystemConflicts: true)
        let afterSecond = reloadCount.withLock { $0 }
        #expect(afterFirst == 1)
        #expect(afterSecond == 1)
    }
}
