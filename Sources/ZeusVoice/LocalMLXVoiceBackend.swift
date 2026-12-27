import Foundation
import os
import ZeusCore

public enum LocalMLXVoiceError: Error, LocalizedError, Sendable {
    case pythonRuntimeMissing
    case workerScriptMissing
    case synthesisFailed(String)

    public var errorDescription: String? {
        switch self {
        case .pythonRuntimeMissing:
            "Local MLX Python runtime not found (set ZEUS_VOICE_PYTHON or install into ~/.local/share/zeus-voice/.venv)."
        case .workerScriptMissing:
            "zeus_tts_worker.py not found in Zeus bundle or ~/.local/share/zeus-voice/."
        case let .synthesisFailed(msg):
            "Local MLX TTS failed: \(msg)"
        }
    }
}

private let mlxLog = Logger(subsystem: "com.danslab.zeus", category: "voice-mlx")

/// Splits a byte stream into lines. Guarded by `lock` because pipe callbacks are `@Sendable`.
private final class LineAssembler: @unchecked Sendable {
    private let lock = NSLock()
    private var buffered = Data()

    func append(_ data: Data) -> [String] {
        lock.withLock {
            buffered.append(data)
            var lines: [String] = []
            while let newline = buffered.firstIndex(of: 0x0A) {
                lines.append(String(decoding: buffered[buffered.startIndex..<newline], as: UTF8.self))
                buffered = Data(buffered[buffered.index(after: newline)...])
            }
            return lines
        }
    }
}

