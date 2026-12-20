import Foundation

/// Zero-AI direct site & search URL router inspired by OsmoDive `Sites.swift` (MIT).
/// Jumps directly to known sites or searches without clicking address bars or calling a model.
public enum DirectSiteRouter {
    private static let table: [String: (home: String, search: String)] = [
        "google": ("https://www.google.com/", "https://www.google.com/search?q="),
        "youtube": ("https://www.youtube.com/", "https://www.youtube.com/results?search_query="),
        "instagram": ("https://www.instagram.com/", "https://www.instagram.com/explore/search/keyword/?q="),
        "wikipedia": ("https://en.wikipedia.org/", "https://en.wikipedia.org/w/index.php?search="),
        "reddit": ("https://www.reddit.com/", "https://www.reddit.com/search/?q="),
        "github": ("https://github.com/", "https://github.com/search?q="),
        "amazon": ("https://www.amazon.com/", "https://www.amazon.com/s?k="),
        "linkedin": ("https://www.linkedin.com/", "https://www.linkedin.com/search/results/all/?keywords="),
        "x": ("https://x.com/", "https://x.com/search?q="),
        "tiktok": ("https://www.tiktok.com/", "https://www.tiktok.com/search?q="),
        "facebook": ("https://www.facebook.com/", "https://www.facebook.com/search/top?q="),
        "gmail": ("https://mail.google.com/", "https://mail.google.com/mail/u/0/#search/"),
        "spotify": ("spotify:home", "spotify:search:"),
        "maps": ("https://www.google.com/maps", "https://www.google.com/maps/search/"),
        "tradingview": ("https://www.tradingview.com/", "https://www.tradingview.com/chart/?symbol="),
    ]

    private static let aliases: [String: String] = [
        "twitter": "x",
        "google maps": "maps",
        "you tube": "youtube",
        "insta": "instagram",
        "git hub": "github",
        "linked in": "linkedin",
        "web": "google",
        "the web": "google",
        "internet": "google",
        "the internet": "google",
        "online": "google",
        "trading view": "tradingview",
    ]

    private static let allowedBareTLDs: Set<String> = [
        "com", "org", "net", "io", "dev", "ai", "co", "edu", "gov", "uk", "de", "fr", "ro",
        "eu", "us", "ca", "au", "nl", "es", "it", "ch", "se", "jp", "br", "tv", "me", "xyz", "info",
    ]

    /// Resolves a known site alias or plain ASCII domain name (never paths, credentials, or code files).
    public static func resolveSiteName(_ raw: String) -> String? {
        let cleaned = raw
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " dot ", with: ".")
        guard !cleaned.isEmpty,
              !cleaned.contains("/"),
              !cleaned.contains("\\"),
              !cleaned.contains("@"),
              !cleaned.contains(":") else {
            return nil
        }

        let mapped = aliases[cleaned] ?? cleaned
        if table[mapped] != nil {
            return mapped
        }
        let bare = mapped.hasPrefix("www.") ? String(mapped.dropFirst(4)) : mapped
        if bare.hasSuffix(".com") {
            let root = String(bare.dropLast(4))
            if table[root] != nil {
                return root
            }
        }
        let labels = bare.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2,
              let tld = labels.last,
              allowedBareTLDs.contains(String(tld)),
              labels.allSatisfy({ label in
                  !label.isEmpty && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
              }) else {
            return nil
        }
        return bare
    }

    public static func buildURL(site: String, query: String) -> URL? {
        guard let resolved = resolveSiteName(site) else { return nil }
        let trimmedQuery = sanitizedQuery(query)
        guard let entry = table[resolved] else {
            guard trimmedQuery.isEmpty else { return nil }
            return URL(string: "https://\(resolved)/")
        }
        if trimmedQuery.isEmpty {
            return URL(string: entry.home)
        }
        guard let encoded = trimmedQuery.addingPercentEncoding(withAllowedCharacters: unreservedASCII) else {
            return nil
        }
        return URL(string: entry.search + encoded)
    }

    /// RFC 3986 unreserved set (ASCII only; `CharacterSet.alphanumerics` would let Unicode letters through raw).
    private static let unreservedASCII = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    /// Collapses control characters / newlines to spaces and trims, so they never reach a URI as %0A etc.
    private static func sanitizedQuery(_ query: String) -> String {
        let scalars = query.unicodeScalars.map { scalar -> Character in
            CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar)
                ? " "
                : Character(scalar)
        }
        return String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Matches direct zero-AI voice/text phrases such as:
    /// - "search YouTube for lo-fi beats"
    /// - "look up Swift 6 actors on GitHub"
    /// - "find ETHUSDT on TradingView"
    /// - "google macOS accessibility"
    /// - "open GitHub" / "go to reddit" / "visit wikipedia"
    public static func match(_ rawPhrase: String) -> DesktopAction? {
        let phrase = rawPhrase
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
        guard !phrase.isEmpty, phrase.count <= 240 else { return nil }

        if let m = firstCapture(pattern: #"^(?:search|check)\s+([a-z0-9.\- ]+?)\s+(?:for|about)\s+(.+)$"#, in: phrase),
           let url = buildURL(site: m[0], query: m[1]) {
            return .openURL(url: url.absoluteString)
        }

        if let m = firstCapture(pattern: #"^(?:look\s+up|find|search)\s+(.+?)\s+(?:on|in)\s+([a-z0-9.\- ]+)$"#, in: phrase),
           let url = buildURL(site: m[1], query: m[0]) {
            return .openURL(url: url.absoluteString)
        }

        if let m = firstCapture(pattern: #"^google\s+(.+)$"#, in: phrase),
           let url = buildURL(site: "google", query: m[0]) {
            return .openURL(url: url.absoluteString)
        }

        if let m = firstCapture(pattern: #"^(?:open|go\s+to|visit)\s+([a-z0-9.\- ]+)$"#, in: phrase) {
            let candidate = m[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let lowered = candidate.lowercased()
            // Require known site/alias or explicit dot domain so native macOS apps stay with matchApp.
            let isKnown = table[aliases[lowered] ?? lowered] != nil
                || (lowered.hasSuffix(".com") && table[String(lowered.dropLast(4))] != nil)
                || candidate.contains(".")
                || candidate.lowercased().contains(" dot ")
            guard isKnown, let url = buildURL(site: candidate, query: "") else { return nil }
            return .openURL(url: url.absoluteString)
        }

        return nil
    }

    private static func firstCapture(pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges >= 2 else {
            return nil
        }
        var groups: [String] = []
        for idx in 1..<match.numberOfRanges {
            guard let swiftRange = Range(match.range(at: idx), in: text) else {
                groups.append("")
                continue
            }
            groups.append(String(text[swiftRange]).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return groups
    }
}
