import Foundation

public struct LearnedPlaybook: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public var appBundleID: String
    public var appName: String
    public var appBundleIDs: [String]
    public var appNames: [String]
    public var goalPattern: String
    public var keywords: [String]
    public var steps: [String]
    public var successCount: Int
    public var failureCount: Int
    public var avgLatencyMs: Int
    public var lastUsedISO8601: String
    public var sampleGoal: String? = nil
    public var sourceSessionID: String? = nil
    /// Ways to do such a task again without asking the AI at each step.
    public var workflows: [LearnedWorkflow] = []

    public var successRate: Double {
        let total = successCount + failureCount
        guard total > 0 else { return 0.5 }
        return Double(successCount) / Double(total)
    }

    public init(
        id: String = UUID().uuidString,
        appBundleID: String,
        appName: String,
        appBundleIDs: [String] = [],
        appNames: [String] = [],
        goalPattern: String,
        keywords: [String],
        steps: [String],
        successCount: Int = 1,
        failureCount: Int = 0,
        avgLatencyMs: Int = 0,
        lastUsedISO8601: String = ISO8601DateFormatter().string(from: Date()),
        sampleGoal: String? = nil,
        sourceSessionID: String? = nil
    ) {
        self.id = id
        self.appBundleIDs = appBundleIDs.isEmpty ? [appBundleID].filter { !$0.isEmpty } : appBundleIDs
        self.appNames = appNames.isEmpty ? [appName].filter { !$0.isEmpty } : appNames
        self.appBundleID = self.appBundleIDs.last ?? appBundleID
        self.appName = self.appNames.isEmpty ? appName : self.appNames.joined(separator: " → ")
        self.goalPattern = goalPattern
        self.keywords = keywords
        self.steps = steps
        self.successCount = successCount
        self.failureCount = failureCount
        self.avgLatencyMs = avgLatencyMs
        self.lastUsedISO8601 = lastUsedISO8601
        self.sampleGoal = sampleGoal
        self.sourceSessionID = sourceSessionID
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try values.decode(String.self, forKey: .id),
            appBundleID: try values.decode(String.self, forKey: .appBundleID),
            appName: try values.decode(String.self, forKey: .appName),
            appBundleIDs: try values.decodeIfPresent([String].self, forKey: .appBundleIDs) ?? [],
            appNames: try values.decodeIfPresent([String].self, forKey: .appNames) ?? [],
            goalPattern: try values.decode(String.self, forKey: .goalPattern),
            keywords: try values.decode([String].self, forKey: .keywords),
            steps: try values.decode([String].self, forKey: .steps),
            successCount: try values.decode(Int.self, forKey: .successCount),
            failureCount: try values.decode(Int.self, forKey: .failureCount),
            avgLatencyMs: try values.decode(Int.self, forKey: .avgLatencyMs),
            lastUsedISO8601: try values.decode(String.self, forKey: .lastUsedISO8601),
            sampleGoal: try values.decodeIfPresent(String.self, forKey: .sampleGoal),
            sourceSessionID: try values.decodeIfPresent(String.self, forKey: .sourceSessionID)
        )
        // One that a later version wrote differently is learned again instead of losing the whole memory.
        workflows = (try? values.decodeIfPresent([LearnedWorkflow].self, forKey: .workflows)) ?? []
        if !values.contains(.appBundleIDs) {
            (goalPattern, steps) = SelfLearningStore.distillPlaybookTemplate(goal: goalPattern, steps: steps)
            keywords = SelfLearningStore.canonicalTokens(goalPattern).sorted()
        }
    }
}

public struct LearnedUIAnchor: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public var appBundleID: String
    public var label: String
    public var normalizedX: Double
    public var normalizedY: Double
    public var preferredStrategy: String
    public var hitCount: Int
    public var missCount: Int
    public var lastUsedISO8601: String

    public var confidence: Double {
        Double(hitCount + 1) / Double(hitCount + missCount + 2)
    }

    public init(
        id: String = UUID().uuidString,
        appBundleID: String,
        label: String,
        normalizedX: Double,
        normalizedY: Double,
        preferredStrategy: String,
        hitCount: Int = 1,
        missCount: Int = 0,
        lastUsedISO8601: String = ISO8601DateFormatter().string(from: Date())
    ) {
        self.id = id
        self.appBundleID = appBundleID
        self.label = label
        self.normalizedX = normalizedX
        self.normalizedY = normalizedY
        self.preferredStrategy = preferredStrategy
        self.hitCount = hitCount
        self.missCount = missCount
        self.lastUsedISO8601 = lastUsedISO8601
    }
}

public struct LearnedLesson: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public var appBundleID: String?
    public var rule: String
    public var source: String
    public var confidence: Double
    public var createdAtISO8601: String
    public var sourceSessionID: String? = nil

    public init(
        id: String = UUID().uuidString,
        appBundleID: String? = nil,
        rule: String,
        source: String,
        confidence: Double = 0.85,
        createdAtISO8601: String = ISO8601DateFormatter().string(from: Date()),
        sourceSessionID: String? = nil
    ) {
        self.id = id
        self.appBundleID = appBundleID
        self.rule = rule
        self.source = source
        self.confidence = confidence
        self.createdAtISO8601 = createdAtISO8601
        self.sourceSessionID = sourceSessionID
    }
}

public struct WorkflowSuggestion: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var goalPattern: String
    public var appName: String
    public var steps: [String]
    public var successCount: Int
    public var successRate: Double
    public var runnablePrompt: String
    public var lastUsedISO8601: String? = nil
    public var sourceSessionID: String? = nil

    public init(
        id: String,
        name: String,
        goalPattern: String,
        appName: String,
        steps: [String],
        successCount: Int,
        successRate: Double,
        runnablePrompt: String? = nil,
        lastUsedISO8601: String? = nil,
        sourceSessionID: String? = nil
    ) {
        self.id = id
        self.name = name
        self.goalPattern = goalPattern
        self.appName = appName
        self.steps = steps
        self.successCount = successCount
        self.successRate = successRate
        self.runnablePrompt = runnablePrompt ?? goalPattern
        self.lastUsedISO8601 = lastUsedISO8601
        self.sourceSessionID = sourceSessionID
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try values.decode(String.self, forKey: .id),
            name: try values.decode(String.self, forKey: .name),
            goalPattern: try values.decode(String.self, forKey: .goalPattern),
            appName: try values.decode(String.self, forKey: .appName),
            steps: try values.decode([String].self, forKey: .steps),
            successCount: try values.decode(Int.self, forKey: .successCount),
            successRate: try values.decode(Double.self, forKey: .successRate),
            runnablePrompt: try values.decodeIfPresent(String.self, forKey: .runnablePrompt),
            lastUsedISO8601: try values.decodeIfPresent(String.self, forKey: .lastUsedISO8601),
            sourceSessionID: try values.decodeIfPresent(String.self, forKey: .sourceSessionID)
        )
    }
}

public struct SelfLearningMemory: Codable, Sendable, Equatable {
    /// Since version 2, keywords never come from text typed into apps.
    public static let currentVersion = 2

    public var version: Int
    public var totalSessionsLearned: Int
    public var playbooks: [LearnedPlaybook]
    public var uiAnchors: [LearnedUIAnchor]
    public var lessons: [LearnedLesson]
    public var updatedAtISO8601: String

    public init(
        version: Int = currentVersion,
        totalSessionsLearned: Int = 0,
        playbooks: [LearnedPlaybook] = [],
        uiAnchors: [LearnedUIAnchor] = [],
        lessons: [LearnedLesson] = [],
        updatedAtISO8601: String = ISO8601DateFormatter().string(from: Date())
    ) {
        self.version = version
        self.totalSessionsLearned = totalSessionsLearned
        self.playbooks = playbooks
        self.uiAnchors = uiAnchors
        self.lessons = lessons
        self.updatedAtISO8601 = updatedAtISO8601
    }

    static let maxWorkflowsPerPlaybook = 6

    /// The AI does not take the same way each time, so every way that worked is kept with its own count.
    fileprivate mutating func keep(_ workflow: LearnedWorkflow, in index: Int) {
        let known = playbooks.lazy.flatMap(\.workflows).first { $0.key == workflow.key && $0.steps == workflow.steps }
        forget(workflow)
        var kept = workflow
        kept.successCount = (known?.successCount ?? 0) + 1
        playbooks[index].workflows = Array((playbooks[index].workflows + [kept]).suffix(Self.maxWorkflowsPerPlaybook))
    }

    fileprivate mutating func forget(_ workflow: LearnedWorkflow) {
        for index in playbooks.indices { playbooks[index].workflows.removeAll { $0.key == workflow.key && $0.steps == workflow.steps } }
    }

    /// Refresh the position and provenance of repeated lessons, counting only new rules.
    @discardableResult
    fileprivate mutating func recordLesson(_ lesson: LearnedLesson) -> Bool {
        let scope = lesson.appBundleID?.lowercased()
        let previousCount = lessons.count
        lessons.removeAll {
            $0.appBundleID?.lowercased() == scope && $0.rule.caseInsensitiveCompare(lesson.rule) == .orderedSame
        }
        let isNew = lessons.count == previousCount
        lessons.append(lesson)
        return isNew
    }
}

public struct MemoryGuidance: Sendable, Equatable {
    public let playbooks: [LearnedPlaybook]
    public let anchors: [LearnedUIAnchor]
    public let lessons: [LearnedLesson]

    public var isEmpty: Bool {
        playbooks.isEmpty && anchors.isEmpty && lessons.isEmpty
    }

    public func formattedPromptSection(
        includePlaybooks: Bool = true,
        omitTrailingScreenshotHint: Bool = true
    ) -> String {
        guard !lessons.isEmpty || !anchors.isEmpty || (includePlaybooks && !playbooks.isEmpty) else { return "" }
        var lines: [String] = []
        lines.append("[LEARNED SELF-MEMORY & USER PREFERENCES]")

        if !lessons.isEmpty {
            lines.append("Learned rules & user corrections:")
            for lesson in lessons {
                let scope = lesson.appBundleID ?? "global"
                lines.append("- [\(scope)] \(lesson.rule)")
            }
            lines.append("You cannot change these saved rules: never say a saved rule was forgotten or removed. If asked, tell the user to say \"Forget the rule about …\" or remove it in Settings.")
        }

        if includePlaybooks && !playbooks.isEmpty {
            lines.append("Successful past playbooks for similar goals:")
            let screenshotHint = omitTrailingScreenshotHint ? ", omit trailing screenshot after actions" : ""
            lines.append("Reuse shortcut: follow the distilled steps directly (batch consecutive keyboard steps up to 5/turn without exploratory retries or extra waits), use type \"...\" +enter on one line (never split type and hotkey enter)\(screenshotHint), prefer direct keyboard entry over button-by-button clicking in Calculator (typing digits and + - * / with +enter), combine inspection and writing in one command when applicable, and substitute the current goal’s paths, numbers, and arguments.")
            lines.append("Stale-memory guard: always read the current run’s live files and screen and recompute fresh values. Never copy prior amounts, dates, or paths. Past goals only resemble this one: skip every step the current goal does not ask for, and type nothing where it gives no text.")
            for pb in playbooks {
                let rate = Int((pb.successRate * 100).rounded())
                lines.append("- Goal \"\(pb.goalPattern)\" (apps: \(pb.appName), \(pb.successCount)x ok, \(rate)%)")
                for (index, step) in pb.steps.prefix(10).enumerated() {
                    lines.append("  \(index + 1). \(step)")
                }
            }
        }

        if !anchors.isEmpty {
            lines.append("Reliable UI anchors for this app (0..1000 normalized):")
            for anchor in anchors {
                let conf = Int((anchor.confidence * 100).rounded())
                lines.append("- \"\(anchor.label)\" @(\(Int(anchor.normalizedX)), \(Int(anchor.normalizedY))) [via \(anchor.preferredStrategy), \(conf)% conf]")
            }
        }

        return lines.joined(separator: "\n")
    }
}

