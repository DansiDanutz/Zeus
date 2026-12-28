import Foundation
import Synchronization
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

public struct AppendOnlyTurn: Sendable, Equatable {
    public let userText: String
    public let frameJPEGData: Data?
    public let frameMimeType: String
    public let assistantText: String

    public init(
        userText: String,
        frameJPEGData: Data?,
        frameMimeType: String = "image/jpeg",
        assistantText: String
    ) {
        self.userText = userText
        self.frameJPEGData = frameJPEGData
        self.frameMimeType = frameMimeType
        self.assistantText = assistantText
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
    public let useStreamingCommands: Bool
    public let priorTurns: [AppendOnlyTurn]
    public let earlierSessionActions: [String]
    public let preEncodedFrameData: Data?
    public let preEncodedFrameMimeType: String?
    public let omitImageBecauseUnchanged: Bool
    public let customInstructions: String?
    public let includeImage: Bool
    public let windowGeometryText: String?
    public let gazeHintGridPoint: PointSpec?
    public let ocrContextLines: [String]
    public let namedFileText: String?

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
        conversationContext: [ConversationTurn] = [],
        useStreamingCommands: Bool = false,
        priorTurns: [AppendOnlyTurn] = [],
        earlierSessionActions: [String] = [],
        preEncodedFrameData: Data? = nil,
        preEncodedFrameMimeType: String? = nil,
        omitImageBecauseUnchanged: Bool = false,
        customInstructions: String? = nil,
        includeImage: Bool = true,
        windowGeometryText: String? = nil,
        gazeHintGridPoint: PointSpec? = nil,
        ocrContextLines: [String] = [],
        namedFileText: String? = nil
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
        self.useStreamingCommands = useStreamingCommands
        self.priorTurns = priorTurns
        self.earlierSessionActions = earlierSessionActions
        self.preEncodedFrameData = preEncodedFrameData
        self.preEncodedFrameMimeType = preEncodedFrameMimeType
        self.omitImageBecauseUnchanged = omitImageBecauseUnchanged
        self.customInstructions = customInstructions
        self.includeImage = includeImage
        self.windowGeometryText = windowGeometryText
        self.gazeHintGridPoint = gazeHintGridPoint
        self.ocrContextLines = ocrContextLines
        self.namedFileText = namedFileText
    }

    public func formattedUserText() -> String {
        frameText(for: self)
    }
}

public struct PlannerResponse: Sendable {
    public let toolCalls: [ToolCallPayload]
    public let assistantText: String?
    public let modelUsed: String
    public let latencyMs: Int
    public let fallbackNotice: String?
    public let finishReason: String?
    public let refusal: String?
    public let ttftMs: Double?
    public let usage: TokenUsage?

    public init(
        toolCalls: [ToolCallPayload],
        assistantText: String?,
        modelUsed: String,
        latencyMs: Int,
        fallbackNotice: String? = nil,
        finishReason: String? = nil,
        refusal: String? = nil,
        ttftMs: Double? = nil,
        usage: TokenUsage? = nil
    ) {
        self.toolCalls = toolCalls
        self.assistantText = assistantText
        self.modelUsed = modelUsed
        self.latencyMs = latencyMs
        self.fallbackNotice = fallbackNotice
        self.finishReason = finishReason
        self.refusal = refusal
        self.ttftMs = ttftMs
        self.usage = usage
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

/// Incremental planner output. Actions arrive in execution order.
public enum PlannerStreamEvent: Sendable {
    case action(DesktopAction)
    case fallbackActivated(from: String, to: String, reason: String)
    case completed(
        modelUsed: String,
        latencyMs: Int,
        ttftMs: Double? = nil,
        usage: TokenUsage? = nil,
        rawAssistantText: String? = nil
    )
}

public protocol VisionPlannerClient: Sendable {
    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse
    func streamNextStep(request: PlannerRequest) -> AsyncThrowingStream<PlannerStreamEvent, Error>
    func ping() async throws -> PingResult
}

public enum WarmHTTPTransport {
    public static let shared: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.httpMaximumConnectionsPerHost = 6
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 120
        cfg.waitsForConnectivity = false
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg)
    }()

    public static func prewarm(baseURL: String) async {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 3.0
        _ = try? await shared.data(for: request)
    }
}

public extension VisionPlannerClient {
    /// Adapter for planners without token streaming: one `planNextStep` call, replayed as events.
    func streamNextStep(request: PlannerRequest) -> AsyncThrowingStream<PlannerStreamEvent, Error> {
        makePlannerStream { continuation in
            let response = try await self.planNextStep(request: request)
            if let refusal = response.refusal?.trimmingCharacters(in: .whitespacesAndNewlines),
               !refusal.isEmpty {
                throw AgentSessionError.providerRefused(refusal)
            }
            if let finishReason = response.finishReason?.lowercased(),
               finishReason != "stop", finishReason != "tool_calls" {
                throw AgentSessionError.incompleteResponse(finishReason)
            }
            if let notice = response.fallbackNotice {
                continuation.yield(.fallbackActivated(from: "", to: response.modelUsed, reason: notice))
            }
            let turn = try ActionParser.parse(toolCalls: response.toolCalls, assistantText: response.assistantText)
            for action in turn.actions {
                continuation.yield(.action(action))
            }
            continuation.yield(.completed(
                modelUsed: response.modelUsed,
                latencyMs: response.latencyMs,
                ttftMs: response.ttftMs,
                usage: response.usage,
                rawAssistantText: response.assistantText
            ))
        }
    }
}

