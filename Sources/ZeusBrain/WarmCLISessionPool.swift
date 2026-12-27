import Darwin
import Foundation
import Synchronization
import ZeusCore

/// Shared shutdown entrypoint for warm persistent CLI subprocess pools.
public enum CLISubscriptionPools {
    fileprivate final class Registry: @unchecked Sendable {
        struct Entry {
            let process: Process
            let stdinHandle: FileHandle
            let tempDir: URL
        }

        static let shared = Registry()
        private let lock = NSLock()
        private var entries: [ObjectIdentifier: Entry] = [:]

        func register(_ process: Process, stdinHandle: FileHandle, tempDir: URL) {
            lock.withLock {
                entries[ObjectIdentifier(process)] = Entry(
                    process: process,
                    stdinHandle: stdinHandle,
                    tempDir: tempDir
                )
            }
        }

        func unregister(_ process: Process) {
            _ = lock.withLock {
                entries.removeValue(forKey: ObjectIdentifier(process))
            }
        }

        /// The process stays known until it is gone, so that quitting still reaches one that does not react.
        func end(_ process: Process) {
            nonisolated(unsafe) let process = process
            ChildProcesses.end(process) { [self] in unregister(process) }
        }

        func terminateAllSync() {
            let snapshot = lock.withLock { () -> [Entry] in
                let values = Array(entries.values)
                entries.removeAll()
                return values
            }
            for entry in snapshot {
                try? entry.stdinHandle.close()
                if entry.process.isRunning {
                    entry.process.terminate()
                }
            }
            let deadline = Date().addingTimeInterval(0.35)
            while Date() < deadline && snapshot.contains(where: { $0.process.isRunning }) {
                Thread.sleep(forTimeInterval: 0.02)
            }
            for entry in snapshot {
                if entry.process.isRunning, entry.process.processIdentifier > 0 {
                    kill(entry.process.processIdentifier, SIGKILL)
                }
                try? FileManager.default.removeItem(at: entry.tempDir)
            }
        }
    }

    public static func shutdownAll() {
        Registry.shared.terminateAllSync()
        let task = Task {
            await WarmClaudeSessionPool.shared.shutdownAll()
            await WarmCodexAppServerPool.shared.shutdownAll()
        }
        _ = task
    }
}

