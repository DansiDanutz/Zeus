import Foundation

public struct SavedWorkflowMatch: Sendable, Equatable {
    public let workflow: SavedWorkflow
    public let score: Double
    public let isExplicitNameMatch: Bool

    public init(workflow: SavedWorkflow, score: Double, isExplicitNameMatch: Bool) {
        self.workflow = workflow
        self.score = score
        self.isExplicitNameMatch = isExplicitNameMatch
    }
}

public enum SavedWorkflowMatcher {
    private static let explicitStemMap: [String: String] = [
        "screens": "screen",
        "windows": "window",
        "sections": "section",
        "parts": "part",
        "buttons": "button",
        "errors": "error",
        "messages": "message",
        "preferences": "preference",
        "settings": "setting",
        "workflows": "workflow",
        "charts": "chart",
        "tabs": "tab",
        "files": "file",
        "notes": "note",
        "emails": "email",
        "drafts": "draft",
        "reports": "report",
        "invoices": "invoice",
    ]

    private static let stopWords: Set<String> = [
        "a", "an", "the", "this", "that", "these", "those",
        "is", "are", "was", "were", "be", "been", "am",
        "to", "of", "in", "on", "at", "for", "with", "by", "from", "as",
        "it", "its", "me", "my", "your", "our", "you", "we", "i",
        "can", "could", "would", "should", "will", "please",
        "hey", "zeus", "ok", "okay", "just", "briefly", "any", "all",
        "and", "or", "but", "about", "way", "like", "same", "again",
        "run", "use", "start", "trigger", "execute", "invoke",
        "workflow", "saved", "learned", "learn", "taught", "remember",
        "do", "get", "make", "take", "go", "put", "let", "them",
        "here", "what", "where", "how",
    ]

    private static let conceptMap: [String: String] = [
        "part": "section",
        "area": "section",
        "region": "section",
        "control": "section",
        "element": "section",
        "current": "active",
        "preference": "setting",
        "gear": "setting",
        "highlight": "annotate",
        "mark": "annotate",
        "callout": "annotate",
        "circle": "annotate",
        "point": "annotate",
        "arrow": "annotate",
        "show": "annotate",
        "walkthrough": "explain",
        "tour": "explain",
        "overview": "explain",
        "describe": "explain",
        "issue": "error",
        "problem": "error",
        "warning": "error",
        "alert": "error",
        "failure": "error",
        "bug": "error",
        "resolve": "fix",
        "repair": "fix",
        "solve": "fix",
        "check": "inspect",
        "examine": "inspect",
        "look": "inspect",
        "review": "inspect",
        "peak": "top",
        "trough": "bottom",
    ]

    private static let mutatingActVerbs: [String] = [
        "open", "launch", "click", "double-click", "double click",
        "right-click", "right click", "type", "paste", "write", "create",
        "save", "delete", "remove", "close", "quit", "send", "email",
        "draft", "attach", "turn on", "turn off", "enable", "disable",
        "change", "set", "toggle", "install", "download", "edit",
        "modify", "rename", "move", "reconcile", "submit",
    ]

