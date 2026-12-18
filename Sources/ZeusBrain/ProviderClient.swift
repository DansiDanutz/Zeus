import Foundation
import ZeusCore
import ZeusDesktop

public enum ProviderClientError: Error, LocalizedError, Sendable {
    case missingAPIKey(ProviderKind)
    case invalidEndpoint(String)
    case httpError(statusCode: Int, message: String)
    case malformedResponse(String)

    public var errorDescription: String? {
        switch self {
        case let .missingAPIKey(provider):
            return "\(provider.displayName) API key is not configured. Save one in Keychain or set \(provider.envVarName ?? "API_KEY")."
        case let .invalidEndpoint(url):
            return "Invalid provider endpoint URL: \(url)"
        case let .httpError(code, msg):
            if msg.contains("(HTTP \(code))") {
                return msg
            }
            return "Provider HTTP \(code): \(msg)"
        case let .malformedResponse(msg):
            return "Malformed response from model provider: \(msg)"
        }
    }

    public static func plainLanguageHTTPError(
        provider: ProviderKind,
        model: String? = nil,
        statusCode: Int,
        responseBody: String
    ) -> ProviderClientError {
        .httpError(
            statusCode: statusCode,
            message: friendlyHTTPMessage(
                provider: provider,
                model: model,
                statusCode: statusCode,
                responseBody: responseBody
            )
        )
    }

    public static func friendlyHTTPMessage(
        provider: ProviderKind,
        model: String? = nil,
        statusCode: Int,
        responseBody: String
    ) -> String {
        let name = provider.displayName
        let detail = extractErrorDetail(from: responseBody)
        let detailSuffix = detail.isEmpty ? "" : ": \(detail)"

        switch statusCode {
        case 401:
            return "\(name) rejected your API key (HTTP 401). Check it in Zeus Settings."
        case 403:
            return "\(name) denied access (HTTP 403). Check your API key permissions or billing status in Zeus Settings."
        case 404:
            if let model, !model.isEmpty {
                return "\(name) could not find model \"\(model)\" or endpoint (HTTP 404). Check your model name and base URL in Zeus Settings."
            }
            return "\(name) endpoint or model was not found (HTTP 404). Check your model name and base URL in Zeus Settings."
        case 400, 422:
            let lower = detail.lowercased()
            if lower.contains("image") || lower.contains("vision") || lower.contains("multimodal") {
                return "\(name) rejected the image input (HTTP \(statusCode))\(detailSuffix). Select a vision-capable model in Zeus Settings."
            }
            return "\(name) rejected the request (HTTP \(statusCode))\(detailSuffix)."
        case 429:
            return "\(name) rate limit or quota reached (HTTP 429). Wait a moment and retry, or check your quota."
        case 500:
            return "\(name) encountered an internal server error (HTTP 500)\(detailSuffix). Try again shortly."
        case 502, 503, 504:
            return "\(name) is temporarily unavailable (HTTP \(statusCode)). Please retry in a moment."
        default:
            return "\(name) returned an unexpected error (HTTP \(statusCode))\(detailSuffix)."
        }
    }

    private static func extractErrorDetail(from responseBody: String) -> String {
        let trimmed = responseBody.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        var rawDetail = trimmed
        if let data = trimmed.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let errObj = json["error"] as? [String: Any],
               let message = errObj["message"] as? String,
               !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                rawDetail = message
            } else if let errStr = json["error"] as? String,
                      !errStr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                rawDetail = errStr
            } else if let msg = json["message"] as? String,
                      !msg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                rawDetail = msg
            }
        }

        let singleLine = rawDetail
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let sanitized = SessionTranscript.sanitize(singleLine)
        return String(sanitized.prefix(240))
    }
}

public struct PlannerRequest: Sendable {
    public let goal: String
    public let step: Int
    public let maxSteps: Int
    public let interactionMode: InteractionMode
    public let frame: CapturedFrame
    public let windowContext: WindowContextSnapshot
    public let elements: [UIElementSummary]
    public let history: [String]
    public let steeringDirectives: [String]
    public let correctionFeedback: String?
    public let recoveryHint: String?
    public let activeAnnotations: [ScreenAnnotation]
    public let learnedMemorySection: String?
    public let reviewMode: ReviewMode
    public let useCoordinateGrid: Bool
    public let deepSeekFastMode: Bool
    public let zoomedCropImageData: Data?
    public let zoomedCropNote: String?
    public let conversationContext: [ConversationTurn]

