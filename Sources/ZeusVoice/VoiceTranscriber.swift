import Darwin
import Foundation
import os
import Speech
import ZeusCore

public enum VoiceTranscriptionError: Error, LocalizedError, Sendable {
    case noRecognizerAvailable
    case transcriptionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noRecognizerAvailable:
            "Neither local whisper-cli + model nor Apple Speech Recognizer is available."
        case let .transcriptionFailed(msg):
            "Voice transcription failed: \(msg)"
        }
    }
}

public enum VoiceTranscriber {
    public static let defaultVocabularyPrompt =
        "Zeus, Skydive, T3 Code, DeepSeek, Freeform, draw, circle, smile, kid, sketch, line, arrow, Claude, OpenAI, Kimi, Safari, Chrome, Terminal, Finder, TextEdit, macOS, GitHub, ETHUSDT, Fish Audio, Kokoro"

    public static func normalizeRecognizedTranscript(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        let replacements: [(pattern: String, replacement: String)] = [
            (#"\b(?:3\s*t|t\s*3)\s+code\b"#, "T3 Code"),
            (#"\bfree\s+form\b"#, "Freeform"),
            (#"\bdeep\s+seek\b"#, "DeepSeek"),
            (#"\bsky\s+dive\b"#, "Skydive"),
        ]
        for (pattern, replacement) in replacements {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(text.startIndex..<text.endIndex, in: text)
                text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: replacement)
            }
        }
        return text
    }

    static func cleanWhisperOutput(_ text: String) -> String {
        text.replacingOccurrences(of: "[BLANK_AUDIO]", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func inspectStatus() -> WhisperStatus {
        let cliPath = locateWhisperCLI()
        let models = locateWhisperModels()
        let appleSpeech = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))?.isAvailable ?? false
        return WhisperStatus(
            cliPath: cliPath,
            modelPaths: models,
            appleSpeechAvailable: appleSpeech,
            parakeetAvailable: ParakeetTranscriber.isInstalled()
        )
    }

    /// Which STT engine produced a transcript.
    public enum TranscriptionEngine: String, Sendable, Equatable {
        case parakeet
        case whisperServer = "whisper-server"
        case whisperCLI = "whisper-cli"
        case appleSpeech = "apple-speech"
    }

    public struct TranscriptionOutcome: Sendable, Equatable {
        public let text: String
        public let engine: TranscriptionEngine
    }

    public static func transcribe(audioFileURL: URL, preferParakeet: Bool = false) async throws -> String {
        try await transcribeWithOutcome(audioFileURL: audioFileURL, preferParakeet: preferParakeet).text
    }

    /// Same chain as `transcribe`, but reports which engine answered.
    /// Parakeet returning `nil` (not ready, hung past its request timeout, or empty) falls through to Whisper.
    public static func transcribeWithOutcome(
        audioFileURL: URL,
        preferParakeet: Bool = false
    ) async throws -> TranscriptionOutcome {
        try await selectTranscript(
            preferParakeet: preferParakeet,
            parakeet: { await ParakeetTranscriber.shared.transcribe(audioFileURL: audioFileURL) },
            whisperServer: { await WhisperServerPool.shared.transcribe(audioFileURL: audioFileURL) },
            whisperCLI: {
                guard let cliPath = locateWhisperCLI(), let modelPath = locateWhisperModels().first else {
                    return nil
                }
                return try? await runWhisperCLI(
                    executablePath: cliPath, modelPath: modelPath, audioPath: audioFileURL.path
                )
            },
            appleSpeech: { try await transcribeWithAppleSpeech(audioFileURL: audioFileURL) }
        )
    }

    static func selectTranscript(
        preferParakeet: Bool,
        parakeet: @escaping () async -> String?,
        whisperServer: @escaping () async -> String?,
        whisperCLI: @escaping () async -> String?,
        appleSpeech: () async throws -> String
    ) async throws -> TranscriptionOutcome {
        let fallbacks: [(TranscriptionEngine, () async -> String?)] = [
            (.whisperServer, whisperServer), (.whisperCLI, whisperCLI),
        ]
        let engines = preferParakeet ? [(.parakeet, parakeet)] + fallbacks : fallbacks
        for (engine, transcribe) in engines {
            if let text = await transcribe() {
                let cleaned = normalizeRecognizedTranscript(text)
                if !cleaned.isEmpty {
                    return TranscriptionOutcome(text: cleaned, engine: engine)
                }
            }
        }
        let appleText = try await appleSpeech()
        return TranscriptionOutcome(text: normalizeRecognizedTranscript(appleText), engine: .appleSpeech)
    }

    public static func warmupServer() async {
        await WhisperServerPool.shared.primeIfNeeded()
    }

    public static func makeSilentWarmupWAV(durationMs: Int = 250, sampleRate: Int = 16_000) -> Data {
        let clampedRate = max(8_000, sampleRate)
        let clampedMs = max(50, durationMs)
        let sampleCount = max(1, (clampedRate * clampedMs) / 1000)
        let dataByteCount = sampleCount * 2
        let riffChunkSize = UInt32(36 + dataByteCount)
        let byteRate = UInt32(clampedRate * 2)

        var header = Data(capacity: 44 + dataByteCount)
        func appendLE<T: FixedWidthInteger>(_ val: T) {
            var le = val.littleEndian
            withUnsafeBytes(of: &le) { header.append(contentsOf: $0) }
        }
        header.append(Data("RIFF".utf8))
        appendLE(riffChunkSize)
        header.append(Data("WAVEfmt ".utf8))
        appendLE(UInt32(16))
        appendLE(UInt16(1))
        appendLE(UInt16(1))
        appendLE(UInt32(clampedRate))
        appendLE(byteRate)
        appendLE(UInt16(2))
        appendLE(UInt16(16))
        header.append(Data("data".utf8))
        appendLE(UInt32(dataByteCount))
        header.append(Data(count: dataByteCount))
        return header
    }

    public static func shutdownServer() async {
        await WhisperServerPool.shared.shutdown()
    }

    public static func shutdownServerSync() {
        WhisperServerPool.shutdownImmediate()
    }

    public static func locateWhisperServer() -> String? {
        let candidates = [
            "/opt/homebrew/bin/whisper-server",
            "/usr/local/bin/whisper-server",
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    public static func locateWhisperCLI() -> String? {
        let candidates = [
            "/opt/homebrew/bin/whisper-cli",
            "/usr/local/bin/whisper-cli",
            "/opt/homebrew/bin/whisper-cpp",
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    public static func locateWhisperModels(environment: [String: String] = ProcessInfo.processInfo.environment) -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var directories: [String] = []
        if let customDir = environment["ZEUS_WHISPER_MODELS_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !customDir.isEmpty {
            directories.append(customDir)
        }
        directories.append(contentsOf: [
            "\(home)/.local/share/whisper-models",
            "\(home)/.cache/whisper",
            "/opt/homebrew/share/whisper-cpp",
        ])
        var found: [String] = []
        let preferredNames = [
            "ggml-large-v3-turbo-q5_0.bin",
            "ggml-large-v3-turbo.bin",
            "ggml-base.en.bin",
            "ggml-base.bin",
            "ggml-small.bin",
        ]

        for name in preferredNames {
            for dir in directories {
                let path = "\(dir)/\(name)"
                if FileManager.default.fileExists(atPath: path) && !found.contains(path) {
                    found.append(path)
                }
            }
        }
        for dir in directories {
            if let entries = try? FileManager.default.contentsOfDirectory(atPath: dir) {
                for entry in entries.sorted() where entry.hasSuffix(".bin") {
                    let path = "\(dir)/\(entry)"
                    if !found.contains(path) {
                        found.append(path)
                    }
                }
            }
        }
        return found
    }

    static func whisperLanguageCode(forModelPath modelPath: String) -> String {
        let filename = URL(fileURLWithPath: modelPath).lastPathComponent.lowercased()
        return filename.contains(".en.") ? "en" : "auto"
    }

    static func runWhisperCLI(
        executablePath: String,
        modelPath: String,
        audioPath: String
    ) async throws -> String {
        // A detached task does not notice that the request was cancelled, so it is told.
        let work = Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executablePath)
            // Fixed argument vector — never pass shell-interpolated strings.
            process.arguments = [
                "-m", modelPath,
                "-f", audioPath,
                "-l", whisperLanguageCode(forModelPath: modelPath),
                "-bs", "1",
                "-bo", "1",
                "-ac", "512",
                "-nt",
                "--no-prints",
                "-t", "6",
                "--prompt", defaultVocabularyPrompt,
            ]
            let stdout = Pipe()
            let stderr = Pipe()
            process.standardOutput = stdout
            process.standardError = stderr

            let outBuffer = OSAllocatedUnfairLock(initialState: Data())
            let errBuffer = OSAllocatedUnfairLock(initialState: Data())
            stdout.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                } else {
                    outBuffer.withLock { $0.append(chunk) }
                }
            }
            stderr.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                } else {
                    errBuffer.withLock { $0.append(chunk) }
                }
            }
            defer {
                stdout.fileHandleForReading.readabilityHandler = nil
                stderr.fileHandleForReading.readabilityHandler = nil
            }

            try ChildProcesses.shared.run(process)
            defer { ChildProcesses.shared.end(process) }
            let deadline = Date().addingTimeInterval(30.0)
            while process.isRunning && Date() < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            if process.isRunning {
                throw VoiceTranscriptionError.transcriptionFailed("whisper-cli timed out after 30s")
            }

            stdout.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            let outTail = stdout.fileHandleForReading.readDataToEndOfFile()
            let errTail = stderr.fileHandleForReading.readDataToEndOfFile()
            let outData = outBuffer.withLock { $0 + outTail }
            let errData = errBuffer.withLock { $0 + errTail }
            guard process.terminationStatus == 0 else {
                let errText = String(data: errData, encoding: .utf8) ?? ""
                throw VoiceTranscriptionError.transcriptionFailed(errText)
            }
            let raw = String(data: outData, encoding: .utf8) ?? ""
            return Self.cleanWhisperOutput(raw)
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    /// Asks macOS something. The question can stay open for long, so a cancelled task goes on at once, with no.
    static func answer(_ ask: @Sendable (@escaping @Sendable (Bool) -> Void) -> Void) async -> Bool {
        let gate = SpeechGate()
        let text = try? await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                gate.begin(continuation)
                ask { gate.finish($0 ? .success("") : .failure(CancellationError())) }
            }
        } onCancel: {
            gate.finish(.failure(CancellationError()))
        }
        return text != nil
    }

    /// Ends one recognition exactly once: with a result, an error, after a timeout or when cancelled.
    final class SpeechGate: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false
        private var continuation: CheckedContinuation<String, Error>?
        private var stopWork: (() -> Void)?

        func begin(_ continuation: CheckedContinuation<String, Error>) {
            let isLate = lock.withLock { () -> Bool in
                if !finished { self.continuation = continuation }
                return finished
            }
            if isLate { continuation.resume(throwing: CancellationError()) }
        }

        /// Runs `stop` at once if the recognition has already ended.
        func setStopWork(_ stop: @escaping () -> Void) {
            let isLate = lock.withLock { () -> Bool in
                if !finished { stopWork = stop }
                return finished
            }
            if isLate { stop() }
        }

        func finish(_ result: Result<String, Error>) {
            let (waiting, stop) = lock.withLock { () -> (CheckedContinuation<String, Error>?, (() -> Void)?) in
                guard !finished else { return (nil, nil) }
                finished = true
                defer { continuation = nil; stopWork = nil }
                return (continuation, stopWork)
            }
            stop?()
            waiting?.resume(with: result)
        }
    }

    private static func transcribeWithAppleSpeech(audioFileURL: URL) async throws -> String {
        let isAllowed = await answer { reply in
            SFSpeechRecognizer.requestAuthorization { reply($0 == .authorized) }
        }
        try Task.checkCancellation()
        guard isAllowed else {
            throw VoiceTranscriptionError.noRecognizerAvailable
        }
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else {
            throw VoiceTranscriptionError.noRecognizerAvailable
        }

        let request = SFSpeechURLRecognitionRequest(url: audioFileURL)
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        request.shouldReportPartialResults = false

        let gate = SpeechGate()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                gate.begin(continuation)
                let timeout = Task {
                    try await Task.sleep(for: .seconds(30))
                    gate.finish(.failure(VoiceTranscriptionError.transcriptionFailed("Apple Speech recognition timed out after 30s")))
                }
                let recognition = recognizer.recognitionTask(with: request) { result, error in
                    if let error {
                        gate.finish(.failure(VoiceTranscriptionError.transcriptionFailed(error.localizedDescription)))
                    } else if let result, result.isFinal {
                        gate.finish(.success(result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)))
                    }
                }
                gate.setStopWork {
                    timeout.cancel()
                    recognition.cancel()
                }
            }
        } onCancel: {
            gate.finish(.failure(CancellationError()))
        }
    }
}

