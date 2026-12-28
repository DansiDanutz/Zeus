import Foundation

/// The restaurant, hotel or shop named in the request, compared with the one on the confirmation. The right time at
/// another place is still the wrong booking.
enum OrderPlace {
    /// The latest instruction that names a place counts. Nil when none does.
    static func asked(in requests: [String]) -> String? { requests.lazy.reversed().compactMap(named).first }

    /// `confirming`: the sentences that say it went through. `details`: the page without its other offers.
    static func finding(asked: String?, confirming: [String], details: [String], fields: [String] = []) -> OrderCheck.Finding? {
        guard let asked else { return nil }
        let wanted = ownWords(asked)
        func shows(_ texts: [String]) -> Bool { texts.contains { contains(wanted, in: words($0)) } }
        let stated = (confirming.flatMap(booked) + details.flatMap(labelled)).filter { !ownWords($0).isEmpty }
        if stated.contains(where: { contains(wanted, in: words($0)) }) { return nil }
        // "Bistro Red West" is another branch than "Bistro Red East": each has a word that the other lacks.
        let branches = stated.filter { isOtherBranch(Set(ownWords($0)), than: Set(wanted)) }
        if !branches.isEmpty, branches.count == stated.count {
            return .wrong("the page shows the place \(branches[0]), but the person asked for \(asked)")
        }
        // "Continental Hotel" may well be the "Continental Bucharest", so only a name with nothing in common is another place.
        let others = stated.filter { Set(ownWords($0)).isDisjoint(with: wanted) }
        if !others.isEmpty, others.count == stated.count, !shows(confirming + details) {
            return .wrong("the page shows the place \(others[0]), but the person asked for \(asked)")
        }
        return stated.isEmpty && shows(confirming + details + fields) ? nil : .unseen("the place \(asked)")
    }

    private static func isOtherBranch(_ shown: Set<String>, than wanted: Set<String>) -> Bool {
        let extra = shown.subtracting(wanted), missing = wanted.subtracting(shown)
        guard !shown.isDisjoint(with: wanted), !extra.isEmpty, !missing.isEmpty else { return false }
        // A name that was heard or typed with one wrong letter is still that name.
        return !missing.allSatisfy { word in extra.contains { isMisspelt(word, $0) } }
    }

    private static func isMisspelt(_ one: String, _ other: String) -> Bool {
        guard min(one.count, other.count) >= 5, abs(one.count - other.count) <= 1, !(one + other).contains(where: \.isNumber) else { return false }
        let start = zip(one, other).prefix { $0 == $1 }.count, end = zip(one.reversed(), other.reversed()).prefix { $0 == $1 }.count
        return start + end >= max(one.count, other.count) - 1
    }

    // MARK: - Reading

