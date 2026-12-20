import CoreGraphics
import Foundation
import os
import ZeusCore
import ZeusDesktop

public struct LiveToolCallPayload: Sendable, Equatable {
    public let id: String
    public let name: String
    public let lines: [String]
    public let target: String?
    public let question: String?
    public let text: String?
    public let argumentsJSON: String

    public init(
        id: String,
        name: String,
        lines: [String] = [],
        target: String? = nil,
        question: String? = nil,
        text: String? = nil,
        argumentsJSON: String = "{}"
    ) {
        self.id = id
        self.name = name
        self.lines = lines
        self.target = target
        self.question = question
        self.text = text
        self.argumentsJSON = argumentsJSON
    }
}

public enum LiveMultimodalEvent: Sendable, Equatable {
    case connected(backend: String)
    case inputTranscript(String)
    case outputText(String)
    case toolCall(LiveToolCallPayload)
    case toolCancelled(ids: [String])
    case audioChunk(Data, sampleRate: Int)
    case reconnecting(reason: String)
    case disconnected(reason: String)
}

public protocol LiveMultimodalBackend: Sendable {
    var backendName: String { get }
    var maxVideoFPS: Double { get }
    var audioSampleRate: Int { get }
    var events: AsyncStream<LiveMultimodalEvent> { get }

    func connect(interactionMode: InteractionMode, speakAudio: Bool) async throws
    func sendAudioPCM16(_ pcmData: Data, sampleRate: Int) async
    func sendVideoFrame(_ jpegData: Data) async
    func sendText(_ text: String) async
    func sendToolResponse(callID: String, name: String, responseJSON: String) async
    func disconnect() async
}

private let liveLog = Logger(subsystem: "com.danslab.zeus", category: "live-multimodal")

// MARK: - Gemini Live WebSocket Backend (BidiGenerateContent)

public final class GeminiLiveMultimodalClient: LiveMultimodalBackend, @unchecked Sendable {
    public static let defaultWebSocketURL =
        "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"

    public let backendName: String
    public let maxVideoFPS: Double = 1.0
    public let audioSampleRate: Int = 16_000
    public let events: AsyncStream<LiveMultimodalEvent>

    private let continuation: AsyncStream<LiveMultimodalEvent>.Continuation
    private let apiKey: String
    private let model: String
    private let endpointURL: URL

    private let stateLock = NSLock()
    private var socketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var session: URLSession?

    public init(
        apiKey: String,
        model: String = "gemini-4-live",
        endpoint: String = GeminiLiveMultimodalClient.defaultWebSocketURL
    ) throws {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw ProviderClientError.missingAPIKey(.gemini)
        }
        guard let url = URL(string: endpoint),
              url.scheme?.lowercased() == "wss",
              url.host != nil else {
            throw ProviderClientError.invalidEndpoint("Gemini Live requires a wss:// endpoint.")
        }
        self.apiKey = trimmedKey
        let cleanModel = model.hasPrefix("models/") ? String(model.dropFirst(7)) : model
        self.model = cleanModel
        self.endpointURL = url
        self.backendName = "gemini-live:\(cleanModel)"

