import Darwin
import Foundation
import ZeusCore
import ZeusDesktop

/// Pure helpers and security lockdown utilities for running local signed-in subscription CLIs
/// (`codex` for ChatGPT Pro/Plus plans, `claude` for Claude Code plans) in read-only, no-tool mode
/// without touching API keys or user repositories.
public enum CLISubscriptionHelpers {
    public static let defaultTurnTimeoutSeconds: TimeInterval = 45.0
    public static let defaultProbeTimeoutSeconds: TimeInterval = 10.0

    /// What a second try may still take: the person waits once, not twice. Nil when there is no useful time left.
    static func remaining(of total: TimeInterval, since start: ContinuousClock.Instant) -> TimeInterval? {
        let left = total - start.elapsedMilliseconds / 1000
        return left >= min(1, total / 2) ? left : nil
    }

    static func timeoutError(tool: String, seconds: TimeInterval) -> ProviderClientError {
        .httpError(statusCode: 504, message: "\(tool) CLI timed out after \(Int(seconds.rounded()))s.")
    }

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

    public static func codexArguments(framePath: String?, secondPicturePath: String? = nil, model: String) -> [String] {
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
        ]
        if let framePath, !framePath.isEmpty {
            args += ["-i", framePath]
        }
        if let secondPicturePath { args += ["-i", secondPicturePath] }
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            args += ["-m", trimmed]
        }
        args.append("-")
        return args
    }

    /// The screen goes along with a second picture too, as the AI has to act on the screen.
    static func screenPicture(for request: PlannerRequest) -> (data: Data, mime: String)? {
        guard request.includeImage || request.zoomedCropImageData != nil else { return nil }
        return (request.preEncodedFrameData ?? CoordinateGridOverlay.jpegData(for: request.frame, drawGrid: request.useCoordinateGrid),
                request.preEncodedFrameMimeType ?? (request.useCoordinateGrid && request.frame.cgImage != nil ? "image/jpeg" : request.frame.mimeType))
    }

    static func userText(for request: PlannerRequest) -> String {
        request.formattedUserText()
            + (request.zoomedCropImageData == nil ? "" : "\n[ZOOMED CROP INSPECTION] \(request.zoomedCropNote ?? "")")
    }

    static func claudeContent(for request: PlannerRequest) -> [[String: Any]] {
        let pictures = [screenPicture(for: request), request.zoomedCropImageData.map { ($0, "image/jpeg") }].compactMap { $0 }
        return pictures.map { picture in
            ["type": "image", "source": ["type": "base64", "media_type": picture.mime, "data": picture.data.base64EncodedString()]]
        } + [["type": "text", "text": userText(for: request)]]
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
        public let isTerminalResult: Bool

        public init(
            textDelta: String?,
            completedText: String?,
            errorMessage: String?,
            isTerminalResult: Bool = false
        ) {
            self.textDelta = textDelta
            self.completedText = completedText
            self.errorMessage = errorMessage
            self.isTerminalResult = isTerminalResult
        }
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
                return ClaudeLineParse(
                    textDelta: nil,
                    completedText: nil,
                    errorMessage: result.isEmpty ? "Claude CLI error." : result,
                    isTerminalResult: true
                )
            }
            if !result.isEmpty {
                return ClaudeLineParse(
                    textDelta: nil,
                    completedText: result,
                    errorMessage: nil,
                    isTerminalResult: true
                )
            }
            return ClaudeLineParse(
                textDelta: nil,
                completedText: nil,
                errorMessage: nil,
                isTerminalResult: true
            )
        }
        return ClaudeLineParse(textDelta: nil, completedText: nil, errorMessage: nil)
    }

    fileprivate static func isolatedTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir
    }

    fileprivate static func runQuickProbe(
        executable: String,
        arguments: [String],
        timeoutSeconds: TimeInterval = defaultProbeTimeoutSeconds
    ) async -> (status: Int32, output: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.environment = sanitizedEnvironment()

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        let exitBox = ProcessExitBox()
        let guardController = CLISubprocessGuard(maxStderrBytes: 65_536)
        let stdoutCollector = CappedPipeCollector(maxBytes: 65_536)

        proc.terminationHandler = { p in
            p.terminationHandler = nil
            guardController.markExited()
            exitBox.complete(status: p.terminationStatus)
        }

        stdoutCollector.attach(to: outPipe)
        do {
            let started = try guardController.attachAndStart(proc, stderrPipe: errPipe)
            guard started else {
                proc.terminationHandler = nil
                _ = stdoutCollector.drain(from: outPipe)
                _ = guardController.drainRemainingStderr(errPipe)
                return (1, "Probe cancelled before launch.")
            }
        } catch {
            proc.terminationHandler = nil
            _ = stdoutCollector.drain(from: outPipe)
            _ = guardController.drainRemainingStderr(errPipe)
            return (1, error.localizedDescription)
        }

        let watchdog = Task.detached(priority: .utility) {
            let delayNs = UInt64(max(0.05, timeoutSeconds) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: delayNs)
            if !Task.isCancelled {
                guardController.terminate(markTimedOut: true)
            }
        }
        let status = await exitBox.wait()
        watchdog.cancel()

        let outText = stdoutCollector.drain(from: outPipe)
        let errText = guardController.drainRemainingStderr(errPipe)
        if guardController.didTimeOut {
            return (124, "Timed out after \(Int(timeoutSeconds.rounded()))s.")
        }
        let combined = [outText, errText].filter { !$0.isEmpty }.joined(separator: "\n")
        return (status, combined)
    }
}

