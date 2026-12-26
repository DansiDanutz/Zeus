import Foundation

/// The closing summary is all that the history and programs calling Zeus get to see of an answer.
enum AnswerSummary {
    /// The summary, with the answer card added when it only says that something was reported.
    static func including(card: String?, in summary: String, goal: String) -> String {
        guard let card = card?.trimmingCharacters(in: .whitespacesAndNewlines), !card.isEmpty else { return summary }
        let withCard = "\(summary) \(card)"
        // Numbers tell answers apart best, so every new one has to be there.
        let asked = self.numbers(in: goal), said = self.numbers(in: summary)
        let numbers = self.numbers(in: card).subtracting(asked)
        // A summary with another result of its own is newer than the card.
        if numbers.isDisjoint(with: said), !said.subtracting(asked).subtracting(self.numbers(in: card)).isEmpty { return summary }
        if !numbers.isEmpty { return numbers.isSubset(of: said) ? summary : withCard }
        // Words such as "file" also occur in a summary without the answer, so only a complete miss counts.
        let longWords = words(in: card, atLeast: 4).subtracting(words(in: goal, atLeast: 4))
        if !longWords.isEmpty { return longWords.isDisjoint(with: words(in: summary, atLeast: 4)) ? withCard : summary }
        // "Yes", "IBM", or a value that the goal mentions too.
        let all = self.numbers(in: card).union(words(in: card, atLeast: 1))
        return all.isEmpty || all.isSubset(of: said.union(words(in: summary, atLeast: 1))) ? summary : withCard
    }

    /// `2,180.00` and `2180` are the same amount.
    private static func numbers(in text: String) -> Set<String> {
        Set(text.matches(of: /[0-9]+(?:[.,][0-9]+)*/).map { match in
            String(match.output).replacing(/,(?=[0-9]{3}(?:\D|$))/, with: "").replacing(/[.,]0+$/, with: "")
        })
    }

    private static func words(in text: String, atLeast length: Int) -> Set<String> {
        Set(text.lowercased().matches(of: /\p{L}+/).map { String($0.output) }.filter { $0.count >= length })
    }
}