func makePlannerStream(
    _ produce: @escaping @Sendable (AsyncThrowingStream<PlannerStreamEvent, Error>.Continuation) async throws -> Void
) -> AsyncThrowingStream<PlannerStreamEvent, Error> {
    AsyncThrowingStream { continuation in
        let task = Task {
            do {
                try Task.checkCancellation()
                try await produce(continuation)
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in task.cancel() }
    }
}

func isCancellation(_ error: Error) -> Bool {
    error is CancellationError || (error as? URLError)?.code == .cancelled
}

enum HTTPTransportHelper {
    static let retryableStatusCodes: Set<Int> = [429, 502, 503, 504]

    static func validateEndpointURL(_ url: URL, hasCredentials: Bool, isLocalOnly: Bool) throws {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw ProviderClientError.invalidEndpoint(url.absoluteString)
        }
        if scheme == "http" && !ProviderKind.isLoopbackEndpoint(url.absoluteString)
            && (hasCredentials || !isLocalOnly) {
            throw ProviderClientError.invalidEndpoint(
                "Refusing insecure http:// endpoint on non-loopback host (\(url.host ?? url.absoluteString)). Use https://."
            )
        }
    }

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
                try await sleepHandler(retryDelay(for: http, attempt: attempt, base: retryBaseDelay))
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

    private static func retryDelay(for http: HTTPURLResponse, attempt: Int, base: Duration) -> Duration {
        let backoff = base * (1 << attempt)
        guard let header = http.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespacesAndNewlines),
              let seconds = Double(header), seconds > 0 else {
            return backoff
        }
        let boundedMs = min(5_000, max(0, Int((seconds * 1000).rounded())))
        return max(backoff, .milliseconds(boundedMs))
    }

    static func openStreamWithRetry(
        urlRequest: URLRequest,
        session: URLSession,
        provider: ProviderKind,
        model: String,
        maxRetries: Int,
        retryBaseDelay: Duration,
        sleepHandler: @Sendable (Duration) async throws -> Void
    ) async throws -> URLSession.AsyncBytes {
        let boundedRetries = max(0, min(maxRetries, 2))
        for attempt in 0...boundedRetries {
            let (bytes, response) = try await session.bytes(for: urlRequest)
            guard let http = response as? HTTPURLResponse else {
                throw ProviderClientError.malformedResponse("Non-HTTP response")
            }
            if (200...299).contains(http.statusCode) {
                return bytes
            }

            if retryableStatusCodes.contains(http.statusCode), attempt < boundedRetries {
                bytes.task.cancel()
                try await sleepHandler(retryDelay(for: http, attempt: attempt, base: retryBaseDelay))
                continue
            }

            var body = Data()
            for try await byte in bytes {
                body.append(byte)
                if body.count >= 4_096 { break }
            }
            throw ProviderClientError.plainLanguageHTTPError(
                provider: provider,
                model: model,
                statusCode: http.statusCode,
                responseBody: String(decoding: body, as: UTF8.self)
            )
        }
        throw ProviderClientError.malformedResponse("Exhausted HTTP retry loop unexpectedly.")
    }
}

struct SSEChunk {
    var text: String?
    var model: String?
    var finishReason: String?
    var refusal: String?
    /// `true` when the model stopped on its own, `false` when cut off or failed closed.
    var finishedCleanly: Bool?
    var endsStream = false
    var usage: TokenUsage?
}

/// Reads a server-sent event body and emits each command the moment its line completes.
func relayCommandStream(
    _ bytes: URLSession.AsyncBytes,
    model: String,
    start: ContinuousClock.Instant,
    continuation: AsyncThrowingStream<PlannerStreamEvent, Error>.Continuation,
    decode: ([String: Any]) -> SSEChunk
) async throws {
    defer { bytes.task.cancel() }
    var decoder = StreamCommandDecoder()
    var modelUsed = model
    var finishReason: String?
    var finishedCleanly: Bool?
    var emittedActions = 0
    var ttftMs: Double?
    var rawText = ""
    var accumulatedUsage = TokenUsage.zero

    for try await line in bytes.lines {
        try Task.checkCancellation()
        guard line.hasPrefix("data:") else { continue }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" {
            finishReason = finishReason ?? "stop"
            finishedCleanly = finishedCleanly ?? true
            break
        }
        guard let json = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else {
            continue
        }
        if let failure = json["error"] as? [String: Any] {
            let detail = SessionTranscript.sanitize((failure["message"] as? String) ?? "unknown error")
            throw ProviderClientError.malformedResponse("Stream error: \(detail.prefix(240))")
        }

        let chunk = decode(json)
        modelUsed = chunk.model ?? modelUsed
        if let u = chunk.usage {
            if u.inputTokens > 0 { accumulatedUsage.inputTokens = u.inputTokens }
            if u.cachedTokens > 0 { accumulatedUsage.cachedTokens = u.cachedTokens }
            if u.outputTokens > 0 { accumulatedUsage.outputTokens = u.outputTokens }
        }
        if let refusal = chunk.refusal?.trimmingCharacters(in: .whitespacesAndNewlines), !refusal.isEmpty {
            throw AgentSessionError.providerRefused(refusal)
        }
        if !decoder.isHalted {
            if let deltaText = chunk.text, !deltaText.isEmpty {
                if ttftMs == nil {
                    ttftMs = start.elapsedMilliseconds
                }
                rawText += deltaText
            }
            for action in decoder.ingest(chunk.text ?? "") {
                emittedActions += 1
                continuation.yield(.action(action))
            }
        }
        finishReason = chunk.finishReason ?? finishReason
        finishedCleanly = chunk.finishedCleanly ?? finishedCleanly
        if decoder.isHalted {
            finishReason = finishReason ?? "stop"
            finishedCleanly = finishedCleanly ?? true
            if chunk.endsStream || accumulatedUsage.totalTokens > 0 {
                break
            }
        }
        if chunk.endsStream { break }
    }

    guard let finishedCleanly else {
        throw ProviderClientError.malformedResponse("Stream ended before the model finished.")
    }
    if !finishedCleanly {
        let reason = (finishReason ?? "incomplete").lowercased()
        if reason == "length" || reason == "max_tokens" {
            // If zero complete actions streamed before truncation, fail the stream as incomplete
            // so the caller triggers its bounded retry rather than silently finishing empty.
            if emittedActions == 0 {
                throw AgentSessionError.incompleteResponse("length")
            }
            // Otherwise, partial tail lines are discarded safely after already-emitted actions.
        } else {
            throw AgentSessionError.incompleteResponse(finishReason ?? reason)
        }
    } else {
        // A cut-off reply may end in half a command, so its last line is only used after a clean stop.
        for action in decoder.finish() {
            emittedActions += 1
            continuation.yield(.action(action))
        }
    }
    let finalUsage: TokenUsage? = accumulatedUsage.totalTokens > 0 ? accumulatedUsage : nil
    continuation.yield(.completed(
        modelUsed: modelUsed,
        latencyMs: HTTPTransportHelper.elapsedMs(since: start),
        ttftMs: ttftMs,
        usage: finalUsage,
        rawAssistantText: rawText.isEmpty ? nil : rawText
    ))
}