    public init(
        goal: String,
        step: Int,
        maxSteps: Int,
        interactionMode: InteractionMode,
        frame: CapturedFrame,
        windowContext: WindowContextSnapshot,
        elements: [UIElementSummary],
        history: [String],
        steeringDirectives: [String],
        correctionFeedback: String?,
        recoveryHint: String? = nil,
        activeAnnotations: [ScreenAnnotation] = [],
        learnedMemorySection: String? = nil,
        reviewMode: ReviewMode = .safe,
        useCoordinateGrid: Bool = true,
        deepSeekFastMode: Bool = true,
        zoomedCropImageData: Data? = nil,
        zoomedCropNote: String? = nil,
        conversationContext: [ConversationTurn] = []
    ) {
        self.goal = goal
        self.step = step
        self.maxSteps = maxSteps
        self.interactionMode = interactionMode
        self.frame = frame
        self.windowContext = windowContext
        self.elements = elements
        self.history = history
        self.steeringDirectives = steeringDirectives
        self.correctionFeedback = correctionFeedback
        self.recoveryHint = recoveryHint
        self.activeAnnotations = activeAnnotations
        self.learnedMemorySection = learnedMemorySection
        self.reviewMode = reviewMode
        self.useCoordinateGrid = useCoordinateGrid
        self.deepSeekFastMode = deepSeekFastMode
        self.zoomedCropImageData = zoomedCropImageData
        self.zoomedCropNote = zoomedCropNote
        self.conversationContext = conversationContext
    }
}

public struct PlannerResponse: Sendable {
    public let toolCalls: [ToolCallPayload]
    public let assistantText: String?
    public let modelUsed: String
    public let latencyMs: Int
    public let fallbackNotice: String?

    public init(
        toolCalls: [ToolCallPayload],
        assistantText: String?,
        modelUsed: String,
        latencyMs: Int,
        fallbackNotice: String? = nil
    ) {
        self.toolCalls = toolCalls
        self.assistantText = assistantText
        self.modelUsed = modelUsed
        self.latencyMs = latencyMs
        self.fallbackNotice = fallbackNotice
    }
}

public struct PingResult: Sendable {
    public let ok: Bool
    public let provider: ProviderKind
    public let model: String
    public let latencyMs: Int
    public let message: String

    public init(ok: Bool, provider: ProviderKind, model: String, latencyMs: Int, message: String) {
        self.ok = ok
        self.provider = provider
        self.model = model
        self.latencyMs = latencyMs
        self.message = message
    }
}

public protocol VisionPlannerClient: Sendable {
    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse
    func ping() async throws -> PingResult
}

private enum HTTPTransportHelper {
    static let retryableStatusCodes: Set<Int> = [429, 502, 503, 504]

    static func elapsedMs(since start: ContinuousClock.Instant) -> Int {
        let elapsed = start.duration(to: .now)
        return max(1, Int(elapsed.components.seconds * 1000) + Int(elapsed.components.attoseconds / 1_000_000_000_000_000))
    }

    static func sendWithRetry(
        urlRequest: URLRequest,
        session: URLSession,
        provider: ProviderKind,
        model: String,
        maxRetries: Int,
        retryBaseDelay: Duration,
        sleepHandler: @Sendable (Duration) async throws -> Void
    ) async throws -> Data {
        let boundedRetries = max(0, min(maxRetries, 2))
        for attempt in 0...boundedRetries {
            let (data, response) = try await session.data(for: urlRequest)
            guard let http = response as? HTTPURLResponse else {
                throw ProviderClientError.malformedResponse("Non-HTTP response")
            }
            if (200...299).contains(http.statusCode) {
                return data
            }

            if retryableStatusCodes.contains(http.statusCode), attempt < boundedRetries {
                let multiplier = 1 << attempt
                var delay = retryBaseDelay * multiplier
                if let retryAfterHeader = http.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespacesAndNewlines),
                   let retryAfterSeconds = Double(retryAfterHeader),
                   retryAfterSeconds > 0 {
                    let boundedMs = min(5_000, max(0, Int((retryAfterSeconds * 1000).rounded())))
                    let headerDelay = Duration.milliseconds(boundedMs)
                    if headerDelay > delay {
                        delay = headerDelay
                    }
                }
                try await sleepHandler(delay)
                continue
            }

            let errText = String(data: data, encoding: .utf8) ?? ""
            throw ProviderClientError.plainLanguageHTTPError(
                provider: provider,
                model: model,
                statusCode: http.statusCode,
                responseBody: errText
            )
        }
        throw ProviderClientError.malformedResponse("Exhausted HTTP retry loop unexpectedly.")
    }
}

