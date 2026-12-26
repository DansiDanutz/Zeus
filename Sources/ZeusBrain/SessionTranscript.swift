import Foundation
import ZeusCore

public struct TranscriptStep: Codable, Sendable, Equatable {
    public let step: Int
    public let timestamp: String
    public let actionSummary: String
    public let risk: String
    public let verdict: String
    public let logicalX: Double?
    public let logicalY: Double?
    public let frameChanged: Bool
    public let latencyMs: Int
    public let steeringDirectives: [String]
    /// Relative filename (inside `<sessionID>-frames/`) of the real screenshot
    /// captured for this step, when one was recorded.
    public var frameFile: String?

    public init(
        step: Int,
        timestamp: String = SessionTranscript.iso8601String(from: Date()),
        actionSummary: String,
        risk: String,
        verdict: String,
        logicalX: Double? = nil,
        logicalY: Double? = nil,
        frameChanged: Bool = false,
        latencyMs: Int = 0,
        steeringDirectives: [String] = [],
        frameFile: String? = nil
    ) {
        self.step = step
        self.timestamp = timestamp
        self.actionSummary = SessionTranscript.sanitize(actionSummary)
        self.risk = risk
        self.verdict = verdict
        self.logicalX = logicalX
        self.logicalY = logicalY
        self.frameChanged = frameChanged
        self.latencyMs = max(0, latencyMs)
        self.steeringDirectives = steeringDirectives.map { SessionTranscript.sanitize($0) }
        self.frameFile = frameFile
    }
}

/// One stretch of a session during which execution was paused. `resumedAt` is
/// nil when the session ended without being resumed.
public struct SessionPause: Codable, Sendable, Equatable {
    public let pausedAt: String
    public let resumedAt: String?
    public let reason: String

    public init(pausedAt: String = SessionTranscript.iso8601String(from: Date()),
                resumedAt: String? = nil, reason: String) {
        self.pausedAt = pausedAt
        self.resumedAt = resumedAt
        self.reason = SessionTranscript.sanitize(reason)
    }

    func closed(at date: Date = Date()) -> SessionPause {
        SessionPause(pausedAt: pausedAt, resumedAt: SessionTranscript.iso8601String(from: date), reason: reason)
    }
}

public struct SessionTranscript: Codable, Sendable, Equatable {
    public static let maxRetainedFiles: Int = 30

    public static var defaultDirectory: URL {
        ZeusPaths.appSupportDirectory.appendingPathComponent("sessions", isDirectory: true)
    }

    public let sessionID: String
    public let goal: String
    public let provider: ProviderKind
    public let model: String
    public let interactionMode: InteractionMode
    public let reviewMode: ReviewMode
    public let matchedWorkflowID: String?
    public let matchedWorkflowName: String?
    public let startedAt: String
    public var endedAt: String?
    public var outcome: String
    public var finalSummary: String?
    public var cleanupSummary: String?
    public var steps: [TranscriptStep]
    public var latencyTraces: [LatencyTrace]
    public var pauses: [SessionPause] = []
    public var totalInputTokens: Int
    public var totalCachedTokens: Int
    public var totalOutputTokens: Int

