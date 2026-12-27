import Foundation

/// Whether a page says that a booking or order went through, and which of its texts describe that one. A page that
/// failed, or that offers other times, can show every value the person asked for as well.
struct OrderOutcome: Equatable {
    enum Status: Equatable {
        case confirmed
        /// With the words of the page.
        case failed(String)
        /// It was asked for, but nobody has agreed yet. With the words of the page.
        case pending(String)
        case unknown
    }

    private(set) var status = Status.unknown
    /// The page without its other offers and conditions.
    private(set) var details: [String] = []
    /// The sentences that say it went through.
    private(set) var confirming: [String] = []

    /// Each list holds the texts of the page in their order, as read in one way. `isPaymentEnough`: a purchase or a payment
    /// is done when it is paid, a reservation is not. `isAccountEnough`: a new account is what was asked for.
    init(_ lists: [[String]], isPaymentEnough: Bool = true, isAccountEnough: Bool = true) {
        var failure: String?, setback: String?, waiting: String?, progress: String?
        for texts in lists {
            var isOffer = false
            for sentence in texts.flatMap(Self.sentences) {
                let lower = sentence.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
                if Self.fails(lower) {
                    failure = failure ?? sentence
                    isOffer = true
                } else if Self.isSetback(lower) {
                    setback = setback ?? sentence
                    isOffer = true
                } else if Self.isPending(lower) {
                    waiting = waiting ?? sentence
                    isOffer = false
                } else if Self.confirms(isAccountEnough ? lower : Self.withoutAccount(lower)), isPaymentEnough || !Self.isOnlyPayment(lower) {
                    confirming.append(Self.withoutConditions(sentence))
                    isOffer = false
                } else if Self.isInProgress(lower) {
                    progress = progress ?? sentence
                } else if lower.contains(Self.offers) {
                    isOffer = true
                }
                if !isOffer { details.append(Self.withoutConditions(sentence)) }
            }
        }
        func words(_ text: String) -> String { String(text.prefix(120)) }
        // A payment or an e-mail address can be fine while the booking failed or still waits.
        status = if let failure { .failed(words(failure)) }
            else if let waiting { .pending(words(waiting)) }
            else if !confirming.isEmpty { .confirmed }
            else if let setback { .failed(words(setback)) }
            else if let progress { .pending(words(progress)) }
            else { .unknown }
    }

    /// The confirming sentence itself names what was booked, and not only when it was confirmed.
    var decidingText: String? {
        let text = confirming.filter { !$0.lowercased().contains(/\b(?:confirmed|placed|paid|received|sent|made|issued)\s+(?:on|at)\b/) }.joined(separator: "\n")
        return RequestedDetails(text).counts.isEmpty ? nil : text
    }

    // MARK: - Reading

