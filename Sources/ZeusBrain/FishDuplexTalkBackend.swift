import Foundation
import ZeusCore

public struct FishTalkMessage: Sendable, Equatable {
    public let role: String
    public let content: String

    public init(role: String, content: String) {
        self.role = role
        self.content = content
    }
}

public protocol FishTalkBrain: Sendable {
    func reply(history: [FishTalkMessage]) async throws -> String
}

protocol FishDuplexTransport: Sendable {
    func send(_ message: URLSessionWebSocketTask.Message) async throws
    func receive() async throws -> URLSessionWebSocketTask.Message
    func cancel(with closeCode: URLSessionWebSocketTask.CloseCode)
}

private final class URLSessionFishDuplexTransport: FishDuplexTransport, @unchecked Sendable {
    private let task: URLSessionWebSocketTask

    init(request: URLRequest) {
        let socket = URLSession.shared.webSocketTask(with: request)
        socket.maximumMessageSize = 1_048_576
        socket.resume()
        self.task = socket
    }

    func send(_ message: URLSessionWebSocketTask.Message) async throws {
        try await task.send(message)
    }

    func receive() async throws -> URLSessionWebSocketTask.Message {
        try await task.receive()
    }

    func cancel(with closeCode: URLSessionWebSocketTask.CloseCode) {
        task.cancel(with: closeCode, reason: nil)
    }
}

public enum FishDuplexTalkError: Error, LocalizedError, Sendable {
    case invalidEndpoint
    case missingAPIKey
    case sessionStartTimeout
    case connectionFailed(String)
    case emptyReply

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint: "Fish Duplex requires a wss:// endpoint (and Talk brain requires https:// or loopback http://)."
        case .missingAPIKey: "Fish Audio API key is missing."
        case .sessionStartTimeout: "Fish Duplex did not start within 30 seconds."
        case let .connectionFailed(message): "Fish Duplex connection failed: \(message)"
        case .emptyReply: "The Talk brain returned an empty reply."
        }
    }
}

public enum FishDuplexEvent: Sendable, Equatable {
    case sessionStarted(sessionID: String, outputSampleRate: Int, maxTextBytes: Int)
    case audio(Data)
    case turnCommitted(turnID: String, text: String?, kind: String, approvedEagerID: String?)
    case turnSpeechStarted
    case replyInterrupted(replyID: String, heardText: String)
    case replyDone(replyID: String, status: String, heardText: String, unheardText: String)
    case sessionEnding(inSeconds: Int)
    case error(code: String, message: String, recoverable: Bool)
    case other(String)

    public static func parse(_ value: FishDuplexWireValue) -> FishDuplexEvent? {
        guard let type = value["type"]?.stringValue else { return nil }
        switch type {
        case "session.started":
            let audio = value["audio"]
            let limits = value["limits"]
            return .sessionStarted(
                sessionID: value["session_id"]?.stringValue ?? "",
                outputSampleRate: audio?["output_sample_rate"]?.intValue
                    ?? audio?["sample_rate"]?.intValue ?? 16_000,
                maxTextBytes: limits?["max_text_bytes"]?.intValue ?? 4_096
            )
        case "audio":
            guard let data = value["data"]?.binaryValue else { return nil }
            return .audio(data)
        case "turn.committed":
            return .turnCommitted(
                turnID: value["turn_id"]?.stringValue ?? "",
                text: value["text"]?.stringValue,
                kind: value["kind"]?.stringValue ?? "turn",
                approvedEagerID: value["approved_eager_id"]?.stringValue
            )
        case "turn.speech_started":
            return .turnSpeechStarted
        case "reply.interrupted":
            return .replyInterrupted(
                replyID: value["reply_id"]?.stringValue ?? "",
                heardText: value["heard_text"]?.stringValue ?? ""
            )
        case "reply.done":
            return .replyDone(
                replyID: value["reply_id"]?.stringValue ?? "",
                status: value["status"]?.stringValue ?? "",
                heardText: value["heard_text"]?.stringValue ?? "",
                unheardText: value["unheard_text"]?.stringValue ?? ""
            )
        case "session.ending":
            return .sessionEnding(inSeconds: value["in_s"]?.intValue ?? 0)
        case "error":
            return .error(
                code: value["code"]?.stringValue ?? "",
                message: value["message"]?.stringValue ?? "",
                recoverable: value["recoverable"]?.boolValue ?? false
            )
        default:
            return .other(type)
        }
    }
}