/// Maintains a warm, locked-down `claude -p --input-format stream-json --output-format stream-json`
/// subprocess (no tools, no MCP servers, no session persistence) to eliminate ~2–4s cold startup per turn.
/// Recycles cleanly after `maxTurnsPerProcess` turns, `maxIdleSeconds`, cancel, timeout, or error.
public actor WarmClaudeSessionPool {
    public static let shared = WarmClaudeSessionPool()
    public static let maxTurnsPerProcess = 12
    public static let maxIdleSeconds: TimeInterval = 300

    public struct SessionKey: Hashable, Sendable {
        public let binaryPath: String
        public let model: String
        public let systemPromptHash: Int

        public init(binaryPath: String, model: String, systemPrompt: String) {
            self.binaryPath = binaryPath
            self.model = model
            self.systemPromptHash = systemPrompt.hashValue
        }
    }

    private final class WarmProcess {
        let key: SessionKey
        let process: Process
        let stdinHandle: FileHandle
        let stdoutHandle: FileHandle
        let tempDir: URL
        var turnsUsed: Int = 0
        var lastUsedAt: Date = Date()
        var residual = Data()

        init(key: SessionKey, process: Process, stdinHandle: FileHandle, stdoutHandle: FileHandle, tempDir: URL) {
            self.key = key
            self.process = process
            self.stdinHandle = stdinHandle
            self.stdoutHandle = stdoutHandle
            self.tempDir = tempDir
        }

        func isReusable(now: Date = Date()) -> Bool {
            process.isRunning
                && turnsUsed < WarmClaudeSessionPool.maxTurnsPerProcess
                && now.timeIntervalSince(lastUsedAt) < WarmClaudeSessionPool.maxIdleSeconds
        }

        func terminateAndClean() {
            try? stdinHandle.close()
            CLISubscriptionPools.Registry.shared.end(process)
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private var active: WarmProcess?
    private var turnInProgress = false
    private var turnWaiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []

    public init() {}

    private func acquireTurnLease() async -> Bool {
        while turnInProgress {
            if Task.isCancelled { return false }
            let waiterID = UUID()
            let acquired = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if Task.isCancelled || !turnInProgress {
                        continuation.resume(returning: !Task.isCancelled)
                        return
                    }
                    turnWaiters.append((id: waiterID, continuation: continuation))
                }
            } onCancel: {
                Task { await self.cancelTurnWaiter(waiterID) }
            }
            if !acquired {
                if !turnInProgress { wakeNextTurnWaiter() }
                return false
            }
        }
        if Task.isCancelled {
            wakeNextTurnWaiter() // This one may have been woken already, and the next must not wait forever.
            return false
        }
        turnInProgress = true
        return true
    }

    private func cancelTurnWaiter(_ id: UUID) {
        guard let idx = turnWaiters.firstIndex(where: { $0.id == id }) else { return }
        turnWaiters.remove(at: idx).continuation.resume(returning: false)
    }

    private func releaseTurnLease() {
        turnInProgress = false
        wakeNextTurnWaiter()
    }

    private func wakeNextTurnWaiter() {
        guard !turnWaiters.isEmpty else { return }
        turnWaiters.removeFirst().continuation.resume(returning: true)
    }

    public func isWarm(for key: SessionKey) -> Bool {
        guard let active, active.key == key else { return false }
        return active.isReusable()
    }

    /// Runs a single turn on the warm `claude` process (launching one if needed).
    /// Returns `nil` if the warm process cannot accept the turn so the caller can fall back to ephemeral mode.
    public func runTurn(
        key: SessionKey,
        systemPrompt: String,
        inputJSONLine: Data,
        timeoutSeconds: TimeInterval,
        onDelta: @Sendable (String) -> Void
    ) async -> (text: String, ttftMs: Double)? {
        guard await acquireTurnLease() else { return nil }
        defer { releaseTurnLease() }
        if Task.isCancelled { return nil }
        let session = acquireOrSpawn(key: key, systemPrompt: systemPrompt)
        guard let session else { return nil }

        let start = ContinuousClock.now
        var wire = inputJSONLine
        wire.append(0x0A)
        do {
            try session.stdinHandle.write(contentsOf: wire)
        } catch {
            invalidateCurrent()
            return nil
        }

        let deadline = Date().addingTimeInterval(max(1.0, timeoutSeconds))
        var ttftMs: Double?
        var streamed = ""
        var fallback = ""
        var sawError = false
        var sawResult = false

        while Date() < deadline && !Task.isCancelled {
            if let line = readNextLine(from: session, deadline: deadline) {
                let parsed = CLISubscriptionHelpers.parseClaudeJSONLine(line)
                if parsed.errorMessage != nil {
                    sawError = true
                }
                if let delta = parsed.textDelta, !delta.isEmpty {
                    if ttftMs == nil { ttftMs = start.elapsedMilliseconds }
                    streamed += delta
                    onDelta(delta)
                } else if let full = parsed.completedText, !full.isEmpty {
                    fallback = full
                    if ttftMs == nil { ttftMs = start.elapsedMilliseconds }
                }
                if parsed.isTerminalResult {
                    sawResult = true
                    break
                }
            } else if !session.process.isRunning {
                break
            } else {
                try? await Task.sleep(for: .milliseconds(8))
            }
        }

        if Task.isCancelled || sawError || !sawResult {
            invalidateCurrent()
            return nil
        }

        session.turnsUsed += 1
        session.lastUsedAt = Date()
        if !session.isReusable() {
            invalidateCurrent()
        }
        let finalText = streamed.isEmpty ? fallback : streamed
        return (finalText, ttftMs ?? start.elapsedMilliseconds)
    }

    public func invalidateCurrent() {
        active?.terminateAndClean()
        active = nil
    }

    public func shutdownAll() {
        invalidateCurrent()
    }

    private func acquireOrSpawn(key: SessionKey, systemPrompt: String) -> WarmProcess? {
        if let existing = active, existing.key == key, existing.isReusable() {
            return existing
        }
        invalidateCurrent()

        guard CLISubscriptionHelpers.isSafeExecutable(key.binaryPath) else { return nil }
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-claude-warm-\(UUID().uuidString)", isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil else {
            return nil
        }

        let proc = Process()
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: key.binaryPath)
        proc.arguments = CLISubscriptionHelpers.claudeArguments(systemPrompt: systemPrompt, model: key.model)
        proc.currentDirectoryURL = tempDir
        proc.environment = CLISubscriptionHelpers.sanitizedEnvironment()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = FileHandle.nullDevice

        _ = fcntl(stdinPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let outFD = stdoutPipe.fileHandleForReading.fileDescriptor
        let flags = fcntl(outFD, F_GETFL)
        if flags >= 0 {
            _ = fcntl(outFD, F_SETFL, flags | O_NONBLOCK)
        }

        do {
            try proc.run()
        } catch {
            try? FileManager.default.removeItem(at: tempDir)
            return nil
        }

        CLISubscriptionPools.Registry.shared.register(
            proc,
            stdinHandle: stdinPipe.fileHandleForWriting,
            tempDir: tempDir
        )
        let wp = WarmProcess(
            key: key,
            process: proc,
            stdinHandle: stdinPipe.fileHandleForWriting,
            stdoutHandle: stdoutPipe.fileHandleForReading,
            tempDir: tempDir
        )
        active = wp
        return wp
    }

    private static let maxResidualBytes = 4 * 1024 * 1024

    private func readNextLine(from session: WarmProcess, deadline: Date) -> String? {
        if let nl = session.residual.firstIndex(of: 0x0A) {
            let lineData = session.residual[..<nl]
            session.residual.removeSubrange(...nl)
            return String(decoding: lineData, as: UTF8.self)
        }
        guard Date() < deadline else { return nil }
        let fd = session.stdoutHandle.fileDescriptor
        var buf = [UInt8](repeating: 0, count: 4096)
        let n = buf.withUnsafeMutableBytes { raw in
            Darwin.read(fd, raw.baseAddress, raw.count)
        }
        if n > 0 {
            guard session.residual.count + n <= Self.maxResidualBytes else {
                invalidateCurrent()
                return nil
            }
            session.residual.append(contentsOf: buf[0..<n])
            if let nl = session.residual.firstIndex(of: 0x0A) {
                let lineData = session.residual[..<nl]
                session.residual.removeSubrange(...nl)
                return String(decoding: lineData, as: UTF8.self)
            }
        }
        return nil
    }
}

