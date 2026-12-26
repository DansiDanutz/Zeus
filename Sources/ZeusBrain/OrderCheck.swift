import Foundation

/// Bookings, orders and payments cannot simply be taken back, and a confirmation number says nothing about
/// what was booked. So the form is compared with the request before it is sent, and the result afterwards.
enum OrderCheck {
    /// Looked over again after a correction, but not without end.
    static let maxReviews = 2

    static func applies(to goal: String) -> Bool {
        let text = goal.replacing(#/"[^"\n]*"|“[^”\n]*”/#, with: " ").lowercased()
        return text.contains(
            /(?:^|[.!?,;:\n]\s*|\b(?:and|then|please|to|you|now)\s+)(?:book|reserve|order|buy|purchase|rent|register|pay)\b(?!\s+(?:to|by|that|of|is|was)\b)/
        )
    }

    /// Buttons that send a form.
    static func sends(_ label: String) -> Bool {
        label.count <= 60 && label.lowercased().contains(
            /\b(?:book|reserve|order|buy|pay|purchase|confirm|submit|check\s?out|register|complete|finish|send|request|continue|sign\s+up)\b/
        )
    }

    static func isReturn(_ keys: [String]) -> Bool {
        keys.count == 1 && ["return", "enter"].contains(keys[0].lowercased())
    }

    static func review(fields: [String], button: String, request: String) -> String {
        "Not sent yet. First compare every field with the request. The form now holds: \(fields.joined(separator: " · ")). "
            + "The person asked: \(request). A choice list or box that still shows its first value was probably not changed. "
            + "Correct every field that differs and look at it again. When all of them are right, press \(button) again."
    }

    static func reviewAfterwards(fields: [String], request: String) -> String {
        "Before you say this is done: the page now holds \(fields.joined(separator: " · ")). The person asked: \(request). "
            + "If a value differs, the booking or order is wrong: put it right if the page allows it, or say plainly what is wrong."
    }

    enum Finding: Equatable {
        /// The page shows another value for something the person asked for.
        case wrong(String)
        /// The page does not show it, so nobody can tell from here.
        case unseen(String)
    }

    /// Later instructions replace what they name again. Addresses and files hold numbers that are not details.
    static func request(goal: String, corrections: [String], now: Date = Date()) -> RequestedDetails {
        func details(_ text: String) -> RequestedDetails {
            RequestedDetails(text.replacing(#/(?:https?:\/\/|file:\/\/|~\/|(?:^|\s)\/)\S+/#, with: " "), now: now)
        }
        return corrections.map(details).reduce(details(goal)) { $0.updated(by: $1) }
    }

    static func findings(asked: RequestedDetails, shown: [String], now: Date = Date()) -> [Finding] {
        let seen = RequestedDetails(shown.joined(separator: "\n"), now: now)
        var found: [Finding] = []
        func compare(_ what: String, asked: [String], shown: [String], isShown: Bool) {
            guard !asked.isEmpty, !isShown else { return }
            let wanted = asked.joined(separator: " or ")
            // Several other values can be anything, such as opening hours. A single one is what was booked.
            found.append(shown.count == 1 ? .wrong("the page shows \(what) \(shown[0]), but the person asked for \(wanted)")
                : .unseen("\(what) \(wanted)"))
        }
        compare("the time", asked: asked.times.map(RequestedDetails.clock), shown: seen.times.map(RequestedDetails.clock),
                isShown: !Set(asked.times).isDisjoint(with: seen.times))
        compare("the date", asked: asked.days.map(\.text), shown: seen.days.map(\.text),
                isShown: asked.days.contains { day in seen.days.contains { day.fits($0) } })
        for (kind, numbers) in asked.counts.sorted(by: { $0.key < $1.key }) {
            let others = seen.counts[kind] ?? []
            compare("the number of \(kind)", asked: numbers.sorted().map(String.init), shown: others.sorted().map(String.init),
                    isShown: !numbers.isDisjoint(with: others))
        }
        return found
    }

    static func message(wrong: String) -> String {
        "This is not what was asked for: \(wrong). Put it right if the page allows it. Otherwise do not call it done: say what is wrong."
    }

    static func note(unseen: [String]) -> String {
        "The page does not show \(unseen.joined(separator: ", ")), so please check that yourself."
    }
}

extension RequestedDetails.Day {
    var text: String {
        let date = String(format: "%02d-%02d", month, day)
        return year.map { "\($0)-\(date)" } ?? date
    }
}
