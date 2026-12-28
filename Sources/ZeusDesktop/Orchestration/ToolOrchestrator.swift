import Foundation
import ZeusCore

public protocol ToolOrchestrating: Sendable {
    func execute(_ command: OrchestrateCommand) async -> OrchestrateResult
}

/// Executes structured first-class tool & app delegations: shell CLI, T3 Code bridge,
/// registered stdio MCP servers, Apple Shortcuts, and AppleScript.
public final class LocalToolOrchestrator: ToolOrchestrating, @unchecked Sendable {
    private static let maxOutputBytes = 8_192

    private let mcpRegistry: MCPClientRegistry
    private let t3ExecutableOverride: String?
    private let environment: [String: String]

    public init(
        mcpRegistry: MCPClientRegistry = MCPClientRegistry(),
        t3ExecutableOverride: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.mcpRegistry = mcpRegistry
        self.t3ExecutableOverride = t3ExecutableOverride
        self.environment = environment
    }

    public func execute(_ command: OrchestrateCommand) async -> OrchestrateResult {
        switch command.kind {
        case .shell:
            return await runProcess(
                executable: "/bin/zsh",
                arguments: ["-lc", command.target],
                cwd: command.cwd,
                stdinData: command.input.map { Data($0.utf8) },
                timeoutSeconds: command.timeoutSeconds
            )
        case .shortcut:
            return await runProcess(
                executable: "/usr/bin/shortcuts",
                arguments: ["run", command.target],
                cwd: command.cwd,
                stdinData: command.input.map { Data($0.utf8) },
                timeoutSeconds: command.timeoutSeconds
            )
        case .applescript:
            return await runProcess(
                executable: "/usr/bin/osascript",
                arguments: ["-e", command.target],
                cwd: command.cwd,
                stdinData: nil,
                timeoutSeconds: command.timeoutSeconds
            )
        case .t3:
            return await executeT3(command)
        case .mcp:
            return await executeMCP(command)
        }
    }