public final class OpenAICompatibleClient: VisionPlannerClient, @unchecked Sendable {
    private let provider: ProviderKind
    private let baseURL: String
    private let model: String
    private let apiKey: String?
    private let session: URLSession
    private let maxRetries: Int
    private let retryBaseDelay: Duration
    private let sleepHandler: @Sendable (Duration) async throws -> Void

    public init(
        provider: ProviderKind,
        baseURL: String,
        model: String,
        apiKey: String?,
        session: URLSession = .shared,
        maxRetries: Int = 2,
        retryBaseDelay: Duration = .milliseconds(350),
        sleepHandler: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.provider = provider
        self.baseURL = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        self.model = model
        self.apiKey = apiKey
        self.session = session
        self.maxRetries = maxRetries
        self.retryBaseDelay = retryBaseDelay
        self.sleepHandler = sleepHandler
    }

    public func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        if provider.requiresAPIKey && (apiKey?.isEmpty ?? true) {
            throw ProviderClientError.missingAPIKey(provider)
        }
        let start = ContinuousClock.now
        do {
            return try await sendChatCompletion(request: request, includeTools: true, start: start)
        } catch let ProviderClientError.httpError(code, msg) where code == 400 && provider == .ollama && msg.lowercased().contains("tool") {
            // Some local Ollama vision models reject OpenAI `tools` parameter; automatically retry
            // with strict JSON-output prompting so offline vision works cleanly.
            return try await sendChatCompletion(request: request, includeTools: false, start: start)
        }
    }

    public func ping() async throws -> PingResult {
        if provider.requiresAPIKey && (apiKey?.isEmpty ?? true) {
            throw ProviderClientError.missingAPIKey(provider)
        }
        guard let url = URL(string: "\(baseURL)/chat/completions") else {
            throw ProviderClientError.invalidEndpoint(baseURL)
        }

        let start = ContinuousClock.now
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 20
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey, !apiKey.isEmpty {
            urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }

        let body: [String: Any] = [
            "model": model,
            "max_tokens": 16,
            "temperature": 0,
            "messages": [
                ["role": "user", "content": "Reply with exactly OK"],
            ],
        ]
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)

        _ = try await HTTPTransportHelper.sendWithRetry(
            urlRequest: urlRequest,
            session: session,
            provider: provider,
            model: model,
            maxRetries: maxRetries,
            retryBaseDelay: retryBaseDelay,
            sleepHandler: sleepHandler
        )
        let elapsedMs = HTTPTransportHelper.elapsedMs(since: start)

        return PingResult(
            ok: true,
            provider: provider,
            model: model,
            latencyMs: elapsedMs,
            message: "\(provider.displayName) (\(model)) responded in \(elapsedMs) ms."
        )
    }

    private func sendChatCompletion(
        request: PlannerRequest,
        includeTools: Bool,
        start: ContinuousClock.Instant
    ) async throws -> PlannerResponse {
        guard let url = URL(string: "\(baseURL)/chat/completions") else {
            throw ProviderClientError.invalidEndpoint(baseURL)
        }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 60
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey, !apiKey.isEmpty {
            urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        if provider == .openrouter {
            urlRequest.setValue("Zeus Desktop Agent", forHTTPHeaderField: "X-Title")
        }

        var systemPrompt = PlannerPrompt.systemPrompt(interactionMode: request.interactionMode)
        if !includeTools {
            systemPrompt += "\nRespond ONLY with a JSON object: {\"action\": \"...\", \"target\": {\"point\": {\"x\": 500, \"y\": 300}}, \"thought\": \"...\"}."
        }

        var userText = PlannerPrompt.frameUserMessage(
            goal: request.goal,
            step: request.step,
            maxSteps: request.maxSteps,
            geometry: request.frame.geometry,
            windowContext: request.windowContext,
            elements: request.elements,
            excludedBlackoutApps: request.frame.excludedAppCount,
            recentHistory: request.history,
            steeringDirectives: request.steeringDirectives,
            correctionFeedback: request.correctionFeedback,
            recoveryHint: request.recoveryHint,
            activeAnnotations: request.activeAnnotations,
            learnedMemorySection: request.learnedMemorySection,
            reviewMode: request.reviewMode,
            conversationContext: request.conversationContext
        )

        let frameData = CoordinateGridOverlay.jpegData(for: request.frame, drawGrid: request.useCoordinateGrid)
        func imageBlock(_ bytes: Data, mime: String) -> [String: Any] {
            ["type": "image_url", "image_url": ["url": "data:\(mime);base64,\(bytes.base64EncodedString())", "detail": "high"]]
        }
        var images = [imageBlock(frameData, mime: request.useCoordinateGrid && request.frame.cgImage != nil ? "image/jpeg" : request.frame.mimeType)]
        if let crop = request.zoomedCropImageData {
            images.append(imageBlock(crop, mime: "image/jpeg"))
            userText += "\n[ZOOMED CROP INSPECTION] \(request.zoomedCropNote ?? "")"
        }
        var payload: [String: Any] = [
            "model": model,
            "temperature": 0.1,
            "max_tokens": 8192,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": [["type": "text", "text": userText]] + images],
            ],
        ]
        if provider == .deepseek || model.lowercased().contains("deepseek") {
            payload["thinking"] = ["type": request.deepSeekFastMode ? "disabled" : "enabled"]
            if !request.deepSeekFastMode { payload["reasoning_effort"] = "low" }
        }
        if includeTools {
            payload["tools"] = PlannerPrompt.openAIToolDefinitionsPayload
            payload["tool_choice"] = "auto"
        }

        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let data = try await HTTPTransportHelper.sendWithRetry(
            urlRequest: urlRequest,
            session: session,
            provider: provider,
            model: model,
            maxRetries: maxRetries,
            retryBaseDelay: retryBaseDelay,
            sleepHandler: sleepHandler
        )
        let latencyMs = HTTPTransportHelper.elapsedMs(since: start)

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let firstChoice = choices.first,
              let message = firstChoice["message"] as? [String: Any] else {
            throw ProviderClientError.malformedResponse("Missing choices[0].message")
        }

        var assistantText = message["content"] as? String
        var toolCalls: [ToolCallPayload] = []
        if let rawCalls = message["tool_calls"] as? [[String: Any]] {
            for call in rawCalls {
                if let fn = call["function"] as? [String: Any],
                   let name = fn["name"] as? String {
                    let argsStr = (fn["arguments"] as? String) ?? "{}"
                    toolCalls.append(ToolCallPayload(name: name, argumentsJSON: argsStr))
                }
            }
        }
        // Reasoning-capable models (e.g. DeepSeek-V4.1-Flash) may emit `reasoning_content` alongside
        // empty `content`; never execute raw thoughts as actions—leave nil so bounded retry prompts clean JSON.
        if toolCalls.isEmpty,
           (assistantText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true),
           let reasoning = message["reasoning_content"] as? String,
           !reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            assistantText = nil
        }

        return PlannerResponse(
            toolCalls: toolCalls,
            assistantText: assistantText,
            modelUsed: (json["model"] as? String) ?? model,
            latencyMs: latencyMs
        )
    }
}