        var cont: AsyncStream<LiveMultimodalEvent>.Continuation!
        self.events = AsyncStream { c in cont = c }
        self.continuation = cont
    }

    public static func compactLivePrompt(interactionMode: InteractionMode) -> String {
        let modeNote = interactionMode == .guide
            ? "MODE GUIDE: NEVER click, type, drag or open apps; use draw/say only."
            : "MODE ACT: execute immediately with `act` as soon as the user's goal is clear."
        return """
        You are Zeus, a fast macOS voice & screen agent seeing live 1 fps video and hearing the user live.
        \(modeNote)
        Act fast with tools instead of talking unless the user asks a question. Never read coordinates aloud.
        Tools: act(lines) using semantic targets @"description" (e.g. click @"Search", type "text", press enter), find(target), draw(lines) with circle/box/ellipse/arrow/step/label/pen/marker/answer/erase/clear, check(question), say(text), clear().
        """
    }

    public static func toolDeclarations(interactionMode: InteractionMode) -> [[String: Any]] {
        var tools: [[String: Any]] = [
            [
                "name": "find",
                "description": "Locate a visible UI element by description; returns ref t1, t2...",
                "parameters": [
                    "type": "OBJECT",
                    "properties": ["target": ["type": "STRING"]],
                    "required": ["target"],
                ],
            ],
            [
                "name": "check",
                "description": "Verify frontmost app or element state quickly.",
                "parameters": [
                    "type": "OBJECT",
                    "properties": ["question": ["type": "STRING"]],
                    "required": ["question"],
                ],
            ],
            [
                "name": "draw",
                "description": "Draw click-through screen annotations (circle/box/ellipse/arrow/step/label/pen/marker/answer/erase/clear).",
                "parameters": [
                    "type": "OBJECT",
                    "properties": [
                        "lines": ["type": "ARRAY", "items": ["type": "STRING"]],
                    ],
                    "required": ["lines"],
                ],
            ],
            [
                "name": "say",
                "description": "Show a short banner/caption or answer.",
                "parameters": [
                    "type": "OBJECT",
                    "properties": ["text": ["type": "STRING"]],
                    "required": ["text"],
                ],
            ],
            [
                "name": "clear",
                "description": "Clear active overlay annotations.",
                "parameters": ["type": "OBJECT", "properties": [:]],
            ],
        ]
        if interactionMode == .act {
            tools.insert([
                "name": "act",
                "description": "Run desktop command lines (click @\"target\", double @\"target\", scroll @\"target\" 0 -5, type \"text\", press cmd+l, open \"App\").",
                "parameters": [
                    "type": "OBJECT",
                    "properties": [
                        "lines": ["type": "ARRAY", "items": ["type": "STRING"]],
                    ],
                    "required": ["lines"],
                ],
            ], at: 0)
        }
        return tools
    }

    public static func buildSetupPayload(
        model: String,
        interactionMode: InteractionMode,
        speakAudio: Bool
    ) -> [String: Any] {
        let clean = model.hasPrefix("models/") ? String(model.dropFirst(7)) : model
        return [
            "setup": [
                "model": "models/\(clean)",
                "generationConfig": [
                    "responseModalities": speakAudio ? ["AUDIO"] : ["TEXT"],
                    "mediaResolution": "MEDIA_RESOLUTION_LOW",
                ],
                "inputAudioTranscription": [:],
                "contextWindowCompression": [
                    "slidingWindow": [:],
                ],
                "sessionResumption": [:],
                "realtimeInputConfig": [
                    "automaticActivityDetection": [
                        "silenceDurationMs": 300,
                    ],
                ],
                "systemInstruction": [
                    "parts": [["text": compactLivePrompt(interactionMode: interactionMode)]],
                ],
                "tools": [
                    ["functionDeclarations": toolDeclarations(interactionMode: interactionMode)],
                ],
            ],
        ]
    }

    public static func buildAudioChunkPayload(_ pcm16Data: Data, sampleRate: Int = 16_000) -> [String: Any] {
        [
            "realtimeInput": [
                "audio": [
                    "mimeType": "audio/pcm;rate=\(sampleRate)",
                    "data": pcm16Data.base64EncodedString(),
                ],
            ],
        ]
    }

    public static func buildVideoFramePayload(_ jpegData: Data) -> [String: Any] {
        [
            "realtimeInput": [
                "video": [
                    "mimeType": "image/jpeg",
                    "data": jpegData.base64EncodedString(),
                ],
            ],
        ]
    }

    public static func buildToolResponsePayload(
        callID: String,
        name: String,
        responseObject: [String: Any]
    ) -> [String: Any] {
        [
            "toolResponse": [
                "functionResponses": [
                    [
                        "id": callID,
                        "name": name,
                        "response": responseObject,
                    ],
                ],
            ],
        ]
    }

    public static func parseServerMessage(data: Data) -> [LiveMultimodalEvent] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        var out: [LiveMultimodalEvent] = []
        if obj["setupComplete"] != nil {
            out.append(.connected(backend: "gemini-live"))
        }
        if let goAway = obj["goAway"] as? [String: Any] {
            let reason = (goAway["timeLeft"] as? String) ?? "goAway"
            out.append(.reconnecting(reason: "Gemini Live rotating session (\(reason))"))
        }
        if let cancelled = obj["toolCallCancellation"] as? [String: Any],
           let ids = cancelled["ids"] as? [String] {
            out.append(.toolCancelled(ids: ids))
        }
        if let toolCall = obj["toolCall"] as? [String: Any],
           let calls = toolCall["functionCalls"] as? [[String: Any]] {
            for call in calls {
                let id = (call["id"] as? String) ?? UUID().uuidString
                let name = (call["name"] as? String) ?? ""
                let args = (call["args"] as? [String: Any]) ?? [:]
                let argsJSON = (try? JSONSerialization.data(withJSONObject: args))
                    .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                let payload = LiveToolCallPayload(
                    id: id,
                    name: name,
                    lines: args["lines"] as? [String] ?? [],
                    target: args["target"] as? String,
                    question: args["question"] as? String,
                    text: args["text"] as? String,
                    argumentsJSON: argsJSON
                )
                out.append(.toolCall(payload))
            }
        }
        if let content = obj["serverContent"] as? [String: Any] {
            if (content["interrupted"] as? Bool) == true {
                out.append(.toolCancelled(ids: ["barge-in"]))
            }
            if let trans = content["inputTranscription"] as? [String: Any],
               let txt = trans["text"] as? String, !txt.isEmpty {
                out.append(.inputTranscript(txt))
            }
            if let modelTurn = content["modelTurn"] as? [String: Any],
               let parts = modelTurn["parts"] as? [[String: Any]] {
                for part in parts {
                    if let txt = part["text"] as? String, !txt.isEmpty {
                        out.append(.outputText(txt))
                    }
                    if let inline = part["inlineData"] as? [String: Any],
                       let b64 = inline["data"] as? String,
                       let audio = Data(base64Encoded: b64),
                       !audio.isEmpty {
                        out.append(.audioChunk(audio, sampleRate: 24_000))
                    }
                }
            }
        }
        return out
    }

    public func connect(interactionMode: InteractionMode, speakAudio: Bool) async throws {
        await disconnect()
        var req = URLRequest(url: endpointURL)
        req.timeoutInterval = 20
        req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")

        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = false
        let urlSession = URLSession(configuration: cfg)
        let task = urlSession.webSocketTask(with: req)
        task.resume()

        let setup = Self.buildSetupPayload(model: model, interactionMode: interactionMode, speakAudio: speakAudio)
        let data = try JSONSerialization.data(withJSONObject: setup)
        try await task.send(.string(String(decoding: data, as: UTF8.self)))

        stateLock.withLock {
            self.session = urlSession
            self.socketTask = task
            self.receiveTask = Task { [weak self] in
                await self?.receiveLoop(task: task)
            }
        }
    }

    public func sendAudioPCM16(_ pcmData: Data, sampleRate: Int) async {
        guard let task = currentSocket(), !pcmData.isEmpty else { return }
        await sendJSON(Self.buildAudioChunkPayload(pcmData, sampleRate: sampleRate), over: task)
    }

    public func sendVideoFrame(_ jpegData: Data) async {
        guard let task = currentSocket(), !jpegData.isEmpty else { return }
        await sendJSON(Self.buildVideoFramePayload(jpegData), over: task)
    }

    public func sendText(_ text: String) async {
        guard let task = currentSocket(), !text.isEmpty else { return }
        let payload: [String: Any] = [
            "clientContent": [
                "turns": [
                    ["role": "user", "parts": [["text": text]]],
                ],
                "turnComplete": true,
            ],
        ]
        await sendJSON(payload, over: task)
    }

    public func sendToolResponse(callID: String, name: String, responseJSON: String) async {
        guard let task = currentSocket() else { return }
        let obj = (try? JSONSerialization.jsonObject(with: Data(responseJSON.utf8)) as? [String: Any])
            ?? ["result": responseJSON]
        await sendJSON(Self.buildToolResponsePayload(callID: callID, name: name, responseObject: obj), over: task)
    }

    public func disconnect() async {
        let (task, rx, sess) = stateLock.withLock {
            let t = socketTask
            let r = receiveTask
            let s = session
            socketTask = nil
            receiveTask = nil
            session = nil
            return (t, r, s)
        }

        rx?.cancel()
        task?.cancel(with: .normalClosure, reason: nil)
        sess?.invalidateAndCancel()
    }

    private func currentSocket() -> URLSessionWebSocketTask? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return socketTask
    }

    private func sendJSON(_ obj: [String: Any], over task: URLSessionWebSocketTask) async {
        guard let data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        do {
            try await task.send(.string(String(decoding: data, as: UTF8.self)))
        } catch {
            liveLog.notice("Gemini Live send failed: \(error.localizedDescription)")
        }
    }

    private func receiveLoop(task: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            do {
                let message = try await task.receive()
                let data: Data
                switch message {
                case let .data(d): data = d
                case let .string(s): data = Data(s.utf8)
                @unknown default: continue
                }
                for event in Self.parseServerMessage(data: data) {
                    continuation.yield(event)
                }
            } catch {
                if !Task.isCancelled {
                    continuation.yield(.disconnected(reason: error.localizedDescription))
                }
                break
            }
        }
    }
}