    /// "Bistro Red" in "book a table at Bistro Red for 4 people". A correction in the same sentence counts, a further detail does not.
    private static func named(_ request: String) -> String? {
        var found: (place: String, end: String.Index)?
        for match in request.matches(of: #/\b(?i:at|from)\s+(?i:the\s+(?:restaurant|hotel|place|shop)\s+)?/#) {
            // "The Inn at Little Washington" is one name.
            if let earlier = found, match.range.lowerBound < earlier.end { continue }
            let before = request[..<match.range.lowerBound]
            guard let place = place(in: request[match.range.upperBound...]), !before.contains(#/(?i)\bnot\s+$/#) else { continue }
            let clause = before[(before.matches(of: #/[.;!?\n]|(?i:\b(?:and|then|remind)\b)/#).last?.range.upperBound ?? before.startIndex)...]
            let isFrom = match.output.lowercased().hasPrefix("from")
            // "No, from Bistro Blue" corrects the place; "Ana from Accounting" does not.
            let isCorrected = clause.contains(#/(?i)\b(?:no|sorry|actually|rather|i\s+mean|make\s+it|change\s+it)\b[\s,:–—-]*(?:to\s+)?(?:i\s+(?:want|meant)\s+)?(?:(?:get|it|them|one|food|dinner|lunch)\s+)*$/#)
            if let earlier = found {
                guard request[earlier.end..<match.range.lowerBound].contains(correction) || request[match.range.upperBound...].prefix(place.count + 12).contains(#/(?i)\binstead\b/#) else { continue }
            } else if !clause.contains(isFrom ? #/(?i)\b(?:order|buy|purchase|rent)\b/# : #/(?i)\b(?:book|reserve|order|buy|purchase|rent|table|room|reservation|booking|make\s+it|change\s+it|no|actually)\b/#),
                      !isCorrected, !request.contains(#/(?i)\binstead\b/#) { continue }
            // Behind the name, as "No Name" is no correction.
            found = (place, request.range(of: place, range: match.range.upperBound..<request.endIndex)?.upperBound ?? match.range.upperBound)
        }
        return found?.place
    }

    private static var correction: Regex<Substring> { #/(?i)\b(?:no|not|instead|actually|sorry|rather|i\s+mean|change|make)\b/# }

    private static func place(in rest: Substring) -> String? {
        if let quoted = rest.prefixMatch(of: #/["“]([^"“”\n]{2,60})["”]/#) { return usable(String(quoted.1)) }
        if let name = rest.prefixMatch(of: capitals), let place = usable(String(name.0)) { return place }
        // Spoken requests come without capitals. Then only a word such as "bistro" shows that this is a name.
        guard let name = rest.prefixMatch(of: #/(?i)(?:[\p{L}'’&]+\s+){0,3}?[\p{L}'’&]+(?=\s+(?:for|on|at|from|tomorrow|today|tonight|next|this|with|and|please|instead|under)\b|\s*(?:[,.;!?\n]|$))/#),
              !Set(words(String(name.0))).isDisjoint(with: kinds),
              !String(name.0).lowercased().contains(#/^(?:an?|any|some|my|our|this|that|another|which)\b|\b(?:near|nearby|in|by|best|same|cheapest|nearest|closest)\b/#) else { return nil }
        return usable(String(name.0))
    }

    private static var capitals: Regex<Substring> {
        #/(?:The\s+|the\s+(?=\p{Lu}))?\p{Lu}[\p{L}\d'’&.\-]*(?:\s+(?:(?:de|la|le|du|del|di|da|of|the|and|y|&|and\s+the)\s+)?(?:\p{Lu}|&)[\p{L}\d'’&\-]*)*/#
    }

    private static func usable(_ name: String) -> String? {
        let name = name.replacing(#/(?i)\s+(?:on\s+)?(?:(?:mon|tues|wednes|thurs|fri|satur|sun)day|today|tomorrow|tonight|january|february|march|april|may|june|july|august|september|october|november|december)$/#, with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: " .,"))
        // An address on the web names a site, and "Noon" or "Christmas" a time.
        guard !name.contains(#/\.\p{L}{2,}$/#), !name.lowercased().contains(#/^(?:noon|midnight|night|christmas|easter|new\s+year.*|home|once|least|\w+day)$/#),
              !ownWords(name).isEmpty, !Set(words(name)).isSubset(of: kinds) else { return nil }
        return name
    }

    /// "Restaurant: Bistro Red"
    private static func labelled(_ sentence: String) -> [String] {
        sentence.matches(of: #/(?i)\b(?:restaurant|venue|hotel|property|shop|store|salon|clinic)(?:\s+name)?\s*:\s*([^:;|,\n]{2,60})/#).map { trimmed(String($0.1)) }
    }

    /// "Your table at Bistro Red is confirmed"
    private static func booked(_ sentence: String) -> [String] {
        sentence.matches(of: #/(?i:\b(?:confirmed|booked|reserved|reservation|booking|table|room|people|guests|order)\b)\s+(?i:at|with|from)\s+/#).compactMap { match in
            sentence[match.range.upperBound...].prefixMatch(of: capitals).flatMap { usable(String($0.0)) }
        }
    }

    private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: CharacterSet(charactersIn: " .,")) }

    /// Says what kind of place it is, not which one.
    private static let kinds: Set<String> = [
        "the", "restaurant", "bistro", "hotel", "cafe", "bar", "grill", "pub", "pizzeria", "trattoria", "brasserie", "tavern", "inn", "resort",
        "hostel", "salon", "spa", "clinic", "shop", "store", "house", "kitchen", "diner", "steakhouse", "bakery", "theatre", "theater", "cinema",
    ]

    private static func words(_ text: String) -> [String] {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).replacing(#/['’]/#, with: "")
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private static func ownWords(_ name: String) -> [String] {
        let all = words(name), own = all.filter { !kinds.contains($0) }
        return own.isEmpty ? all : own
    }

    /// One after the other, except for words such as "hotel" between them.
    private static func contains(_ wanted: [String], in text: [String]) -> Bool {
        let plain = Set(wanted).isDisjoint(with: kinds) ? text.filter { !kinds.contains($0) } : text
        guard !wanted.isEmpty, plain.count >= wanted.count else { return false }
        return (0...(plain.count - wanted.count)).contains { Array(plain[$0..<($0 + wanted.count)]) == wanted }
    }
}
