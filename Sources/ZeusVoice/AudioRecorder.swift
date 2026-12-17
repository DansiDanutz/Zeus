import AVFoundation
import Foundation

public enum AudioRecorderError: Error, LocalizedError, Sendable {
    case permissionDenied
    case formatUnavailable
    case engineStartFailed(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied: "Microphone permission is required for voice commands."
        case .formatUnavailable: "Unable to create 16kHz mono audio recording format."
        case let .engineStartFailed(msg): "Audio engine failed to start: \(msg)"
        }
    }
}

public final class AudioRecorder: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private var outputFile: AVAudioFile?
    private var outputURL: URL?
    private var levelCallback: (@Sendable (Float) -> Void)?
    private let lock = NSLock()

    public init() {}

    public func startRecording(onLevel: (@Sendable (Float) -> Void)? = nil) async throws -> URL {
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        guard granted else {
            throw AudioRecorderError.permissionDenied
        }

        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16_000,
            channels: 1,
            interleaved: true
        ) else {
            throw AudioRecorderError.formatUnavailable
        }

        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw AudioRecorderError.formatUnavailable
        }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-voice-\(UUID().uuidString).wav")
        let audioFile = try AVAudioFile(
            forWriting: url,
            settings: targetFormat.settings,
            commonFormat: .pcmFormatInt16,
            interleaved: true
        )

        lock.withLock {
            self.outputFile = audioFile
            self.outputURL = url
            self.levelCallback = onLevel
        }

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { [weak self] buffer, _ in
            guard let self else { return }

            let rms = Self.computeRMS(buffer: buffer)
            self.lock.lock()
            let cb = self.levelCallback
            let file = self.outputFile
            self.lock.unlock()
            cb?(rms)

            guard let file else { return }
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * (16_000.0 / max(1.0, inputFormat.sampleRate)) + 16)
            guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }

            var error: NSError?
            var consumed = false
            converter.convert(to: converted, error: &error) { _, outStatus in
                if consumed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                consumed = true
                outStatus.pointee = .haveData
                return buffer
            }
            if error == nil && converted.frameLength > 0 {
                try? file.write(from: converted)
            }
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            throw AudioRecorderError.engineStartFailed(error.localizedDescription)
        }
        return url
    }

    public func stopRecording() -> URL? {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        lock.lock()
        let url = outputURL
        outputFile = nil
        outputURL = nil
        levelCallback = nil
        lock.unlock()
        return url
    }

    private static func computeRMS(buffer: AVAudioPCMBuffer) -> Float {
        guard let channelData = buffer.floatChannelData else { return 0 }
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return 0 }
        let samples = channelData[0]
        var sum: Float = 0
        for i in 0..<frameLength {
            let s = samples[i]
            sum += s * s
        }
        let rms = sqrt(sum / Float(frameLength))
        return min(1.0, max(0.0, rms * 6.0))
    }
}