    private func executeT3(_ command: OrchestrateCommand) async -> OrchestrateResult {
        var payload: [String: Any] = ["task": command.target, "mode": "async"]
        if let rawInput = command.input?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawInput.isEmpty,
           let parsed = try? JSONSerialization.jsonObject(with: Data(rawInput.utf8)) as? [String: Any] {
            for (k, v) in parsed { payload[k] = v }
        }
        let jsonData = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
        let jsonText = String(decoding: jsonData, as: UTF8.self)

        if let override = t3ExecutableOverride, FileManager.default.isExecutableFile(atPath: override) {
            return await runProcess(
                executable: override,
                arguments: ["delegate", jsonText],
                cwd: command.cwd,
                stdinData: nil,
                timeoutSeconds: command.timeoutSeconds
            )
        }
        if let node = environment["T3_ACP_MCP_NODE"], !node.isEmpty, FileManager.default.isExecutableFile(atPath: node) {
            var args: [String] = []
            if let entry = environment["T3_ACP_MCP_ENTRYPOINT"], !entry.isEmpty {
                args.append(entry)
            }
            args += ["acp-mcp-call", "delegate_task", jsonText]
            return await runProcess(
                executable: node,
                arguments: args,
                cwd: command.cwd,
                stdinData: nil,
                extraEnv: ["ELECTRON_RUN_AS_NODE": "1"],
                timeoutSeconds: command.timeoutSeconds
            )
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for candidate in ["/usr/local/bin/t3", "\(home)/.local/bin/t3"] where FileManager.default.isExecutableFile(atPath: candidate) {
            return await runProcess(
                executable: candidate,
                arguments: ["delegate", jsonText],
                cwd: command.cwd,
                stdinData: nil,
                timeoutSeconds: command.timeoutSeconds
            )
        }
        return OrchestrateResult(
            ok: false,
            exitCode: 127,
            output: "",
            error: "T3 Code bridge is not available (set T3_ACP_MCP_NODE or install t3 CLI).",
            durationMs: 0
        )
    }

    private func executeMCP(_ command: OrchestrateCommand) async -> OrchestrateResult {
        let start = ContinuousClock.now
        let parts = command.target.split(separator: ":", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else {
            return OrchestrateResult(ok: false, exitCode: 2, output: "", error: "MCP target must be formatted as \"server:tool\".", durationMs: 0)
        }
        let (serverName, toolName) = (parts[0], parts[1])
        guard let server = mcpRegistry.server(named: serverName) else {
            return OrchestrateResult(
                ok: false,
                exitCode: 127,
                output: "",
                error: "MCP server \"\(serverName)\" is not registered. Add it with \"zeus tools add-mcp \(serverName) <command> [args...]\".",
                durationMs: 0
            )
        }
        let argumentsObj: [String: Any]
        if let rawInput = command.input?.trimmingCharacters(in: .whitespacesAndNewlines), !rawInput.isEmpty {
            guard let parsed = try? JSONSerialization.jsonObject(with: Data(rawInput.utf8)) as? [String: Any] else {
                return OrchestrateResult(ok: false, exitCode: 2, output: "", error: "MCP input must be a valid JSON object.", durationMs: 0)
            }
            argumentsObj = parsed
        } else {
            argumentsObj = [:]
        }

        let initReq: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": [
                "protocolVersion": "2024-11-05",
                "capabilities": [:] as [String: Any],
                "clientInfo": ["name": "zeus", "version": zeusVersion],
            ],
        ]
        let initializedNote: [String: Any] = ["jsonrpc": "2.0", "method": "notifications/initialized"]
        let callReq: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 2,
            "method": "tools/call",
            "params": ["name": toolName, "arguments": argumentsObj],
        ]
        func jsonLine(_ obj: [String: Any]) -> String {
            let data = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
            return String(decoding: data, as: UTF8.self) + "\n"
        }
        let stdinPayload = Data((jsonLine(initReq) + jsonLine(initializedNote) + jsonLine(callReq)).utf8)
        let procResult = await runProcess(
            executable: server.command,
            arguments: server.args,
            cwd: command.cwd,
            stdinData: stdinPayload,
            extraEnv: server.env,
            timeoutSeconds: command.timeoutSeconds
        )
        let durationMs = Self.elapsedMs(since: start)
        for line in procResult.output.split(whereSeparator: \.isNewline) {
            guard let data = String(line).data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (obj["id"] as? Int) == 2 else { continue }
            if let errorObj = obj["error"] as? [String: Any] {
                let message = (errorObj["message"] as? String) ?? "MCP tool error."
                return OrchestrateResult(ok: false, exitCode: 1, output: "", error: Self.sanitize(message), durationMs: durationMs)
            }
            if let resultObj = obj["result"] as? [String: Any] {
                let isError = (resultObj["isError"] as? Bool) == true
                if let content = resultObj["content"] as? [[String: Any]] {
                    let texts = content.compactMap { $0["text"] as? String }
                    let combined = Self.sanitize(texts.joined(separator: "\n"))
                    return OrchestrateResult(ok: !isError, exitCode: isError ? 1 : 0, output: combined, error: isError ? combined : nil, durationMs: durationMs)
                }
                let raw = (try? JSONSerialization.data(withJSONObject: resultObj)).map { String(decoding: $0, as: UTF8.self) } ?? ""
                return OrchestrateResult(ok: !isError, exitCode: isError ? 1 : 0, output: Self.sanitize(raw), error: nil, durationMs: durationMs)
            }
        }
        return OrchestrateResult(
            ok: false,
            exitCode: procResult.exitCode == 0 ? 1 : procResult.exitCode,
            output: procResult.output,
            error: procResult.error ?? "MCP server did not return a JSON-RPC response for id 2.",
            durationMs: durationMs
        )
    }

    private func runProcess(
        executable: String,
        arguments: [String],
        cwd: String?,
        stdinData: Data?,
        extraEnv: [String: String] = [:],
        timeoutSeconds: Int
    ) async -> OrchestrateResult {
        let start = ContinuousClock.now
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let cwd, !cwd.isEmpty {
            process.currentDirectoryURL = URL(fileURLWithPath: cwd)
        }
        if !extraEnv.isEmpty {
            var env = environment
            for (k, v) in extraEnv { env[k] = v }
            process.environment = env
        }
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        let stdinPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = stdinPipe

        let stdoutBox = DataBuffer()
        let stderrBox = DataBuffer()
        let stdoutDone = FlagBox()
        let stderrDone = FlagBox()

        do {
            try process.run()
        } catch {
            return OrchestrateResult(
                ok: false,
                exitCode: 127,
                output: "",
                error: Self.sanitize("Failed to launch \(executable): \(error.localizedDescription)"),
                durationMs: Self.elapsedMs(since: start)
            )
        }

        if let stdinData, !stdinData.isEmpty {
            try? stdinPipe.fileHandleForWriting.write(contentsOf: stdinData)
        }
        try? stdinPipe.fileHandleForWriting.close()

        DispatchQueue.global(qos: .userInitiated).async {
            let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            stdoutBox.set(data)
            stdoutDone.set(true)
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            stderrBox.set(data)
            stderrDone.set(true)
        }

        let timedOut = FlagBox()
        let deadline = ContinuousClock.now + .seconds(max(1, timeoutSeconds))
        while process.isRunning {
            if Task.isCancelled || ContinuousClock.now >= deadline {
                timedOut.set(true)
                ChildProcesses.end(process) {}
                break
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        let drainDeadline = ContinuousClock.now + .seconds(5)
        while (!stdoutDone.get() || !stderrDone.get()) && ContinuousClock.now < drainDeadline {
            try? await Task.sleep(for: .milliseconds(10))
        }

        let exitCode: Int32 = process.isRunning ? -1 : process.terminationStatus
        let outText = Self.sanitize(String(decoding: stdoutBox.get(), as: UTF8.self).trimmingCharacters(in: .newlines))
        let errRaw = Self.sanitize(String(decoding: stderrBox.get(), as: UTF8.self).trimmingCharacters(in: .newlines))
        let errText: String? = timedOut.get()
            ? (Task.isCancelled ? "Cancelled." : "Timed out after \(timeoutSeconds)s.")
            : (errRaw.isEmpty ? nil : errRaw)
        return OrchestrateResult(
            ok: !timedOut.get() && exitCode == 0,
            exitCode: exitCode,
            output: outText,
            error: errText,
            durationMs: Self.elapsedMs(since: start)
        )
    }

    private static func sanitize(_ text: String) -> String {
        let redacted = AuditLogger.redactSecrets(text)
        guard redacted.utf8.count > maxOutputBytes else { return redacted }
        let prefix = Data(redacted.utf8.prefix(maxOutputBytes))
        return String(decoding: prefix, as: UTF8.self) + "\n… [truncated]"
    }

    private static func elapsedMs(since start: ContinuousClock.Instant) -> Int {
        let d = start.duration(to: .now)
        return max(0, Int(d.components.seconds * 1000) + Int(d.components.attoseconds / 1_000_000_000_000_000))
    }
}

private final class DataBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func set(_ value: Data) { lock.withLock { data = value } }
    func get() -> Data { lock.withLock { data } }
}

private final class FlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    func set(_ value: Bool) { lock.withLock { flag = value } }
    func get() -> Bool { lock.withLock { flag } }
}
