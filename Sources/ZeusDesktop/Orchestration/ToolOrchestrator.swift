import Foundation
import ZeusCore

public protocol ToolOrchestrating: Sendable {
    func execute(_ command: OrchestrateCommand) async -> OrchestrateResult
}

/// Hands work to other programs: the shell, T3 Code, MCP servers, Shortcuts and AppleScript.
public final class LocalToolOrchestrator: ToolOrchestrating, Sendable {
    /// Of the output that goes to the model. The end says how it went, so the middle is left out.
    private static let mostOutput = 8_000

    let mcpRegistry: MCPClientRegistry
    let t3ExecutableOverride: String?
    let environment: [String: String]

    public init(
        mcpRegistry: MCPClientRegistry = MCPClientRegistry(),
        t3ExecutableOverride: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.mcpRegistry = mcpRegistry
        self.t3ExecutableOverride = t3ExecutableOverride
        self.environment = Self.withToolFolders(environment)
    }

    public func execute(_ command: OrchestrateCommand) async -> OrchestrateResult {
        switch command.kind {
        case .shell: await run("/bin/zsh", ["-lc", command.target], for: command)
        case .shortcut: await run("/usr/bin/shortcuts", ["run", command.target], for: command)
        case .applescript: await run("/usr/bin/osascript", ["-e", command.target], for: command)
        case .t3: await executeT3(command)
        case .mcp: await executeMCP(command)
        }
    }

    // MARK: - Programs

    private func run(_ executable: String, _ arguments: [String], for command: OrchestrateCommand) async -> OrchestrateResult {
        let result = await runProgram(executable, arguments, input: command.input, folder: command.cwd, timeoutSeconds: command.timeoutSeconds)
        return OrchestrateResult(ok: result.ok, exitCode: result.exitCode, output: Self.forModel(result.output),
                                 error: result.error.map(Self.forModel), durationMs: result.durationMs)
    }

    /// The whole output, as it was printed.
    func runProgram(_ executable: String, _ arguments: [String], input: String?, folder: String?, timeoutSeconds: Int) async -> OrchestrateResult {
        let start = ContinuousClock.now
        let process = ToolProcess(executable: executable, arguments: arguments, folder: folder, environment: environment)
        do { try process.start() } catch {
            return Self.failure("Could not start \(executable): \(error.localizedDescription)", exitCode: 127, since: start)
        }
        if let input { process.write(Data(input.utf8)) }
        process.closeInput()
        let ending = await process.wait(until: start + .seconds(timeoutSeconds))
        let output = Self.text(process.output), errors = Self.text(process.errors)
        switch ending {
        case let .exited(code):
            return OrchestrateResult(ok: code == 0, exitCode: code, output: output, error: errors.isEmpty ? nil : errors, durationMs: Self.elapsedMs(since: start))
        case .timedOut, .cancelled, nil:
            process.end()
            let reason = ending == .cancelled ? "Stopped." : "Not finished after \(timeoutSeconds) s, so it was ended. What it did until then stays done."
            return OrchestrateResult(ok: false, exitCode: -1, output: output, error: errors.isEmpty ? reason : "\(reason)\n\(errors)", durationMs: Self.elapsedMs(since: start))
        }
    }

    /// An app gets a short PATH from macOS, without the folders where people install their tools.
    private static func withToolFolders(_ environment: [String: String]) -> [String: String] {
        let home = environment["HOME"] ?? NSHomeDirectory()
        let known = (environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
        let extra = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"].filter { !known.contains($0) }
        return environment.merging(["PATH": (known + extra).joined(separator: ":")]) { $1 }
    }

    /// `npx` and `~/bin/server` as well as a whole path.
    func locate(_ name: String) -> String? {
        let files = FileManager.default, path = (name as NSString).expandingTildeInPath
        if path.contains("/") { return files.isExecutableFile(atPath: path) ? path : nil }
        return (environment["PATH"] ?? "").split(separator: ":").map { "\($0)/\(path)" }.first(where: files.isExecutableFile)
    }

    // MARK: - Results

    static func failure(_ message: String, exitCode: Int32 = 1, since start: ContinuousClock.Instant = .now) -> OrchestrateResult {
        OrchestrateResult(ok: false, exitCode: exitCode, output: "", error: forModel(message), durationMs: elapsedMs(since: start))
    }

    static func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines) }

    /// Without passwords and keys, and short enough to read. Only for texts that nobody has to parse any more.
    static func forModel(_ text: String) -> String { AuditLogger.redactSecrets(text).shortenedInTheMiddle(to: mostOutput) }

    static func elapsedMs(since start: ContinuousClock.Instant) -> Int { max(0, Int(start.duration(to: .now) / .milliseconds(1))) }
}
