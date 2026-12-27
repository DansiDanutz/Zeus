import Foundation

/// Zeus replaces what could be a key by "[REDACTED]" before the AI sees it. The AI must not type that back,
/// unless the person wants exactly those letters as a marker.
enum HiddenText {
    static let marker = "[REDACTED"

    static func isAskedFor(_ text: String, in requests: [String]) -> Bool {
        // In an address it always stands for a part that was hidden.
        if text.contains(/(?:\w:\/\/|www\.|\w\.\w)\S*\[REDACTED/) { return false }
        let markers = text.matches(of: /\[REDACTED[^\]\s]*\]?/).map { String($0.output) }
        return !markers.isEmpty && markers.allSatisfy { isAskedFor(marker: $0, in: requests) }
    }

    /// Exactly this marker, not a similar one such as "[REDACTED_KEY]".
    private static func isAskedFor(marker: String, in requests: [String]) -> Bool {
        requests.contains { request in
            request.split(whereSeparator: { ".!?\n".contains($0) }).contains { sentence in
                sentence.matches(of: /\[REDACTED[^\]\s]*\]?/).contains { $0.output == marker && isWanted(after: sentence[..<$0.range.lowerBound]) }
                    && !sentence.contains(/^\W*(?:why|what|how|when|where|who|did|does|is|was)\b/.ignoresCase())
            }
        }
    }

    /// The last thing said before the marker is to write it, and not to leave it out: "use [A], not [B]".
    private static func isWanted(after words: Substring) -> Bool {
        guard let verb = words.matches(of: /\b(?:use|write|type|insert|enter|put|paste|replace|mark|add|fill)\b/.ignoresCase()).last else { return false }
        let clauseStart = words[..<verb.range.lowerBound].lastIndex { ",;:".contains($0) } ?? words.startIndex
        return !words[clauseStart...].contains(/\b(?:not|never|no|without|avoid|except|instead of|rather than|don['\u2019]t)\b/.ignoresCase())
    }
}