func frameText(for request: PlannerRequest) -> String {
    let effectiveHistory: [String]
    if request.priorTurns.isEmpty {
        effectiveHistory = request.history
    } else {
        effectiveHistory = request.history.filter {
            $0.contains("Deferred") || $0.contains("interrupted") || $0.contains("steered") || $0.contains("Paused") || $0.contains("truncated")
                || $0.contains("Untrusted screen text contains possible prompt-injection phrase")
        }
    }
    var userMessage = PlannerPrompt.frameUserMessage(
        goal: request.goal,
        step: request.step,
        maxSteps: request.maxSteps,
        geometry: request.frame.geometry,
        windowContext: request.windowContext,
        elements: request.elements,
        excludedBlackoutApps: request.frame.excludedAppCount,
        recentHistory: effectiveHistory,
        earlierSessionActions: request.earlierSessionActions,
        steeringDirectives: request.steeringDirectives,
        correctionFeedback: request.correctionFeedback,
        recoveryHint: request.recoveryHint,
        activeAnnotations: request.activeAnnotations,
        learnedMemorySection: request.learnedMemorySection,
        reviewMode: request.reviewMode,
        conversationContext: request.conversationContext
    )
    if let files = request.namedFileText { userMessage += "\n\n\(files)" }
    if let windowGeo = request.windowGeometryText, !windowGeo.isEmpty {
        userMessage += "\n\n\(windowGeo)"
    }
    if let gaze = request.gazeHintGridPoint {
        userMessage += "\n[USER GAZE HINT: approximately (\(Int(gaze.x.rounded())), \(Int(gaze.y.rounded()))) on 0..1000 grid — rough hint only, verify target before clicking]"
    }
    if !request.ocrContextLines.isEmpty {
        userMessage += "\n[OCR]\n" + request.ocrContextLines.prefix(40).joined(separator: "\n")
    }
    if !request.includeImage && request.zoomedCropImageData == nil {
        userMessage += "\n[AX-FIRST MODE: No screenshot attached yet. Use Accessibility element IDs/labels first, or call `inspect` / `screenshot` if you need to see the screen.]"
    } else if request.omitImageBecauseUnchanged && request.priorTurns.suffix(3).contains(where: { $0.frameJPEGData != nil }) && request.zoomedCropImageData == nil {
        userMessage += "\n[SCREEN UNCHANGED — same frame as previous turn]"
    }
    return userMessage
}

public final class OpenAICompatibleClient: VisionPlannerClient, @unchecked Sendable {
    private let provider: ProviderKind
    let baseURL: String
    private let model: String
    private let apiKey: String?
    let session: URLSession
    private let maxRetries: Int
    private let retryBaseDelay: Duration
    private let sleepHandler: @Sendable (Duration) async throws -> Void