/// Privacy-safe local episodic & semantic self-learning engine persisted atomically to disk.
public final class SelfLearningStore: @unchecked Sendable {
    public static let maxPlaybooks = 200
    public static let maxAnchors = 300
    public static let maxLessons = 100

    private let memoryURL: URL
    private let lock = NSLock()

    public init(memoryURL: URL = ZeusPaths.memoryURL) {
        self.memoryURL = memoryURL
    }

    public func load() -> SelfLearningMemory {
        lock.withLock {
            loadUnlocked()
        }
    }

    public func save(_ memory: SelfLearningMemory) throws {
        try lock.withLock {
            try saveUnlocked(memory)
        }
    }

    public func reset() throws {
        try lock.withLock {
            try saveUnlocked(SelfLearningMemory())
        }
    }

    public func retrieveGuidance(
        goal: String,
        appBundleID: String,
        windowTitle: String = ""
    ) -> MemoryGuidance {
        lock.withLock {
            let memory = loadUnlocked()
            let goalTokens = Self.canonicalTokens(goal)
            let normalizedBundle = appBundleID.lowercased()

            let scoredPlaybooks: [(LearnedPlaybook, Double)] = memory.playbooks.compactMap { pb in
                let pbTokens = Set(pb.keywords)
                let shared = goalTokens.intersection(pbTokens).count
                let jaccard = Self.jaccardSimilarity(goalTokens, pbTokens, shared: shared)
                let overlap = Self.overlapCoefficient(goalTokens, pbTokens, shared: shared)
                let sameApp = !normalizedBundle.isEmpty && pb.appBundleIDs.contains { $0.lowercased() == normalizedBundle }
                guard jaccard >= 0.22 || (sameApp && jaccard >= 0.12)
                    || (overlap >= 0.50 && shared >= (sameApp ? 2 : 3)) else { return nil }
                let similarity = max(jaccard, shared >= 3 ? overlap * 0.85 : (sameApp && shared >= 2 ? overlap * 0.70 : 0))
                let score = (sameApp ? 0.65 : 0.0) + similarity * 1.4 + pb.successRate * 0.35
                return (pb, score)
            }
            .sorted { $0.1 > $1.1 }

            let matchingAnchors = memory.uiAnchors
                .filter { anchor in
                    !normalizedBundle.isEmpty &&
                        anchor.appBundleID.lowercased() == normalizedBundle &&
                        anchor.confidence >= 0.5
                }
                .sorted { lhs, rhs in
                    if lhs.confidence != rhs.confidence {
                        return lhs.confidence > rhs.confidence
                    }
                    return lhs.hitCount > rhs.hitCount
                }

            let matchingLessons = memory.lessons.enumerated()
                .filter { entry in
                    if let scope = entry.element.appBundleID, !scope.isEmpty {
                        return scope.lowercased() == normalizedBundle
                    }
                    return true
                }
                .sorted { lhs, rhs in
                    let lhsScore = lhs.element.confidence + (lhs.element.appBundleID != nil ? 0.2 : 0.0)
                    let rhsScore = rhs.element.confidence + (rhs.element.appBundleID != nil ? 0.2 : 0.0)
                    if lhsScore != rhsScore { return lhsScore > rhsScore }
                    if lhs.element.createdAtISO8601 != rhs.element.createdAtISO8601 {
                        return lhs.element.createdAtISO8601 > rhs.element.createdAtISO8601
                    }
                    // The timestamp has second precision. Later appends win the remaining ties.
                    return lhs.offset > rhs.offset
                }

            return MemoryGuidance(
                playbooks: Array(scoredPlaybooks.prefix(3).map(\.0)),
                anchors: Array(matchingAnchors.prefix(8)),
                lessons: matchingLessons.prefix(5).map { $0.element }
            )
        }
    }

    /// The proven steps for exactly this kind of request, if there are any.
    public func provenWorkflow(for goal: String) -> LearnedWorkflow? {
        let ways = lock.withLock { loadUnlocked() }.playbooks.flatMap(\.workflows).filter { $0.fits(goal) }
        guard ways.map(\.successCount).reduce(0, +) >= LearnedWorkflow.successesNeeded else { return nil }
        // The way that worked most often. Of those the longest: a short one may have found something open already.
        return ways.max { ($0.successCount, $0.steps.count) < ($1.successCount, $1.steps.count) }
    }

    /// Finds the highest-confidence remembered UI anchor matching `query` within `appBundleID`.
    public func bestVerifiedAnchor(
        matchingLabel query: String,
        appBundleID: String,
        minHits: Int = 2,
        minConfidence: Double = 0.75
    ) -> LearnedUIAnchor? {
        let normalizedBundle = appBundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedBundle.isEmpty else { return nil }
        let ignoredWords: Set<String> = [
            "click", "tap", "press", "point", "highlight", "where",
            "button", "link", "tab", "field", "menu", "checkbox",
        ]
        let queryTokens = Self.tokenize(query).subtracting(ignoredWords)
        guard !queryTokens.isEmpty else { return nil }

        return lock.withLock {
            let memory = loadUnlocked()
            return memory.uiAnchors
                .filter { anchor in
                    guard anchor.appBundleID.lowercased() == normalizedBundle,
                          anchor.hitCount >= minHits,
                          anchor.confidence >= minConfidence else {
                        return false
                    }
                    let anchorTokens = Self.tokenize(anchor.label).subtracting(ignoredWords)
                    guard !anchorTokens.isEmpty else { return false }
                    return anchorTokens == queryTokens
                        || queryTokens.isSubset(of: anchorTokens)
                        || Self.jaccardSimilarity(queryTokens, anchorTokens) >= 0.6
                }
                .max { lhs, rhs in
                    if abs(lhs.confidence - rhs.confidence) > 0.001 {
                        return lhs.confidence < rhs.confidence
                    }
                    return lhs.hitCount < rhs.hitCount
                }
        }
    }

    @discardableResult
    public func recordSessionOutcome(
        goal: String,
        appBundleID: String,
        appName: String,
        succeeded: Bool,
        steps: [String],
        avgLatencyMs: Int,
        steeringDirectives: [String] = [],
        recoveredFromStuckLoop: Bool = false,
        appBundleIDs: [String]? = nil,
        appNames: [String]? = nil,
        sourceSessionID: String? = nil,
        workflow: LearnedWorkflow? = nil,
        replayed: LearnedWorkflow? = nil
    ) -> String? {
        let publicGoal = Self.redactPrivateText(Self.redactSecrets(goal), typedIn: steps, app: appName)
        let (cleanGoal, distilledSteps) = Self.distillPlaybookTemplate(goal: publicGoal, steps: steps)
        let cleanSteps = Self.redactTypedText(distilledSteps, app: appName)
        let failedWay = replayed.flatMap { !succeeded || workflow?.steps != $0.steps ? $0 : nil }
        guard !cleanGoal.isEmpty, !cleanSteps.isEmpty else {
            // Nothing to learn, but a way that no longer works must not be tried again.
            if let failedWay {
                lock.withLock {
                    var memory = loadUnlocked()
                    memory.forget(failedWay)
                    try? saveUnlocked(memory)
                }
            }
            return nil
        }

        return lock.withLock {
            var memory = loadUnlocked()
            if let failedWay { memory.forget(failedWay) }
            let nowISO = ISO8601DateFormatter().string(from: Date())
            let bundle = appBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayApp = appName.isEmpty ? (bundle.isEmpty ? "Desktop" : bundle) : Self.sanitizeText(appName)
            let goalTokens = Self.canonicalTokens(publicGoal.replacing(Self.typedTextPlaceholder, with: " "))
            let template = LearnedPlaybook(
                appBundleID: bundle, appName: displayApp,
                appBundleIDs: appBundleIDs ?? [], appNames: (appNames ?? []).map(Self.sanitizeText),
                goalPattern: cleanGoal, keywords: goalTokens.sorted(), steps: cleanSteps,
                avgLatencyMs: avgLatencyMs, lastUsedISO8601: nowISO,
                sampleGoal: String(Self.redactSecrets(publicGoal).trimmingCharacters(in: .whitespacesAndNewlines).prefix(1200)),
                sourceSessionID: sourceSessionID
            )
            let scope = Set(template.appBundleIDs.map { $0.lowercased() })
            let healthyPlaybook = Self.isHealthyPlaybook(goal: cleanGoal, steps: steps.map(Self.sanitizeText))

            let genericShellTokens: Set<String> = ["open", "write", "show", "leave", "finish"]
            let callerAppTokens = Set(([displayApp] + (appNames ?? [])).flatMap { Self.canonicalTokens($0) })
            if let idx = memory.playbooks.indices.filter({ index in
                let pb = memory.playbooks[index]
                let inScope = scope.isEmpty ? pb.appBundleIDs.isEmpty : pb.appBundleIDs.contains { scope.contains($0.lowercased()) }
                guard inScope else { return false }
                let keywords = Set(pb.keywords)
                let sharedTokens = keywords.intersection(goalTokens)
                let shared = sharedTokens.count
                let jaccard = Self.jaccardSimilarity(keywords, goalTokens, shared: shared)
                let overlap = Self.overlapCoefficient(keywords, goalTokens, shared: shared)
                let dice = Self.diceSimilarity(keywords, goalTokens, shared: shared)
                let sameExactScope = !scope.isEmpty && Set(pb.appBundleIDs.map { $0.lowercased() }) == scope
                let appTokens = callerAppTokens.union((pb.appNames + [pb.appName]).flatMap { Self.canonicalTokens($0) })
                let specificShared = sharedTokens.subtracting(appTokens).subtracting(genericShellTokens).count
                return jaccard >= 0.45
                    || (shared >= 4 && overlap >= 0.65 && dice >= 0.40)
                    || (sameExactScope && shared >= 2 && specificShared >= 1
                        && ((overlap >= 1.0 && jaccard >= 0.25)
                            || (shared >= 3 && overlap >= 0.65 && jaccard >= 0.30)
                            || (specificShared >= 3 && overlap >= 0.50 && jaccard >= 0.33)))
            }).max(by: { lhsIndex, rhsIndex in
                let lhs = memory.playbooks[lhsIndex]
                let rhs = memory.playbooks[rhsIndex]
                let lhsKeywords = Set(lhs.keywords)
                let rhsKeywords = Set(rhs.keywords)
                let lhsShared = lhsKeywords.intersection(goalTokens).count
                let rhsShared = rhsKeywords.intersection(goalTokens).count
                let lhsScore = (
                    Self.jaccardSimilarity(lhsKeywords, goalTokens, shared: lhsShared),
                    Self.overlapCoefficient(lhsKeywords, goalTokens, shared: lhsShared),
                    lhs.successCount
                )
                let rhsScore = (
                    Self.jaccardSimilarity(rhsKeywords, goalTokens, shared: rhsShared),
                    Self.overlapCoefficient(rhsKeywords, goalTokens, shared: rhsShared),
                    rhs.successCount
                )
                return lhsScore < rhsScore
            }) {
                var existing = memory.playbooks[idx]
                if succeeded && healthyPlaybook {
                    existing.successCount += 1
                    // Count the success, but keep the provenance and instructions of a complete save,
                    // and never replace working steps with the detours of a run that got stuck.
                    if !recoveredFromStuckLoop && !Self.shouldPreserveTextEditSave(existing, over: template) {
                        existing.steps = template.steps
                        existing.sampleGoal = template.sampleGoal
                        existing.sourceSessionID = sourceSessionID
                        existing.goalPattern = template.goalPattern
                        existing.keywords = Set(existing.keywords).union(goalTokens).sorted()
                        existing.appBundleID = template.appBundleID
                        existing.appBundleIDs = template.appBundleIDs
                        existing.appName = template.appName
                        existing.appNames = template.appNames
                    }
                    let total = existing.successCount + existing.failureCount
                    existing.avgLatencyMs = ((existing.avgLatencyMs * max(1, total - 1)) + avgLatencyMs) / max(1, total)
                } else {
                    existing.failureCount += 1
                }
                existing.lastUsedISO8601 = nowISO
                memory.playbooks[idx] = existing
                if succeeded, healthyPlaybook, let workflow { memory.keep(workflow, in: idx) }
            } else if succeeded && healthyPlaybook {
                memory.playbooks.append(template)
                if let workflow { memory.keep(workflow, in: memory.playbooks.count - 1) }
            }

            // Capture only durable user steering preferences as reusable lessons.
            var recordedLessons = 0
            for rawDirective in steeringDirectives {
                let cleanRule = Self.sanitizeText(rawDirective)
                guard Self.isDurablePreferenceDirective(cleanRule) else { continue }
                let lesson = LearnedLesson(
                    appBundleID: bundle.isEmpty ? nil : bundle,
                    rule: "User preference: \(cleanRule)",
                    source: "steering",
                    confidence: 0.90,
                    createdAtISO8601: nowISO, sourceSessionID: sourceSessionID
                )
                if memory.recordLesson(lesson) { recordedLessons += 1 }
            }

            if recoveredFromStuckLoop && succeeded {
                let rule = "If repeated coordinate clicks cause no visual change in \(displayApp), use element_id, query, or keyboard shortcut."
                memory.recordLesson(LearnedLesson(
                    appBundleID: bundle.isEmpty ? nil : bundle,
                    rule: rule,
                    source: "recovery",
                    confidence: 0.85,
                    createdAtISO8601: nowISO, sourceSessionID: sourceSessionID
                ))
            }

            memory.totalSessionsLearned += 1
            memory.updatedAtISO8601 = nowISO
            prune(&memory)
            try? saveUnlocked(memory)

            if succeeded && healthyPlaybook {
                return "Learned playbook for \(displayApp) (\(cleanSteps.count) step(s))"
            }
            return recordedLessons == 0 ? nil : "Recorded \(recordedLessons) steering lesson(s)"
        }
    }

