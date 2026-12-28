import Foundation
import ZeusDesktop

/// Compares the open Mail draft with what the person asked for. Mail can replace a typed address with one of
/// its own suggestions, and on a screenshot that looks like any other recipient.
enum MailDraftCheck {
    static let bundleID = "com.apple.mail"
    /// How long Mail may still offer the suggestion that belonged to the empty field.
    static let suggestionDelay: Duration = .milliseconds(600)

    /// Mail can be busy for a moment, for example while it saves.
    static let secondReadDelay: Duration = .milliseconds(500)
    static let unreadNote = "Mail did not let me read the draft, so please check its recipients and subject."

    struct Problem: Equatable {
        let message: String
        /// False when Mail may only be showing the right person's name instead of the address.
        let isCertain: Bool
        /// What a finished task has to mention when it cannot be told whether the recipient is right.
        let note: String
    }

    private struct Wanted {
        let to: [String]
        /// The words beside the addresses, such as "Maria Pop".
        let names: String
        /// Nil when the request says something about copies that cannot be compared.
        let cc: [String]?
        /// Nil together with `cc`.
        let bcc: [String]?
        let subject: String?
    }

    /// Without an address in the request there is nothing to compare a draft with.
    static func isComparable(goal: String, corrections: [String]) -> Bool { wanted(goal: goal, corrections: corrections) != nil }

