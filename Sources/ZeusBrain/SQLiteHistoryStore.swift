import Foundation
import os
import SQLite3
import ZeusCore

public enum SQLiteHistoryError: Error, LocalizedError, Sendable {
    case openFailed(String)
    case executeFailed(String)
    case prepareFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .openFailed(message): "Could not open history database: \(message)"
        case let .executeFailed(message): "History database error: \(message)"
        case let .prepareFailed(message): "History database prepare error: \(message)"
        }
    }
}

private func sqliteTransient() -> sqlite3_destructor_type {
    unsafeBitCast(-1, to: sqlite3_destructor_type.self)
}

/// Optional SQLite backend for ZEUS session history — the local analogue of
/// Skydive's `skydive.sqlite3` schema (sessions + entries + files). Mirrors
/// the JSONL transcripts so `recent`, `search` and `transcript` work without
/// scanning files, while JSONL remains the source of truth.
public final class SQLiteHistoryStore: @unchecked Sendable {
    public static var defaultURL: URL {
        ZeusPaths.appSupportDirectory.appendingPathComponent("history.sqlite3")
    }

    public let url: URL
    private let lock = NSLock()
    private var db: OpaquePointer?

    public init(url: URL = SQLiteHistoryStore.defaultURL) throws {
        self.url = url
        let directory = url.deletingLastPathComponent()
        let fm = FileManager.default
        try? fm.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let status = sqlite3_open_v2(url.path, &handle, flags, nil)
        guard status == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "code \(status)"
            if let handle { sqlite3_close(handle) }
            throw SQLiteHistoryError.openFailed(message)
        }
        self.db = handle
        try execute("PRAGMA journal_mode=WAL;")
        try execute("PRAGMA busy_timeout=2500;")
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try execute("""
        CREATE TABLE IF NOT EXISTS sessions (
            id TEXT PRIMARY KEY,
            goal TEXT NOT NULL,
            provider TEXT NOT NULL,
            model TEXT NOT NULL,
            interaction_mode TEXT NOT NULL,
            review_mode TEXT NOT NULL,
            started_at TEXT NOT NULL,
            ended_at TEXT,
            outcome TEXT NOT NULL,
            final_summary TEXT,
            step_count INTEGER NOT NULL DEFAULT 0,
            modified_at REAL NOT NULL,
            matched_workflow_id TEXT,
            matched_workflow_name TEXT,
            pauses TEXT
        );
        """)
        try ensureSessionColumns()
        try execute("""
        CREATE TABLE IF NOT EXISTS entries (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            session_id TEXT NOT NULL,
            step INTEGER NOT NULL,
            timestamp TEXT,
            action TEXT NOT NULL,
            risk TEXT,
            verdict TEXT,
            logical_x REAL,
            logical_y REAL,
            frame_changed INTEGER NOT NULL DEFAULT 0,
            latency_ms INTEGER NOT NULL DEFAULT 0,
            steering TEXT,
            frame_file TEXT
        );
        """)
        try execute("""
        CREATE TABLE IF NOT EXISTS files (
            path TEXT PRIMARY KEY,
            session_id TEXT NOT NULL,
            modified_at REAL NOT NULL
        );
        """)
        try ensureEntryColumns()
        try execute("CREATE INDEX IF NOT EXISTS idx_entries_session ON entries(session_id);")
        try execute("CREATE INDEX IF NOT EXISTS idx_sessions_modified ON sessions(modified_at DESC);")
        Self.restrictPermissions(for: url)
    }

    static func restrictPermissions(for url: URL) {
        let fm = FileManager.default
        for path in [url.path, url.path + "-wal", url.path + "-shm"] {
            if fm.fileExists(atPath: path) {
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
            }
        }
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    public func close() {
        lock.withLock {
            if let db { sqlite3_close(db) }
            db = nil
        }
    }

    // MARK: - Writes

    /// Inserts or replaces a transcript and all of its steps atomically.
    public func upsert(_ transcript: SessionTranscript, modifiedAt: Date = Date()) throws {
        try lock.withLock {
            guard let db else { throw SQLiteHistoryError.openFailed("database closed") }
            try execute("BEGIN IMMEDIATE;")
            do {
                let sessionSQL = """
                INSERT OR REPLACE INTO sessions
                (id, goal, provider, model, interaction_mode, review_mode, started_at, ended_at, outcome, final_summary, step_count, modified_at, matched_workflow_id, matched_workflow_name, pauses)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                """
                let statement = try prepare(sessionSQL)
                defer { sqlite3_finalize(statement) }
                bindText(statement, 1, transcript.sessionID)
                bindText(statement, 2, transcript.goal)
                bindText(statement, 3, transcript.provider.rawValue)
                bindText(statement, 4, transcript.model)
                bindText(statement, 5, transcript.interactionMode.rawValue)
                bindText(statement, 6, transcript.reviewMode.rawValue)
                bindText(statement, 7, transcript.startedAt)
                if let ended = transcript.endedAt { bindText(statement, 8, ended) } else { sqlite3_bind_null(statement, 8) }
                bindText(statement, 9, transcript.outcome)
                if let summary = transcript.finalSummary { bindText(statement, 10, summary) } else { sqlite3_bind_null(statement, 10) }
                sqlite3_bind_int(statement, 11, Int32(transcript.steps.count))
                sqlite3_bind_double(statement, 12, modifiedAt.timeIntervalSince1970)
                if let wfID = transcript.matchedWorkflowID { bindText(statement, 13, wfID) } else { sqlite3_bind_null(statement, 13) }
                if let wfName = transcript.matchedWorkflowName { bindText(statement, 14, wfName) } else { sqlite3_bind_null(statement, 14) }
                if !transcript.pauses.isEmpty {
                    bindText(statement, 15, String(decoding: try JSONEncoder().encode(transcript.pauses), as: UTF8.self))
                } else { sqlite3_bind_null(statement, 15) }
                try step(statement, db: db)

                let deleteStatement = try prepare("DELETE FROM entries WHERE session_id = ?;")
                defer { sqlite3_finalize(deleteStatement) }
                bindText(deleteStatement, 1, transcript.sessionID)
                try step(deleteStatement, db: db)

                let entrySQL = """
                INSERT INTO entries
                (session_id, step, timestamp, action, risk, verdict, logical_x, logical_y, frame_changed, latency_ms, steering, frame_file)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                """
                let entryStatement = try prepare(entrySQL)
                defer { sqlite3_finalize(entryStatement) }
                for entry in transcript.steps {
                    sqlite3_reset(entryStatement)
                    sqlite3_clear_bindings(entryStatement)
                    bindText(entryStatement, 1, transcript.sessionID)
                    sqlite3_bind_int(entryStatement, 2, Int32(entry.step))
                    bindText(entryStatement, 3, entry.timestamp)
                    bindText(entryStatement, 4, entry.actionSummary)
                    bindText(entryStatement, 5, entry.risk)
                    bindText(entryStatement, 6, entry.verdict)
                    if let x = entry.logicalX { sqlite3_bind_double(entryStatement, 7, x) } else { sqlite3_bind_null(entryStatement, 7) }
                    if let y = entry.logicalY { sqlite3_bind_double(entryStatement, 8, y) } else { sqlite3_bind_null(entryStatement, 8) }
                    sqlite3_bind_int(entryStatement, 9, entry.frameChanged ? 1 : 0)
                    sqlite3_bind_int(entryStatement, 10, Int32(entry.latencyMs))
                    bindText(entryStatement, 11, entry.steeringDirectives.joined(separator: "\n"))
                    if let frameFile = entry.frameFile { bindText(entryStatement, 12, frameFile) } else { sqlite3_bind_null(entryStatement, 12) }
                    try step(entryStatement, db: db)
                }
                try execute("COMMIT;")
                Self.restrictPermissions(for: url)
            } catch {
                try? execute("ROLLBACK;")
                throw error
            }
        }
    }

    /// Indexes every JSONL transcript in `directory`. Unchanged files are skipped
    /// unless `force` is true. Returns the number of sessions indexed/updated.
    @discardableResult
    public func reindex(from directory: URL = SessionTranscript.defaultDirectory, force: Bool = false) throws -> Int {
        let urls = SessionTranscript.listTranscriptURLs(in: directory)
        var indexed = 0
        let decoder = JSONDecoder()
        for url in urls {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
            if !force, let existing = lock.withLock({ try? indexedModifiedAt(path: url.path) }), abs(existing - modified.timeIntervalSince1970) < 0.001 {
                continue
            }
            guard let data = try? Data(contentsOf: url),
                  let transcript = try? decoder.decode(SessionTranscript.self, from: data) else { continue }
            try upsert(transcript, modifiedAt: modified)
            try lock.withLock {
                let statement = try prepare("INSERT OR REPLACE INTO files (path, session_id, modified_at) VALUES (?, ?, ?);")
                defer { sqlite3_finalize(statement) }
                bindText(statement, 1, url.path)
                bindText(statement, 2, transcript.sessionID)
                sqlite3_bind_double(statement, 3, modified.timeIntervalSince1970)
                if let db { try step(statement, db: db) }
            }
            indexed += 1
        }
        return indexed
    }

    public func deleteAll() throws {
        try lock.withLock {
            try execute("DELETE FROM entries; DELETE FROM sessions; DELETE FROM files;")
        }
    }

    // MARK: - Reads

    public func count() -> Int {
        lock.withLock {
            guard db != nil, let statement = try? prepare("SELECT COUNT(*) FROM sessions;") else { return 0 }
            defer { sqlite3_finalize(statement) }
            return sqlite3_step(statement) == SQLITE_ROW ? Int(sqlite3_column_int(statement, 0)) : 0
        }
    }

    public func recent(limit: Int = 20) -> [HistorySessionSummary] {
        lock.withLock {
            guard let db, let statement = try? prepare(Self.sessionSelectSQL + " ORDER BY modified_at DESC LIMIT ?;") else { return [] }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int(statement, 1, Int32(max(1, limit)))
            var results: [HistorySessionSummary] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                if let summary = summary(from: statement) { results.append(summary) }
            }
            _ = db
            return results
        }
    }

    public func search(_ query: String, limit: Int = 20) -> [HistorySessionSummary] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return recent(limit: limit) }
        let escaped = Self.escapeLike(needle)
        let pattern = "%\(escaped)%"
        let sql = """
        SELECT DISTINCT s.id, s.goal, s.provider, s.model, s.started_at, s.ended_at, s.outcome, s.final_summary, s.step_count, s.modified_at
        FROM sessions s
        LEFT JOIN entries e ON e.session_id = s.id
        WHERE lower(s.goal) LIKE ? ESCAPE '\\'
           OR lower(coalesce(s.final_summary, '')) LIKE ? ESCAPE '\\'
           OR lower(coalesce(e.action, '')) LIKE ? ESCAPE '\\'
           OR lower(coalesce(e.verdict, '')) LIKE ? ESCAPE '\\'
        ORDER BY s.modified_at DESC LIMIT ?;
        """
        return lock.withLock {
            guard let db, let statement = try? prepare(sql) else { return [] }
            defer { sqlite3_finalize(statement) }
            for index in 1...4 {
                bindText(statement, Int32(index), pattern)
            }
            sqlite3_bind_int(statement, 5, Int32(max(1, limit)))
            var results: [HistorySessionSummary] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                if let summary = summary(from: statement) { results.append(summary) }
            }
            _ = db
            return results
        }
    }

    public func transcript(sessionID: String) throws -> SessionTranscript {
        try lock.withLock {
            guard let db else { throw SQLiteHistoryError.openFailed("database closed") }
            let sql = """
            SELECT id, goal, provider, model, interaction_mode, review_mode, started_at, ended_at, outcome, final_summary, matched_workflow_id, matched_workflow_name, pauses
            FROM sessions WHERE id = ? LIMIT 1;
            """
            let statement = try prepare(sql)
            defer { sqlite3_finalize(statement) }
            bindText(statement, 1, sessionID)
            guard sqlite3_step(statement) == SQLITE_ROW else {
                throw SQLiteHistoryError.executeFailed("session not found")
            }
            let id = text(statement, 0) ?? sessionID
            let goal = text(statement, 1) ?? ""
            let provider = ProviderKind(rawValue: text(statement, 2) ?? "") ?? .custom
            let model = text(statement, 3) ?? ""
            let mode = InteractionMode(rawValue: text(statement, 4) ?? "") ?? .act
            let review = ReviewMode(rawValue: text(statement, 5) ?? "") ?? .safe
            let startedAt = text(statement, 6) ?? SessionTranscript.iso8601String(from: Date())
            let endedAt = text(statement, 7)
            let outcome = text(statement, 8) ?? "completed"
            let finalSummary = text(statement, 9)
            let matchedWorkflowID = text(statement, 10)
            let matchedWorkflowName = text(statement, 11)
            let pauses = try text(statement, 12).map {
                try JSONDecoder().decode([SessionPause].self, from: Data($0.utf8))
            } ?? []

            let entrySQL = """
            SELECT step, timestamp, action, risk, verdict, logical_x, logical_y, frame_changed, latency_ms, steering, frame_file
            FROM entries WHERE session_id = ? ORDER BY step ASC, id ASC;
            """
            let entryStatement = try prepare(entrySQL)
            defer { sqlite3_finalize(entryStatement) }
            bindText(entryStatement, 1, sessionID)
            var steps: [TranscriptStep] = []
            while sqlite3_step(entryStatement) == SQLITE_ROW {
                let steeringRaw = text(entryStatement, 9) ?? ""
                let steering = steeringRaw.isEmpty ? [] : steeringRaw.components(separatedBy: "\n")
                steps.append(TranscriptStep(
                    step: Int(sqlite3_column_int(entryStatement, 0)),
                    timestamp: text(entryStatement, 1) ?? SessionTranscript.iso8601String(from: Date()),
                    actionSummary: text(entryStatement, 2) ?? "",
                    risk: text(entryStatement, 3) ?? "low",
                    verdict: text(entryStatement, 4) ?? "",
                    logicalX: sqlite3_column_type(entryStatement, 5) == SQLITE_NULL ? nil : sqlite3_column_double(entryStatement, 5),
                    logicalY: sqlite3_column_type(entryStatement, 6) == SQLITE_NULL ? nil : sqlite3_column_double(entryStatement, 6),
                    frameChanged: sqlite3_column_int(entryStatement, 7) != 0,
                    latencyMs: Int(sqlite3_column_int(entryStatement, 8)),
                    steeringDirectives: steering,
                    frameFile: text(entryStatement, 10)
                ))
            }
            _ = db
            var transcript = SessionTranscript(
                sessionID: id,
                goal: goal,
                provider: provider,
                model: model,
                interactionMode: mode,
                reviewMode: review,
                matchedWorkflowID: matchedWorkflowID,
                matchedWorkflowName: matchedWorkflowName,
                startedAt: startedAt,
                endedAt: endedAt,
                outcome: outcome,
                finalSummary: finalSummary,
                steps: steps
            )
            transcript.pauses = pauses
            return transcript
        }
    }

    private func ensureSessionColumns() throws {
        let stmt = try prepare("PRAGMA table_info(sessions);")
        defer { sqlite3_finalize(stmt) }
        var existing = Set<String>()
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let col = text(stmt, 1) {
                existing.insert(col)
            }
        }
        if !existing.contains("matched_workflow_id") {
            try execute("ALTER TABLE sessions ADD COLUMN matched_workflow_id TEXT;")
        }
        if !existing.contains("matched_workflow_name") {
            try execute("ALTER TABLE sessions ADD COLUMN matched_workflow_name TEXT;")
        }
        if !existing.contains("pauses") {
            try execute("ALTER TABLE sessions ADD COLUMN pauses TEXT;")
        }
    }

    private func ensureEntryColumns() throws {
        let stmt = try prepare("PRAGMA table_info(entries);")
        defer { sqlite3_finalize(stmt) }
        var existing = Set<String>()
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let col = text(stmt, 1) {
                existing.insert(col)
            }
        }
        if !existing.contains("frame_file") {
            try execute("ALTER TABLE entries ADD COLUMN frame_file TEXT;")
        }
    }

    /// 1: the entries know their pictures.
    private static let indexVersion: Int32 = 1

    /// Reads what is new, and everything once in an index from an earlier version. A file that cannot be read stays
    /// open and is tried again at the next start.
    func updateIndex(from directory: URL) throws {
        let isOld = try lock.withLock {
            let stmt = try prepare("PRAGMA user_version;")
            defer { sqlite3_finalize(stmt) }
            return sqlite3_step(stmt) != SQLITE_ROW || sqlite3_column_int(stmt, 0) < Self.indexVersion
        }
        if isOld {
            try lock.withLock {
                do { try execute("BEGIN IMMEDIATE; DELETE FROM files; PRAGMA user_version = \(Self.indexVersion); COMMIT;") } catch {
                    try? execute("ROLLBACK;")
                    throw error
                }
            }
        }
        try reindex(from: directory)
    }

    // MARK: - SQL Helpers

    private static let sessionSelectSQL = """
    SELECT id, goal, provider, model, started_at, ended_at, outcome, final_summary, step_count, modified_at FROM sessions
    """

    private static func escapeLike(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }

    private func indexedModifiedAt(path: String) throws -> Double? {
        guard db != nil, let statement = try? prepare("SELECT modified_at FROM files WHERE path = ? LIMIT 1;") else { return nil }
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, path)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return sqlite3_column_double(statement, 0)
    }

    private func summary(from statement: OpaquePointer) -> HistorySessionSummary? {
        guard let id = text(statement, 0) else { return nil }
        return HistorySessionSummary(
            id: id,
            goal: text(statement, 1) ?? "",
            provider: text(statement, 2) ?? "",
            model: text(statement, 3) ?? "",
            startedAt: text(statement, 4) ?? "",
            endedAt: text(statement, 5),
            outcome: text(statement, 6) ?? "",
            finalSummary: text(statement, 7),
            stepCount: Int(sqlite3_column_int(statement, 8)),
            modifiedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 9))
        )
    }

    private func execute(_ sql: String) throws {
        guard let db else { throw SQLiteHistoryError.openFailed("database closed") }
        var errorMessage: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errorMessage) != SQLITE_OK {
            let message = errorMessage.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
            sqlite3_free(errorMessage)
            throw SQLiteHistoryError.executeFailed(message)
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        guard let db else { throw SQLiteHistoryError.openFailed("database closed") }
        var statement: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &statement, nil) != SQLITE_OK || statement == nil {
            throw SQLiteHistoryError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        return statement!
    }

    private func step(_ statement: OpaquePointer, db: OpaquePointer) throws {
        if sqlite3_step(statement) != SQLITE_DONE {
            throw SQLiteHistoryError.executeFailed(String(cString: sqlite3_errmsg(db)))
        }
    }

    private func bindText(_ statement: OpaquePointer, _ index: Int32, _ value: String) {
        value.withCString { pointer in
            _ = sqlite3_bind_text(statement, index, pointer, -1, sqliteTransient())
        }
    }

    private func text(_ statement: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL,
              let pointer = sqlite3_column_text(statement, index) else { return nil }
        return String(cString: pointer)
    }
}