/// Maintains a locked-down persistent `codex app-server` JSON-RPC 2.0 subprocess.
/// Inspired by OsmoDive `CodexSession.swift` (MIT): disables all discovered feature flags
/// (failing closed if `shell_tool` or any other known tool flag stays enabled), disables
/// all configured MCP servers, verifies `chatgpt` account sign-in, enforces `read-only` /
/// `approvalPolicy: "never"`, and strictly allows only text-producing item types.
/// Falls back transparently to ephemeral `codex exec` when `runTurn` returns `nil`.
public actor WarmCodexAppServerPool {
    public static let shared = WarmCodexAppServerPool()
    public static let maxTurnsPerProcess = 12
    public static let maxIdleSeconds: TimeInterval = 300

    /// Only these Codex item types are permitted; any tool item fails closed immediately.
    public static let allowedTextOnlyItemTypes: Set<String> = [
        "userMessage", "agentMessage", "reasoning", "plan", "contextCompaction",
    ]

    public static let disabledFeatureFlags: [String] = [
        "shell_tool", "unified_exec", "apps", "plugins", "browser_use",
        "browser_use_external", "computer_use", "in_app_browser",
        "image_generation", "view_image", "multi_agent", "multi_agent_v2",
        "memories", "hooks", "goals", "tool_suggest",
        "web_search_request", "web_search_cached", "standalone_web_search",
    ]

    public enum ServerMessage: Equatable, Sendable {
        case response(id: Int, resultJSON: String?, errorMessage: String?)
        case serverRequest(id: Int, method: String)
        case itemStarted(threadID: String, itemType: String, allowed: Bool)
        case textDelta(threadID: String, delta: String)
        case error(threadID: String, message: String, willRetry: Bool)
        case turnCompleted(threadID: String, status: String, errorMessage: String?)
        case ignored
    }

    public static func appServerArguments(
        extraDisabledFlags: [String] = [],
        disabledMCPServers: [String] = []
    ) -> [String] {
        var flagSet = Set(disabledFeatureFlags)
        flagSet.formUnion(extraDisabledFlags)
        var args = ["app-server"]
        for flag in flagSet.sorted() {
            args.append(contentsOf: ["--disable", flag])
        }
        args.append(contentsOf: ["-c", "web_search=\"disabled\"", "-c", "model_provider=\"openai\""])
        for server in disabledMCPServers.sorted() {
            args.append(contentsOf: ["-c", "mcp_servers.\(server).enabled=false"])
        }
        return args
    }

    public static func isAllowedItemType(_ itemType: String) -> Bool {
        allowedTextOnlyItemTypes.contains(itemType)
    }

    public static func buildInitializePayload(id: Int) -> [String: Any] {
        [
            "id": id,
            "method": "initialize",
            "params": [
                "clientInfo": ["name": "zeus", "title": "Zeus", "version": zeusVersion],
                "capabilities": ["experimentalApi": true],
            ],
        ]
    }

    public static func buildThreadStartPayload(
        id: Int,
        model: String,
        cwd: String,
        systemPrompt: String
    ) -> [String: Any] {
        var params: [String: Any] = [
            "modelProvider": "openai",
            "ephemeral": true,
            "cwd": cwd,
            "sandbox": "read-only",
            "approvalPolicy": "never",
            "environments": [] as [String],
            "baseInstructions": systemPrompt,
            "config": ["web_search": "disabled"],
        ]
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            params["model"] = trimmed
        }
        return [
            "id": id,
            "method": "thread/start",
            "params": params,
        ]
    }

    public static func hasValidReadOnlySandbox(_ threadResult: [String: Any]) -> Bool {
        guard let approvalPolicy = threadResult["approvalPolicy"] as? String,
              let sandboxType = (threadResult["sandbox"] as? [String: Any])?["type"] as? String else {
            return false
        }
        return approvalPolicy == "never" && sandboxType == "readOnly"
    }

    public static func buildTurnStartPayload(
        id: Int,
        threadId: String,
        text: String,
        imageDataURL: String?,
        secondImageDataURL: String? = nil,
        effort: String = "low"
    ) -> [String: Any] {
        var input: [[String: Any]] = []
        if let imageDataURL, !imageDataURL.isEmpty {
            input.append(["type": "image", "url": imageDataURL])
        }
        if let secondImageDataURL { input.append(["type": "image", "url": secondImageDataURL]) }
        input.append(["type": "text", "text": text, "text_elements": [] as [Any]])
        return [
            "id": id,
            "method": "turn/start",
            "params": [
                "threadId": threadId,
                "input": input,
                "effort": effort,
            ],
        ]
    }

    public static func parseServerMessage(_ rawLine: String) -> ServerMessage {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.first == "{",
              let data = trimmed.data(using: .utf8),
              let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .ignored
        }
        guard let method = msg["method"] as? String else {
            guard let id = msg["id"] as? Int else { return .ignored }
            if let err = msg["error"] as? [String: Any] {
                let errText = String(((err["message"] as? String) ?? "request failed").prefix(160))
                return .response(id: id, resultJSON: nil, errorMessage: errText)
            }
            let resultObj = msg["result"] ?? [:]
            let resultData = try? JSONSerialization.data(withJSONObject: resultObj)
            let resultJSON = resultData.flatMap { String(data: $0, encoding: .utf8) }
            return .response(id: id, resultJSON: resultJSON, errorMessage: nil)
        }
        if let id = msg["id"] as? Int {
            return .serverRequest(id: id, method: method)
        }
        let params = msg["params"] as? [String: Any] ?? [:]
        let threadID = (params["threadId"] as? String) ?? ""
        switch method {
        case "item/started":
            let kind = ((params["item"] as? [String: Any])?["type"] as? String) ?? ""
            return .itemStarted(threadID: threadID, itemType: kind, allowed: isAllowedItemType(kind))
        case "item/agentMessage/delta":
            let delta = (params["delta"] as? String) ?? ""
            return .textDelta(threadID: threadID, delta: delta)
        case "error":
            let errText = String((((params["error"] as? [String: Any])?["message"] as? String) ?? "request failed").prefix(160))
            let willRetry = (params["willRetry"] as? Bool) ?? false
            return .error(threadID: threadID, message: errText, willRetry: willRetry)
        case "turn/completed":
            let turn = params["turn"] as? [String: Any]
            let status = (turn?["status"] as? String) ?? "failed"
            let errText = (status == "completed")
                ? nil
                : String((((turn?["error"] as? [String: Any])?["message"] as? String) ?? "request stopped").prefix(160))
            return .turnCompleted(threadID: threadID, status: status, errorMessage: errText)
        default:
            return .ignored
        }
    }

    private final class WarmServer {
        let binaryPath: String
        let process: Process
        let stdinHandle: FileHandle
        let stdoutHandle: FileHandle
        let tempDir: URL
        var turnsUsed: Int = 0
        var lastUsedAt: Date = Date()
        var nextID: Int = 0
        var residual = Data()

        init(binaryPath: String, process: Process, stdinHandle: FileHandle, stdoutHandle: FileHandle, tempDir: URL) {
            self.binaryPath = binaryPath
            self.process = process
            self.stdinHandle = stdinHandle
            self.stdoutHandle = stdoutHandle
            self.tempDir = tempDir
        }

        func isReusable(now: Date = Date()) -> Bool {
            process.isRunning
                && turnsUsed < WarmCodexAppServerPool.maxTurnsPerProcess
                && now.timeIntervalSince(lastUsedAt) < WarmCodexAppServerPool.maxIdleSeconds
        }

        func allocateID() -> Int {
            nextID += 1
            return nextID
        }

        func terminateAndClean() {
            try? stdinHandle.close()
            CLISubscriptionPools.Registry.shared.end(process)
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private var active: WarmServer?
    private var turnInProgress = false
    private var turnWaiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []

    public init() {}

    private func acquireTurnLease() async -> Bool {
        while turnInProgress {
            if Task.isCancelled { return false }
            let waiterID = UUID()
            let acquired = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if Task.isCancelled || !turnInProgress {
                        continuation.resume(returning: !Task.isCancelled)
                        return
                    }
                    turnWaiters.append((id: waiterID, continuation: continuation))
                }
            } onCancel: {
                Task { await self.cancelTurnWaiter(waiterID) }
            }
            if !acquired {
                if !turnInProgress { wakeNextTurnWaiter() }
                return false
            }
        }
        if Task.isCancelled {
            wakeNextTurnWaiter() // This one may have been woken already, and the next must not wait forever.
            return false
        }
        turnInProgress = true
        return true
    }

    private func cancelTurnWaiter(_ id: UUID) {
        guard let idx = turnWaiters.firstIndex(where: { $0.id == id }) else { return }
        turnWaiters.remove(at: idx).continuation.resume(returning: false)
    }

    private func releaseTurnLease() {
        turnInProgress = false
        wakeNextTurnWaiter()
    }

    private func wakeNextTurnWaiter() {
        guard !turnWaiters.isEmpty else { return }
        turnWaiters.removeFirst().continuation.resume(returning: true)
    }

    public func isWarm(for binaryPath: String) -> Bool {
        guard let active, active.binaryPath == binaryPath else { return false }
        return active.isReusable()
    }

    public func runTurn(
        binaryPath: String,
        model: String,
        systemPrompt: String,
        userText: String,
        imageDataURL: String?,
        secondImageDataURL: String? = nil,
        effort: String = "low",
        timeoutSeconds: TimeInterval,
        onDelta: @Sendable (String) -> Void
    ) async -> (text: String, ttftMs: Double)? {
        guard await acquireTurnLease() else { return nil }
        defer { releaseTurnLease() }
        if Task.isCancelled { return nil }
        // Starting the helper counts too: it must not keep the next request waiting for longer than this one may take.
        let start = ContinuousClock.now
        let deadline = Date().addingTimeInterval(max(1.0, timeoutSeconds))
        guard let server = await acquireOrSpawn(binaryPath: binaryPath, deadline: deadline) else {
            return nil
        }

        let threadReqID = server.allocateID()
        let threadPayload = Self.buildThreadStartPayload(
            id: threadReqID,
            model: model,
            cwd: server.tempDir.path,
            systemPrompt: systemPrompt
        )
        guard writeJSON(threadPayload, to: server.stdinHandle),
              let threadResp = await awaitResponse(id: threadReqID, on: server, deadline: deadline),
              threadResp.errorMessage == nil,
              let threadResultJSON = threadResp.resultJSON,
              let threadResult = Self.decodeObject(threadResultJSON),
              let threadID = (threadResult["thread"] as? [String: Any])?["id"] as? String else {
            invalidateCurrent()
            return nil
        }

        guard Self.hasValidReadOnlySandbox(threadResult) else {
            invalidateCurrent()
            return nil
        }

        if Task.isCancelled {
            invalidateCurrent()
            return nil
        }

        let turnReqID = server.allocateID()
        let turnPayload = Self.buildTurnStartPayload(
            id: turnReqID,
            threadId: threadID,
            text: userText,
            imageDataURL: imageDataURL,
            secondImageDataURL: secondImageDataURL,
            effort: effort
        )
        guard writeJSON(turnPayload, to: server.stdinHandle),
              let turnResp = await awaitResponse(id: turnReqID, on: server, deadline: deadline),
              turnResp.errorMessage == nil,
              let turnResultJSON = turnResp.resultJSON,
              let turnResult = Self.decodeObject(turnResultJSON),
              let turnID = (turnResult["turn"] as? [String: Any])?["id"] as? String else {
            invalidateCurrent()
            return nil
        }

        var streamed = ""
        var ttftMs: Double?
        var completedOK = false
        var sawTurnCompleted = false

        while Date() < deadline && !Task.isCancelled {
            if let line = readNextLine(from: server) {
                switch Self.parseServerMessage(line) {
                case let .serverRequest(reqID, _):
                    _ = writeJSON(
                        ["id": reqID, "error": ["code": -32601, "message": "Not supported"]],
                        to: server.stdinHandle
                    )
                    _ = writeJSON(
                        ["id": server.allocateID(), "method": "turn/interrupt", "params": ["threadId": threadID, "turnId": turnID]],
                        to: server.stdinHandle
                    )
                    invalidateCurrent()
                    return nil
                case let .itemStarted(tid, itemType, allowed) where tid == threadID:
                    if !allowed {
                        _ = writeJSON(
                            ["id": server.allocateID(), "method": "turn/interrupt", "params": ["threadId": threadID, "turnId": turnID]],
                            to: server.stdinHandle
                        )
                        invalidateCurrent()
                        return nil
                    }
                    if itemType == "agentMessage" && !streamed.isEmpty && !streamed.hasSuffix("\n") {
                        streamed += "\n"
                        onDelta("\n")
                    }
                case let .textDelta(tid, delta) where tid == threadID && !delta.isEmpty:
                    if ttftMs == nil { ttftMs = start.elapsedMilliseconds }
                    streamed += delta
                    onDelta(delta)
                case let .error(tid, _, willRetry) where tid == threadID:
                    if willRetry && streamed.isEmpty { continue }
                    invalidateCurrent()
                    return nil
                case let .turnCompleted(tid, status, _) where tid == threadID:
                    sawTurnCompleted = true
                    completedOK = (status == "completed")
                default:
                    continue
                }
                if sawTurnCompleted {
                    break
                }
            } else if !server.process.isRunning {
                break
            } else {
                try? await Task.sleep(for: .milliseconds(6))
            }
        }

        if Task.isCancelled || !completedOK {
            invalidateCurrent()
            return nil
        }

        server.turnsUsed += 1
        server.lastUsedAt = Date()
        if !server.isReusable() {
            invalidateCurrent()
        }
        return (streamed, ttftMs ?? start.elapsedMilliseconds)
    }

    public func invalidateCurrent() {
        active?.terminateAndClean()
        active = nil
    }

    public func shutdownAll() {
        invalidateCurrent()
    }

    private func acquireOrSpawn(binaryPath: String, deadline: Date) async -> WarmServer? {
        if let existing = active, existing.binaryPath == binaryPath, existing.isReusable() {
            return existing
        }
        invalidateCurrent()

        guard CLISubscriptionHelpers.isSafeExecutable(binaryPath) else { return nil }
        guard let lockdownArgs = await Self.computeLockdownArgs(binaryPath: binaryPath, deadline: deadline) else {
            return nil
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-codex-warm-\(UUID().uuidString)", isDirectory: true)
        guard (try? FileManager.default.createDirectory(
            at: tempDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )) != nil else {
            return nil
        }

        let proc = Process()
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: binaryPath)
        proc.arguments = lockdownArgs
        proc.currentDirectoryURL = tempDir
        proc.environment = CLISubscriptionHelpers.sanitizedEnvironment()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = FileHandle.nullDevice

        _ = fcntl(stdinPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let outFD = stdoutPipe.fileHandleForReading.fileDescriptor
        let flags = fcntl(outFD, F_GETFL)
        if flags >= 0 {
            _ = fcntl(outFD, F_SETFL, flags | O_NONBLOCK)
        }

        do {
            try proc.run()
        } catch {
            try? FileManager.default.removeItem(at: tempDir)
            return nil
        }

        CLISubscriptionPools.Registry.shared.register(
            proc,
            stdinHandle: stdinPipe.fileHandleForWriting,
            tempDir: tempDir
        )
        let server = WarmServer(
            binaryPath: binaryPath,
            process: proc,
            stdinHandle: stdinPipe.fileHandleForWriting,
            stdoutHandle: stdoutPipe.fileHandleForReading,
            tempDir: tempDir
        )

        let deadline = min(deadline, Date().addingTimeInterval(10.0))
        let initID = server.allocateID()
        guard writeJSON(Self.buildInitializePayload(id: initID), to: server.stdinHandle),
              let initResp = await awaitResponse(id: initID, on: server, deadline: deadline),
              initResp.errorMessage == nil,
              writeJSON(["method": "initialized", "params": [String: Any]()], to: server.stdinHandle) else {
            server.terminateAndClean()
            return nil
        }

        let accountID = server.allocateID()
        guard writeJSON(["id": accountID, "method": "account/read", "params": ["refreshToken": false]], to: server.stdinHandle),
              let accountResp = await awaitResponse(id: accountID, on: server, deadline: deadline),
              accountResp.errorMessage == nil,
              let accountJSON = accountResp.resultJSON,
              let accountObj = Self.decodeObject(accountJSON),
              (accountObj["account"] as? [String: Any])?["type"] as? String == "chatgpt" else {
            server.terminateAndClean()
            return nil
        }

        active = server
        return server
    }

    private func awaitResponse(
        id targetID: Int,
        on server: WarmServer,
        deadline: Date
    ) async -> (resultJSON: String?, errorMessage: String?)? {
        while Date() < deadline && !Task.isCancelled {
            if let line = readNextLine(from: server) {
                switch Self.parseServerMessage(line) {
                case let .response(id, resultJSON, errorMessage) where id == targetID:
                    return (resultJSON, errorMessage)
                case let .serverRequest(reqID, _):
                    _ = writeJSON(
                        ["id": reqID, "error": ["code": -32601, "message": "Not supported"]],
                        to: server.stdinHandle
                    )
                default:
                    continue
                }
            } else if !server.process.isRunning {
                return nil
            } else {
                try? await Task.sleep(for: .milliseconds(6))
            }
        }
        return nil
    }

    private func writeJSON(_ obj: [String: Any], to handle: FileHandle) -> Bool {
        guard var data = try? JSONSerialization.data(withJSONObject: obj) else { return false }
        data.append(0x0A)
        do {
            try handle.write(contentsOf: data)
            return true
        } catch {
            return false
        }
    }

    private static let maxResidualBytes = 4 * 1024 * 1024

    private func readNextLine(from server: WarmServer) -> String? {
        if let nl = server.residual.firstIndex(of: 0x0A) {
            let lineData = server.residual[..<nl]
            server.residual.removeSubrange(...nl)
            return String(decoding: lineData, as: UTF8.self)
        }
        let fd = server.stdoutHandle.fileDescriptor
        var buf = [UInt8](repeating: 0, count: 8192)
        let n = buf.withUnsafeMutableBytes { raw in
            Darwin.read(fd, raw.baseAddress, raw.count)
        }
        if n > 0 {
            guard server.residual.count + n <= Self.maxResidualBytes else {
                invalidateCurrent()
                return nil
            }
            server.residual.append(contentsOf: buf[0..<n])
            if let nl = server.residual.firstIndex(of: 0x0A) {
                let lineData = server.residual[..<nl]
                server.residual.removeSubrange(...nl)
                return String(decoding: lineData, as: UTF8.self)
            }
        }
        return nil
    }

    private static func decodeObject(_ json: String) -> [String: Any]? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private static func computeLockdownArgs(binaryPath: String, deadline: Date) async -> [String]? {
        guard let rawFeatures = await run(binaryPath, ["features", "list"], until: deadline) else { return nil }
        let listed = parseFeatures(rawFeatures)
        guard listed["shell_tool"] != nil else { return nil }

        let disableFlags = listed.keys.sorted().flatMap { ["--disable", $0] }
        guard let rawAfter = await run(binaryPath, disableFlags + ["features", "list"], until: deadline) else { return nil }
        let after = parseFeatures(rawAfter)
        let version = (await run(binaryPath, ["--version"], until: deadline) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let allowUnifiedExecQuirk = version.hasPrefix("codex-cli 0.178.") || version.hasPrefix("codex-cli 0.179.")

        let stillOn = after.filter { name, isOn in
            isOn && disabledFeatureFlags.contains(name) && !(allowUnifiedExecQuirk && name == "unified_exec")
        }
        guard after["shell_tool"] == false, stillOn.isEmpty else {
            return nil
        }

        var mcpNames: [String] = []
        if let mcpListRaw = await run(binaryPath, disableFlags + ["mcp", "list", "--json"], until: deadline),
           let servers = try? JSONSerialization.jsonObject(with: Data(mcpListRaw.utf8)) as? [[String: Any]] {
            let safeChars = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
            for server in servers {
                guard let name = server["name"] as? String,
                      !name.isEmpty,
                      name.unicodeScalars.allSatisfy(safeChars.contains) else {
                    return nil
                }
                mcpNames.append(name)
            }
        } else {
            return nil
        }

        return appServerArguments(
            extraDisabledFlags: Array(listed.keys),
            disabledMCPServers: mcpNames
        )
    }

    private static func parseFeatures(_ output: String) -> [String: Bool] {
        var found: [String: Bool] = [:]
        for line in output.split(separator: "\n") {
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard let name = parts.first,
                  !name.hasPrefix("-"),
                  name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) else {
                continue
            }
            found[String(name)] = (parts.last != "false")
        }
        return found
    }

    /// Nil when the program fails, does not end in time or the request is cancelled. It is ended then.
    static func run(_ binaryPath: String, _ arguments: [String], until deadline: Date) async -> String? {
        let proc = Process()
        let out = Pipe()
        proc.executableURL = URL(fileURLWithPath: binaryPath)
        proc.arguments = arguments
        proc.environment = CLISubscriptionHelpers.sanitizedEnvironment()
        proc.standardOutput = out
        proc.standardError = FileHandle.nullDevice
        guard !Task.isCancelled, Date() < deadline, (try? ChildProcesses.shared.run(proc)) != nil else { return nil }
        defer { ChildProcesses.shared.end(proc) }
        let output = Mutex<Data?>(nil)
        let reader = out.fileHandleForReading
        // Reading ends when the program does, so it must not hold up this pool.
        DispatchQueue.global(qos: .userInitiated).async {
            let data = reader.readDataToEndOfFile()
            output.withLock { $0 = data }
        }
        while proc.isRunning || output.withLock({ $0 == nil }) {
            guard Date() < deadline, !Task.isCancelled else {
                return nil
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        guard proc.terminationStatus == 0 else { return nil }
        return output.withLock { $0 }.flatMap { String(data: $0, encoding: .utf8) }
    }
}