    public init(
        sessionID: String,
        goal: String,
        provider: ProviderKind,
        model: String,
        interactionMode: InteractionMode,
        reviewMode: ReviewMode,
        matchedWorkflowID: String? = nil,
        matchedWorkflowName: String? = nil,
        startedAt: String = SessionTranscript.iso8601String(from: Date()),
        endedAt: String? = nil,
        outcome: String = "running",
        finalSummary: String? = nil,
        cleanupSummary: String? = nil,
        steps: [TranscriptStep] = [],
        latencyTraces: [LatencyTrace] = [],
        totalInputTokens: Int = 0,
        totalCachedTokens: Int = 0,
        totalOutputTokens: Int = 0
    ) {
        self.sessionID = Self.sanitizedIdentifier(sessionID)
        self.goal = Self.sanitize(goal)
        self.provider = provider
        self.model = Self.sanitize(model)
        self.interactionMode = interactionMode
        self.reviewMode = reviewMode
        self.matchedWorkflowID = matchedWorkflowID.map { Self.sanitize($0) }
        self.matchedWorkflowName = matchedWorkflowName.map { Self.sanitize($0) }
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.outcome = outcome
        self.finalSummary = finalSummary.map { Self.sanitize($0) }
        self.cleanupSummary = cleanupSummary.map { Self.sanitize($0) }
        self.steps = steps
        self.latencyTraces = latencyTraces
        self.totalInputTokens = max(0, totalInputTokens)
        self.totalCachedTokens = max(0, totalCachedTokens)
        self.totalOutputTokens = max(0, totalOutputTokens)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try c.decode(String.self, forKey: .sessionID)
        goal = try c.decode(String.self, forKey: .goal)
        provider = try c.decode(ProviderKind.self, forKey: .provider)
        model = try c.decode(String.self, forKey: .model)
        interactionMode = try c.decode(InteractionMode.self, forKey: .interactionMode)
        reviewMode = try c.decode(ReviewMode.self, forKey: .reviewMode)
        matchedWorkflowID = try c.decodeIfPresent(String.self, forKey: .matchedWorkflowID).map { Self.sanitize($0) }
        matchedWorkflowName = try c.decodeIfPresent(String.self, forKey: .matchedWorkflowName).map { Self.sanitize($0) }
        startedAt = try c.decode(String.self, forKey: .startedAt)
        endedAt = try c.decodeIfPresent(String.self, forKey: .endedAt)
        outcome = try c.decode(String.self, forKey: .outcome)
        finalSummary = try c.decodeIfPresent(String.self, forKey: .finalSummary)
        cleanupSummary = try c.decodeIfPresent(String.self, forKey: .cleanupSummary).map { Self.sanitize($0) }
        steps = try c.decodeIfPresent([TranscriptStep].self, forKey: .steps) ?? []
        latencyTraces = try c.decodeIfPresent([LatencyTrace].self, forKey: .latencyTraces) ?? []
        totalInputTokens = max(0, try c.decodeIfPresent(Int.self, forKey: .totalInputTokens) ?? 0)
        totalCachedTokens = max(0, try c.decodeIfPresent(Int.self, forKey: .totalCachedTokens) ?? 0)
        totalOutputTokens = max(0, try c.decodeIfPresent(Int.self, forKey: .totalOutputTokens) ?? 0)
        pauses = try c.decodeIfPresent([SessionPause].self, forKey: .pauses) ?? []
    }

    public mutating func append(_ step: TranscriptStep) {
        steps.append(step)
    }

    public mutating func appendTrace(_ trace: LatencyTrace) {
        latencyTraces.append(trace)
        totalInputTokens += trace.promptTokens
        totalCachedTokens += trace.cachedTokens
        totalOutputTokens += trace.outputTokens
    }

    public mutating func finalize(outcome: String, summary: String? = nil, endedAt: Date = Date()) {
        self.outcome = outcome
        self.finalSummary = summary.map { Self.sanitize($0) }
        self.endedAt = Self.iso8601String(from: endedAt)
    }

    public mutating func finalize(
        with result: Result<String, Error>,
        askedUser: Bool = false,
        endedIncomplete: Bool = false,
        endedAt: Date = Date()
    ) {
        switch result {
        case let .success(summary):
            // A session that ends by asking for help is not a completed task.
            let endedByQuestion = askedUser || steps.last?.verdict == "ask_user"
            let resolvedOutcome = endedByQuestion ? "asked_user" : (endedIncomplete ? "stopped" : "completed")
            finalize(outcome: resolvedOutcome, summary: summary, endedAt: endedAt)
        case let .failure(error):
            let resolvedOutcome: String
            if let sessionError = error as? AgentSessionError {
                switch sessionError {
                case .stopped:
                    resolvedOutcome = "stopped"
                case .blocked:
                    resolvedOutcome = "blocked"
                case .noValidAction, .targetNotFound, .incompleteResponse, .providerRefused:
                    resolvedOutcome = "failed"
                }
            } else {
                resolvedOutcome = "failed"
            }
            finalize(outcome: resolvedOutcome, summary: error.localizedDescription, endedAt: endedAt)
        }
    }

