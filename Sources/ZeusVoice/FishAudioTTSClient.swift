import Foundation

public enum FishAudioTTSError: Error, LocalizedError, Sendable {
    case missingAPIKey
    case emptyText
    case invalidURL
    case httpError(Int, String)
    case emptyAudio

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            "Fish Studio API key is missing. Add it in Settings → Voice & Workflows or set FISH_API_KEY."
        case .emptyText:
            "Cannot synthesize empty text."
        case .invalidURL:
            "Invalid Fish Audio API URL."
        case let .httpError(code, body):
            "Fish Audio API HTTP \(code): \(body)"
        case .emptyAudio:
            "Fish Audio API returned empty audio data."
        }
    }
}

public struct FishAudioTTSClient: Sendable {
    public static let defaultEndpoint = "https://api.fish.audio/v1/tts"

    private let session: URLSession

    public init() {
        self.init(session: .shared)
    }

    init(session: URLSession) {
        self.session = session
    }

    public static func buildRequest(
        text: String,
        apiKey: String,
        model: String = "s2-pro",
        referenceID: String? = nil,
        format: String = "mp3"
    ) throws -> URLRequest {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else {
            throw FishAudioTTSError.emptyText
        }
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw FishAudioTTSError.missingAPIKey
        }
        guard let url = URL(string: defaultEndpoint) else {
            throw FishAudioTTSError.invalidURL
        }

        let resolvedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let modelHeader = resolvedModel.isEmpty ? "s2-pro" : resolvedModel

        var body: [String: Any] = [
            "text": trimmedText,
            "format": format,
            "latency": "balanced",
        ]
        if let ref = referenceID?.trimmingCharacters(in: .whitespacesAndNewlines), !ref.isEmpty {
            body["reference_id"] = ref
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(modelHeader, forHTTPHeaderField: "model")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    public func synthesize(
        text: String,
        apiKey: String,
        model: String = "s2-pro",
        referenceID: String? = nil,
        format: String = "mp3"
    ) async throws -> URL {
        let request = try Self.buildRequest(
            text: text,
            apiKey: apiKey,
            model: model,
            referenceID: referenceID,
            format: format
        )
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw FishAudioTTSError.httpError(0, "Non-HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            let errText = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw FishAudioTTSError.httpError(http.statusCode, String(errText.prefix(240)))
        }
        guard !data.isEmpty else {
            throw FishAudioTTSError.emptyAudio
        }

        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-fish-\(UUID().uuidString).\(format)")
        try data.write(to: outURL, options: .atomic)
        return outURL
    }
}
