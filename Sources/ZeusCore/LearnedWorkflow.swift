import CryptoKit
import Foundation

/// The steps that did a task before, named so that they can be found again on another day.
/// Nothing that was typed is kept: only where in the request the text stands.
public struct LearnedWorkflow: Codable, Sendable, Equatable {
    public enum Slot: Codable, Sendable, Equatable {
        /// The n-th text in quotes; another request may have other words there.
        case quote(Int)
        /// A part of the request itself, which must then be the same.
        case range(Int, Int)
    }

    public enum Step: Codable, Sendable, Equatable {
        case open(String)
        case keys([String])
        case menu(String)
        case click(role: String, name: String)
        case type(Slot, submit: Bool)
    }

    /// One step as it was done, before the text is taken out.
    public enum Done: Sendable, Equatable {
        case open(String), keys([String]), menu(String), click(role: String, name: String), type(String, submit: Bool)
        /// Cannot be done again without the AI: a place on the screen, a send, a delete.
        case onlyByPlanning
    }

    public let key: String
    public let steps: [Step]
    public let appBundleIDs: [String]
    public var successCount: Int

    public init(key: String, steps: [Step], appBundleIDs: [String], successCount: Int = 1) {
        self.key = key
        self.steps = steps
        self.appBundleIDs = appBundleIDs
        self.successCount = successCount
    }

    /// Once can be luck, twice is a way of doing it.
    public static let successesNeeded = 2
    public static let maxSteps = 12
    public var isProven: Bool { successCount >= Self.successesNeeded }

    /// Nil when a step needs the AI, or the request means something else on another day.
    public static func learn(from done: [Done], goal: String, appBundleIDs: [String]) -> LearnedWorkflow? {
        guard (2...maxSteps).contains(done.count), !changesByDay(goal) else { return nil }
        let request = Request(goal)
        var steps: [Step] = []
        for step in done {
            switch step {
            case .onlyByPlanning: return nil
            case let .open(name): steps.append(.open(name))
            case let .keys(keys): steps.append(.keys(keys))
            case let .menu(path): steps.append(.menu(path))
            case let .click(role, name):
                guard isLasting(name) else { return nil }
                steps.append(.click(role: role, name: name))
            case let .type(text, submit):
                guard let slot = request.slot(of: text) else { return nil }
                steps.append(.type(slot, submit: submit))
            }
        }
        return LearnedWorkflow(key: request.key(changing: quotes(in: steps)), steps: steps, appBundleIDs: appBundleIDs)
    }

    public func fits(_ goal: String) -> Bool {
        !Self.changesByDay(goal) && Request(goal).key(changing: Self.quotes(in: steps)) == key
    }

    /// The text a step types for this request.
    public func text(for slot: Slot, goal: String) -> String? {
        let request = Request(goal)
        switch slot {
        case let .quote(index): return request.quotes.indices.contains(index) ? request.quotes[index] : nil
        case let .range(start, end):
            let characters = Array(request.text)
            return 0 <= start && start < end && end <= characters.count ? String(characters[start..<end]) : nil
        }
    }

    private static func quotes(in steps: [Step]) -> Set<Int> {
        Set(steps.compactMap { if case let .type(.quote(index), _) = $0 { index } else { nil } })
    }

    /// "Tomorrow" or "the newest" leads to other steps another time.
    static func changesByDay(_ goal: String) -> Bool {
        goal.contains(#/(?i)\b(?:today|tonight|tomorrow|yesterday|now|current|currently|latest|newest|oldest|last|next|previous|first|recent|unread|new\s+(?:mails?|messages?)|this\s+(?:week|month|morning|afternoon|evening)|mondays?|tuesdays?|wednesdays?|thursdays?|fridays?|saturdays?|sundays?|same|again|it|that|those|these)\b/#)
    }

    /// Numbers and dates on a control are content, not its name.
    static func isLasting(_ name: String) -> Bool {
        let letters = name.count(where: \.isLetter)
        return (2...60).contains(name.count) && letters >= 2 && !name.contains(where: { $0.isNumber || $0.isNewline || $0 == "@" })
    }

    private struct Request {
        /// Spaces are evened out, so a second blank or a line break changes nothing.
        let text: String
        let quotes: [String]
        private let skeleton: [String]

        init(_ goal: String) {
            text = goal.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            var quotes: [String] = [], skeleton: [String] = [], rest = text[...]
            while let match = rest.firstMatch(of: /["“”]([^"“”]+)["“”]/) {
                skeleton.append(String(rest[..<match.range.lowerBound]).lowercased())
                quotes.append(String(match.1))
                rest = rest[match.range.upperBound...]
            }
            self.quotes = quotes
            var end = String(rest).lowercased()
            while let last = end.last, ".! ".contains(last) { end.removeLast() }
            self.skeleton = skeleton + [end]
        }

        func slot(of typed: String) -> Slot? {
            let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !typed.isEmpty else { return nil }
            let same = quotes.indices.filter { quotes[$0] == typed }
            if same.count == 1 { return .quote(same[0]) }
            // Unquoted text must stand there once, as whole words.
            guard same.isEmpty, typed.count >= 3, let range = text.range(of: typed),
                  text.range(of: typed, range: range.upperBound..<text.endIndex) == nil,
                  range.lowerBound == text.startIndex || !text[text.index(before: range.lowerBound)].isWordCharacter,
                  range.upperBound == text.endIndex || !text[range.upperBound].isWordCharacter else { return nil }
            return .range(text.distance(from: text.startIndex, to: range.lowerBound), text.distance(from: text.startIndex, to: range.upperBound))
        }

        /// Only a fingerprint is kept. Quoted words that no step types stay part of it.
        func key(changing free: Set<Int>) -> String {
            let parts = skeleton + quotes.enumerated().map { free.contains($0.offset) ? "" : $0.element }
            return SHA256.hash(data: Data(parts.joined(separator: "\u{1F}").utf8)).map { String(format: "%02x", $0) }.joined()
        }
    }
}

private extension Character {
    var isWordCharacter: Bool { isLetter || isNumber || self == "_" }
}
