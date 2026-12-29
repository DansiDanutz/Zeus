import Foundation
import RegexBuilder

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
        let named = titles(in: [request] + corrections)
        let heard = heardAt ?? { _ in now }
        let asked = corrections.reduce(details(of: request, now: heard(request))) { $0.updated(by: details(of: $1, now: heard($1)), saying: withoutNames($1)) }
        let moves = ([request] + corrections).compactMap { Move(withoutNames($0), now: heard($0)) }
        guard !asked.times.isEmpty || !asked.days.isEmpty else { return .nothingToCompare }
        let app = bundleID == "com.apple.iCal" ? "Calendar" : "Reminders"
        let known = Set(([request] + corrections).flatMap(Self.words))
        let fitting = shown.filter { line in named.texts.contains { isEntry(line, called: $0, bundleID: bundleID, known: known) } }
        let words = Set(([request] + corrections + typed).flatMap(Self.words))
        // "Dentist follow-up" is not the event "Dentist", also when that one is not in sight.
        let own = !fitting.isEmpty || named.areCertain ? fitting : shown.filter { line in
            let name = Self.words(Self.name(of: line, bundleID: bundleID))
            return !name.isEmpty && words.isSuperset(of: name)
        }
        guard !own.isEmpty else { return .unseen(app) }
        // A change without a clear "to" may name what it was as well.
        let isUnclear = moves.isEmpty && ([request] + corrections).contains(where: changesEntry)
        // An event from 15:00 to 16:00 that did not move shows 16:00 too, so then the start counts.
        // So does a new one from 15:00 to 16:00 that was to start at 16:00.
        let start = moves.contains(where: \.movesStart) ? asked.times.first
            : moves.isEmpty && (!isUnclear || onlyReplaces(request, corrections)) && bundleID == "com.apple.iCal" ? newStart(of: request, corrections: corrections, heardAt: heard) : nil
        if own.contains(where: { line in
            fits(asked, RequestedDetails(line, now: now), isUnclear: isUnclear) && (start == nil || start == startTime(of: line, bundleID: bundleID, now: now))
        }) { return .right }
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

    static func unverified(_ app: String) -> String {
        "Not confirmed: I could not see the saved entry in \(app), so please check its date and time before you try again."
    }

    // MARK: - Reading

    private static func fits(_ asked: RequestedDetails, _ saved: RequestedDetails, isUnclear: Bool) -> Bool {
        let day = asked.days.isEmpty || asked.days.contains { day in saved.days.contains { day.fits($0) } }
        let time = asked.times.isEmpty || (isUnclear ? !Set(asked.times).isDisjoint(with: saved.times) : Set(asked.times).isSubset(of: saved.times))
        return day && time
    }

    /// A time in relation to another one, such as "30 minutes before my 15:00 meeting", is not the time to look for.
    private static func details(of text: String, now: Date) -> RequestedDetails {
        var plain = withoutNames(text)
        // "At 16:00 with an alert at 15:45": the entry shows only the first one.
        let withoutAlert = plain.replacing(/(?i)\b(?:alerts?|alarms?|notif\w*)\b[^.;,\n]*/, with: " ")
        if !RequestedDetails(withoutAlert, now: now).times.isEmpty { plain = withoutAlert }
        var details = Move(plain, now: now)?.wanted ?? RequestedDetails(withoutOldValue(plain), now: now)
        if plain.lowercased().contains(/\b(?:before|after|earlier|later|every|until)\b/) { details.times = [] }
        return details
    }

    /// "Move it from 15:00 to 16:00": what it was and what it should be.
    private struct Move {
        /// What is not moved stays as it was named.
        let wanted: RequestedDetails
        let movesStart: Bool

        /// Nil when the text moves nothing, or has no "to" with a time or day after it.
        init?(_ text: String, now: Date) {
            guard changesEntry(text) else { return nil }
            let text = withoutOldValue(text)
            let goals = text.matches(of: /(?i)\bto\s+(?:(?:be|start|begin|the|at|on|from)\s+)*(?=\S)/).filter { match in
                let next = String(text[match.range.upperBound...].prefix(18))
                return !Move.isEmpty(RequestedDetails(next, now: now)) && next.contains(/^(?i)(?:\d|today|tonight|tomorrow|(?:mon|tues|wednes|thurs|fri|satur|sun)day|jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)/)
            }
            guard let first = goals.first else {
                // "From 15:00 to noon" names only the old time in a way that can be compared.
                guard text.contains(/(?i)\bfrom\b[^.;\n]*\d[^.;\n]*\bto\b/) else { return nil }
                wanted = RequestedDetails("", now: now)
                movesStart = false
                return
            }
            // "15:00 to 15:30 to 16:00" has a "to" inside the old time, "to 16:00 to 17:00" one inside the new.
            // In "the event on 5 January to 05:00 to 05:30" the day only says which event it is.
            let before = RequestedDetails(String(text[..<first.range.lowerBound]), now: now)
            let begins = RequestedDetails(String(text[first.range.upperBound...].prefix(18)), now: now)
            // The first "to" of "from 3 to 4pm to 5pm" belongs to the old time.
            let isInOldRange = text[..<first.range.lowerBound].contains(
                /(?i)\bfrom\s+(?:(?:half|(?:a\s+)?quarter)\s+(?:past|to)\s+)?(?:\d{1,2}|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|noon|midnight)(?:\s+o['’]?clock)?\s*$/)
            let isNewFirst = !isInOldRange && (Move.isEmpty(before) || before.times.isEmpty && !begins.times.isEmpty && begins.days.isEmpty)
            let split = isNewFirst ? first : goals[goals.count / 2]
            let old = RequestedDetails(String(text[..<split.range.lowerBound]), now: now), new = RequestedDetails(String(text[split.range.lowerBound...]), now: now)
            var result = new
            if new.times.isEmpty { result.times = old.times }
            if new.days.isEmpty { result.days = old.days }
            wanted = result
            movesStart = !new.times.isEmpty && !text.contains(/(?i)\b(?:ends?|ending|finish(?:es)?|extend|until|duration|alert|alarm)\b/)
        }

        private static func isEmpty(_ details: RequestedDetails) -> Bool { details.times.isEmpty && details.days.isEmpty }
    }

    /// "16:00 instead of 15:00", "at 16:00, not 15:00".
    private static func withoutOldValue(_ text: String) -> String {
        text.replacing(/(?i)\b(?:instead\s+of|rather\s+than|not)\s+[^.,;\n]*/, with: " ")
    }

    /// Calendar names the start before the end; in a reminder the only time stands after its name.
    private static func startTime(of line: String, bundleID: String, now: Date) -> Int? {
        let name = Self.name(of: line, bundleID: bundleID)
        let rest = name.isEmpty ? line : line.replacing(name, with: " ", maxReplacements: 1)
        return RequestedDetails(rest, now: now).times.first
    }

    /// When a new event is to begin. Nil when the request does not say it, such as "ending at 16:00".
    private static func newStart(of request: String, corrections: [String], heardAt: (String) -> Date) -> Int? {
        func beginning(_ text: String) -> RequestedDetails {
            let plain = withoutOldValue(withoutNames(text)).replacing(/(?i)\b(?:ends?|ending|finish\w*|until|till|alerts?|alarms?|remind\w*|notif\w*)\b(?:(?!\b(?:start\w*|begin\w*|from)\b)[^.;,\n])*/, with: " ")
            var details = RequestedDetails(plain, now: heardAt(text))
            if plain.lowercased().contains(/\b(?:before|after|earlier|later|every)\b/) { details.times = [] }
            return details
        }
        return corrections.reduce(beginning(request)) { $0.updated(by: beginning($1), saying: withoutNames($1)) }.times.first
    }

    private static func withoutNames(_ text: String) -> String { text.replacing(#/"[^"\n]*"|“[^”\n]*”/#, with: " ") }

    /// "Add … at 15:00", and then "make it 16:00 instead": the new time takes the place of the old one, and nothing is unclear.
    private static func onlyReplaces(_ request: String, _ corrections: [String]) -> Bool {
        !changesEntry(request) && corrections.filter(changesEntry).allSatisfy { $0.lowercased().contains(/\binstead\b/) && RequestedDetails(withoutOldValue(withoutNames($0))).times.count == 1 }
    }

    private static func removes(_ text: String) -> Bool {
        instructs(text, /(?:delete|remove|cancel|complete|(?:mark|tick|check)\b[^.;\n]*\b(?:completed?|done|finished|off))\b/)
    }
    private static func changesEntry(_ text: String) -> Bool {
        withoutNames(text).lowercased().contains(/\binstead\b/) || instructs(text, /(?:move|reschedule|change|shift|postpone|push|rename|update|edit)\b/)
    }

    /// Whether the text tells Zeus to do this. In "add a reminder to cancel the gym" and "create an event called Call Mark"
    /// the word belongs to the new entry.
    private static func instructs(_ text: String, _ verb: some RegexComponent) -> Bool {
        let plain = withoutNames(text).lowercased()
        let isNew = plain.contains(/^\W*(?:(?:please|zeus|ok|okay|hi|hey|can|could|would|you|i|want|need|to)\W+)*(?:create|add|schedule|remind|new|set\s+up|(?:make|put|set)\s+(?:me\s+)?an?)\b/)
        guard isNew else { return plain.contains(Regex { Anchor.wordBoundary; verb }) }
        return plain.contains(Regex { /(?:[.!?,;\n]\s*|\b(?:and|then|please|you)\s+)(?:(?:just|also|then|please|actually|no)\W+)*/; verb })
    }

    private static func quoted(_ text: String) -> [String] {
        text.matches(of: #/"([^"\n]+)"|“([^”\n]+)”/#).compactMap { ($0.1 ?? $0.2).map(String.init) }
    }

    /// The texts in quotes that name the entry. Not certain when they may be something else, such as a note or a calendar.
    private static func titles(in requests: [String]) -> (texts: [String], areCertain: Bool) {
        let naming = #/(?i)\b(?:called|named|titled|title|name|event|reminder|appointment|entry|meeting|task|call\s+it)\s*(?:it|is|to|as|of|:)?\s*$|\b(?:create|add|schedule)\s+$|\brename\b.*\bto\s+$/#
        // The latest name counts, and of "rename A to B" the second one.
        for (index, request) in requests.enumerated().reversed() {
            let found = request.matches(of: #/"([^"\n]+)"|“([^”\n]+)”/#)
                .filter { String(request[..<$0.range.lowerBound].suffix(120)).contains(naming) && !request[$0.range.upperBound...].contains(#/^\s+(?i:calendar|list)\b/#) && !isRuledOut(request[..<$0.range.lowerBound]) && !namesACalendar(request[..<$0.range.lowerBound]) }
                .compactMap { ($0.1 ?? $0.2).map(String.init) }
            if request.contains(#/(?i)\brename\b/#), let last = found.last { return ([last], true) }
            if !found.isEmpty { return (found, true) }
            // "Rename it to Checkup" replaces the earlier name, also without quotes.
            let renaming = #/(?i)\b(?:rename|(?:call|name|title)\s+(?:it|the\s+(?:event|reminder|entry|appointment))|change\s+(?:its|the)\s+(?:name|title))\b(?:\s+(?:it|the\s+\w+))?(?:\s+(?:to|as))?\s+(?!off\b|to\b)([^.,;!?\n"“]{2,60}?)(?=\s*(?:[.,;!?\n]|$)|\s+(?:at|on|from|for|instead|please|and|today|tomorrow)\b)/#
            if index > 0, let new = request.matches(of: renaming).first(where: { !isRuledOut(request[..<$0.range.lowerBound]) && !namesACalendar(request[..<$0.1.startIndex]) }) { return ([String(new.1)], true) }
        }
        return (requests.flatMap(quoted), false)
    }

    /// "Rename the calendar to Health", "a list called Home": the name that follows is not that of an entry.
    private static func namesACalendar(_ before: Substring) -> Bool {
        withoutNames(String(before)).contains(#/(?i)\b(?:(?:rename|call|name|title|change)\s+(?:(?:the\s+)?(?:name|title)\s+of\s+)?(?:(?:the|my|our|this|that)\s+)?(?:(?!event|reminder|entry|appointment|in\b|on\b)\w+\s+)?(?:calendar|(?:reminders?\s+)?list)(?:['’]s\s+(?:name|title))?(?:\s+(?:to|as|it))?|(?:calendar|list)\s+(?:called|named|titled))\s*$/#)
    }

    /// "Do not rename it to Checkup": what follows such a beginning is not wanted. "Don't forget to" asks for it.
    private static func isRuledOut(_ before: Substring) -> Bool {
        let clause = withoutNames(String(before)).split(whereSeparator: { ".;!?\n".contains($0) }).last.map(String.init) ?? ""
        let own = clause.matches(of: #/(?i)\b(?:but|instead|then)\b|,\s*(?=(?:please|just|call|name|title|rename|change)\b|$)/#).last.map { String(clause[$0.range.upperBound...]) } ?? clause
        return own.contains(#/(?i)\b(?:don['’]?t|do\s+not|never|not|without|no\s+need\s+to|stop)\s+(?!forget|fail|hesitate|only)/#)
            || own.contains(#/(?i)\b(?:don['’]?t|do\s+not|never|not|without|no\s+need\s+to)\s*$/#)
    }

    /// The whole name, not a part of a longer one. A place may follow it when the request names that too.
    private static func isEntry(_ line: String, called title: String, bundleID: String, known: Set<String>) -> Bool {
        func plain(_ text: String) -> String { text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
        let title = plain(title)
        if bundleID != "com.apple.iCal" {
            let rest = plain(line.range(of: ", ").map { String(line[$0.upperBound...]) } ?? line)
            return rest == title || rest.hasPrefix(title + ",")
        }
        let name = plain(name(of: line, bundleID: bundleID))
        if name == title { return true }
        guard name.hasPrefix(title) else { return false }
        let more = String(name.dropFirst(title.count))
        return more.contains(#/^(?:,|\s+(?:at|in|@))\s/#) && known.union(["at", "in"]).isSuperset(of: words(more))
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// "Dentist. Starts on 12 January …" or "Incomplete, Call the accountant, 4 Jan 2027 at 09:00".
    private static func name(of line: String, bundleID: String) -> String {
        if bundleID == "com.apple.iCal" { return (line.range(of: ". Starts ") ?? line.range(of: ". ")).map { String(line[..<$0.lowerBound]) } ?? "" }
        let parts = line.components(separatedBy: ", ")
        return parts.count > 1 ? parts[1] : ""
    }
}