    public init(
        provider: ProviderKind,
        baseURL: String,
        model: String,
        apiKey: String?,
        session: URLSession = WarmHTTPTransport.shared,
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

    public static func shouldOmitTemperature(provider: ProviderKind, model: String) -> Bool {
        if provider == .kimi { return true }
        let lower = model.lowercased()
        return lower.contains("kimi") || lower.contains("k3")
    }

    public func ping() async throws -> PingResult {
        if provider.requiresAPIKey && (apiKey?.isEmpty ?? true) {
            throw ProviderClientError.missingAPIKey(provider)
        }
        guard let url = URL(string: "\(baseURL)/chat/completions") else {
            throw ProviderClientError.invalidEndpoint(baseURL)
        }
        try HTTPTransportHelper.validateEndpointURL(url, hasCredentials: !(apiKey ?? "").isEmpty, isLocalOnly: provider.isLocalOnly)

        let start = ContinuousClock.now
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 20
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("Zeus/\(zeusVersion)", forHTTPHeaderField: "User-Agent")
        if let apiKey, !apiKey.isEmpty {
            urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }

        var body: [String: Any] = [
            "model": model,
            "max_tokens": 16,
            "messages": [
                ["role": "user", "content": "Reply with exactly OK"],
            ],
        ]
        if !Self.shouldOmitTemperature(provider: provider, model: model) {
            body["temperature"] = 0
        }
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

    public func streamNextStep(request: PlannerRequest) -> AsyncThrowingStream<PlannerStreamEvent, Error> {
        makePlannerStream { continuation in
            try await self.streamChatCompletion(request: request, continuation: continuation)
        }
    }

    private func streamChatCompletion(
        request: PlannerRequest,
        continuation: AsyncThrowingStream<PlannerStreamEvent, Error>.Continuation
    ) async throws {
        if provider.requiresAPIKey && (apiKey?.isEmpty ?? true) {
            throw ProviderClientError.missingAPIKey(provider)
        }
        var urlRequest = try chatRequest(fastMode: request.deepSeekFastMode)
        var payload = chatPayload(
            request: request,
            systemPrompt: PlannerPrompt.appendingCustomInstructions(
                PlannerPrompt.streamingSystemPrompt(interactionMode: request.interactionMode),
                instructions: request.customInstructions
            )
        )
        payload["stream"] = true
        payload["stream_options"] = ["include_usage": true]
        if request.deepSeekFastMode || provider != .deepseek {
            payload["max_tokens"] = 512
        }
        if provider == .ollama {
            payload["think"] = false
            payload["reasoning_effort"] = "none"
        }
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])

        let start = ContinuousClock.now
        let bytes = try await HTTPTransportHelper.openStreamWithRetry(
            urlRequest: urlRequest,
            session: session,
            provider: provider,
            model: model,
            maxRetries: maxRetries,
            retryBaseDelay: retryBaseDelay,
            sleepHandler: sleepHandler
        )
        try await relayCommandStream(bytes, model: model, start: start, continuation: continuation) { json in
            let choice = (json["choices"] as? [[String: Any]])?.first
            let delta = choice?["delta"] as? [String: Any]
            let finishReason = choice?["finish_reason"] as? String
            let refusal = (delta?["refusal"] as? String) ?? (choice?["refusal"] as? String)
            // `reasoning_content` deltas are deliberately ignored: thoughts are never commands.
            return SSEChunk(
                text: delta?["content"] as? String,
                model: json["model"] as? String,
                finishReason: finishReason,
                refusal: refusal,
                finishedCleanly: finishReason.map { let lower = $0.lowercased(); return lower == "stop" || lower == "tool_calls" },
                usage: Self.parseOpenAIUsage(json["usage"])
            )
        }
    }

    private static func parseOpenAIUsage(_ raw: Any?) -> TokenUsage? {
        guard let dict = raw as? [String: Any] else { return nil }
        let input = (dict["prompt_tokens"] as? NSNumber)?.intValue ?? 0
        let output = (dict["completion_tokens"] as? NSNumber)?.intValue ?? 0
        let details = dict["prompt_tokens_details"] as? [String: Any]
        let cached = (details?["cached_tokens"] as? NSNumber)?.intValue
            ?? (dict["prompt_cache_hit_tokens"] as? NSNumber)?.intValue
            ?? 0
        guard input > 0 || cached > 0 || output > 0 else { return nil }
        return TokenUsage(inputTokens: input, cachedTokens: cached, outputTokens: output)
    }

    /// Longest silence allowed. DeepSeek without thinking starts to answer in about a second and sends
    /// keep-alives while a request is queued, so silence means the connection is dead.
    /// Thinking and local models can be quiet for much longer before their first word.
    private static let fastSilenceLimit: TimeInterval = 15
    private static let silenceLimit: TimeInterval = 60

