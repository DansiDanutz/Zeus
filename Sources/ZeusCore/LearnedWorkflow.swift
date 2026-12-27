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

    /// What was in front when the step was done. Elsewhere the same keys can do something else, such as delete.
    public struct Place: Codable, Sendable, Equatable {
        public let app: String
        public let focusedRole: String
        /// Panels and questions often have no title.
        public let hasTitle: Bool
        /// False when the step came right after another one, while the window was still changing. Then only the app is certain.
        public let isSettled: Bool?
        /// Where the request names this document, so that the step belongs to no other one. The name itself is not kept.
        public private(set) var naming: Naming?
        /// Only until the steps are learned; never kept.
        private var document = ""

        private enum CodingKeys: String, CodingKey { case app, focusedRole, hasTitle, isSettled, naming }

        public struct Naming: Codable, Sendable, Equatable { let start: Int, end: Int }

        public init(_ context: WindowContextSnapshot, isSettled: Bool = true) {
            self.isSettled = isSettled
            document = Self.document(in: context)
            app = context.frontmostBundleID.lowercased()
            focusedRole = context.focusedRole
            hasTitle = !context.windowTitle.isEmpty
        }

        /// "Budget" for "Budget.xlsx — Edited". Empty when the window only shows the name of its app.
        private static func document(in context: WindowContextSnapshot) -> String {
            let name = (context.windowTitle.split(separator: #/\s+[—–-]\s+/#).first.map(String.init) ?? "").replacing(#/\.\p{L}\w{1,5}$/#, with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return name.count < 2 || name.caseInsensitiveCompare(context.frontmostAppName) == .orderedSame ? "" : name
        }

        /// Whether this is the document the request named when the steps were learned, by its whole name.
        public func isNamed(at naming: Naming, in goal: String, typing texts: [String]) -> Bool {
            let request = Array(Self.request(goal, without: texts))
            guard naming.start >= 0, naming.start < naming.end, naming.end <= request.count else { return false }
            return Self.isSame(String(request[naming.start..<naming.end]), document)
        }

        private static func isSame(_ one: String, _ other: String) -> Bool {
            one.compare(other, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }

        /// The texts to type may differ next time, so they must not move what stands behind them.
        private static func request(_ goal: String, without texts: [String]) -> String {
            // " milk " in quotes is typed as "milk", so both have to leave the same behind.
            let even = goal.replacing(#/(["“])\s*([^"“”\n]*?)\s*(["”])/#) { "\($0.1)\($0.2)\($0.3)" }
            return texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.reduce(even) { $0.replacingOccurrences(of: $1, with: "") }.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }

        private func naming(in goal: String, typing texts: [String]) -> Naming? {
            let request = Self.request(goal, without: texts)
            guard !document.isEmpty, let range = request.range(of: document, options: [.caseInsensitive, .diacriticInsensitive]),
                  range.lowerBound == request.startIndex || !request[request.index(before: range.lowerBound)].isWordCharacter,
                  range.upperBound == request.endIndex || !request[range.upperBound].isWordCharacter else { return nil }
            // "Budget" is not the "Annual Budget document".
            if let named = request.firstMatch(of: LearnedWorkflow.documentPhrase), named.range.overlaps(range),
               !String(named.1[..<max(named.1.startIndex, min(range.lowerBound, named.1.endIndex))]).contains(#/(?i)(?:^|\b(?:the|my|our|a)\s+)["“”]?$/#) { return nil }
            return Naming(start: request.distance(from: request.startIndex, to: range.lowerBound), end: request.distance(from: request.startIndex, to: range.upperBound))
        }

        func learned(from goal: String, typing texts: [String]) -> Place {
            var place = self
            place.naming = naming(in: goal, typing: texts)
            place.document = ""
            return place
        }
    }

    /// One step as it was done, before the text is taken out.
    public enum Done: Sendable, Equatable {
        case open(String), keys([String]), menu(String), click(role: String, name: String), type(String, submit: Bool)
        /// Cannot be done again without the AI: a place on the screen, a send, a delete.
        case onlyByPlanning
    }

    public let key: String
    public let steps: [Step]
    /// One for each step.
    public let places: [Place]
    public var successCount: Int

    public init(key: String, steps: [Step], places: [Place], successCount: Int = 1) {
        self.key = key
        self.steps = steps
        self.places = places
        self.successCount = successCount
    }

    /// The request must have been done this often, not always in the same way.
    public static let successesNeeded = 2
    public static let maxSteps = 12

    /// The page of a text editor has no name. It is found when it is the only one.
    static let pageRoles: Set<String> = ["AXTextArea"]

    /// Opening an app twice is once, and opening it through Spotlight is opening it.
    public static func tidied(_ done: [(step: Done, place: Place)], appNames: [(id: String, name: String)]) -> [(step: Done, place: Place)] {
        var tidy: [(step: Done, place: Place)] = []
        var index = 0
        while index < done.count {
            let current = done[index]
            index += 1
            if case let .keys(keys) = current.step, Set(keys.map(ShortcutNormalizer.normalizeKeyName)) == ["cmd", "space"], index < done.count,
               case let .type(query, submit) = done[index].step {
                var after = index + 1
                if !submit, after < done.count, case let .keys(next) = done[after].step, next.map(ShortcutNormalizer.normalizeKeyName) == ["return"] { after += 1 }
                if submit || after > index + 1, after < done.count, done[after].place.app != current.place.app,
                   let name = appNames.last(where: { $0.id.lowercased() == done[after].place.app })?.name,
                   // "Budget" opened a document in this app, and only the search says which one.
                   isShort(query, for: name) {
                    tidy.append((.open(name), current.place))
                    index = after
                    continue
                }
            }
            switch current.step {
            case .open where tidy.last?.step == current.step: continue
            case let .click(role, _) where pageRoles.contains(role) && tidy.last?.step == current.step: continue
            default: break
            }
            tidy.append(current)
        }
        return tidy
    }

    private static func isShort(_ query: String, for app: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), app = app.lowercased()
        return !query.isEmpty && (app.hasPrefix(query) || app.split(separator: " ").contains { $0.hasPrefix(query) })
    }

    /// Without its own new page or field, text goes into whatever is open next time, such as a document of the person.
    static func preparesItsPlace(_ done: [(step: Done, place: Place)]) -> Bool {
        done.indices.allSatisfy { index in
            guard case .type = done[index].step else { return true }
            return done[..<index].contains { $0.place.app == done[index].place.app && opensAPlace($0.step, in: $0.place.app) }
        }
    }

    private static let browsers = ["com.apple.safari", "com.google.chrome", "org.mozilla.firefox", "com.microsoft.edgemac", "com.brave.browser", "company.thebrowser.browser", "com.vivaldi.vivaldi", "com.operasoftware.opera"]

    /// Makes something new, or opens a field to search in. Selecting all or going to a field that is there does neither.
    private static func opensAPlace(_ step: Done, in app: String) -> Bool {
        switch step {
        case let .keys(keys):
            let names = Set(keys.map(ShortcutNormalizer.normalizeKeyName))
            // In other apps Command+T shows fonts and Command+L selects a line.
            if browsers.contains(app), names == ["cmd", "t"] || names == ["cmd", "l"] { return true }
            return [["cmd", "n"], ["cmd", "shift", "n"], ["cmd", "opt", "n"], ["cmd", "ctrl", "n"], ["cmd", "f"], ["cmd", "space"], ["cmd", "shift", "p"], ["ctrl", "shift", "`"]].contains(names)
        case let .menu(path): return makesNew(path.split(separator: ">").last.map(String.init) ?? "")
        case let .click(role, name): return !["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"].contains(role) && makesNew(name)
        case .open, .type, .onlyByPlanning: return false
        }
    }

    private static func makesNew(_ name: String) -> Bool {
        name.trimmingCharacters(in: .whitespacesAndNewlines).contains(#/(?i)^(?:new|create|compose|add|find|search)\b/#)
    }

    /// Nil when a step needs the AI, or the request means something else on another day.
    public static func learn(from done: [(step: Done, place: Place)], goal: String) -> LearnedWorkflow? {
        guard (2...maxSteps).contains(done.count), !changesByDay(goal), preparesItsPlace(done) else { return nil }
        let request = Request(goal)
        let typed = typedTexts(in: done.map(\.step))
        let places = done.map { $0.place.learned(from: goal, typing: typed) }
        // Bold or Save in "the Budget document" must not happen in another one.
        guard !namesADocument(goal) || places.contains(where: { $0.naming != nil }) || done.contains(where: { opensAPlace($0.step, in: $0.place.app) }) else { return nil }
        var steps: [Step] = []
        for (step, _) in done {
            switch step {
            case .onlyByPlanning: return nil
            case let .open(name): steps.append(.open(name))
            case let .keys(keys):
                guard !types(keys) else { return nil }
                steps.append(.keys(keys))
            case let .menu(path):
                guard !repeats(typed, in: path) else { return nil }
                steps.append(.menu(path))
            case let .click(role, name):
                guard isLasting(name) || (name.isEmpty && pageRoles.contains(role)), !repeats(typed, in: name) else { return nil }
                steps.append(.click(role: role, name: name))
            case let .type(text, submit):
                guard let slot = request.slot(of: text) else { return nil }
                steps.append(.type(slot, submit: submit))
            }
        }
        return LearnedWorkflow(key: request.key(changing: quotes(in: steps)), steps: steps, places: places)
    }

    private static func namesADocument(_ goal: String) -> Bool { goal.contains(documentPhrase) }

    /// "Annual Budget" in "the Annual Budget document"
    private static var documentPhrase: Regex<(Substring, Substring)> {
        #/(?i)\b(?:the|my|our)\s+(?!(?:new|whole|entire|open|front|active)\b)(["“”]?[\p{L}\d][^,.;\n]{0,40}?["“”]?)\s+(?:document|file|note|spreadsheet|sheet|workbook|presentation|project|page)\b/#
    }

    static func typedTexts(in done: [Done]) -> [String] {
        done.compactMap { if case let .type(text, _) = $0 { text } else { nil } }
    }

    private static let longestWholeName = 80

    /// A suggestion such as `Create "Project Falcon"` holds what was typed.
    public static func repeats(_ typed: [String], in name: String) -> Bool {
        // A name this long was cut off, so what was typed may stand there only in part.
        if !typed.isEmpty, name.count >= longestWholeName { return true }
        return typed.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { $0.count > 1 }.contains { name.localizedCaseInsensitiveContains($0) || (name.count > 2 && $0.localizedCaseInsensitiveContains(name)) }
    }

    /// Keys without Command, Control or Option that write a character are text.
    static func types(_ keys: [String]) -> Bool {
        let names = keys.map(ShortcutNormalizer.normalizeKeyName)
        return names.allSatisfy { !["cmd", "ctrl", "opt"].contains($0) } && names.contains { $0.count == 1 }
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

    /// Every text the steps type for this request.
    public func typedTexts(for goal: String) -> [String] {
        steps.compactMap { if case let .type(slot, _) = $0 { text(for: slot, goal: goal) } else { nil } }
    }

    /// The quotes that may differ next time: none when another step takes its text from a place in the request, which would move.
    private static func quotes(in steps: [Step]) -> Set<Int> {
        guard !steps.contains(where: { if case .type(.range, _) = $0 { true } else { false } }) else { return [] }
        return Set(steps.compactMap { if case let .type(.quote(index), _) = $0 { index } else { nil } })
    }

    /// "Make that bold" is about what is selected now. In "add milk and title it Groceries" the request itself says what "it" is.
    static func pointsAtTheScreen(_ goal: String) -> Bool {
        goal.contains(#/(?i)\b(?:that|those|these|this|selected|selection)\b/#) || goal.contains(#/(?i)^\W*(?:\w+\W+){0,2}it\b/#)
    }

    /// "Tomorrow" or "the newest" leads to other steps another time.
    static func changesByDay(_ goal: String) -> Bool {
        pointsAtTheScreen(goal) || asksForATime(goal) || goal.contains(#/(?i)\b(?:today|tonight|tomorrow|yesterday|current|currently|latest|newest|oldest|last|next|previous|first|recent|unread|new\s+(?:mails?|messages?)|this\s+(?:week|month|morning|afternoon|evening)|mondays?|tuesdays?|wednesdays?|thursdays?|fridays?|saturdays?|sundays?|same)\b/#)
    }

    /// Waits are not remembered, so a request that needs one is left to the AI.
    static func asksForATime(_ goal: String) -> Bool {
        let unquoted = goal.replacing(#/["“”][^"“”]*["“”]/#, with: " ")
        return unquoted.contains(#/(?i)\b(?:wait|pause\s+for|delay|(?:\d+\s*|(?:a|an|one|two|three|five|ten|few|some)\s+)(?:ms|milliseconds?|s|secs?|seconds?|mins?|minutes?|hours?|moments?))\b/#)
    }

    /// Numbers and dates on a control are content, not its name.
    static func isLasting(_ name: String) -> Bool {
        let letters = name.count(where: \.isLetter)
        return (2...60).contains(name.count) && letters >= 2 && !name.contains(where: { $0.isNumber || $0.isNewline || $0 == "@" })
    }

    private struct Request {
        /// Spaces are evened out, so a second blank or a line break changes nothing.
        let text: String
        /// Exactly as written: a line break or a second blank inside a quote is part of the text.
        let quotes: [String]
        private let skeleton: [String]

        init(_ goal: String) {
            text = goal.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            quotes = goal.matches(of: /["“”]([^"“”]+)["“”]/).map { String($0.1) }
            var skeleton: [String] = [], rest = text[...]
            while let match = rest.firstMatch(of: /["“”]([^"“”]+)["“”]/) {
                skeleton.append(String(rest[..<match.range.lowerBound]).lowercased())
                rest = rest[match.range.upperBound...]
            }
            var end = String(rest).lowercased()
            while let last = end.last, ".! ".contains(last) { end.removeLast() }
            self.skeleton = skeleton + [end]
        }

        func slot(of typed: String) -> Slot? {
            let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !typed.isEmpty else { return nil }
            let same = quotes.indices.filter { quotes[$0].trimmingCharacters(in: .whitespacesAndNewlines) == typed }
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
            let parts = skeleton + quotes.enumerated().map { free.contains($0.offset) ? "" : $0.element.replacing(#/\s+/#, with: " ") }
            return SHA256.hash(data: Data(parts.joined(separator: "\u{1F}").utf8)).map { String(format: "%02x", $0) }.joined()
        }
    }
}

private extension Character {
    var isWordCharacter: Bool { isLetter || isNumber || self == "_" }
}
