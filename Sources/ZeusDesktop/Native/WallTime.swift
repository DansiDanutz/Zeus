import Foundation

/// A day or a time as a clock on the wall shows it, in a time zone that is said and not guessed.
struct WallTime: Sendable, Equatable {
    let date: Date
    let isDay: Bool
    let zone: TimeZone

    /// "2027-01-12", "2027-01-12T15:00" or "2027-01-12T15:00+02:00".
    static func parse(_ text: String, zone: TimeZone) throws -> WallTime {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard let match = text.wholeMatch(of: #/(\d{4})-(\d{2})-(\d{2})(?:[T ](\d{2}):(\d{2})(?::(\d{2}))?(Z|[+-]\d{2}:\d{2})?)?/#) else {
            throw NativeFailure.refused("\"\(text)\" is not a date. Use 2027-01-12 or 2027-01-12T15:00.")
        }
        let isDay = match.4 == nil
        var wanted = DateComponents(year: Int(match.1), month: Int(match.2), day: Int(match.3), hour: match.4.flatMap { Int($0) } ?? 0, minute: match.5.flatMap { Int($0) } ?? 0,
                                    second: (match.6 ?? nil).flatMap { Int($0) } ?? 0)
        let offset = (match.7 ?? nil).map(seconds(of:))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = offset.flatMap { TimeZone(secondsFromGMT: $0) } ?? zone
        let parts: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second]
        guard let date = calendar.date(from: wanted) else { throw NativeFailure.refused("\"\(text)\" is not a real date.") }
        let found = calendar.dateComponents(parts, from: date)
        wanted.calendar = nil
        guard found == wanted else {
            // Some zones skip midnight, and the day is there all the same.
            if isDay, (found.year, found.month, found.day) == (wanted.year, wanted.month, wanted.day) { return WallTime(date: date, isDay: true, zone: zone) }
            throw NativeFailure.refused("\"\(text)\" does not exist in \(zone.identifier): there is no such day, or the clocks are changed at that moment.")
        }
        if !isDay, offset == nil, let next = zone.nextDaylightSavingTimeTransition(after: date.addingTimeInterval(-90_000)), abs(next.timeIntervalSince(date)) <= 90_000 {
            let change = zone.secondsFromGMT(for: next) - zone.secondsFromGMT(for: next.addingTimeInterval(-1))
            let twin = [date.addingTimeInterval(Double(-change)), date.addingTimeInterval(Double(change))].first { change < 0 && $0 != date && calendar.dateComponents(parts, from: $0) == wanted }
            if twin != nil {
                throw NativeFailure.ambiguous("\(text) comes twice in \(zone.identifier), as the clocks go back then. Say which one:",
                                              [next.addingTimeInterval(-1), next].map { "\(text)\(offsetText(zone.secondsFromGMT(for: $0)))" })
            }
        }
        return WallTime(date: date, isDay: isDay, zone: zone)
    }

    static func zone(_ name: String?) throws -> TimeZone {
        guard let name else { return .current }
        guard let zone = TimeZone(identifier: name) else { throw NativeFailure.refused("There is no time zone \"\(name)\". Use a name like Europe/Bucharest.") }
        return zone
    }

    private static func seconds(of offset: Substring) -> Int {
        guard offset != "Z" else { return 0 }
        let parts = offset.dropFirst().split(separator: ":").compactMap { Int($0) }
        return (offset.hasPrefix("-") ? -1 : 1) * (parts[0] * 3_600 + parts[1] * 60)
    }

    private static func offsetText(_ seconds: Int) -> String {
        String(format: "%@%02d:%02d", seconds < 0 ? "-" : "+", abs(seconds) / 3_600, abs(seconds) / 60 % 60)
    }

    // MARK: - Writing

    /// "12 January 2027 at 15:00", which the checks of saved entries read as well.
    static func text(_ date: Date, isDay: Bool, zone: TimeZone) -> String { format(date, isDay ? "d MMMM yyyy" : "d MMMM yyyy 'at' HH:mm", zone) }
    static func clock(_ date: Date, zone: TimeZone) -> String { format(date, "HH:mm", zone) }
    static func stamp(_ date: Date, isDay: Bool, zone: TimeZone) -> String { format(date, isDay ? "yyyy-MM-dd" : "yyyy-MM-dd'T'HH:mm", zone) }

    private static func format(_ date: Date, _ pattern: String, _ zone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = zone
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}
