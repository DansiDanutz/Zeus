import Foundation

/// The times, days and amounts in a text, so that what was asked for can be compared with what an app or page shows.
struct RequestedDetails: Equatable {
    struct Day: Hashable {
        let year: Int?
        let month: Int
        let day: Int

        /// A day without a year fits any year.
        func fits(_ other: Day) -> Bool {
            month == other.month && day == other.day && (year == nil || other.year == nil || year == other.year)
        }
    }

    /// Minutes after midnight, in the order in which they are named.
    var times: [Int] = []
    var days: [Day] = []
    /// Such as people or nights, with every number named for them.
    var counts: [String: Set<Int>] = [:]

    var isEmpty: Bool { times.isEmpty && days.isEmpty && counts.isEmpty }

    init(_ text: String, now: Date = Date(), calendar: Calendar = .current) {
        let text = text.lowercased()
        times = Self.times(in: text)
        days = Self.days(in: text, now: now, calendar: calendar)
        counts = Self.counts(in: text)
    }

    /// `text` is what `later` was read from. "One hour later" moves the time; other words that change it, such as
    /// "in the evening instead", name none to compare with, so the old one no longer counts. Mentioning hours or days
    /// alone, such as "also check the opening hours", changes nothing.
    func updated(by later: RequestedDetails, saying text: String) -> RequestedDetails {
        let text = text.lowercased().replacing(Self.asides, with: " ")
        var next = self
        if !later.times.isEmpty {
            next.times = later.times
        } else if let minutes = Self.shift(in: text) {
            // With a start and an end, it is not clear which one moves.
            let moved = times.count == 1 ? times[0] + minutes : -1
            next.times = (0..<24 * 60).contains(moved) ? [moved] : []
        } else if text.contains(Self.movesTime) {
            next.times = []
        }
        if !later.days.isEmpty || text.contains(Self.movesDay) { next.days = later.days }
        if later.counts["people"] != nil { next.counts["adults"] = nil; next.counts["children"] = nil }
        if later.counts["adults"] != nil { next.counts["people"] = nil }
        next.counts.merge(later.counts) { $1 }
        return next
    }

