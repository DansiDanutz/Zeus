import Foundation
import ZeusCore
import ZeusVoice

/// Optional first-token logprob confidence from a local Ollama model.
/// Uses `/v1/chat/completions` with `logprobs: true` + `top_logprobs` and a
/// single-token answer, then converts the first-token distribution into
/// P(addressed to the assistant). Falls back to `nil` when Ollama is
/// unreachable, the model ignores logprobs, or the answer is unparseable.
public struct OllamaLogprobClassifier: Sendable {
    public let baseURL: String
    public let model: String
    private let session: URLSession

    public init(
        baseURL: String = "http://127.0.0.1:11434/v1",
        model: String = "qwen3:4b-instruct",
        session: URLSession = .shared
    ) {
        self.baseURL = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        self.model = model
        self.session = session
    }

    public static let decisionSystemPrompt = """
    You are a fast classifier for a macOS desktop voice assistant named Zeus.
    Reply with exactly one token: YES if the transcript is addressed to the assistant (a command, question for it, follow-up, or spoken control), NO if it is background conversation not meant for the assistant.
    """

    public func probabilityYes(transcript: String) async -> Double? {
        guard let url = URL(string: "\(baseURL)/chat/completions") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 6
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "model": model,
            "messages": [
                ["role": "system", "content": Self.decisionSystemPrompt],
                ["role": "user", "content": transcript],
            ],
            "max_tokens": 1,
            "temperature": 0,
            "logprobs": true,
            "top_logprobs": 5,
        ]
        guard let payload = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        request.httpBody = payload
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else { return nil }
        return Self.parseYesProbability(from: data)
    }

    public func classify(
        _ transcript: String,
        isRunning: Bool = false,
        hasPendingConfirmation: Bool = false,
        threshold: Double = SpeechDecisionModel.defaultThreshold
    ) async -> SpeechDecision {
        let rules = SpeechDecisionModel.evaluate(
            transcript,
            isRunning: isRunning,
            hasPendingConfirmation: hasPendingConfirmation,
            threshold: threshold
        )
        // Only pay for a local model call when the deterministic rules are uncertain.
        let isAmbiguous = rules.addressedConfidence > 0.25 && rules.addressedConfidence < 0.80 && !rules.isDone
        guard isAmbiguous else { return rules }
        guard let p = await probabilityYes(transcript: transcript) else { return rules }
        return SpeechDecisionModel.combining(rules: rules, pAddressed: p, threshold: threshold)
    }

    /// Parses OpenAI/Ollama-style `choices[0].logprobs.content[0].top_logprobs`
    /// and returns the normalized probability mass of YES/NO tokens.
    public static func parseYesProbability(from data: Data) -> Double? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let first = choices.first,
              let logprobs = first["logprobs"] as? [String: Any] else { return nil }

        var entries: [(token: String, logprob: Double)] = []
        if let content = logprobs["content"] as? [[String: Any]], let firstToken = content.first,
           let top = firstToken["top_logprobs"] as? [[String: Any]] {
            for item in top {
                guard let raw = item["token"] as? String else { continue }
                let logprob = (item["logprob"] as? NSNumber)?.doubleValue ?? -1_000
                entries.append((raw, logprob))
            }
        } else if let top = logprobs["top_logprobs"] as? [[String: Any]] {
            for item in top {
                guard let raw = item["token"] as? String else { continue }
                let logprob = (item["logprob"] as? NSNumber)?.doubleValue ?? -1_000
                entries.append((raw, logprob))
            }
        }
        guard !entries.isEmpty else { return nil }

        var yesMass = 0.0
        var totalMass = 0.0
        for entry in entries {
            let probability = exp(entry.logprob)
            guard probability.isFinite, probability >= 0 else { continue }
            totalMass += probability
            let token = entry.token.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).lowercased()
            if token == "yes" || token == "y" || token == "true" {
                yesMass += probability
            }
        }
        guard totalMass > 0 else { return nil }
        return min(max(yesMass / totalMass, 0.0), 1.0)
    }
}
