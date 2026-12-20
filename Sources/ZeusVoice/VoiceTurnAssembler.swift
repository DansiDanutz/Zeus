import Foundation
import ZeusCore

public enum TurnAssemblyDecision: Equatable, Sendable {
    case dispatch(String)
    case hold(buffered: String, waitSeconds: Double)
}

/// Coalesces accidental mid-sentence VAD pauses into a single natural command
/// when a spoken fragment ends mid-thought (e.g., "Can you write me...", "in the..."),
/// while dispatching reflexes and complete requests immediately.
public struct VoiceTurnAssembler: Sendable {
    public var holdWaitSeconds: Double
    public var maxFragments: Int
    public var maxBufferedChars: Int

    private var fragments: [String] = []
    private var lastUpdateAt: Date?

    public init(
        holdWaitSeconds: Double = 1.8,
        maxFragments: Int = 3,
        maxBufferedChars: Int = 220
    ) {
        self.holdWaitSeconds = holdWaitSeconds
        self.maxFragments = maxFragments
        self.maxBufferedChars = maxBufferedChars
    }

    public var currentBufferedText: String? {
        guard !fragments.isEmpty else { return nil }
        return Self.joinFragments(fragments)
    }

    public mutating func reset() {
        fragments.removeAll()
        lastUpdateAt = nil
    }

    public mutating func flush() -> String? {
        guard !fragments.isEmpty else { return nil }
        let merged = Self.joinFragments(fragments)
        reset()
        return merged.isEmpty ? nil : merged
    }

    public mutating func ingest(
        _ fragment: String,
        isRunning: Bool = false,
        isPaused: Bool = false,
        hasPendingConfirmation: Bool = false,
        now: Date = Date()
    ) -> TurnAssemblyDecision {
        let cleaned = VoiceIntentRouter.stripNoiseTags(fragment)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            return .dispatch(flush() ?? "")
        }

        // Reflexes (stop, pause, resume, yes/no approval, mode switch) NEVER wait.
        let intent = VoiceIntentRouter.classify(
            cleaned,
            isRunning: isRunning,
            isPaused: isPaused,
            hasPendingConfirmation: hasPendingConfirmation
        )
        if case .command = intent {
            // Continue into natural turn assembly below.
        } else {
            reset()
            return .dispatch(cleaned)
        }

        if let prevTime = lastUpdateAt, now.timeIntervalSince(prevTime) > 8.0 {
            fragments.removeAll()
        }

        fragments.append(cleaned)
        lastUpdateAt = now
        let merged = Self.joinFragments(fragments)

        let reachedBudget = fragments.count >= maxFragments || merged.count >= maxBufferedChars
        if reachedBudget || !Self.looksIncomplete(merged) {
            reset()
            return .dispatch(merged)
        }

        return .hold(buffered: merged, waitSeconds: holdWaitSeconds)
    }

    /// Returns true when a transcript appears cut off mid-clause (ellipsis, comma,
    /// dangling preposition/article/conjunction, or brief transitive verb tail).
    public static func looksIncomplete(_ transcript: String) -> Bool {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        if trimmed.hasSuffix("...") || trimmed.hasSuffix("…") ||
            trimmed.hasSuffix(",") || trimmed.hasSuffix("—") ||
            trimmed.hasSuffix("-") || trimmed.hasSuffix(";") {
            return true
        }

        let withoutTerminalPunct = trimmed.trimmingCharacters(
            in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines)
        )
        let words = withoutTerminalPunct
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
        guard let lastWordRaw = words.last else { return false }
        let lastWord = lastWordRaw.lowercased()

        if danglingWords.contains(lastWord) {
            return true
        }

        // Short unresolved indirect-object / transitive openings like "Can you write me", "Show me"
        if words.count <= 5 && lastWord == "me" && words.count >= 2 {
            let prev = words[words.count - 2].lowercased()
            return ditransitiveMeVerbs.contains(prev)
        }
        if words.count <= 5 && danglingShortTailWords.contains(lastWord) {
            return true
        }

        return false
    }

    private static func joinFragments(_ parts: [String]) -> String {
        var result = ""
        for raw in parts {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if result.isEmpty {
                result = trimmed
                continue
            }
            // Strip soft mid-sentence pause punctuation added by Whisper on split chunks.
            if result.hasSuffix("...") || result.hasSuffix("…") {
                result = String(result.dropLast(result.hasSuffix("...") ? 3 : 1))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            } else if (result.hasSuffix("?") || result.hasSuffix(".")) && looksDanglingBeforeContinuation(result) {
                result = String(result.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            result += " " + trimmed
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func looksDanglingBeforeContinuation(_ fragment: String) -> Bool {
        let stripped = fragment.trimmingCharacters(
            in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines)
        )
        let words = stripped.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        guard let last = words.last?.lowercased() else { return false }
        if danglingWords.contains(last) { return true }
        if words.count <= 5 && last == "me" && words.count >= 2 {
            return ditransitiveMeVerbs.contains(words[words.count - 2].lowercased())
        }
        return words.count <= 5 && danglingShortTailWords.contains(last)
    }

    private static let danglingWords: Set<String> = [
        "to", "in", "on", "at", "of", "for", "with", "without",
        "the", "a", "an", "and", "or", "but", "that", "where",
        "when", "which", "who", "whom", "whose", "about", "from",
        "into", "onto", "my", "this", "your", "our", "their",
        "then", "um", "uh", "so", "also", "called", "because",
    ]

    private static let ditransitiveMeVerbs: Set<String> = [
        "write", "tell", "show", "send", "give", "read", "make", "find",
    ]

    private static let danglingShortTailWords: Set<String> = [
        "write", "send", "open", "click", "make", "build", "create", "show", "tell",
    ]
}