private final class ProcessExitBox: @unchecked Sendable {
    private let lock = NSLock()
    private var exitStatus: Int32?
    private var waiters: [CheckedContinuation<Int32, Never>] = []

    func complete(status: Int32) {
        let pending: [CheckedContinuation<Int32, Never>] = lock.withLock {
            guard exitStatus == nil else { return [] }
            exitStatus = status
            let copy = waiters
            waiters.removeAll()
            return copy
        }
        for waiter in pending {
            waiter.resume(returning: status)
        }
    }

    func wait() async -> Int32 {
        await withCheckedContinuation { continuation in
            let immediate: Int32? = lock.withLock {
                if let status = exitStatus {
                    return status
                }
                waiters.append(continuation)
                return nil
            }
            if let immediate {
                continuation.resume(returning: immediate)
            }
        }
    }
}

private final class CappedPipeCollector: @unchecked Sendable {
    private let lock = NSLock()
    private let maxBytes: Int
    private var buffer = Data()

    init(maxBytes: Int = 32_768) {
        self.maxBytes = maxBytes
    }

    func attach(to pipe: Pipe) {
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            self?.append(chunk)
        }
    }

    func drain(from pipe: Pipe) -> String {
        let handle = pipe.fileHandleForReading
        handle.readabilityHandler = nil
        drainNonBlocking(fd: handle.fileDescriptor)
        let data = lock.withLock { buffer }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func drainNonBlocking(fd: Int32) {
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
        var temp = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = temp.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress, raw.count)
            }
            if n > 0 {
                append(Data(temp[0..<n]))
            } else {
                break
            }
        }
    }

    private func append(_ chunk: Data) {
        lock.withLock {
            let remaining = maxBytes - buffer.count
            guard remaining > 0 else { return }
            if chunk.count <= remaining {
                buffer.append(chunk)
            } else {
                buffer.append(chunk.prefix(remaining))
            }
        }
    }
}

private final class StdoutLineBridge: @unchecked Sendable {
    private let ioQueue = DispatchQueue(label: "dev.danslab.zeus.cli-stdout")
    private let queueKey = DispatchSpecificKey<UInt8>()
    private var residual = Data()
    private var finished = false
    private var continuation: AsyncThrowingStream<String, Error>.Continuation?
    private var readHandle: FileHandle?
    private var readSource: DispatchSourceRead?

    let stream: AsyncThrowingStream<String, Error>

    init() {
        ioQueue.setSpecific(key: queueKey, value: 1)
        var captured: AsyncThrowingStream<String, Error>.Continuation?
        self.stream = AsyncThrowingStream { cont in
            captured = cont
        }
        self.continuation = captured
    }

    deinit {
        readSource?.cancel()
    }

