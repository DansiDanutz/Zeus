import Foundation
import ZeusCore

public struct HistorySessionSummary: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let goal: String
    public let provider: String
    public let model: String
    public let startedAt: String
    public let endedAt: String?
    public let outcome: String
    public let finalSummary: String?
    public let stepCount: Int
    public let modifiedAt: Date

    public init(
        id: String,
        goal: String,
        provider: String,
        model: String,
        startedAt: String,
        endedAt: String?,
        outcome: String,
        finalSummary: String?,
        stepCount: Int,
        modifiedAt: Date
    ) {
        self.id = id
        self.goal = goal
        self.provider = provider
        self.model = model
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.outcome = outcome
        self.finalSummary = finalSummary
        self.stepCount = stepCount
        self.modifiedAt = modifiedAt
    }
}

/// Queryable history over ZEUS's persisted session transcripts — the local analogue of
/// Skydive's `skydive.sqlite3` session history and clone "Console replay" logs.
public struct HistoryStore: Sendable {
    public let directory: URL
    public let maxScanFiles: Int

    public init(
        directory: URL = SessionTranscript.defaultDirectory,
        maxScanFiles: Int = 30
    ) {
        self.directory = directory
        self.maxScanFiles = max(1, maxScanFiles)
    }

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        return decoder
    }()

    private func summaries(scan: Int? = nil) -> [HistorySessionSummary] {
        let urls = SessionTranscript.listTranscriptURLs(in: directory).prefix(scan ?? maxScanFiles)
        var result: [HistorySessionSummary] = []
        for url in urls {
            guard let data = try? Data(contentsOf: url),
                  let transcript = try? Self.decoder.decode(SessionTranscript.self, from: data) else { continue }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date.distantPast
            result.append(HistorySessionSummary(
                id: transcript.sessionID,
                goal: transcript.goal,
                provider: transcript.provider.rawValue,
                model: transcript.model,
                startedAt: transcript.startedAt,
                endedAt: transcript.endedAt,
                outcome: transcript.outcome,
                finalSummary: transcript.finalSummary,
                stepCount: transcript.steps.count,
                modifiedAt: modified
            ))
        }
        return result
    }

    /// Most recent sessions first.
    public func recent(limit: Int = 20) -> [HistorySessionSummary] {
        Array(summaries().sorted { $0.modifiedAt > $1.modifiedAt }.prefix(max(1, limit)))
    }

    /// Case-insensitive search over goal, summary, and recorded step actions.
    public func search(_ query: String, limit: Int = 20) -> [HistorySessionSummary] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return recent(limit: limit) }
        let urls = SessionTranscript.listTranscriptURLs(in: directory).prefix(maxScanFiles)
        var hits: [HistorySessionSummary] = []
        for url in urls {
            guard let data = try? Data(contentsOf: url),
                  let transcript = try? Self.decoder.decode(SessionTranscript.self, from: data) else { continue }
            let stepText = transcript.steps.map { "\($0.actionSummary) \($0.verdict)" }.joined(separator: " ")
            let haystack = "\(transcript.goal) \(transcript.finalSummary ?? "") \(stepText)".lowercased()
            guard haystack.contains(needle) else { continue }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date.distantPast
            hits.append(HistorySessionSummary(
                id: transcript.sessionID,
                goal: transcript.goal,
                provider: transcript.provider.rawValue,
                model: transcript.model,
                startedAt: transcript.startedAt,
                endedAt: transcript.endedAt,
                outcome: transcript.outcome,
                finalSummary: transcript.finalSummary,
                stepCount: transcript.steps.count,
                modifiedAt: modified
            ))
        }
        return Array(hits.sorted { $0.modifiedAt > $1.modifiedAt }.prefix(max(1, limit)))
    }

    public func transcript(sessionID: String) throws -> SessionTranscript {
        try SessionTranscript.load(sessionID: sessionID, from: directory)
    }

    public func totalSessions() -> Int {
        SessionTranscript.listTranscriptURLs(in: directory).count
    }
}