    public static func match(goal: String, in workflows: [SavedWorkflow]) -> SavedWorkflowMatch? {
        guard !workflows.isEmpty else { return nil }
        let trimmedGoal = stripWakePrefix(from: goal)
        guard !trimmedGoal.isEmpty else { return nil }
        if SelfLearningStore.parseMemoryCommand(trimmedGoal) != nil {
            return nil
        }

        let normalizedGoal = normalize(trimmedGoal)
        if isMetaWorkflowCommand(normalizedGoal)
            || isPureRememberDirective(normalizedGoal)
            || isNegatedCommand(normalizedGoal) {
            return nil
        }

        let goalMentionsWorkflow = containsWholePhrase("workflow", in: normalizedGoal)
        let strippedGoal = stripWrapperPhrases(from: normalizedGoal)
        let goalPhraseWords = phraseWords(from: normalizedGoal)
        let goalExactTokens = exactContentTokens(from: goalPhraseWords)
        let goalConcepts = conceptTokens(from: goalExactTokens)
        let goalTrigrams = trigrams(from: goalPhraseWords)
        let hasLearnedCue = normalizedGoal.range(
            of: #"\b(?:the\s+way\s+you\s+(?:learned|know)|as\s+you\s+learned|like\s+you\s+learned|your\s+(?:saved\s+)?workflow|saved\s+workflow|learned\s+workflow)\b"#,
            options: .regularExpression
        ) != nil
        let goalExternalTargets = extractExternalTargets(from: trimmedGoal)

        struct Candidate {
            let match: SavedWorkflowMatch
            let nameCoverage: Double
            let sharedExactCount: Int
        }

        var candidates: [Candidate] = []
        for workflow in workflows {
            let normalizedName = normalize(workflow.name)
            let normalizedPrompt = normalize(workflow.prompt)
            guard !normalizedName.isEmpty || !normalizedPrompt.isEmpty else { continue }
            if hasNegatedWorkflowReference(name: normalizedName, in: normalizedGoal) {
                continue
            }

            let nameWords = phraseWords(from: normalizedName)
            let nameExact = exactContentTokens(from: nameWords)
            let nameConcepts = conceptTokens(from: nameExact)

            // Tier 1: Explicit workflow name match
            if !normalizedName.isEmpty {
                let nameQualifies = nameExact.count >= 2 || goalMentionsWorkflow
                if nameQualifies && strippedGoal == normalizedName {
                    candidates.append(Candidate(
                        match: SavedWorkflowMatch(workflow: workflow, score: 1.00, isExplicitNameMatch: true),
                        nameCoverage: 1.0,
                        sharedExactCount: nameExact.count
                    ))
                    continue
                }
                if nameQualifies && hasExplicitInvoke(of: normalizedName, in: normalizedGoal) {
                    candidates.append(Candidate(
                        match: SavedWorkflowMatch(workflow: workflow, score: 0.99, isExplicitNameMatch: true),
                        nameCoverage: 1.0,
                        sharedExactCount: nameExact.count
                    ))
                    continue
                }
            }

            // Tier 2: Exact prompt match
            if !normalizedPrompt.isEmpty && normalizedGoal == normalizedPrompt {
                candidates.append(Candidate(
                    match: SavedWorkflowMatch(workflow: workflow, score: 0.98, isExplicitNameMatch: false),
                    nameCoverage: 1.0,
                    sharedExactCount: goalExactTokens.count
                ))
                continue
            }

            // Tier 3: Paraphrase / concept + phrase similarity
            if hasUnmatchedMutatingVerb(goal: normalizedGoal, prompt: normalizedPrompt, name: normalizedName) {
                continue
            }
            if hasUnmatchedExternalTarget(targets: goalExternalTargets, prompt: workflow.prompt) {
                continue
            }

            let promptWords = phraseWords(from: normalizedPrompt)
            let promptExact = exactContentTokens(from: promptWords)
            let promptConcepts = conceptTokens(from: promptExact)
            let combinedExact = nameExact.union(promptExact)
            let combinedConcepts = nameConcepts.union(promptConcepts)

            let sharedExactCount = goalExactTokens.intersection(combinedExact).count
            let sharedConceptCount = goalConcepts.intersection(combinedConcepts).count
            guard sharedConceptCount >= 2, sharedExactCount >= 1 else { continue }

            let nameCoverage = nameConcepts.isEmpty
                ? 0.0
                : Double(goalConcepts.intersection(nameConcepts).count) / Double(nameConcepts.count)
            let promptCoverage = promptConcepts.isEmpty
                ? 0.0
                : Double(goalConcepts.intersection(promptConcepts).count) / Double(promptConcepts.count)

            if nameConcepts.count >= 2 && nameCoverage < 0.5 {
                guard promptCoverage >= 0.55 && sharedConceptCount >= 3 else { continue }
            }

            let minConceptCount = min(goalConcepts.count, combinedConcepts.count)
            let overlap = minConceptCount > 0 ? Double(sharedConceptCount) / Double(minConceptCount) : 0.0
            let unionCount = goalConcepts.union(combinedConcepts).count
            let jaccard = unionCount > 0 ? Double(sharedConceptCount) / Double(unionCount) : 0.0

            let combinedTrigrams = trigrams(from: nameWords).union(trigrams(from: promptWords))
            let phraseBonus = !goalTrigrams.isDisjoint(with: combinedTrigrams) ? 0.15 : 0.0
            let learnedCueBonus = hasLearnedCue ? 0.10 : 0.0

            let base = max(
                0.50 * nameCoverage + 0.50 * promptCoverage,
                0.55 * overlap + 0.45 * jaccard
            )
            let score = min(0.95, base + phraseBonus + learnedCueBonus)
            guard score >= 0.65 else { continue }

            candidates.append(Candidate(
                match: SavedWorkflowMatch(workflow: workflow, score: score, isExplicitNameMatch: false),
                nameCoverage: nameCoverage,
                sharedExactCount: sharedExactCount
            ))
        }

        guard !candidates.isEmpty else { return nil }
        candidates.sort { lhs, rhs in
            if lhs.match.score != rhs.match.score { return lhs.match.score > rhs.match.score }
            if lhs.match.isExplicitNameMatch != rhs.match.isExplicitNameMatch {
                return lhs.match.isExplicitNameMatch
            }
            if lhs.nameCoverage != rhs.nameCoverage { return lhs.nameCoverage > rhs.nameCoverage }
            return lhs.sharedExactCount > rhs.sharedExactCount
        }

        if candidates.count >= 2 {
            let top = candidates[0]
            let second = candidates[1]
            if top.match.isExplicitNameMatch && second.match.isExplicitNameMatch {
                if top.match.workflow.id != second.match.workflow.id
                    && top.match.score == second.match.score {
                    return nil
                }
            } else if !top.match.isExplicitNameMatch,
                      !second.match.isExplicitNameMatch,
                      top.match.score - second.match.score < 0.05 {
                return nil
            }
        }
        return candidates[0].match
    }

