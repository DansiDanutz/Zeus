import Foundation

/// Bookings, orders and payments cannot simply be taken back, and a confirmation number says nothing about
/// what was booked. So the form is compared with the request before it is sent, and the result afterwards.
enum OrderCheck {
    /// Looked over again after a correction, but not without end.
    static let maxReviews = 2

    /// A name such as "Book Club" orders nothing.
    private static func withoutNames(_ text: String) -> String { text.replacing(#/"[^"\n]*"|“[^”\n]*”/#, with: " ").lowercased() }

    static func applies(to goal: String) -> Bool {
        let text = withoutNames(goal).replacingOccurrences(of: "\u{2019}", with: "'")
            .replacing(/\b(?:don't|do\s+not|never|without|not\s+to|no\s+need\s+to)\s+\w+/, with: " ")
            // A reminder, a note or a mail about it books nothing, and a table can be sorted.
            .replacing(/\b(?:remind|reminders?|notes?|e-?mails?|messages?|tasks?|to-?dos?|ask|tell|how|where)\b(?:\s+(?!(?:and|then)\b)[^\s.!?;]+){0,6}?\s+to\s+(?:book|reserve|order|buy|purchase|rent|register|pay|make|place)\b/, with: " ")
            .replacing(/\border\b[^.;\n]{0,50}?\b(?:by\s+(?:name|date|size|price|time|amount|type|title|age|number|value|the)|alphabetically|ascending|descending)\b|\bpay\s+attention\b/, with: " ")
        let asksForOne = text.contains(
            /(?:^|[.!?,;:\n]\s*|\b(?:and|then|please|to|you|now)\s+)(?:make|place|create|submit)\s+(?:me\s+)?(?:an?|the|my|our)\s+(?:\w+\s+){0,2}(?:reservation|booking|order|purchase|payment)\b(?!\s+(?:page|form|list|app|table|sheet|spreadsheet|template|confirmation|system|site|website|number|summary|report|file|document)\b)/
        )
        return asksForOne || text.contains(
            /(?:^|[.!?,;:\n]\s*|\b(?:and|then|please|to|you|now)\s+)(?:book|reserve|order|buy|purchase|rent|register|pay)\b(?!\s+(?:to|by|that|of|is|was)\b)/
        )
    }

    /// "Fill in the form, but do not send it": then there is no confirmation to wait for.
    static func stopsBeforeSending(_ request: String) -> Bool {
        let text = request.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        return text.contains(/\b(?:don't|do\s+not|without|never|stop|before)\b(?!\s+forget)[^.;\n]{0,30}\b(?:send\w*|submit\w*|pay\w*|confirm\w*|book\w*|order\w*|buy\w*|purchas\w*|check\s?out|final|last\s+step)\b/)
            || text.contains(/\b(?:i|me)(?:'ll|\s+will|\s+can|\s+want\s+to)?\s+(?:send|submit|pay|confirm|finish)\b/)
    }

    /// A reservation is not made by paying for it.
    static func isPaymentEnough(_ requests: [String]) -> Bool {
        !requests.contains { withoutNames($0).contains(/\b(?:book|reserve|reservation|booking|register|rent)\b/) }
    }

    /// "Register for the newsletter" is done with the account; a table is not booked by making one.
    static func isAccountEnough(_ requests: [String]) -> Bool {
        requests.contains { withoutNames($0).contains(/\b(?:register|registration|sign\s+(?:me\s+)?up|enrol\w*|(?:create|open|make)\s+(?:me\s+)?an?\s+(?:\w+\s+)?account)\b/) }
            && !requests.contains { withoutNames($0).contains(/\b(?:book|reserve|reservation|booking|order|buy|purchase|rent)\b/) }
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
    static func request(goal: String, corrections: [String], heardAt: (String) -> Date = { _ in Date() }) -> RequestedDetails {
        func plain(_ text: String) -> String { text.replacing(#/(?:https?:\/\/|file:\/\/|~\/|(?:^|\s)\/)\S+/#, with: " ") }
        return corrections.reduce(RequestedDetails(plain(goal), now: heardAt(goal))) {
            $0.updated(by: RequestedDetails(plain($1), now: heardAt($1)), saying: plain($1))
        }
    }

    /// `isBooking`: the texts are the confirmation itself, so any other value in them is wrong.
    static func findings(asked: RequestedDetails, shown: [String], isBooking: Bool = false, now: Date = Date()) -> [Finding] {
        let seen = RequestedDetails(shown.joined(separator: "\n"), now: now)
        var found: [Finding] = []
        func compare(_ what: String, asked: [String], shown: [String], isShown: Bool) {
            guard !asked.isEmpty, !isShown else { return }
            let wanted = asked.joined(separator: " or ")
            // Several other values can be anything, such as opening hours. A single one is what was booked.
            found.append(shown.count == 1 || (isBooking && !shown.isEmpty)
                ? .wrong("the page shows \(what) \(shown.joined(separator: ", ")), but the person asked for \(wanted)")
                : .unseen("\(what) \(wanted)"))
        }
        compare("the time", asked: asked.times.map(RequestedDetails.clock), shown: seen.times.map(RequestedDetails.clock),
                isShown: !Set(asked.times).isDisjoint(with: seen.times))
        compare("the date", asked: asked.days.map(\.text), shown: seen.days.map(\.text),
                isShown: asked.days.contains { day in seen.days.contains { day.fits($0) } })
        // A page may show 4 people for 2 adults and 2 children, or the other way round.
        let groups = ["adults", "children"]
        let inGroups = !Set(asked.counts.keys).isDisjoint(with: groups) && !Set(seen.counts.keys).isDisjoint(with: groups)
        var wanted = inGroups ? asked.counts : asked.counts.filter { !groups.contains($0.key) }
        if !inGroups, !asked.people.isEmpty { wanted["people"] = asked.people }
        for (kind, numbers) in wanted.sorted(by: { $0.key < $1.key }) {
            let others = kind == "people" ? seen.people : seen.counts[kind] ?? []
            compare("the number of \(kind)", asked: numbers.sorted().map(String.init), shown: others.sorted().map(String.init),
                    isShown: !numbers.isDisjoint(with: others))
        }
        return found
    }

    static func message(wrong: String) -> String {
        "This is not what was asked for: \(wrong). Put it right if the page allows it. Otherwise do not call it done: say what is wrong."
    }

    static func message(failed words: String) -> String { message(wrong: "the page says \"\(words)\"") }

    static let unconfirmed = "The page does not say that the booking or order went through. Look for the confirmation, scroll if needed, and send the form if it was not sent yet. "
        + "Do not send it twice. If there is no confirmation, say so in the `done` summary."

    static func pending(_ words: String) -> String {
        "The page says \"\(words)\", so nobody has confirmed it yet. Look once more whether that changed. Do not send it again. Say in the `done` summary that it still waits."
    }

    /// Nobody knows whether it went through, so it is no success, and trying again could book it twice.
    static func unverified(_ words: String?) -> String {
        "Not confirmed: " + (words.map { "the page says \"\($0)\"." } ?? "the page does not say that the booking or order went through.")
            + " Please check it before you try again, so that it is not made twice."
    }

    static let notConfirmed = "Not confirmed: "

    /// The words were on the page before anything was sent, so they are about another booking.
    static let stale = "The confirmation on the page was there before this booking or order was sent, so it belongs to another one. Look for the new one. Do not send it twice. If there is none, say so in the `done` summary."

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