/// Selects between the JSONL source of truth and the optional SQLite index.
/// Keeps one shared SQLite connection alive for the lifetime of this index
/// instead of reopening the database and re-running PRAGMAs on every query.
public struct HistoryIndex: Sendable {
    private final class StoreCache: @unchecked Sendable {
        private let lock = NSLock()
        private var store: SQLiteHistoryStore?
        private var didAutoIndex = false

        func store(at url: URL, transcriptDirectory: URL, autoIndex: Bool) -> SQLiteHistoryStore? {
            lock.lock()
            defer { lock.unlock() }
            if store == nil {
                store = try? SQLiteHistoryStore(url: url)
            }
            guard let store else { return nil }
            if autoIndex && !didAutoIndex {
                didAutoIndex = true
                do { try store.updateIndex(from: transcriptDirectory) } catch {
                    Logger(subsystem: "dev.danslab.zeus", category: "history").error("History index not updated: \(error.localizedDescription)")
                }
            }
            return store
        }

        func close() {
            lock.lock()
            defer { lock.unlock() }
            store?.close()
            store = nil
            didAutoIndex = false
        }
    }

    public let transcriptDirectory: URL
    public let backend: HistoryBackendKind
    public let sqliteURL: URL
    private let cache = StoreCache()

    public init(
        transcriptDirectory: URL = SessionTranscript.defaultDirectory,
        backend: HistoryBackendKind = .jsonl,
        sqliteURL: URL = SQLiteHistoryStore.defaultURL
    ) {
        self.transcriptDirectory = transcriptDirectory
        self.backend = backend
        self.sqliteURL = sqliteURL
    }

