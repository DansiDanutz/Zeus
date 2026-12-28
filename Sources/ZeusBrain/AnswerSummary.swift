import Foundation

/// The closing summary is all that the history and programs calling Zeus get to see of an answer.
enum AnswerSummary {
    /// Each card is compared with the summary itself, as an added card is not a newer answer.
    static func including(cards: [String], in summary: String, goal: String) -> String {
        let known = numbers(in: cards.joined(separator: " "))
        return ([summary] + cards.filter { including(card: $0, in: summary, goal: goal, known: known) != summary }).joined(separator: " ")
    }

    /// The summary, with the answer card added when it only says that something was reported.
    static func including(card: String?, in summary: String, goal: String, known: Set<String> = []) -> String {
        guard let card = card?.trimmingCharacters(in: .whitespacesAndNewlines), !card.isEmpty else { return summary }
        let withCard = "\(summary) \(card)"
        // Numbers tell answers apart best, so every new one has to be there.
        let asked = self.numbers(in: goal), said = self.numbers(in: summary)
        // Of "37 + 65 = 102" only the result has to be told; any other value can be an answer, also one from the goal.
        let result = card.contains("=") ? String(card[card.lastIndex(of: "=")!...]) : card
        let numbers = self.numbers(in: result)
        // A summary with another result of its own is newer than the card.
        // A number another card also has is not newer, unless the summary gives it for this card's own topic.
        let known = known.subtracting(results(in: statements(about: topic(of: card), in: summary)))
        if numbers.isDisjoint(with: said), !results(in: summary).subtracting(asked).subtracting(self.numbers(in: card)).subtracting(known).isEmpty { return summary }
        // "Paris" of "Paris or Berlin" is an answer although the goal names it.
        let missesChoice = !choices(in: goal).intersection(words(in: card, atLeast: 1)).isSubset(of: words(in: summary, atLeast: 1))
        if missesChoice { return withCard }
        if !numbers.isEmpty {
            let told = words(in: summary, atLeast: 4), known = words(in: goal, atLeast: 4)
            let missesName = labelledValues(in: card).contains { value in
                let names = words(in: value, atLeast: 4).subtracting(known)
                return !names.isEmpty && names.isDisjoint(with: told)
            }
            return numbers.isSubset(of: said) && !missesName ? summary : withCard
        }
        // Words such as "file" also occur in a summary without the answer, so only a complete miss counts.
        let longWords = words(in: card, atLeast: 4).subtracting(words(in: goal, atLeast: 4))
        if !longWords.isEmpty { return longWords.isDisjoint(with: words(in: summary, atLeast: 4)) ? withCard : summary }
        // "Yes" or "IBM".
        let all = words(in: card, atLeast: 1)
        return all.isEmpty || all.isSubset(of: words(in: summary, atLeast: 1)) ? summary : withCard
    }

    /// What the goal offers to choose from: names, and the words listed around "or".
    private static func choices(in goal: String) -> Set<String> {
        let names = goal.matches(of: /[\p{Ll},:] (\p{Lu}\p{L}+)/).map { $0.output.1.lowercased() }
        let options = goal.lowercased().matches(of: /(?:\p{L}+, )*\p{L}+,? or \p{L}+/)
            .flatMap { words(in: String($0.output), atLeast: 1) }.filter { $0 != "or" }
        return Set(names + options)
    }

    private static func statements(about topic: String, in summary: String) -> String {
        guard !topic.isEmpty else { return "" }
        return summary.split(separator: /[;\n]|[.,]\s|\band\b/).filter { part in
            let text = part.lowercased()
            return text.ranges(of: topic).contains { range in
                !(text[..<range.lowerBound].last?.isLetter ?? false) && !(text[range.upperBound...].first?.isLetter ?? false)
            }
        }.joined(separator: "; ")
    }

    /// "Showed only the 3 exceptions", without any of them. "The displayed answer is Paris" does tell it.
    static func claimsToHaveShown(_ summary: String, goal: String) -> Bool {
        summary.lowercased().contains(/\b(?:showed|shown|listed|displayed|presented)\b/)
            && !summary.lowercased().contains(/\b(?:showed|shown|listed|displayed|presented)\s+(?:\p{L}+\s+)?(?:is|are|was|were)\s+\S|:\s*(?!(?:\p{L}+\s+)?(?:showed|shown|listed|displayed|presented)\b)\S/)
            && !numbers(in: summary).subtracting(numbers(in: goal)).contains { $0.count(where: \.isNumber) >= 3 }
            && results(in: summary).isSubset(of: numbers(in: goal))
    }

