@preconcurrency import AVFoundation
import Foundation
import os

public enum FishRealtimeServerEvent: Equatable, Sendable {
    case sessionUpdated
    case speechStarted
    case speechStopped
    case userTranscript(String)
    case audioDelta(Data)
    case assistantTextDelta(String)
    case responseDone
    case error(String)
    case ignored(String)
}

public enum FishRealtimeClientError: Error, LocalizedError, Sendable {
    case missingAPIKey
    case invalidEndpoint
    case notConnected

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            "Fish Audio API key is required for Fish Realtime1-Mini WebSocket mode."
        case .invalidEndpoint:
            "Invalid Fish Realtime WebSocket URL."
        case .notConnected:
            "Fish Realtime WebSocket session is not connected."
        }
    }
}

private let realtimeLog = Logger(subsystem: "com.danslab.zeus", category: "voice-realtime")

/// Mutes quiet mic input while Zeus is audible (plus a short tail) so server VAD
/// does not hear Zeus's own voice. Loud input still gets through as a barge-in.
final class EchoGate: @unchecked Sendable {
    private let lock = NSLock()
    private let config: VADConfig
    private var speakerActive = false
    private var speakerEndedAt: ContinuousClock.Instant?

    init(config: VADConfig = VADConfig()) {
        self.config = config
    }

    func setSpeakerActive(_ active: Bool, at now: ContinuousClock.Instant = .now) {
        lock.withLock {
            if speakerActive && !active { speakerEndedAt = now }
            speakerActive = active
        }
    }

    func suppresses(level: Float, at now: ContinuousClock.Instant = .now) -> Bool {
        lock.withLock {
            guard level < config.bargeInThreshold else { return false }
            if speakerActive { return true }
            guard let speakerEndedAt else { return false }
            return now - speakerEndedAt < .milliseconds(config.echoCooldownMs)
        }
    }
}

/// OpenAI Realtime GA client for Fish Audio. Connection and playback state is confined
/// to `queue`; callbacks are delivered in order on `callbackQueue`.
public final class FishRealtimeClient: @unchecked Sendable {
    public var onUserTranscript: (@Sendable (String) -> Void)?
    public var onAssistantText: (@Sendable (String) -> Void)?
    public var onSpeakingChanged: (@Sendable (Bool) -> Void)?
    public var onLevel: (@Sendable (Float) -> Void)?
    public var onError: (@Sendable (String) -> Void)?

    private static let sampleRate: Double = 24_000
    private static let maxMessageBytes = 16 * 1024 * 1024

    private let queue = DispatchQueue(label: "com.danslab.zeus.fish-realtime")
    private let callbackQueue = DispatchQueue(label: "com.danslab.zeus.fish-realtime.callbacks")
    private let echoGate = EchoGate()

    private var socket: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var captureEngine: AVAudioEngine?
    private var playbackEngine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var connectionID = 0
    private var playbackEpoch = 0
    private var queuedBuffers = 0
    private var isResponseActive = false
    private var isDiscardingAudio = false
    private var isSpeaking = false

    public init() {}

    public static func endpointURL(model: String = "realtime-1-mini") -> URL {
        var components = URLComponents(string: "wss://api.fish.audio/v1/realtime")!
        components.queryItems = [URLQueryItem(name: "model", value: model)]
        return components.url!
    }

    public static func makeSessionUpdateJSON(
        instructions: String,
        voiceReferenceID: String? = nil,
        createResponse: Bool = true
    ) throws -> String {
        var outputAudio: [String: Any] = [
            "format": ["type": "audio/pcm", "rate": 24000],
        ]
        if let voiceReferenceID, !voiceReferenceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            outputAudio["voice"] = voiceReferenceID.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let payload: [String: Any] = [
            "type": "session.update",
            "session": [
                "type": "realtime",
                "instructions": instructions,
                "output_modalities": createResponse ? ["audio", "text"] : ["text"],
                "audio": [
                    "input": [
                        "format": ["type": "audio/pcm", "rate": 24000],
                        "transcription": ["model": "whisper-1"],
                        "turn_detection": [
                            "type": "server_vad",
                            "create_response": createResponse,
                            "interrupt_response": true,
                        ],
                    ],
                    "output": outputAudio,
                ],
            ],
        ]
        return try encode(payload)
    }

