import Foundation

/// "Show me where I have to click in Freeform": the person wants to see the place and do it themselves.
enum PointingRequest {
    static func applies(to goal: String) -> Bool {
        let text = goal.lowercased()
        return text.contains(/\b(?:only|just) point\b|\bpoint (?:at|me to)\b|(?:^|[.,;!?] ?|\b(?:please|and|then) )point to\b|\bshow me (?:where|which (?:button|menu|icon))\b/)
            || text.contains(/\b(?:where|which (?:button|menu|icon)) (?:do|should|can|must|would) i (?:have to |need to )?(?:click|press|tap|find)\b/)
    }

    /// The app that the request names, when it is on this Mac. The longest name wins: "Final Cut Pro", not "Final".
    static func app(in goal: String, exists: (String) -> Bool) -> String? {
        let longestName = 3
        let words = goal.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: .punctuationCharacters) }
        for length in stride(from: min(longestName, words.count), through: 1, by: -1) {
            for start in 0...(words.count - length) {
                let part = words[start..<(start + length)]
                guard part.allSatisfy({ $0.first?.isUppercase == true && $0.count > 1 }) else { continue }
                let name = part.joined(separator: " ")
                if exists(name) { return name }
            }
        }
        return nil
    }

    static func openFirst(_ app: String) -> String {
        "The person asks where something is in \(app), and \(app) is not in front. Open \(app) first. If it shows a start page without that control, "
            + "open an empty document there. Then mark the control with an arrow or a circle and a short label, and finish. Do not click the control itself."
    }

    static let nothingMarked = "The person asked to be shown the place, and nothing is marked on the screen yet. "
        + "Bring the app into view, mark the control with an arrow or a circle and a short label, and then call done. Do not click it."
}