    public func recordUIAnchor(
        appBundleID: String,
        label: String,
        normalizedX: Double,
        normalizedY: Double,
        strategy: String,
        succeeded: Bool
    ) {
        let bundle = appBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanLabel = Self.sanitizeText(label)
        guard !bundle.isEmpty, !cleanLabel.isEmpty else { return }

        let clampedX = min(max(normalizedX, 0), 1000)
        let clampedY = min(max(normalizedY, 0), 1000)

        lock.withLock {
            var memory = loadUnlocked()
            let nowISO = ISO8601DateFormatter().string(from: Date())
            if let idx = memory.uiAnchors.firstIndex(where: {
                $0.appBundleID.caseInsensitiveCompare(bundle) == .orderedSame &&
                    $0.label.caseInsensitiveCompare(cleanLabel) == .orderedSame
            }) {
                var existing = memory.uiAnchors[idx]
                if succeeded {
                    existing.hitCount += 1
                    existing.normalizedX = (existing.normalizedX + clampedX) / 2.0
                    existing.normalizedY = (existing.normalizedY + clampedY) / 2.0
                    existing.preferredStrategy = strategy
                } else {
                    existing.missCount += 1
                }
                existing.lastUsedISO8601 = nowISO
                memory.uiAnchors[idx] = existing
            } else {
                memory.uiAnchors.append(
                    LearnedUIAnchor(
                        appBundleID: bundle,
                        label: String(cleanLabel.prefix(80)),
                        normalizedX: clampedX,
                        normalizedY: clampedY,
                        preferredStrategy: strategy,
                        hitCount: succeeded ? 1 : 0,
                        missCount: succeeded ? 0 : 1,
                        lastUsedISO8601: nowISO
                    )
                )
            }
            memory.updatedAtISO8601 = nowISO
            prune(&memory)
            try? saveUnlocked(memory)
        }
    }