private actor WhisperServerPool {
    static let shared = WhisperServerPool()
    private static let activeProcessLock = OSAllocatedUnfairLock<Process?>(initialState: nil)

    private var process: Process?
    private var port: Int?
    private var modelPath: String?
    private var primedPort: Int?
    private let loopbackSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.waitsForConnectivity = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    @discardableResult
    static func shutdownImmediate() -> Process? {
        let proc = activeProcessLock.withLock { current -> Process? in
            let old = current
            current = nil
            return old
        }
        if let proc { ChildProcesses.shared.end(proc) }
        return proc
    }

    func ensureRunning() async -> (port: Int, modelPath: String)? {
        guard let preferredModel = VoiceTranscriber.locateWhisperModels().first,
              let serverPath = VoiceTranscriber.locateWhisperServer() else {
            return nil
        }
        if let proc = process, proc.isRunning, let port, self.modelPath == preferredModel {
            return (port, preferredModel)
        }
        await shutdown()

        guard let freePort = Self.pickEphemeralLoopbackPort() else {
            return nil
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: serverPath)
        proc.arguments = [
            "--host", "127.0.0.1",
            "--port", "\(freePort)",
            "-m", preferredModel,
            "-t", "6",
            "-l", VoiceTranscriber.whisperLanguageCode(forModelPath: preferredModel),
            "-bs", "1",
            "-bo", "1",
            "-ac", "512",
            "--prompt", VoiceTranscriber.defaultVocabularyPrompt,
        ]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        proc.terminationHandler = { ended in
            Self.activeProcessLock.withLock { current in
                if current === ended { current = nil }
            }
        }

        do {
            // Known from the start, so that quitting right now ends it too.
            try ChildProcesses.shared.run(proc)
        } catch {
            return nil
        }
        Self.activeProcessLock.withLock { $0 = proc }
        self.process = proc
        self.port = freePort
        self.modelPath = preferredModel

        guard let healthURL = URL(string: "http://127.0.0.1:\(freePort)/") else {
            await shutdown()
            return nil
        }

        let deadline = Date().addingTimeInterval(6.0)
        while proc.isRunning && Date() < deadline {
            // The server goes on loading for the next request.
            if Task.isCancelled { return nil }
            var req = URLRequest(url: healthURL)
            req.httpMethod = "GET"
            req.timeoutInterval = 0.5
            if let (_, response) = try? await loopbackSession.data(for: req),
               let http = response as? HTTPURLResponse,
               (200...299).contains(http.statusCode) {
                return (freePort, preferredModel)
            }
            try? await Task.sleep(for: .milliseconds(40))
        }

        await shutdown()
        return nil
    }

    func primeIfNeeded() async {
        guard let (port, _) = await ensureRunning() else { return }
        guard primedPort != port else { return }
        let warmupWAV = VoiceTranscriber.makeSilentWarmupWAV()
        _ = await postInference(port: port, audioData: warmupWAV, timeoutSeconds: 8.0)
        if self.port == port && self.process?.isRunning == true {
            primedPort = port
        }
    }

    func transcribe(audioFileURL: URL) async -> String? {
        guard let (port, _) = await ensureRunning(),
              let audioData = try? Data(contentsOf: audioFileURL),
              !audioData.isEmpty else {
            return nil
        }
        if let text = await postInference(port: port, audioData: audioData, timeoutSeconds: 12.0) {
            primedPort = port
            return text
        }
        await shutdown()
        return nil
    }

    private func postInference(port: Int, audioData: Data, timeoutSeconds: Double) async -> String? {
        guard let url = URL(string: "http://127.0.0.1:\(port)/inference") else {
            return nil
        }

        let boundary = "ZeusWhisperBoundary-\(UUID().uuidString)"
        var body = Data()
        func appendField(_ name: String, value: String) {
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
            body.append(Data("\(value)\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n".utf8))
        body.append(Data("Content-Type: audio/wav\r\n\r\n".utf8))
        body.append(audioData)
        body.append(Data("\r\n".utf8))
        appendField("response_format", value: "json")
        appendField("temperature", value: "0.0")
        body.append(Data("--\(boundary)--\r\n".utf8))

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = timeoutSeconds
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        do {
            let (data, response) = try await loopbackSession.data(for: req)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let text = json["text"] as? String else {
                return nil
            }
            return VoiceTranscriber.cleanWhisperOutput(text)
        } catch {
            return nil
        }
    }

    func shutdown() async {
        let localProc = process
        let lockedProc = Self.shutdownImmediate()
        var targets: [Process] = []
        if let localProc { targets.append(localProc) }
        if let lockedProc, lockedProc !== localProc { targets.append(lockedProc) }

        for proc in targets where proc.isRunning {
            proc.terminate()
        }

        let deadline = Date().addingTimeInterval(0.3)
        while Date() < deadline && targets.contains(where: { $0.isRunning }) {
            try? await Task.sleep(for: .milliseconds(20))
        }
        for proc in targets where proc.isRunning {
            let pid = proc.processIdentifier
            if pid > 0 {
                Darwin.kill(pid, SIGKILL)
            }
        }
        process = nil
        port = nil
        modelPath = nil
        primedPort = nil
    }

    private static func pickEphemeralLoopbackPort() -> Int? {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindStatus = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindStatus == 0 else { return nil }

        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameStatus = withUnsafeMutablePointer(to: &bound) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.getsockname(fd, sa, &len)
            }
        }
        guard nameStatus == 0 else { return nil }
        let p = Int(UInt16(bigEndian: bound.sin_port))
        return p > 0 ? p : nil
    }
}