    static func isAddress(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).wholeMatch(of: /[\w.+\-]+@[\w\-]+(?:\.[\w\-]+)+/) != nil
    }

    /// Nil when the draft fits, or when the request does not say who it is for.
    static func problem(in draft: MailDraftFields, goal: String, corrections: [String], isFinished: Bool) -> Problem? {
        guard let wanted = wanted(goal: goal, corrections: corrections) else { return nil }
        let addressed = Set((draft.to + draft.cc).map { $0.lowercased() })
        // A name from the request is right, but an address may be the one that a correction replaced.
        let strangers = draft.to.filter { !wanted.to.contains($0.lowercased()) && (isAddress($0) || !wanted.names.contains($0.lowercased())) }
        let missing = wanted.to.filter { !addressed.contains($0) }
        let copied = wanted.cc == nil ? [] : draft.cc.filter { !(wanted.cc ?? []).contains($0.lowercased()) }
        let to = wanted.to.joined(separator: ", ")
        let howToFix = "Click the To field, press cmd+a and Delete, type \(to), look at the field, and only then press Tab. "
            + "If this is another draft, leave it alone and open the one for this task."

        if let misplaced = copied.first(where: { text in
            isAddress(text) || text.lowercased() == wanted.subject?.lowercased() || text.count > 60
        }) {
            return Problem(message: "The Cc field of the Mail draft holds \"\(misplaced)\", which does not belong there. Click the Cc field, "
                + "press cmd+a and Delete. The draft goes to \(to).", isCertain: true, note: "")
        }
        if let wantedBlind = wanted.bcc, let misplaced = draft.bcc.first(where: { isAddress($0) && !wantedBlind.contains($0.lowercased()) }) {
            return Problem(message: "The Bcc field of the Mail draft holds \"\(misplaced)\", which the person did not ask for there. Take it out.", isCertain: true, note: "")
        }
        var recipientProblem: Problem?
        if !strangers.isEmpty {
            let shown = strangers.joined(separator: ", ")
            // With as many names as missing addresses, the names may be those people's contact cards.
            let mayBeContacts = !strangers.contains(where: isAddress) && strangers.count == missing.count
            recipientProblem = Problem(
                message: "The To field of the Mail draft shows \"\(shown)\", but the person asked for \(to). "
                    + "Mail replaces typed text with its own suggestions. \(howToFix)",
                isCertain: !mayBeContacts,
                note: "Mail shows the recipient as \"\(shown)\"; check that this is \(to)."
            )
        } else if isFinished, !missing.isEmpty, draft.to.count < wanted.to.count {
            recipientProblem = Problem(message: "The Mail draft is not addressed to \(missing.joined(separator: ", ")). \(howToFix)", isCertain: true, note: "")
        }
        if isFinished, recipientProblem?.isCertain != true, let copy = wanted.cc?.first(where: { !addressed.contains($0) }),
           draft.cc.allSatisfy(isAddress) {
            return Problem(message: "The Mail draft has no copy to \(copy), which the person asked for. Type \(copy) into the Cc field.", isCertain: true, note: "")
        }
        if isFinished, recipientProblem?.isCertain != true, let copy = wanted.bcc?.first(where: { address in !draft.bcc.contains { $0.lowercased() == address } }),
           draft.bcc.allSatisfy(isAddress) {
            return Problem(message: "The Mail draft has no blind copy to \(copy), which the person asked for. Type \(copy) into the Bcc field. "
                + "If there is no such field, choose View > Bcc Address Field first.", isCertain: true, note: "")
        }
        // A name that may be right must not hide a subject that is certainly wrong.
        if isFinished, recipientProblem?.isCertain != true, let subject = wanted.subject, plain(draft.subject) != plain(subject) {
            return Problem(message: "The subject of the Mail draft is \"\(draft.subject)\", but the person asked for \"\(subject)\". Correct it.",
                           isCertain: true, note: "")
        }
        guard recipientProblem?.isCertain != true, isFinished, let wantedCopies = wanted.cc else { return recipientProblem }
        // As many names as missing addresses may be those people's contact cards.
        let names = copied.filter { !isAddress($0) }
        guard names.count > wantedCopies.filter({ !addressed.contains($0) }).count else { return recipientProblem }
        let shown = names.joined(separator: ", ")
        let copyProblem = Problem(
            message: "The Cc field of the Mail draft also shows \"\(shown)\". Remove it if it came from a suggestion "
                + "while typing. Leave it if Mail put it there itself, as it can do with a copy to the sender.",
            isCertain: false, note: "Mail also shows a copy to \"\(shown)\"; check that this is wanted."
        )
        guard let recipientProblem else { return copyProblem }
        return Problem(message: recipientProblem.message + " " + copyProblem.message, isCertain: false,
                       note: recipientProblem.note + " " + copyProblem.note)
    }

    /// What is still missing in a draft that cannot be read, going by what was typed. Nil when it was all entered.
    static func unwritten(goal: String, corrections: [String], entered: [String], hasAttachment: Bool, isInFront: Bool) -> String? {
        // A link holds the text encoded. A subject may also be typed in parts.
        let texts = (entered + [entered.joined()]).flatMap { [plain($0), plain($0.removingPercentEncoding ?? $0)] }.filter { !$0.isEmpty }
        func message(_ missing: String) -> String {
            "Mail does not let the draft be read, and \(missing) was not entered in it. A new message alone is no finished draft. Fill it in, save it, and then call done."
        }
        // "Prepare a new Mail draft" asks for no more than an empty one.
        let asksForContent = ([goal] + corrections).contains { $0.contains(/@|\b(?:to|for|about|saying|says|subject|body|text|with|regarding|asking|telling|that)\b/.ignoresCase()) }
        if texts.isEmpty { return hasAttachment || !asksForContent ? nil : message("a recipient, subject or text") }
        guard isInFront, let wanted = wanted(goal: goal, corrections: corrections) else { return nil }
        // "ana" and then a suggestion of Mail enters ana@example.test as well.
        let addresses = wanted.to.filter { address in !texts.contains { $0.contains(address) || ($0.count > 1 && address.hasPrefix($0)) } }
        let subject = wanted.subject.flatMap { subject in texts.contains { $0.contains(plain(subject)) } ? nil : "the subject \"\(subject)\"" }
        let missing = addresses + [subject].compactMap(\.self)
        return missing.isEmpty ? nil : message(missing.joined(separator: " and "))
    }

    private static func wanted(goal: String, corrections: [String]) -> Wanted? {
        // The latest text that names a recipient counts. "Also send it to" adds one, and then nothing can be ruled out.
        guard let source = ([goal] + corrections.filter { !concernsOnlyTheBody($0) }).last(where: { !addresses(in: $0).isEmpty }), let list = recipientList(in: source) else { return nil }
        if source != goal, source.firstMatch(of: /\b(?:also|too|add|as well)\b/.ignoresCase()) != nil { return nil }
        let to = addresses(in: list)
        let copies = copies(goal: goal, corrections: corrections)
        return Wanted(
            to: to, names: to.reduce(list.lowercased()) { $0.replacingOccurrences(of: $1, with: " ") },
            cc: copies?.cc, bcc: copies?.bcc, subject: subject(goal: goal, corrections: corrections)
        )
    }

    /// "Put reply@example.test in the body" leaves the recipients as they were.
    private static func concernsOnlyTheBody(_ correction: String) -> Bool {
        correction.contains(/\b(?:in|into|to)\s+the\s+(?:(?:message|e-?mail|mail)\s+)?(?:body|text|signature)\b/.ignoresCase())
            && !correction.contains(/\b(?:b?cc|copy|recipients?|send|address(?:ed)?\s+it|instead|(?:to|for)\s+[\w.+\-]+@)/.ignoresCase())
    }

    /// The part "a@b.c and Bob <d@e.f>" of "draft an email to a@b.c and Bob <d@e.f> with ...". An address elsewhere,
    /// such as one the mail should mention, is not a recipient. Nil when the list cannot be read completely.
    private static func recipientList(in text: String) -> String? {
        let start = /\b(?:e-?mail|mail|draft|message|send|write|address)(?:[^.!?\n]|\.(?=\S))*?\b(?:to|for):?\s+(?=(?:[^\s@.,;]+\s+){0,3}[<(]?[\w.+\-]+@)/.ignoresCase()
        // "Email a@b.c" at the start of a sentence, but not "with the text: email a@b.c".
        let direct = /(?:^|[.!?]\s+|\n\s*)(?:(?:please|then|now)\s+)?e-?mail\s+(?=[<(]?[\w.+\-]+@)/.ignoresCase()
        let openings = [text.firstMatch(of: direct)?.range, text.firstMatch(of: start)?.range].compactMap { $0 }
        guard let opening = openings.min(by: { $0.lowerBound < $1.lowerBound }) else { return nil }
        let rest = text[opening.upperBound...]
        let sentence = rest[..<(rest.firstMatch(of: /[.!?](?:\s|$)|\n/)?.range.lowerBound ?? rest.endIndex)]
        let list = /^(?:[^\s@.,;]+\s+){0,3}[<(]?[\w.+\-]+@[\w\-]+(?:\.[\w\-]+)+[>)]?(?:(?:\s*[,;&]\s*(?:and\s+)?|\s+and\s+)(?!b?cc\b|copy\b)(?:[^\s@.,;]+\s+){0,3}[<(]?[\w.+\-]+@[\w\-]+(?:\.[\w\-]+)+[>)]?)*/.ignoresCase()
        guard let named = sentence.firstMatch(of: list) else { return nil }
        // "a@b.c and Bob" goes on with a person that Mail may show under any name.
        let goesOn = /^\s*(?:$|[,;(]?\s*(?:and\s+)?(?:b?cc|copy|subject|with|about|saying|containing|titled|that|asking|regarding|from|using|attach|list|include|save|put|leave|keep|do|don't)\b)/.ignoresCase()
        guard sentence[named.range.upperBound...].firstMatch(of: goesOn) != nil else { return nil }
        return String(named.output)
    }

    /// Nil when one of the copies cannot be read completely, such as "cc my boss".
    private static func copies(goal: String, corrections: [String]) -> (cc: [String], bcc: [String])? {
        let mention = /\b(?:b?cc|copy|copied|copying)\b/.ignoresCase()
        guard corrections.allSatisfy({ $0.firstMatch(of: mention) == nil }) else { return nil }
        guard goal.firstMatch(of: mention) != nil else { return ([], []) }
        let list = /\b(b?cc):?\s+(?:to\s+)?([\w.+\-]+@[\w\-]+(?:\.[\w\-]+)+(?:(?:\s*[,;&]\s*(?:and\s+)?|\s+and\s+)[\w.+\-]+@[\w\-]+(?:\.[\w\-]+)+)*)(?=\s*(?:$|[.\n]|with\b|[,;]?\s*(?:and\s+)?(?:b?cc|subject|with|about|saying)\b))/.ignoresCase()
        let named = goal.matches(of: list)
        guard named.count == goal.matches(of: mention).count else { return nil }
        func people(_ field: String) -> [String] { named.filter { $0.output.1.lowercased() == field }.flatMap { addresses(in: String($0.output.2)) } }
        return (people("cc"), people("bcc"))
    }

    /// The latest quoted subject. Nil when there is none, or when a correction says it in another way.
    private static func subject(goal: String, corrections: [String]) -> String? {
        guard let source = ([goal] + corrections).last(where: { $0.localizedCaseInsensitiveContains("subject") }) else { return nil }
        let quoted = /\bsubject(?:\s+line)?:?\s+(?:(?:of|to|is|as|should\s+be|must\s+be):?\s+)?["“]([^"”\n]+)["”]/.ignoresCase()
        return source.firstMatch(of: quoted).map { String($0.output.1) }
    }

    private static func addresses(in text: String) -> [String] {
        text.matches(of: /[\w.+\-]+@[\w\-]+(?:\.[\w\-]+)+/).map { String($0.output).lowercased() }
    }

    private static func plain(_ text: String) -> String {
        text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