private extension PlannerPrompt {
    static var openAIToolDefinitionsPayload: [[String: Any]] {
        openAIToolsPayload()
    }
}

public final class AnthropicClient: VisionPlannerClient, @unchecked Sendable {
    private let baseURL: String
    private let model: String
    private let apiKey: String?
    private let session: URLSession
    private let maxRetries: Int
    private let retryBaseDelay: Duration
    private let sleepHandler: @Sendable (Duration) async throws -> Void

    public init(
        baseURL: String,
        model: String,
        apiKey: String?,
        session: URLSession = .shared,
        maxRetries: Int = 2,
        retryBaseDelay: Duration = .milliseconds(350),
        sleepHandler: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.baseURL = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        self.model = model
        self.apiKey = apiKey
        self.session = session
        self.maxRetries = maxRetries
        self.retryBaseDelay = retryBaseDelay
        self.sleepHandler = sleepHandler
    }

    public func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        guard let apiKey, !apiKey.isEmpty else {
            throw ProviderClientError.missingAPIKey(.anthropic)
        }
        guard let url = URL(string: "\(baseURL)/messages") else {
            throw ProviderClientError.invalidEndpoint(baseURL)
        }

        let start = ContinuousClock.now
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 60
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        urlRequest.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

        var userText = PlannerPrompt.frameUserMessage(
            goal: request.goal,
            step: request.step,
            maxSteps: request.maxSteps,
            geometry: request.frame.geometry,
            windowContext: request.windowContext,
            elements: request.elements,
            excludedBlackoutApps: request.frame.excludedAppCount,
            recentHistory: request.history,
            steeringDirectives: request.steeringDirectives,
            correctionFeedback: request.correctionFeedback,
            recoveryHint: request.recoveryHint,
            activeAnnotations: request.activeAnnotations,
            learnedMemorySection: request.learnedMemorySection,
            reviewMode: request.reviewMode,
            conversationContext: request.conversationContext
        )