    public static func effectiveGoal(for workflow: SavedWorkflow, userGoal: String) -> String {
        let strippedGoal = stripWakePrefix(from: userGoal)
        let canonicalGoal = canonicalCasePreserving(strippedGoal)
        let canonicalPrompt = canonicalCasePreserving(workflow.prompt)
        if canonicalGoal == canonicalPrompt {
            return workflow.prompt
        }
        let normalizedGoal = normalize(strippedGoal)
        let normalizedName = normalize(workflow.name)
        let normalizedPrompt = normalize(workflow.prompt)
        if !normalizedName.isEmpty && stripWrapperPhrases(from: normalizedGoal) == normalizedName {
            return workflow.prompt
        }

        let userLiterals = extractOrderedLiterals(from: canonicalGoal, excludingName: workflow.name)
        let promptLiterals = extractOrderedLiterals(from: canonicalPrompt, excludingName: workflow.name)
        let hasLiteralOrOrderDiff = !userLiterals.isEmpty && !isSubsequence(userLiterals, of: promptLiterals)

        let userPairs = extractDirectionalPairs(from: canonicalGoal)
        let promptPairs = extractDirectionalPairs(from: canonicalPrompt)
        let hasRoleDiff = !userPairs.isEmpty && userPairs.contains { pair in
            !promptPairs.contains { $0 == pair }
        }

        let hasConstraints = hasConstraintLanguage(in: normalizedGoal)

        let cueStrippedGoal = stripLearnedCuePhrases(from: normalizedGoal)
        let goalConcepts = conceptTokens(from: exactContentTokens(from: phraseWords(from: cueStrippedGoal)))
        let workflowConcepts = conceptTokens(from: exactContentTokens(from: phraseWords(from: normalizedName)))
            .union(conceptTokens(from: exactContentTokens(from: phraseWords(from: normalizedPrompt))))
        let hasNovelConcepts = !goalConcepts.subtracting(workflowConcepts).isEmpty

        guard hasLiteralOrOrderDiff || hasRoleDiff || hasConstraints || hasNovelConcepts else {
            return workflow.prompt
        }
        return """
        \(workflow.prompt)

        [USER REQUEST DETAILS]
        Follow any extra constraints, prohibitions, or parameters from the user's request (these override conflicting defaults above):
        \(userGoal)
        """
    }