    private func onQueueSync(_ body: () -> Void) {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            body()
        } else {
            ioQueue.sync(execute: body)
        }
    }

    func attach(to pipe: Pipe) {
        let handle = pipe.fileHandleForReading
        let fd = handle.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
        onQueueSync {
            guard !finished else { return }
            readHandle = handle
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
            source.setEventHandler { [weak self] in
                guard let self, !self.finished else { return }
                if self.readAvailableNonBlockingOnQueue(fd: fd) {
                    self.finishEOFOnQueue()
                }
            }
            source.setCancelHandler {
                _ = handle
            }
            readSource = source
            source.resume()
        }
    }

    func drainAndClose(from pipe: Pipe) {
        let fd = pipe.fileHandleForReading.fileDescriptor
        onQueueSync {
            guard !finished else { return }
            _ = readAvailableNonBlockingOnQueue(fd: fd)
            finishEOFOnQueue()
        }
    }

    func close() {
        onQueueSync {
            guard !finished else { return }
            finished = true
            let source = readSource
            readSource = nil
            readHandle = nil
            let cont = continuation
            continuation = nil
            residual.removeAll()
            source?.cancel()
            cont?.finish()
        }
    }

    /// Returns true on EOF or unrecoverable read error; false on EAGAIN/EWOULDBLOCK.
    private func readAvailableNonBlockingOnQueue(fd: Int32) -> Bool {
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
        var temp = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = temp.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress, raw.count)
            }
            if n > 0 {
                ingestOnQueue(Data(temp[0..<n]))
            } else if n == 0 {
                return true
            } else {
                let err = errno
                if err == EINTR {
                    continue
                }
                if err == EAGAIN || err == EWOULDBLOCK {
                    return false
                }
                return true
            }
        }
    }

    private func ingestOnQueue(_ chunk: Data) {
        guard !finished else { return }
        residual.append(chunk)
        while let nlIndex = residual.firstIndex(of: 0x0A) {
            let lineData = residual[residual.startIndex..<nlIndex]
            residual.removeSubrange(residual.startIndex...nlIndex)
            let str = String(decoding: lineData, as: UTF8.self)
            continuation?.yield(str)
        }
    }

    private func finishEOFOnQueue() {
        guard !finished else { return }
        finished = true
        let source = readSource
        readSource = nil
        readHandle = nil
        let cont = continuation
        continuation = nil
        if !residual.isEmpty {
            let tail = String(decoding: residual, as: UTF8.self)
            residual.removeAll()
            if !tail.isEmpty {
                cont?.yield(tail)
            }
        }
        source?.cancel()
        cont?.finish()
    }
}

private final class CLISubprocessGuard: @unchecked Sendable {
    private let lock = NSLock()
    private let stderrCollector: CappedPipeCollector
    private var stdoutBridge: StdoutLineBridge?
    private var process: Process?
    private var terminated = false
    private var exited = false
    private var timedOut = false
    private var didSendSignal = false
    private var timeoutWorkItem: DispatchWorkItem?
    private var postResultGraceWorkItem: DispatchWorkItem?

    init(maxStderrBytes: Int = 32_768) {
        self.stderrCollector = CappedPipeCollector(maxBytes: maxStderrBytes)
    }

    var didTimeOut: Bool {
        lock.withLock { timedOut }
    }

    func markExited() {
        let (timeout, grace) = lock.withLock { () -> (DispatchWorkItem?, DispatchWorkItem?) in
            exited = true
            process = nil
            let items = (timeoutWorkItem, postResultGraceWorkItem)
            timeoutWorkItem = nil
            postResultGraceWorkItem = nil
            return items
        }
        timeout?.cancel()
        grace?.cancel()
    }

    func scheduleTimeout(after seconds: TimeInterval) {
        let item = DispatchWorkItem { [weak self] in
            self?.terminate(markTimedOut: true)
        }
        let (shouldSchedule, previous) = lock.withLock { () -> (Bool, DispatchWorkItem?) in
            guard !exited, !terminated else { return (false, nil) }
            let old = timeoutWorkItem
            timeoutWorkItem = item
            return (true, old)
        }
        previous?.cancel()
        guard shouldSchedule else { return }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(
            deadline: .now() + max(0.05, seconds),
            execute: item
        )
    }