    /// "Show me only the exceptions" and "Which amount do I owe?", unlike "Display the photo".
    static func asksToBeTold(_ text: String) -> Bool {
        text.lowercased().contains(/\b(?:show|tell|give|list|read)\s+me\b|\b(?:what|which|who|when|how\s+(?:many|much))\b[^.!\n]*\?/)
    }

    /// "The ledger shows 2,000, right?" and "Tell me whether that is correct".
    static func asksForVerdict(_ text: String) -> Bool {
        text.lowercased().contains(
            /\bright\s*\?|\b(?:is|are|was|were|whether|if|am)\b[^.?!\n]*\b(?:correct|true|right|wrong)\s*(?:[?.,;\n]|and\b|or\b|$)/
        )
    }

    /// "Are pets allowed in this hotel?" To that "Not allowed: …" is an answer. "Can you send it?" is a request.
    static func asksYesOrNo(_ text: String) -> Bool {
        text.lowercased().contains(/(?:^|[.!?\n]\s*)(?:is|are|was|were|does|do|did|has|have|may|am|can\s+(?!you\b|zeus\b))\b[^.!?\n]*\?|\bwhether\b/)
    }

    /// "The third line was also changed by the replace-all; if that should stay, it needs reverting."
    static func admitsUnaskedChange(_ summary: String) -> Bool {
        let admission = /\b(?:was|were|got)\s+(?:also\s+)?(?:accidentally|unintentionally|mistakenly)\s+(?:changed|replaced|deleted|removed|moved|renamed)\b|\bneeds?\s+(?:reverting|to\s+be\s+reverted|undoing)\b|\bby\s+(?:mistake|accident)\b/
        let denial = /\b(?:nothing|none|no|not|never|without)\b|n't\b/
        // Only what stands before it can deny it: "Nothing was accidentally changed", not "changed by mistake, without being asked".
        return summary.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").split(whereSeparator: { ".,;!?\n".contains($0) })
            .contains { part in part.firstMatch(of: admission).map { !part[..<$0.range.lowerBound].contains(denial) } ?? false }
    }

    /// Two figures side by side leave it to the person to see that they were wrong.
    static func givesVerdict(_ summary: String) -> Bool {
        summary.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").contains(
            /\b(?:yes|no|not|correct|incorrect|right|wrong|true|false|mistaken|actually)\b|n't\b/
        )
    }

    /// "Northwind" and "318.50 EUR" in "Vendor: Northwind; Total: 318.50 EUR".
    private static func labelledValues(in card: String) -> [String] {
        card.split(separator: /[;\n]|,\s/).compactMap { part in
            part.firstIndex(of: ":").map { String(part[part.index(after: $0)...]) }
        }
    }

    static func adding(_ card: String, to cards: [String]) -> [String] {
        cards.filter { topic(of: $0) != topic(of: card) } + [card]
    }

    private static func topic(of card: String) -> String {
        card.contains(":") ? card.prefix { $0 != ":" }.lowercased().trimmingCharacters(in: .whitespaces) : ""
    }

    /// `2,180.00` and `2180` are the same amount.
    static func numbers(in text: String) -> Set<String> {
        Set(text.matches(of: /[0-9]+(?:[.,][0-9]+)*/).map { match in
            String(match.output).replacing(/,(?=[0-9]{3}(?:\D|$))/, with: "").replacing(/[.,]0+$/, with: "")
        })
    }

    /// Numbers that end a statement or carry a currency, unlike the count in "checked 3 invoices".
    private static func results(in text: String) -> Set<String> {
        text.matches(of: /([0-9]+(?:[.,][0-9]+)*)\s*(?:[.;:!)]|$|%|€|(?i:eur|euros?|usd|dollars?|gbp|pounds?)\b)/)
            .reduce(into: []) { $0.formUnion(numbers(in: String($1.output.1))) }
    }

    private static func words(in text: String, atLeast length: Int) -> Set<String> {
        Set(text.lowercased().matches(of: /\p{L}+/).map { String($0.output) }.filter { $0.count >= length })
    }
}
