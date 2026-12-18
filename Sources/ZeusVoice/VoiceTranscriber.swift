import Foundation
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

    public static func inspectStatus() -> WhisperStatus {
        let cliPath = locateWhisperCLI()
        let models = locateWhisperModels()
        let appleSpeech = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))?.isAvailable ?? false
        return WhisperStatus(
            cliPath: cliPath,
            modelPaths: models,
            appleSpeechAvailable: appleSpeech
        )
    }

    public static func transcribe(audioFileURL: URL) async throws -> String {
        if let cliPath = locateWhisperCLI(), let modelPath = locateWhisperModels().first {
            if let text = try? await runWhisperCLI(
                executablePath: cliPath,
                modelPath: modelPath,
                audioPath: audioFileURL.path
            ) {
                let cleaned = normalizeRecognizedTranscript(text)
                if !cleaned.isEmpty {
                    return cleaned
                }
            }
        }
        let appleText = try await transcribeWithAppleSpeech(audioFileURL: audioFileURL)
        return normalizeRecognizedTranscript(appleText)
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

    public static func locateWhisperModels() -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let directories = [
            "\(home)/.local/share/whisper-models",
            "/Volumes/XS1000/Models/whisper-cpp",
            "/opt/homebrew/share/whisper-cpp",
        ]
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

    private static func runWhisperCLI(
        executablePath: String,
        modelPath: String,
        audioPath: String
    ) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executablePath)
            // Fixed argument vector — never pass shell-interpolated strings.
            process.arguments = [
                "-m", modelPath,
                "-f", audioPath,
                "-nt",
                "--no-prints",
                "-t", "6",
                "--prompt", defaultVocabularyPrompt,
            ]
            let stdout = Pipe()
            let stderr = Pipe()
            process.standardOutput = stdout
            process.standardError = stderr

            try process.run()
            let deadline = Date().addingTimeInterval(30.0)
            while process.isRunning && Date() < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            if process.isRunning {
                process.terminate()
                throw VoiceTranscriptionError.transcriptionFailed("whisper-cli timed out after 30s")
            }

            let outData = stdout.fileHandleForReading.readDataToEndOfFile()
            let errData = stderr.fileHandleForReading.readDataToEndOfFile()
            guard process.terminationStatus == 0 else {
                let errText = String(data: errData, encoding: .utf8) ?? ""
                throw VoiceTranscriptionError.transcriptionFailed(errText)
            }
            let raw = String(data: outData, encoding: .utf8) ?? ""
            return raw
                .replacingOccurrences(of: "[BLANK_AUDIO]", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }.value
    }

    private static func transcribeWithAppleSpeech(audioFileURL: URL) async throws -> String {
        let auth = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
        guard auth == .authorized else {
            throw VoiceTranscriptionError.noRecognizerAvailable
        }
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else {
            throw VoiceTranscriptionError.noRecognizerAvailable
        }

        let request = SFSpeechURLRecognitionRequest(url: audioFileURL)
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        request.shouldReportPartialResults = false

        return try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            recognizer.recognitionTask(with: request) { result, error in
                if resumed { return }
                if let error {
                    resumed = true
                    continuation.resume(throwing: VoiceTranscriptionError.transcriptionFailed(error.localizedDescription))
                    return
                }
                if let result, result.isFinal {
                    resumed = true
                    continuation.resume(returning: result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            }
        }
    }
}