    public static func parseServerEvent(from jsonText: String) -> FishRealtimeServerEvent {
        guard let data = jsonText.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else {
            return .ignored("unparseable")
        }
        switch type {
        case "session.updated", "session.created":
            return .sessionUpdated
        case "input_audio_buffer.speech_started":
            return .speechStarted
        case "input_audio_buffer.speech_stopped":
            return .speechStopped
        case "conversation.item.input_audio_transcription.completed":
            return .userTranscript((json["transcript"] as? String) ?? "")
        case "response.output_audio.delta", "response.audio.delta":
            if let b64 = json["delta"] as? String, let decoded = Data(base64Encoded: b64) {
                return .audioDelta(decoded)
            }
            return .ignored(type)
        case "response.output_audio_transcript.delta", "response.audio_transcript.delta", "response.text.delta":
            return .assistantTextDelta((json["delta"] as? String) ?? "")
        case "response.done":
            return .responseDone
        case "error":
            if let errObj = json["error"] as? [String: Any], let msg = errObj["message"] as? String {
                return .error(msg)
            }
            return .error("Unknown realtime error")
        default:
            return .ignored(type)
        }
    }

    /// The `conversation.item.create` and `response.create` frames that make the session speak.
    static func makeAssistantPromptFrames(_ text: String) throws -> [String] {
        let item: [String: Any] = [
            "type": "conversation.item.create",
            "item": [
                "type": "message",
                "role": "user",
                "content": [["type": "input_text", "text": text]],
            ],
        ]
        return try [encode(item), encode(["type": "response.create"])]
    }

