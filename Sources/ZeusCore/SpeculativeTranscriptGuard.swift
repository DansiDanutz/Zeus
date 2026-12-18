import Foundation

/// Pure-Swift partial-transcript stability detector and late-negation validator shared
/// between `ZeusVoice` and `ZeusBrain`.
public struct StablePartialClauseDetector: Sendable {
    private static let trailingBlockedWords: Set<String> = [
        "um", "uh", "er", "ah", "no", "not", "don't", "dont",
        "wait", "actually", "instead", "cancel", "stop", "never",
    ]

    private var previousNormalized: String = ""
    private var lastEmittedNormalized: String = ""

    public init() {}

    public mutating func reset() {
        previousNormalized = ""
        lastEmittedNormalized = ""
    }

    /// Returns a speculative candidate only after two consecutive partials stabilize on
    /// the same normalized prefix (>= 3 words, >= 12 chars) without trailing hesitation/negation.
    public mutating func ingest(partial raw: String) -> String? {
        let normalized = SpeculativeTranscriptGuard.normalize(raw)
        defer { previousNormalized = normalized }

        guard !normalized.isEmpty,
              normalized.count >= 12 else {
            return nil
        }

        let words = normalized.split(separator: " ").map(String.init)
        guard words.count >= 3 else {
            return nil
        }
        if let lastWord = words.last, Self.trailingBlockedWords.contains(lastWord) {
            return nil
        }

        let prevWords = previousNormalized.split(separator: " ").map(String.init)
        let common = zip(words, prevWords).prefix(while: { $0.0 == $0.1 }).map(\.0)
        guard common.count >= 3 else {
            return nil
        }

        let stablePrefix = common.joined(separator: " ")
        guard stablePrefix.count >= 12 else {
            return nil
        }
        if let tail = common.last, Self.trailingBlockedWords.contains(tail) {
            return nil
        }
        if !lastEmittedNormalized.isEmpty,
           stablePrefix == lastEmittedNormalized || stablePrefix.hasPrefix(lastEmittedNormalized + " ") {
            return nil
        }

        lastEmittedNormalized = stablePrefix
        return stablePrefix
    }
}

public enum SpeculativeTranscriptGuard {
    private static let negationOrPivotWords: Set<String> = [
        "no", "not", "don't", "dont", "doesn't", "doesnt",
        "wait", "actually", "instead", "cancel", "stop",
        "never", "except", "but", "forget", "scratch",
    ]

    public static func normalize(_ raw: String) -> String {
        let lower = raw.lowercased()
            .replacingOccurrences(of: #"[^\p{L}\p{N}'\s]"#, with: " ", options: .regularExpression)
        let tokens = lower.split(whereSeparator: { $0.isWhitespace })
        return tokens.joined(separator: " ")
    }

    /// Ensures a parked pre-plan from a speculative partial transcript is safe to reuse
    /// when the final utterance arrives (rejects any late negation, correction, or pivot).
    public static func isFinalCompatible(speculative: String, final: String) -> Bool {
        let specNorm = normalize(speculative)
        let finalNorm = normalize(final)
        guard !specNorm.isEmpty, !finalNorm.isEmpty else {
            return false
        }
        if finalNorm == specNorm {
            return !containsNegationOrPivot(in: finalNorm)
        }
        guard finalNorm.hasPrefix(specNorm + " ") else {
            return false
        }
        let suffix = String(finalNorm.dropFirst(specNorm.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        return !containsNegationOrPivot(in: suffix)
    }

    private static func containsNegationOrPivot(in normalizedText: String) -> Bool {
        let words = normalizedText.split(separator: " ").map(String.init)
        return words.contains { negationOrPivotWords.contains($0) }
    }
}
