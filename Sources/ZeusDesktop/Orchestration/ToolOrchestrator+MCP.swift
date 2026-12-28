import Foundation
import ZeusCore

/// Talks to an MCP server over its standard input and output, and stays until it has answered.
extension LocalToolOrchestrator {
    func executeMCP(_ command: OrchestrateCommand) async -> OrchestrateResult {
        let start = ContinuousClock.now
        let parts = command.target.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else {
            return Self.failure("MCP target must be formatted as \"server:tool\".", exitCode: 2)
        }
        guard let server = mcpRegistry.server(named: parts[0]) else {
            return Self.failure("MCP server \"\(parts[0])\" is not registered. Add it with \"zeus tools add-mcp \(parts[0]) <command> [args...]\".", exitCode: 127)
        }
        guard let executable = locate(server.command) else {
            return Self.failure("The program \"\(server.command)\" of the MCP server \"\(server.name)\" was not found.", exitCode: 127)
        }
        var arguments: [String: Any] = [:]
        if let text = command.input?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            guard let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else {
                return Self.failure("MCP input must be a valid JSON object.", exitCode: 2)
            }
            arguments = object
        }

        let process = ToolProcess(executable: executable, arguments: server.args, folder: command.cwd, environment: environment.merging(server.env) { $1 })
        let deadline = start + .seconds(command.timeoutSeconds)
        do { try process.start(outputDeadline: deadline) } catch {
            return Self.failure("Could not start \(executable): \(error.localizedDescription)", exitCode: 127, since: start)
        }
        defer {
            process.closeInput()
            process.end()
        }
        let talk = MCPTalk(process: process, deadline: deadline)
        do {
            _ = try await talk.ask("initialize", [
                "protocolVersion": "2024-11-05", "capabilities": [String: Any](), "clientInfo": ["name": "zeus", "version": zeusVersion],
            ])
            talk.tell("notifications/initialized")
            let answer = try await talk.ask("tools/call", ["name": parts[1], "arguments": arguments])
            let text = Self.forModel(Self.text(ofAnswer: answer)), isError = answer["isError"] as? Bool == true
            return OrchestrateResult(ok: !isError, exitCode: isError ? 1 : 0, output: text, error: isError ? text : nil, durationMs: Self.elapsedMs(since: start))
        } catch {
            return Self.failure(error.localizedDescription, since: start)
        }
    }

    private static func text(ofAnswer answer: [String: Any]) -> String {
        let texts = (answer["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
        guard texts.isEmpty else { return texts.joined(separator: "\n") }
        let rest = answer["structuredContent"] ?? answer
        return (try? JSONSerialization.data(withJSONObject: rest, options: [.fragmentsAllowed, .sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

private final class MCPTalk {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    private let process: ToolProcess
    private let deadline: ContinuousClock.Instant
    private var lastID = 0
    private var readBytes = 0
    private var answers: [Int: [String: Any]] = [:]

    init(process: ToolProcess, deadline: ContinuousClock.Instant) {
        (self.process, self.deadline) = (process, deadline)
    }

    func tell(_ method: String) { send(["jsonrpc": "2.0", "method": method]) }

    func ask(_ method: String, _ parameters: [String: Any]) async throws -> [String: Any] {
        guard !Task.isCancelled else { throw Failure(errorDescription: "Stopped.") }
        guard ContinuousClock.now < deadline else { throw Failure(errorDescription: "MCP deadline expired before sending the request.") }
        lastID += 1
        let id = lastID
        send(["jsonrpc": "2.0", "id": id, "method": method, "params": parameters])
        let ending = await process.wait(until: deadline) {
            readNewLines()
            return answers[id] != nil
        }
        guard ending == nil, let answer = answers[id] else {
            let said = String(decoding: process.errors, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let reason = switch ending {
            case .timedOut: "The MCP server did not answer in time. What was asked may still have been done."
            case .cancelled: "Stopped. The request may already have taken effect."
            default: "The MCP server ended without an answer."
            }
            throw Failure(errorDescription: said.isEmpty ? reason : "\(reason)\n\(said)")
        }
        if let error = answer["error"] as? [String: Any] { throw Failure(errorDescription: error["message"] as? String ?? "MCP tool error.") }
        return answer["result"] as? [String: Any] ?? [:]
    }

    private func send(_ message: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        process.write(data + Data("\n".utf8))
    }

    /// Only whole lines. Servers also print other things, and may ask something themselves.
    private func readNewLines() {
        let output = process.output
        guard output.count > readBytes, let end = output.lastIndex(of: UInt8(ascii: "\n")), end >= readBytes else { return }
        let lines = output[readBytes...end].split(separator: UInt8(ascii: "\n"))
        readBytes = end + 1
        for line in lines {
            guard let message = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any], let id = message["id"] else { continue }
            if let method = message["method"] as? String {
                send(method == "ping" ? ["jsonrpc": "2.0", "id": id, "result": [String: Any]()]
                    : ["jsonrpc": "2.0", "id": id, "error": ["code": -32_601, "message": "Not supported"]])
            } else if let id = id as? Int {
                answers[id] = message
            }
        }
    }
}