    public static func resolvedMode(
        current: InteractionMode,
        workflow: SavedWorkflow,
        isExplicitTrigger: Bool
    ) -> InteractionMode {
        if isExplicitTrigger { return workflow.mode }
        return (current == .guide || workflow.mode == .guide) ? .guide : .act
    }

    public static func resolvedReviewMode(
        current: ReviewMode,
        workflow: SavedWorkflow,
        effectiveMode: InteractionMode,
        isExplicitTrigger: Bool
    ) -> ReviewMode {
        if isExplicitTrigger { return workflow.reviewMode ?? current }
        guard let wfReview = workflow.reviewMode else { return current }
        let rank: (ReviewMode) -> Int = { mode in
            switch mode {
            case .dryRun: return 4
            case .always: return 3
            case .safe: return 2
            case .never: return 1
            }
        }
        if effectiveMode == .guide && wfReview == .dryRun {
            return .dryRun
        }
        return rank(wfReview) >= rank(current) ? wfReview : current
    }

    // MARK: - Normalization & Token Helpers

    private static func normalize(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{201C}", with: "\"")
            .replacingOccurrences(of: "\u{201D}", with: "\"")
            .lowercased()
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isMetaWorkflowCommand(_ normalizedGoal: String) -> Bool {
        normalizedGoal.range(
            of: #"\b(?:add|save|create|edit|update|rename|delete|remove|forget|list|show)\s+(?:a\s+|my\s+|the\s+|saved\s+|learned\s+|new\s+)*workflows?\b"#,
            options: .regularExpression
        ) != nil
            || normalizedGoal.range(
                of: #"\b(?:delete|remove|edit|update|rename|forget)\b[^.;!\n]{0,40}\bworkflow\b"#,
                options: .regularExpression
            ) != nil
    }

    private static func isPureRememberDirective(_ normalizedGoal: String) -> Bool {
        normalizedGoal.range(
            of: #"^(?:(?:hey|ok|okay)\s+zeus[,:\s]+|please\s+)*(?:for\s+this\s+(?:conversation|thread)[,:\s]+)?remember\b"#,
            options: .regularExpression
        ) != nil
    }

    private static func isNegatedCommand(_ normalizedGoal: String) -> Bool {
        let leadingNegation = #"^(?:(?:hey|ok|okay)\s+zeus[,:\s]+|please\s+|actually[,:\s]+|wait[,:\s]+|no[,:\s]+)*(?:don't|do\s+not|never|stop|cancel|abort|skip|avoid|no\s+need\s+to|hold\s+off\s+on)\b"#
        if normalizedGoal.range(of: leadingNegation, options: .regularExpression) != nil {
            return true
        }
        let modalNegation = #"^(?:(?:hey|ok|okay)\s+zeus[,:\s]+|please\s+)*(?:can|could|would|will)\s+you\s+(?:please\s+)?(?:not|never|skip|avoid|stop)\b"#
        if normalizedGoal.range(of: modalNegation, options: .regularExpression) != nil {
            return true
        }
        let preferenceNegation = #"\b(?:(?:i|we)\s+(?:don't|do\s+not|didn't|wouldn't)\s+(?:want|need|like|wish)|(?:i|we)(?:'d|\s+would)?\s+(?:rather|prefer)\s+(?:you\s+)?(?:not|never|didn't)|(?:i|we)\s+(?:want|need|ask(?:ed|ing)?)\s+you\s+(?:not|never)\s+to)\b"#
        return normalizedGoal.range(of: preferenceNegation, options: .regularExpression) != nil
    }