        func imageBlock(_ bytes: Data, mime: String) -> [String: Any] {
            ["type": "image", "source": ["type": "base64", "media_type": mime, "data": bytes.base64EncodedString()]]
        }
        let frameData = CoordinateGridOverlay.jpegData(for: request.frame, drawGrid: request.useCoordinateGrid)
        var content = [imageBlock(frameData, mime: request.useCoordinateGrid && request.frame.cgImage != nil ? "image/jpeg" : request.frame.mimeType)]
        if let crop = request.zoomedCropImageData {
            content.append(imageBlock(crop, mime: "image/jpeg"))
            userText += "\n[ZOOMED CROP INSPECTION] \(request.zoomedCropNote ?? "")"
        }
        content.append(["type": "text", "text": userText])
        let body: [String: Any] = [
            "model": model,
            "max_tokens": 4096,
            "system": PlannerPrompt.systemPrompt(interactionMode: request.interactionMode),
            "tools": PlannerPrompt.anthropicToolsPayload(),
            "messages": [["role": "user", "content": content]],
        ]
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data = try await HTTPTransportHelper.sendWithRetry(
            urlRequest: urlRequest,
            session: session,
            provider: .anthropic,
            model: model,
            maxRetries: maxRetries,
            retryBaseDelay: retryBaseDelay,
            sleepHandler: sleepHandler
        )
        let latencyMs = HTTPTransportHelper.elapsedMs(since: start)

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let blocks = json["content"] as? [[String: Any]] else {
            throw ProviderClientError.malformedResponse("Missing content blocks")
        }

        var texts: [String] = []
        var toolCalls: [ToolCallPayload] = []
        for block in blocks {
            let type = block["type"] as? String
            if type == "text", let text = block["text"] as? String {
                texts.append(text)
            } else if type == "tool_use", let name = block["name"] as? String {
                let inputObj = block["input"] ?? [:]
                let argsData = (try? JSONSerialization.data(withJSONObject: inputObj)) ?? Data("{}".utf8)
                let argsStr = String(data: argsData, encoding: .utf8) ?? "{}"
                toolCalls.append(ToolCallPayload(name: name, argumentsJSON: argsStr))
            }
        }