    func schedulePostResultGrace(after seconds: TimeInterval) {
        let item = DispatchWorkItem { [weak self] in
            self?.terminate(markTimedOut: false)
        }
        let (shouldSchedule, previous) = lock.withLock { () -> (Bool, DispatchWorkItem?) in
            guard !exited, !terminated else { return (false, nil) }
            let old = postResultGraceWorkItem
            postResultGraceWorkItem = item
            return (true, old)
        }
        previous?.cancel()
        guard shouldSchedule else { return }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(
            deadline: .now() + max(0.05, seconds),
            execute: item
        )
    }

    func cancelTimers() {
        let (timeout, grace) = lock.withLock { () -> (DispatchWorkItem?, DispatchWorkItem?) in
            let items = (timeoutWorkItem, postResultGraceWorkItem)
            timeoutWorkItem = nil
            postResultGraceWorkItem = nil
            return items
        }
        timeout?.cancel()
        grace?.cancel()
    }

    func attachStdoutBridge(_ bridge: StdoutLineBridge) {
        lock.withLock {
            stdoutBridge = bridge
        }
    }

    func attachAndStart(_ proc: Process, stderrPipe: Pipe) throws -> Bool {
        let shouldStart = lock.withLock { !terminated }
        guard shouldStart else { return false }

        stderrCollector.attach(to: stderrPipe)
        do {
            try proc.run()
        } catch {
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            throw error
        }

        let shouldTerminateNow = lock.withLock { () -> Bool in
            guard !exited else { return false }
            process = proc
            return terminated
        }
        if shouldTerminateNow {
            signalProcess(proc)
        }
        return true
    }

    func terminate(markTimedOut: Bool) {
        let (procToStop, bridgeToClose, timeout, grace) = lock.withLock { () -> (Process?, StdoutLineBridge?, DispatchWorkItem?, DispatchWorkItem?) in
            if markTimedOut && !exited {
                timedOut = true
            }
            terminated = true
            let items = (timeoutWorkItem, postResultGraceWorkItem)
            timeoutWorkItem = nil
            postResultGraceWorkItem = nil
            let bridge = stdoutBridge
            guard !exited, !didSendSignal else { return (nil, bridge, items.0, items.1) }
            return (process, bridge, items.0, items.1)
        }
        timeout?.cancel()
        grace?.cancel()
        bridgeToClose?.close()
        if let procToStop {
            signalProcess(procToStop)
        }
    }

    func drainRemainingStderr(_ stderrPipe: Pipe) -> String {
        stderrCollector.drain(from: stderrPipe)
    }

    private func signalProcess(_ proc: Process) {
        let shouldSend = lock.withLock { () -> Bool in
            guard !exited, !didSendSignal else { return false }
            didSendSignal = true
            return true
        }
        guard shouldSend, proc.isRunning else { return }
        let pid = proc.processIdentifier
        proc.terminate()
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.4) { [weak self] in
            let stillAlive = self?.lock.withLock { !(self?.exited ?? true) } ?? false
            if stillAlive && proc.isRunning {
                Darwin.kill(pid, SIGKILL)
            }
        }
    }
}

/// Runs visual planning turns through the user's locally installed & signed-in OpenAI Codex CLI
/// (`codex exec -i ...`) with zero stored API keys and read-only sandboxing.
public final class ChatGPTCodexCLIClient: VisionPlannerClient, @unchecked Sendable {
    public let model: String
    public let turnTimeoutSeconds: TimeInterval
    private let executablePathOverride: String?

    public init(
        model: String = "gpt-6-luna",
        turnTimeoutSeconds: TimeInterval = CLISubscriptionHelpers.defaultTurnTimeoutSeconds,
        executablePathOverride: String? = nil,
        useWarmSession: Bool = true
    ) {
        self.model = model
        self.turnTimeoutSeconds = turnTimeoutSeconds
        self.executablePathOverride = executablePathOverride
        self.useWarmSession = useWarmSession
    }