    /// Int16 little-endian mono PCM → Float32 playback buffer.
    static func makePlaybackBuffer(pcm16: Data) -> AVAudioPCMBuffer? {
        let frames = pcm16.count / MemoryLayout<Int16>.size
        guard frames > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let channel = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(frames)
        pcm16.withUnsafeBytes { raw in
            for index in 0..<frames {
                let sample = raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self)
                channel[index] = Float(Int16(littleEndian: sample)) / 32_768
            }
        }
        return buffer
    }

    public func connect(
        apiKey: String,
        instructions: String,
        voiceReferenceID: String? = nil,
        createResponse: Bool = true,
        inputDeviceUID: String? = nil,
        enableHardwareAEC: Bool = true
    ) async throws {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            throw FishRealtimeClientError.missingAPIKey
        }
        let sessionUpdate = try Self.makeSessionUpdateJSON(
            instructions: instructions,
            voiceReferenceID: voiceReferenceID,
            createResponse: createResponse
        )
        disconnect()

        var request = URLRequest(url: Self.endpointURL())
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let task = URLSession.shared.webSocketTask(with: request)
        task.maximumMessageSize = Self.maxMessageBytes
        let id = queue.sync {
            connectionID += 1
            socket = task
            return connectionID
        }
        task.resume()

        do {
            try await task.send(.string(sessionUpdate))
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                throw AudioRecorderError.permissionDenied
            }
            try queue.sync {
                guard connectionID == id else { throw CancellationError() }
                try startPlayback()
                try startCapture(
                    sendingTo: task,
                    inputDeviceUID: inputDeviceUID,
                    enableHardwareAEC: enableHardwareAEC
                )
                receiveTask = Task { [weak self] in
                    await self?.receive(from: task, connectionID: id)
                }
            }
        } catch {
            queue.sync {
                if connectionID == id { tearDown() }
            }
            throw error
        }
    }

    public func sendAssistantPrompt(_ text: String) async {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        guard let task = queue.sync(execute: { socket }) else {
            report(FishRealtimeClientError.notConnected.localizedDescription)
            return
        }
        do {
            for frame in try Self.makeAssistantPromptFrames(prompt) {
                try await task.send(.string(frame))
            }
        } catch {
            report(error.localizedDescription)
        }
    }

    public func interruptOutput() {
        queue.sync {
            let shouldCancel = isResponseActive
            stopOutput()
            if shouldCancel, let socket {
                send(#"{"type":"response.cancel"}"#, over: socket)
            }
        }
    }

    public func disconnect() {
        queue.sync { tearDown() }
    }

    // MARK: - Queue-confined internals

    private static func encode(_ payload: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    private func startPlayback() throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Self.sampleRate, channels: 1) else {
            throw AudioRecorderError.formatUnavailable
        }
        let engine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        do {
            try engine.start()
        } catch {
            throw AudioRecorderError.engineStartFailed(error.localizedDescription)
        }
        playbackEngine = engine
        player = node
    }

    private func startCapture(
        sendingTo task: URLSessionWebSocketTask,
        inputDeviceUID: String?,
        enableHardwareAEC: Bool
    ) throws {
        let engine = AVAudioEngine()
        _ = AudioDeviceDiscovery.configureVoiceProcessing(enabled: enableHardwareAEC, on: engine)
        AudioDeviceDiscovery.applyInputDevice(uid: inputDeviceUID, to: engine)
        let inputNode = engine.inputNode
        var inputFormat = inputNode.outputFormat(forBus: 0)
        if enableHardwareAEC && (inputFormat.channelCount == 0 || inputFormat.sampleRate <= 0) {
            _ = AudioDeviceDiscovery.configureVoiceProcessing(enabled: false, on: engine)
            AudioDeviceDiscovery.applyInputDevice(uid: inputDeviceUID, to: engine)
            inputFormat = inputNode.outputFormat(forBus: 0)
        }
        let resampler = try PCMResampler(inputFormat: inputFormat, sampleRate: Self.sampleRate)
        let levelHandler = onLevel
        let gate = echoGate

        inputNode.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { [weak self] buffer, _ in
            let level = AudioRecorder.computeRMS(buffer: buffer)
            levelHandler?(level)

            guard let converted = resampler.convert(buffer),
                  let samples = converted.int16ChannelData?[0] else { return }
            let byteCount = Int(converted.frameLength) * MemoryLayout<Int16>.size
            // Send silence rather than nothing so server VAD keeps a continuous timeline.
            let pcm = gate.suppresses(level: level)
                ? Data(count: byteCount)
                : Data(bytes: samples, count: byteCount)
            self?.send(
                #"{"type":"input_audio_buffer.append","audio":"\#(pcm.base64EncodedString())"}"#,
                over: task
            )
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            throw AudioRecorderError.engineStartFailed(error.localizedDescription)
        }
        captureEngine = engine
    }

    private func send(_ frame: String, over task: URLSessionWebSocketTask) {
        task.send(.string(frame)) { error in
            // The receive loop reports a broken connection to the user; this is only a trace.
            if let error {
                realtimeLog.notice("Realtime send failed: \(error.localizedDescription)")
            }
        }
    }

    private func receive(from task: URLSessionWebSocketTask, connectionID id: Int) async {
        while !Task.isCancelled {
            do {
                let message = try await task.receive()
                let text: String = switch message {
                case let .string(value): value
                case let .data(value): String(decoding: value, as: UTF8.self)
                @unknown default: ""
                }
                let event = Self.parseServerEvent(from: text)
                queue.sync {
                    if connectionID == id { handle(event) }
                }
            } catch {
                queue.sync {
                    guard connectionID == id else { return }
                    report("Fish Realtime connection lost: \(error.localizedDescription)")
                    tearDown()
                }
                return
            }
        }
    }

    private func handle(_ event: FishRealtimeServerEvent) {
        switch event {
        case .speechStarted:
            stopOutput()
        case let .userTranscript(text):
            let handler = onUserTranscript
            callbackQueue.async { handler?(text) }
        case let .assistantTextDelta(delta):
            let handler = onAssistantText
            callbackQueue.async { handler?(delta) }
        case let .audioDelta(data):
            play(data)
        case .responseDone:
            isResponseActive = false
            isDiscardingAudio = false
            if queuedBuffers == 0 { setSpeaking(false) }
        case let .error(message):
            report(message)
        case .ignored("response.created"):
            isResponseActive = true
            isDiscardingAudio = false
        case .sessionUpdated, .speechStopped, .ignored:
            break
        }
    }

    private func play(_ data: Data) {
        guard !isDiscardingAudio,
              let player,
              playbackEngine?.isRunning == true,
              let buffer = Self.makePlaybackBuffer(pcm16: data) else { return }
        isResponseActive = true
        queuedBuffers += 1
        let epoch = playbackEpoch
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let self else { return }
            self.queue.async { self.bufferDrained(epoch: epoch) }
        }
        if !player.isPlaying { player.play() }
        setSpeaking(true)
    }

    private func bufferDrained(epoch: Int) {
        guard epoch == playbackEpoch else { return }
        queuedBuffers = max(0, queuedBuffers - 1)
        if queuedBuffers == 0 && !isResponseActive { setSpeaking(false) }
    }

    /// Barge-in: drop queued audio and ignore the rest of the interrupted response.
    private func stopOutput() {
        isDiscardingAudio = isResponseActive
        isResponseActive = false
        playbackEpoch += 1
        queuedBuffers = 0
        player?.stop()
        setSpeaking(false)
    }

    private func setSpeaking(_ speaking: Bool) {
        guard speaking != isSpeaking else { return }
        isSpeaking = speaking
        echoGate.setSpeakerActive(speaking)
        let handler = onSpeakingChanged
        callbackQueue.async { handler?(speaking) }
    }

    private func report(_ message: String) {
        realtimeLog.error("\(message)")
        let handler = onError
        callbackQueue.async { handler?(message) }
    }

    private func tearDown() {
        connectionID += 1
        receiveTask?.cancel()
        receiveTask = nil
        captureEngine?.inputNode.removeTap(onBus: 0)
        captureEngine?.stop()
        captureEngine = nil
        stopOutput()
        playbackEngine?.stop()
        playbackEngine = nil
        player = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        isDiscardingAudio = false
    }
}