    @discardableResult
    public func save(
        to directory: URL = SessionTranscript.defaultDirectory,
        maxRetainedFiles: Int = SessionTranscript.maxRetainedFiles
    ) throws -> URL {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            try fm.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }

        let fileURL = Self.fileURL(for: sessionID, in: directory)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        try data.write(to: fileURL, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)

        try Self.pruneOldFiles(in: directory, maxRetainedFiles: maxRetainedFiles)
        return fileURL
    }

    public static func load(
        sessionID: String,
        from directory: URL = SessionTranscript.defaultDirectory
    ) throws -> SessionTranscript {
        let url = fileURL(for: sessionID, in: directory)
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(SessionTranscript.self, from: data)
    }

    public static func listTranscriptURLs(
        in directory: URL = SessionTranscript.defaultDirectory
    ) -> [URL] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .creationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let jsonFiles = entries.filter { url in
            guard url.pathExtension.lowercased() == "json" else { return false }
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
            return values?.isRegularFile ?? true
        }

        return jsonFiles.sorted { lhs, rhs in
            let lDate = modificationDate(for: lhs)
            let rDate = modificationDate(for: rhs)
            if lDate != rDate {
                return lDate > rDate
            }
            return lhs.lastPathComponent > rhs.lastPathComponent
        }
    }

    public static func pruneOldFiles(
        in directory: URL = SessionTranscript.defaultDirectory,
        maxRetainedFiles: Int = SessionTranscript.maxRetainedFiles
    ) throws {
        let limit = max(0, maxRetainedFiles)
        let sorted = listTranscriptURLs(in: directory)
        guard sorted.count > limit else { return }

        let fm = FileManager.default
        for oldURL in sorted.dropFirst(limit) {
            try fm.removeItem(at: oldURL)
            let base = oldURL.deletingPathExtension().lastPathComponent
            let framesDir = directory.appendingPathComponent("\(base)-frames", isDirectory: true)
            try? fm.removeItem(at: framesDir)
        }
    }

    public static func fileURL(for sessionID: String, in directory: URL = SessionTranscript.defaultDirectory) -> URL {
        let safeID = sanitizedIdentifier(sessionID)
        return directory.appendingPathComponent("\(safeID).json", isDirectory: false)
    }

    public static func framesDirectory(
        for sessionID: String,
        in directory: URL = SessionTranscript.defaultDirectory
    ) -> URL {
        directory.appendingPathComponent("\(sanitizedIdentifier(sessionID))-frames", isDirectory: true)
    }

    /// Persists one JPEG screenshot per recorded step (owner-only permissions)
    /// and records its filename on the step so movie export can replay real
    /// captures instead of synthetic cards.
    @discardableResult
    public mutating func attachFrames(
        _ framesByStep: [Int: Data],
        in directory: URL = SessionTranscript.defaultDirectory
    ) throws -> Int {
        let fm = FileManager.default
        let dir = Self.framesDirectory(for: sessionID, in: directory)
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        var attached = 0
        for index in steps.indices {
            let number = steps[index].step
            guard let data = framesByStep[number], !data.isEmpty, data.count <= 4_000_000 else { continue }
            let name = "step-\(number).jpg"
            let url = dir.appendingPathComponent(name, isDirectory: false)
            if let attrs = try? fm.attributesOfItem(atPath: url.path),
               (attrs[.type] as? FileAttributeType) != .typeRegular {
                try? fm.removeItem(at: url)
            }
            try data.write(to: url, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            steps[index].frameFile = name
            attached += 1
        }
        return attached
    }

    public static func sanitizedIdentifier(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = raw.unicodeScalars.map { scalar -> Character in
            allowed.contains(scalar) ? Character(scalar) : "_"
        }
        let collapsed = String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        if collapsed.isEmpty || collapsed == "." || collapsed == ".." {
            return "session"
        }
        return String(collapsed.prefix(120))
    }

    public static func iso8601String(from date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    /// Redacts embedded base64 screenshots, data URLs, Bearer tokens, and API key patterns
    /// so persisted session transcripts never contain image payloads or credentials.
    public static func sanitize(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var output = text

        let replacements: [(pattern: String, template: String)] = [
            // Base64 image data URLs and generic base64 data URLs
            (#"data:image/[A-Za-z0-9.+-]+;base64,[A-Za-z0-9+/=]+"#, "[REDACTED_IMAGE]"),
            (#"data:[A-Za-z0-9.+-]+/[A-Za-z0-9.+-]+;base64,[A-Za-z0-9+/=]{24,}"#, "[REDACTED_DATA_URL]"),
            // Bearer tokens
            (#"(?i)\bBearer\s+[A-Za-z0-9._\-+/=]{8,}"#, "Bearer [REDACTED_KEY]"),
            // OpenAI / DeepSeek / Anthropic / OpenRouter API keys
            (#"\bsk-(?:ant-|proj-|svcacct-|or-v1-)?[A-Za-z0-9_-]{12,}"#, "[REDACTED_KEY]"),
            // Google Gemini API keys
            (#"\bAIza[0-9A-Za-z\-_]{20,}"#, "[REDACTED_KEY]"),
            // Common token prefixes
            (#"\b(?:ghp|gho|ghu|ghs|ghr|hf)_[A-Za-z0-9]{16,}"#, "[REDACTED_KEY]"),
            (#"\b(?:github_pat_|glpat-|xox[abeoprs]-|gsk_|xai[-_]|npm_|sk_live_|rk_live_)[A-Za-z0-9_-]{10,}"#, "[REDACTED_KEY]"),
            (#"\b(?:AKIA|ASIA)[A-Z0-9]{16}\b"#, "[REDACTED_KEY]"),
            // JSON web tokens, private key blocks and passwords inside URLs
            (#"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]*"#, "[REDACTED_KEY]"),
            (#"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z ]*PRIVATE KEY-----|$)"#, "[REDACTED_KEY]"),
            (#"(://[^\s/:@]+:)[^\s/@]+@"#, "$1[REDACTED_KEY]@"),
            // Explicit header / key-value credential pairs
            (#"(?i)(x-api-key|api[_-]?key|access[_-]?token|auth[_-]?token|client[_-]?secret|password)"?\s*[:=]\s*(?:"[^"]*"|'[^']*'|[^\s,;}]+)"#, "$1=[REDACTED_KEY]"),
            (#"(?i)\b([A-Za-z0-9_-]*(?:secret|token|passphrase|passwd|private[_-]?key|secret[_-]?access[_-]?key))"?\s*[:=]\s*(?!\[REDACTED)(?:"[^"]{6,}"|'[^']{6,}'|[^\s,;}"']{6,})"#, "$1=[REDACTED_KEY]"),
        ]

        for item in replacements {
            if let regex = try? NSRegularExpression(pattern: item.pattern) {
                let range = NSRange(output.startIndex..<output.endIndex, in: output)
                output = regex.stringByReplacingMatches(in: output, range: range, withTemplate: item.template)
            }
        }

        return output
    }

    private static func modificationDate(for url: URL) -> Date {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
        return values?.contentModificationDate ?? values?.creationDate ?? .distantPast
    }
}

extension SessionTranscript {
    /// Whether nothing but refused answers happened between the last input and this step.
    public func onlyRejections(after inputStep: Int?, before step: Int) -> Bool {
        guard let inputStep, inputStep < step else { return false }
        return ((inputStep + 1)..<step).allSatisfy { number in
            let entries = steps.filter { $0.step == number }
            return !entries.isEmpty && entries.allSatisfy { $0.verdict == "rejected" }
        }
    }
}