    public let useWarmSession: Bool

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

    private func resolveBinary() -> String? {
        if let override = executablePathOverride {
            return CLISubscriptionHelpers.isSafeExecutable(override) ? override : nil
        }
        return Self.locateBinary()
    }

    public static func isAuthenticatedReady() async -> Bool {
        guard let bin = locateBinary() else { return false }
        let probe = await CLISubscriptionHelpers.runQuickProbe(
            executable: bin,
            arguments: ["login", "status"],
            timeoutSeconds: 4.0
        )
        return probe.status == 0
    }

    public func ping() async throws -> PingResult {
        let start = ContinuousClock.now
        guard let bin = resolveBinary() else {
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
        let timeoutSeconds = turnTimeoutSeconds
        let binPath = resolveBinary()
        let tryWarm = useWarmSession && executablePathOverride == nil
        return AsyncThrowingStream { continuation in
            let guardController = CLISubprocessGuard()
            let task = Task {
                guard let bin = binPath else {
                    continuation.finish(throwing: ProviderClientError.httpError(
                        statusCode: 404,
                        message: "Codex CLI (`codex`) was not found. Install Codex CLI and run `codex login`."
                    ))
                    return
                }
                let turnStart = ContinuousClock.now
                let systemPrompt = CLISubscriptionHelpers.systemPrompt(for: request)
                let userText = CLISubscriptionHelpers.userText(for: request)
                let screen = CLISubscriptionHelpers.screenPicture(for: request)

                if tryWarm {
                    final class WarmDeltaBox: @unchecked Sendable {
                        let lock = NSLock()
                        var decoder = StreamCommandDecoder()
                        var emittedAction = false
                    }
                    let box = WarmDeltaBox()
                    let imageDataURL = screen.map { "data:\($0.mime);base64,\($0.data.base64EncodedString())" }
                    let warmStart = ContinuousClock.now
                    if let warm = await WarmCodexAppServerPool.shared.runTurn(
                        binaryPath: bin,
                        model: resolvedModel,
                        systemPrompt: systemPrompt,
                        userText: userText,
                        imageDataURL: imageDataURL,
                        secondImageDataURL: request.zoomedCropImageData.map { "data:image/jpeg;base64,\($0.base64EncodedString())" },
                        effort: "low",
                        timeoutSeconds: timeoutSeconds,
                        onDelta: { delta in
                            guard request.useStreamingCommands else { return }
                            let actions = box.lock.withLock {
                                let out = box.decoder.ingest(delta)
                                if !out.isEmpty { box.emittedAction = true }
                                return out
                            }
                            for action in actions {
                                continuation.yield(.action(action))
                            }
                        }
                    ), !warm.text.isEmpty {
                        if request.useStreamingCommands {
                            let tail = box.lock.withLock {
                                let out = box.decoder.finish()
                                if !out.isEmpty { box.emittedAction = true }
                                return out
                            }
                            for action in tail {
                                continuation.yield(.action(action))
                            }
                        }
                        continuation.yield(.completed(
                            modelUsed: resolvedModel,
                            latencyMs: Int(warmStart.elapsedMilliseconds.rounded()),
                            ttftMs: warm.ttftMs,
                            usage: nil,
                            rawAssistantText: warm.text
                        ))
                        continuation.finish()
                        return
                    }
                    // Only fall back to ephemeral `codex exec` if zero actions were emitted yet.
                    let emittedWarmAction = box.lock.withLock { box.emittedAction }
                    if emittedWarmAction {
                        continuation.finish(throwing: ProviderClientError.httpError(
                            statusCode: 502,
                            message: "Warm codex app-server interrupted after emitting an action."
                        ))
                        return
                    }
                }

                guard let remainingSeconds = CLISubscriptionHelpers.remaining(of: timeoutSeconds, since: turnStart) else {
                    continuation.finish(throwing: CLISubscriptionHelpers.timeoutError(tool: "Codex", seconds: timeoutSeconds))
                    return
                }
                guard let tempDir = try? CLISubscriptionHelpers.isolatedTempDir(prefix: "zeus-codex") else {
                    continuation.finish(throwing: ProviderClientError.invalidEndpoint("Unable to create isolated temp directory."))
                    return
                }
                defer { try? FileManager.default.removeItem(at: tempDir) }

                let framePath: String?
                if let screen {
                    let frameURL = tempDir.appendingPathComponent("frame.jpg")
                    do {
                        try screen.data.write(to: frameURL, options: .atomic)
                        framePath = frameURL.path
                    } catch {
                        continuation.finish(throwing: error)
                        return
                    }
                } else {
                    framePath = nil
                }
                var secondPicturePath: String?
                if let second = request.zoomedCropImageData {
                    let file = tempDir.appendingPathComponent("second.jpg")
                    do {
                        try second.write(to: file, options: .atomic)
                    } catch {
                        continuation.finish(throwing: error)
                        return
                    }
                    secondPicturePath = file.path
                }

                let combinedPrompt = """
                \(systemPrompt)

                \(userText)
                """

                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: bin)
                proc.arguments = CLISubscriptionHelpers.codexArguments(framePath: framePath, secondPicturePath: secondPicturePath, model: resolvedModel)
                proc.currentDirectoryURL = tempDir
                proc.environment = CLISubscriptionHelpers.sanitizedEnvironment()

                let stdinPipe = Pipe()
                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                proc.standardInput = stdinPipe
                proc.standardOutput = stdoutPipe
                proc.standardError = stderrPipe

                let exitBox = ProcessExitBox()
                let stdoutBridge = StdoutLineBridge()
                guardController.attachStdoutBridge(stdoutBridge)
                stdoutBridge.attach(to: stdoutPipe)
                proc.terminationHandler = { p in
                    p.terminationHandler = nil
                    guardController.markExited()
                    exitBox.complete(status: p.terminationStatus)
                    DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.1) {
                        stdoutBridge.drainAndClose(from: stdoutPipe)
                    }
                }

                do {
                    let started = try guardController.attachAndStart(proc, stderrPipe: stderrPipe)
                    guard started else {
                        proc.terminationHandler = nil
                        stdoutBridge.close()
                        continuation.finish(throwing: CancellationError())
                        return
                    }
                } catch {
                    proc.terminationHandler = nil
                    stdoutBridge.close()
                    continuation.finish(throwing: error)
                    return
                }

                guardController.scheduleTimeout(after: remainingSeconds)
                defer {
                    guardController.cancelTimers()
                    stdoutBridge.close()
                    guardController.terminate(markTimedOut: false)
                }

                let stdinData = Data(combinedPrompt.utf8)
                let writeHandle = stdinPipe.fileHandleForWriting
                _ = fcntl(writeHandle.fileDescriptor, F_SETNOSIGPIPE, 1)
                DispatchQueue.global(qos: .userInitiated).async {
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
                    for try await line in stdoutBridge.stream {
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
                    if !Task.isCancelled && !guardController.didTimeOut {
                        guardController.terminate(markTimedOut: false)
                        _ = await exitBox.wait()
                        continuation.finish(throwing: error)
                        return
                    }
                }

                let terminationStatus = await exitBox.wait()
                guardController.cancelTimers()
                let errBody = guardController.drainRemainingStderr(stderrPipe)

                if guardController.didTimeOut {
                    continuation.finish(throwing: CLISubscriptionHelpers.timeoutError(tool: "Codex", seconds: timeoutSeconds))
                    return
                }
                if Task.isCancelled {
                    continuation.finish(throwing: CancellationError())
                    return
                }
                if let errorMessage {
                    continuation.finish(throwing: ProviderClientError.httpError(statusCode: 500, message: errorMessage))
                    return
                }
                if terminationStatus != 0 && streamedText.isEmpty && lastCompletedText.isEmpty {
                    let msg = errBody.isEmpty ? "Codex CLI exited with \(terminationStatus)." : errBody
                    continuation.finish(throwing: ProviderClientError.httpError(statusCode: Int(terminationStatus), message: msg))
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
                guardController.terminate(markTimedOut: false)
                task.cancel()
            }
        }
    }
}

/// Runs visual planning turns through the user's locally installed & signed-in Claude Code CLI
/// (`claude -p --output-format stream-json --restricted --strict-mcp-config --tools ""`)
/// without touching API keys or workspace files.
public final class ClaudeCodeCLIClient: VisionPlannerClient, @unchecked Sendable {
    final class WarmCommands: @unchecked Sendable {
        private let lock = NSLock()
        private var decoder = StreamCommandDecoder()
        private var receivedDelta = false
        private var emitted = false

