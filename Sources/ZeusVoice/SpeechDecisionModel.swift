import Foundation
import ZeusCore

public enum SpeechDecisionKind: String, Codable, Sendable {
    case background
    case addressed
    case done
    case risky
}

/// Cheap local decision tier for live voice: "is this speech for me?",
/// "is the user done?", and "is this instruction risky?" — the deterministic
/// analogue of Skydive's audio-token decision model. Designed to answer in
/// microseconds before any speech reaches a planner or a cloud model.
public struct SpeechDecision: Sendable, Equatable {
    public let kind: SpeechDecisionKind
    public let addressedConfidence: Double
    public let isAddressedToMe: Bool
    public let isDone: Bool
    public let isRisky: Bool
    public let matchedRiskTerms: [String]
    public let reasons: [String]
    public let source: String

    public init(
        kind: SpeechDecisionKind,
        addressedConfidence: Double,
        isAddressedToMe: Bool,
        isDone: Bool,
        isRisky: Bool,
        matchedRiskTerms: [String] = [],
        reasons: [String] = [],
        source: String = "rules"
    ) {
        self.kind = kind
        self.addressedConfidence = min(max(addressedConfidence, 0.0), 1.0)
        self.isAddressedToMe = isAddressedToMe
        self.isDone = isDone
        self.isRisky = isRisky
        self.matchedRiskTerms = matchedRiskTerms
        self.reasons = reasons
        self.source = source
    }
}

public enum SpeechDecisionModel {
    public static let defaultThreshold: Double = 0.55

    public static func evaluate(
        _ rawTranscript: String,
        isRunning: Bool = false,
        hasPendingConfirmation: Bool = false,
        threshold: Double = defaultThreshold
    ) -> SpeechDecision {
        let cleaned = VoiceIntentRouter.stripNoiseTags(rawTranscript)
        let normalized = normalize(cleaned)
        let words = normalized.split(separator: " ").map(String.init)
        guard !words.isEmpty else {
            return SpeechDecision(
                kind: .background,
                addressedConfidence: 0,
                isAddressedToMe: false,
                isDone: false,
                isRisky: false,
                reasons: ["empty"]
            )
        }

        var score = 0.0
        var reasons: [String] = []

        let hasWakeWord = words.contains("zeus")
        if hasWakeWord {
            score = max(score, 0.93)
            reasons.append("wake:zeus")
        }

        let requiresImmediateAnswer = hasPendingConfirmation && approvalOrDenialPhrases.contains(normalized)
        if requiresImmediateAnswer {
            score = max(score, 0.95)
            reasons.append("pending-confirmation")
        }

        if reflexivePhrases.contains(normalized) {
            score = max(score, 0.92)
            reasons.append("reflex")
        }

        let cueMatched = cuePhrasesContains(normalized)
        if cueMatched {
            score += 0.28
            reasons.append("cue")
        }

        if let first = words.first, commandVerbs.contains(first) {
            score += cueMatched ? 0.30 : 0.46
            reasons.append("imperative:\(first)")
            if words.count > 6 && words.count <= 12 {
                score += 0.10
                reasons.append("imperative-medium")
            }
        } else if cueMatched, words.contains(where: { commandVerbs.contains($0) }) {
            score += 0.30
            reasons.append("cue+verb")
        } else if words.contains(where: { commandVerbs.contains($0) }) {
            score += 0.10
        }

        if words.count <= 6 {
            score += 0.12
            reasons.append("short")
        }
        if words.count <= 3 {
            score += 0.05
        }
        if words.count >= 14 && !hasWakeWord && !cueMatched {
            score -= 0.12
            reasons.append("long")
        }
        if words.contains("please") {
            score += 0.06
        }
        score = min(max(score, 0.0), 0.99)

        let donePhrase = donePhrasesContains(normalized)
        let isDone = donePhrase && (isRunning || hasWakeWord || hasPendingConfirmation)
        if donePhrase {
            reasons.append("done-phrase")
            if isDone { score = max(score, 0.85) }
        }

        let matchedRisks = riskyTerms.filter { term in
            normalized == term || normalized.contains(" \(term) ") || normalized.hasPrefix(term + " ") || normalized.hasSuffix(" " + term)
        }
        let isRisky = !matchedRisks.isEmpty
        if isRisky {
            reasons.append("risky:\(matchedRisks.joined(separator: ","))")
        }

        let isAddressed = score >= threshold || isDone
        let kind: SpeechDecisionKind
        if isDone {
            kind = .done
        } else if isAddressed && isRisky {
            kind = .risky
        } else if isAddressed {
            kind = .addressed
        } else {
            kind = .background
        }

        return SpeechDecision(
            kind: kind,
            addressedConfidence: isAddressed ? max(score, threshold) : score,
            isAddressedToMe: isAddressed,
            isDone: isDone,
            isRisky: isRisky,
            matchedRiskTerms: matchedRisks,
            reasons: reasons
        )
    }