    private static func hasNegatedWorkflowReference(name normalizedName: String, in normalizedGoal: String) -> Bool {
        guard !normalizedName.isEmpty else { return false }
        let clauseNormalized = normalizedGoal.replacingOccurrences(
            of: #"[.,;:!\n]+|\b(?:but|however|except)\b"#,
            with: "\n",
            options: .regularExpression
        )
        let escapedName = NSRegularExpression.escapedPattern(for: normalizedName)
        let namePattern = #"(?<![A-Za-z0-9])"# + escapedName + #"(?![A-Za-z0-9])"#
        let negationPattern = #"\b(?:not|never|no\s+longer|no\s+need|stop|skip|avoid|cancel|abort|instead\s+of|rather\s+than|don't|do\s+not|didn't|won't|wouldn't|shouldn't|can't|cannot)\b"#
        for clause in clauseNormalized.split(separator: "\n") {
            let trimmed = clause.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let nameRange = trimmed.range(of: namePattern, options: .regularExpression) else { continue }
            let prefix = trimmed[..<nameRange.lowerBound]
            if prefix.range(of: negationPattern, options: .regularExpression) != nil {
                return true
            }
        }
        return false
    }

    private static func extractNumberTokens(from normalizedText: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"\b\d+(?:[.,:/-]\d+)*\b"#) else { return [] }
        let range = NSRange(normalizedText.startIndex..<normalizedText.endIndex, in: normalizedText)
        return regex.matches(in: normalizedText, range: range).compactMap { match in
            guard let r = Range(match.range, in: normalizedText) else { return nil }
            return String(normalizedText[r])
        }
    }

    private static func hasConstraintLanguage(in normalizedGoal: String) -> Bool {
        normalizedGoal.range(
            of: #"\b(?:not|don't|do\s+not|didn't|won't|wouldn't|shouldn't|can't|cannot|never|no|without|except|unless|skip|omit|avoid|instead|only|but|however)\b"#,
            options: .regularExpression
        ) != nil
    }

    private static func stripLearnedCuePhrases(from normalizedGoal: String) -> String {
        normalizedGoal.replacingOccurrences(
            of: #"\b(?:the\s+way\s+you\s+(?:learned|know)|as\s+you\s+learned|like\s+you\s+learned|your\s+(?:saved\s+)?workflow|saved\s+workflow|learned\s+workflow)\b"#,
            with: "",
            options: .regularExpression
        )
    }

    private static func hasExplicitInvoke(of normalizedName: String, in normalizedGoal: String) -> Bool {
        let escapedName = NSRegularExpression.escapedPattern(for: normalizedName)
        let quotedOrBare = "(?:\"\(escapedName)\"|'\(escapedName)'|\(escapedName))"
        let pattern = #"(?:(\b(?:not|don't|do\s+not|never|avoid|cancel|stop)\s+))?\b(?:run|use|start|execute|trigger|launch|invoke)\s+(?:(?:the|my|this|that|saved|learned)\s+)*(?:workflow\s+(?:called|named)\s+|workflow\s+)?"#
            + quotedOrBare
            + #"(?![A-Za-z0-9])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        let range = NSRange(normalizedGoal.startIndex..<normalizedGoal.endIndex, in: normalizedGoal)
        for match in regex.matches(in: normalizedGoal, range: range) {
            if match.range(at: 1).location == NSNotFound {
                return true
            }
        }
        return false
    }

    private static func stripWrapperPhrases(from normalizedGoal: String) -> String {
        var text = normalizedGoal.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,!?;:")))
        let leadingPattern = #"^(?:(?:hey|ok|okay)\s+zeus[,:\s]+|please\s+|(?:can|could|would)\s+you\s+|(?:run|use|start|execute|trigger|launch|do|invoke)\s+|(?:the|my|this|that)\s+|(?:saved|learned)\s+|workflow\s+(?:called|named)\s+|workflow\s+)+"#
        if let range = text.range(of: leadingPattern, options: .regularExpression) {
            text.removeSubrange(range)
        }
        let trailingPattern = #"(?:\s+(?:workflow|please))+$"#
        if let range = text.range(of: trailingPattern, options: .regularExpression) {
            text.removeSubrange(range)
        }
        return text
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'.,!?;:")))
    }

