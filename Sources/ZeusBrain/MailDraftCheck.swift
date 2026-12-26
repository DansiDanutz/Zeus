import Foundation
import ZeusDesktop

/// Compares the open Mail draft with what the person asked for. Mail can replace a typed address with one of
/// its own suggestions, and on a screenshot that looks like any other recipient.
enum MailDraftCheck {
    static let bundleID = "com.apple.mail"
    /// How long Mail may still offer the suggestion that belonged to the empty field.
    static let suggestionDelay: Duration = .milliseconds(600)

    struct Problem: Equatable {
        let message: String
        /// False when Mail may only be showing the right person's name instead of the address.
        let isCertain: Bool
        /// What a finished task has to mention when it cannot be told whether the recipient is right.
        let note: String
    }

    private struct Wanted {
        let to: [String]
        let mentionsCopy: Bool
        let subject: String?
    }

    static func isAddress(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).wholeMatch(of: /[\w.+\-]+@[\w\-]+(?:\.[\w\-]+)+/) != nil
    }

    /// Nil when the draft fits, or when the request does not say who it is for.
    static func problem(in draft: MailDraftFields, goal: String, corrections: [String], isFinished: Bool) -> Problem? {
        guard let wanted = wanted(goal: goal, corrections: corrections) else { return nil }
        let addressed = Set((draft.to + draft.cc).map { $0.lowercased() })
        let request = ([goal] + corrections).joined(separator: "\n").lowercased()
        // A name from the request is right, but an address may be the one that a correction replaced.
        let strangers = draft.to.filter { !wanted.to.contains($0.lowercased()) && (isAddress($0) || !request.contains($0.lowercased())) }
        let missing = wanted.to.filter { !addressed.contains($0) }
        let copied = wanted.mentionsCopy ? [] : draft.cc
        let to = wanted.to.joined(separator: ", ")
        let howToFix = "Click the To field, press cmd+a and Delete, type \(to), look at the field, and only then press Tab."

        if let misplaced = copied.first(where: { text in
            wanted.to.contains(text.lowercased()) || text.lowercased() == wanted.subject?.lowercased() || text.count > 60
        }) {
            return Problem(message: "The Cc field of the Mail draft holds \"\(misplaced)\", which does not belong there. Click the Cc field, "
                + "press cmd+a and Delete. The draft goes to \(to).", isCertain: true, note: "")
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
        // A name that may be right must not hide a subject that is certainly wrong.
        if isFinished, recipientProblem?.isCertain != true, let subject = wanted.subject, plain(draft.subject) != plain(subject) {
            return Problem(message: "The subject of the Mail draft is \"\(draft.subject)\", but the person asked for \"\(subject)\". Correct it.",
                           isCertain: true, note: "")
        }
        return recipientProblem
    }

    private static func wanted(goal: String, corrections: [String]) -> Wanted? {
        // The latest text that names a recipient counts. "Also send it to" adds one, and then nothing can be ruled out.
        guard let source = ([goal] + corrections).last(where: { !recipients(in: $0).isEmpty }) else { return nil }
        if source != goal, source.firstMatch(of: /\b(?:also|too|add|as well)\b/.ignoresCase()) != nil { return nil }
        let everything = ([goal] + corrections).joined(separator: "\n")
        let changesSubject = corrections.contains { $0.localizedCaseInsensitiveContains("subject") }
        return Wanted(
            to: recipients(in: source),
            mentionsCopy: everything.firstMatch(of: /\b(?:b?cc|copy|copied|copying)\b/.ignoresCase()) != nil,
            subject: changesSubject ? nil
                : goal.firstMatch(of: /\bsubject(?:\s+line)?:?\s+(?:of\s+)?["“]([^"”\n]+)["”]/.ignoresCase()).map { String($0.output.1) }
        )
    }

    /// The addresses in "draft an email to a@b.c and Bob <d@e.f>". An address elsewhere, such as one the mail
    /// should mention, is not a recipient. Empty when the list cannot be read completely.
    private static func recipients(in text: String) -> [String] {
        let start = /\b(?:e-?mail|mail|draft|message|send|write|address)(?:[^.!?\n]|\.(?=\S))*?\b(?:to|for):?\s+(?=(?:[^\s@.,;]+\s+){0,3}[<(]?[\w.+\-]+@)/.ignoresCase()
        guard let opening = text.firstMatch(of: start) else { return [] }
        let rest = text[opening.range.upperBound...]
        let sentence = rest[..<(rest.firstMatch(of: /[.!?](?:\s|$)|\n/)?.range.lowerBound ?? rest.endIndex)]
        let list = /^(?:[^\s@.,;]+\s+){0,3}[<(]?[\w.+\-]+@[\w\-]+(?:\.[\w\-]+)+[>)]?(?:(?:\s*[,;&]\s*(?:and\s+)?|\s+and\s+)(?:[^\s@.,;]+\s+){0,3}[<(]?[\w.+\-]+@[\w\-]+(?:\.[\w\-]+)+[>)]?)*/.ignoresCase()
        guard let named = sentence.firstMatch(of: list) else { return [] }
        let found = addresses(in: String(named.output))
        let copied = sentence[named.range.upperBound...].firstMatch(of: /\b(?:b?cc|copy)\b/.ignoresCase()) != nil
        return copied || found.count == addresses(in: String(sentence)).count ? found : []
    }

    private static func addresses(in text: String) -> [String] {
        text.matches(of: /[\w.+\-]+@[\w\-]+(?:\.[\w\-]+)+/).map { String($0.output).lowercased() }
    }

    private static func plain(_ text: String) -> String {
        text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