// MARK: - OpenAI Realtime WebSocket Backend (gpt-realtime-2.1)

public final class OpenAIRealtimeMultimodalClient: LiveMultimodalBackend, @unchecked Sendable {
    public let backendName: String
    public let maxVideoFPS: Double = 0.75
    public let audioSampleRate: Int = 24_000
    public let keepImages: Int = 2
    public let events: AsyncStream<LiveMultimodalEvent>

    private let continuation: AsyncStream<LiveMultimodalEvent>.Continuation
    private let apiKey: String
    private let model: String
    private let endpointURL: URL

    private let stateLock = NSLock()
    private var socketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var session: URLSession?
    private var sentImageIDs: [String] = []

    public init(
        apiKey: String,
        model: String = "gpt-realtime-2.1",
        baseURL: String = "https://api.openai.com/v1"
    ) throws {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw ProviderClientError.missingAPIKey(.openai)
        }
        let cleanBase = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        guard cleanBase.lowercased().hasPrefix("https://"),
              var comps = URLComponents(string: cleanBase.replacingOccurrences(of: "https://", with: "wss://") + "/realtime") else {
            throw ProviderClientError.invalidEndpoint("OpenAI Realtime requires an https:// base URL.")
        }
        comps.queryItems = [URLQueryItem(name: "model", value: model)]
        guard let url = comps.url, url.host != nil else {
            throw ProviderClientError.invalidEndpoint("Invalid OpenAI Realtime URL.")
        }
        self.apiKey = trimmedKey
        self.model = model
        self.endpointURL = url
        self.backendName = "openai-realtime:\(model)"