    private static func phraseWords(from normalizedText: String) -> [String] {
        let rewritten = normalizedText
            .replacingOccurrences(of: "walk me through", with: "explain")
            .replacingOccurrences(of: "walk through", with: "explain")
            .replacingOccurrences(of: "give me a tour of", with: "explain")
            .replacingOccurrences(of: "tour of", with: "explain")
            .replacingOccurrences(of: "point out", with: "point")
        return rewritten
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    private static func stem(_ word: String) -> String {
        if let mapped = explicitStemMap[word] {
            return mapped
        }
        if word == "setting" {
            return word
        }
        if word.count >= 7 && word.hasSuffix("ating") {
            return String(word.dropLast(3)) + "e"
        }
        if word.count >= 6 && word.hasSuffix("ated") {
            return String(word.dropLast(1))
        }
        if word.count >= 7 && word.hasSuffix("izing") {
            return String(word.dropLast(3)) + "e"
        }
        if word.count >= 6 && word.hasSuffix("ized") {
            return String(word.dropLast(1))
        }
        if word.count >= 6 && word.hasSuffix("ing") {
            return String(word.dropLast(3))
        }
        if word.count >= 5 && word.hasSuffix("ies") {
            return String(word.dropLast(3)) + "y"
        }
        if word.count >= 5 && word.hasSuffix("ed") {
            return String(word.dropLast(2))
        }
        if word.count >= 4 && word.hasSuffix("s")
            && !word.hasSuffix("ss") && !word.hasSuffix("us") && !word.hasSuffix("is") {
            return String(word.dropLast())
        }
        return word
    }

    private static func exactContentTokens(from words: [String]) -> Set<String> {
        var tokens = Set<String>()
        for word in words {
            if stopWords.contains(word) { continue }
            let stemmed = stem(word)
            if stopWords.contains(stemmed) || stemmed.count < 2 { continue }
            tokens.insert(stemmed)
        }
        return tokens
    }

    private static func conceptTokens(from exactTokens: Set<String>) -> Set<String> {
        var concepts = Set<String>()
        for token in exactTokens {
            concepts.insert(conceptMap[token] ?? token)
        }
        return concepts
    }

    private static func trigrams(from words: [String]) -> Set<String> {
        guard words.count >= 3 else { return [] }
        var result = Set<String>()
        for i in 0...(words.count - 3) {
            result.insert("\(words[i]) \(words[i + 1]) \(words[i + 2])")
        }
        return result
    }

    private static func containsWholePhrase(_ phrase: String, in text: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: phrase)
        let pattern = #"(?<![A-Za-z0-9])"# + escaped + #"(?![A-Za-z0-9])"#
        return text.range(of: pattern, options: .regularExpression) != nil
    }

    private static func stripWakePrefix(from text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = trimmed.range(
            of: #"^(?:(?:hey|ok|okay)\s+)?zeus[,:\s]+"#,
            options: [.regularExpression, .caseInsensitive]
        ) else {
            return trimmed
        }
        return String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func canonicalCasePreserving(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{201C}", with: "\"")
            .replacingOccurrences(of: "\u{201D}", with: "\"")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func hasUnmatchedMutatingVerb(goal: String, prompt: String, name: String) -> Bool {
        for verb in mutatingActVerbs {
            if containsWholePhrase(verb, in: goal)
                && !containsWholePhrase(verb, in: prompt)
                && !containsWholePhrase(verb, in: name) {
                return true
            }
        }
        return false
    }

    private static func extractExternalTargets(from text: String) -> [String] {
        let pattern = #"(?:https?://[^\s"'<>]+|(?:/users/|/tmp/|/var/|~/)[^\s"'<>.,;!?)]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard let r = Range(match.range, in: text) else { return nil }
            return String(text[r])
        }
    }

