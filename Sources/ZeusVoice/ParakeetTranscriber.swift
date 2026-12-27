import AVFoundation
import Darwin
import Foundation
import ZeusCore

public struct ParakeetStatus: Sendable, Equatable {
    public let pythonPath: String?
    public let workerScriptPath: String?
    public let modelSnapshotPath: String?

    public init(pythonPath: String?, workerScriptPath: String?, modelSnapshotPath: String?) {
        self.pythonPath = pythonPath
        self.workerScriptPath = workerScriptPath
        self.modelSnapshotPath = modelSnapshotPath
    }

    public var isInstalled: Bool {
        pythonPath != nil && workerScriptPath != nil && modelSnapshotPath != nil
    }
}

/// Manages a persistent warm NVIDIA Parakeet-TDT-0.6B-v2 (8-bit MLX) Python worker.
/// Supports binary-framed 16 kHz Float32 PCM streaming and silent GPU pre-wake on speech onset.
public actor ParakeetTranscriber {
    public static let shared = ParakeetTranscriber()
    public static let sampleRate: Double = 16_000
    public static let maxSeconds: Double = 45.0

    private static let modelDirName = "models--mlx-community--parakeet-tdt-0.6b-v2"

    public static let defaultReadyWaitSeconds: Double = 2.5
    public static let defaultRequestTimeoutSeconds: Double = 8.0
    private static let defaultLaunchAttemptsLimit = 3
    /// Consecutive hung requests tolerated before recovery launches stop (prevents an 8 s stall per utterance).
    private static let maxRecoverableTimeouts = 1

    private let statusProvider: @Sendable () -> ParakeetStatus
    private let launchAttemptsLimit: Int
    private let writeQueue = DispatchQueue(label: "zeus.parakeet.stdin-writer")
    private let activeProcessLock = NSLock()
    private nonisolated(unsafe) var activeProcess: Process?
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutHandle: FileHandle?
    private var stdoutBuffer = Data()
    private var isReady = false
    private var nextID: UInt32 = 0
    private var generation = 0
    private var pending: [UInt32: CheckedContinuation<String?, Never>] = [:]
    private var pendingTimeouts: [UInt32: Task<Void, Never>] = [:]
    private var readyWaiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    private var readyWaiterTimeouts: [UUID: Task<Void, Never>] = [:]
    private var pendingGPUWake = false
    private var launchAttempts = 0
    private var consecutiveTimeouts = 0

    public init() {
        self.statusProvider = { ParakeetTranscriber.inspectStatus() }
        self.launchAttemptsLimit = Self.defaultLaunchAttemptsLimit
    }

    /// Injectable status/launcher for deterministic tests (mock worker, no MLX model needed).
    init(statusProvider: @escaping @Sendable () -> ParakeetStatus, launchAttemptsLimit: Int = 3) {
        self.statusProvider = statusProvider
        self.launchAttemptsLimit = max(1, launchAttemptsLimit)
    }

    var isWorkerReady: Bool { isReady }
    var hasWorkerProcess: Bool { process != nil }

    public static func inspectStatus(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> ParakeetStatus {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let fm = FileManager.default
        let voiceHome = environment["ZEUS_VOICE_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines)

        var pythonCandidates: [String] = []
        if let explicit = environment["ZEUS_PARAKEET_PYTHON"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicit.isEmpty {
            pythonCandidates.append(explicit)
        }
        if let voiceHome, !voiceHome.isEmpty {
            pythonCandidates.append("\(voiceHome)/.venv-parakeet/bin/python")
            pythonCandidates.append("\(voiceHome)/.venv/bin/python")
        }
        pythonCandidates.append(contentsOf: [
            "\(home)/.local/share/zeus-voice/.venv-parakeet/bin/python",
            "\(home)/.local/share/zeus-voice/.venv/bin/python",
        ])
        let python = pythonCandidates.first { fm.isExecutableFile(atPath: $0) }

        var workerCandidates: [String] = []
        if let bundled = Bundle.main.path(forResource: "zeus_parakeet_worker", ofType: "py") {
            workerCandidates.append(bundled)
        }
        if let voiceHome, !voiceHome.isEmpty {
            workerCandidates.append("\(voiceHome)/zeus_parakeet_worker.py")
        }
        workerCandidates.append("\(home)/.local/share/zeus-voice/zeus_parakeet_worker.py")
        #if DEBUG
        // Development builds only: repo checkout `scripts/` relative to this source file.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        workerCandidates.append(repoRoot.appendingPathComponent("scripts/zeus_parakeet_worker.py").path)
        #endif
        let worker = workerCandidates.first { fm.fileExists(atPath: $0) }

        var snapshotsDirs: [String] = []
        if let hfHubCache = environment["HF_HUB_CACHE"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !hfHubCache.isEmpty {
            snapshotsDirs.append("\(hfHubCache)/\(modelDirName)/snapshots")
        }
        if let hfHome = environment["HF_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !hfHome.isEmpty {
            snapshotsDirs.append("\(hfHome)/hub/\(modelDirName)/snapshots")
        }
        snapshotsDirs.append("\(home)/.cache/huggingface/hub/\(modelDirName)/snapshots")
        // The one the setup script fetched, which can be a chosen revision.
        let chosen = [voiceHome ?? "", "\(home)/.local/share/zeus-voice"].filter { !$0.isEmpty }
            .compactMap { try? String(contentsOfFile: "\($0)/parakeet-snapshot", encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty && fm.fileExists(atPath: $0) }
        var snapshot = chosen
        for dir in snapshotsDirs where snapshot == nil {
            if let entries = try? fm.contentsOfDirectory(atPath: dir),
               let first = entries.sorted().first(where: { !$0.hasPrefix(".") }) {
                snapshot = "\(dir)/\(first)"
                break
            }
        }
        return ParakeetStatus(pythonPath: python, workerScriptPath: worker, modelSnapshotPath: snapshot)
    }

    public static func isInstalled() -> Bool {
        inspectStatus().isInstalled
    }

    /// Packs a binary worker frame: uint32 LE request ID, uint32 LE sample count, float32 LE PCM samples.
    public static func packFrame(id: UInt32, samples: [Float]) -> Data {
        var data = Data(capacity: 8 + samples.count * 4)
        var leID = id.littleEndian
        var leCount = UInt32(samples.count).littleEndian
        withUnsafeBytes(of: &leID) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: &leCount) { data.append(contentsOf: $0) }
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }

    public enum ParsedLine: Equatable, Sendable {
        case ready
        case result(id: UInt32, text: String?)
        case ignored
    }

    public static func parseResponseLine(_ rawLine: String) -> ParsedLine {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.first == "{",
              let data = trimmed.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .ignored
        }
        if obj["ready"] != nil {
            return .ready
        }
        if let idInt = obj["id"] as? Int, idInt >= 0, idInt <= Int(UInt32.max) {
            return .result(id: UInt32(idInt), text: obj["text"] as? String)
        }
        return .ignored
    }

    /// Feeds 1 second of silence to wake Apple Silicon GPU clocks while the user is still speaking.
    /// If the worker is still loading, the wake frame is deferred until `{"ready": true}` arrives.
    public func prewakeGPU() {
        ensureLaunched()
        guard process != nil else { return }
        guard isReady else {
            pendingGPUWake = true
            return
        }
        sendWakeFrame()
    }

    /// Spawns the worker (if needed) and waits for `{"ready": true}` within a bounded timeout.
    public func warmUp(timeoutSeconds: Double = 15.0) async -> Bool {
        ensureLaunched()
        return await waitUntilReady(timeoutSeconds: timeoutSeconds)
    }

    /// Suspends until the worker reports ready (true) or exits / shuts down / times out (false).
    public func waitUntilReady(timeoutSeconds: Double = 12.0) async -> Bool {
        if isReady { return true }
        guard process != nil else { return false }
        let waiterID = UUID()
        let timeout = max(0, timeoutSeconds)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                readyWaiters[waiterID] = continuation
                readyWaiterTimeouts[waiterID] = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(timeout))
                    guard !Task.isCancelled else { return }
                    await self?.resolveReadyWaiter(waiterID, value: false)
                }
            }
        } onCancel: {
            Task { await self.resolveReadyWaiter(waiterID, value: false) }
        }
    }

    public func transcribe(
        audioFileURL: URL,
        readyWaitSeconds: Double = ParakeetTranscriber.defaultReadyWaitSeconds,
        requestTimeoutSeconds: Double = ParakeetTranscriber.defaultRequestTimeoutSeconds
    ) async -> String? {
        ensureLaunched()
        guard process != nil else { return nil }
        if !isReady {
            guard await waitUntilReady(timeoutSeconds: readyWaitSeconds) else { return nil }
        }
        guard let samples = Self.loadMono16kFloat32(from: audioFileURL), !samples.isEmpty else {
            return nil
        }
        return await transcribe(
            samples: samples,
            readyWaitSeconds: readyWaitSeconds,
            requestTimeoutSeconds: requestTimeoutSeconds
        )
    }

    /// Sends 16 kHz mono Float32 samples to the warm worker; `nil` means the caller should fall back to Whisper.
    func transcribe(
        samples: [Float],
        readyWaitSeconds: Double,
        requestTimeoutSeconds: Double
    ) async -> String? {
        ensureLaunched()
        guard process != nil, !samples.isEmpty else { return nil }
        if !isReady {
            guard await waitUntilReady(timeoutSeconds: readyWaitSeconds) else { return nil }
        }
        let maxCount = Int(Self.sampleRate * Self.maxSeconds)
        let clipped = samples.count > maxCount ? Array(samples.prefix(maxCount)) : samples
        return await send(samples: clipped, timeoutSeconds: requestTimeoutSeconds)
    }

    public func shutdown() {
        generation += 1
        let proc = process
        process = nil
        activeProcessLock.withLock { activeProcess = nil }
        stdoutHandle?.readabilityHandler = nil
        stdoutHandle = nil
        proc?.terminate()
        stdinHandle?.closeFile()
        stdinHandle = nil
        isReady = false
        pendingGPUWake = false
        stdoutBuffer.removeAll()
        failAllPending()
        resolveAllReadyWaiters(false)
    }

    public nonisolated func shutdownSync() {
        let proc = activeProcessLock.withLock { () -> Process? in
            let current = activeProcess
            activeProcess = nil
            return current
        }
        if let proc {
            if proc.isRunning { proc.terminate() }
            let deadline = Date().addingTimeInterval(0.35)
            while proc.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.02)
            }
            if proc.isRunning, proc.processIdentifier > 0 {
                kill(proc.processIdentifier, SIGKILL)
            }
        }
    }

    public static func shutdownSync() {
        shared.shutdownSync()
    }

    private func ensureLaunched() {
        guard process == nil, launchAttempts < launchAttemptsLimit else { return }
        let status = statusProvider()
        guard let python = status.pythonPath,
              let worker = status.workerScriptPath,
              let snapshot = status.modelSnapshotPath else {
            return
        }
        launchAttempts += 1
        generation += 1
        let launchGeneration = generation
        let proc = Process()
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: python)
        proc.arguments = ["-I", worker, snapshot]
        proc.environment = [
            "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
            "PATH": "/opt/homebrew/bin:/usr/bin:/bin",
            "HF_HUB_OFFLINE": "1",
        ]
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = FileHandle.nullDevice
        _ = fcntl(stdinPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
            }
            Task {
                await self?.handleStdoutChunk(chunk, generation: launchGeneration)
            }
        }
        proc.terminationHandler = { [weak self] _ in
            Task {
                await self?.handleProcessExit(generation: launchGeneration)
            }
        }

        do {
            // Known from the start, so that quitting ends it however early it comes.
            try ChildProcesses.shared.run(proc)
            process = proc
            activeProcessLock.withLock { activeProcess = proc }
            stdinHandle = stdinPipe.fileHandleForWriting
            stdoutHandle = stdoutPipe.fileHandleForReading
        } catch {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            process = nil
            activeProcessLock.withLock { activeProcess = nil }
            stdinHandle = nil
            stdoutHandle = nil
        }
    }

    private func send(samples: [Float], timeoutSeconds: Double) async -> String? {
        guard let stdinHandle else { return nil }
        nextID &+= 1
        let reqID = nextID
        let frame = Self.packFrame(id: reqID, samples: samples)
        let timeout = max(0, timeoutSeconds)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pending[reqID] = continuation
                pendingTimeouts[reqID] = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(timeout))
                    guard !Task.isCancelled else { return }
                    await self?.requestTimedOut(reqID)
                }
                writeFrame(frame, to: stdinHandle, failureRequestID: reqID)
            }
        } onCancel: {
            Task { await self.completePending(reqID, text: nil) }
        }
    }

    /// Writes off-actor so a wedged worker with a full stdin pipe can never block the timeout path.
    private func writeFrame(_ frame: Data, to handle: FileHandle, failureRequestID: UInt32?) {
        writeQueue.async { [weak self] in
            do {
                try handle.write(contentsOf: frame)
            } catch {
                guard let failureRequestID else { return }
                Task { await self?.completePending(failureRequestID, text: nil) }
            }
        }
    }

    private func sendWakeFrame() {
        guard let stdinHandle else { return }
        nextID &+= 1
        let frame = Self.packFrame(id: nextID, samples: [Float](repeating: 0, count: Int(Self.sampleRate)))
        writeFrame(frame, to: stdinHandle, failureRequestID: nil)
    }

    /// Resumes a pending request exactly once (no-op when it was already completed).
    private func completePending(_ id: UInt32, text: String?) {
        pendingTimeouts.removeValue(forKey: id)?.cancel()
        guard let continuation = pending.removeValue(forKey: id) else { return }
        continuation.resume(returning: text)
    }

    private func failAllPending() {
        for id in Array(pending.keys) {
            completePending(id, text: nil)
        }
        for (_, task) in pendingTimeouts { task.cancel() }
        pendingTimeouts.removeAll()
    }

    private func requestTimedOut(_ id: UInt32) {
        guard pending[id] != nil else { return }
        completePending(id, text: nil)
        consecutiveTimeouts += 1
        // Tear down the wedged worker; allow one recovery launch even if attempts were exhausted.
        shutdown()
        if consecutiveTimeouts <= Self.maxRecoverableTimeouts {
            launchAttempts = min(launchAttempts, launchAttemptsLimit - 1)
        } else {
            launchAttempts = launchAttemptsLimit
        }
    }

    private func resolveReadyWaiter(_ id: UUID, value: Bool) {
        readyWaiterTimeouts.removeValue(forKey: id)?.cancel()
        readyWaiters.removeValue(forKey: id)?.resume(returning: value)
    }

    private func resolveAllReadyWaiters(_ value: Bool) {
        for id in Array(readyWaiters.keys) {
            resolveReadyWaiter(id, value: value)
        }
    }

    private func handleStdoutChunk(_ chunk: Data, generation chunkGeneration: Int) {
        guard chunkGeneration == generation else { return }
        if chunk.isEmpty {
            handleProcessExit(generation: chunkGeneration)
            return
        }
        stdoutBuffer.append(chunk)
        while let newlineIndex = stdoutBuffer.firstIndex(of: 0x0A) {
            let lineData = stdoutBuffer[..<newlineIndex]
            stdoutBuffer.removeSubrange(...newlineIndex)
            let line = String(decoding: lineData, as: UTF8.self)
            switch Self.parseResponseLine(line) {
            case .ready:
                isReady = true
                resolveAllReadyWaiters(true)
                if pendingGPUWake {
                    pendingGPUWake = false
                    sendWakeFrame()
                }
            case let .result(id, text):
                if pending[id] != nil {
                    consecutiveTimeouts = 0
                    launchAttempts = 0
                }
                completePending(id, text: text)
            case .ignored:
                break
            }
        }
    }

    private func handleProcessExit(generation exitGeneration: Int) {
        guard exitGeneration == generation else { return }
        process = nil
        activeProcessLock.withLock { activeProcess = nil }
        stdinHandle = nil
        stdoutHandle?.readabilityHandler = nil
        stdoutHandle = nil
        isReady = false
        pendingGPUWake = false
        stdoutBuffer.removeAll()
        failAllPending()
        resolveAllReadyWaiters(false)
    }

    private static func loadMono16kFloat32(from url: URL) -> [Float]? {
        guard let audioFile = try? AVAudioFile(forReading: url),
              let targetFormat = AVAudioFormat(
                  commonFormat: .pcmFormatFloat32,
                  sampleRate: sampleRate,
                  channels: 1,
                  interleaved: false
              ),
              let converter = AVAudioConverter(from: audioFile.processingFormat, to: targetFormat) else {
            return nil
        }
        if let fixedMap = PCMResampler.sanitizedChannelMap(
            existing: converter.channelMap,
            inputChannels: Int(audioFile.processingFormat.channelCount),
            outputChannels: 1
        ) {
            converter.channelMap = fixedMap
        }
        let ratio = sampleRate / max(1.0, audioFile.processingFormat.sampleRate)
        let outFrames = AVAudioFrameCount(max(1, Int(ceil(Double(audioFile.length) * ratio))))
        guard let inputBuffer = AVAudioPCMBuffer(
            pcmFormat: audioFile.processingFormat,
            frameCapacity: AVAudioFrameCount(max(1, audioFile.length))
        ),
              let outputBuffer = AVAudioPCMBuffer(
                  pcmFormat: targetFormat,
                  frameCapacity: outFrames + 128
              ) else {
            return nil
        }
        do {
            try audioFile.read(into: inputBuffer)
            var consumed = false
            var convError: NSError?
            let status = converter.convert(to: outputBuffer, error: &convError) { _, outStatus in
                if consumed {
                    outStatus.pointee = .endOfStream
                    return nil
                }
                consumed = true
                outStatus.pointee = .haveData
                return inputBuffer
            }
            guard status != .error,
                  convError == nil,
                  let channel = outputBuffer.floatChannelData?[0] else {
                return nil
            }
            return Array(UnsafeBufferPointer(start: channel, count: Int(outputBuffer.frameLength)))
        } catch {
            return nil
        }
    }
}
