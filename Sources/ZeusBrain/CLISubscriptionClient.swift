import Darwin
import Foundation
import ZeusCore
import ZeusDesktop

/// Pure helpers and security lockdown utilities for running local signed-in subscription CLIs
/// (`codex` for ChatGPT Pro/Plus plans, `claude` for Claude Code plans) in read-only, no-tool mode
/// without touching API keys or user repositories.
public enum CLISubscriptionHelpers {
    private static let strippedEnvPrefixes = [
        "OPENAI_", "ANTHROPIC_", "CLAUDE_", "CODEX_", "DEEPSEEK_",
        "GEMINI_", "GOOGLE_API_KEY", "MOONSHOT_", "OPENROUTER_", "FREELMAPI_", "FISH_",
    ]

    public static func sanitizedEnvironment(
        base: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        var env: [String: String] = [:]
        for key in ["HOME", "PATH", "USER", "LOGNAME", "LANG", "LC_ALL", "TMPDIR", "SHELL"] {
            if let value = base[key], !value.isEmpty {
                env[key] = value
            }
        }
        for (k, v) in env where strippedEnvPrefixes.contains(where: { k.hasPrefix($0) }) {
            _ = v
            env.removeValue(forKey: k)
        }
        let home = env["HOME"] ?? NSHomeDirectory()
        var pathParts = (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
            .split(separator: ":")
            .map(String.init)
        for extra in ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"] where !pathParts.contains(extra) {
            pathParts.append(extra)
        }
        env["PATH"] = pathParts.joined(separator: ":")
        return env
    }