    private static func hasUnmatchedExternalTarget(targets: [String], prompt: String) -> Bool {
        guard !targets.isEmpty else { return false }
        return targets.contains { !prompt.contains($0) }
    }

    private static func extractOrderedLiterals(from text: String, excludingName name: String) -> [String] {
        let normalizedName = normalize(name)
        var spans: [(range: NSRange, value: String)] = []
        let patterns: [(pattern: String, options: NSRegularExpression.Options, group: Int, skipIfWorkflowName: Bool)] = [
            (#"(?:https?://[^\s"'<>]+|(?:/users/|/tmp/|/var/|~/)[^\s"'<>.,;!?)]+)"#, [.caseInsensitive], 0, false),
            (#"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#, [], 0, false),
            (#""([^"\n]+)""#, [], 1, true),
            (#"(?<![A-Za-z0-9])'([^'\n]+)'(?![A-Za-z0-9])"#, [], 1, true),
            (#"`([^`\n]+)`"#, [], 1, true),
            (#"\b\d+(?:[.,:/-]\d+)*\b"#, [], 0, false),
        ]
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        for spec in patterns {
            guard let regex = try? NSRegularExpression(pattern: spec.pattern, options: spec.options) else { continue }
            for match in regex.matches(in: text, range: fullRange) {
                let targetRange = match.range(at: spec.group)
                guard targetRange.location != NSNotFound,
                      let r = Range(targetRange, in: text) else { continue }
                let value = String(text[r]).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty else { continue }
                if spec.skipIfWorkflowName && normalize(value) == normalizedName { continue }
                spans.append((match.range, value))
            }
        }
        spans.sort { lhs, rhs in
            if lhs.range.location != rhs.range.location {
                return lhs.range.location < rhs.range.location
            }
            return lhs.range.length > rhs.range.length
        }
        var accepted: [(range: NSRange, value: String)] = []
        for span in spans {
            if accepted.contains(where: { NSIntersectionRange($0.range, span.range).length > 0 }) {
                continue
            }
            accepted.append(span)
        }
        return accepted.map(\.value)
    }

    private static func isSubsequence(_ needle: [String], of haystack: [String]) -> Bool {
        var j = 0
        for item in needle {
            while j < haystack.count && haystack[j] != item {
                j += 1
            }
            guard j < haystack.count else { return false }
            j += 1
        }
        return true
    }

    private static func extractDirectionalPairs(from text: String) -> [(String, String)] {
        let arg = #"("[^"\n]+"|'[^'\n]+'|[^\s.,;!\n]+(?:\s+[^\s.,;!\n]+){0,2}?)"#
        let patterns = [
            #"\b(?:replace|swap|convert|translate|rename|move|copy|transfer|redirect|forward|change|map)\s+"# + arg + #"\s+(?:with|to|into|for)\s+"# + arg + #"(?=[.,;!\n]|$)"#,
            #"\bfrom\s+"# + arg + #"\s+to\s+"# + arg + #"(?=[.,;!\n]|$)"#,
        ]
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        var pairs: [(String, String)] = []
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            for match in regex.matches(in: text, range: fullRange) {
                guard let r1 = Range(match.range(at: 1), in: text),
                      let r2 = Range(match.range(at: 2), in: text) else { continue }
                let first = normalizeDirectionalOperand(String(text[r1]))
                let second = normalizeDirectionalOperand(String(text[r2]))
                if !first.isEmpty && !second.isEmpty {
                    pairs.append((first, second))
                }
            }
        }
        return pairs
    }

    private static func normalizeDirectionalOperand(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 2
            && ((trimmed.hasPrefix("\"") && trimmed.hasSuffix("\""))
                || (trimmed.hasPrefix("'") && trimmed.hasSuffix("'"))) {
            return String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed.lowercased()
    }
}
