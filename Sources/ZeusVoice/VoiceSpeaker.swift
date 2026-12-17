@preconcurrency import AVFoundation
import Foundation

/// Lightweight macOS Text-to-Speech speak-back speaker for Skydive/Freefall-style audio updates.
@MainActor
public final class VoiceSpeaker {
    private let synthesizer = AVSpeechSynthesizer()

    public init() {}

    public var isSpeaking: Bool {
        synthesizer.isSpeaking
    }

    public func speak(_ text: String, rate: Float = AVSpeechUtteranceDefaultSpeechRate) {
        let clean = Self.sanitizeForSpeech(text)
        guard !clean.isEmpty else { return }
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        let utterance = AVSpeechUtterance(string: clean)
        utterance.rate = rate
        synthesizer.speak(utterance)
    }

    public func stop() {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }

    /// Strips markdown formatting, code fences/backticks, URLs inside markdown links,
    /// and excessive whitespace before truncating cleanly at a word boundary.
    nonisolated public static func sanitizeForSpeech(_ text: String, maxChars: Int = 220) -> String {
        var output = text
        guard !output.isEmpty, maxChars > 0 else { return "" }

        // Replace markdown links `[label](url)` with `label`.
        if let linkRegex = try? NSRegularExpression(pattern: #"\[([^\]]+)\]\(([^)]+)\)"#) {
            let range = NSRange(output.startIndex..<output.endIndex, in: output)
            output = linkRegex.stringByReplacingMatches(in: output, range: range, withTemplate: "$1")
        }

        // Strip markdown headings, bold/italic markers, blockquotes, and inline code ticks.
        for token in ["```", "**", "__", "~~", "`"] {
            output = output.replacingOccurrences(of: token, with: "")
        }
        if let headingRegex = try? NSRegularExpression(pattern: #"(?m)^\s*(?:#{1,6}|>|[-*+])\s+"#) {
            let range = NSRange(output.startIndex..<output.endIndex, in: output)
            output = headingRegex.stringByReplacingMatches(in: output, range: range, withTemplate: "")
        }

        // Collapse newlines & repeated whitespace into single spaces.
        output = output
            .components(separatedBy: CharacterSet.whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard output.count > maxChars else { return output }

        let limitIndex = output.index(output.startIndex, offsetBy: maxChars)
        let prefix = String(output[..<limitIndex])
        if let lastSpace = prefix.lastIndex(of: " "), prefix.distance(from: prefix.startIndex, to: lastSpace) > maxChars / 2 {
            return String(prefix[..<lastSpace]) + "…"
        }
        return prefix + "…"
    }
}
