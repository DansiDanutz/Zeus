import Foundation
import ZeusCore

public enum VoiceIntent: Equatable, Sendable {
    case ignore
    case emergencyStop
    case pause
    case resume
    case approveOnce
    case approveSession
    case denyConfirmation
    case switchMode(InteractionMode)
    case startTalk
    case command(String)
}

public enum VoiceIntentRouter {
    /// Strips Whisper non-speech tokens (e.g. `[BLANK_AUDIO]`, `(music)`, `[silence]`)
    /// and surrounding punctuation/whitespace to classify hands-free voice commands and reflexes.
    public static func classify(
        _ rawTranscript: String,
        isRunning: Bool,
        isPaused: Bool,
        hasPendingConfirmation: Bool
    ) -> VoiceIntent {
        let cleaned = stripNoiseTags(rawTranscript)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return .ignore }

        let alphaNumOnly = cleaned.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        guard alphaNumOnly.count >= 2 else { return .ignore }

        let normalized = normalizeForCommandMatch(cleaned)

        if hasPendingConfirmation {
            if sessionApprovePhrases.contains(normalized) {
                return .approveSession
            }
            if onceApprovePhrases.contains(normalized) {
                return .approveOnce
            }
            if denyPhrases.contains(normalized) {
                return .denyConfirmation
            }
        }

        if isRunning {
            if stopPhrases.contains(normalized) {
                return .emergencyStop
            }
            if isPaused && resumePhrases.contains(normalized) {
                return .resume
            }
            if !isPaused && pausePhrases.contains(normalized) {
                return .pause
            }
            if resumePhrases.contains(normalized) && isPaused == false {
                // Allow idempotent resume reflex cleanly.
                return .resume
            }
        }

        if guideModePhrases.contains(normalized) {
            return .switchMode(.guide)
        }
        if actModePhrases.contains(normalized) {
            return .switchMode(.act)
        }
        if talkModePhrases.contains(normalized) {
            return .startTalk
        }

        return .command(cleaned)
    }

    /// "Now do it": a request that names no task itself, only what was just discussed.
    public static func isGoAhead(_ transcript: String) -> Bool {
        let filler: Set<String> = ["ok", "okay", "yes", "yeah", "now", "then", "please", "zeus", "alright", "great", "good", "so", "and"]
        let core = normalizeForCommandMatch(stripNoiseTags(transcript)).split(separator: " ").map(String.init)
            .filter { !filler.contains($0) }.joined(separator: " ")
        return goAheadPhrases.contains(core)
    }

    /// Without the filler words, so "go ahead and do it" is "go ahead do it".
    private static let goAheadPhrases: Set<String> = [
        "do it", "do that", "do this", "do it for me", "do that for me", "go ahead", "go ahead do it",
        "you do it", "do the plan", "follow the plan", "carry it out", "make it happen",
    ]

    public static func stripNoiseTags(_ text: String) -> String {
        var result = text
        let tagPatterns = [
            #"\[[^\]]*?(?:BLANK_AUDIO|SILENCE|MUSIC|APPLAUSE|LAUGHTER|NOISE|INAUDIBLE|BELL|CLICK)[^\]]*\]"#,
            #"\([^\)]*?(?:blank_audio|silence|music|applause|laughter|noise|inaudible|wind|cough|sigh|buzz|static)[^\)]*\)"#,
            #"\*[^\*]{1,24}\*"#,
        ]
        for pattern in tagPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(result.startIndex..., in: result)
                result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: " ")
            }
        }
        return result
            .components(separatedBy: CharacterSet.whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func normalizeForCommandMatch(_ text: String) -> String {
        let lower = text.lowercased()
        let allowed = CharacterSet.alphanumerics.union(.whitespaces)
        let filtered = lower.unicodeScalars.map { allowed.contains($0) ? Character($0) : " " }
        return String(filtered)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static let onceApprovePhrases: Set<String> = [
        "yes", "yeah", "yep", "yes please", "allow", "allow once",
        "approve", "confirm", "go ahead", "do it", "ok", "okay", "proceed",
    ]

    private static let sessionApprovePhrases: Set<String> = [
        "allow all", "allow session", "always allow", "allow always",
        "allow for session", "yes always", "yes allow all",
    ]

    private static let denyPhrases: Set<String> = [
        "no", "nope", "deny", "reject", "cancel", "dont", "don t", "stop", "never",
    ]

    private static let stopPhrases: Set<String> = [
        "stop", "stop zeus", "emergency stop", "cancel", "cancel task",
        "abort", "abort task", "halt",
    ]

    private static let pausePhrases: Set<String> = [
        "pause", "pause zeus", "hold on", "wait", "wait a second", "freeze",
    ]

    private static let resumePhrases: Set<String> = [
        "resume", "continue", "keep going", "unpause", "go on", "resume zeus",
    ]

    private static let guideModePhrases: Set<String> = [
        "guide mode", "switch to guide", "switch to guide mode", "turn on guide mode",
    ]

    private static let actModePhrases: Set<String> = [
        "act mode", "switch to act", "switch to act mode", "turn on act mode",
    ]

    private static let talkModePhrases: Set<String> = [
        "talk mode", "switch to talk mode", "turn on talk mode", "start talk mode",
        "conversation mode", "let's talk", "lets talk", "let s talk",
        "let's chat", "lets chat", "let s chat",
    ]
}