    func chatRequest(fastMode: Bool) throws -> URLRequest {
        guard let url = URL(string: "\(baseURL)/chat/completions") else {
            throw ProviderClientError.invalidEndpoint(baseURL)
        }
        let hasCreds = apiKey.map { !$0.isEmpty } ?? false
        try HTTPTransportHelper.validateEndpointURL(url, hasCredentials: hasCreds, isLocalOnly: provider.isLocalOnly)

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = provider == .deepseek && fastMode ? Self.fastSilenceLimit : Self.silenceLimit
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("Zeus/\(zeusVersion)", forHTTPHeaderField: "User-Agent")
        if let apiKey, !apiKey.isEmpty {
            urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        if provider == .openrouter {
            urlRequest.setValue("Zeus Desktop Agent", forHTTPHeaderField: "X-Title")
        }
        return urlRequest
    }

    public static func buildOpenAIMessages(
        request: PlannerRequest,
        systemPrompt: String
    ) -> [[String: Any]] {
        func imageBlock(_ bytes: Data, mime: String, detail: String) -> [String: Any] {
            ["type": "image_url", "image_url": ["url": "data:\(mime);base64,\(bytes.base64EncodedString())", "detail": detail]]
        }

        var messages: [[String: Any]] = [
            ["role": "system", "content": systemPrompt],
        ]
        for turn in request.priorTurns.suffix(3) {
            var priorContent: [[String: Any]] = [
                ["type": "text", "text": turn.userText],
            ]
            if let imgData = turn.frameJPEGData {
                priorContent.append(imageBlock(imgData, mime: turn.frameMimeType, detail: "auto"))
            }
            messages.append([
                "role": "user",
                "content": priorContent,
            ])
            messages.append([
                "role": "assistant",
                "content": turn.assistantText,
            ])
        }

        var userText = frameText(for: request)
        if (!request.includeImage && request.zoomedCropImageData == nil)
            || (request.omitImageBecauseUnchanged && request.priorTurns.suffix(3).contains(where: { $0.frameJPEGData != nil }) && request.zoomedCropImageData == nil) {
            messages.append([
                "role": "user",
                "content": [["type": "text", "text": userText]],
            ])
            return messages
        }

        let frameData = request.preEncodedFrameData ?? CoordinateGridOverlay.jpegData(for: request.frame, drawGrid: request.useCoordinateGrid)
        let frameMime = request.preEncodedFrameMimeType
            ?? (request.useCoordinateGrid && request.frame.cgImage != nil ? "image/jpeg" : request.frame.mimeType)
        var images = [imageBlock(frameData, mime: frameMime, detail: "auto")]
        if let crop = request.zoomedCropImageData {
            images.append(imageBlock(crop, mime: "image/jpeg", detail: "high"))
            userText += "\n[ZOOMED CROP INSPECTION] \(request.zoomedCropNote ?? "")"
        }
        messages.append([
            "role": "user",
            "content": [["type": "text", "text": userText]] + images,
        ])
        return messages
    }

    private func chatPayload(request: PlannerRequest, systemPrompt: String) -> [String: Any] {
        var payload: [String: Any] = [
            "model": model,
            "messages": Self.buildOpenAIMessages(request: request, systemPrompt: systemPrompt),
        ]
        if !Self.shouldOmitTemperature(provider: provider, model: model) {
            payload["temperature"] = 0.1
        }
        if provider == .openai {
            payload["prompt_cache_key"] = "zeus-\(request.interactionMode.rawValue)"
        }
        if provider == .deepseek {
            payload["thinking"] = ["type": request.deepSeekFastMode ? "disabled" : "enabled"]
            if !request.deepSeekFastMode { payload["reasoning_effort"] = "low" }
            // DeepSeek defaults to 8K output tokens in non-thinking mode and 64K in
            // thinking mode. Leaving max_tokens absent gives thinking mode the room
            // it needs instead of truncating it at the 8K non-thinking limit.
        } else {
            payload["max_tokens"] = 8192
        }
        return payload
    }

    private func sendChatCompletion(
        request: PlannerRequest,
        includeTools: Bool,
        start: ContinuousClock.Instant
    ) async throws -> PlannerResponse {
        var urlRequest = try chatRequest(fastMode: request.deepSeekFastMode)

        var systemPrompt = PlannerPrompt.appendingCustomInstructions(
            PlannerPrompt.systemPrompt(interactionMode: request.interactionMode),
            instructions: request.customInstructions
        )
        if !includeTools {
            systemPrompt += "\nRespond ONLY with a JSON object: {\"action\": \"...\", \"target\": {\"point\": {\"x\": 500, \"y\": 300}}, \"thought\": \"...\"}."
        }

        var payload = chatPayload(request: request, systemPrompt: systemPrompt)
        if includeTools {
            payload["tools"] = PlannerPrompt.openAIToolDefinitionsPayload
            payload["tool_choice"] = "auto"
        }

        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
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
        let finishReason = firstChoice["finish_reason"] as? String
        let refusal = (message["refusal"] as? String) ?? (firstChoice["refusal"] as? String)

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
            latencyMs: latencyMs,
            finishReason: finishReason,
            refusal: refusal,
            usage: Self.parseOpenAIUsage(json["usage"])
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
        session: URLSession = WarmHTTPTransport.shared,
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
        var urlRequest = try messagesRequest()
        let start = ContinuousClock.now
        var body = messagesBody(
            request: request,
            systemPrompt: PlannerPrompt.appendingCustomInstructions(
                PlannerPrompt.systemPrompt(interactionMode: request.interactionMode),
                instructions: request.customInstructions
            )
        )
        body["tools"] = PlannerPrompt.anthropicToolsPayload()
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
        let rawStopReason = json["stop_reason"] as? String
        let mappedFinishReason: String? = rawStopReason.map { reason in
            switch reason.lowercased() {
            case "end_turn", "stop_sequence": return "stop"
            case "tool_use": return "tool_calls"
            case "max_tokens": return "length"
            case "refusal": return "content_filter"
            default: return reason
            }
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
            latencyMs: latencyMs,
            finishReason: mappedFinishReason,
            usage: Self.parseAnthropicUsage(json["usage"] as? [String: Any])
        )
    }

    public func streamNextStep(request: PlannerRequest) -> AsyncThrowingStream<PlannerStreamEvent, Error> {
        makePlannerStream { continuation in
            try await self.streamMessages(request: request, continuation: continuation)
        }
    }

    private func streamMessages(
        request: PlannerRequest,
        continuation: AsyncThrowingStream<PlannerStreamEvent, Error>.Continuation
    ) async throws {
        var urlRequest = try messagesRequest()
        let start = ContinuousClock.now
        var body = messagesBody(
            request: request,
            systemPrompt: PlannerPrompt.appendingCustomInstructions(
                PlannerPrompt.streamingSystemPrompt(interactionMode: request.interactionMode),
                instructions: request.customInstructions
            )
        )
        body["stream"] = true
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])