/// Owns one warm `zeus_tts_worker.py` process and speaks its JSONL protocol.
/// The worker is single threaded and holds one model at a time.
public actor LocalMLXVoiceBackend {
    private struct Synthesis {
        let modelID: String
        let continuation: AsyncThrowingStream<URL, Error>.Continuation
        var yielded: [URL] = []
    }

    private struct WarmupReply {
        let modelID: String
        let continuation: CheckedContinuation<Void, Error>
    }

    private let pythonOverride: String?
    private let workerOverride: String?
    private let activeProcessLock = NSLock()
    private nonisolated(unsafe) var activeProcess: Process?
    private var process: Process?
    private var input: FileHandle?
    private var syntheses: [String: Synthesis] = [:]
    private var warmupReplies: [String: WarmupReply] = [:]
    private var warmupsInFlight: [String: Task<Void, Error>] = [:]
    private var warmedModels: Set<String> = []
    private var lastRequestedModel: String?

    public init() {
        pythonOverride = nil
        workerOverride = nil
    }

    /// Test seam: run a specific interpreter and worker script.
    init(pythonPath: String, workerScriptPath: String) {
        pythonOverride = pythonPath
        workerOverride = workerScriptPath
    }

    public static func inspectStatus(fishCloudKeyPresent: Bool) -> NeuralVoiceStatus {
        let python = locatePythonExecutable()
        let worker = locateWorkerScript()
        return NeuralVoiceStatus(
            venvPythonPath: python,
            workerScriptPath: worker,
            kokoroCached: isModelCached("mlx-community/Kokoro-82M-bf16"),
            fishS2Cached: isModelCached("mlx-community/fish-audio-s2-pro-8bit"),
            chatterboxCached: isModelCached("mlx-community/chatterbox-8bit"),
            fishCloudKeyPresent: fishCloudKeyPresent
        )
    }

    public static func locatePythonExecutable(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let appSupportVoice = "\(home)/Library/Application Support/Zeus/voice"
        let voiceHome = environment["ZEUS_VOICE_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        var candidates: [String] = []
        if let explicit = environment["ZEUS_VOICE_PYTHON"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicit.isEmpty {
            candidates.append(explicit)
        }
        if let voiceHome, !voiceHome.isEmpty {
            candidates.append("\(voiceHome)/.venv/bin/python")
            candidates.append("\(voiceHome)/.venv/bin/python3")
        }
        candidates.append(contentsOf: [
            "\(home)/.local/share/zeus-voice/.venv/bin/python",
            "\(home)/.local/share/zeus-voice/.venv/bin/python3",
            "\(appSupportVoice)/.venv/bin/python",
            "\(appSupportVoice)/.venv/bin/python3",
        ])
        // Never auto-execute Python interpreters from arbitrary mounted /Volumes/* paths (CWE-426).
        // External-volume runtimes must be explicitly configured via ZEUS_VOICE_PYTHON or ZEUS_VOICE_HOME.
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    public static func locateWorkerScript(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let bundlePath = Bundle.main.resourceURL?.appendingPathComponent("zeus_tts_worker.py").path
        var candidates: [String] = [bundlePath].compactMap { $0 }
        if let voiceHome = environment["ZEUS_VOICE_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !voiceHome.isEmpty {
            candidates.append("\(voiceHome)/zeus_tts_worker.py")
        }
        candidates.append("\(home)/.local/share/zeus-voice/zeus_tts_worker.py")
        candidates.append("\(home)/Library/Application Support/Zeus/voice/zeus_tts_worker.py")
        // Never auto-execute worker scripts from arbitrary mounted /Volumes/* paths (CWE-426).
        #if DEBUG
        candidates.append(FileManager.default.currentDirectoryPath + "/scripts/zeus_tts_worker.py")
        #endif
        return candidates.first { FileManager.default.fileExists(atPath: $0) }
    }

    private static func hfSearchRoots(
        environment: [String: String],
        candidateRoots: [String]? = nil
    ) -> [String] {
        if let candidateRoots {
            return candidateRoots
        }
        if let hfHome = environment["HF_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !hfHome.isEmpty {
            return [hfHome]
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.cache/huggingface"]
    }

    public static func resolveLocalSnapshotPath(
        for modelID: String,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        candidateRoots: [String]? = nil
    ) -> String? {
        guard !modelID.isEmpty else { return nil }
        let fm = FileManager.default
        let folder = "models--" + modelID.replacingOccurrences(of: "/", with: "--")
        let roots = hfSearchRoots(environment: environment, candidateRoots: candidateRoots)

        for root in roots {
            let snapshotsURL = URL(fileURLWithPath: "\(root)/hub/\(folder)/snapshots", isDirectory: true)
            guard let entries = try? fm.contentsOfDirectory(
                at: snapshotsURL,
                includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }

            let validSnapshots: [(url: URL, mtime: Date)] = entries.compactMap { entry in
                let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
                guard values?.isDirectory == true else { return nil }
                let configURL = entry.appendingPathComponent("config.json", isDirectory: false)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: configURL.path, isDirectory: &isDir), !isDir.boolValue else {
                    return nil
                }
                return (entry, values?.contentModificationDate ?? .distantPast)
            }
            if let newest = validSnapshots.sorted(by: { $0.mtime > $1.mtime }).first {
                return newest.url.path
            }
        }
        return nil
    }

    public static func resolveHFHome(
        for modelID: String?,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        candidateRoots: [String]? = nil
    ) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if let explicit = environment["HF_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicit.isEmpty {
            return explicit
        }
        let roots = hfSearchRoots(environment: environment, candidateRoots: candidateRoots)
        if let modelID, !modelID.isEmpty {
            for root in roots where resolveLocalSnapshotPath(for: modelID, environment: [:], candidateRoots: [root]) != nil {
                return root
            }
        }
        return roots.first { FileManager.default.fileExists(atPath: $0) }
            ?? "\(home)/.cache/huggingface"
    }

    public static func isModelCached(
        _ modelID: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        resolveLocalSnapshotPath(for: modelID, environment: environment) != nil
    }

    public func isModelWarmed(_ modelID: String) -> Bool {
        warmedModels.contains(modelID)
    }

    /// Loads a model into the worker. Concurrent calls for the same model share one request.
    public func warmup(modelID: String) async throws {
        if warmedModels.contains(modelID) { return }
        if let inFlight = warmupsInFlight[modelID] {
            return try await inFlight.value
        }
        let task = Task { try await requestWarmup(modelID: modelID) }
        warmupsInFlight[modelID] = task
        defer { warmupsInFlight[modelID] = nil }
        try await task.value
    }

    /// Yields one WAV file URL per generated chunk, as soon as each is written.
    /// The consumer owns (and deletes) yielded files.
    public func synthesizeStream(
        modelID: String,
        text: String,
        voice: String,
        speed: Double,
        refAudioPath: String? = nil,
        refText: String? = nil,
        stream: Bool = true
    ) -> AsyncThrowingStream<URL, Error> {
        let (output, continuation) = AsyncThrowingStream<URL, Error>.makeStream()
        let id = UUID().uuidString
        var command: [String: Any] = [
            "cmd": "synthesize",
            "id": id,
            "model": modelID,
            "text": text,
            "voice": voice,
            "speed": speed,
            "stream": stream,
            "out_dir": FileManager.default.temporaryDirectory.path,
        ]
        if let snapshotPath = Self.resolveLocalSnapshotPath(for: modelID) {
            command["snapshot_path"] = snapshotPath
        }
        if let refAudioPath, !refAudioPath.isEmpty { command["ref_audio"] = refAudioPath }
        if let refText, !refText.isEmpty { command["ref_text"] = refText }

        do {
            try ensureRunning(preferredModelID: modelID)
            syntheses[id] = Synthesis(modelID: modelID, continuation: continuation)
            markRequested(modelID)
            try send(command)
        } catch {
            syntheses[id] = nil
            continuation.finish(throwing: error)
            return output
        }

        continuation.onTermination = { [weak self] reason in
            guard case .cancelled = reason else { return }
            Task { await self?.abandon(requestID: id) }
        }
        return output
    }

    public func shutdown() async {
        guard let running = process else { return }
        do {
            try send(["cmd": "quit"])
            try input?.close()
        } catch {
            mlxLog.notice("Worker already gone at shutdown: \(error.localizedDescription)")
        }
        // Detach first so calls arriving while we wait start a fresh worker.
        discardProcess(reason: CancellationError())

        await Self.waitForExit(running, timeout: .seconds(2))
        if running.isRunning {
            running.terminate()
            await Self.waitForExit(running, timeout: .seconds(1))
        }
        if running.isRunning, running.processIdentifier > 0 {
            kill(running.processIdentifier, SIGKILL)
        }
    }

    public nonisolated func shutdownSync() {
        let running = activeProcessLock.withLock { () -> Process? in
            let current = activeProcess
            activeProcess = nil
            return current
        }
        guard let running else { return }
        if running.isRunning { running.terminate() }
        let deadline = Date().addingTimeInterval(0.35)
        while running.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if running.isRunning, running.processIdentifier > 0 {
            kill(running.processIdentifier, SIGKILL)
        }
    }

    // MARK: - Process

    private func ensureRunning(preferredModelID: String? = nil) throws {
        if let process, process.isRunning, input != nil { return }
        discardProcess(reason: LocalMLXVoiceError.synthesisFailed("Voice worker exited."))

        guard let python = pythonOverride ?? Self.locatePythonExecutable() else {
            throw LocalMLXVoiceError.pythonRuntimeMissing
        }
        guard let script = workerOverride ?? Self.locateWorkerScript() else {
            throw LocalMLXVoiceError.workerScriptMissing
        }

        let child = Process()
        child.executableURL = URL(fileURLWithPath: python)
        child.arguments = ["-I", "-X", "utf8", "-u", script] // -I ignores PYTHONUTF8.
        child.environment = Self.workerEnvironment(preferredModelID: preferredModelID)
        let stdin = Pipe()
        let stdout = Pipe()
        child.standardInput = stdin
        child.standardOutput = stdout
        child.standardError = FileHandle.nullDevice
        // A dead worker must surface as a write error, not as SIGPIPE killing the app.
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        let (lines, lineContinuation) = AsyncStream<String>.makeStream()
        let assembler = LineAssembler()
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                lineContinuation.finish()
                return
            }
            for line in assembler.append(data) {
                lineContinuation.yield(line)
            }
        }

        do {
            // Known from the start, so that quitting ends it however early it comes.
            try ChildProcesses.shared.run(child)
        } catch {
            stdout.fileHandleForReading.readabilityHandler = nil
            throw LocalMLXVoiceError.synthesisFailed("Could not start worker: \(error.localizedDescription)")
        }

        process = child
        activeProcessLock.withLock { activeProcess = child }
        input = stdin.fileHandleForWriting
        let token = ObjectIdentifier(child)
        Task { [weak self] in
            for await line in lines {
                await self?.handle(line: line)
            }
            await self?.workerClosed(token)
        }
    }

    private static func workerEnvironment(preferredModelID: String? = nil) -> [String: String] {
        // Explicit allowlist so API keys (DeepSeek, Anthropic, OpenAI, Fish, etc.)
        // never leak from the host app environment into the Python MLX subprocess.
        let allowedKeys: Set<String> = [
            "PATH",
            "HOME",
            "USER",
            "TMPDIR",
            "LANG",
            "LC_ALL",
            "HF_HOME",
            "HF_HUB_OFFLINE",
            "TRANSFORMERS_OFFLINE",
            "ZEUS_VOICES_DIR",
            "ZEUS_VOICE_CACHE_DIR",
            "PYTHONUTF8",
            "SSL_CERT_FILE",
            "MLX_METAL_CACHE",
        ]
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let processEnv = ProcessInfo.processInfo.environment
        let defaultHFHome = resolveHFHome(for: preferredModelID, environment: processEnv)
        let defaultVoicesDir = [
            "\(home)/.local/share/zeus-voice/voices",
            "\(home)/Library/Application Support/Zeus/voices",
        ].first { FileManager.default.fileExists(atPath: $0) }
            ?? "\(home)/Library/Application Support/Zeus/voices"

        var env: [String: String] = [
            "HF_HOME": defaultHFHome,
            "HF_HUB_OFFLINE": "1",
            "TRANSFORMERS_OFFLINE": "1",
            "ZEUS_VOICES_DIR": defaultVoicesDir,
            "PYTHONUTF8": "1",
        ]
        for (key, value) in processEnv where allowedKeys.contains(key) {
            env[key] = value
        }
        return env
    }

    private static func waitForExit(_ process: Process, timeout: Duration) async {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while process.isRunning && clock.now < deadline {
            do {
                try await Task.sleep(for: .milliseconds(50))
            } catch {
                return
            }
        }
    }

    private func workerClosed(_ token: ObjectIdentifier) {
        guard let process, ObjectIdentifier(process) == token else { return }
        discardProcess(reason: LocalMLXVoiceError.synthesisFailed("Voice worker exited."))
    }

    /// Forgets the current process and fails everything that was waiting on it.
    private func discardProcess(reason: Error) {
        process = nil
        activeProcessLock.withLock { activeProcess = nil }
        input = nil
        warmedModels = []
        lastRequestedModel = nil

        let abandonedSyntheses = syntheses.values
        let abandonedWarmups = warmupReplies.values
        syntheses = [:]
        warmupReplies = [:]
        for synthesis in abandonedSyntheses {
            synthesis.continuation.finish(throwing: reason)
        }
        for reply in abandonedWarmups {
            reply.continuation.resume(throwing: reason)
        }
    }

    // MARK: - Protocol

    private func requestWarmup(modelID: String) async throws {
        try ensureRunning(preferredModelID: modelID)
        let id = UUID().uuidString
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            warmupReplies[id] = WarmupReply(modelID: modelID, continuation: continuation)
            markRequested(modelID)
            do {
                var command: [String: Any] = ["cmd": "warmup", "id": id, "model": modelID]
                if let snapshotPath = Self.resolveLocalSnapshotPath(for: modelID) {
                    command["snapshot_path"] = snapshotPath
                }
                try send(command)
            } catch {
                warmupReplies[id] = nil
                continuation.resume(throwing: error)
            }
        }
    }

    /// Anything sent after this runs with `modelID` loaded, so other models are no longer warm.
    private func markRequested(_ modelID: String) {
        lastRequestedModel = modelID
        warmedModels.formIntersection([modelID])
    }

    private func markWarmed(_ modelID: String) {
        guard modelID == lastRequestedModel else { return }
        warmedModels.insert(modelID)
    }

    private func send(_ command: [String: Any]) throws {
        guard let input else {
            throw LocalMLXVoiceError.synthesisFailed("Voice worker is not running.")
        }
        var data = try JSONSerialization.data(withJSONObject: command)
        data.append(0x0A)
        try input.write(contentsOf: data)
    }

    private func handle(line: String) {
        guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let event = json["event"] as? String else {
            mlxLog.notice("Ignoring non-protocol worker output.")
            return
        }
        guard let id = json["id"] as? String else { return }

        switch event {
        case "warmed":
            guard let reply = warmupReplies.removeValue(forKey: id) else { return }
            markWarmed(reply.modelID)
            reply.continuation.resume()
        case "chunk":
            guard let path = json["wav"] as? String else { return }
            deliver(chunk: URL(fileURLWithPath: path), requestID: id)
        case "done":
            complete(requestID: id, chunkCount: (json["chunks"] as? Int) ?? 0)
        case "error":
            fail(requestID: id, message: (json["error"] as? String) ?? "Unknown worker error")
        default:
            break
        }
    }

    private func deliver(chunk url: URL, requestID: String) {
        guard var synthesis = syntheses[requestID] else {
            Self.discardChunk(url)
            return
        }
        synthesis.yielded.append(url)
        syntheses[requestID] = synthesis
        synthesis.continuation.yield(url)
    }

    private func complete(requestID: String, chunkCount: Int) {
        guard let synthesis = syntheses.removeValue(forKey: requestID) else { return }
        guard chunkCount > 0 else {
            synthesis.continuation.finish(throwing: LocalMLXVoiceError.synthesisFailed("Worker produced no audio."))
            return
        }
        markWarmed(synthesis.modelID)
        synthesis.continuation.finish()
    }

    private func fail(requestID: String, message: String) {
        let error = LocalMLXVoiceError.synthesisFailed(message)
        warmupReplies.removeValue(forKey: requestID)?.continuation.resume(throwing: error)
        syntheses.removeValue(forKey: requestID)?.continuation.finish(throwing: error)
    }

    /// The consumer cancelled. The worker cannot abort mid-generation, so later chunks are discarded.
    private func abandon(requestID: String) {
        guard let synthesis = syntheses.removeValue(forKey: requestID) else { return }
        synthesis.yielded.forEach(Self.discardChunk)
    }

    private static func discardChunk(_ url: URL) {
        guard url.lastPathComponent.hasPrefix("zeus-tts-"),
              FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            mlxLog.error("Could not delete speech chunk: \(error.localizedDescription)")
        }
    }
}