        var hasEmitted: Bool { lock.withLock { emitted } }

        func ingest(_ delta: String) -> [DesktopAction] {
            lock.withLock {
                receivedDelta = true
                let actions = decoder.ingest(delta)
                if !actions.isEmpty { emitted = true }
                return actions
            }
        }

        func finish(fallback: String) -> [DesktopAction] {
            lock.withLock {
                // Some CLI versions return only a terminal result, without deltas.
                let actions = receivedDelta ? [] : decoder.ingest(fallback)
                return actions + decoder.finish()
            }
        }
    }

    public let model: String
    public let turnTimeoutSeconds: TimeInterval
    private let executablePathOverride: String?

    public init(
        model: String = "sonnet",
        turnTimeoutSeconds: TimeInterval = CLISubscriptionHelpers.defaultTurnTimeoutSeconds,
        executablePathOverride: String? = nil,
        useWarmSession: Bool = true
    ) {
        self.model = model
        self.turnTimeoutSeconds = turnTimeoutSeconds
        self.executablePathOverride = executablePathOverride
        self.useWarmSession = useWarmSession
    }

    public let useWarmSession: Bool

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

    private func resolveBinary() -> String? {
        if let override = executablePathOverride {
            return CLISubscriptionHelpers.isSafeExecutable(override) ? override : nil
        }
        return Self.locateBinary()
    }

