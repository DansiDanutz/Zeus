import Foundation

/// Zeus replaces what could be a key by "[REDACTED]" before the AI sees it. The AI must not type that back,
/// unless the person wants exactly those letters as a marker.
enum HiddenText {
    static let marker = "[REDACTED"

    /// The requests go from the oldest to the newest: the last thing said about a marker counts.
    static func isAskedFor(_ text: String, in requests: [String]) -> Bool {
        let wanted = markers(in: text)
        return !wanted.isEmpty && wanted.allSatisfy { marker in
            requests.flatMap(sentences).flatMap { sentence in
                markers(in: sentence).filter { $0 == marker }.compactMap { isWanted($0, in: sentence) }
            }.last ?? false
        }
    }

    /// The newest corrections. Older ones about a marker stay, or an earlier "use it" would count again.
    static func latest(_ count: Int, of corrections: [String]) -> [String] {
        corrections.dropLast(count).filter { $0.contains(marker) } + corrections.suffix(count)
    }

    /// A dot inside an address ends no sentence.
    private static func sentences(_ request: String) -> [Substring] {
        request.split(separator: /[.!?]+["'\u201D\u2019)]*(?=\s|$)|\n/)
    }

    /// Exactly this marker, not a similar one such as "[REDACTED_KEY]". In an address it always stands for a part
    /// that was hidden, so there the whole address counts.
    private static func markers(in text: some StringProtocol) -> [Substring] {
        Substring(text).matches(of: /[^\s"'\u201C\u201D\u2018\u2019<>(]*\[REDACTED[^\s"'\u201C\u201D\u2018\u2019<>]*/).flatMap { word in
            if word.output.contains(/(?:\w:\/\/|www\.|\w\.\w)\S*\[REDACTED/) {
                let end = word.output.lastIndex { !".!?:,;)".contains($0) } ?? word.output.startIndex
                return [word.output[...end]]
            }
            return word.output.matches(of: /\[REDACTED[^\]\s]*\]?/).map(\.output)
        }
    }

    /// Whether the last thing said before the marker is to write it, or to leave it out: "use [A], not [B]".
    /// Nil for a question or a mere mention.
    private static func isWanted(_ marker: Substring, in sentence: Substring) -> Bool? {
        let words = sentence[..<marker.startIndex]
        let verb = words.matches(of: /\b(?:use|write|type|insert|enter|put|paste|replace|mark|add|fill)\b/.ignoresCase()).last
        let start = clauseStart(in: words, before: verb?.range.lowerBound ?? words.endIndex)
        let clause = words[start...]
        if clause.contains(/^\W*(?:why|what|how|who|did|does|is|are|was|were|(?:when|where)\s+(?:did|do|does|is|are|was|were|will|would|can|could|should)|(?:do|can|could|may|must|shall|should)\s+(?:i|we)|do\s+you)\b/.ignoresCase()) { return nil }
        if clause.contains(/\b(?:not|never|no|without|avoid|except|stop|remove|omit|skip|leave\s+out|instead of|rather than|don['\u2019]t)\b/.ignoresCase()) { return false }
        guard let verb, !sentence[marker.endIndex...].contains(/^["'\u201D\u2019)]*\s+(?:is|are|was|were|means|stands)\b/.ignoresCase()) else { return nil }
        // "Use [A] as the marker; [B] is a key" asks for A only, "replace names with [A] and keys with [B]" for both.
        guard let earlier = markers(in: words[verb.range.upperBound...]).last else { return true }
        // "Use [A] for names and [B] for keys" gives each marker its purpose.
        let isListed = words[earlier.endIndex...].contains(/^["'\u201D\u2019]*(?:\s+(?:for|as)\s+(?:\w+\s+){0,3}\w+(?=\s*,|\s+(?:and|or|then)\b))?(?:\s*,)?\s*(?:(?:and|or|then)\s+(?:(?:\w+\s+){1,4}(?:with|as|by|to)\s+)?)?["'\u201C\u2018]*$/.ignoresCase())
        return isListed ? true : nil
    }

    /// In "do not write, paste, or use" the three verbs belong together; "do not type the name, use" has two clauses.
    private static func clauseStart(in words: Substring, before end: Substring.Index) -> Substring.Index {
        var parts = words[..<end].split(omittingEmptySubsequences: false) { ",;:".contains($0) }
        guard var part = parts.popLast() else { return words.startIndex }
        // "Paste, and use" goes on with a list of verbs, "the name, and use" begins something else.
        let continuesList = part.contains(/^\W*\w+\s+and\W*$/.ignoresCase())
            || part.contains(/^\W*and\W*$/.ignoresCase()) && parts.last?.contains(/^\W*\w+\W*$/) == true
        guard continuesList || part.contains(/\b(?:or|nor)\b/.ignoresCase()) else { return part.startIndex }
        while let earlier = parts.popLast() {
            part = earlier
            guard part.contains(/^\W*\w+\W*$/) else { break }
        }
        return part.startIndex
    }
}
