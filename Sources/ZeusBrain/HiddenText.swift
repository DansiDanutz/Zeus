import Foundation

/// Zeus replaces what could be a key by "[REDACTED]" before the AI sees it. The AI must not type that back,
/// unless the person wants exactly those letters as a marker.
enum HiddenText {
    static let marker = "[REDACTED"

    static func isAskedFor(_ text: String, in requests: [String]) -> Bool {
        // In an address it always stands for a part that was hidden.
        if text.contains(/(?:\w:\/\/|www\.|\w\.\w)\S*\[REDACTED/) { return false }
        return requests.contains { request in
            request.split(whereSeparator: { ".!?\n".contains($0) }).contains { sentence in
                sentence.contains(/\b(?:use|write|type|insert|enter|put|paste|replace|mark|add|fill)\b.*\[REDACTED/.ignoresCase())
                    && !sentence.contains(/^\W*(?:why|what|how|when|where|who|did|does|is|was)\b/.ignoresCase())
            }
        }
    }
}