        return PlannerResponse(
            toolCalls: toolCalls,
            assistantText: texts.joined(separator: "\n"),
            modelUsed: (json["model"] as? String) ?? model,
            latencyMs: latencyMs
        )
    }

    public func ping() async throws -> PingResult {
        guard let apiKey, !apiKey.isEmpty else {
            throw ProviderClientError.missingAPIKey(.anthropic)
        }
        guard let url = URL(string: "\(baseURL)/messages") else {
            throw ProviderClientError.invalidEndpoint(baseURL)
        }
        let start = ContinuousClock.now
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 20
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        urlRequest.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model,
            "max_tokens": 12,
            "messages": [["role": "user", "content": "Reply OK"]],
        ])

        _ = try await HTTPTransportHelper.sendWithRetry(
            urlRequest: urlRequest,
            session: session,
            provider: .anthropic,
            model: model,
            maxRetries: maxRetries,
            retryBaseDelay: retryBaseDelay,
            sleepHandler: sleepHandler
        )
        let latencyMs = HTTPTransportHelper.elapsedMs(since: start)

        return PingResult(
            ok: true,
            provider: .anthropic,
            model: model,
            latencyMs: latencyMs,
            message: "Anthropic (\(model)) responded in \(latencyMs) ms."
        )
    }
}

/// Offline zero-key scripted planner supporting both Act dry-run and Guide annotation demonstrations.
public final class DemoScriptedClient: VisionPlannerClient, @unchecked Sendable {
    public init() {}

    public func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        try await Task.sleep(for: .milliseconds(90))
        let steeredNote = request.steeringDirectives.isEmpty
            ? ""
            : " (honoring live steering: \(request.steeringDirectives.joined(separator: "; ")))"

        if request.step == 1 {
            if request.interactionMode == .guide {
                let args = """
                {"target":{"x":500,"y":360},"style":"callout","label":"Demo highlight — Zeus Guide Mode\(steeredNote)","duration_seconds":8}
                """
                return PlannerResponse(
                    toolCalls: [ToolCallPayload(name: "annotate", argumentsJSON: args)],
                    assistantText: "Highlighting the target control with a non-intrusive Skydive callout.",
                    modelUsed: "demo-scripted",
                    latencyMs: 90
                )
            } else {
                // Uses flattened {x, y} format intentionally to demonstrate DeskDive PR #103 tolerance.
                let args = """
                {"target":{"x":500,"y":360}}
                """
                return PlannerResponse(
                    toolCalls: [ToolCallPayload(name: "click", argumentsJSON: args)],
                    assistantText: "Planning safe demo click at center of target region\(steeredNote).",
                    modelUsed: "demo-scripted",
                    latencyMs: 90
                )
            }
        }

        let summary = request.interactionMode == .guide
            ? "Guide demo complete: annotated the target control without clicking\(steeredNote)."
            : "Act demo complete: previewed safe click at (500, 360)\(steeredNote)."
        let doneArgsData = try JSONSerialization.data(withJSONObject: ["summary": summary])
        let doneArgs = String(data: doneArgsData, encoding: .utf8) ?? "{\"summary\":\"Done\"}"
        return PlannerResponse(
            toolCalls: [ToolCallPayload(name: "done", argumentsJSON: doneArgs)],
            assistantText: summary,
            modelUsed: "demo-scripted",
            latencyMs: 90
        )
    }

    public func ping() async throws -> PingResult {
        PingResult(
            ok: true,
            provider: .demo,
            model: "demo-scripted",
            latencyMs: 1,
            message: "Offline Demo mode ready (no API key or network required)."
        )
    }
}

public final class FallbackVisionPlannerClient: VisionPlannerClient, @unchecked Sendable {
    private let primaryName: String
    private let primary: VisionPlannerClient
    private let fallbacks: [(provider: ProviderKind, model: String, client: VisionPlannerClient)]

    public init(primaryName: String, primary: VisionPlannerClient,
                fallbacks: [(provider: ProviderKind, model: String, client: VisionPlannerClient)]) {
        self.primaryName = primaryName
        self.primary = primary
        self.fallbacks = fallbacks
    }

    public func ping() async throws -> PingResult { try await primary.ping() }