/// Fish Audio Live 3 through the Duplex API. Fish owns ears, turn-taking and voice;
/// the supplied `FishTalkBrain` owns reasoning. This backend is audio-only (`maxVideoFPS = 0`)
/// and never emits tool calls, so Talk mode cannot capture or touch the desktop.
public actor FishDuplexTalkBackend: LiveMultimodalBackend {
    public nonisolated let backendName = "fish-duplex:live-3"
    public nonisolated let maxVideoFPS: Double = 0
    public nonisolated let audioSampleRate: Int = 16_000
    public nonisolated let events: AsyncStream<LiveMultimodalEvent>

    public static let defaultEndpoint = URL(string: "wss://api.fish.audio/v1/duplex/converse")!

    private let continuation: AsyncStream<LiveMultimodalEvent>.Continuation
    private let apiKey: String
    private let endpointURL: URL
    private let brain: any FishTalkBrain
    private let voiceReferenceID: String?
    private let language: String
    private let transportFactory: @Sendable (URLRequest) -> any FishDuplexTransport

    private var transport: (any FishDuplexTransport)?
    private var receiveTask: Task<Void, Never>?
    private var replyTask: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var sessionStarted = false
    private var outputSampleRate = 16_000
    private var maxTextBytes = 4_096
    private var terminalFailure: String?
    private struct StoredMessage: Sendable {
        let replyID: String?
        var message: FishTalkMessage
    }

    private var history: [StoredMessage] = []

    public init(
        apiKey: String,
        brain: any FishTalkBrain,
        endpoint: URL = FishDuplexTalkBackend.defaultEndpoint,
        voiceReferenceID: String? = nil,
        language: String = "en"
    ) throws {
        try self.init(
            apiKey: apiKey,
            brain: brain,
            endpoint: endpoint,
            voiceReferenceID: voiceReferenceID,
            language: language,
            transportFactory: { URLSessionFishDuplexTransport(request: $0) }
        )
    }

    init(
        apiKey: String,
        brain: any FishTalkBrain,
        endpoint: URL = FishDuplexTalkBackend.defaultEndpoint,
        voiceReferenceID: String? = nil,
        language: String = "en",
        transportFactory: @escaping @Sendable (URLRequest) -> any FishDuplexTransport
    ) throws {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw FishDuplexTalkError.missingAPIKey }
        guard endpoint.scheme?.lowercased() == "wss", endpoint.host != nil else {
            throw FishDuplexTalkError.invalidEndpoint
        }
        self.apiKey = key
        self.endpointURL = endpoint
        self.brain = brain
        let voice = voiceReferenceID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.voiceReferenceID = voice.isEmpty ? nil : voice
        self.language = language
        self.transportFactory = transportFactory
        var captured: AsyncStream<LiveMultimodalEvent>.Continuation!
        self.events = AsyncStream { captured = $0 }
        self.continuation = captured
    }

    public static func isControlPhrase(_ text: String) -> Bool {
        let normalized = text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return [
            "stop", "stop it", "stop talking", "cancel", "halt", "abort", "never mind",
            "act mode", "switch to act", "switch to act mode", "turn on act mode",
            "exit talk mode", "end talk mode", "leave talk mode",
        ].contains(normalized)
    }

    /// Returns the wire payload for one `session.start` frame (before MessagePack encoding).
    public static func sessionStartPayload(
        voiceReferenceID: String? = nil,
        language: String = "en"
    ) -> FishDuplexWireValue {
        var payload: [String: FishDuplexWireValue] = [
            "type": .string("session.start"),
            "audio": .map([
                "encoding": .string("pcm_s16le"),
                "sample_rate": .int(16_000),
                "output_sample_rate": .int(24_000),
            ]),
            "language": .string(language),
            "turns": .map([
                "transcription": .bool(true),
                "speech_started": .bool(true),
            ]),
            "own_speech": .string("natural"),
        ]
        if let voiceReferenceID, !voiceReferenceID.isEmpty {
            payload["voice"] = .map(["reference_id": .string(voiceReferenceID)])
        }
        return .map(payload)
    }

    public func connect(interactionMode: InteractionMode, speakAudio: Bool) async throws {
        generation &+= 1
        let currentGeneration = generation
        var request = URLRequest(url: endpointURL)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let socket = transportFactory(request)
        transport = socket
        sessionStarted = false
        terminalFailure = nil
        receiveTask = Task { [weak self] in
            await self?.receiveLoop(socket: socket, generation: currentGeneration)
        }

        let startFrame = Self.sessionStartPayload(voiceReferenceID: voiceReferenceID, language: language)
        do {
            try await socket.send(.data(FishDuplexWire.encode(startFrame)))
        } catch {
            await disconnect()
            throw FishDuplexTalkError.connectionFailed(error.localizedDescription)
        }

        let deadline = ContinuousClock.now + .seconds(30)
        while !sessionStarted {
            if let terminalFailure {
                await disconnect()
                throw FishDuplexTalkError.connectionFailed(terminalFailure)
            }
            if Task.isCancelled {
                await disconnect()
                throw CancellationError()
            }
            if ContinuousClock.now >= deadline {
                await disconnect()
                throw FishDuplexTalkError.sessionStartTimeout
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        continuation.yield(.connected(backend: backendName))
    }

    public func sendAudioPCM16(_ pcmData: Data, sampleRate: Int) async {
        guard sessionStarted, !pcmData.isEmpty, let socket = transport else { return }
        do {
            try await socket.send(.data(FishDuplexWire.encode(.map([
                "type": .string("audio"),
                "data": .binary(pcmData),
            ]))))
        } catch {
            terminalFailure = error.localizedDescription
        }
    }

    public func sendVideoFrame(_ jpegData: Data) async {}

    public func sendText(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, sessionStarted else { return }
        await submitUserTurn(trimmed)
    }

    public func sendToolResponse(callID: String, name: String, responseJSON: String) async {
        // Talk mode deliberately has no desktop tools. Fish's own Duplex protocol
        // also has no client-tool callback; all tools belong to Act mode.
    }

    public func disconnect() async {
        generation &+= 1
        sessionStarted = false
        replyTask?.cancel()
        replyTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        if let socket = transport {
            socket.cancel(with: .normalClosure)
        }
        transport = nil
        history.removeAll()
        continuation.finish()
    }

    private func receiveLoop(socket: any FishDuplexTransport, generation expected: UInt64) async {
        while !Task.isCancelled, generation == expected {
            do {
                let message = try await socket.receive()
                guard generation == expected else { return }
                switch message {
                case let .data(data):
                    guard let value = try? FishDuplexWire.decode(data),
                          let event = FishDuplexEvent.parse(value) else { continue }
                    await handle(event: event, generation: expected)
                case .string:
                    continue
                @unknown default:
                    continue
                }
            } catch {
                guard generation == expected, !Task.isCancelled else { return }
                terminalFailure = error.localizedDescription
                continuation.yield(.disconnected(reason: error.localizedDescription))
                return
            }
        }
    }

    private func handle(event: FishDuplexEvent, generation expected: UInt64) async {
        switch event {
        case let .sessionStarted(sessionID, sampleRate, textBytes):
            sessionStarted = true
            outputSampleRate = sampleRate
            maxTextBytes = max(512, textBytes)
            _ = sessionID
        case let .audio(data):
            continuation.yield(.audioChunk(data, sampleRate: outputSampleRate))
        case let .turnCommitted(turnID, text, kind, _):
            guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty, kind == "turn" else { return }
            continuation.yield(.inputTranscript(text))
            guard !Self.isControlPhrase(text) else { return }
            _ = turnID
            await submitUserTurn(text)
        case .turnSpeechStarted:
            // A caller sound can interrupt an answer. Flush queued playback before
            // the server's reply.interrupted arrives; it does not perform an action.
            continuation.yield(.toolCancelled(ids: ["barge-in"]))
        case let .replyInterrupted(replyID, heardText):
            let trimmedHeard = heardText.trimmingCharacters(in: .whitespacesAndNewlines)
            if let index = history.lastIndex(where: { $0.replyID == replyID }) {
                if trimmedHeard.isEmpty {
                    history.remove(at: index)
                } else {
                    history[index].message = FishTalkMessage(role: "assistant", content: trimmedHeard)
                }
            }
        case let .replyDone(replyID, _, heardText, _):
            let trimmedHeard = heardText.trimmingCharacters(in: .whitespacesAndNewlines)
            if let index = history.lastIndex(where: { $0.replyID == replyID }) {
                if trimmedHeard.isEmpty {
                    history.remove(at: index)
                } else {
                    history[index].message = FishTalkMessage(role: "assistant", content: trimmedHeard)
                }
            }
            if !trimmedHeard.isEmpty { continuation.yield(.outputText(trimmedHeard)) }
            continuation.yield(.turnComplete)
        case let .sessionEnding(inSeconds):
            continuation.yield(.reconnecting(reason: "Fish Talk session ends in \(inSeconds)s"))
        case let .error(code, message, recoverable):
            if recoverable {
                continuation.yield(.reconnecting(reason: "Fish Duplex \(code): \(message)"))
            } else {
                let reason = "\(code): \(message)"
                terminalFailure = reason
                if sessionStarted, generation == expected {
                    generation &+= 1
                    sessionStarted = false
                    replyTask?.cancel()
                    replyTask = nil
                    if let socket = transport {
                        socket.cancel(with: .goingAway)
                    }
                    transport = nil
                    continuation.yield(.disconnected(reason: "Fish Duplex \(reason)"))
                }
            }
        case .other:
            break
        }
    }

    private func submitUserTurn(_ text: String) async {
        history.append(StoredMessage(replyID: nil, message: FishTalkMessage(role: "user", content: text)))
        if history.count > 24 {
            history.removeFirst(history.count - 24)
        }
        replyTask?.cancel()
        let replyGeneration = generation
        replyTask = Task { [weak self] in
            await self?.produceReply(generation: replyGeneration)
        }
    }

    private func produceReply(generation expected: UInt64) async {
        do {
            let answer = try await brain.reply(history: history.map(\.message))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard generation == expected, sessionStarted, !Task.isCancelled else { return }
            guard !answer.isEmpty else { throw FishDuplexTalkError.emptyReply }
            let replyID = "talk-\(UUID().uuidString.lowercased())"
            history.append(StoredMessage(replyID: replyID, message: FishTalkMessage(role: "assistant", content: answer)))
            try await sendReplyText(replyID: replyID, text: answer)
        } catch is CancellationError {
            return
        } catch {
            guard generation == expected, sessionStarted, !Task.isCancelled else { return }
            let fallback = "I couldn't reach my reasoning model just now. Please try again."
            if let replyID = try? await sendReplyText(replyID: "talk-error-\(UUID().uuidString)", text: fallback) {
                history.append(StoredMessage(replyID: replyID, message: FishTalkMessage(role: "assistant", content: fallback)))
            }
        }
    }

    @discardableResult
    private func sendReplyText(replyID: String, text: String) async throws -> String {
        guard let socket = transport, sessionStarted else {
            throw FishDuplexTalkError.connectionFailed("session not started")
        }
        let chunks = Self.replyChunks(text, maxBytes: maxTextBytes)
        guard !chunks.isEmpty else { throw FishDuplexTalkError.emptyReply }
        for (index, chunk) in chunks.enumerated() {
            var payload: [String: FishDuplexWireValue] = [
                "type": .string("reply.text"),
                "reply_id": .string(replyID),
                "text": .string(chunk),
            ]
            if index == chunks.count - 1 { payload["last"] = .bool(true) }
            try await socket.send(.data(FishDuplexWire.encode(.map(payload))))
        }
        return replyID
    }

    /// Split reply text on character boundaries without exceeding the UTF-8 byte limit.
    public static func replyChunks(_ text: String, maxBytes: Int) -> [String] {
        guard !text.isEmpty else { return [] }
        let limit = max(64, maxBytes)
        var chunks: [String] = []
        var current = ""
        var currentBytes = 0
        for character in text {
            let piece = String(character)
            let bytes = piece.utf8.count
            if currentBytes + bytes > limit, !current.isEmpty {
                chunks.append(current)
                current = ""
                currentBytes = 0
            }
            current.append(character)
            currentBytes += bytes
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }
}

/// Text-only DeepSeek/OpenAI-compatible chat for Talk mode. This intentionally has no tools,
/// no screens and no screenshot fields; Act mode remains the only path that can change the desktop.
public struct OpenAICompatibleTalkBrain: FishTalkBrain {
    private let endpoint: URL
    private let apiKey: String
    private let model: String
    private let provider: ProviderKind
    private let session: URLSession

    public init(
        baseURL: String,
        apiKey: String,
        model: String,
        provider: ProviderKind = .deepseek,
        session: URLSession = .shared
    ) throws {
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else {
            throw FishDuplexTalkError.invalidEndpoint
        }
        let trimmed = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: trimmed + "/chat/completions"),
              let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            throw FishDuplexTalkError.invalidEndpoint
        }
        let isLoopback = ["localhost", "127.0.0.1", "::1", "localhost.localdomain"].contains(host)
        guard scheme == "https" || (scheme == "http" && isLoopback) else {
            throw FishDuplexTalkError.invalidEndpoint
        }
        self.endpoint = url
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.model = trimmedModel
        self.provider = provider
        self.session = session
    }

    public func reply(history: [FishTalkMessage]) async throws -> String {
        let system = """
        You are Zeus in Talk mode: a concise, warm conversation partner. Answer in plain spoken prose, no markdown lists or code blocks. You can discuss, explain, brainstorm, summarize, or think through coding and hard problems aloud. You have no desktop tools in Talk mode: never claim to click, type, open apps, edit files or run commands. If the user asks you to act on the computer, say: "Say Act mode when you want me to do that." Keep replies short unless asked for detail.
        """
        var messages: [[String: String]] = [["role": "system", "content": system]]
        messages.append(contentsOf: history.map { ["role": $0.role, "content": $0.content] })

        var payload: [String: Any] = [
            "model": model,
            "messages": messages,
            "temperature": 0.6,
            "max_tokens": 700,
            "stream": false,
        ]
        if provider == .deepseek {
            payload["thinking"] = ["type": "disabled"]
        }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw FishDuplexTalkError.connectionFailed("Talk brain HTTP \(status): \(String(data: data, encoding: .utf8)?.prefix(200) ?? "")")
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw FishDuplexTalkError.emptyReply
        }
        return content
    }
}