    public func pendingWorkflowSuggestions(
        existingWorkflows: [SavedWorkflow],
        minimumSuccesses: Int = 2
    ) -> [WorkflowSuggestion] {
        let existingKeys = Set(
            existingWorkflows.flatMap { wf -> [String] in
                [
                    wf.prompt.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                    wf.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                ]
            }.filter { !$0.isEmpty }
        )
        return lock.withLock {
            let memory = loadUnlocked()
            return memory.playbooks
                .filter { pb in
                    pb.successCount >= minimumSuccesses
                        && pb.failureCount == 0
                        && !pb.steps.isEmpty
                        && !existingKeys.contains(pb.goalPattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
                }
                .sorted { lhs, rhs in
                    if lhs.successCount != rhs.successCount { return lhs.successCount > rhs.successCount }
                    return lhs.lastUsedISO8601 > rhs.lastUsedISO8601
                }
                .compactMap { pb in
                    let sample = pb.sampleGoal?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let prompt = sample.isEmpty || sample.contains("<input_dir") ? pb.goalPattern : sample
                    let cleanName = prompt.replacing(/<input_dir(?:_[0-9]+)?>/, with: "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let trimmedName = cleanName.isEmpty ? pb.appName : String(cleanName.prefix(48))
                    guard !existingKeys.contains(sample.lowercased()),
                          !existingKeys.contains(trimmedName.lowercased()) else { return nil }
                    return WorkflowSuggestion(
                        id: pb.id,
                        name: trimmedName,
                        goalPattern: pb.goalPattern,
                        appName: pb.appName,
                        steps: pb.steps,
                        successCount: pb.successCount,
                        successRate: pb.successRate,
                        runnablePrompt: prompt,
                        lastUsedISO8601: pb.lastUsedISO8601,
                        sourceSessionID: pb.sourceSessionID
                    )
                }
        }
    }

    @discardableResult
    public func teachLesson(_ rule: String, appBundleID: String? = nil) throws -> LearnedLesson {
        let cleanRule = Self.sanitizeText(rule)
        let scopedBundle = appBundleID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalScope = (scopedBundle?.isEmpty == false) ? scopedBundle : nil

        return try lock.withLock {
            var memory = loadUnlocked()
            let lesson = LearnedLesson(
                appBundleID: finalScope,
                rule: cleanRule,
                source: "user",
                confidence: 0.95
            )
            memory.recordLesson(lesson)
            memory.updatedAtISO8601 = lesson.createdAtISO8601
            prune(&memory)
            try saveUnlocked(memory)
            return lesson
        }
    }

    public func deletePlaybook(id: String) throws {
        try lock.withLock {
            var memory = loadUnlocked()
            memory.playbooks.removeAll { $0.id == id }
            memory.updatedAtISO8601 = ISO8601DateFormatter().string(from: Date())
            try saveUnlocked(memory)
        }
    }

    public func deleteLesson(id: String) throws {
        try lock.withLock {
            var memory = loadUnlocked()
            memory.lessons.removeAll { $0.id == id }
            memory.updatedAtISO8601 = ISO8601DateFormatter().string(from: Date())
            try saveUnlocked(memory)
        }
    }

    public enum MemoryCommand: Sendable, Equatable {
        case forget(query: String)
        case inspect
    }

    // Keep the requested category separate from words inside the target (e.g. "rule about workflows").
    private static func memoryTarget(_ query: String) -> (category: String, target: String)? {
        let pattern = /^(?:all )?(?:that |this |the |my |your )?(?:learned |stored |saved )?(rules?|lessons?|preferences?|memory|memories|playbooks?|workflows?)(?: (?:about |for )?(.+))?$/
        guard let match = query.wholeMatch(of: pattern) else { return nil }
        return (String(match.1), match.2.map(String.init) ?? "")
    }

    /// "that rule" or "the last rule": the newest one, as nothing says which rule is meant.
    private static func meansNewestRule(_ query: String) -> Bool {
        query.wholeMatch(of: /(?:that |this |the |my )(?:last |latest |newest |most recent )?(?:learned |stored |saved )?(?:rule|lesson|preference)(?: you (?:just )?(?:learned|saved))?/) != nil
    }

    public static func parseMemoryCommand(_ goal: String) -> MemoryCommand? {
        let spoken = goal.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            .replacing(/\s+/, with: " ").replacing(/[.?!]+$/, with: "")
            .replacing(/^(?:(?:hey |ok |okay )?zeus,? )?(?:please )?/, with: "")
        let request = spoken.replacing(/^(?:(?:can|could|would|will) you |i (?:want|need) you to |i['’]d like you to )(?:please )?/, with: "")
        let isPolite = request != spoken
        // Without a comma the last word may belong to the rule: "the rule about saying thanks".
        let politeEnding = /(?:,? (?:please|thanks|thank you|for me))+$/
        let undescribed = request.replacing(politeEnding, with: "").replacing(/^(?:forget|remove|delete|clear)\s/, with: "")
        let text = meansNewestRule(undescribed)
            ? request.replacing(politeEnding, with: "")
            : request.replacing(/(?:, (?:please|thanks|thank you))+$/, with: "")
        if text.wholeMatch(of: /what did you learn|what have you learned|what rules do you remember|show (?:me )?what you learned|list (?:my )?learned (?:rules|playbooks|workflows)/) != nil {
            return .inspect
        }
        guard let match = text.prefixMatch(of: /(forget|remove|delete|clear) (.+)/) else { return nil }
        let query = String(match.2)
        if meansNewestRule(query) { return .forget(query: query) }
        // "Can you delete the rule line in my document?" is work on a document, not on memory.
        if isPolite, match.1 != "forget", !query.contains(/\b(?:learned|saved|stored)\b|\b(?:rules?|lessons?|preferences?) about\b/) { return nil }
        let shorthand = match.1 == "forget" && query.contains(/^(?:that |my |all(?: |$)|everything(?: you learned)?$)/)
        return memoryTarget(query) != nil || shorthand ? .forget(query: query) : nil
    }

    public func forgetMatchingMemory(query: String) throws -> (removedLessons: [LearnedLesson], removedPlaybooks: [LearnedPlaybook]) {
        try lock.withLock {
            var memory = loadUnlocked()
            let request = query.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
                .replacing(/^(?:please )?(?:forget|remove|delete|clear)\s/, with: "")
                .replacing(/[.?!]+$/, with: "")
            // Keep quoted targets and filenames intact. A follow-up instruction like
            // "Remove that saved preference" describes the operation, not the rule.
            let boundary = request.matches(of: /"[^"]*"|“[^”]*”|'[^']*'|‘[^’]*’|[.!?]\s+|[\n;]/)
                .first { ".!?\n;".contains($0.output.first ?? " ") }
            let text = String(request[..<(boundary?.range.lowerBound ?? request.endIndex)])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let parsed = Self.memoryTarget(text)
            let category = parsed?.category ?? ""
            let target = parsed?.target ?? text.replacing(/^(?:that|my)\s/, with: "")
            let everything = text == "everything" || text == "everything you learned"
            let all = request == text && (everything || text == "all" || (text.hasPrefix("all ") && target.isEmpty))
            let books = category.hasPrefix("playbook") || category.hasPrefix("workflow")
            let both = everything || category == "memory" || category == "memories"
            let phrase = target.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”‘’'"))
            let filler = Self.canonicalTokens("always never rule rules lesson lessons preference preferences prefer learned forget")
            // Playbook canonicalization normally strips absolute paths and numbers.
            // Keep those distinctions when deleting a user's saved memory.
            func memoryTokens(_ text: String) -> Set<String> {
                Self.canonicalTokens(text.replacingOccurrences(of: "/", with: " "))
                    .union(Self.tokenize(text).filter { $0.allSatisfy(\.isNumber) })
            }
            let tokens = memoryTokens(phrase).subtracting(filler)
            func matches(_ value: String) -> Bool {
                if all { return true }
                if phrase != target { return !phrase.isEmpty && value.lowercased().contains(phrase) }
                return !tokens.isEmpty && tokens.isSubset(of: memoryTokens(value))
            }
            // Lessons are appended, so the later of two equal timestamps is the newer one.
            let newest = Self.meansNewestRule(text)
                ? memory.lessons.enumerated().max { ($0.element.createdAtISO8601, $0.offset) < ($1.element.createdAtISO8601, $1.offset) }?.element
                : nil
            let lessons = Self.meansNewestRule(text) ? [newest].compactMap { $0 } : memory.lessons.filter {
                (!books || both) && matches($0.rule + " " + ($0.appBundleID ?? ""))
            }
            let playbooks = Self.meansNewestRule(text) ? [] : memory.playbooks.filter {
                (books || both || (!all && category.isEmpty && lessons.isEmpty)) &&
                    matches([$0.goalPattern, $0.sampleGoal ?? "", $0.appName, $0.appBundleID].joined(separator: " "))
            }
            if !lessons.isEmpty || !playbooks.isEmpty {
                memory.lessons.removeAll { lessons.contains($0) }
                memory.playbooks.removeAll { playbooks.contains($0) }
                memory.updatedAtISO8601 = ISO8601DateFormatter().string(from: Date())
                try saveUnlocked(memory)
            }
            return (lessons, playbooks)
        }
    }

    public func describeLearnedMemory() -> String {
        let memory = load()
        var lines = memory.lessons.map { "Rule [\($0.appBundleID ?? "global")]: \($0.rule)" }
        for pb in memory.playbooks {
            let session = pb.sourceSessionID.map { " · Session: \($0.prefix(8))" } ?? ""
            let rate = Int((pb.successRate * 100).rounded())
            lines.append("Playbook [\(pb.appName)]: \(pb.goalPattern) · \(pb.successCount)× · \(rate)% success · \(pb.steps.count) steps · Last used: \(pb.lastUsedISO8601)\(session)")
        }
        return lines.isEmpty ? "No learned rules or playbooks are stored." : lines.joined(separator: "\n")
    }

    // MARK: - Sanitization & Helpers

    /// Rejects transient fragments or complaints so only actionable, durable preferences persist.
    public static func isDurablePreferenceDirective(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 18, trimmed.count <= 200, !trimmed.hasSuffix("?") else {
            return false
        }
        let lower = trimmed.lowercased()
        let future = ["from now on", "in the future", "going forward", "always ", "by default", "every time"]
        if future.contains(where: lower.contains) { return true }
        let transient = [" only", "for this ", "this note", "this time", "this run", "this task", "this file",
                         "this email", "this draft", "just this", "for now", "right now", "this once", "today",
                         "stop,", "stop ", "on or after", "on or before"]
        guard !lower.hasPrefix("skip "), !transient.contains(where: lower.contains) else { return false }
        if ["never ", "prefer ", "remember to ", "whenever ", "instead of ", "don't ", "do not "]
            .contains(where: lower.contains) {
            return true
        }
        if lower.hasPrefix("use ") {
            let runSpecific = lower.contains(/\b\d{4}-\d{2}-\d{2}\b/) || lower.contains(/\b(?:this|these|that|those)\b/)
            return !runSpecific
        }
        return false
    }

    /// `question` when the person asked whether something is so: then "Not allowed: …" can be the right answer.
    public static func isIncompleteDoneSummary(_ summary: String, answering question: String? = nil) -> Bool {
        var unquoted = summary
            .replacing(#/(\w)[\u{2018}\u{2019}](\w)/#) { "\($0.1)'\($0.2)" }
            .replacing(#/"[^"\n]*"|`[^`\n]*`|“[^”\n]*”/#, with: " ")
            .replacing(#/(?:^|[^\w])['\u{2018}][^'\u{2019}\n]+['\u{2019}](?=$|[^\w])/#, with: " ")
            .lowercased()
        unquoted = unquoted.replacing(#/[ \t]+/#, with: " ")
        let sentences = unquoted.components(separatedBy: CharacterSet(charactersIn: ".!?;\n"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if sentences.contains(where: {
            $0.contains(/^(?:not completed|not finished|not done|step budget reached)(?:$|\s*[:\-—,])/ )
                || $0.contains(/^(?:incomplete|unfinished)(?:$|\s*[:\-—])/)
        }) {
            return true
        }
        // "Not possible: Zeus may not use Calendar." is an honest answer and no success.
        let isAnswer = question.map { question in
            // "Not possible" only answers whether something is possible, and missing access is about Zeus.
            !unquoted.contains(/\b(?:zeus|macos|i|my|me|access|permissions?|denied|blocked)\b/)
                && (!unquoted.contains("not possible") || question.localizedCaseInsensitiveContains("possible"))
        } ?? false
        if !isAnswer, let first = sentences.first, first.contains(/^(?:(?:sorry|unfortunately)[,:]?\s+)?(?:(?:this|that|it)\s+(?:is|was)\s+)?not (?:possible|allowed|permitted)(?:$|\s*[:,\-—]|\s+(?:because|as|since|without)\b)/) { return true }
        if sentences.count == 1, sentences[0].contains(/^(?:(?:sorry|unfortunately)[,:]?\s+)?(?:i|zeus)\s+(?:could not|couldn't|cannot|can't|was unable to|am unable to|is unable to)\s+(?:add|create|change|open|send|save|move|copy|fill|press|click|book|reach|write|edit|delete|set|schedule|enter|do|use|access)\b/),
           !sentences[0].contains(/\b(?:instead|but|so i|other than|anything (?:else|wrong))\b/) { return true }
        return unquoted.contains(/\b(?:have|has|had|'ve)\s+not\s+(?:completed|finished|verified|created|written)\b/)
            || unquoted.contains(/\b(?:haven't|hasn't|hadn't)\s+(?:completed|finished|verified|created|written)\b/)
            || unquoted.contains(/\b(?:task|goal|run|workflow|request|it)\s+(?:is|was|remains)\s+(?:not completed|not finished|incomplete|unfinished)\b/)
            || unquoted.contains(/\bstill need to (?:check|read|verify|create|write|finish|complete)\b/)
            || unquoted.contains(/\b(?:could not|couldn't|did not|didn't|unable to|cannot|can't|failed to)\s+(?:complete|finish)\b/)
            || unquoted.contains(/\btoo few steps(?:\s+(?:left|remaining))?\s+to\s+(?:complete|finish)\b/)
            || unquoted.contains(/\bstep budget\s+(?:reached|exhausted)\b/)
    }

    /// Rejects apology responses, stuck-loop playbooks, and meta-complaints from entering long-term memory.
    public static func isHealthyPlaybook(goal: String, steps: [String]) -> Bool {
        guard !steps.isEmpty else { return false }
        let lowerSteps = steps.map { $0.lowercased() }
        let failurePhrases = ["cannot draw", "can't draw", "unable to", "limitation", "sorry", "failed"]
        if lowerSteps.contains(where: { step in
            (step.hasPrefix("done:") && isIncompleteDoneSummary(String(step.dropFirst(5))))
                || failurePhrases.contains(where: { step.contains($0) })
        }) {
            return false
        }

        let lowerGoal = goal.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let complaintPrefixes = ["where is", "why you", "that's not"]
        if complaintPrefixes.contains(where: { lowerGoal.contains($0) }) {
            let nonMeta = lowerSteps.contains { step in
                !step.hasPrefix("annotate[card]") && !step.hasPrefix("clear annotations") && !step.hasPrefix("done:")
            }
            if !nonMeta { return false }
        }

        let nonDone = lowerSteps.filter { !$0.hasPrefix("done:") }
        if nonDone.count >= 4 {
            var counts: [String: Int] = [:]
            for step in nonDone {
                counts[step, default: 0] += 1
            }
            let maxCount = counts.values.max() ?? 0
            if Double(maxCount) / Double(nonDone.count) > 0.5 {
                return false
            }
        }
        return true
    }

    public static func sanitizeText(_ raw: String) -> String {
        String(redactSecrets(raw).prefix(240))
    }

    // Keep provider prefixes case-sensitive. Only labels and the generic fallback ignore case.
    private static let secretPatterns: [NSRegularExpression] = [
        #"(?i)\bBearer\s+[A-Za-z0-9._\-~+/]+=*"#,
        #"(?i)(?<![A-Za-z0-9_])(?:[A-Za-z0-9_]*_)?(?:api[_-]?key|access[_-]?token|secret[_-]?(?:access[_-]?)?key|token|secret|password)\s*[:=]\s*(?:"[^"\r\n]*"|'[^'\r\n]*'|["']?[^\s&"',;]+)"#,
        #"\b(?:AKIA|ASIA)[A-Z0-9]{16}\b"#,
        #"\b(?:github_pat_|gh[pousr]_|hf_|xox[baprs]-|gsk_)[A-Za-z0-9_-]{10,}\b"#,
        #"\bsk-(?:ant|proj|or-v1)?-?[A-Za-z0-9_-]{8,}\b"#,
        #"\bxai-[A-Za-z0-9_-]{8,}\b"#,
        #"\bxai_[A-Za-z0-9_-]{12,}\b"#,
        #"\bAIza[0-9A-Za-z_-]{10,}\b"#,
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    /// Any long run of letters and digits may be a key. In a web address, only the long parts between the slashes are,
    /// so that the address can still be read.
    private static func redactLongRuns(_ text: String) -> String {
        let shortestKeyInAddress = 20
        var result = text
        for match in text.matches(of: #/\b[A-Za-z0-9+\/]{36,}={0,2}(?![A-Za-z0-9_])/#).reversed() {
            let start = text[..<match.range.lowerBound].lastIndex(where: \.isWhitespace).map(text.index(after:)) ?? text.startIndex
            let isAddress = text[start...].prefixMatch(of: #/[("'<\[]*(?:https?:\/\/|(?:[A-Za-z0-9-]+\.)+[A-Za-z]{2,}\/)/#) != nil
            // A value after "?" or "#" is no path.
            let isPath = isAddress && !text[start..<match.range.lowerBound].contains { "?#".contains($0) }
            // The name of the server stays. A key can only be there before an "@".
            let nameStart = text[start...].prefixMatch(of: #/[("'<\[]*(?:https?:\/\/)?/#)?.range.upperBound ?? start
            let name = text[nameStart...].prefix { !"/?#".contains($0) && !$0.isWhitespace }
            let host = name.lastIndex(of: "@").map(name.index(after:)) ?? name.startIndex
            let kept = isPath ? text[match.range].split(separator: "/", omittingEmptySubsequences: false).map { part in
                let isInName = part.startIndex >= host && part.startIndex < name.endIndex
                return part.count >= shortestKeyInAddress && !isInName ? "[REDACTED]" : String(part)
            }.joined(separator: "/") : "[REDACTED]"
            result.replaceSubrange(match.range, with: kept)
        }
        return result
    }

    public static func redactSecrets(_ raw: String) -> String {
        var text = raw
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        for regex in secretPatterns {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "[REDACTED]")
        }
        return redactLongRuns(text)
    }

    public static func tokenize(_ text: String) -> Set<String> {
        let stopWords: Set<String> = [
            "a", "an", "and", "at", "by", "for", "from", "in", "into", "is", "it",
            "me", "my", "of", "on", "once", "or", "please", "stop", "the", "this", "to", "with",
        ]
        let tokens = text
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 && !stopWords.contains($0) }
        return Set(tokens)
    }

    private static func overlapCoefficient(_ lhs: Set<String>, _ rhs: Set<String>, shared: Int) -> Double {
        guard shared > 0 else { return 0 }
        return Double(shared) / Double(min(lhs.count, rhs.count))
    }

    private static func diceSimilarity(_ lhs: Set<String>, _ rhs: Set<String>, shared: Int) -> Double {
        guard shared > 0 else { return 0 }
        return Double(2 * shared) / Double(lhs.count + rhs.count)
    }

    private static func jaccardSimilarity(_ lhs: Set<String>, _ rhs: Set<String>, shared: Int? = nil) -> Double {
        let intersection = shared ?? lhs.intersection(rhs).count
        guard intersection > 0 else { return 0 }
        return Double(intersection) / Double(lhs.count + rhs.count - intersection)
    }

    private func prune(_ memory: inout SelfLearningMemory) {
        if memory.playbooks.count > Self.maxPlaybooks {
            memory.playbooks.sort {
                ($0.successRate, $0.lastUsedISO8601) > ($1.successRate, $1.lastUsedISO8601)
            }
            memory.playbooks = Array(memory.playbooks.prefix(Self.maxPlaybooks))
        }
        if memory.uiAnchors.count > Self.maxAnchors {
            memory.uiAnchors.sort {
                ($0.confidence, $0.lastUsedISO8601) > ($1.confidence, $1.lastUsedISO8601)
            }
            memory.uiAnchors = Array(memory.uiAnchors.prefix(Self.maxAnchors))
        }
        if memory.lessons.count > Self.maxLessons {
            // Stable sorting keeps append order for ties, so the suffix retains the latest corrections.
            memory.lessons.sort {
                ($0.confidence, $0.createdAtISO8601) < ($1.confidence, $1.createdAtISO8601)
            }
            memory.lessons = Array(memory.lessons.suffix(Self.maxLessons))
        }
    }

    /// Text Zeus drew or spoke can hold facts from one document; a later run must read its own.
    static func redactShownText(_ step: String) -> String {
        guard let shown = step.prefixMatch(of: /(?i)(?:annotate\[\w+\](?: \(\d+, ?\d+\))?|say\b)/) else { return step }
        return "\(shown.output): \"<answer from the current screen>\""
    }

    private func loadUnlocked() -> SelfLearningMemory {
        guard FileManager.default.fileExists(atPath: memoryURL.path),
              let data = try? Data(contentsOf: memoryURL),
              var decoded = try? JSONDecoder().decode(SelfLearningMemory.self, from: data) else {
            return SelfLearningMemory()
        }
        // Older stores may predate these redaction rules. Preserve full-length sample goals.
        for index in decoded.lessons.indices {
            decoded.lessons[index].rule = Self.redactSecrets(decoded.lessons[index].rule)
        }
        for index in decoded.playbooks.indices {
            var book = decoded.playbooks[index]
            let publicGoal = Self.redactPrivateText(book.goalPattern, typedIn: book.steps, app: book.appName)
            // Words of a message must not live on as keywords either. Older stores also kept words of
            // earlier runs, whose text is no longer known.
            let publicSample = book.sampleGoal.map { Self.redactPrivateText($0, typedIn: book.steps, app: book.appName) }
            if decoded.version < SelfLearningMemory.currentVersion || publicGoal != book.goalPattern || publicSample != book.sampleGoal { book.keywords = [] }
            book.goalPattern = Self.redactSecrets(publicGoal)
            book.sampleGoal = publicSample
            book.steps = book.steps.map { Self.redactShownText(Self.redactSecrets($0)) }
            book.sampleGoal = book.sampleGoal.map(Self.redactSecrets)
            book.steps = Self.redactTypedText(book.steps, app: book.appName)
            let normalizedKeywords = Self.canonicalTokens(book.keywords.joined(separator: " "))
            book.keywords = (normalizedKeywords.isEmpty ? Self.canonicalTokens(book.goalPattern.replacing(Self.typedTextPlaceholder, with: " ")) : normalizedKeywords).sorted()
            decoded.playbooks[index] = book
        }
        if decoded.version < SelfLearningMemory.currentVersion {
            decoded.version = SelfLearningMemory.currentVersion
            // The old words must leave the disk too, even if nothing is ever learned again.
            // If another process changed the file meanwhile, its version stays and the next load cleans it.
            do { if try Data(contentsOf: memoryURL) == data { try saveUnlocked(decoded) } } catch {
                NSLog("Zeus could not save its cleaned learning memory: %@", error.localizedDescription)
            }
        }
        return decoded
    }

    private func saveUnlocked(_ memory: SelfLearningMemory) throws {
        let dir = memoryURL.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(memory)
        try data.write(to: memoryURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: memoryURL.path)
    }
}

extension SelfLearningStore {
    private static func scrub(_ text: String, paths: inout [String: String]) -> String {
        // Preserve spaces inside quoted filenames until the whole path can be replaced.
        let escaped = text.replacing(#/"~?/[^"\n]+"|'~?/[^'\n]+'/#) {
            $0.output.replacingOccurrences(of: " ", with: "\\ ")
        }
        let path = #/(^|[^\w/.])(~?/(?:\\ |[\w.~-])(?:\\ |[^\s"'`<>|;&(),{}])*)/#
        let result = escaped.replacing(path) { match in
            let value = String(match.2)
            let separator = String(match.1)
            if value.hasPrefix("//") || value == "/dev/null" { return separator + value }
            if let known = paths[value] { return separator + known }
            let prefix = escaped[..<match.2.startIndex].lowercased()
            let lower = value.lowercased()
            let file = lower.contains(/\.[a-z][a-z0-9]{0,5}$/)
            let base: String
            if lower.contains(/\/inputs?(?:\/|$)/) || prefix.contains(/\b(?:read|cat|from|cd|ls|source|input|copy|cp|move|mv)\s*["']?$/) {
                base = file ? "input_file" : "input_dir"
            } else if lower.contains(/\/out(?:puts?)?(?:\/|$)/)
                        || prefix.contains(/(?:>|\b(?:write|save|attach|export|output)(?:\s+(?:as|to))?)\s*["']?$/)
                        || lower.contains(/\.(?:csv|tsv|pdf|txt|json|xlsx|docx|md)$/) {
                base = "output_file"
            } else {
                base = "path"
            }
            let usedPlaceholders = Set(paths.values)
            var placeholder = "<\(base)>"
            if usedPlaceholders.contains(placeholder) {
                var index = 2
                while usedPlaceholders.contains("<\(base)_\(index)>") {
                    index += 1
                }
                placeholder = "<\(base)_\(index)>"
            }
            paths[value] = placeholder
            return separator + placeholder
        }
        return result.replacing(/(?i)(?:v\d+(?:\.\d+)+-\d+|run[-_]\d+|[\da-f]{8}-(?:[\da-f]{4}-){3}[\da-f]{12})/, with: "<id>")
    }

    private static let knownAppNames: [String] = [
        "finder", "safari", "google chrome", "chrome", "mail", "messages", "notes", "terminal",
        "iterm", "iterm2", "textedit", "calculator", "calendar", "preview", "numbers", "pages",
        "keynote", "reminders", "system settings", "music", "photos", "slack", "discord",
        "visual studio code",
    ]

    private static func firstPositiveAppMentionOffset(appName: String, in goal: String) -> Int? {
        let trimmedApp = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedApp.isEmpty else { return nil }
        let escaped = NSRegularExpression.escapedPattern(for: trimmedApp)
        guard let appRegex = try? NSRegularExpression(pattern: "\\b\(escaped)\\b", options: [.caseInsensitive]),
              let verbNegationRegex = try? NSRegularExpression(
                  pattern: #"\b(?:do\s+not|don['’]t|never|avoid|skip|without|instead\s+of|rather\s+than|no|not)\s+(?:open|opening|use|using|launch|launching|start|starting|switch(?:ing)?\s+to|run|running)\b"#,
                  options: [.caseInsensitive]
              ),
              let directNegationRegex = try? NSRegularExpression(
                  pattern: #"\b(?:no|without|not|instead\s+of|rather\s+than)\s+(?:the\s+)?(?:[A-Za-z0-9._-]+\s+(?:or|and)\s+)?$"#,
                  options: [.caseInsensitive]
              ) else {
            return nil
        }

        let boundaryRegex = try? NSRegularExpression(pattern: #"[.!?\n;,()—–]|--"#, options: [])
        let nsGoal = goal as NSString
        let fullRange = NSRange(location: 0, length: nsGoal.length)
        var clauseRanges: [NSRange] = []
        var cursor = 0
        for match in boundaryRegex?.matches(in: goal, options: [], range: fullRange) ?? [] {
            if match.range.location > cursor {
                clauseRanges.append(NSRange(location: cursor, length: match.range.location - cursor))
            }
            cursor = match.range.location + match.range.length
        }
        if cursor < nsGoal.length {
            clauseRanges.append(NSRange(location: cursor, length: nsGoal.length - cursor))
        }

        var earliestPositive: Int?
        for clauseRange in clauseRanges {
            let matches = appRegex.matches(in: goal, options: [], range: clauseRange)
            for match in matches {
                let prefixRange = NSRange(location: clauseRange.location, length: match.range.location - clauseRange.location)
                let prefixText = nsGoal.substring(with: prefixRange)
                let prefixNSRange = NSRange(location: 0, length: (prefixText as NSString).length)
                if verbNegationRegex.firstMatch(in: prefixText, options: [], range: prefixNSRange) != nil
                    || directNegationRegex.firstMatch(in: prefixText, options: [], range: prefixNSRange) != nil {
                    return nil
                }
                if earliestPositive == nil {
                    earliestPositive = match.range.location
                }
            }
        }
        return earliestPositive
    }

    private static func hasOtherKnownAppMention(excluding appName: String, in text: String) -> Bool {
        let lowerTarget = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        for other in knownAppNames where other != lowerTarget {
            let escaped = NSRegularExpression.escapedPattern(for: other)
            if let regex = try? NSRegularExpression(pattern: "\\b\(escaped)\\b", options: [.caseInsensitive]),
               regex.firstMatch(in: text, options: [], range: fullRange) != nil {
                return true
            }
        }
        return false
    }

    private static func hasInitialPositiveAppLaunchIntent(appName: String, in goal: String) -> Bool {
        guard let offset = firstPositiveAppMentionOffset(appName: appName, in: goal) else {
            return false
        }
        let prefix = (goal as NSString).substring(to: offset)
        if prefix.contains(/(?:\.\s|[!?;,\n])/) {
            return false
        }
        if prefix.contains(/(?i)\b(?:then|after|afterwards|once|before\s+opening|and\s+(?:open|launch|start|switch\s+to|use))\b/) {
            return false
        }
        if hasOtherKnownAppMention(excluding: appName, in: prefix) {
            return false
        }
        let trimmedPrefix = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedPrefix.contains(/(?i)^(?:select|click|double[- ]?click|right[- ]?click|drag|highlight|copy|cut)\b/),
           trimmedPrefix.wholeMatch(of: #/(?i)^(?:click|select)$/#) == nil {
            return false
        }
        return true
    }

    package static func writeClause(in prefix: Substring) -> Substring {
        let boundary = #/(?:[.!?](?:\s+|$)|;|\r?\n\s*\r?\n)/#
        let start = prefix.matches(of: boundary).last?.range.upperBound ?? prefix.startIndex
        return prefix[start...]
    }

    private static func removingMethodRestrictions(_ text: String) -> String {
        text.replacing(/(?i)\b(?:no|without|do\s+not|don['’]t|never|avoid|skip)\s+(?:(?:use|using|open|opening|launch|launching)\s+)?(?:the\s+)?(?:terminal|shell(?:\s+commands?)?)\b/, with: " ")
            .replacing(/(?i)\bwithout\s+(?:using|opening|launching|running|accessing)\s+(?:(?:the|a|an)\s+)?(?!textedit\b)[\w-]+(?=\s*(?:$|[.,]|\bplease\b|\b(?:write|save|create|make)\b))/, with: " ")
    }

    package static func negatesWrite(before prefix: Substring) -> Bool {
        let clause = removingMethodRestrictions(String(writeClause(in: prefix))).lowercased()
        // Treat "do not, no matter what," as one negation, including the parenthetical.
        let negation = /\b(?:no|not|never|avoid|skip|without|cannot|[a-z]+n['’]t)\b(?:\s*,[^,]+,)?/
        guard let last = clause.matches(of: negation).last else { return false }
        let tail = clause[last.range.upperBound...]
        // A completed prohibition can end a line. "Do not\nwrite" is still a single instruction.
        let remainder = tail.trimmingCharacters(in: .whitespacesAndNewlines)
        if tail.contains(/\b(?:modify|change|alter|edit|touch|delete|overwrite)\h+\S+[^\r\n]*\R\s*(?:please\s*)?$/),
           !remainder.contains(/\b(?:or|nor|to|and)$/) { return false }
        if remainder.contains(/^[^,]+,|\b(?:but|instead|however|then)\b/) { return false }

        // "Do not touch the original and write" differs from "never try and write".
        return !remainder.contains(/\b(?:modify|change|alter|edit|touch|delete|overwrite)\s+\S+.*\s+and\b/)
    }

    // Learning can run after the directory disappears. The live planner also validates the path on disk.
    package static func textEditCreationPath(in goal: String, requireExplicitCreation: Bool = false) -> String? {
        guard !requireExplicitCreation || goal.contains(/(?i)\btextedit\b/) else { return nil }
        // A direct write names a destination but never authorizes a new TextEdit document.
        let request = #/(?i)\b(?:(?:create|make)\s+a\s+new\s+(?:(?:plain[ -])?text\s+)?file\s+at|(write|save)(?:\s+to)?)\s+(?:"(/[^"\n]+\.txt)"|'(/[^'\n]+\.txt)'|(/[^\s]+\.txt)(?=[.,;!?\s]|$))/#
        guard let match = goal.firstMatch(of: request),
              let path = match.2 ?? match.3 ?? match.4 else { return nil }
        let directWrite = match.1 != nil
        guard !directWrite || !requireExplicitCreation else { return nil }
        let prefix = goal[..<match.range.lowerBound]
        let suffix = goal[match.range.upperBound...]
        let intent = (removingMethodRestrictions(String(prefix)) + " " + removingMethodRestrictions(String(suffix)))
            .replacing(/(?i)\b(?:do\s+not|don['’]t|never)\s+(?:modify|edit|overwrite)\s+(?:the\s+)?original(?:\s+file)?\h*\R/, with: " ")
        guard !negatesWrite(before: prefix),
              !intent.contains("/"),
              !intent.contains(/(?i)\b[\w-]+\.[a-z][a-z0-9]{0,9}\b/),
              !intent.contains(/(?i)\b(?:from|based\s+on|clipboard|copied|pasted|selected\s+text|web\s*pages?|browsers?|emails?|messages?)\b/),
              // An app may be absent from knownAppNames. Require an unambiguous TextEdit target.
              !intent.contains(/(?i)\b(?:use|using|open|launch|activate|start|run|switch\s+to|via|in)\b(?!\s+(?:textedit|plain[ -]text|utf-?8)\b)\s+[\w"'“]/),
              !intent.contains(/(?i:\b(?:with|textedit\s+(?:and|or))\s+)(?!(?i:textedit)\b)[A-Z]/),
              !hasOtherKnownAppMention(excluding: "TextEdit", in: intent),
              !intent.contains(/(?i)\b(?:mail|email|draft|attach|read|input|source|existing|current|edit|modify|update|append|overwrite|replace|convert|inspect|review|summari[sz]e)\b/) else { return nil }
        if directWrite && !intent.contains(/(?i)\btextedit\b/) { return String(path) }
        guard intent.contains(/(?i)(?:^|\b(?:use|using|in|with|open|activate|launch|via)\s+)textedit\b/),
              firstPositiveAppMentionOffset(appName: "TextEdit", in: intent) != nil else { return nil }
        return String(path)
    }

    private static func scrubbedFilename(_ path: String) -> String {
        var paths: [String: String] = [:]
        return scrub((path as NSString).lastPathComponent, paths: &paths)
    }

    private static func shouldPreserveTextEditSave(_ existing: LearnedPlaybook, over incoming: LearnedPlaybook) -> Bool {
        func filename(_ book: LearnedPlaybook) -> String? {
            guard Set(book.appBundleIDs) == ["com.apple.TextEdit"], let goal = book.sampleGoal,
                  let path = textEditCreationPath(in: goal, requireExplicitCreation: true) else { return nil }
            return scrubbedFilename(path)
        }
        guard let original = filename(existing), let replacement = filename(incoming) else { return false }
        return textEditSaveSteps(existing.steps, filename: original)?.submitted == true
            && textEditSaveSteps(incoming.steps, filename: replacement)?.submitted != true
    }

    private static let computedOutput = "write computed output to <output_file>"

    // Select the actual ordered save sequence before applying the generic ten-step limit.
    private static func textEditSaveSteps(_ steps: [String], filename: String) -> (steps: [String], submitted: Bool)? {
        guard let new = steps.firstIndex(of: "hotkey cmd+n"),
              let save = steps[new...].firstIndex(of: "hotkey cmd+s"),
              let body = steps[new..<save].firstIndex(where: { $0 == computedOutput || $0.contains(/^(?:type|paste) ".+"/) }),
              let go = steps[save...].lastIndex(of: "hotkey cmd+shift+g"),
              let folder = steps[go...].firstIndex(of: #"type "<output_dir>" + Enter"#),
              let name = steps[folder...].firstIndex(where: { step in
                  guard let typed = step.wholeMatch(of: /type "([^"]+\.txt)"(?: \+ Enter)?/.ignoresCase()) else { return false }
                  return typed.1 == filename
              }) else { return nil }
        var keep = [new]
        if let plain = steps[new..<body].firstIndex(of: "hotkey cmd+shift+t") { keep.append(plain) }
        keep += body...save
        // A click or Tab can determine which field receives the folder or filename.
        keep += go...name
        var submitted = steps[name].hasSuffix(" + Enter")
        if !submitted, name + 1 < steps.count {
            let next = steps[name + 1]
            submitted = next.contains(#/(?i)^(?:click @?"save"|hotkey (?:enter|return))$/#)
            // Retain the observed indexed click in the trace, never as proof of submission.
            if submitted || next.contains(/^click #\d+$/) { keep.append(name + 1) }
        }
        if keep.count < 10,
           let launch = steps[..<new].lastIndex(where: { $0.contains(/(?i)^(?:open|launch) app "?textedit"?$/) }) {
            keep.insert(launch, at: 0)
        }
        return (keep.map { steps[$0] }, submitted)
    }

    /// Text typed into an app is the person's content (a message, a note), not part of how the task is
    /// done. Kept: what goes into a terminal or Calculator, placeholders and file names.
    static func redactTypedText(_ steps: [String], app: String) -> [String] { separateTypedText(steps, app: app).steps }

    /// The same text is often spelled out in the goal, so it is taken out there as well. Single words stay:
    /// they name things ("Settings") rather than say them.
    static func redactPrivateText(_ goal: String, typedIn steps: [String], app: String) -> String {
        separateTypedText(steps, app: app).removed.filter { $0.contains(where: { $0.isWhitespace || $0.isNumber || $0 == "@" }) }
            .sorted { $0.count > $1.count }
            .reduce(goal) { goal, text in
                // Steps show long text cut off with "…"; where it ends in the goal is unknown, so the rest goes too.
                let isCut = text.hasSuffix("…")
                let words = (isCut ? String(text.dropLast()) : text).split(whereSeparator: \.isWhitespace)
                    .map { NSRegularExpression.escapedPattern(for: String($0)) }
                guard !words.isEmpty else { return goal }
                return goal.replacingOccurrences(
                    of: "(?i)" + words.joined(separator: "\\s+") + (isCut ? "[\\s\\S]*" : ""),
                    with: typedTextPlaceholder, options: .regularExpression
                )
            }
    }

    /// True when text to be typed still holds a stand-in from a remembered example.
    public static func hasUnfilledPlaceholder(_ action: DesktopAction) -> Bool {
        let text: String
        switch action {
        case let .typeText(typed, _): text = typed
        case let .paste(pasted): text = pasted
        case let .page(command): text = command.value ?? ""
        case let .mac(command): text = command.fields.values.joined(separator: "\n")
        case let .orchestrate(command): text = command.target + "\n" + (command.input ?? "")
        default: return false
        }
        // Real XML can use the same names, but closes each of them.
        return wholeTextPlaceholders.contains(where: text.contains)
            || text.matches(of: /<((?:(?:input|output)_(?:dir|file)|path)(?:_[0-9]+)?|id)>/).contains {
                text.ranges(of: "<\($0.1)>").count > text.ranges(of: "</\($0.1)>").count
            }
    }

    private static let wholeTextPlaceholders = [
        typedTextPlaceholder, "<answer from the current screen>", "<expression using digits and + - * />",
    ]

    private static func separateTypedText(_ steps: [String], app startApp: String) -> (steps: [String], removed: [String]) {
        var app = startApp.lowercased()
        var removed: [String] = []
        let kept = steps.map { step in
            if let opened = step.wholeMatch(of: #/(?i)(?:open|launch)\s+app\s+"?([^"]+)"?/#) {
                app = opened.1.lowercased()
                return step
            }
            if step.contains(/(?i)^(?:open\s+url\b|spotlight\b|hotkey\s+cmd\+(?:shift\+)?tab$)/) { app = "" }
            guard !["terminal", "iterm", "iterm2", "calculator"].contains(app),
                  let typed = step.wholeMatch(of: #/(?is)(type|paste)\s+"(.*)"(\s*\+\s*(?:Enter|Return))?/#) else { return step }
            let text = typed.2.trimmingCharacters(in: .whitespacesAndNewlines)
            let isPath = text.wholeMatch(of: /(?:~|\.)?\/\S*/) != nil
            let isPlaceholder = wholeTextPlaceholders.contains(text)
                || text.wholeMatch(of: /[^\s<>]*<(?:input|output)_(?:dir|file)(?:_[0-9]+)?>[^\s<>]*/) != nil
            let isFileName = text.wholeMatch(of: /[^\s@]+(?: [^\s@]+){0,3}\.[A-Za-z][A-Za-z0-9]{1,4}/) != nil && !text.contains("://")
            if text.isEmpty || isPath || isPlaceholder || isFileName { return step }
            removed.append(text)
            return "\(typed.1) \"\(typedTextPlaceholder)\"\(typed.3 ?? "")"
        }
        return (kept, removed)
    }

    static let typedTextPlaceholder = "<text for this task>"

    public static func distillPlaybookTemplate(goal: String, steps: [String]) -> (goalPattern: String, steps: [String]) {
        var paths: [String: String] = [:]
        let creationPath = textEditCreationPath(in: goal, requireExplicitCreation: true)
        var goalText = goal
        if let creationPath {
            let folder = (creationPath as NSString).deletingLastPathComponent
            paths[folder.replacing(" ", with: "\\ ")] = "<output_dir>"
            paths[creationPath.replacing(" ", with: "\\ ")] = "<output_file>"
            goalText = goal.replacing(creationPath, with: "<output_file>")
        }
        let pattern = sanitizeText(scrub(goalText, paths: &paths))
        let semantic = steps.contains { $0.contains(/(?i)^(?:open |hotkey |type |paste |click [#@"])/) }
        var result: [String] = []
        var previousDiscovery = false
        var previousExploratory = false
        var activeApp = goal.contains(/(?i)\btextedit\b/)
            && !steps.contains(where: { $0.contains(/(?i)^(?:open|launch)\s+app\b/) }) ? "textedit" : ""
        var fallback: String?
        var inNewTextEditDocument = false
        var targetingSaveFields = false
        for raw in steps {
            var step = sanitizeText(scrub(raw, paths: &paths))
            guard !step.isEmpty else { continue }
            step = redactShownText(step)
            if step.contains(/(?i)^(?:wait|inspect|zoom inspect|scroll|glide scroll)\b/) {
                fallback = step
                continue
            }
            if semantic && !targetingSaveFields && step.contains(/(?i)^(?:\d+x\s+)?(?:(?:double|triple|left|right)[ -]?)?click\s*(?:\(|box\[)\d/) { continue }
            if let match = step.wholeMatch(of: #/(?i)^(?:open|launch)\s+app\s+"?([^"]+)"?$/#) {
                activeApp = match.1.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            } else if step.contains(/(?i)^open\s+url\b/)
                        || step.contains(/(?i)\bopen\s+-a\s+/)
                        || step.contains(/(?i)^(?:spotlight|space_left|space_right|open_notification_center)\b/)
                        || step.contains(/(?i)^hotkey\s+(?:cmd\+tab|cmd\+shift\+tab|cmd\+space|ctrl\+left|ctrl\+right|cmd\+h|cmd\+q|cmd\+w)$/) {
                activeApp = ""
            }
            // Typed summaries can be clipped before the redirect or heredoc terminator.
            let literalRows = raw.contains(/^(?:type|paste)\s+["']?[^,\n]+,[^,\n]+,[^,\n]*\d/)
            let hasOutputRedirect = raw.replacing(#/\b2>\s*/dev/null(?=\s|[;"']|$)/#, with: "").contains(/(?:>>?\s*\S|\|\s*tee\b)/)
            let shellWrite = (raw.contains(/\bprintf\b/) && (hasOutputRedirect || raw.contains(",") || raw.contains(/\bmkdir\b/)))
                || (raw.contains(/\becho\b/) && (hasOutputRedirect || (raw.count > 80 && !raw.contains(/\b(?:for|cat|ls|head|tail|find|grep|awk)\b/))))
            if activeApp != "textedit" {
                inNewTextEditDocument = false
                targetingSaveFields = false
            }
            let documentText = inNewTextEditDocument && step.contains(/^(?:type|paste) "/)
            let shellSnippet = shellWrite || raw.contains(/\bcat\b.*<</)
            if shellSnippet ? !documentText : literalRows {
                step = computedOutput
            }
            // Drop ephemeral indexed click only right after opening TextEdit before its initial Cmd+N.
            let priorBeforeClick = result.count >= 2 ? result[result.count - 2] : nil
            if activeApp == "textedit",
               step.contains(/(?i)^hotkey\s+cmd\+n$/),
               result.last?.contains(/(?i)^click\s+#\d+$/) == true,
               priorBeforeClick?.contains(/(?i)^(?:open|launch)\s+app\s+"?textedit"?$/) == true {
                result.removeLast()
            }
            // Drop redundant Cmd+A only in known empty text fields (TextEdit/Notes Cmd+N, TextEdit Cmd+N->Cmd+Shift+T).
            if step.contains(/(?i)^hotkey\s+cmd\+a$/), let last = result.last {
                let prev = result.count >= 2 ? result[result.count - 2] : ""
                let afterNewPlainText = activeApp == "textedit"
                    && last.contains(/(?i)^hotkey\s+cmd\+shift\+t$/)
                    && prev.contains(/(?i)^hotkey\s+cmd\+n$/)
                let afterNewEmptyDoc = (activeApp == "textedit" || activeApp == "notes")
                    && last.contains(/(?i)^hotkey\s+cmd\+n$/)
                if afterNewPlainText || afterNewEmptyDoc {
                    continue
                }
            }
            if step == "hotkey cmd+n" {
                inNewTextEditDocument = activeApp == "textedit"
                targetingSaveFields = false
            }
            if step == "hotkey cmd+s" {
                targetingSaveFields = creationPath != nil && inNewTextEditDocument
                inNewTextEditDocument = false
            }
            // Fold `type "..."` + `hotkey enter`/`return` into `type "..." + Enter` (except TextEdit document bodies).
            if step.contains(/(?i)^hotkey\s+(?:enter|return)$/),
               let last = result.last,
               last.hasPrefix("type \""),
               last.hasSuffix("\""),
               last.count <= 160,
               last != computedOutput {
                let beforeType = result.count >= 2 ? result[result.count - 2] : ""
                let isDocumentBody = beforeType.contains(/(?i)^hotkey\s+cmd\+(?:n|shift\+t)$/)
                if !inNewTextEditDocument && !isDocumentBody {
                    result[result.count - 1] = "\(last) + Enter"
                    continue
                }
            }
            let command = normalizeDiscoveryCommand(step)
            let readLoop = command.contains(/^for\b/) && command.contains(/\b(?:cat|head|tail|grep|sed|awk|tr|ls|file)\b/)
            let discovery = activeApp != "textedit" && !inNewTextEditDocument
                && (readLoop || command.contains(/^(?:cd|ls|cat|head|tail|find|pwd|wc|file|grep|sed|awk|tr)\b/))
                && !hasOutputRedirect && !raw.contains(/\b(?:open|printf|cp|mv|mkdir)\b/)
            let exploratory = discovery && command.contains(/\*|;|&&|\b(?:for|ls|file)\s|\|\s*head\b/)
            if discovery, previousDiscovery, let prev = result.last,
               (exploratory && previousExploratory && isSubsumedExploratoryDiscovery(previous: prev, current: step))
               || isRedundantDiscoveryRetry(previous: prev, current: step) {
                result.removeLast()
            }
            if inNewTextEditDocument || targetingSaveFields || result.last != step { result.append(step) }
            if targetingSaveFields && step.contains(/^(?:type|paste) "[^"]+\.txt"/.ignoresCase()) {
                targetingSaveFields = false
            }
            previousDiscovery = discovery
            previousExploratory = exploratory
        }
        if result.isEmpty, let fallback { result.append(fallback) }
        // Drop a leading ephemeral indexed click right before opening the app named in the goal
        // so FastCommandRouter.matchVerifiedPlaybookLaunch stays eligible.
        if result.count >= 2,
           result[0].contains(/(?i)^click\s+#\d+$/),
           let openMatch = result[1].wholeMatch(of: #/(?i)^(?:open|launch)\s+app\s+"?([^"]+)"?$/#) {
            let openedApp = openMatch.1.trimmingCharacters(in: .whitespacesAndNewlines)
            if !openedApp.isEmpty && hasInitialPositiveAppLaunchIntent(appName: openedApp, in: goal) {
                result.removeFirst()
            }
        }
        if let creationPath, let new = result.firstIndex(of: "hotkey cmd+n"),
           !result.contains(where: { $0.contains(/(?i)^(?:open|launch) app\s/) && !$0.contains(/(?i) "?textedit"?$/) }) {
            // The initial Open panel is never a destination for an output-only goal.
            if let go = result[..<new].firstIndex(of: "hotkey cmd+shift+g") {
                result.removeSubrange(go..<new)
            }
            result.removeAll { $0 == "hotkey cmd+opt+w" }
            if let save = textEditSaveSteps(result, filename: scrubbedFilename(creationPath)) {
                // Never learn a partial document just to fit the step budget.
                return (pattern, save.steps.count <= 10 ? save.steps : [])
            }
        }
        // Collapse ephemeral Calculator arithmetic click runs and typed arithmetic expressions only while Calculator is active.
        let expressionLabels: Set<String> = [
            "0", "1", "2", "3", "4", "5", "6", "7", "8", "9",
            ".", "+", "-", "−", "*", "×", "/", "÷", "=", "%", "(", ")",
            "add", "plus", "subtract", "minus", "multiply", "times", "divide",
            "equals", "equal", "decimal", "point", "percent", "negate", "plus/minus", "±",
        ]
        func isCalculatorExpressionClick(_ step: String) -> Bool {
            if step.contains(/(?i)^click\s+(?:#\d+|\(\d+,\s*\d+\))$/) {
                return true
            }
            if let match = step.wholeMatch(of: #/(?i)^click\s+@?"([^"]+)"$/#) {
                let label = match.1.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return expressionLabels.contains(label)
            }
            return false
        }
        func isCalculatorArithmeticType(_ step: String) -> Bool {
            guard let match = step.wholeMatch(of: #/(?i)^type\s+"([^"]+)"(?:\s*\+\s*(?:enter|return))?$/#) else {
                return false
            }
            let inner = String(match.1).trimmingCharacters(in: CharacterSet(charactersIn: "= "))
            if inner.wholeMatch(of: #/^\d{4}-\d{2}-\d{2}$/#) != nil
                || inner.wholeMatch(of: #/^\d{1,4}/\d{1,2}/\d{2,4}$/#) != nil
                || inner.wholeMatch(of: #/^\d+(?:/\d+){2,}$/#) != nil
                || inner.wholeMatch(of: #/^\d{3,4}(?:-\d{3,4}){1,2}$/#) != nil {
                return false
            }
            return inner.wholeMatch(of: #/^-?\d+(?:\.\d+)?(?:\s*[+\-−*×/÷%]\s*-?\d+(?:\.\d+)?)+$/#) != nil
        }
        let hasExplicitCalcOpen = result.contains {
            $0.contains(/(?i)^(?:open|launch)\s+app\s+"?calculator"?$/)
                || $0.contains(/(?i)\bopen\s+-a\s+"?calculator"?\b/)
        }
        let hasExplicitAppOpen = result.contains {
            $0.contains(/(?i)^(?:open|launch)\s+app\b/) || $0.contains(/(?i)\bopen\s+-a\s+/)
        }
        var inCalculatorApp = !hasExplicitCalcOpen
            && hasInitialPositiveAppLaunchIntent(appName: "Calculator", in: goal)
        var hasConfirmedCalculatorApp = !hasExplicitAppOpen
            && hasInitialPositiveAppLaunchIntent(appName: "Calculator", in: goal)
            && !hasOtherKnownAppMention(excluding: "Calculator", in: goal)
        var compacted: [String] = []
        var idx = 0
        while idx < result.count {
            let step = result[idx]
            if let match = step.wholeMatch(of: #/(?i)^(?:open|launch)\s+app\s+"?([^"]+)"?$/#) {
                let isCalc = match.1.trimmingCharacters(in: .whitespacesAndNewlines)
                    .caseInsensitiveCompare("calculator") == .orderedSame
                inCalculatorApp = isCalc
                hasConfirmedCalculatorApp = isCalc
                compacted.append(step)
                idx += 1
                continue
            }
            if step.contains(/(?i)\bopen\s+-a\s+/) {
                let isCalc = step.contains(/(?i)\bopen\s+-a\s+"?calculator"?\b/)
                inCalculatorApp = isCalc
                hasConfirmedCalculatorApp = isCalc
                compacted.append(step)
                idx += 1
                continue
            }
            if step.contains(/(?i)^open\s+url\b/)
                || step.contains(/(?i)^(?:spotlight|space_left|space_right|open_notification_center)\b/)
                || step.contains(/(?i)^hotkey\s+(?:cmd\+tab|cmd\+shift\+tab|cmd\+space|ctrl\+left|ctrl\+right|cmd\+h|cmd\+q|cmd\+w)$/) {
                inCalculatorApp = false
                hasConfirmedCalculatorApp = false
                compacted.append(step)
                idx += 1
                continue
            }
            if inCalculatorApp && hasConfirmedCalculatorApp, isCalculatorArithmeticType(step) {
                let alreadySubmitted = step.contains(/(?i)(?:\+\s*(?:enter|return)|=\s*")$/)
                var end = idx + 1
                if !alreadySubmitted, end < result.count {
                    let next = result[end]
                    let isExplicitSubmit = next.contains(/(?i)^hotkey\s+(?:enter|return)$/)
                        || next.contains(/(?i)^click\s+@?"(?:=|equals?)"$/)
                    if isExplicitSubmit {
                        end += 1
                    }
                }
                compacted.append(#"type "<expression using digits and + - * />" + Enter"#)
                idx = end
                continue
            }
            if inCalculatorApp, isCalculatorExpressionClick(step) {
                var end = idx + 1
                while end < result.count, isCalculatorExpressionClick(result[end]) {
                    end += 1
                }
                if end - idx >= 2 {
                    let hasIndexedOrCoordClick = result[idx..<end].contains { !$0.contains(#/(?i)^click\s+@?"/#) }
                    let alreadyReset = compacted.last?.contains(
                        /(?i)^(?:hotkey\s+escape|click\s+@?"(?:clear|all\s+clear|ac|c|ce|clear\s+entry)")$/
                    ) == true
                    if hasIndexedOrCoordClick && !alreadyReset {
                        compacted.append("hotkey escape")
                    }
                    let keyboardStep = #"type "<expression using digits and + - * />" + Enter"#
                    if compacted.last != keyboardStep {
                        compacted.append(keyboardStep)
                    }
                    idx = end
                    continue
                }
            }
            compacted.append(step)
            idx += 1
        }
        result = compacted
        if result.contains("hotkey cmd+s") {
            while let tail = result.last, tail.contains(/^(?:hotkey (?:escape|cmd\+y)|right-click #\d+)$/) {
                result.removeLast()
            }
        }
        var milestones = Set<Int>()
        var lastDiscovery: Int?
        for (index, step) in result.enumerated() {
            let command = normalizeDiscoveryCommand(step)
            let readLoop = command.contains(/^for\b/) && command.contains(/\b(?:cat|head|tail|grep|sed|awk|tr|ls|file)\b/)
            let withoutPlaceholders = step.replacing(
                #/<(?:input_dir|input_file|output_dir|output_file|path|id)(?:_\d+)?>/#,
                with: "PATH"
            )
            let hasOutputRedirect = withoutPlaceholders
                .replacing(#/\b2>\s*/dev/null(?=\s|[;"']|$)/#, with: "")
                .contains(/(?:>>?\s*\S|\|\s*tee\b)/)
            let discovery = (readLoop || command.contains(/^(?:cd|ls|cat|head|tail|find|pwd|wc|file|grep|sed|awk|tr)\b/))
                && !hasOutputRedirect && !step.contains(/\b(?:open|printf|cp|mv|mkdir)\b/)
            if discovery { lastDiscovery = index }
            if hasOutputRedirect || step.contains(/^(?:open app |write computed output |hotkey cmd\+(?:s|shift\+a)$)/)
                || command.contains(/\bopen\s+-a\s|^(?:cp|mv|tee)\s/) {
                milestones.insert(index)
            }
        }
        if let lastDiscovery { milestones.insert(lastDiscovery) }
        // Keep the original order, reserving slots for transitions, writes and the final read.
        if result.count > 10 {
            let extras = result.indices.filter { !milestones.contains($0) }.prefix(max(0, 10 - milestones.count))
            result = milestones.union(extras).sorted().prefix(10).map { result[$0] }
        }
        return (pattern, result)
    }

    private static let synonyms: [String: String] = {
        let groups = [
            "missing absent omitted", "supplier vendor payables payable", "flag mark highlight report", "amount total sum result answer value",
            "add compute calculate arithmetic plus evaluate",
            "show display screen visible",
            "leave keep",
            "finish complete end done",
            "open launch start",
            "find search lookup locate",
            "rename title name",
            "sort order arrange",
            "convert transform format",
            "modify change alter edit",
            "check inspect examine review read",
            "invoice bill", "reconcile reconciling reconciled compare comparing compared audit match matching matched",
            "ledger sheet register accounting", "email mail draft message unsent", "attach attachment attached attaching",
            "note document memo file", "write writing save saving saved export create creating generate prepare preparing",
            "folder directory directories", "duplicate repeated copy copies", "exception discrepancy discrepancies mismatch mismatches variance",
        ]
        var table: [String: String] = [:]
        for group in groups {
            let words = group.components(separatedBy: " ")
            for word in words { table[word] = words[0] }
        }
        return table
    }()

    private static func normalizeDiscoveryCommand(_ step: String) -> String {
        var text = step.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = text.range(of: #"^(?:type|paste)\s+"#, options: [.regularExpression, .caseInsensitive]) {
            text.removeSubrange(range)
        }
        if let range = text.range(of: #"\s*\+\s*Enter$"#, options: [.regularExpression, .caseInsensitive]) {
            text.removeSubrange(range)
        }
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"'").union(.whitespaces))
        if let range = text.range(of: #"^clear\s*;\s*"#, options: [.regularExpression, .caseInsensitive]) {
            text.removeSubrange(range)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func cdTargetPrefix(_ command: String) -> (dir: String, hasTrailingCommand: Bool)? {
        guard let match = command.wholeMatch(of: #/(?i)cd\s+(\S+)(?:\s*(?:&&|;)\s*(.+))?/#) else {
            return nil
        }
        return (String(match.1), match.2 != nil)
    }

    private static func isSubsumedExploratoryDiscovery(previous: String, current: String) -> Bool {
        let prev = normalizeDiscoveryCommand(previous)
        let curr = normalizeDiscoveryCommand(current)
        if cdTargetPrefix(prev) != nil { return false }
        func targets(_ command: String) -> Set<String> {
            let parts = command.components(separatedBy: CharacterSet(charactersIn: " \t\n;&|\"'"))
            return Set(parts.compactMap { raw in
                let token = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                guard !token.isEmpty,
                      !token.hasPrefix("-"),
                      !token.hasPrefix("$"),
                      !token.contains("{"),
                      !token.contains("}"),
                      token != ".",
                      token != "..",
                      token != "/dev/null",
                      token != "2>/dev/null" else {
                    return nil
                }
                let isTarget = token.contains("/") || token.contains("*") || token.contains("<")
                    || token.contains(/\.[a-zA-Z0-9]{1,5}$/)
                return isTarget ? token : nil
            })
        }
        let prevTargets = targets(prev)
        let currTargets = targets(curr)
        if prevTargets.isEmpty { return true }
        if prevTargets.isSubset(of: currTargets) { return true }
        let pureListing = prev.contains(/^(?:ls|find|file)\b/)
            && !prev.contains(/\b(?:cat|head|tail|grep|sed|awk|for)\b/)
        if pureListing && !currTargets.isEmpty {
            return prevTargets.allSatisfy { p in
                let prefix = p.hasSuffix("/") ? p : p + "/"
                return currTargets.contains { $0 == p || $0.hasPrefix(prefix) }
            }
        }
        return false
    }

    private static func isRedundantDiscoveryRetry(previous: String, current: String) -> Bool {
        let prev = normalizeDiscoveryCommand(previous)
        let curr = normalizeDiscoveryCommand(current)
        if let prevCD = cdTargetPrefix(prev) {
            if let currCD = cdTargetPrefix(curr), prevCD.dir == currCD.dir {
                return true
            }
            if !prevCD.hasTrailingCommand {
                return false
            }
        }
        func discoveryTokens(_ command: String) -> Set<String> {
            let ignored: Set<String> = ["type", "paste", "enter", "clear", "la", "l", "a"]
            return Set(
                command.lowercased()
                    .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._/<>-")).inverted)
                    .filter { !$0.isEmpty && !ignored.contains($0) && !$0.hasPrefix("-") }
            )
        }
        func fileArgs(_ tokens: Set<String>) -> Set<String> {
            tokens.filter { $0 != "." && $0 != ".." && ($0.contains(".") || $0.contains("/") || $0.contains("<")) }
        }
        let prevTokens = discoveryTokens(prev)
        let currTokens = discoveryTokens(curr)
        guard !prevTokens.isEmpty, !currTokens.isEmpty else { return false }
        let prevFiles = fileArgs(prevTokens)
        let currFiles = fileArgs(currTokens)
        if !prevFiles.isEmpty && !currFiles.isEmpty && prevFiles != currFiles && !prevFiles.isSubset(of: currFiles) {
            return false
        }
        return prevTokens.isSubset(of: currTokens) || jaccardSimilarity(prevTokens, currTokens) >= 0.60
    }

    private static let grammaticalFiller: Set<String> = [
        "against", "all", "also", "any", "are", "as", "be", "both", "but", "can", "do", "does",
        "each", "every", "has", "have", "if", "its", "just", "more", "must", "no", "not", "one",
        "only", "other", "per", "same", "should", "than", "that", "then", "there", "these", "they",
        "use", "using", "when", "where", "which", "whose", "will", "without", "you", "your",
    ]

    public static func canonicalTokens(_ text: String) -> Set<String> {
        var paths: [String: String] = [:]
        let clean = scrub(redactSecrets(text), paths: &paths)
            .replacing(/<(?:input_dir|input_file|output_dir|output_file|path|id)(?:_\d+)?>|\[REDACTED\]/, with: " ")
        return Set(tokenize(clean).compactMap { token in
            guard !grammaticalFiller.contains(token), token.contains(where: \.isLetter) else { return nil }
            if let word = synonyms[token] { return word }
            let singular = token.count > 3 && token.hasSuffix("s") && !token.hasSuffix("ss")
                ? String(token.dropLast()) : token
            if let word = synonyms[singular] { return word }
            var stem: String
            if singular.count > 5 && singular.hasSuffix("ing") {
                stem = String(singular.dropLast(3))
            } else if singular.count > 4 && singular.hasSuffix("ed") {
                stem = String(singular.dropLast(2))
            } else {
                return singular
            }
            if stem.count >= 4, let last = stem.last, "bdgmnpt".contains(last), stem.dropLast().last == last {
                stem.removeLast()
            }
            return synonyms[stem] ?? synonyms[stem + "e"] ?? stem
        })
    }
}
