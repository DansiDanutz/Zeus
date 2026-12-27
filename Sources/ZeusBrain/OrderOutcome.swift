import Foundation

/// Whether a page says that a booking or order went through, and which of its texts describe that one. A page that
/// failed, or that offers other times, can show every value the person asked for as well.
struct OrderOutcome: Equatable {
    enum Status: Equatable {
        case confirmed
        /// With the words of the page.
        case failed(String)
        case unknown
    }

    private(set) var status = Status.unknown
    /// The page without its other offers and conditions.
    private(set) var details: [String] = []
    /// The sentences that say it went through.
    private(set) var confirming: [String] = []

    /// Each list holds the texts of the page in their order, as read in one way.
    init(_ lists: [[String]]) {
        var failure: String?
        for texts in lists {
            var isOffer = false
            for sentence in texts.flatMap(Self.sentences) {
                let lower = sentence.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
                if Self.fails(lower) {
                    failure = failure ?? sentence
                    isOffer = true
                } else if Self.confirms(lower) {
                    confirming.append(Self.withoutConditions(sentence))
                    isOffer = false
                } else if lower.contains(Self.offers) {
                    isOffer = true
                }
                if !isOffer { details.append(Self.withoutConditions(sentence)) }
            }
        }
        if !confirming.isEmpty { status = .confirmed } else if let failure { status = .failed(String(failure.prefix(120))) }
    }

    /// The confirming sentence itself names what was booked, and not only when it was confirmed.
    var decidingText: String? {
        let text = confirming.filter { !$0.lowercased().contains(/\b(?:confirmed|placed|paid|received|sent|made|issued)\s+(?:on|at)\b/) }.joined(separator: "\n")
        return RequestedDetails(text).counts.isEmpty ? nil : text
    }

    // MARK: - Reading

    /// A new sentence begins with a capital letter, so "7:00 p.m. for 4" and "Jan. 12" stay whole.
    private static func sentences(_ text: String) -> [String] {
        text.replacing(/([.!?;])\s+(?=["'\u201C]?\p{Lu})/) { "\($0.1)\n" }
            .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private static func fails(_ text: String) -> Bool {
        if text.contains(/^\W*(?:(?:oops|sorry|error)\W+)*(?:something\s+went\s+wrong|(?:please\s+)?try\s+again)\b/) { return true }
        guard text.contains(/\b(?:bookings?|reservations?|orders?|payments?|purchases?|transactions?|registration|request|checkout|card|tables?|rooms?|tickets?|we|you)\b/),
              !text.contains(/\b(?:if|in\s+case|unless|once|may|might|policy|terms)\b/) else { return false }
        return text.contains(/\b(?:failed|failure|unsuccessful|declined|rejected|refused|expired|no\s+longer\s+available|sold\s+out|fully\s+booked|(?:is|was|been)\s+cancell?ed)\b/)
            || text.contains(/\b(?:not|never|\w+n't)\s+(?:yet\s+)?(?:been\s+|be\s+)?(?:booked|reserved|completed?|confirm(?:ed)?|accept(?:ed)?|possible|successful|process(?:ed)?|made|make|placed?|available|go\s+through|gone\s+through|went\s+through)\b/)
            || text.contains(/\b(?:cannot|unable\s+to)\s+(?:be\s+)?(?:book(?:ed)?|reserved?|completed?|confirm(?:ed)?|accept(?:ed)?|process(?:ed)?|made?|make|placed?)\b/)
    }

    private static func confirms(_ text: String) -> Bool {
        guard !text.contains(/\b(?:not|never|\w+n't|cannot|pending|awaiting|waiting|will\s+be|to\s+be|once|if|unless|until|before|previous(?:ly)?|earlier)\b[^.;,]{0,40}\b(?:confirm\w*|booked|reserved|complete[d]?|successful\w*|placed|purchased)\b/),
              !text.contains(/\b(?:confirmed|booked|reserved)\s+(?:once|if|when|after|pending|\d+\s+times)\b|\brights\s+reserved\b|\bconfirmation\s+pending\b/) else { return false }
        return text.contains(/\b(?:confirmed|booked|purchased|successful(?:ly)?)\b|\b(?:is|are|been|table|room|seats?)\s+reserved\b|\breserved\s+for\b|\b(?:order|payment|booking|reservation|registration|purchase|request)\s+(?:is\s+|was\s+|has\s+been\s+)?(?:placed|received|completed?|made|accepted)\b/)
            || text.contains(/\bconfirmation\s*(?:number|no\.?|code|id|#)?\s*(?:is|:|#)?\s*[a-z-]*\d/)
            || text.contains(/\bthank(?:s|\s+you)\s+for\s+(?:your\s+)?(?:order(?:ing)?|book(?:ing)?|reserv\w+|purchase|payment|regist\w+)\b/)
    }

    private static var offers: Regex<Substring> {
        /\b(?:others?|alternatives?|another|availab(?:le|ility)|similar|you\s+(?:may|might)\s+also|recommended|nearby|more\s+(?:times|dates|options|tables|rooms)|previous(?:ly)?|earlier\s+(?:booking|order|reservation)|you\s+(?:searched|asked|requested)|your\s+search)\b/
    }

    /// "Free cancellation until 11 January" and "please arrive by 18:45" say nothing about the booking itself.
    private static func withoutConditions(_ sentence: String) -> String {
        let kept = sentence.replacing(/(?i)\b(?:free\s+cancell?ation|cancel|refund|arrive|deposit|other\s+availab\w+|also\s+available)\b[^;|\n]*/, with: " ")
        return kept.trimmingCharacters(in: .whitespaces)
    }
}