        var cont: AsyncStream<LiveMultimodalEvent>.Continuation!
        self.events = AsyncStream { c in cont = c }
        self.continuation = cont
    }

    public static func buildSessionUpdatePayload(
        interactionMode: InteractionMode,
        speakAudio: Bool,
        silenceMs: Int = 300
    ) -> [String: Any] {
        var tools: [[String: Any]] = [
            [
                "type": "function",
                "name": "find",
                "description": "Locate a visible UI element by description; returns ref t1, t2...",
                "parameters": [
                    "type": "object",
                    "properties": ["target": ["type": "string"]],
                    "required": ["target"],
                ],
            ],
            [
                "type": "function",
                "name": "draw",
                "description": "Draw click-through screen overlays.",
                "parameters": [
                    "type": "object",
                    "properties": ["lines": ["type": "array", "items": ["type": "string"]]],
                    "required": ["lines"],
                ],
            ],
            [
                "type": "function",
                "name": "check",
                "description": "Check screen/app state quickly.",
                "parameters": [
                    "type": "object",
                    "properties": ["question": ["type": "string"]],
                    "required": ["question"],
                ],
            ],
            [
                "type": "function",
                "name": "say",
                "description": "Show short text banner.",
                "parameters": [
                    "type": "object",
                    "properties": ["text": ["type": "string"]],
                    "required": ["text"],
                ],
            ],
            [
                "type": "function",
                "name": "clear",
                "description": "Clear screen overlays.",
                "parameters": ["type": "object", "properties": [:]],
            ],
        ]
        if interactionMode == .act {
            tools.insert([
                "type": "function",
                "name": "act",
                "description": "Run desktop command lines using @\"target\" semantic refs.",
                "parameters": [
                    "type": "object",
                    "properties": ["lines": ["type": "array", "items": ["type": "string"]]],
                    "required": ["lines"],
                ],
            ], at: 0)
        }

        return [
            "type": "session.update",
            "session": [
                "type": "realtime",
                "instructions": GeminiLiveMultimodalClient.compactLivePrompt(interactionMode: interactionMode),
                "output_modalities": speakAudio ? ["audio", "text"] : ["text"],
                "audio": [
                    "input": [
                        "format": ["type": "audio/pcm", "rate": 24_000],
                        "transcription": ["model": "gpt-4o-mini-transcribe"],
                        "turn_detection": [
                            "type": "server_vad",
                            "silence_duration_ms": silenceMs,
                            "create_response": true,
                            "interrupt_response": true,
                        ],
                    ],
                ],
                "tools": tools,
            ],
        ]
    }

    public static func buildImageItemPayload(_ jpegData: Data, itemID: String) -> [String: Any] {
        let dataURL = "data:image/jpeg;base64,\(jpegData.base64EncodedString())"
        return [
            "type": "conversation.item.create",
            "item": [
                "id": itemID,
                "type": "message",
                "role": "user",
                "content": [
                    ["type": "input_image", "image_url": dataURL, "detail": "low"],
                ],
            ],
        ]
    }

    public static func buildDeleteItemPayload(itemID: String) -> [String: Any] {
        [
            "type": "conversation.item.delete",
            "item_id": itemID,
        ]
    }

    public static func buildFunctionCallOutputPayload(callID: String, outputJSON: String) -> [String: Any] {
        [
            "type": "conversation.item.create",
            "item": [
                "type": "function_call_output",
                "call_id": callID,
                "output": outputJSON,
            ],
        ]
    }

    public static func parseServerEvent(data: Data) -> [LiveMultimodalEvent] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else {
            return []
        }
        switch type {
        case "session.created":
            return [.connected(backend: "openai-realtime")]
        case "input_audio_buffer.speech_started":
            return [.toolCancelled(ids: ["barge-in"])]
        case "conversation.item.input_audio_transcription.completed":
            if let transcript = obj["transcript"] as? String, !transcript.isEmpty {
                return [.inputTranscript(transcript)]
            }
            return []
        case "response.output_text.delta", "response.text.delta":
            if let delta = obj["delta"] as? String, !delta.isEmpty {
                return [.outputText(delta)]
            }
            return []
        case "response.output_audio.delta", "response.audio.delta":
            if let b64 = obj["delta"] as? String,
               let pcm = Data(base64Encoded: b64),
               !pcm.isEmpty {
                return [.audioChunk(pcm, sampleRate: 24_000)]
            }
            return []
        case "response.output_item.done":
            if let item = obj["item"] as? [String: Any],
               (item["type"] as? String) == "function_call",
               let name = item["name"] as? String {
                let callID = (item["call_id"] as? String) ?? UUID().uuidString
                let rawArgs = (item["arguments"] as? String) ?? "{}"
                let args = (try? JSONSerialization.jsonObject(with: Data(rawArgs.utf8)) as? [String: Any]) ?? [:]
                return [
                    .toolCall(LiveToolCallPayload(
                        id: callID,
                        name: name,
                        lines: args["lines"] as? [String] ?? [],
                        target: args["target"] as? String,
                        question: args["question"] as? String,
                        text: args["text"] as? String,
                        argumentsJSON: rawArgs
                    )),
                ]
            }
            return []
        case "error":
            let msg = ((obj["error"] as? [String: Any])?["message"] as? String) ?? "Realtime error"
            return [.reconnecting(reason: msg)]
        default:
            return []
        }
    }

    public func connect(interactionMode: InteractionMode, speakAudio: Bool) async throws {
        await disconnect()
        var req = URLRequest(url: endpointURL)
        req.timeoutInterval = 20
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = false
        let urlSession = URLSession(configuration: cfg)
        let task = urlSession.webSocketTask(with: req)
        task.resume()

        let update = Self.buildSessionUpdatePayload(interactionMode: interactionMode, speakAudio: speakAudio)
        let data = try JSONSerialization.data(withJSONObject: update)
        try await task.send(.string(String(decoding: data, as: UTF8.self)))

        stateLock.withLock {
            self.session = urlSession
            self.socketTask = task
            self.sentImageIDs.removeAll()
            self.receiveTask = Task { [weak self] in
                await self?.receiveLoop(task: task)
            }
        }
    }

    public func sendAudioPCM16(_ pcmData: Data, sampleRate: Int) async {
        guard let task = currentSocket(), !pcmData.isEmpty else { return }
        let payload: [String: Any] = [
            "type": "input_audio_buffer.append",
            "audio": pcmData.base64EncodedString(),
        ]
        await sendJSON(payload, over: task)
    }

    public func sendVideoFrame(_ jpegData: Data) async {
        guard let task = currentSocket(), !jpegData.isEmpty else { return }
        let newID = "zeus-frame-\(UUID().uuidString.prefix(12))"
        let evicted: [String] = stateLock.withLock {
            sentImageIDs.append(newID)
            var drop: [String] = []
            while sentImageIDs.count > keepImages {
                drop.append(sentImageIDs.removeFirst())
            }
            return drop
        }

        for oldID in evicted {
            await sendJSON(Self.buildDeleteItemPayload(itemID: oldID), over: task)
        }
        await sendJSON(Self.buildImageItemPayload(jpegData, itemID: newID), over: task)
    }

    public func sendText(_ text: String) async {
        guard let task = currentSocket(), !text.isEmpty else { return }
        await sendJSON([
            "type": "conversation.item.create",
            "item": [
                "type": "message",
                "role": "user",
                "content": [["type": "input_text", "text": text]],
            ],
        ], over: task)
        await sendJSON(["type": "response.create"], over: task)
    }

    public func sendToolResponse(callID: String, name: String, responseJSON: String) async {
        guard let task = currentSocket() else { return }
        await sendJSON(Self.buildFunctionCallOutputPayload(callID: callID, outputJSON: responseJSON), over: task)
        await sendJSON(["type": "response.create"], over: task)
    }

    public func disconnect() async {
        let (task, rx, sess) = stateLock.withLock {
            let t = socketTask
            let r = receiveTask
            let s = session
            socketTask = nil
            receiveTask = nil
            session = nil
            sentImageIDs.removeAll()
            return (t, r, s)
        }

        rx?.cancel()
        task?.cancel(with: .normalClosure, reason: nil)
        sess?.invalidateAndCancel()
    }

    private func currentSocket() -> URLSessionWebSocketTask? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return socketTask
    }

    private func sendJSON(_ obj: [String: Any], over task: URLSessionWebSocketTask) async {
        guard let data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        do {
            try await task.send(.string(String(decoding: data, as: UTF8.self)))
        } catch {
            liveLog.notice("OpenAI Realtime send failed: \(error.localizedDescription)")
        }
    }

    private func receiveLoop(task: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            do {
                let message = try await task.receive()
                let data: Data
                switch message {
                case let .data(d): data = d
                case let .string(s): data = Data(s.utf8)
                @unknown default: continue
                }
                for event in Self.parseServerEvent(data: data) {
                    continuation.yield(event)
                }
            } catch {
                if !Task.isCancelled {
                    continuation.yield(.disconnected(reason: error.localizedDescription))
                }
                break
            }
        }
    }
}

