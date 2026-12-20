import Darwin
import Foundation
import ZeusCore

/// Shared shutdown entrypoint for warm persistent CLI subprocess pools.
public enum CLISubscriptionPools {
    public static func shutdownAll() {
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
            if process.isRunning {
                process.terminate()
            }
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private var active: WarmProcess?

    public init() {}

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

/// Manages locked-down `codex app-server` protocol definitions and lifecycle guards.
/// Inspired by OsmoDive `CodexSession.swift` (MIT): disables all shell/apps/MCP/web tools
/// and strictly allows only text-producing item types. Falls back seamlessly to `codex exec`
/// when `app-server` is unavailable or returns an unexpected item type.
public actor WarmCodexAppServerPool {
    public static let shared = WarmCodexAppServerPool()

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

    public static func appServerArguments() -> [String] {
        var args = ["app-server"]
        for flag in disabledFeatureFlags {
            args.append(contentsOf: ["--disable", flag])
        }
        args.append(contentsOf: ["-c", "web_search=\"disabled\"", "-c", "model_provider=\"openai\""])
        return args
    }

    public static func isAllowedItemType(_ itemType: String) -> Bool {
        allowedTextOnlyItemTypes.contains(itemType)
    }

    private var activeProcess: Process?

    public init() {}

    public func shutdownAll() {
        if let proc = activeProcess, proc.isRunning {
            proc.terminate()
        }
        activeProcess = nil
    }
}