    /// Hours and days that are not those of the request: opening hours, something to look up, or an alert.
    private static var asides: Regex<Substring> { /\b(?:open(?:ing)?|clos(?:ed|ing)|business|working|office|visiting)\s+(?:hours?|times?|days?)\b|\bgood\s+(?:morning|afternoon|evening)\b|\b(?:check(?![\s-]*(?:in|out)\b)|tell\s+me|find\s+out|see\s+(?:if|whether)|let\s+me\s+know|ask|look\s+up|remind|alert|alarm|notif(?:y|ication))\b[^.;,\n]*?(?=[.;,\n]|\band\b|$)/ }
    private static var movesTime: Regex<Substring> { /\b(?:\d{1,3}|an?|one|two|three|four|five|ten|fifteen|twenty|thirty|few)\s+(?:hours?|minutes?|mins?)\s+(?:later|earlier|sooner|before|after|back|forward)\b|\b(?:move|push|shift|postpone|delay|bring|reschedule)\b[^.;\n]*\b(?:hours?|minutes?|mins?|later|earlier|sooner)\b|\b(?:bit|little|much)\s+(?:later|earlier)\b|^\W*(?:no\W+)?(?:make\s+it\s+)?(?:later|earlier|sooner)\b|\b(?:noon|midday|midnight|morning|afternoon|evening|o'clock|half\s+past|quarter\s+(?:past|to))\b|\b(?:at|to)\s+\d{1,2}(?=\s*(?:$|[\n,;.!?]|instead\b|please\b))/ }
    private static var movesDay: Regex<Substring> { /\b(?:(?:mon|tues|wednes|thurs|fri|satur|sun)day|weekend|(?:next|following|previous)\s+(?:day|week|month)|(?:days?|weeks?|months?)\s+(?:later|earlier|sooner|before|after|back|forward))\b|\b(?:move|push|shift|postpone|delay|bring|reschedule)\b[^.;\n]*\b(?:days?|weeks?|months?)\b|\b\d{1,2}(?:st|nd|rd|th)\b(?!\s+(?:floor|table|room|row|seat|person|time|street|avenue))/ }

    /// The minutes in "one hour later" or "30 minutes earlier". Nil for the end of something, which need not move its start.
    private static func shift(in text: String) -> Int? {
        guard let match = text.firstMatch(of: /\b(half\s+an|\d{1,3}|an?|one|two|three|four|five|ten|fifteen|twenty|thirty)\s+(hours?|minutes?|mins?)\s+(later|earlier)\b/),
              !text.contains(/\b(?:ends?|finish(?:es)?|stops?|until)\b/) else { return nil }
        let words = ["a": 1, "an": 1, "fifteen": 15, "twenty": 20, "thirty": 30]
        let unit = match.2.hasPrefix("hour") ? 60 : 1
        let amount = match.1.hasPrefix("half") ? unit / 2 : (Int(match.1) ?? words[String(match.1)] ?? numbers[String(match.1)] ?? 0) * unit
        return amount == 0 ? nil : match.3 == "later" ? amount : -amount
    }

    /// How many people come: named as such, or adults and children together.
    var people: Set<Int> {
        if let people = counts["people"] { return people }
        let adults = counts["adults"] ?? [], children = counts["children"] ?? [0]
        guard adults.count == 1, children.count == 1 else { return [] }
        return [adults.first! + children.first!]
    }

    static func clock(_ minutes: Int) -> String { String(format: "%02d:%02d", minutes / 60, minutes % 60) }

    // MARK: - Reading

    /// A number that is a limit or an offer, such as "up to 8 people" or "open until 22:00", says nothing about this request.
    private static var limits: Regex<Substring> { /(?:\b(?:up\s+to|max(?:imum)?(?:\s+of)?|min(?:imum)?(?:\s+of)?|at\s+(?:least|most)|over|more\s+than|less\s+than|fewer\s+than|(?:open(?:s|ing)?(?:\s+(?:at|from|until|till|hours:?))?|clos(?:es|ing)(?:\s+at)?)(?:\s*\d{1,2}(?::\d{2})?(?:\s*[ap]\.?m\.?)?\s*(?:to|until|till|-|–))?)\s*)$/ }

    private static func isLimit(_ text: String, before index: String.Index) -> Bool {
        text[..<index].suffix(40).contains(limits)
    }

    private static func times(in text: String) -> [Int] {
        let pattern = /(\d{1,2})(?::([0-5]\d)(?::[0-5]\d)?)?(?:\s*([ap])\.?m\b)?(?![\d:])/
        return text.matches(of: pattern).compactMap { match -> Int? in
            guard match.2 != nil || match.3 != nil, var hour = Int(match.1), let minute = Int(match.2 ?? "0"),
                  !isLimit(text, before: match.range.lowerBound),
                  // Not the end of "1:15:00" or "12.10:30".
                  text[..<match.range.lowerBound].last.map({ !$0.isNumber && !":.,".contains($0) }) ?? true else { return nil }
            if let half = match.3 {
                guard (1...12).contains(hour) else { return nil }
                hour = hour % 12 + (half == "p" ? 12 : 0)
            }
            return hour < 24 ? hour * 60 + minute : nil
        }
        .uniqued()
    }

    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    private static func days(in text: String, now: Date, calendar: Calendar) -> [Day] {
        var found: [Day] = []
        func add(_ year: Int?, _ month: Int?, _ day: Int?) {
            guard let month, let day, (1...12).contains(month), (1...31).contains(day) else { return }
            found.append(Day(year: year, month: month, day: day))
        }
        func month(_ name: Substring) -> Int? { months.firstIndex(of: String(name.prefix(3))).map { $0 + 1 } }
        let dayFirst = /\b(\d{1,2})(?:st|nd|rd|th)?\s+(?:of\s+)?(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\b\.?,?(?:\s+(\d{4})\b)?/
        let monthFirst = /\b(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\.?\s+(\d{1,2})(?:st|nd|rd|th)?\b(?!:)(?:,?\s+(\d{4})\b)?/
        for match in text.matches(of: dayFirst) { add(match.3.flatMap { Int($0) }, month(match.2), Int(match.1)) }
        // "12 January 2027" must not be read as "January 20" as well.
        let rest = text.replacing(dayFirst, with: " ")
        for match in rest.matches(of: monthFirst) { add(match.3.flatMap { Int($0) }, month(match.1), Int(match.2)) }
        for match in text.matches(of: /\b(\d{4})-(\d{2})-(\d{2})(?!\d)/) { add(Int(match.1), Int(match.2), Int(match.3)) }
        // 04/01/2027 is 4 January or 1 April; both are kept, so neither can prove a mistake alone.
        for match in text.matches(of: /\b(\d{1,2})[\/.](\d{1,2})[\/.](\d{4})\b/) {
            add(Int(match.3), Int(match.2), Int(match.1))
            add(Int(match.3), Int(match.1), Int(match.2))
        }
        for (word, offset) in [("today", 0), ("tonight", 0), ("tomorrow", 1)] where text.contains(try! Regex("\\b\(word)\\b")) {
            guard let date = calendar.date(byAdding: .day, value: offset, to: now) else { continue }
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            add(parts.year, parts.month, parts.day)
        }
        return found.uniqued()
    }

    private static let numbers = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8,
                                  "nine": 9, "ten": 10, "eleven": 11, "twelve": 12]

    private static func counts(in text: String) -> [String: Set<Int>] {
        var found: [String: Set<Int>] = [:]
        func add(_ noun: Substring, _ number: Substring, at index: String.Index) {
            guard let value = Int(number) ?? numbers[String(number)], !isLimit(text, before: index) else { return }
            let kind = noun.hasPrefix("night") ? "nights" : noun.hasPrefix("ticket") ? "tickets"
                : noun.hasPrefix("adult") ? "adults" : noun.hasPrefix("child") || noun.hasPrefix("kid") ? "children" : "people"
            found[kind, default: []].insert(value)
        }
        let before = /\b(\d{1,3}|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)\s+(people|persons?|guests?|adults?|child(?:ren)?|kids?|diners?|nights?|tickets?)\b/
        let after = /\b(people|persons?|guests?|adults?|children|kids|diners?|party\s+size|party\s+of|table\s+for|nights?|tickets?)(?:\s*:\s*|\s+)(\d{1,3}|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)\b(?=\s*(?:$|[\n,;)|·]|\.(?!\d)))/
        for match in text.matches(of: before) { add(match.2, match.1, at: match.range.lowerBound) }
        for match in text.matches(of: after) { add(match.1, match.2, at: match.range.lowerBound) }
        return found
    }
}

private extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen: Set<Element> = []
        return filter { seen.insert($0).inserted }
    }
}