    /// A new sentence begins with a capital letter, so "7:00 p.m. for 4" and "Jan. 12" stay whole.
    private static func sentences(_ text: String) -> [String] {
        text.replacing(/([.!?;])\s+(?=["'\u201C]?(?:\p{Lu}|\d{1,2}:\d{2}))/) { "\($0.1)\n" }
            .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// What is booked, ordered or asked for, also on pages in some other languages.
    private static var subject: Regex<Substring> {
        /\b(?:bookings?|booked|reserv\w+|orders?|purchases?|registration|requests?|tables?|rooms?|seats?|tickets?|appointments?|rezerv\w+|program[aă]r\w+|comand[aăe]\w*|buchung|bestellung|réservation|commande|pedido|prenotazione|ordine|boeking|bestelling)\b/
    }
    private static var payment: Regex<Substring> { /\b(?:payments?|paid|card|deposit|transactions?|checkout|plat[aă]|zahlung|paiement|pago|pagamento|betaling)\b/ }
    private static var condition: Regex<Substring> {
        /\b(?:if|in\s+case|unless|once|until|may|might|policy|terms|previous(?:ly)?|earlier|first\s+attempt|last\s+attempt)\b/
    }

    /// Many sites make an account on the way to a booking, and that books nothing yet.
    private static func withoutAccount(_ text: String) -> String {
        guard text.contains(/\b(?:accounts?|profile|membership|registration|registered|log-?in|sign-?(?:in|up))\b/) else { return text }
        // Only what is said about the account goes, so "your order was completed successfully using your account" stays.
        let rest = text
            .replacing(/\b(?:accounts?|profile|membership)\s+(?:for\s+(?:\w+\s+){1,3}?)?(?:(?:is|was|has|have|been|now|successfully)\s+)*(?:created|registered|set\s+up|opened|activated|updated|completed?|confirmed|verified)\b(?:\s+successfully)?/, with: " ")
            .replacing(/\b(?:successfully\s+)?(?:created|registered|set\s+up|opened|activated|updated|completed|confirmed|verified)\s+(?:(?:your|an?|the|my|new|user|guest|personal|free)\s+)*(?:accounts?|profile|membership|registration)\b(?:\s+successfully)?/, with: " ")
            .replacing(/\b(?:registration|log-?in|sign-?(?:in|up))\s+(?:(?:is|was|has|been|now)\s+)*(?:successful(?:ly)?|completed?|confirmed)\b(?:\s+successfully)?/, with: " ")
            .replacing(/\b(?:(?:successfully|now)\s+)*registered\b(?:\s+successfully)?/, with: " ")
        // Only words that are about the booking itself are left to confirm it.
        return rest.contains(/\b(?:bookings?|booked|reserv\w+|orders?|purchased?|tables?|rooms?|seats?|tickets?|appointments?)\b/) ? rest : ""
    }

    private static func isOnlyPayment(_ text: String) -> Bool { text.contains(payment) && !text.contains(subject) }

    /// It did not go through, whatever else the page says.
    private static func fails(_ text: String) -> Bool {
        guard text.contains(subject) || text.contains(payment) || text.contains(/\b(?:we|you)\b/), !text.contains(condition) else { return false }
        return text.contains(/\b(?:failed|failure|unsuccessful|declined|rejected|refused|(?:is|was|been)\s+cancell?ed|(?:booking|reservation|order|request)\s+cancell?ed)\b/)
            || text.contains(/\b(?:not|never|\w+n't)\s+(?:been\s+|be\s+)?(?:booked|reserved|completed?|successful|process(?:ed)?|placed?|go\s+through|gone\s+through|went\s+through)\b/)
            || text.contains(/\b(?:(?:not|\w+n't)\s+(?:be|been)|cannot\s+be)\s+(?:made|confirmed|accepted)\b/) && !text.contains(/\byet\b|\bchanges?\b/)
            || text.contains(/\b(?:cannot|unable\s+to|(?:could|can|did)(?:n't|\s+not))\s+(?:be\s+)?(?:book(?:ed)?|reserved?|completed?|confirm(?:ed)?|process(?:ed)?|placed?|make\s+(?:your|this|the)\s+(?:booking|reservation|order))\b/)
            || (text.contains(/\b(?:e[șs]uat[ăa]?|nu\s+a\s+(?:fost|putut)|respins[ăa]?|anulat[ăa]?|fehlgeschlagen|abgelehnt|storniert|échoué|refusée?|annulée?|fallid[ao]|rechazad[ao]|cancelad[ao]|fallit[ao]|rifiutat[ao]|annullat[ao]|mislukt|geweigerd)\b/)
                && !text.contains(/\b(?:kostenlos|gratuit\w*|gratis|kann|können|pued\w+|peu(?:t|vent)|può|poate|pot|pode|dac[ăa]|falls|wenn)\b/))
    }

    /// Says that something did not work, but may also be about another offer or an e-mail that did not arrive.
    private static func isSetback(_ text: String) -> Bool {
        if text.contains(/^\W*(?:(?:oops|sorry|error)\W+)*(?:something\s+went\s+wrong|(?:please\s+)?try\s+again)\b/) { return true }
        guard text.contains(subject) || text.contains(payment) || text.contains(/\b(?:we|you)\b/), !text.contains(condition) else { return false }
        return text.contains(/\b(?:expired|no\s+longer\s+available|sold\s+out|fully\s+booked)\b|\b(?:not|never|\w+n't)\s+(?:be\s+|been\s+)?(?:accept(?:ed)?|possible|made|make|available)\b|\bunable\s+to\s+(?:accept|make)\b/)
    }

    /// The booking itself still waits for somebody.
    private static func isPending(_ text: String) -> Bool {
        if text.contains(/\b(?:[îi]n\s+a[șs]teptare|ausstehend|en\s+attente|pendiente|pendente|in\s+attesa|in\s+behandeling)\b/) { return true }
        guard text.contains(subject), !text.contains(/\b(?:if|unless|previous(?:ly)?)\b|\b(?:pending|awaiting)\s+(?:orders|bookings|reservations|requests|items)\b/) else { return false }
        return text.contains(/\b(?:pending|awaiting|on\s+hold|under\s+review|wait(?:ing)?[\s-]?list(?:ed)?|unconfirmed|tentative(?:ly)?)\b/)
            || text.contains(/\b(?:not|n't)\s+(?:yet\s+)?(?:been\s+)?(?:yet\s+)?confirmed\b|\bnot\s+(?:yet\s+)?final\b/)
            || text.contains(/\b(?:booking|reservation|order|request|table|room|appointment)\s+(?:will|must|has\s+(?:yet\s+)?to|is\s+(?:yet\s+)?to|needs?\s+to)\s+be\s+(?:confirmed|approved|accepted)\b/)
            || text.contains(/\brequest\s+(?:has\s+been\s+|was\s+|is\s+)?(?:received|sent|submitted)\b|\breceived\s+your\s+(?:\w+\s+)?request\b|\bwaiting\s+for\s+(?:\w+\s+){0,3}(?:confirm\w*|approv\w*|accept\w*|reply|answer)\b/)
            || text.contains(/\b(?:confirm|verify)\s+your\s+(?:booking|reservation|order|e-?mail)\b[^.;]*\bto\s+(?:complete|finish|finali[sz]e|confirm)\b/)
    }

    /// Shops also say this about an order that did go through.
    private static func isInProgress(_ text: String) -> Bool {
        text.contains(/\b(?:pending|awaiting|processing|being\s+processed|(?:will|to)\s+be\s+confirmed|will\s+confirm|please\s+wait|one\s+moment)\b/) && !text.contains(/\bif\b/)
    }

    private static func confirms(_ text: String) -> Bool {
        guard !text.contains(/\b(?:not|never|\w+n't|cannot|pending|awaiting|waiting|will\s+be|to\s+be|once|if|unless|until|before|previous(?:ly)?|earlier)\b[^.;,]{0,40}\b(?:confirm\w*|booked|reserved|complete[d]?|successful\w*|placed|purchased)\b/),
              !text.contains(/\b(?:confirmed|booked|reserved)\s+(?:once|if|when|after|pending|\d+\s+times)\b|\brights\s+reserved\b|\bconfirmation\s+pending\b/) else { return false }
        if text.contains(/\bconfirmation\s*(?:number|no\.?|code|id|#)?\s*(?:is|:|#)?\s*[a-z-]*\d/)
            || text.contains(/\byour\s+(?:order|booking|reservation)\s+(?:number|reference|code|id)\s*(?:is|:|#)?\s*[a-z-]*\d/)
            || text.contains(/\bthank(?:s|\s+you)\s+for\s+(?:your\s+)?(?:order(?:ing)?|book(?:ing)?|reserv\w+|purchase|payment|regist\w+)\b(?!\s+request)/) { return true }
        // An e-mail address, an account or a saved form can be confirmed too.
        if !text.contains(subject), text.contains(/\b(?:e-?mail|address|phone|number|account|password|identity|newsletter|cookies?|adres[aăs]e?|telefon)\b/) {
            return text.contains(/\baccount\s+(?:is\s+|was\s+|has\s+been\s+)?(?:successfully\s+)?created\b/)
        }
        if text.contains(/\b(?:signed|logged|added|saved|updated|copied|applied|subscribed|verified|selected|loaded|sent)\b/), !text.contains(/\b(?:confirmed|booked|purchased|placed)\b/) { return false }
        return text.contains(/\b(?:confirmed|booked|purchased|successful(?:ly)?)\b|\b(?:is|are|been|table|room|seats?)\s+reserved\b|\breserved\s+for\b|\b(?:order|payment|booking|reservation|registration|purchase)\s+(?:is\s+|was\s+|has\s+been\s+)?(?:placed|received|completed?|made|accepted)\b/)
            || text.contains(/\b(?:are|been|now)\s+registered\b/)
            || (text.contains(/\b(?:confirmat[ăa]?|rezervat[ăa]?|bestätigt|gebucht|confirmée?s?|réservée?s?|confirmad[ao]|reservad[ao]|confermat[ao]|prenotat[ao]|bevestigd|geboekt)\b/)
                && !text.contains(/\b(?:nu|nicht|noch|pas|no|non|niet|va\s+fi|vor\s+fi|wird|werden|sera|será|sarà|wordt|dac[ăa]|falls|wenn)\b/))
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