    /// Combines a local rule decision with an external first-token probability
    /// (e.g. Ollama `logprobs`), used when the rules are uncertain.
    public static func combining(
        rules: SpeechDecision,
        pAddressed: Double,
        threshold: Double = defaultThreshold
    ) -> SpeechDecision {
        let p = min(max(pAddressed, 0.0), 1.0)
        let isAddressed = p >= threshold || rules.isDone
        let confidence: Double
        if isAddressed {
            confidence = max(rules.addressedConfidence, p)
        } else {
            confidence = min(rules.addressedConfidence, p)
        }
        let kind: SpeechDecisionKind
        if rules.isDone {
            kind = .done
        } else if isAddressed && rules.isRisky {
            kind = .risky
        } else if isAddressed {
            kind = .addressed
        } else {
            kind = .background
        }
        return SpeechDecision(
            kind: kind,
            addressedConfidence: confidence,
            isAddressedToMe: isAddressed,
            isDone: rules.isDone,
            isRisky: rules.isRisky,
            matchedRiskTerms: rules.matchedRiskTerms,
            reasons: rules.reasons + ["ollama:p=\(String(format: "%.2f", p))"],
            source: "rules+ollama"
        )
    }

    public static func normalize(_ text: String) -> String {
        let lower = text.lowercased()
        let allowed = CharacterSet.alphanumerics.union(.whitespaces)
        let mapped = lower.unicodeScalars.map { allowed.contains($0) ? Character($0) : " " }
        return String(mapped)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func containsPhrase(_ normalized: String, phrase: String) -> Bool {
        normalized == phrase
            || normalized.hasPrefix(phrase + " ")
            || normalized.hasSuffix(" " + phrase)
            || normalized.contains(" " + phrase + " ")
    }

    private static func cuePhrasesContains(_ normalized: String) -> Bool {
        cuePhrases.contains { containsPhrase(normalized, phrase: $0) }
    }

    private static func donePhrasesContains(_ normalized: String) -> Bool {
        let trimmed = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        if donePhrases.contains(trimmed) { return true }
        let conditionalLeads = ["when", "once", "after", "if"]
        return donePhrases.contains { phrase in
            guard phrase.contains(" "), containsPhrase(trimmed, phrase: phrase) else { return false }
            return !conditionalLeads.contains { lead in
                containsPhrase(trimmed, phrase: "\(lead) \(phrase)")
            }
        }
    }

    public static let approvalOrDenialPhrases: Set<String> = [
        "yes", "yeah", "yep", "yes please", "allow", "allow once", "approve", "confirm",
        "go ahead", "do it", "ok", "okay", "proceed",
        "no", "nope", "deny", "reject", "cancel", "dont", "don t", "never",
        "allow all", "allow session", "always allow", "allow always",
    ]

    public static let reflexivePhrases: Set<String> = [
        "stop", "stop zeus", "emergency stop", "cancel", "cancel task", "abort", "abort task", "halt",
        "pause", "pause zeus", "hold on", "wait", "wait a second", "freeze",
        "resume", "continue", "keep going", "unpause", "go on", "resume zeus",
        "guide mode", "switch to guide", "switch to guide mode", "turn on guide mode",
        "act mode", "switch to act", "switch to act mode", "turn on act mode",
    ]

    public static let commandVerbs: Set<String> = [
        "click", "double", "right", "open", "launch", "type", "press", "hotkey", "scroll",
        "move", "drag", "go", "switch", "close", "take", "show", "make", "write", "find",
        "search", "copy", "paste", "delete", "remove", "send", "play", "pause", "stop",
        "draw", "annotate", "explain", "tell", "set", "turn", "focus", "select", "highlight",
        "zoom", "save", "export", "refresh", "reload", "fill", "enter", "submit", "add",
        "create", "rename", "book", "schedule", "call", "read", "summarize", "summarise",
    ]

    public static let cuePhrases: [String] = [
        "can you", "could you", "would you", "will you", "please", "lets", "let s",
        "go ahead", "i want you to", "i need you to", "help me", "hey zeus", "ok zeus",
        "i d like you to",
    ]

    public static let donePhrases: Set<String> = [
        "thats it", "that s it", "that is it", "thats all", "that s all", "that is all",
        "we are done", "we re done", "were done", "all done", "im done", "i m done",
        "i am done", "done now", "finish up", "finish it up", "you can stop",
        "you can stop now", "stop now", "we are finished", "we re finished",
        "thats enough", "that s enough", "thats all thank you", "that s all thank you",
        "thats all thanks", "that s all thanks", "perfect thanks", "great thanks thats all",
        "stop there", "stop right there", "okay stop", "ok stop", "please stop",
        "stop please", "stop doing that", "good enough", "that is good enough",
        "thats good enough", "that s good enough", "never mind", "nevermind",
        "leave it", "leave it there", "hold it there", "you are done", "you re done",
        "youre done", "done for now", "all good now", "all good thanks",
    ]

    public static let riskyTerms: [String] = [
        "delete", "remove", "trash", "erase", "overwrite", "replace", "format", "wipe",
        "send", "submit", "post", "publish", "reply", "share", "pay", "buy", "purchase",
        "order", "checkout", "transfer", "donate", "subscribe", "unsubscribe",
        "quit", "close", "log out", "logout", "sign out", "shut down", "shutdown",
        "restart", "reboot", "uninstall", "reset", "cancel", "confirm", "install",
    ]
}
