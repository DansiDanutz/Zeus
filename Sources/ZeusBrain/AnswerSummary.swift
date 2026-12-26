import Foundation

/// The closing summary is all that the history and programs calling Zeus get to see of an answer.
enum AnswerSummary {
    /// The summary, with the answer card added when it only says that something was reported.
    static func including(card: String?, in summary: String, goal: String) -> String {
        guard let card = card?.trimmingCharacters(in: .whitespacesAndNewlines), !card.isEmpty else { return summary }
        let known = facts(in: goal)
        let new = facts(in: card).subtracting(known)
        let numbers = new.filter { $0.contains(where: \.isNumber) }
        // Numbers tell answers apart best; words such as "file" also occur in a summary without the answer.
        let telling = numbers.isEmpty ? new : numbers
        guard !telling.isEmpty, telling.isDisjoint(with: facts(in: summary)) else { return summary }
        return "\(summary) \(card)"
    }

    private static func facts(in text: String) -> Set<String> {
        Set(text.lowercased().matches(of: /[0-9]+(?:[.,][0-9]+)*|\p{L}{4,}/).map { String($0.output) })
    }
}