    public func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        try Task.checkCancellation()
        do {
            return try await primary.planNextStep(request: request)
        } catch let err {
            if err is CancellationError || (err as? URLError)?.code == .cancelled { throw err }
            for cand in fallbacks {
                try Task.checkCancellation()
                do {
                    let result = try await cand.client.planNextStep(request: request)
                    return PlannerResponse(
                        toolCalls: result.toolCalls, assistantText: result.assistantText,
                        modelUsed: result.modelUsed, latencyMs: result.latencyMs,
                        fallbackNotice: "Switched to \(cand.provider.displayName) (\(cand.model)) after \(primaryName) failed: \(err.localizedDescription)"
                    )
                } catch {
                    if error is CancellationError || (error as? URLError)?.code == .cancelled { throw error }
                }
            }
            try Task.checkCancellation()
            throw err
        }
    }
}

public enum ProviderFactory {
    public static func buildSingleClient(
        provider: ProviderKind, model: String, baseURL: String, apiKey: String?, session: URLSession = .shared
    ) -> VisionPlannerClient {
        switch provider {
        case .demo: return DemoScriptedClient()
        case .anthropic: return AnthropicClient(baseURL: baseURL, model: model, apiKey: apiKey, session: session)
        default:
            return OpenAICompatibleClient(provider: provider, baseURL: baseURL, model: model,
                                          apiKey: provider.isLocalOnly ? nil : apiKey, session: session)
        }
    }

    public static func makeClient(
        config: ZeusConfig,
        keychain: KeychainStore = KeychainStore()
    ) -> VisionPlannerClient {
        let provider = config.provider
        let key = provider.isLocalOnly || provider == .demo ? nil : keychain.resolveCredential(for: provider).apiKey
        let primary = buildSingleClient(provider: provider, model: config.model, baseURL: config.resolvedBaseURL(), apiKey: key)
        guard config.autoFallbackEnabled, provider != .demo, !provider.isLocalOnly,
              !config.fallbackChain.isEmpty else { return primary }
        var clients: [(provider: ProviderKind, model: String, client: VisionPlannerClient)] = []
        for entry in config.fallbackChain where entry.enabled && (entry.provider != provider || entry.model != config.model) {
            let credential = entry.provider.requiresAPIKey ? keychain.resolveCredential(for: entry.provider) : nil
            guard !entry.provider.requiresAPIKey || credential?.isPresent == true else { continue }
            let url = entry.provider == provider ? config.resolvedBaseURL() : entry.provider.defaultBaseURL
            let client = buildSingleClient(provider: entry.provider, model: entry.model, baseURL: url, apiKey: credential?.apiKey)
            clients.append((entry.provider, entry.model, client))
        }
        guard !clients.isEmpty else { return primary }
        return FallbackVisionPlannerClient(primaryName: config.model, primary: primary, fallbacks: clients)
    }
}

public enum FreeLLMAPIDiscovery {
    public static func discover(
        baseURL: String = ProviderKind.freellmapi.defaultBaseURL,
        apiKey: String? = nil
    ) async -> (reachable: Bool, models: [String]) {
        let trimmed = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        guard let url = URL(string: "\(trimmed)/models") else {
            return (false, [])
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 1.8
        if let apiKey, !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            request.setValue("Bearer \(apiKey.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return (false, [])
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                return (true, [])
            }
            guard (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rows = json["data"] as? [[String: Any]] else {
                return (false, [])
            }
            let ids = rows.compactMap { $0["id"] as? String }.sorted()
            return (true, ids)
        } catch {
            return (false, [])
        }
    }
}

public enum OllamaDiscovery {
    public static func discover(baseURL: String = "http://127.0.0.1:11434") async -> (reachable: Bool, models: [OllamaModelInfo]) {
        guard let url = URL(string: "\(baseURL)/api/tags") else {
            return (false, [])
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 1.5

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rawModels = json["models"] as? [[String: Any]] else {
                return (false, [])
            }
            let models: [OllamaModelInfo] = rawModels.compactMap { item in
                guard let name = item["name"] as? String else { return nil }
                let size = (item["size"] as? NSNumber)?.int64Value ?? 0
                return OllamaModelInfo(
                    name: name,
                    sizeBytes: size,
                    supportsVision: ModelCatalog.isLikelyVisionModel(name: name)
                )
            }
            return (true, models)
        } catch {
            return (false, [])
        }
    }
}
