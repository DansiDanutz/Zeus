import Foundation

/// A price as a page or a button shows it, in whatever way the country writes it.
public struct SpendAmount: Sendable, Equatable {
    public let value: Double
    /// "USD", "EUR", …
    public let currency: String

    public init(_ value: Double, _ currency: String) {
        self.value = value
        self.currency = currency
    }

    public var described: String { String(format: "%.2f %@", value, currency) }

    /// Rough worth in US dollars. Only used when a price and a budget are in different currencies.
    private static let dollars: [String: Double] = [
        "USD": 1, "EUR": 1.15, "GBP": 1.33, "RON": 0.23, "CHF": 1.2, "PLN": 0.27, "HUF": 0.003, "CZK": 0.047, "SEK": 0.105,
        "NOK": 0.1, "DKK": 0.155, "BGN": 0.59, "CAD": 0.73, "AUD": 0.66, "JPY": 0.0068, "INR": 0.012, "TRY": 0.025,
    ]
    private static let signs: [String: String] = [
        "$": "USD", "us$": "USD", "€": "EUR", "£": "GBP", "¥": "JPY", "₹": "INR", "₺": "TRY", "lei": "RON", "leu": "RON", "zł": "PLN", "kč": "CZK",
        "euro": "EUR", "euros": "EUR", "dollars": "USD", "fr.": "CHF",
    ]
    private static let mark: String = {
        // "Try 3 times" is no price.
        let words = (dollars.keys.map { $0.lowercased() }.filter { $0 != "try" } + signs.keys).sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern(for:))
        return "(?:\(words.joined(separator: "|")))"
    }()
    /// "4 800" is one number, "2 48" is two.
    private static let number = "(?:[0-9]{1,3}(?:[\\s'’][0-9]{3})+(?![0-9])(?:[.,][0-9]{1,2})?|[0-9](?:[0-9.,]*[0-9])?)"

    /// The same amount in another currency. Nil when one of them is unknown.
    public func converted(to other: String) -> Double? {
        if currency == other { return value }
        guard let from = Self.dollars[currency], let to = Self.dollars[other] else { return nil }
        return value * from / to
    }

    /// Every price in the text, in its order.
    public static func all(in text: String) -> [SpendAmount] {
        let lowered = text.lowercased()
        // "€ 4.800", "4.800 €", "RON 1.250,50", "1250 lei"
        let pattern = "(?<![\\p{L}\\p{N}])(\(mark))\\s?(\(number))|(\(number))\\s?(\(mark))(?![\\p{L}])"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: lowered, range: NSRange(lowered.startIndex..., in: lowered)).compactMap { match in
            func part(_ index: Int) -> String? { Range(match.range(at: index), in: lowered).map { String(lowered[$0]) } }
            guard let sign = part(1) ?? part(4), let digits = part(2) ?? part(3), let value = value(of: digits) else { return nil }
            return SpendAmount(value, signs[sign] ?? sign.uppercased())
        }
    }

    /// "4.800" and "4,800" are thousands; "48.00", "48,5" and "1.234,56" have cents.
    static func value(of digits: String) -> Double? {
        let text = digits.filter { !$0.isWhitespace && $0 != "'" && $0 != "’" }
        guard let last = text.lastIndex(where: { $0 == "." || $0 == "," }) else { return Double(text) }
        let tail = text[text.index(after: last)...]
        let isRepeated = text.filter { $0 == text[last] }.count > 1
        let hasCents = !isRepeated && (tail.count != 3 || text[..<last].contains { $0 == "." || $0 == "," } || text[..<last] == "0")
        let whole = text[..<last].filter(\.isNumber)
        return Double(hasCents ? "\(whole).\(tail)" : "\(whole)\(tail)")
    }

    /// What pressing the button costs: the price on the button itself, else the total on the page, else the only price there.
    public static func price(button: String, page texts: [String]) -> SpendAmount? {
        if let named = largest(all(in: button)) { return named }
        var totals: [SpendAmount] = []
        for (index, text) in texts.enumerated() where isTotal(text) {
            let own = all(in: text)
            if !own.isEmpty { totals += own } else if texts.indices.contains(index + 1), texts[index + 1].count <= 40 { totals += all(in: texts[index + 1]) }
        }
        if let total = largest(totals) { return total }
        let every = texts.flatMap(all)
        return every.dropFirst().allSatisfy { $0 == every.first } ? every.first : nil
    }

    private static func isTotal(_ text: String) -> Bool {
        let words = text.lowercased()
        return text.count <= 160
            && words.contains(/\b(?:total|amount due|to pay|you pay|order value|gesamt\w*|zu zahlen|à payer|a pagar|importe|totale|razem|de plat[ăa]|de achitat|sum[ăa])\b/)
            && !words.contains(/\b(?:sub[ \-]total|saved|savings?|discount|reducere|economise\w*)\b/)
    }

    private static func largest(_ amounts: [SpendAmount]) -> SpendAmount? {
        amounts.max { ($0.converted(to: "USD") ?? $0.value) < ($1.converted(to: "USD") ?? $1.value) }
    }
}

/// The most that may be spent without a word from the person. Only there when the person set one.
public struct SpendLimit: Sendable, Equatable {
    /// Can be 0: everything is used up.
    public let amount: Double
    public let currency: String

    public init(_ amount: Double, _ currency: String) {
        self.amount = max(0, amount)
        self.currency = currency
    }

    public func allows(_ price: SpendAmount) -> Bool {
        // Without a known rate the numbers themselves are compared.
        (price.converted(to: currency) ?? price.value) <= amount + 0.005
    }
}