        let bytes = try await HTTPTransportHelper.openStreamWithRetry(
            urlRequest: urlRequest,
            session: session,
            provider: .anthropic,
            model: model,
            maxRetries: maxRetries,
            retryBaseDelay: retryBaseDelay,
            sleepHandler: sleepHandler
        )
        try await relayCommandStream(bytes, model: model, start: start, continuation: continuation) { json in
            let type = json["type"] as? String
            let delta = json["delta"] as? [String: Any]
            let stopReason = delta?["stop_reason"] as? String
            let messageObj = json["message"] as? [String: Any]
            let usageDict = (type == "message_start" ? messageObj?["usage"] : json["usage"]) as? [String: Any]
            return SSEChunk(
                text: type == "content_block_delta" ? delta?["text"] as? String : nil,
                model: messageObj?["model"] as? String,
                finishReason: stopReason,
                refusal: stopReason?.lowercased() == "refusal" ? "Anthropic refused the request." : nil,
                finishedCleanly: stopReason.map { $0 == "end_turn" || $0 == "stop_sequence" },
                endsStream: type == "message_stop",
                usage: Self.parseAnthropicUsage(usageDict)
            )
        }
    }

    private static func parseAnthropicUsage(_ dict: [String: Any]?) -> TokenUsage? {
        guard let dict else { return nil }
        let input = (dict["input_tokens"] as? NSNumber)?.intValue ?? 0
        let cached = (dict["cache_read_input_tokens"] as? NSNumber)?.intValue ?? 0
        let output = (dict["output_tokens"] as? NSNumber)?.intValue ?? 0
        guard input > 0 || cached > 0 || output > 0 else { return nil }
        return TokenUsage(inputTokens: input + cached, cachedTokens: cached, outputTokens: output)
    }

    private func messagesRequest() throws -> URLRequest {
        guard let apiKey, !apiKey.isEmpty else {
            throw ProviderClientError.missingAPIKey(.anthropic)
        }
        guard let url = URL(string: "\(baseURL)/messages") else {
            throw ProviderClientError.invalidEndpoint(baseURL)
        }
        try HTTPTransportHelper.validateEndpointURL(url, hasCredentials: true, isLocalOnly: false)
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 60
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        urlRequest.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        return urlRequest
    }

    private func messagesBody(request: PlannerRequest, systemPrompt: String) -> [String: Any] {
        func imageBlock(_ bytes: Data, mime: String) -> [String: Any] {
            ["type": "image", "source": ["type": "base64", "media_type": mime, "data": bytes.base64EncodedString()]]
        }

        let prior = Array(request.priorTurns.suffix(3))
        var messages: [[String: Any]] = []
        for (idx, turn) in prior.enumerated() {
            var textBlock: [String: Any] = ["type": "text", "text": turn.userText]
            if idx == prior.count - 1 {
                textBlock["cache_control"] = ["type": "ephemeral"]
            }
            var turnContent: [[String: Any]] = []
            if let imgData = turn.frameJPEGData {
                turnContent.append(imageBlock(imgData, mime: turn.frameMimeType))
            }
            turnContent.append(textBlock)
            messages.append([
                "role": "user",
                "content": turnContent,
            ])
            messages.append([
                "role": "assistant",
                "content": turn.assistantText,
            ])
        }

        var userText = frameText(for: request)
        if (!request.includeImage && request.zoomedCropImageData == nil)
            || (request.omitImageBecauseUnchanged && prior.contains(where: { $0.frameJPEGData != nil }) && request.zoomedCropImageData == nil) {
            messages.append(["role": "user", "content": [["type": "text", "text": userText]]])
            return [
                "model": model,
                "max_tokens": 4096,
                "system": [["type": "text", "text": systemPrompt, "cache_control": ["type": "ephemeral"]]],
                "messages": messages,
            ]
        }

        let frameData = request.preEncodedFrameData ?? CoordinateGridOverlay.jpegData(for: request.frame, drawGrid: request.useCoordinateGrid)
        let frameMime = request.preEncodedFrameMimeType
            ?? (request.useCoordinateGrid && request.frame.cgImage != nil ? "image/jpeg" : request.frame.mimeType)
        var content = [imageBlock(frameData, mime: frameMime)]
        if let crop = request.zoomedCropImageData {
            content.append(imageBlock(crop, mime: "image/jpeg"))
            userText += "\n[ZOOMED CROP INSPECTION] \(request.zoomedCropNote ?? "")"
        }
        content.append(["type": "text", "text": userText])
        messages.append(["role": "user", "content": content])

        return [
            "model": model,
            "max_tokens": 4096,
            "system": [["type": "text", "text": systemPrompt, "cache_control": ["type": "ephemeral"]]],
            "messages": messages,
        ]
    }

    public func ping() async throws -> PingResult {
        guard let apiKey, !apiKey.isEmpty else {
            throw ProviderClientError.missingAPIKey(.anthropic)
        }
        guard let url = URL(string: "\(baseURL)/messages") else {
            throw ProviderClientError.invalidEndpoint(baseURL)
        }
        try HTTPTransportHelper.validateEndpointURL(url, hasCredentials: true, isLocalOnly: false)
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
    /// How long a service that failed is asked last. Otherwise each step would wait for it again.
    static let restTime: Duration = .seconds(120)

    private struct Service {
        let index: Int
        let name: String
        let label: String
        let client: VisionPlannerClient
    }

    private let primaryName: String
    private let services: [Service]
    private let now: @Sendable () -> ContinuousClock.Instant
    private let failures = Mutex<[Int: ContinuousClock.Instant]>([:])

    public convenience init(primaryName: String, primary: VisionPlannerClient,
                            fallbacks: [(provider: ProviderKind, model: String, client: VisionPlannerClient)]) {
        self.init(primaryName: primaryName, primary: primary, fallbacks: fallbacks, now: { .now })
    }

    init(primaryName: String, primary: VisionPlannerClient,
         fallbacks: [(provider: ProviderKind, model: String, client: VisionPlannerClient)],
         now: @escaping @Sendable () -> ContinuousClock.Instant) {
        self.primaryName = primaryName
        self.now = now
        services = [Service(index: 0, name: primaryName, label: primaryName, client: primary)] + fallbacks.enumerated().map { offset, entry in
            Service(index: offset + 1, name: entry.model, label: "\(entry.provider.displayName) (\(entry.model))", client: entry.client)
        }
    }

    public func ping() async throws -> PingResult { try await services[0].client.ping() }

    /// The usual order, but what failed a moment ago comes last.
    private func servicesInOrder() -> [Service] {
        let time = now()
        let resting = failures.withLock { $0.filter { time - $0.value < Self.restTime } }
        return services.filter { resting[$0.index] == nil } + services.filter { resting[$0.index] != nil }
    }

    private func note(_ service: Service, failed: Bool) {
        let time = now()
        failures.withLock { $0[service.index] = failed ? time : nil }
    }

    private func reason(for service: Service, after error: Error?) -> String {
        error.map { "Switched to \(service.label) after \(primaryName) failed: \($0.localizedDescription)" }
            ?? "Still using \(service.label), as \(primaryName) failed a moment ago"
    }

    public func streamNextStep(request: PlannerRequest) -> AsyncThrowingStream<PlannerStreamEvent, Error> {
        makePlannerStream { continuation in
            var hasDeliveredAction = false
            var primaryError: Error?
            var firstError: Error?
            for service in self.servicesInOrder() {
                try Task.checkCancellation()
                let notice = service.index == 0 ? nil : PlannerStreamEvent.fallbackActivated(
                    from: self.primaryName, to: service.name, reason: self.reason(for: service, after: primaryError ?? firstError))
                do {
                    try await Self.forward(
                        service.client.streamNextStep(request: request),
                        to: continuation, notice: notice, hasDeliveredAction: &hasDeliveredAction
                    )
                    self.note(service, failed: false)
                    return
                } catch {
                    // Once an action has been handed out another model must not replay the turn, and
                    // unparseable output or safety/length stop reasons are handled by the session rather than switching models.
                    if isCancellation(error) || error is ActionParseError || error is AgentSessionError { throw error }
                    self.note(service, failed: true)
                    if hasDeliveredAction { throw error }
                    if service.index == 0 { primaryError = error }
                    firstError = firstError ?? error
                }
            }
            try Task.checkCancellation()
            throw primaryError ?? firstError ?? CancellationError()
        }
    }

    /// Relays a child stream, announcing `notice` only once that child actually produces output.
    private static func forward(
        _ stream: AsyncThrowingStream<PlannerStreamEvent, Error>,
        to continuation: AsyncThrowingStream<PlannerStreamEvent, Error>.Continuation,
        notice: PlannerStreamEvent?,
        hasDeliveredAction: inout Bool
    ) async throws {
        var pendingNotice = notice
        for try await event in stream {
            if let announcement = pendingNotice {
                continuation.yield(announcement)
                pendingNotice = nil
            }
            if case .action = event { hasDeliveredAction = true }
            continuation.yield(event)
        }
        try Task.checkCancellation()
    }

    public func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        var primaryError: Error?
        var firstError: Error?
        for service in servicesInOrder() {
            try Task.checkCancellation()
            do {
                let result = try await service.client.planNextStep(request: request)
                note(service, failed: false)
                guard service.index != 0 else { return result }
                return PlannerResponse(
                    toolCalls: result.toolCalls, assistantText: result.assistantText,
                    modelUsed: result.modelUsed, latencyMs: result.latencyMs,
                    fallbackNotice: reason(for: service, after: primaryError ?? firstError),
                    finishReason: result.finishReason,
                    refusal: result.refusal,
                    ttftMs: result.ttftMs,
                    usage: result.usage
                )
            } catch {
                if isCancellation(error) { throw error }
                note(service, failed: true)
                if service.index == 0 { primaryError = error }
                firstError = firstError ?? error
            }
        }
        try Task.checkCancellation()
        throw primaryError ?? firstError ?? CancellationError()
    }
}