    public static func locateExecutable(
        named binaryName: String,
        preferredPaths: [String]
    ) -> String? {
        var candidates = preferredPaths
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for entry in pathEnv.split(separator: ":").map(String.init) where entry.hasPrefix("/") {
                candidates.append("\(entry)/\(binaryName)")
            }
        }
        var seen = Set<String>()
        for path in candidates where seen.insert(path).inserted {
            guard isSafeExecutable(path) else { continue }
            return path
        }
        return nil
    }

    public static func isSafeExecutable(_ path: String) -> Bool {
        guard path.hasPrefix("/"),
              FileManager.default.isExecutableFile(atPath: path) else {
            return false
        }
        var st = stat()
        guard stat(path, &st) == 0 else { return false }
        let isRegular = (st.st_mode & S_IFMT) == S_IFREG
        let notWorldWritable = (st.st_mode & S_IWOTH) == 0
        guard isRegular && notWorldWritable else { return false }

        let parent = (path as NSString).deletingLastPathComponent
        var parentStat = stat()
        if stat(parent, &parentStat) == 0, (parentStat.st_mode & S_IWOTH) != 0 {
            return false
        }
        return true
    }

    public static func codexArguments(framePath: String, model: String) -> [String] {
        var args = [
            "exec",
            "--ephemeral",
            "--skip-git-repo-check",
            "--sandbox", "read-only",
            "--ignore-user-config",
            "--ignore-rules",
            "-c", "approval_policy=\"never\"",
            "--disable", "computer_use",
            "--disable", "browser_use",
            "--disable", "shell_tool",
            "--disable", "apps",
            "--disable", "unified_exec",
            "-c", "model_reasoning_effort=\"low\"",
            "--json",
            "-i", framePath,
        ]
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            args += ["-m", trimmed]
        }
        args.append("-")
        return args
    }

    static func systemPrompt(for request: PlannerRequest) -> String {
        if request.useStreamingCommands {
            return PlannerPrompt.appendingCustomInstructions(
                PlannerPrompt.streamingSystemPrompt(interactionMode: request.interactionMode),
                instructions: request.customInstructions
            )
        }
        return PlannerPrompt.appendingCustomInstructions(
            PlannerPrompt.systemPrompt(interactionMode: request.interactionMode),
            instructions: request.customInstructions
        )
            + "\n\nRespond with a single raw JSON object (no markdown fences or prose) containing {\"actions\": [{\"action\": \"...\", ...}]} matching Zeus tool calls."
    }

    public static func claudeArguments(systemPrompt: String, model: String) -> [String] {
        var args = [
            "-p",
            "--output-format", "stream-json",
            "--verbose",
            "--include-partial-messages",
            "--input-format", "stream-json",
            "--no-session-persistence",
            "--restricted",
            "--strict-mcp-config",
            "--tools", "",
            "--permission-prompts", "none",
            "--system-prompt", systemPrompt,
        ]
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            args += ["--model", trimmed]
        }
        return args
    }

    public struct CodexLineParse: Equatable, Sendable {
        public let textDelta: String?
        public let completedText: String?
        public let errorMessage: String?
    }

    public static func parseCodexJSONLine(_ rawLine: String) -> CodexLineParse {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return CodexLineParse(textDelta: nil, completedText: nil, errorMessage: nil)
        }
        guard trimmed.first == "{",
              let data = trimmed.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return CodexLineParse(textDelta: nil, completedText: nil, errorMessage: nil)
        }

        let type = (obj["type"] as? String) ?? ""
        if type == "error" || type == "turn.failed" {
            let msg = (obj["message"] as? String)
                ?? ((obj["error"] as? [String: Any])?["message"] as? String)
                ?? "Codex CLI turn failed."
            return CodexLineParse(textDelta: nil, completedText: nil, errorMessage: msg)
        }
        if type.contains("delta"), let delta = (obj["delta"] as? String) ?? (obj["text"] as? String) {
            return CodexLineParse(textDelta: delta, completedText: nil, errorMessage: nil)
        }
        if let item = obj["item"] as? [String: Any] {
            let itemType = (item["type"] as? String) ?? ""
            if itemType == "agent_message" || itemType == "message" {
                if let phase = (item["phase"] as? String)?.lowercased(), phase == "commentary" {
                    return CodexLineParse(textDelta: nil, completedText: nil, errorMessage: nil)
                }
                if let text = item["text"] as? String, !text.isEmpty {
                    return CodexLineParse(textDelta: nil, completedText: text, errorMessage: nil)
                }
                if let parts = item["content"] as? [[String: Any]] {
                    let joined = parts.compactMap { $0["text"] as? String }.joined()
                    if !joined.isEmpty {
                        return CodexLineParse(textDelta: nil, completedText: joined, errorMessage: nil)
                    }
                }
            }
        }
        return CodexLineParse(textDelta: nil, completedText: nil, errorMessage: nil)
    }

    public struct ClaudeLineParse: Equatable, Sendable {
        public let textDelta: String?
        public let completedText: String?
        public let errorMessage: String?
    }

    public static func parseClaudeJSONLine(_ rawLine: String) -> ClaudeLineParse {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.first == "{",
              let data = trimmed.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ClaudeLineParse(textDelta: nil, completedText: nil, errorMessage: nil)
        }

        let type = (obj["type"] as? String) ?? ""
        if type == "stream_event",
           let inner = obj["event"] as? [String: Any],
           let delta = inner["delta"] as? [String: Any],
           let text = delta["text"] as? String {
            return ClaudeLineParse(textDelta: text, completedText: nil, errorMessage: nil)
        }
        if type == "assistant",
           let msg = obj["message"] as? [String: Any],
           let content = msg["content"] as? [[String: Any]] {
            let text = content.compactMap { $0["text"] as? String }.joined()
            if !text.isEmpty {
                return ClaudeLineParse(textDelta: nil, completedText: text, errorMessage: nil)
            }
        }
        if type == "result" {
            let isErr = (obj["is_error"] as? Bool) ?? false
            let result = (obj["result"] as? String) ?? ""
            if isErr {
                return ClaudeLineParse(textDelta: nil, completedText: nil, errorMessage: result.isEmpty ? "Claude CLI error." : result)
            }
            if !result.isEmpty {
                return ClaudeLineParse(textDelta: nil, completedText: result, errorMessage: nil)
            }
        }
        return ClaudeLineParse(textDelta: nil, completedText: nil, errorMessage: nil)
    }

    fileprivate static func isolatedTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir
    }

    fileprivate static func runQuickProbe(executable: String, arguments: [String]) async -> (status: Int32, output: String) {
        await Task.detached { () -> (Int32, String) in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: executable)
            proc.arguments = arguments
            proc.environment = sanitizedEnvironment()
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe
            do {
                try proc.run()
            } catch {
                return (1, error.localizedDescription)
            }
            proc.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let out = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (proc.terminationStatus, out)
        }.value
    }
}

/// Runs visual planning turns through the user's locally installed & signed-in OpenAI Codex CLI
/// (`codex exec -i ...`) with zero stored API keys and read-only sandboxing.
public final class ChatGPTCodexCLIClient: VisionPlannerClient, @unchecked Sendable {
    public let model: String

    public init(model: String = "gpt-6-luna") {
        self.model = model
    }

    public static func locateBinary() -> String? {
        let home = NSHomeDirectory()
        return CLISubscriptionHelpers.locateExecutable(
            named: "codex",
            preferredPaths: [
                "\(home)/.local/bin/codex",
                "/opt/homebrew/bin/codex",
                "/usr/local/bin/codex",
            ]
        )
    }