// MARK: - Motion-Gated Video Frame Pacer

/// Skips duplicate live-video frames when the screen has barely changed,
/// sending only motion deltas plus a periodic heartbeat to save video tokens.
public struct VideoMotionGate: Sendable, Equatable {
    public let motionThreshold: Double
    public let heartbeatIntervalSeconds: Double
    public private(set) var framesSent: Int = 0
    public private(set) var framesSkipped: Int = 0
    private var lastSentThumbnail: [UInt8]?
    private var lastSentAt: ContinuousClock.Instant?

    public init(motionThreshold: Double = 0.015, heartbeatIntervalSeconds: Double = 10.0) {
        self.motionThreshold = max(0, motionThreshold)
        self.heartbeatIntervalSeconds = max(1.0, heartbeatIntervalSeconds)
    }

    public var savingsFraction: Double {
        let total = framesSent + framesSkipped
        guard total > 0 else { return 0 }
        return Double(framesSkipped) / Double(total)
    }

    public mutating func shouldSend(
        thumbnail16x16: [UInt8],
        now: ContinuousClock.Instant = .now
    ) -> Bool {
        guard let prev = lastSentThumbnail,
              let lastAt = lastSentAt,
              prev.count == thumbnail16x16.count,
              !prev.isEmpty else {
            lastSentThumbnail = thumbnail16x16
            lastSentAt = now
            framesSent += 1
            return true
        }
        let elapsedSec = Double(lastAt.duration(to: now).components.seconds)
            + Double(lastAt.duration(to: now).components.attoseconds) / 1e18
        if elapsedSec >= heartbeatIntervalSeconds {
            lastSentThumbnail = thumbnail16x16
            lastSentAt = now
            framesSent += 1
            return true
        }
        var sumDiff = 0
        for i in 0..<prev.count {
            sumDiff += abs(Int(thumbnail16x16[i]) - Int(prev[i]))
        }
        let mad = Double(sumDiff) / (Double(prev.count) * 255.0)
        if mad >= motionThreshold {
            lastSentThumbnail = thumbnail16x16
            lastSentAt = now
            framesSent += 1
            return true
        }
        framesSkipped += 1
        return false
    }
}

