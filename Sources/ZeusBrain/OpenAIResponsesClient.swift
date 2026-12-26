import Foundation
import ZeusCore
import ZeusDesktop

public struct ResponsesSSEDelta: Sendable, Equatable {
    public var text: String?
    public var responseID: String?
    public var model: String?
    public var refusal: String?
    public var finishReason: String?
    public var finishedCleanly: Bool?
    public var usage: TokenUsage?
    public var errorMessage: String?
    public var endsStream: Bool

    public init(
        text: String? = nil,
        responseID: String? = nil,
        model: String? = nil,
        refusal: String? = nil,
        finishReason: String? = nil,
        finishedCleanly: Bool? = nil,
        usage: TokenUsage? = nil,
        errorMessage: String? = nil,
        endsStream: Bool = false
    ) {
        self.text = text
        self.responseID = responseID
        self.model = model
        self.refusal = refusal
        self.finishReason = finishReason
        self.finishedCleanly = finishedCleanly
        self.usage = usage
        self.errorMessage = errorMessage
        self.endsStream = endsStream
    }
}

/// Stateful OpenAI `/v1/responses` adapter preserving `previous_response_id` across monotonic turns
/// while resetting cleanly on new goals, step regressions, mode switches, steering, or errors.
public final class OpenAIResponsesClient: VisionPlannerClient, @unchecked Sendable {
    private struct SessionState {
        var lastResponseID: String?
        var lastGoal: String = ""
        var lastStep: Int = 0
        var lastSteeringCount: Int = 0
        var lastInteractionMode: InteractionMode?
    }

    private let baseURL: String
    private let model: String
    private let apiKey: String?
    private let session: URLSession
    private let maxRetries: Int
    private let retryBaseDelay: Duration
    private let sleepHandler: @Sendable (Duration) async throws -> Void
    private let storeResponses: Bool
    private let stateLock = NSLock()
    private var state = SessionState()

    public init(
        baseURL: String = ProviderKind.openai.defaultBaseURL,
        model: String = "gpt-6-luna",
        apiKey: String?,
        session: URLSession = WarmHTTPTransport.shared,
        maxRetries: Int = 2,
        retryBaseDelay: Duration = .milliseconds(350),
        sleepHandler: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        storeResponses: Bool = true
    ) {
        self.baseURL = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        self.model = model
        self.apiKey = apiKey
        self.session = session
        self.maxRetries = maxRetries
        self.retryBaseDelay = retryBaseDelay
        self.sleepHandler = sleepHandler
        self.storeResponses = storeResponses
    }

    public func currentPreviousResponseID() -> String? {
        stateLock.withLock { state.lastResponseID }
    }

    public func resetSession() {
        stateLock.withLock {
            state = SessionState()
        }
    }

    private func preparePreviousResponseID(for request: PlannerRequest) -> String? {
        stateLock.withLock {
            let canChain = state.lastResponseID != nil
                && request.step > state.lastStep
                && request.goal == state.lastGoal
                && request.interactionMode == state.lastInteractionMode
                && request.steeringDirectives.count == state.lastSteeringCount
            if canChain {
                return state.lastResponseID
            }
            state.lastResponseID = nil
            state.lastGoal = request.goal
            state.lastStep = 0
            state.lastSteeringCount = request.steeringDirectives.count
            state.lastInteractionMode = request.interactionMode
            return nil
        }
    }

    private func recordCompleted(responseID: String?, for request: PlannerRequest) {
        stateLock.withLock {
            let cleanID = responseID?.trimmingCharacters(in: .whitespacesAndNewlines)
            state.lastResponseID = (cleanID?.isEmpty == false) ? cleanID : nil
            state.lastGoal = request.goal
            state.lastStep = request.step
            state.lastSteeringCount = request.steeringDirectives.count
            state.lastInteractionMode = request.interactionMode
        }
    }