    public func ping() async throws -> PingResult {
        let start = ContinuousClock.now
        guard let bin = Self.locateBinary() else {
            throw ProviderClientError.httpError(statusCode: 404, message: "Codex CLI not found in PATH or ~/.local/bin/codex.")
        }
        let probe = await CLISubscriptionHelpers.runQuickProbe(executable: bin, arguments: ["login", "status"])
        guard probe.status == 0 else {
            throw ProviderClientError.httpError(statusCode: 401, message: "Codex CLI is not signed in. Run `codex login` once in Terminal.")
        }
        return PingResult(
            ok: true,
            provider: .chatgptCLI,
            model: model,
            latencyMs: Int(start.elapsedMilliseconds.rounded()),
            message: "Codex CLI ready (\(model))"
        )
    }

    public func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        try await collectStreamAsPlannerResponse(client: self, request: request, model: model)
    }

    public nonisolated func streamNextStep(request: PlannerRequest) -> AsyncThrowingStream<PlannerStreamEvent, Error> {
        let resolvedModel = model
        return AsyncThrowingStream { continuation in
            let task = Task {
                guard let bin = Self.locateBinary() else {
                    continuation.finish(throwing: ProviderClientError.httpError(
                        statusCode: 404,
                        message: "Codex CLI (`codex`) was not found. Install Codex CLI and run `codex login`."
                    ))
                    return
                }
                guard let tempDir = try? CLISubscriptionHelpers.isolatedTempDir(prefix: "zeus-codex") else {
                    continuation.finish(throwing: ProviderClientError.invalidEndpoint("Unable to create isolated temp directory."))
                    return
                }
                defer { try? FileManager.default.removeItem(at: tempDir) }

                let frameURL = tempDir.appendingPathComponent("frame.jpg")
                let jpegData = request.preEncodedFrameData
                    ?? CoordinateGridOverlay.jpegData(for: request.frame, drawGrid: request.useCoordinateGrid)
                do {
                    try jpegData.write(to: frameURL, options: .atomic)
                } catch {
                    continuation.finish(throwing: error)
                    return
                }

                let systemPrompt = CLISubscriptionHelpers.systemPrompt(for: request)
                let combinedPrompt = """
                \(systemPrompt)

                \(request.formattedUserText())
                """

                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: bin)
                proc.arguments = CLISubscriptionHelpers.codexArguments(framePath: frameURL.path, model: resolvedModel)
                proc.currentDirectoryURL = tempDir
                proc.environment = CLISubscriptionHelpers.sanitizedEnvironment()

                let stdinPipe = Pipe()
                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                proc.standardInput = stdinPipe
                proc.standardOutput = stdoutPipe
                proc.standardError = stderrPipe

                do {
                    try proc.run()
                } catch {
                    continuation.finish(throwing: error)
                    return
                }
                defer {
                    if proc.isRunning { proc.terminate() }
                }

                let stdinData = Data(combinedPrompt.utf8)
                let writeHandle = stdinPipe.fileHandleForWriting
                Task.detached {
                    try? writeHandle.write(contentsOf: stdinData)
                    try? writeHandle.close()
                }

                let start = ContinuousClock.now
                var ttftMs: Double?
                var decoder = StreamCommandDecoder()
                var streamedText = ""
                var receivedDelta = false
                var lastCompletedText = ""
                var errorMessage: String?

                do {
                    for try await line in stdoutPipe.fileHandleForReading.bytes.lines {
                        if Task.isCancelled { break }
                        let parsed = CLISubscriptionHelpers.parseCodexJSONLine(line)
                        if let err = parsed.errorMessage {
                            errorMessage = err
                        }
                        if let delta = parsed.textDelta, !delta.isEmpty {
                            receivedDelta = true
                            streamedText += delta
                            if ttftMs == nil { ttftMs = start.elapsedMilliseconds }
                            if request.useStreamingCommands {
                                for action in decoder.ingest(delta) {
                                    continuation.yield(.action(action))
                                }
                            }
                        } else if let full = parsed.completedText, !full.isEmpty {
                            lastCompletedText = full
                            if !receivedDelta {
                                if ttftMs == nil { ttftMs = start.elapsedMilliseconds }
                                if request.useStreamingCommands {
                                    for action in decoder.ingest(full + "\n") {
                                        continuation.yield(.action(action))
                                    }
                                }
                            }
                        }
                    }
                } catch {
                    if !Task.isCancelled {
                        continuation.finish(throwing: error)
                        return
                    }
                }

                proc.waitUntilExit()
                if Task.isCancelled {
                    continuation.finish(throwing: CancellationError())
                    return
                }
                if let errorMessage {
                    continuation.finish(throwing: ProviderClientError.httpError(statusCode: 500, message: errorMessage))
                    return
                }
                if proc.terminationStatus != 0 && streamedText.isEmpty && lastCompletedText.isEmpty {
                    let errData = (try? stderrPipe.fileHandleForReading.readToEnd()) ?? Data()
                    let errBody = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Codex CLI exited with \(proc.terminationStatus)."
                    continuation.finish(throwing: ProviderClientError.httpError(statusCode: Int(proc.terminationStatus), message: errBody))
                    return
                }

                if request.useStreamingCommands {
                    for action in decoder.finish() {
                        continuation.yield(.action(action))
                    }
                }
                let finalText = streamedText.isEmpty ? lastCompletedText : streamedText
                continuation.yield(.completed(
                    modelUsed: resolvedModel,
                    latencyMs: Int(start.elapsedMilliseconds.rounded()),
                    ttftMs: ttftMs ?? start.elapsedMilliseconds,
                    usage: nil,
                    rawAssistantText: finalText
                ))
                continuation.finish()
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}

/// Runs visual planning turns through the user's locally installed & signed-in Claude Code CLI
/// (`claude -p --output-format stream-json --restricted --strict-mcp-config --tools ""`)
/// without touching API keys or workspace files.
public final class ClaudeCodeCLIClient: VisionPlannerClient, @unchecked Sendable {
    public let model: String

    public init(model: String = "sonnet") {
        self.model = model
    }

    public static func locateBinary() -> String? {
        let home = NSHomeDirectory()
        return CLISubscriptionHelpers.locateExecutable(
            named: "claude",
            preferredPaths: [
                "\(home)/.local/bin/claude",
                "/opt/homebrew/bin/claude",
                "/usr/local/bin/claude",
            ]
        )
    }

    public func ping() async throws -> PingResult {
        let start = ContinuousClock.now
        guard let bin = Self.locateBinary() else {
            throw ProviderClientError.httpError(statusCode: 404, message: "Claude Code CLI (`claude`) not found.")
        }
        let probe = await CLISubscriptionHelpers.runQuickProbe(executable: bin, arguments: ["--version"])
        guard probe.status == 0 else {
            throw ProviderClientError.httpError(statusCode: 401, message: "Claude Code CLI unavailable: \(probe.output)")
        }
        return PingResult(
            ok: true,
            provider: .claudeCodeCLI,
            model: model,
            latencyMs: Int(start.elapsedMilliseconds.rounded()),
            message: "Claude CLI ready (\(probe.output))"
        )
    }

    public func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        try await collectStreamAsPlannerResponse(client: self, request: request, model: model)
    }

    public nonisolated func streamNextStep(request: PlannerRequest) -> AsyncThrowingStream<PlannerStreamEvent, Error> {
        let resolvedModel = model
        return AsyncThrowingStream { continuation in
            let task = Task {
                guard let bin = Self.locateBinary() else {
                    continuation.finish(throwing: ProviderClientError.httpError(
                        statusCode: 404,
                        message: "Claude Code CLI (`claude`) not found in PATH or ~/.local/bin/claude."
                    ))
                    return
                }
                guard let tempDir = try? CLISubscriptionHelpers.isolatedTempDir(prefix: "zeus-claude") else {
                    continuation.finish(throwing: ProviderClientError.invalidEndpoint("Unable to create isolated temp directory."))
                    return
                }
                defer { try? FileManager.default.removeItem(at: tempDir) }

                let frameData = request.preEncodedFrameData
                    ?? CoordinateGridOverlay.jpegData(for: request.frame, drawGrid: request.useCoordinateGrid)
                let frameMime = request.preEncodedFrameMimeType
                    ?? (request.useCoordinateGrid && request.frame.cgImage != nil ? "image/jpeg" : request.frame.mimeType)
                let userPayload: [String: Any] = [
                    "type": "user",
                    "message": [
                        "role": "user",
                        "content": [
                            [
                                "type": "image",
                                "source": [
                                    "type": "base64",
                                    "media_type": frameMime,
                                    "data": frameData.base64EncodedString(),
                                ],
                            ],
                            [
                                "type": "text",
                                "text": request.formattedUserText(),
                            ],
                        ],
                    ],
                ]
                guard let jsonInputData = try? JSONSerialization.data(withJSONObject: userPayload) else {
                    continuation.finish(throwing: ProviderClientError.invalidEndpoint("Failed to encode Claude stream-json input."))
                    return
                }

                let systemPrompt = CLISubscriptionHelpers.systemPrompt(for: request)
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: bin)
                proc.arguments = CLISubscriptionHelpers.claudeArguments(systemPrompt: systemPrompt, model: resolvedModel)
                proc.currentDirectoryURL = tempDir
                proc.environment = CLISubscriptionHelpers.sanitizedEnvironment()

                let stdinPipe = Pipe()
                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                proc.standardInput = stdinPipe
                proc.standardOutput = stdoutPipe
                proc.standardError = stderrPipe

                do {
                    try proc.run()
                } catch {
                    continuation.finish(throwing: error)
                    return
                }
                defer {
                    if proc.isRunning { proc.terminate() }
                }

                var wireLine = jsonInputData
                wireLine.append(Data("\n".utf8))
                let writeData = wireLine
                let writeHandle = stdinPipe.fileHandleForWriting
                Task.detached {
                    try? writeHandle.write(contentsOf: writeData)
                    try? writeHandle.close()
                }

                let start = ContinuousClock.now
                var ttftMs: Double?
                var decoder = StreamCommandDecoder()
                var streamedText = ""
                var receivedDelta = false
                var fallbackFullText = ""
                var errorMessage: String?

                do {
                    for try await line in stdoutPipe.fileHandleForReading.bytes.lines {
                        if Task.isCancelled { break }
                        let parsed = CLISubscriptionHelpers.parseClaudeJSONLine(line)
                        if let err = parsed.errorMessage {
                            errorMessage = err
                        }
                        if let delta = parsed.textDelta, !delta.isEmpty {
                            receivedDelta = true
                            streamedText += delta
                            if ttftMs == nil { ttftMs = start.elapsedMilliseconds }
                            if request.useStreamingCommands {
                                for action in decoder.ingest(delta) {
                                    continuation.yield(.action(action))
                                }
                            }
                        } else if let full = parsed.completedText, !full.isEmpty {
                            fallbackFullText = full
                            if !receivedDelta {
                                if ttftMs == nil { ttftMs = start.elapsedMilliseconds }
                                if request.useStreamingCommands {
                                    for action in decoder.ingest(full + "\n") {
                                        continuation.yield(.action(action))
                                    }
                                }
                            }
                        }
                    }
                } catch {
                    if !Task.isCancelled {
                        continuation.finish(throwing: error)
                        return
                    }
                }

                proc.waitUntilExit()
                if Task.isCancelled {
                    continuation.finish(throwing: CancellationError())
                    return
                }
                if let errorMessage {
                    continuation.finish(throwing: ProviderClientError.httpError(statusCode: 500, message: errorMessage))
                    return
                }
                if proc.terminationStatus != 0 && streamedText.isEmpty && fallbackFullText.isEmpty {
                    let errData = (try? stderrPipe.fileHandleForReading.readToEnd()) ?? Data()
                    let errBody = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Claude CLI exited with \(proc.terminationStatus)."
                    continuation.finish(throwing: ProviderClientError.httpError(statusCode: Int(proc.terminationStatus), message: errBody))
                    return
                }

                if request.useStreamingCommands {
                    for action in decoder.finish() {
                        continuation.yield(.action(action))
                    }
                }
                let finalText = streamedText.isEmpty ? fallbackFullText : streamedText
                continuation.yield(.completed(
                    modelUsed: resolvedModel,
                    latencyMs: Int(start.elapsedMilliseconds.rounded()),
                    ttftMs: ttftMs ?? start.elapsedMilliseconds,
                    usage: nil,
                    rawAssistantText: finalText
                ))
                continuation.finish()
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}

private func collectStreamAsPlannerResponse(
    client: VisionPlannerClient,
    request: PlannerRequest,
    model: String
) async throws -> PlannerResponse {
    let start = ContinuousClock.now
    var rawText = ""
    var ttftMs: Double?
    var usage: TokenUsage?
    var resolvedModel = model
    var streamedActions: [DesktopAction] = []

    for try await event in client.streamNextStep(request: request) {
        switch event {
        case let .action(action):
            streamedActions.append(action)
        case .fallbackActivated:
            break
        case let .completed(m, _, firstMs, u, raw):
            resolvedModel = m
            ttftMs = firstMs
            usage = u
            rawText = raw ?? rawText
        }
    }

    _ = streamedActions
    let parsedActions: [ToolCallPayload] = []
    return PlannerResponse(
        toolCalls: parsedActions,
        assistantText: rawText,
        modelUsed: resolvedModel,
        latencyMs: Int(start.elapsedMilliseconds.rounded()),
        ttftMs: ttftMs,
        usage: usage
    )
}
