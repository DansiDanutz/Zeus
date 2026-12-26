import Foundation

/// Compares the event or reminder that Calendar or Reminders now shows with what the person asked for.
enum SavedEntryCheck {
    enum Result: Equatable {
        case right
        case wrong(String)
        /// The entry is not in sight, so nobody can tell from here.
        case unseen(String)
        /// The request says nothing that can be compared.
        case nothingToCompare
    }

    /// `typed` is what Zeus typed into the app; `shown` are the entries the app shows.
    static func check(request: String, corrections: [String], typed: [String], shown: [String], bundleID: String, now: Date = Date(),
                      heardAt: ((String) -> Date)? = nil) -> Result {
        guard !([request] + corrections).contains(where: removes) else { return .nothingToCompare }
        let titles = ([request] + corrections).flatMap(quoted)
        let heard = heardAt ?? { _ in now }
        let asked = corrections.reduce(details(of: request, now: heard(request))) { $0.updated(by: details(of: $1, now: heard($1)), saying: withoutNames($1)) }
        guard !asked.times.isEmpty || !asked.days.isEmpty else { return .nothingToCompare }
        let app = bundleID == "com.apple.iCal" ? "Calendar" : "Reminders"
        let named = shown.filter { line in titles.contains { line.localizedCaseInsensitiveContains($0) } }
        let words = Set(([request] + corrections + typed).flatMap(Self.words))
        let own = !named.isEmpty ? named : shown.filter { line in
            let name = Self.words(Self.name(of: line, bundleID: bundleID))
            return !name.isEmpty && words.isSuperset(of: name)
        }
        guard !own.isEmpty else { return .unseen(app) }
        // "Move it from 3 to 4 PM" names what it was as well.
        let changes = ([request] + corrections).contains(where: changesEntry)
        if own.contains(where: { fits(asked, RequestedDetails($0, now: now), changes: changes) }) { return .right }
        let wanted = (asked.days.map(\.text) + asked.times.map(RequestedDetails.clock)).joined(separator: ", ")
        return .wrong("\(app) shows \"\(own.prefix(2).joined(separator: "\" and \""))\", but the person asked for \(wanted)")
    }

    static func message(wrong: String) -> String {
        "\(wrong). Open that entry, correct it, click beside it so that it is saved, look at it again, and then call done. "
            + "If it only is another entry with the same name, show the day that was asked for."
    }

    static func message(unseen app: String) -> String {
        "The entry is not in sight in \(app), so it cannot be checked. Show its day or list in \(app), compare the title, date, time and calendar or list with the request, and then call done."
    }

    static func note(unseen app: String) -> String { "I could not see the saved entry in \(app), so please check its date and time." }

    // MARK: - Reading

    private static func fits(_ asked: RequestedDetails, _ saved: RequestedDetails, changes: Bool) -> Bool {
        let day = asked.days.isEmpty || asked.days.contains { day in saved.days.contains { day.fits($0) } }
        let time = asked.times.isEmpty || (changes ? !Set(asked.times).isDisjoint(with: saved.times) : Set(asked.times).isSubset(of: saved.times))
        return day && time
    }

    /// A time in relation to another one, such as "30 minutes before my 15:00 meeting", is not the time to look for.
    private static func details(of text: String, now: Date) -> RequestedDetails {
        let plain = withoutNames(text)
        var details = RequestedDetails(plain, now: now)
        if plain.lowercased().contains(/\b(?:before|after|earlier|later|every|until)\b/) { details.times = [] }
        return details
    }

    private static func withoutNames(_ text: String) -> String { text.replacing(#/"[^"\n]*"|“[^”\n]*”/#, with: " ") }

    private static func removes(_ text: String) -> Bool { text.lowercased().contains(/\b(?:delete|remove|cancel|complete|mark)\b/) }
    private static func changesEntry(_ text: String) -> Bool {
        text.lowercased().contains(/\b(?:move|reschedule|change|shift|postpone|push|instead|rename|update|edit)\b/)
    }

    private static func quoted(_ text: String) -> [String] {
        text.matches(of: #/"([^"\n]+)"|“([^”\n]+)”/#).compactMap { ($0.1 ?? $0.2).map(String.init) }
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// "Dentist. Starts on 12 January …" or "Incomplete, Call the accountant, 4 Jan 2027 at 09:00".
    private static func name(of line: String, bundleID: String) -> String {
        if bundleID == "com.apple.iCal" { return line.range(of: ". ").map { String(line[..<$0.lowerBound]) } ?? "" }
        let parts = line.components(separatedBy: ", ")
        return parts.count > 1 ? parts[1] : ""
    }
}