    public static func buildResponsesPayload(
        request: PlannerRequest,
        model: String,
        previousResponseID: String?,
        streaming: Bool,
        storeResponses: Bool = true
    ) -> [String: Any] {
        let instructions: String
        if streaming {
            instructions = PlannerPrompt.appendingCustomInstructions(
                PlannerPrompt.streamingSystemPrompt(interactionMode: request.interactionMode),
                instructions: request.customInstructions
            )
        } else {
            instructions = PlannerPrompt.appendingCustomInstructions(
                PlannerPrompt.systemPrompt(interactionMode: request.interactionMode),
                instructions: request.customInstructions
            )
                + "\n\nRespond ONLY with a raw JSON object containing {\"actions\": [{\"action\": \"...\", ...}]} matching Zeus tool calls."
        }

        var userText = frameText(for: request)
        var content: [[String: Any]] = [
            ["type": "input_text", "text": userText],
        ]

        // Earlier turns are not sent along, so the service only has an earlier picture if it keeps them itself.
        let hasPriorImage = storeResponses && previousResponseID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        let skipFrameImage = (!request.includeImage && request.zoomedCropImageData == nil)
            || (request.omitImageBecauseUnchanged
                && hasPriorImage
                && request.zoomedCropImageData == nil)

        if !skipFrameImage {
            let frameData = request.preEncodedFrameData
                ?? CoordinateGridOverlay.jpegData(for: request.frame, drawGrid: request.useCoordinateGrid)
            let frameMime = request.preEncodedFrameMimeType
                ?? (request.useCoordinateGrid && request.frame.cgImage != nil ? "image/jpeg" : request.frame.mimeType)
            if !frameData.isEmpty {
                content.append([
                    "type": "input_image",
                    "image_url": "data:\(frameMime);base64,\(frameData.base64EncodedString())",
                    "detail": "auto",
                ])
            }
            if let crop = request.zoomedCropImageData {
                userText += "\n[ZOOMED CROP INSPECTION] \(request.zoomedCropNote ?? "")"
                content[0] = ["type": "input_text", "text": userText]
                content.append([
                    "type": "input_image",
                    "image_url": "data:image/jpeg;base64,\(crop.base64EncodedString())",
                    "detail": "high",
                ])
            }
        }

        var payload: [String: Any] = [
            "model": model,
            "instructions": instructions,
            "stream": streaming,
            "max_output_tokens": streaming ? 512 : 4096,
            "store": storeResponses,
            "input": [[
                "role": "user",
                "content": content,
            ]],
        ]
        if storeResponses, let previousResponseID, !previousResponseID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            payload["previous_response_id"] = previousResponseID
        }
        return payload
    }

    public static func parseResponsesSSEEvent(_ json: [String: Any]) -> ResponsesSSEDelta {
        let type = (json["type"] as? String) ?? ""

        if let failure = json["error"] as? [String: Any] {
            let msg = SessionTranscript.sanitize((failure["message"] as? String) ?? "unknown Responses API error")
            return ResponsesSSEDelta(errorMessage: String(msg.prefix(240)), endsStream: true)
        }

        switch type {
        case "response.output_text.delta":
            return ResponsesSSEDelta(text: json["delta"] as? String)

        case "response.refusal.delta":
            return ResponsesSSEDelta(refusal: json["delta"] as? String)

        case "response.incomplete":
            let resp = json["response"] as? [String: Any]
            let details = resp?["incomplete_details"] as? [String: Any]
            let reason = (details?["reason"] as? String) ?? "incomplete"
            return ResponsesSSEDelta(
                responseID: resp?["id"] as? String,
                model: resp?["model"] as? String,
                finishReason: reason,
                finishedCleanly: false,
                usage: parseUsage(resp?["usage"]),
                endsStream: true
            )

        case "response.failed":
            let resp = json["response"] as? [String: Any]
            let errMsg = ((resp?["error"] as? [String: Any])?["message"] as? String) ?? "Response failed."
            return ResponsesSSEDelta(
                responseID: resp?["id"] as? String,
                model: resp?["model"] as? String,
                errorMessage: SessionTranscript.sanitize(String(errMsg.prefix(240))),
                endsStream: true
            )

        case "response.completed":
            let resp = json["response"] as? [String: Any]
            let status = (resp?["status"] as? String)?.lowercased() ?? "completed"
            if status == "failed" {
                let errMsg = ((resp?["error"] as? [String: Any])?["message"] as? String) ?? "Response failed."
                return ResponsesSSEDelta(
                    responseID: resp?["id"] as? String,
                    model: resp?["model"] as? String,
                    errorMessage: SessionTranscript.sanitize(String(errMsg.prefix(240))),
                    endsStream: true
                )
            }
            if status == "incomplete" {
                let details = resp?["incomplete_details"] as? [String: Any]
                let reason = (details?["reason"] as? String) ?? "incomplete"
                return ResponsesSSEDelta(
                    responseID: resp?["id"] as? String,
                    model: resp?["model"] as? String,
                    finishReason: reason,
                    finishedCleanly: false,
                    usage: parseUsage(resp?["usage"]),
                    endsStream: true
                )
            }
            if status == "cancelled" {
                return ResponsesSSEDelta(
                    responseID: resp?["id"] as? String,
                    model: resp?["model"] as? String,
                    finishReason: "cancelled",
                    finishedCleanly: false,
                    usage: parseUsage(resp?["usage"]),
                    endsStream: true
                )
            }
            return ResponsesSSEDelta(
                responseID: resp?["id"] as? String,
                model: resp?["model"] as? String,
                finishReason: "stop",
                finishedCleanly: true,
                usage: parseUsage(resp?["usage"]),
                endsStream: true
            )

        default:
            if type == "error" {
                let msg = (json["message"] as? String) ?? "unknown error"
                return ResponsesSSEDelta(errorMessage: SessionTranscript.sanitize(String(msg.prefix(240))), endsStream: true)
            }
            return ResponsesSSEDelta()
        }
    }

    public func ping() async throws -> PingResult {
        if apiKey?.isEmpty ?? true {
            throw ProviderClientError.missingAPIKey(.openai)
        }
        var urlRequest = try makeURLRequest()
        urlRequest.timeoutInterval = 20
        let body: [String: Any] = [
            "model": model,
            "max_output_tokens": 16,
            "store": false,
            "input": "Reply with exactly OK",
        ]
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)
        let start = ContinuousClock.now
        _ = try await HTTPTransportHelper.sendWithRetry(
            urlRequest: urlRequest,
            session: session,
            provider: .openai,
            model: model,
            maxRetries: maxRetries,
            retryBaseDelay: retryBaseDelay,
            sleepHandler: sleepHandler
        )
        let elapsedMs = HTTPTransportHelper.elapsedMs(since: start)
        return PingResult(
            ok: true,
            provider: .openai,
            model: model,
            latencyMs: elapsedMs,
            message: "OpenAI Responses (\(model)) responded in \(elapsedMs) ms."
        )
    }

    public func streamNextStep(request: PlannerRequest) -> AsyncThrowingStream<PlannerStreamEvent, Error> {
        makePlannerStream { continuation in
            try await self.executeStream(request: request, continuation: continuation)
        }
    }

    public func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        if apiKey?.isEmpty ?? true {
            throw ProviderClientError.missingAPIKey(.openai)
        }
        let previousID = storeResponses ? preparePreviousResponseID(for: request) : nil
        var urlRequest = try makeURLRequest()
        let payload = Self.buildResponsesPayload(
            request: request,
            model: model,
            previousResponseID: previousID,
            streaming: false,
            storeResponses: storeResponses
        )
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])

        let start = ContinuousClock.now
        do {
            let data = try await HTTPTransportHelper.sendWithRetry(
                urlRequest: urlRequest,
                session: session,
                provider: .openai,
                model: model,
                maxRetries: maxRetries,
                retryBaseDelay: retryBaseDelay,
                sleepHandler: sleepHandler
            )
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw ProviderClientError.malformedResponse("Invalid JSON from OpenAI Responses API.")
            }
            let responseID = json["id"] as? String
            let modelUsed = (json["model"] as? String) ?? model
            let status = (json["status"] as? String)?.lowercased() ?? "completed"
            if status == "incomplete" {
                let details = json["incomplete_details"] as? [String: Any]
                let reason = (details?["reason"] as? String) ?? "incomplete"
                resetSession()
                return PlannerResponse(
                    toolCalls: [],
                    assistantText: Self.extractOutputText(from: json),
                    modelUsed: modelUsed,
                    latencyMs: HTTPTransportHelper.elapsedMs(since: start),
                    finishReason: reason,
                    usage: Self.parseUsage(json["usage"])
                )
            }
            if status == "failed" {
                let errMsg = ((json["error"] as? [String: Any])?["message"] as? String)
                    ?? "OpenAI Responses request failed."
                resetSession()
                throw ProviderClientError.malformedResponse(
                    SessionTranscript.sanitize(String(errMsg.prefix(240)))
                )
            }
            if let refusal = Self.extractRefusalText(from: json) {
                resetSession()
                return PlannerResponse(
                    toolCalls: [],
                    assistantText: nil,
                    modelUsed: modelUsed,
                    latencyMs: HTTPTransportHelper.elapsedMs(since: start),
                    finishReason: "stop",
                    refusal: refusal,
                    usage: Self.parseUsage(json["usage"])
                )
            }
            recordCompleted(responseID: responseID, for: request)
            return PlannerResponse(
                toolCalls: [],
                assistantText: Self.extractOutputText(from: json),
                modelUsed: modelUsed,
                latencyMs: HTTPTransportHelper.elapsedMs(since: start),
                finishReason: "stop",
                usage: Self.parseUsage(json["usage"])
            )
        } catch {
            resetSession()
            throw error
        }
    }

    private func executeStream(
        request: PlannerRequest,
        continuation: AsyncThrowingStream<PlannerStreamEvent, Error>.Continuation
    ) async throws {
        if apiKey?.isEmpty ?? true {
            throw ProviderClientError.missingAPIKey(.openai)
        }
        let previousID = storeResponses ? preparePreviousResponseID(for: request) : nil
        var urlRequest = try makeURLRequest()
        let payload = Self.buildResponsesPayload(
            request: request,
            model: model,
            previousResponseID: previousID,
            streaming: true,
            storeResponses: storeResponses
        )
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])

        let start = ContinuousClock.now
        let bytes: URLSession.AsyncBytes
        do {
            bytes = try await HTTPTransportHelper.openStreamWithRetry(
                urlRequest: urlRequest,
                session: session,
                provider: .openai,
                model: model,
                maxRetries: maxRetries,
                retryBaseDelay: retryBaseDelay,
                sleepHandler: sleepHandler
            )
        } catch {
            resetSession()
            throw error
        }
        defer { bytes.task.cancel() }

        var decoder = StreamCommandDecoder()
        var modelUsed = model
        var responseID: String?
        var finishReason: String?
        var finishedCleanly: Bool?
        var emittedActions = 0
        var ttftMs: Double?
        var rawText = ""
        var accumulatedUsage = TokenUsage.zero

        do {
            for try await line in bytes.lines {
                try Task.checkCancellation()
                guard line.hasPrefix("data:") else { continue }
                let payloadStr = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if payloadStr == "[DONE]" {
                    finishReason = finishReason ?? "stop"
                    finishedCleanly = finishedCleanly ?? true
                    break
                }
                guard let json = try? JSONSerialization.jsonObject(with: Data(payloadStr.utf8)) as? [String: Any] else {
                    continue
                }
                let parsed = Self.parseResponsesSSEEvent(json)
                if let errMsg = parsed.errorMessage {
                    throw ProviderClientError.malformedResponse("Stream error: \(errMsg)")
                }
                if let refusal = parsed.refusal?.trimmingCharacters(in: .whitespacesAndNewlines), !refusal.isEmpty {
                    throw AgentSessionError.providerRefused(refusal)
                }
                responseID = parsed.responseID ?? responseID
                modelUsed = parsed.model ?? modelUsed
                if let u = parsed.usage {
                    if u.inputTokens > 0 { accumulatedUsage.inputTokens = u.inputTokens }
                    if u.cachedTokens > 0 { accumulatedUsage.cachedTokens = u.cachedTokens }
                    if u.outputTokens > 0 { accumulatedUsage.outputTokens = u.outputTokens }
                }
                if !decoder.isHalted, let textDelta = parsed.text, !textDelta.isEmpty {
                    if ttftMs == nil { ttftMs = start.elapsedMilliseconds }
                    rawText += textDelta
                    for action in decoder.ingest(textDelta) {
                        emittedActions += 1
                        continuation.yield(.action(action))
                    }
                }
                finishReason = parsed.finishReason ?? finishReason
                finishedCleanly = parsed.finishedCleanly ?? finishedCleanly
                if decoder.isHalted && parsed.endsStream {
                    break
                }
                if parsed.endsStream { break }
            }

            guard let finishedCleanly else {
                throw ProviderClientError.malformedResponse("Responses stream ended before completion.")
            }
            if !finishedCleanly {
                let reason = (finishReason ?? "incomplete").lowercased()
                if reason == "length" || reason == "max_output_tokens" {
                    if emittedActions == 0 {
                        throw AgentSessionError.incompleteResponse("length")
                    }
                } else {
                    throw AgentSessionError.incompleteResponse(finishReason ?? reason)
                }
            } else {
                for action in decoder.finish() {
                    emittedActions += 1
                    continuation.yield(.action(action))
                }
            }

            recordCompleted(responseID: responseID, for: request)
            let finalUsage: TokenUsage? = accumulatedUsage.totalTokens > 0 ? accumulatedUsage : nil
            continuation.yield(.completed(
                modelUsed: modelUsed,
                latencyMs: HTTPTransportHelper.elapsedMs(since: start),
                ttftMs: ttftMs,
                usage: finalUsage,
                rawAssistantText: rawText.isEmpty ? nil : rawText
            ))
        } catch {
            resetSession()
            throw error
        }
    }

    private func makeURLRequest() throws -> URLRequest {
        guard let url = URL(string: "\(baseURL)/responses") else {
            throw ProviderClientError.invalidEndpoint(baseURL)
        }
        let hasCreds = apiKey.map { !$0.isEmpty } ?? false
        try HTTPTransportHelper.validateEndpointURL(url, hasCredentials: hasCreds, isLocalOnly: false)
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 60
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey, !apiKey.isEmpty {
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        return req
    }

    private static func parseUsage(_ raw: Any?) -> TokenUsage? {
        guard let dict = raw as? [String: Any] else { return nil }
        let input = (dict["input_tokens"] as? NSNumber)?.intValue ?? 0
        let output = (dict["output_tokens"] as? NSNumber)?.intValue ?? 0
        let details = dict["input_tokens_details"] as? [String: Any]
        let cached = (details?["cached_tokens"] as? NSNumber)?.intValue ?? 0
        guard input > 0 || cached > 0 || output > 0 else { return nil }
        return TokenUsage(inputTokens: input, cachedTokens: cached, outputTokens: output)
    }

    private static func extractOutputText(from json: [String: Any]) -> String? {
        if let direct = json["output_text"] as? String, !direct.isEmpty {
            return direct
        }
        guard let output = json["output"] as? [[String: Any]] else { return nil }
        var pieces: [String] = []
        for item in output {
            guard let content = item["content"] as? [[String: Any]] else { continue }
            for block in content {
                if let txt = block["text"] as? String, !txt.isEmpty {
                    pieces.append(txt)
                }
            }
        }
        let joined = pieces.joined()
        return joined.isEmpty ? nil : joined
    }

    private static func extractRefusalText(from json: [String: Any]) -> String? {
        guard let output = json["output"] as? [[String: Any]] else { return nil }
        for item in output {
            guard let content = item["content"] as? [[String: Any]] else { continue }
            for block in content {
                let type = (block["type"] as? String) ?? ""
                if type == "refusal", let refusal = block["refusal"] as? String, !refusal.isEmpty {
                    return refusal
                }
            }
        }
        return nil
    }
}