// MARK: - Full-Duplex Multimodal Session Coordinator

public actor LiveMultimodalCoordinator {
    private let backend: LiveMultimodalBackend
    private let capturer: ScreenCapturing
    private let inputDriver: DesktopInputDriver
    private var config: ZeusConfig
    private let onTranscript: @Sendable (String) -> Void
    private let onCaption: @Sendable (String) -> Void
    private let onAnnotate: @Sendable (ScreenAnnotation) -> Void
    private let onClearAnnotations: @Sendable () -> Void
    private let onInkCommand: @Sendable (InkCommand) -> Void
    private let onActionLog: @Sendable (String) -> Void
    private let onAudioChunk: @Sendable (Data, Int) -> Void
    private let onBargeIn: @Sendable () -> Void

    private var eventLoopTask: Task<Void, Never>?
    private var videoPumpTask: Task<Void, Never>?
    private var refCounter = 0
    private var resolvedRefs: [String: ResolvedSemanticTarget] = [:]
    private var motionGate = VideoMotionGate()
    private var isStopped = false

    public init(
        backend: LiveMultimodalBackend,
        capturer: ScreenCapturing,
        inputDriver: DesktopInputDriver,
        config: ZeusConfig,
        onTranscript: @escaping @Sendable (String) -> Void = { _ in },
        onCaption: @escaping @Sendable (String) -> Void = { _ in },
        onAnnotate: @escaping @Sendable (ScreenAnnotation) -> Void = { _ in },
        onClearAnnotations: @escaping @Sendable () -> Void = {},
        onInkCommand: @escaping @Sendable (InkCommand) -> Void = { _ in },
        onActionLog: @escaping @Sendable (String) -> Void = { _ in },
        onAudioChunk: @escaping @Sendable (Data, Int) -> Void = { _, _ in },
        onBargeIn: @escaping @Sendable () -> Void = {}
    ) {
        self.backend = backend
        self.capturer = capturer
        self.inputDriver = inputDriver
        self.config = config
        self.onTranscript = onTranscript
        self.onCaption = onCaption
        self.onAnnotate = onAnnotate
        self.onClearAnnotations = onClearAnnotations
        self.onInkCommand = onInkCommand
        self.onActionLog = onActionLog
        self.onAudioChunk = onAudioChunk
        self.onBargeIn = onBargeIn
    }

    public func start() async throws {
        isStopped = false
        motionGate = VideoMotionGate()
        try await backend.connect(
            interactionMode: config.interactionMode,
            speakAudio: config.voiceSpeakBackEnabled
        )
        let stream = backend.events
        eventLoopTask = Task {
            for await event in stream {
                await self.handle(event)
            }
        }
        let intervalMs = Int(max(500.0, 1000.0 / max(0.25, backend.maxVideoFPS)).rounded())
        videoPumpTask = Task {
            var pacer = VideoPumpPacer(targetIntervalMs: intervalMs)
            while !Task.isCancelled {
                let started = ContinuousClock.now
                if let frame = try? await capturer.capture(
                    maxDimension: 960,
                    blackoutBundleIDs: config.privacyBlackoutBundleIDs,
                    incognitoShieldEnabled: config.incognitoShieldEnabled
                ) {
                    if self.shouldSendVideoFrame(thumbnail16x16: frame.thumbnail16x16) {
                        let jpeg = CoordinateGridOverlay.jpegData(for: frame, drawGrid: false)
                        await backend.sendVideoFrame(jpeg)
                    }
                }
                let elapsedMs = started.elapsedMilliseconds
                if pacer.record(elapsedMs: elapsedMs) {
                    onActionLog("Video pump behind: the model has fallen too far behind the video (\(pacer.consecutiveBehind) frames).")
                }
                try? await Task.sleep(for: .milliseconds(pacer.remainingDelayMs(elapsedMs: elapsedMs)))
            }
        }
        onActionLog("Duplex live session connected (\(backend.backendName))")
    }

    public func stop() async {
        isStopped = true
        videoPumpTask?.cancel()
        eventLoopTask?.cancel()
        videoPumpTask = nil
        eventLoopTask = nil
        resolvedRefs.removeAll()
        await backend.disconnect()
    }

    public func videoPumpStats() -> (sent: Int, skipped: Int, savingsPercent: Double) {
        (motionGate.framesSent, motionGate.framesSkipped, motionGate.savingsFraction * 100.0)
    }

    private func shouldSendVideoFrame(thumbnail16x16: [UInt8]) -> Bool {
        motionGate.shouldSend(thumbnail16x16: thumbnail16x16)
    }

    public func pushAudioPCM16(_ pcmData: Data, sampleRate: Int) async {
        guard !isStopped else { return }
        await backend.sendAudioPCM16(pcmData, sampleRate: sampleRate)
    }

    private func handle(_ event: LiveMultimodalEvent) async {
        switch event {
        case let .connected(name):
            onActionLog("Live socket ready: \(name)")
        case let .inputTranscript(text):
            onBargeIn()
            onTranscript(text)
            let norm = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if ["stop", "cancel", "halt", "abort", "stop it", "never mind"].contains(norm) {
                isStopped = true
                await inputDriver.releaseAllHeld()
                onActionLog("Stopped live duplex session on voice command.")
                await stop()
            }
        case let .outputText(text):
            onCaption(text)
        case let .toolCancelled(ids):
            if ids.contains("barge-in") {
                onBargeIn()
            }
            onActionLog("Cancelled live tool call(s): \(ids.joined(separator: ", "))")
        case let .toolCall(call):
            await executeLiveToolCall(call)
        case let .audioChunk(data, sampleRate):
            if config.voiceSpeakBackEnabled {
                onAudioChunk(data, sampleRate)
            }
        case let .reconnecting(reason), let .disconnected(reason):
            onActionLog(reason)
        }
    }

    private func executeLiveToolCall(_ call: LiveToolCallPayload) async {
        let frame = try? await capturer.capture(
            maxDimension: 960,
            blackoutBundleIDs: config.privacyBlackoutBundleIDs,
            incognitoShieldEnabled: config.incognitoShieldEnabled
        )
        let geom = frame?.geometry ?? ScreenCaptureKitDriver.currentPrimaryGeometry()
        let ax = AccessibilityInspector.captureSnapshot(geometry: geom)

        switch call.name.lowercased() {
        case "find":
            let target = (call.target ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if let hit = await resolveTargetQuery(target, frame: frame, geometry: geom, axElements: ax.elements) {
                refCounter += 1
                let ref = "t\(refCounter)"
                resolvedRefs[ref] = hit
                let payload = """
                {"found":true,"ref":"\(ref)","x":\(Int(hit.logicalPoint.x)),"y":\(Int(hit.logicalPoint.y)),"via":"\(hit.via)"}
                """
                await backend.sendToolResponse(callID: call.id, name: call.name, responseJSON: payload)
            } else {
                await backend.sendToolResponse(callID: call.id, name: call.name, responseJSON: #"{"found":false}"#)
            }

        case "check":
            let summary = "frontmost=\(ax.windowContext.frontmostAppName), focused=\(ax.windowContext.focusedRole), elements=\(ax.elements.count)"
            await backend.sendToolResponse(callID: call.id, name: call.name, responseJSON: #"{"state":"\#(summary)"}"#)

        case "say":
            if let txt = call.text, !txt.isEmpty {
                onCaption(txt)
            }
            await backend.sendToolResponse(callID: call.id, name: call.name, responseJSON: #"{"ok":true}"#)

        case "clear":
            onClearAnnotations()
            await backend.sendToolResponse(callID: call.id, name: call.name, responseJSON: #"{"ok":true}"#)

        case "draw":
            var placed = 0
            for rawLine in call.lines {
                guard let action = StreamCommandParser.parse(line: rawLine) else { continue }
                if case let .annotate(target, style, label, _, toTarget, colorHex, stepNum, points, options) = action {
                    let pt = await resolveActionPoint(target, frame: frame, geometry: geom, axElements: ax.elements)
                    let endPt: CGPoint?
                    if let toTarget {
                        endPt = await resolveActionPoint(toTarget, frame: frame, geometry: geom, axElements: ax.elements)
                    } else {
                        endPt = nil
                    }
                    if let pt {
                        let resolvedPts = try? points?.map { spec -> [Double] in
                            let r = try CoordinateNormalizer.resolve(point: spec, geometry: geom)
                            return [r.logicalX, r.logicalY]
                        }
                        let ann = ScreenAnnotation(
                            style: style,
                            logicalX: pt.x,
                            logicalY: pt.y,
                            endLogicalX: endPt.map { Double($0.x) },
                            endLogicalY: endPt.map { Double($0.y) },
                            points: resolvedPts,
                            stepNumber: stepNum,
                            label: label,
                            colorHex: colorHex ?? "#F5B82E",
                            annotationID: options?.annotationID,
                            keep: options?.keep ?? false,
                            iconName: options?.iconName,
                            lineWidth: options?.lineWidth,
                            straight: options?.straight ?? false
                        )
                        onAnnotate(ann)
                        placed += 1
                    }
                } else if case .clearAnnotations = action {
                    onClearAnnotations()
                } else if case let .ink(command) = action {
                    onInkCommand(command)
                }
            }
            await backend.sendToolResponse(callID: call.id, name: call.name, responseJSON: #"{"drawn":\#(placed)}"#)

        case "act":
            var executed = 0
            for rawLine in call.lines {
                guard !isStopped, let action = StreamCommandParser.parse(line: rawLine) else { continue }
                let label = action.primaryTarget?.queryText
                let verdict = SafetyGate.evaluate(
                    action: action,
                    context: ax.windowContext,
                    interactionMode: config.interactionMode,
                    reviewMode: config.reviewMode,
                    resolvedTargetLabel: label
                )
                guard case .allow = verdict else {
                    await backend.sendToolResponse(
                        callID: call.id,
                        name: call.name,
                        responseJSON: #"{"ok":false,"blocked":true,"executed":\#(executed)}"#
                    )
                    return
                }
                do {
                    if let pt = action.primaryTarget {
                        guard let resolved = await resolveActionPoint(pt, frame: frame, geometry: geom, axElements: ax.elements) else {
                            continue
                        }
                        switch action {
                        case let .click(_, button, clicks):
                            try await inputDriver.click(at: resolved, button: button, clicks: clicks)
                        case .doubleClick:
                            try await inputDriver.click(at: resolved, button: .left, clicks: 2)
                        case .rightClick:
                            try await inputDriver.click(at: resolved, button: .right, clicks: 1)
                        case .move:
                            try await inputDriver.move(to: resolved)
                        case let .scroll(_, dx, dy):
                            try await inputDriver.scroll(at: resolved, deltaX: dx, deltaY: dy)
                        default:
                            break
                        }
                    } else {
                        switch action {
                        case let .typeText(text, submit):
                            try await inputDriver.typeText(text, submit: submit)
                        case let .hotkey(keys):
                            try await inputDriver.hotkey(keys)
                        case let .scroll(_, dx, dy):
                            try await inputDriver.scroll(at: nil, deltaX: dx, deltaY: dy)
                        case let .openApp(name):
                            try await inputDriver.openApp(name)
                        case let .openURL(url):
                            try await inputDriver.openURL(url)
                        case let .spotlight(query):
                            try await inputDriver.spotlight(query)
                        case let .paste(text):
                            try await inputDriver.pasteText(text)
                        case .releaseAll:
                            await inputDriver.releaseAllHeld()
                        case .hangup:
                            onActionLog("Live hangup requested")
                        case let .glideScroll(direction, speed):
                            onActionLog("Glide scroll \(direction) (\(speed))")
                        case .openNotificationCenter:
                            if config.reviewMode != .dryRun {
                                _ = AccessibilityInspector.openNotificationCenter()
                            }
                        case let .ink(command):
                            onInkCommand(command)
                        default:
                            break
                        }
                    }
                    executed += 1
                    onActionLog("Live act: \(action.summary)")
                } catch {
                    onActionLog("Live act error: \(error.localizedDescription)")
                    break
                }
            }
            await backend.sendToolResponse(callID: call.id, name: call.name, responseJSON: #"{"ok":true,"executed":\#(executed)}"#)

        default:
            await backend.sendToolResponse(callID: call.id, name: call.name, responseJSON: #"{"ok":false,"error":"unknown_tool"}"#)
        }
    }

    private func resolveActionPoint(
        _ target: ActionTarget,
        frame: CapturedFrame?,
        geometry: DisplayGeometry,
        axElements: [UIElementSummary]
    ) async -> CGPoint? {
        switch target {
        case let .point(spec):
            return (try? CoordinateNormalizer.resolve(point: spec, geometry: geometry)).map { CGPoint(x: $0.logicalX, y: $0.logicalY) }
        case let .box(box):
            return (try? CoordinateNormalizer.resolveBoxRect(box, geometry: geometry)).map { CGPoint(x: $0.centerLogicalX, y: $0.centerLogicalY) }
        case let .elementID(id):
            return AccessibilityInspector.resolveElementID(id, in: axElements).map { CGPoint(x: $0.logicalCenterX, y: $0.logicalCenterY) }
        case let .query(q):
            let clean = q.hasPrefix("@") ? String(q.dropFirst()) : q
            if let refHit = resolvedRefs[clean] {
                return refHit.logicalPoint
            }
            return (await resolveTargetQuery(q, frame: frame, geometry: geometry, axElements: axElements))?.logicalPoint
        }
    }

    private func resolveTargetQuery(
        _ query: String,
        frame: CapturedFrame?,
        geometry: DisplayGeometry,
        axElements: [UIElementSummary]
    ) async -> ResolvedSemanticTarget? {
        if let hit = SemanticTargetResolver.resolveAX(query: query, in: axElements) {
            return hit
        }
        if let cg = frame?.cgImage,
           let items = try? await VisionOCREngine.recognizeText(in: cg, geometry: geometry),
           let ocrHit = SemanticTargetResolver.resolveOCR(query: query, in: items) {
            return ocrHit
        }
        return nil
    }
}