    public static func isAuthenticatedReady() async -> Bool {
        guard let bin = locateBinary() else { return false }
        let probe = await CLISubscriptionHelpers.runQuickProbe(
            executable: bin,
            arguments: ["auth", "status"],
            timeoutSeconds: 4.0
        )
        guard probe.status == 0,
              let data = probe.output.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        return (json["loggedIn"] as? Bool) == true
    }

    public func ping() async throws -> PingResult {
        let start = ContinuousClock.now
        guard let bin = resolveBinary() else {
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
        let timeoutSeconds = turnTimeoutSeconds
        let binPath = resolveBinary()
        let preferWarm = useWarmSession
        return AsyncThrowingStream { continuation in
            let guardController = CLISubprocessGuard()
            let task = Task {
                guard let bin = binPath else {
                    continuation.finish(throwing: ProviderClientError.httpError(
                        statusCode: 404,
                        message: "Claude Code CLI (`claude`) not found in PATH or ~/.local/bin/claude."
                    ))
                    return
                }
                let turnStart = ContinuousClock.now
                let systemPrompt = CLISubscriptionHelpers.systemPrompt(for: request)
                let userPayload: [String: Any] = [
                    "type": "user",
                    "message": [
                        "role": "user",
                        "content": CLISubscriptionHelpers.claudeContent(for: request),
                    ],
                ]
                guard let jsonInputData = try? JSONSerialization.data(withJSONObject: userPayload) else {
                    continuation.finish(throwing: ProviderClientError.invalidEndpoint("Failed to encode Claude stream-json input."))
                    return
                }

                if preferWarm && executablePathOverride == nil {
                    let start = ContinuousClock.now
                    let key = WarmClaudeSessionPool.SessionKey(
                        binaryPath: bin,
                        model: resolvedModel,
                        systemPrompt: systemPrompt
                    )
                    let commands = WarmCommands()
                    if let warm = await WarmClaudeSessionPool.shared.runTurn(
                        key: key,
                        systemPrompt: systemPrompt,
                        inputJSONLine: jsonInputData,
                        timeoutSeconds: timeoutSeconds,
                        onDelta: { delta in
                            guard request.useStreamingCommands else { return }
                            for action in commands.ingest(delta) {
                                continuation.yield(.action(action))
                            }
                        }
                    ) {
                        if request.useStreamingCommands {
                            for action in commands.finish(fallback: warm.text) {
                                continuation.yield(.action(action))
                            }
                        }
                        continuation.yield(.completed(
                            modelUsed: resolvedModel,
                            latencyMs: Int(start.elapsedMilliseconds.rounded()),
                            ttftMs: warm.ttftMs,
                            usage: nil,
                            rawAssistantText: warm.text
                        ))
                        continuation.finish()
                        return
                    }
                    // Retrying a partially executed turn could repeat desktop input.
                    if commands.hasEmitted || Task.isCancelled {
                        continuation.finish(throwing: Task.isCancelled ? CancellationError() : ProviderClientError.httpError(
                            statusCode: 502, message: "Warm Claude session interrupted after streaming actions."
                        ))
                        return
                    }
                }

                guard let remainingSeconds = CLISubscriptionHelpers.remaining(of: timeoutSeconds, since: turnStart) else {
                    continuation.finish(throwing: CLISubscriptionHelpers.timeoutError(tool: "Claude", seconds: timeoutSeconds))
                    return
                }
                guard let tempDir = try? CLISubscriptionHelpers.isolatedTempDir(prefix: "zeus-claude") else {
                    continuation.finish(throwing: ProviderClientError.invalidEndpoint("Unable to create isolated temp directory."))
                    return
                }
                defer { try? FileManager.default.removeItem(at: tempDir) }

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

                let exitBox = ProcessExitBox()
                let stdoutBridge = StdoutLineBridge()
                guardController.attachStdoutBridge(stdoutBridge)
                stdoutBridge.attach(to: stdoutPipe)
                proc.terminationHandler = { p in
                    p.terminationHandler = nil
                    guardController.markExited()
                    exitBox.complete(status: p.terminationStatus)
                    DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.1) {
                        stdoutBridge.drainAndClose(from: stdoutPipe)
                    }
                }

                do {
                    let started = try guardController.attachAndStart(proc, stderrPipe: stderrPipe)
                    guard started else {
                        proc.terminationHandler = nil
                        stdoutBridge.close()
                        continuation.finish(throwing: CancellationError())
                        return
                    }
                } catch {
                    proc.terminationHandler = nil
                    stdoutBridge.close()
                    continuation.finish(throwing: error)
                    return
                }

                guardController.scheduleTimeout(after: remainingSeconds)
                defer {
                    guardController.cancelTimers()
                    stdoutBridge.close()
                    guardController.terminate(markTimedOut: false)
                }

                var wireLine = jsonInputData
                wireLine.append(Data("\n".utf8))
                let writeData = wireLine
                let writeHandle = stdinPipe.fileHandleForWriting
                _ = fcntl(writeHandle.fileDescriptor, F_SETNOSIGPIPE, 1)
                DispatchQueue.global(qos: .userInitiated).async {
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
                    for try await line in stdoutBridge.stream {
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
                        if parsed.isTerminalResult {
                            guardController.schedulePostResultGrace(after: 0.25)
                            break
                        }
                    }
                } catch {
                    if !Task.isCancelled && !guardController.didTimeOut {
                        guardController.terminate(markTimedOut: false)
                        _ = await exitBox.wait()
                        continuation.finish(throwing: error)
                        return
                    }
                }

                let terminationStatus = await exitBox.wait()
                guardController.cancelTimers()
                let errBody = guardController.drainRemainingStderr(stderrPipe)

                if guardController.didTimeOut {
                    continuation.finish(throwing: CLISubscriptionHelpers.timeoutError(tool: "Claude", seconds: timeoutSeconds))
                    return
                }
                if Task.isCancelled {
                    continuation.finish(throwing: CancellationError())
                    return
                }
                if let errorMessage {
                    continuation.finish(throwing: ProviderClientError.httpError(statusCode: 500, message: errorMessage))
                    return
                }
                if terminationStatus != 0 && streamedText.isEmpty && fallbackFullText.isEmpty {
                    let msg = errBody.isEmpty ? "Claude CLI exited with \(terminationStatus)." : errBody
                    continuation.finish(throwing: ProviderClientError.httpError(statusCode: Int(terminationStatus), message: msg))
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
                guardController.terminate(markTimedOut: false)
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