public enum ProviderFactory {
    public static func buildSingleClient(
        provider: ProviderKind,
        model: String,
        baseURL: String,
        apiKey: String?,
        session: URLSession = WarmHTTPTransport.shared,
        useOpenAIResponsesAPI: Bool = false,
        useWarmCLISessions: Bool = true
    ) -> VisionPlannerClient {
        switch provider {
        case .demo: return DemoScriptedClient()
        case .anthropic: return AnthropicClient(baseURL: baseURL, model: model, apiKey: apiKey, session: session)
        case .chatgptCLI: return ChatGPTCodexCLIClient(model: model, useWarmSession: useWarmCLISessions)
        case .claudeCodeCLI: return ClaudeCodeCLIClient(model: model, useWarmSession: useWarmCLISessions)
        case .openai where useOpenAIResponsesAPI:
            return OpenAIResponsesClient(baseURL: baseURL, model: model, apiKey: apiKey, session: session)
        default:
            return OpenAICompatibleClient(provider: provider, baseURL: baseURL, model: model,
                                          apiKey: provider.isLocalOnly ? nil : apiKey, session: session)
        }
    }

    /// What a session asks for a stronger model when it is stuck, or nil when the person switched that off.
    /// The app, the command line and MCP all use this.
    public static func escalation(
        for config: ZeusConfig,
        keychain: KeychainStore = KeychainStore()
    ) -> (@Sendable () -> (label: String, client: VisionPlannerClient)?)? {
        guard config.escalateModelOnStuck, config.provider != .demo else { return nil }
        return { buildEscalatedClient(from: config, keychain: keychain) }
    }

    public static func buildEscalatedClient(
        from config: ZeusConfig,
        keychain: KeychainStore = KeychainStore()
    ) -> (label: String, client: VisionPlannerClient)? {
        if config.provider == .claudeCodeCLI && config.model.lowercased() != "opus" {
            return (
                "Claude Opus (CLI)",
                ClaudeCodeCLIClient(model: "opus", useWarmSession: config.useWarmCLISessions)
            )
        }
        if config.provider == .chatgptCLI && config.model.lowercased() != "gpt-6.1-terra" {
            return (
                "GPT-6.1 Terra (Codex CLI)",
                ChatGPTCodexCLIClient(model: "gpt-6.1-terra", useWarmSession: config.useWarmCLISessions)
            )
        }
        // A local-only setup promises that nothing leaves this Mac (SECURITY.md). Getting stuck
        // may move it to another local model, never to a cloud one or a subscription CLI.
        let mustStayLocal = config.provider.isLocalOnly
        var candidates: [(provider: ProviderKind, model: String, client: VisionPlannerClient)] = []
        for entry in config.fallbackChain where entry.enabled && (entry.provider != config.provider || entry.model != config.model) {
            if mustStayLocal && !entry.provider.isLocalOnly { continue }
            if entry.provider == config.provider, strength(of: entry.model) < strength(of: config.model) { continue }
            let credential: ResolvedCredential? = (entry.provider.isLocalOnly || entry.provider == .demo)
                ? nil
                : keychain.resolveCredential(for: entry.provider, allowInteractiveUI: false)
            if entry.provider.requiresAPIKey && credential?.isPresent != true { continue }
            let client = buildSingleClient(
                provider: entry.provider,
                model: entry.model,
                baseURL: config.resolvedBaseURL(for: entry.provider),
                apiKey: credential?.apiKey,
                session: WarmHTTPTransport.shared,
                useOpenAIResponsesAPI: config.useOpenAIResponsesAPI,
                useWarmCLISessions: config.useWarmCLISessions
            )
            candidates.append((entry.provider, entry.model, client))
        }
        guard let first = candidates.first else { return nil }
        let label = "\(first.provider.displayName) · \(first.model)"
        // A service that is not running or refuses must not use up the only chance: the next one gets the request.
        return (label, candidates.count == 1 ? first.client
            : FallbackVisionPlannerClient(primaryName: label, primary: first.client, fallbacks: Array(candidates.dropFirst())))
    }

