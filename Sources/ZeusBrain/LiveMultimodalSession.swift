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
    case turnComplete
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
    public let maxVideoFPS: Double = 2.0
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

    /// Gemini Live WebSocket (`BidiGenerateContent`) only accepts live-capable models.
    /// Non-live model IDs like `gemini-2.5-flash` are rejected with close code 1008.
    public static func resolvedLiveModel(for configuredModel: String) -> String {
        let trimmed = configuredModel.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.lowercased().contains("live") ? trimmed : "gemini-4-live"
    }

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

    public static func compactLivePrompt(interactionMode: InteractionMode, maxVideoFPS: Double = 1.0) -> String {
        let modeNote = interactionMode == .guide
            ? "MODE GUIDE: NEVER click, type, drag or open apps; use draw/say only."
            : "MODE ACT: execute immediately with `act` as soon as the user's goal is clear."
        let fpsLabel = maxVideoFPS >= 2.0 ? "2" : "1"
        return """
        You are Zeus, a fast macOS voice & screen agent seeing live motion-gated video (up to \(fpsLabel) fps) and hearing the user live.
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

    public static func formatCloseReason(
        code: URLSessionWebSocketTask.CloseCode,
        reasonData: Data?,
        fallbackError: Error
    ) -> String {
        if code != .invalid && code.rawValue > 0 {
            if let reasonData,
               let decoded = String(data: reasonData, encoding: .utf8)?
                   .trimmingCharacters(in: .whitespacesAndNewlines),
               !decoded.isEmpty {
                return "WebSocket closed (code=\(code.rawValue)): \(decoded)"
            }
            return "WebSocket closed (code=\(code.rawValue)): \(fallbackError.localizedDescription)"
        }
        return fallbackError.localizedDescription
    }

    public static func buildSetupPayload(
        model: String,
        interactionMode: InteractionMode,
        speakAudio: Bool
    ) -> [String: Any] {
        let _ = speakAudio
        let clean = model.hasPrefix("models/") ? String(model.dropFirst(7)) : model
        return [
            "setup": [
                "model": "models/\(clean)",
                "generationConfig": [
                    "responseModalities": ["AUDIO"],
                    "mediaResolution": "MEDIA_RESOLUTION_LOW",
                ],
                "inputAudioTranscription": [:],
                "outputAudioTranscription": [:],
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
                    "parts": [["text": compactLivePrompt(interactionMode: interactionMode, maxVideoFPS: 2.0)]],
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
            if let outTrans = content["outputTranscription"] as? [String: Any],
               let txt = outTrans["text"] as? String, !txt.isEmpty {
                out.append(.outputText(txt))
            }
            if (content["turnComplete"] as? Bool) == true {
                out.append(.turnComplete)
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
        do {
            try await withTaskCancellationHandler {
                try await task.send(.string(String(decoding: data, as: UTF8.self)))
            } onCancel: {
                task.cancel(with: .goingAway, reason: nil)
                urlSession.invalidateAndCancel()
            }
            try Task.checkCancellation()
        } catch {
            task.cancel(with: .goingAway, reason: nil)
            urlSession.invalidateAndCancel()
            throw error
        }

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
                    continuation.yield(.disconnected(reason: Self.formatCloseReason(
                        code: task.closeCode,
                        reasonData: task.closeReason,
                        fallbackError: error
                    )))
                }
                break
            }
        }
    }
}

// MARK: - OpenAI Realtime WebSocket Backend (gpt-realtime-2.1)

public final class OpenAIRealtimeMultimodalClient: LiveMultimodalBackend, @unchecked Sendable {
    public let backendName: String
    public let maxVideoFPS: Double = 1.0
    public let audioSampleRate: Int = 24_000
    public let keepImages: Int = 3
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
                "instructions": GeminiLiveMultimodalClient.compactLivePrompt(interactionMode: interactionMode, maxVideoFPS: 1.0),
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
        case "response.output_audio_transcript.done", "response.audio_transcript.done":
            guard let text = obj["transcript"] as? String, !text.isEmpty else { return [] }
            return [.outputText(text)]
        case "response.output_audio_transcript.delta", "response.audio_transcript.delta",
             "response.output_text.delta", "response.text.delta":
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
        case "response.done":
            return [.turnComplete]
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
        do {
            try await withTaskCancellationHandler {
                try await task.send(.string(String(decoding: data, as: UTF8.self)))
            } onCancel: {
                task.cancel(with: .goingAway, reason: nil)
                urlSession.invalidateAndCancel()
            }
            try Task.checkCancellation()
        } catch {
            task.cancel(with: .goingAway, reason: nil)
            urlSession.invalidateAndCancel()
            throw error
        }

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
        var streamedCaptions = Set<String>()
        while !Task.isCancelled {
            do {
                let message = try await task.receive()
                let data: Data
                switch message {
                case let .data(d): data = d
                case let .string(s): data = Data(s.utf8)
                @unknown default: continue
                }
                // The final event repeats text already delivered by deltas.
                if let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let type = payload["type"] as? String, type.contains("audio_transcript") {
                    let id = payload["item_id"] as? String ?? "current"
                    if type.hasSuffix(".delta"), let delta = payload["delta"] as? String, !delta.isEmpty {
                        streamedCaptions.insert(id)
                    } else if type.hasSuffix(".done"), streamedCaptions.remove(id) != nil {
                        continue
                    }
                }
                for event in Self.parseServerEvent(data: data) {
                    continuation.yield(event)
                }
            } catch {
                if !Task.isCancelled {
                    continuation.yield(.disconnected(reason: GeminiLiveMultimodalClient.formatCloseReason(
                        code: task.closeCode,
                        reasonData: task.closeReason,
                        fallbackError: error
                    )))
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
    private let onBanner: (@Sendable (String) -> Void)?
    private let onAnnotate: @Sendable (ScreenAnnotation) -> Void
    private let onClearAnnotations: @Sendable () -> Void
    private let onInkCommand: @Sendable (InkCommand) -> Void
    private let onActionLog: @Sendable (String) -> Void
    private let onAudioChunk: @Sendable (Data, Int) -> Void
    private let onBargeIn: @Sendable () -> Void

    private let snapshotProvider: @Sendable (DisplayGeometry) -> AccessibilitySnapshot
    private let closeButtonInspector: @Sendable (CGPoint) -> String?
    private let windowsInSight: @Sendable () -> [WindowContextSnapshot]
    private let taskArbiter: ConcurrentTaskArbiter?
    private let auditLogger: AuditLogger?
    private let onConfirmationRequest: (@Sendable (DesktopAction, String) async -> Bool)?
    private let onHangup: (@Sendable () -> Void)?
    private let onGlideScroll: (@Sendable (String, Double) -> Void)?
    private let onTurnComplete: (@Sendable () -> Void)?
    private let onDisconnect: (@Sendable (String) -> Void)?
    private let onActingStateChanged: (@Sendable (Bool) -> Void)?
    private let sessionID = UUID().uuidString
    private var pendingTools: [LiveToolCallPayload] = []
    private var activeToolTask: Task<Void, Never>?
    private var activeToolCallID: String?
    private var toolGeneration = 0
    private var actStateGeneration: UInt64 = 0
    private var isExecutingActTool = false
    private var eventLoopTask: Task<Void, Never>?
    private var videoPumpTask: Task<Void, Never>?
    private var refCounter = 0
    private var resolvedRefs: [String: ResolvedSemanticTarget] = [:]
    private var motionGate = VideoMotionGate(heartbeatIntervalSeconds: .infinity)
    private var hasStopped = false
    /// Set by `requestStop()` without waiting for the actor, so a kill switch takes effect at
    /// the next check instead of after `stop()` has been scheduled.
    private nonisolated let stopRequested = OSAllocatedUnfairLock(initialState: false)
    private var isStopped: Bool { hasStopped || stopRequested.withLock { $0 } }

    public init(
        backend: LiveMultimodalBackend,
        capturer: ScreenCapturing,
        inputDriver: DesktopInputDriver,
        config: ZeusConfig,
        onTranscript: @escaping @Sendable (String) -> Void = { _ in },
        onCaption: @escaping @Sendable (String) -> Void = { _ in },
        onBanner: (@Sendable (String) -> Void)? = nil,
        onAnnotate: @escaping @Sendable (ScreenAnnotation) -> Void = { _ in },
        onClearAnnotations: @escaping @Sendable () -> Void = {},
        onInkCommand: @escaping @Sendable (InkCommand) -> Void = { _ in },
        onActionLog: @escaping @Sendable (String) -> Void = { _ in },
        onAudioChunk: @escaping @Sendable (Data, Int) -> Void = { _, _ in },
        onBargeIn: @escaping @Sendable () -> Void = {},
        snapshotProvider: @escaping @Sendable (DisplayGeometry) -> AccessibilitySnapshot = {
            AccessibilityInspector.captureSnapshot(geometry: $0)
        },
        closeButtonInspector: (@Sendable (CGPoint) -> String?)? = nil,
        windowsInSight: (@Sendable () -> [WindowContextSnapshot])? = nil,
        taskArbiter: ConcurrentTaskArbiter? = nil,
        auditLogger: AuditLogger? = nil,
        onConfirmationRequest: (@Sendable (DesktopAction, String) async -> Bool)? = nil,
        onHangup: (@Sendable () -> Void)? = nil,
        onGlideScroll: (@Sendable (String, Double) -> Void)? = nil,
        onTurnComplete: (@Sendable () -> Void)? = nil,
        onDisconnect: (@Sendable (String) -> Void)? = nil,
        onActingStateChanged: (@Sendable (Bool) -> Void)? = nil
    ) {
        self.backend = backend
        self.capturer = capturer
        self.inputDriver = inputDriver
        self.config = config
        self.onTranscript = onTranscript
        self.onCaption = onCaption
        self.onBanner = onBanner
        self.onAnnotate = onAnnotate
        self.onClearAnnotations = onClearAnnotations
        self.onInkCommand = onInkCommand
        self.onActionLog = onActionLog
        self.onAudioChunk = onAudioChunk
        self.onBargeIn = onBargeIn
        self.snapshotProvider = snapshotProvider
        let synthetic = capturer is SyntheticScreenCapture || inputDriver is DryRunInputDriver
        self.windowsInSight = windowsInSight ?? { synthetic ? [] : WindowOwner.windowsInSight() }
        self.closeButtonInspector = closeButtonInspector ?? { point in
            guard !synthetic else { return nil }
            return AccessibilityInspector.closeButtonSubroleAt(logicalPoint: point)
                ?? AccessibilityInspector.actionLabelAt(logicalPoint: point)
        }
        self.taskArbiter = taskArbiter
        self.auditLogger = auditLogger
        self.onConfirmationRequest = onConfirmationRequest
        self.onHangup = onHangup
        self.onGlideScroll = onGlideScroll
        self.onTurnComplete = onTurnComplete
        self.onDisconnect = onDisconnect
        self.onActingStateChanged = onActingStateChanged
    }

    public func start() async throws {
        hasStopped = false
        stopRequested.withLock { $0 = false }
        motionGate = VideoMotionGate(heartbeatIntervalSeconds: .infinity)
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
        if backend.maxVideoFPS > 0 {
            let intervalMs = Int(max(500.0, 1000.0 / max(0.25, backend.maxVideoFPS)).rounded())
            videoPumpTask = Task {
                var pacer = VideoPumpPacer(targetIntervalMs: intervalMs)
                while !Task.isCancelled {
                    let started = ContinuousClock.now
                    if let frame = try? await captureFrame(), !Task.isCancelled,
                       shouldSendVideoFrame(thumbnail16x16: frame.thumbnail16x16) {
                        let jpeg = CoordinateGridOverlay.jpegData(for: frame, drawGrid: false)
                        await backend.sendVideoFrame(jpeg)
                    }
                    let elapsedMs = started.elapsedMilliseconds
                    if pacer.record(elapsedMs: elapsedMs) {
                        onActionLog("Video pump behind: the model has fallen too far behind the video (\(pacer.consecutiveBehind) frames).")
                    }
                    try? await Task.sleep(for: .milliseconds(pacer.remainingDelayMs(elapsedMs: elapsedMs)))
                }
            }
        }
        onActionLog("Duplex live session connected (\(backend.backendName))")
    }

    /// Refuses every further action from this moment, from any thread. It only raises a flag;
    /// follow it with `stop()` to cancel the running work and disconnect.
    public nonisolated func requestStop() {
        stopRequested.withLock { $0 = true }
    }

    private func setActingState(_ active: Bool, generation: UInt64? = nil) {
        if let generation, generation != actStateGeneration { return }
        guard isExecutingActTool != active else { return }
        isExecutingActTool = active
        onActingStateChanged?(active)
    }

    /// Cancels active and queued tool work (for manual takeover) without closing the live voice session.
    public func cancelActiveTools(reason: String = "Cancelled live action — manual mouse/keyboard takeover") async {
        guard !isStopped else { return }
        let cancelledQueued = pendingTools
        pendingTools.removeAll()
        activeToolTask?.cancel()
        activeToolTask = nil
        activeToolCallID = nil
        actStateGeneration &+= 1
        setActingState(false)
        onGlideScroll?("stop", 0)
        await inputDriver.releaseAllHeld()
        for call in cancelledQueued {
            await respond(call, ["ok": false, "executed": 0, "error": "cancelled"])
        }
        onActionLog(reason)
    }

    public func stop() async {
        hasStopped = true
        pendingTools.removeAll()
        activeToolTask?.cancel()
        activeToolTask = nil
        activeToolCallID = nil
        actStateGeneration &+= 1
        setActingState(false)
        videoPumpTask?.cancel()
        eventLoopTask?.cancel()
        videoPumpTask = nil
        eventLoopTask = nil
        resolvedRefs.removeAll()
        onGlideScroll?("stop", 0)
        await inputDriver.releaseAllHeld()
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
        guard !isStopped else { return }
        switch event {
        case let .connected(name):
            onActionLog("Live socket ready: \(name)")
        case let .inputTranscript(text):
            if config.voiceSpeakBackEnabled || activeToolTask != nil {
                onBargeIn()
            }
            onTranscript(text)
            let norm = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).lowercased()
            if ["stop", "cancel", "halt", "abort", "stop it", "never mind"].contains(norm) {
                onActionLog("Stopped live duplex session on voice command.")
                await stop()
                onHangup?()
            }
        case let .outputText(text):
            onCaption(text)
        case .turnComplete:
            onTurnComplete?()
        case let .toolCancelled(ids):
            let interrupted = ids.contains("barge-in")
            if interrupted { onBargeIn() }
            pendingTools.removeAll { interrupted || ids.contains($0.id) }
            if let activeToolCallID, interrupted || ids.contains(activeToolCallID) {
                activeToolTask?.cancel()
                onGlideScroll?("stop", 0)
                await inputDriver.releaseAllHeld()
            } else if interrupted {
                onGlideScroll?("stop", 0)
            }
            onActionLog("Cancelled live tool call(s): \(ids.joined(separator: ", "))")
        case let .toolCall(call):
            pendingTools.append(call)
            startNextTool()
        case let .audioChunk(data, sampleRate):
            if config.voiceSpeakBackEnabled {
                onAudioChunk(data, sampleRate)
            }
        case let .reconnecting(reason):
            onActionLog(reason)
        case let .disconnected(reason):
            onActionLog(reason)
            onDisconnect?(reason)
        }
    }

    // Keep tool calls ordered while the socket loop remains free to deliver cancellation.
    private func startNextTool() {
        guard !isStopped, activeToolTask == nil, !pendingTools.isEmpty else { return }
        let call = pendingTools.removeFirst()
        toolGeneration &+= 1
        let generation = toolGeneration
        activeToolCallID = call.id
        activeToolTask = Task {
            await executeLiveToolCall(call)
            guard activeToolCallID == call.id, generation == toolGeneration else { return }
            activeToolTask = nil
            activeToolCallID = nil
            startNextTool()
        }
    }

    private func rawSnapshot(_ geometry: DisplayGeometry) -> AccessibilitySnapshot {
        snapshotProvider(geometry)
    }

    private func filtered(_ raw: AccessibilitySnapshot) -> AccessibilitySnapshot {
        let filtered = AccessibilityInspector.privacyFilteredSnapshot(
            raw,
            blackoutBundleIDs: config.privacyBlackoutBundleIDs,
            incognitoShieldEnabled: config.incognitoShieldEnabled
        )
        // Blackout strips even the secure role. Keep only the local safety bit in that case.
        if filtered.windowContext == WindowContextSnapshot(),
           raw.windowContext.isSecureTextFieldFocused || raw.windowContext.focusedRole == "AXSecureTextField" {
            return AccessibilitySnapshot(windowContext: WindowContextSnapshot(isSecureTextFieldFocused: true), elements: [])
        }
        return filtered
    }

    private func captureFrame() async throws -> CapturedFrame {
        try await capturer.capture(
            maxDimension: 960,
            blackoutBundleIDs: config.privacyBlackoutBundleIDs,
            incognitoShieldEnabled: config.incognitoShieldEnabled
        )
    }

    private func respond(_ call: LiveToolCallPayload, _ fields: [String: Any]) async {
        let data = try? JSONSerialization.data(withJSONObject: fields)
        let json = data.map { String(decoding: $0, as: UTF8.self) } ?? #"{"ok":false,"error":"encoding failed"}"#
        await backend.sendToolResponse(callID: call.id, name: call.name, responseJSON: json)
    }

    private func executeLiveToolCall(_ call: LiveToolCallPayload) async {
        guard !Task.isCancelled, !isStopped else {
            await respond(call, ["ok": false, "executed": 0, "error": "cancelled"])
            return
        }

        let toolName = call.name.lowercased()
        switch toolName {
        case "say":
            if let txt = call.text, !txt.isEmpty {
                if let onBanner {
                    onBanner(txt)
                } else {
                    onCaption(txt)
                }
            }
            await backend.sendToolResponse(callID: call.id, name: call.name, responseJSON: #"{"ok":true}"#)
            return
        case "clear":
            onClearAnnotations()
            await backend.sendToolResponse(callID: call.id, name: call.name, responseJSON: #"{"ok":true}"#)
            return
        case "find", "check", "draw", "act":
            break
        default:
            await backend.sendToolResponse(callID: call.id, name: call.name, responseJSON: #"{"ok":false,"error":"unknown_tool"}"#)
            return
        }

        let frame: CapturedFrame?
        do {
            try Task.checkCancellation()
            frame = try await captureFrame()
        } catch {
            if toolName == "act" || Task.isCancelled {
                await respond(call, ["ok": false, "executed": 0, "error": error.localizedDescription])
                return
            }
            frame = nil
        }
        guard !Task.isCancelled, !isStopped else {
            await respond(call, ["ok": false, "executed": 0, "error": "cancelled"])
            return
        }
        let geom = frame?.geometry ?? ScreenCaptureKitDriver.currentPrimaryGeometry()
        let rawAX = rawSnapshot(geom)
        let ax = filtered(rawAX)

        switch toolName {
        case "find":
            let target = (call.target ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if let hit = await resolveTargetQuery(target, frame: frame, geometry: geom, axElements: ax.elements) {
                guard !Task.isCancelled, !isStopped else { return }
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
            await respond(call, ["state": summary])

        case "draw":
            var placed = 0
            for rawLine in call.lines {
                guard !Task.isCancelled, !isStopped else { return }
                guard let action = StreamCommandParser.parse(line: rawLine) else { continue }
                if case let .annotate(target, style, label, _, toTarget, colorHex, stepNum, points, options) = action {
                    let pt = await resolveActionPoint(target, frame: frame, geometry: geom, axElements: ax.elements)
                    let endPt: CGPoint?
                    if let toTarget {
                        endPt = await resolveActionPoint(toTarget, frame: frame, geometry: geom, axElements: ax.elements)
                    } else {
                        endPt = nil
                    }
                    guard !Task.isCancelled, !isStopped else { return }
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
            if let frame {
                actStateGeneration &+= 1
                let myActGen = actStateGeneration
                setActingState(true, generation: myActGen)
                defer { setActingState(false, generation: myActGen) }
                await executeBatch(call, frame: frame, ax: ax, observed: rawAX.windowContext)
            }

        default:
            await backend.sendToolResponse(callID: call.id, name: call.name, responseJSON: #"{"ok":false,"error":"unknown_tool"}"#)
        }
    }

    private var sendGuard = LiveSendGuard()

    private struct BatchFailure: LocalizedError {
        let message: String
        var blocked = false
        var errorDescription: String? { message }
    }

    private func checkActive() throws {
        if Task.isCancelled || isStopped { throw CancellationError() }
    }

    private func menuCommandResolved(_ action: DesktopAction, geometry: DisplayGeometry) throws -> (action: DesktopAction, readFrom: WindowContextSnapshot?) {
        guard case let .menu(path) = action else { return (action, nil) }
        let front = rawSnapshot(geometry).windowContext
        // The menus of a protected app are not read; the check before the step refuses it.
        guard !SafetyGate.isProtectedWindow(front, blackoutBundleIDs: config.privacyBlackoutBundleIDs, incognitoShieldEnabled: config.incognitoShieldEnabled) else { return (action, nil) }
        guard let commands = AppMenuReader.allCommands(pid: front.frontmostPID) else { throw BatchFailure(message: AppMenu.unreadHint(asked: path)) }
        let match = AppMenu.find(path, in: commands)
        guard case let .found(command) = match else {
            throw BatchFailure(message: AppMenu.hint(for: match, asked: path) ?? "The menu command is not there")
        }
        return (AppMenu.action(for: command, in: front), front)
    }

    private func executeBatch(_ call: LiveToolCallPayload, frame: CapturedFrame, ax: AccessibilitySnapshot,
                              observed: WindowContextSnapshot) async {
        let initialFP = call.lines.count > 1 ? frame.cgImage.map(FrameLumaFingerprint.compute) : nil
        var executed = 0
        var hasSent = false
        for (index, line) in call.lines.enumerated() {
            let start = ContinuousClock.now
            var risk = RiskLevel.low
            var actionName = "act"
            let hadSent = hasSent
            var isAdmitted = false
            do {
                try checkActive()
                if line.allSatisfy(\.isWhitespace) { continue }
                // A step that cannot be read or located ends the batch. Skipping it would run the
                // later steps (typing, Return) against whatever the skipped step failed to focus.
                guard let parsed = StreamCommandParser.parse(line: line) else {
                    throw BatchFailure(message: "Could not understand step \(index + 1); the steps after it were not run")
                }
                let (action, menuOwner) = try menuCommandResolved(parsed, geometry: frame.geometry)
                actionName = action.toolName
                let point: CGPoint?
                if let target = action.primaryTarget {
                    guard let resolved = await resolveActionPoint(
                        target, frame: frame, geometry: frame.geometry, axElements: ax.elements
                    ) else {
                        throw BatchFailure(message: "Could not find the target of step \(index + 1); the steps after it were not run")
                    }
                    point = resolved
                } else {
                    point = nil
                }
                try checkActive()
                if executed > 0 {
                    await capturer.invalidateCachedFrame()
                    let current = try await captureFrame()
                    guard let initialFP, let image = current.cgImage else {
                        throw BatchFailure(message: "Cannot verify mid-batch screen stability")
                    }
                    let currentFP = FrameLumaFingerprint.compute(from: image)
                    let lumaDelta = FrameLumaFingerprint.effectiveMeanAbsoluteDifference(initialFP, currentFP)
                    let changedTiles = FrameLumaFingerprint.tileChangeFraction(initialFP, currentFP)
                    if lumaDelta > 0.15 || (lumaDelta >= 0.08 && changedTiles >= 0.375) {
                        throw BatchFailure(message: "Aborted after mid-batch screen mutation")
                    }
                    try checkActive()
                }

                var context = ax.windowContext
                // As seen when the step was planned, so that a change since then stops it.
                var rawContext = observed
                var observedHit: String?
                var label = action.primaryTarget?.queryText
                switch action {
                case .click, .doubleClick, .tripleClick, .rightClick:
                    // SafetyGate judges a click by the label of what it lands on. A click by
                    // coordinates or element number names no label, and the words of a text or
                    // reference target need not match the control it resolved to.
                    let landedOn: String?
                    if case let .elementID(id)? = action.primaryTarget {
                        landedOn = AccessibilityInspector.resolveElementID(id, in: ax.elements)?.bestLabel
                    } else {
                        landedOn = point.flatMap { ax.elements.bestLabel(at: $0) }
                    }
                    if let landedOn, label == nil
                        || SafetyGate.classifyRisk(action: action, context: context, resolvedTargetLabel: landedOn) == .destructive {
                        label = landedOn
                    }
                    // SafetyGate classifies AXCloseButton and other destructive labels.
                    observedHit = point.flatMap(closeButtonInspector)
                    if let hit = observedHit,
                       SafetyGate.classifyRisk(action: action, context: context, resolvedTargetLabel: hit) == .destructive {
                        label = hit
                    }
                case .typeText, .paste, .hotkey, .menu:
                    let live = rawSnapshot(frame.geometry)
                    rawContext = live.windowContext
                    // The same keys can mean something else in another window.
                    if let menuOwner, !SafetyGate.targetIsStable(action: action, expected: menuOwner, current: rawContext) {
                        throw BatchFailure(message: "Another window came in front; the menu command was not used", blocked: true)
                    }
                    context = filtered(live).windowContext
                default: break
                }
                if config.interactionMode != .guide && config.reviewMode != .dryRun
                    && SafetyGate.targetsFocusedWindow(action)
                    && SafetyGate.isProtectedWindow(
                        rawContext,
                        blackoutBundleIDs: config.privacyBlackoutBundleIDs,
                        incognitoShieldEnabled: config.incognitoShieldEnabled
                    ) {
                    risk = .destructive
                    throw BatchFailure(message: "Protected app is in front — desktop input is blocked.", blocked: true)
                }
                risk = SafetyGate.classifyRisk(action: action, context: context, resolvedTargetLabel: label)
                let verdict = SafetyGate.evaluate(
                    action: action, context: context, interactionMode: config.interactionMode,
                    reviewMode: config.reviewMode, resolvedTargetLabel: label,
                    allowDestructiveInNeverMode: config.allowDestructiveInNeverMode,
                    executorPolicyMode: config.executorPolicyMode,
                    maxAutoSpendUSD: config.maxAutoSpendUSD
                )
                switch verdict {
                case .allow: break
                case let .confirm(reason):
                    let approved = await onConfirmationRequest?(SafetyGate.reportingAction(action, context: context), reason) ?? false
                    try checkActive()
                    guard approved else { throw BatchFailure(message: "Confirmation denied", blocked: true) }
                case let .block(reason), let .dryRunPreview(reason):
                    throw BatchFailure(message: reason, blocked: true)
                }

                if LiveSendGuard.isFinal(action, label: label ?? observedHit) {
                    guard sendGuard.admit(label: label ?? observedHit ?? "", window: context.windowNumber, elements: ax.elements) else {
                        throw BatchFailure(message: LiveSendGuard.refusal, blocked: true)
                    }
                    (hasSent, isAdmitted) = (true, true)
                }

                let operation: @Sendable () async throws -> Bool = { [context, rawContext, observedHit] in
                    try await self.dispatch(action, at: point, geometry: frame.geometry, approvedVerdict: verdict,
                                            expected: context, expectedRaw: rawContext, observedHit: observedHit)
                }
                let performed: Bool
                if let taskArbiter {
                    performed = try await taskArbiter.withInputLock(laneID: sessionID, operation: operation)
                } else {
                    performed = try await operation()
                }
                if performed {
                    executed += 1
                    onActionLog("Live act: \(action.toolName)")
                }
                try checkActive()
                await auditLogger?.append(
                    sessionID: sessionID, step: index + 1, action: action.toolName, risk: risk,
                    verdict: performed ? "executed" : "skipped", durationMs: Int(start.elapsedMilliseconds)
                )
                try checkActive()
                if case .hangup = action {
                    await respond(call, ["ok": true, "executed": executed])
                    if !Task.isCancelled { await stop() }
                    return
                }
            } catch {
                let cancelled = Task.isCancelled || isStopped || error is CancellationError
                let blocked = (error as? BatchFailure)?.blocked == true
                let message = cancelled ? "cancelled" : error.localizedDescription
                let verdict = cancelled ? "cancelled" : (blocked ? "blocked" : "error")
                await auditLogger?.append(
                    sessionID: sessionID, step: index + 1, action: actionName, risk: risk,
                    verdict: verdict, durationMs: Int(start.elapsedMilliseconds)
                )
                onActionLog("Live act: \(verdict)")
                // Only this step did not leave the Mac. What an earlier one sent stays sent.
                if error is BatchFailure, isAdmitted { sendGuard.forget(); hasSent = hadSent }
                await respond(call, ["ok": false, "executed": executed, "blocked": blocked, "error": message, "may_have_been_sent": hasSent])
                return
            }
        }
        if Task.isCancelled || isStopped {
            await respond(call, ["ok": false, "executed": executed, "error": "cancelled"])
        } else {
            // A press is a step, not a result.
            await respond(call, hasSent ? ["ok": true, "executed": executed, "outcome": "unverified", "note": LiveSendGuard.notConfirmed] : ["ok": true, "executed": executed])
        }
    }

    private func dispatch(
        _ action: DesktopAction, at point: CGPoint?, geometry: DisplayGeometry, approvedVerdict: SafetyVerdict,
        expected: WindowContextSnapshot, expectedRaw: WindowContextSnapshot, observedHit: String?
    ) async throws -> Bool {
        try checkActive()
        let currentRaw = rawSnapshot(geometry)
        let currentRawContext = currentRaw.windowContext
        if SafetyGate.targetsFocusedWindow(action)
            && SafetyGate.isProtectedWindow(
                currentRawContext,
                blackoutBundleIDs: config.privacyBlackoutBundleIDs,
                incognitoShieldEnabled: config.incognitoShieldEnabled
            ) {
            throw BatchFailure(message: "Protected app is in front — desktop input is blocked.", blocked: true)
        }
        if WindowOwner.screenshotShowsProtected(action, blackoutBundleIDs: config.privacyBlackoutBundleIDs,
                                                incognitoShieldEnabled: config.incognitoShieldEnabled, windows: windowsInSight) {
            throw BatchFailure(message: WindowOwner.screenshotRefusal, blocked: true)
        }
        // Focus may have changed again while awaiting confirmation or the input lock.
        let currentContext = filtered(currentRaw).windowContext
        let stabilityExpected = expectedRaw.frontmostBundleID.isEmpty ? expected : expectedRaw
        let stabilityCurrent = expectedRaw.frontmostBundleID.isEmpty ? currentContext : currentRawContext
        guard SafetyGate.targetIsStable(action: action, expected: stabilityExpected, current: stabilityCurrent,
                                        originalLabel: observedHit, currentLabel: point.flatMap(closeButtonInspector)) else {
            throw BatchFailure(message: "Target changed before dispatch", blocked: true)
        }
        switch action {
        case .typeText, .paste, .hotkey, .menu:
            let current = SafetyGate.evaluate(
                action: action, context: currentContext,
                interactionMode: config.interactionMode, reviewMode: config.reviewMode,
                allowDestructiveInNeverMode: config.allowDestructiveInNeverMode,
                executorPolicyMode: config.executorPolicyMode,
                maxAutoSpendUSD: config.maxAutoSpendUSD
            )
            guard current == .allow || current == approvedVerdict else {
                throw BatchFailure(message: "Text input focus changed before dispatch", blocked: true)
            }
        default: break
        }

        switch action {
        case let .click(_, button, clicks):
            guard let point else { return false }
            try await inputDriver.click(at: point, button: button, clicks: clicks)
        case .doubleClick:
            guard let point else { return false }
            try await inputDriver.click(at: point, button: .left, clicks: 2)
        case .rightClick:
            guard let point else { return false }
            try await inputDriver.click(at: point, button: .right, clicks: 1)
        case .move:
            guard let point else { return false }
            try await inputDriver.move(to: point)
        case let .scroll(_, dx, dy):
            try await inputDriver.scroll(at: point, deltaX: dx, deltaY: dy)
        case let .typeText(text, submit):
            try await inputDriver.typeText(text, submit: submit)
        case let .hotkey(keys):
            try await inputDriver.hotkey(keys)
        case let .openApp(name):
            try await inputDriver.openApp(name)
        case let .menu(path):
            // Not on this actor: a takeover has to reach it while the menus are read.
            let pressed = await AppMenuReader.pressUnlessCancelled(path, pid: currentRawContext.frontmostPID, isStopped: { [stopRequested] in stopRequested.withLock { $0 } })
            // A command that was pressed counts as done, even when the person took over right after it.
            guard pressed else {
                try Task.checkCancellation()
                throw BatchFailure(message: "The menu command could not be used just now; the steps after it were not run")
            }
        case .page:
            // Live voice does not read pages through the browser yet, so it has no numbers to use.
            throw BatchFailure(message: "Web page commands are not available in live voice; use the controls on the screen")
        case .mac:
            // Its results are read back by a task, which live voice hands over to.
            throw BatchFailure(message: "This is not available in live voice; use the controls on the screen")
        case .orchestrate:
            throw BatchFailure(message: "Orchestration runs inside full tasks; hand off to a task.")
        case let .openURL(url):
            try await inputDriver.openURL(url)
        case let .spotlight(query):
            try await inputDriver.spotlight(query)
        case let .paste(text):
            try await inputDriver.pasteText(text)
        case .releaseAll:
            await inputDriver.releaseAllHeld()
        case .hangup:
            onHangup?()
        case let .glideScroll(direction, speed):
            guard let onGlideScroll else { return false }
            // Match AppController's scroll magnitude in points per tick.
            let magnitude: Double = switch speed {
            case "fast": 160
            case "medium": 85
            case "slow": 40
            default: 0
            }
            onGlideScroll(direction, magnitude)
        case .openNotificationCenter:
            return AccessibilityInspector.openNotificationCenter()
        case let .ink(command):
            onInkCommand(command)
        default:
            return false
        }
        return true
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
