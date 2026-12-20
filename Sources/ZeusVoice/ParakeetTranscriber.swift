import AVFoundation
import Darwin
import Foundation

public struct ParakeetStatus: Sendable, Equatable {
    public let pythonPath: String?
    public let workerScriptPath: String?
    public let modelSnapshotPath: String?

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

    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutBuffer = Data()
    private var isReady = false
    private var nextID: UInt32 = 0
    private var pending: [UInt32: CheckedContinuation<String?, Never>] = [:]
    private var launchAttempts = 0

    public init() {}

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
        workerCandidates.append(contentsOf: [
            "\(home)/.local/share/zeus-voice/zeus_parakeet_worker.py",
            "\(home)/Zeus/scripts/zeus_parakeet_worker.py",
        ])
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
        var snapshot: String?
        for dir in snapshotsDirs {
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
    public func prewakeGPU() {
        ensureLaunched()
        guard isReady, let stdinHandle else { return }
        nextID &+= 1
        let frame = Self.packFrame(id: nextID, samples: [Float](repeating: 0, count: Int(Self.sampleRate)))
        try? stdinHandle.write(contentsOf: frame)
    }

    public func transcribe(audioFileURL: URL) async -> String? {
        ensureLaunched()
        guard isReady,
              let samples = Self.loadMono16kFloat32(from: audioFileURL),
              !samples.isEmpty else {
            return nil
        }
        let maxCount = Int(Self.sampleRate * Self.maxSeconds)
        let clipped = samples.count > maxCount ? Array(samples.prefix(maxCount)) : samples
        return await send(samples: clipped)
    }

    public func shutdown() {
        let proc = process
        process = nil
        stdinHandle?.closeFile()
        stdinHandle = nil
        isReady = false
        proc?.terminate()
        let waiting = pending
        pending.removeAll()
        for (_, cont) in waiting {
            cont.resume(returning: nil)
        }
    }

    public static func shutdownSync() {
        let task = Task {
            await ParakeetTranscriber.shared.shutdown()
        }
        _ = task
    }

    private func ensureLaunched() {
        guard process == nil, launchAttempts < 3 else { return }
        let status = Self.inspectStatus()
        guard let python = status.pythonPath,
              let worker = status.workerScriptPath,
              let snapshot = status.modelSnapshotPath else {
            return
        }
        launchAttempts += 1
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
            Task {
                await self?.handleStdoutChunk(chunk)
            }
        }
        proc.terminationHandler = { [weak self] _ in
            Task {
                await self?.handleProcessExit()
            }
        }

        do {
            try proc.run()
            process = proc
            stdinHandle = stdinPipe.fileHandleForWriting
        } catch {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            process = nil
            stdinHandle = nil
        }
    }

    private func send(samples: [Float]) async -> String? {
        guard let stdinHandle else { return nil }
        nextID &+= 1
        let reqID = nextID
        let frame = Self.packFrame(id: reqID, samples: samples)
        return await withCheckedContinuation { continuation in
            pending[reqID] = continuation
            do {
                try stdinHandle.write(contentsOf: frame)
            } catch {
                pending.removeValue(forKey: reqID)
                continuation.resume(returning: nil)
            }
        }
    }

    private func handleStdoutChunk(_ chunk: Data) {
        if chunk.isEmpty {
            handleProcessExit()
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
            case let .result(id, text):
                if let cont = pending.removeValue(forKey: id) {
                    cont.resume(returning: text)
                }
            case .ignored:
                break
            }
        }
    }

    private func handleProcessExit() {
        process = nil
        stdinHandle = nil
        isReady = false
        stdoutBuffer.removeAll()
        let waiting = pending
        pending.removeAll()
        for (_, cont) in waiting {
            cont.resume(returning: nil)
        }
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
