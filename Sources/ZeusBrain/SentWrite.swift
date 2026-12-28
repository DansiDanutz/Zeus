import Foundation
import ZeusDesktop

/// The booking, order or payment that this task sent. Until the page says what became of it, sending again could
/// make it twice, also when the press itself seemed to fail or time out.
struct SentWrite: Equatable {
    enum State: Equatable {
        /// Nobody knows whether it arrived.
        case open
        case confirmed
    }

    let button: String
    /// The page as it was before the press.
    let page: WindowText
    /// The confirmations that already stood there, for example from another booking.
    let earlier: Set<String>
    let step: Int
    let sentAt: ContinuousClock.Instant
    private(set) var state = State.open
    /// The page that confirmed it, as a later one may no longer say so.
    private(set) var confirmation: OrderOutcome?

    init(button: String, page: WindowText, earlier: Set<String>, step: Int, sentAt: ContinuousClock.Instant = .now) {
        self.sentAt = sentAt
        self.button = button
        self.page = page
        self.earlier = earlier
        self.step = step
    }

    /// In many fields Return does nothing. After this long without any change on the page it was one of those.
    static let returnPatience: Duration = .seconds(8)
    private static let returnKey = "Return"

    /// Presses that send it for good. "Continue" leads to a next page, "Cancel booking" takes something back, and
    /// "Add to order" only fills the basket.
    static func isFinal(_ label: String) -> Bool {
        let text = label.lowercased()
        return text.contains(/\b(?:book|reserve|order|buy|pay|purchase|confirm|submit|place|complete|finish|request|send|return)\b/)
            && !text.contains(/\b(?:cancel\w*|change|modify|edit|update|view|track|history|details|summary|review|next)\b|\badd\b.*\bto\b/)
    }

    /// "Book a table on Friday and another on Saturday"
    static func asksForSeveral(_ requests: [String]) -> Bool {
        requests.contains { request in
            let text = request.lowercased()
            return text.contains(/\b(?:two|three|four|five|both|several|\d+)\s+(?:\w+\s+){0,2}(?:bookings|reservations|orders|appointments|payments|purchases)\b/)
                || text.contains(/\b(?:another|a\s+second|each|twice|separate(?:ly)?)\b/)
                || text.contains(/\b(?:book|reserve|order|buy|pay)\b.*\b(?:and|then)\s+(?:also\s+)?(?:book|reserve|order|buy|pay)\b/)
        }
    }

    /// Takes in what a page says now. Nil when it did not go through and may be sent again.
    func updated(by outcome: OrderOutcome) -> SentWrite? {
        switch outcome.status {
        case .failed: return nil
        case .confirmed where !outcome.confirming.allSatisfy(earlier.contains):
            var known = self
            known.state = .confirmed
            known.confirmation = outcome
            return known
        case .confirmed, .pending, .unknown: return self
        }
    }

    /// Why this must not be sent now. Nil when it may be.
    func objection(button: String, page now: WindowText, several: Bool, at time: ContinuousClock.Instant = .now) -> String? {
        guard Self.isFinal(button) else { return nil }
        let isAnother = several && now.fields != page.fields
        guard state == .open else {
            return isAnother ? nil
                : "One was already made in this task, and sending again would make a second one. If it is wrong, change or cancel that one on the page if the page allows it. Otherwise call `done` and say exactly what was made and what is wrong."
        }
        // A next page of the same order asks for other things or has another button.
        let isNextPage = FormCheck.names(of: now.fields) != FormCheck.names(of: page.fields) || (button != self.button && now.texts != page.texts)
        if isNextPage || isAnother || Self.isRefused(now.texts, before: page.texts) { return nil }
        if self.button == Self.returnKey, button != Self.returnKey {
            guard sentAt.duration(to: time) < Self.returnPatience else { return nil }
            return "Return was pressed in step \(step) and may have sent it. Wait a few seconds and look. If the page is still the same then, Return did nothing here, and \(button) may be pressed."
        }
        return "It was already sent with \(self.button) in step \(step), and the page has not said what became of it. Do not send it again. "
            + "Wait, scroll, or open the list of bookings or orders to see whether it is there. If you cannot find out, call `done` and say that it is not confirmed."
    }

    /// The form is still there because it was not accepted: "Please choose a date".
    private static func isRefused(_ texts: [String], before: [String]) -> Bool {
        let known = Set(before)
        return texts.contains {
            !known.contains($0) && $0.count <= 160
                && $0.lowercased().contains(/\b(?:(?:is|are)\s+required|required\s+field|please\s+(?:choose|select|enter|fill|pick|provide|correct)|must\s+(?:be|choose|select|enter)|invalid|not\s+valid|missing)\b/)
        }
    }
}