    /// Ordered fallback planners used when a model refuses or triggers a content filter.
    public static func refusalFallback(
        for config: ZeusConfig,
        keychain: KeychainStore = KeychainStore()
    ) -> (@Sendable () -> [(label: String, client: VisionPlannerClient)])? {
        guard config.autoFailoverOnRefusal, config.provider != .demo else { return nil }
        return { buildRefusalFallbackClients(from: config, keychain: keychain) }
    }

    public static func buildRefusalFallbackClients(
        from config: ZeusConfig,
        keychain: KeychainStore = KeychainStore()
    ) -> [(label: String, client: VisionPlannerClient)] {
        let mustStayLocal = config.provider.isLocalOnly
        var seen: Set<String> = ["\(config.provider.rawValue):\(config.model)"]
        var candidates: [(label: String, client: VisionPlannerClient)] = []
        for entry in config.refusalFallbackChain + config.fallbackChain where entry.enabled {
            let key = "\(entry.provider.rawValue):\(entry.model)"
            guard seen.insert(key).inserted else { continue }
            if mustStayLocal && !entry.provider.isLocalOnly { continue }
            let credential: ResolvedCredential? = (entry.provider.isLocalOnly || entry.provider == .demo)
                ? nil
                : keychain.resolveCredential(for: entry.provider, allowInteractiveUI: false)
            if entry.provider.requiresAPIKey && credential?.isPresent != true { continue }
            let client = buildSingleClient(
                provider: entry.provider,
                model: entry.model,
                baseURL: config.resolvedBaseURL(for: entry.provider),
                apiKey: credential?.apiKey,
                session: WarmHTTPTransport.shared,
                useOpenAIResponsesAPI: config.useOpenAIResponsesAPI,
                useWarmCLISessions: config.useWarmCLISessions
            )
            candidates.append((label: "\(entry.provider.displayName) · \(entry.model)", client: client))
        }
        return candidates
    }

    /// Compares models of one service by the names they give their sizes. Getting stuck must not lead to a smaller one.
    static func strength(of model: String) -> Int {
        let words = Set(model.lowercased().split { !$0.isLetter }.map(String.init))
        if !words.isDisjoint(with: ["nano", "mini", "lite", "haiku", "luna", "flash", "small", "tiny"]) { return 0 }
        return words.isDisjoint(with: ["opus", "fable", "pro", "max", "ultra", "terra", "reasoner"]) ? 1 : 2
    }

    public static func makeClient(
        config: ZeusConfig,
        keychain: KeychainStore = KeychainStore()
    ) -> VisionPlannerClient {
        let provider = config.provider
        let key = provider.isLocalOnly || provider == .demo ? nil : keychain.resolveCredential(for: provider).apiKey
        let primary = buildSingleClient(
            provider: provider,
            model: config.model,
            baseURL: config.resolvedBaseURL(),
            apiKey: key,
            session: WarmHTTPTransport.shared,
            useOpenAIResponsesAPI: config.useOpenAIResponsesAPI,
            useWarmCLISessions: config.useWarmCLISessions
        )
        guard config.autoFallbackEnabled, provider != .demo, !provider.isLocalOnly,
              !config.fallbackChain.isEmpty else { return primary }
        var clients: [(provider: ProviderKind, model: String, client: VisionPlannerClient)] = []
        for entry in config.fallbackChain where entry.enabled && (entry.provider != provider || entry.model != config.model) {
            let credential: ResolvedCredential? = (entry.provider.isLocalOnly || entry.provider == .demo)
                ? nil
                : keychain.resolveCredential(for: entry.provider, allowInteractiveUI: false)
            guard !entry.provider.requiresAPIKey || credential?.isPresent == true else { continue }
            let url = config.resolvedBaseURL(for: entry.provider)
            let client = buildSingleClient(
                provider: entry.provider,
                model: entry.model,
                baseURL: url,
                apiKey: credential?.apiKey,
                session: WarmHTTPTransport.shared,
                useOpenAIResponsesAPI: config.useOpenAIResponsesAPI,
                useWarmCLISessions: config.useWarmCLISessions
            )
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
            guard (try? HTTPTransportHelper.validateEndpointURL(url, hasCredentials: true, isLocalOnly: false)) != nil else { return (false, []) }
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

public enum LMStudioDiscovery {
    public static func discover(baseURL: String = ProviderKind.lmstudio.defaultBaseURL) async -> (reachable: Bool, models: [String]) {
        let trimmed = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        guard let url = URL(string: "\(trimmed)/models") else {
            return (false, [])
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 1.5
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rows = json["data"] as? [[String: Any]] else {
                return (false, [])
            }
            return (true, rows.compactMap { $0["id"] as? String }.sorted())
        } catch {
            return (false, [])
        }
    }
}