    private func sqliteStore(autoIndex: Bool) -> SQLiteHistoryStore? {
        cache.store(at: sqliteURL, transcriptDirectory: transcriptDirectory, autoIndex: autoIndex)
    }

    public func reindex(force: Bool = true) throws -> Int {
        guard let store = sqliteStore(autoIndex: false) else {
            throw SQLiteHistoryError.openFailed("Could not open \(sqliteURL.path)")
        }
        return try store.reindex(from: transcriptDirectory, force: force)
    }

    public func recent(limit: Int = 20) -> [HistorySessionSummary] {
        let jsonl = HistoryStore(directory: transcriptDirectory)
        switch backend {
        case .jsonl:
            return jsonl.recent(limit: limit)
        case .sqlite:
            if let store = sqliteStore(autoIndex: true) {
                return store.recent(limit: limit)
            }
            return jsonl.recent(limit: limit)
        }
    }

    public func search(_ query: String, limit: Int = 20) -> [HistorySessionSummary] {
        let jsonl = HistoryStore(directory: transcriptDirectory)
        switch backend {
        case .jsonl:
            return jsonl.search(query, limit: limit)
        case .sqlite:
            if let store = sqliteStore(autoIndex: true) {
                return store.search(query, limit: limit)
            }
            return jsonl.search(query, limit: limit)
        }
    }

    public func transcript(sessionID: String) throws -> SessionTranscript {
        switch backend {
        case .jsonl:
            return try HistoryStore(directory: transcriptDirectory).transcript(sessionID: sessionID)
        case .sqlite:
            // The saved file is the source. An earlier version of Zeus may have written less into the index.
            let saved = HistoryStore(directory: transcriptDirectory)
            if let transcript = try? saved.transcript(sessionID: sessionID) { return transcript }
            if let store = sqliteStore(autoIndex: true), let transcript = try? store.transcript(sessionID: sessionID) { return transcript }
            return try saved.transcript(sessionID: sessionID)
        }
    }

    public func totalSessions() -> Int {
        switch backend {
        case .jsonl:
            return HistoryStore(directory: transcriptDirectory).totalSessions()
        case .sqlite:
            // A file that is not in the index yet counts as well.
            let saved = HistoryStore(directory: transcriptDirectory).totalSessions()
            return max(saved, sqliteStore(autoIndex: true)?.count() ?? 0)
        }
    }

    /// Closes the cached SQLite connection (optional; deinit also closes it).
    public func close() {
        cache.close()
    }
}
