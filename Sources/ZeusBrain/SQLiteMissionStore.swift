import Darwin
import Foundation
import SQLite3
import ZeusCore

private func missionSQLiteTransient() -> sqlite3_destructor_type {
    unsafeBitCast(-1, to: sqlite3_destructor_type.self)
}

/// Persistent SQLite store for multi-day Zeus missions and their event timeline.
public final class SQLiteMissionStore: @unchecked Sendable {
    public static var defaultURL: URL {
        ZeusPaths.appSupportDirectory.appendingPathComponent("missions.sqlite3")
    }

    public let url: URL
    private let lock = NSLock()
    private var db: OpaquePointer?

    public init(url: URL = SQLiteMissionStore.defaultURL) throws {
        self.url = url
        let fm = FileManager.default
        let directory = url.deletingLastPathComponent()
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)

        var handle: OpaquePointer?
        let status = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard status == SQLITE_OK, let handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "code \(status)"
            if let handle { sqlite3_close(handle) }
            throw SQLiteHistoryError.openFailed(msg)
        }
        self.db = handle
        try execute("PRAGMA busy_timeout=2500;")
        try execute("PRAGMA journal_mode=WAL;")
        try execute("""
        CREATE TABLE IF NOT EXISTS missions (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            goal TEXT NOT NULL,
            mandate_id TEXT,
            phase TEXT NOT NULL,
            watch_mail_query TEXT,
            watch_mail_sender TEXT,
            last_seen_mail_ids_json TEXT NOT NULL,
            notes TEXT NOT NULL,
            candidates_json TEXT NOT NULL,
            sessions_run INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            next_check_at REAL
        );
        """)
        try execute("""
        CREATE TABLE IF NOT EXISTS mission_events (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            mission_id TEXT NOT NULL,
            timestamp REAL NOT NULL,
            phase TEXT NOT NULL,
            kind TEXT NOT NULL,
            summary TEXT NOT NULL
        );
        """)
        try execute("CREATE TABLE IF NOT EXISTS mission_claims (mission_id TEXT PRIMARY KEY, pid INTEGER NOT NULL, process_started REAL NOT NULL, token TEXT NOT NULL);")
        try execute("CREATE INDEX IF NOT EXISTS idx_mission_events_mid ON mission_events(mission_id);")
        SQLiteHistoryStore.restrictPermissions(for: url)
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    public func create(_ mission: MissionRecord) throws {
        try lock.withLock {
            try upsertLocked(mission)
            for event in mission.history {
                try insertEventLocked(missionID: mission.id, event: event)
            }
        }
    }

    public func update(_ mission: MissionRecord) throws {
        try lock.withLock {
            try upsertLocked(mission)
        }
    }

    /// Saves it only when it is still there and in this phase. What a person changed meanwhile stays.
    public func update(_ mission: MissionRecord, ifPhaseIs phase: MissionPhase) throws -> Bool {
        try lock.withLock {
            try atomicallyLocked {
                guard loadLocked(id: mission.id)?.phase == phase else { return false }
                try upsertLocked(mission)
                return true
            }
        }
    }

    public func get(id: String) -> MissionRecord? {
        lock.withLock { loadLocked(id: id) }
    }

    public func list(activeOnly: Bool = false) -> [MissionRecord] {
        lock.withLock {
            let sql = activeOnly
                ? "SELECT id FROM missions WHERE phase NOT IN ('completed','failed','cancelled','paused') ORDER BY updated_at DESC;"
                : "SELECT id FROM missions ORDER BY updated_at DESC;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            var ids: [String] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let c = sqlite3_column_text(stmt, 0) { ids.append(String(cString: c)) }
            }
            return ids.compactMap { loadLocked(id: $0) }
        }
    }

    public func dueMissions(now: Date = Date()) -> [MissionRecord] {
        let nowEpoch = now.timeIntervalSince1970
        return lock.withLock {
            let sql = """
            SELECT id FROM missions
            WHERE phase NOT IN ('completed','failed','cancelled','paused')
              AND (next_check_at IS NULL OR next_check_at <= ?)
            ORDER BY updated_at ASC;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, nowEpoch)
            var ids: [String] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let c = sqlite3_column_text(stmt, 0) { ids.append(String(cString: c)) }
            }
            return ids.compactMap { loadLocked(id: $0) }
        }
    }

    @discardableResult
    public func transition(
        id: String,
        to phase: MissionPhase,
        note: String,
        eventKind: String = "phase",
        now: Date = Date()
    ) throws -> MissionRecord? {
        try lock.withLock {
            try atomicallyLocked {
                guard var mission = loadLocked(id: id) else { return nil }
                mission.phase = phase
                mission.updatedAt = now
                mission.nextCheckAt = nil
                try upsertLocked(mission)
                let event = MissionEvent(timestamp: now, phase: phase, kind: eventKind, summary: note)
                try insertEventLocked(missionID: id, event: event)
                mission.history.append(event)
                return mission
            }
        }
    }

    public func appendEvent(
        id: String,
        phase: MissionPhase,
        kind: String,
        summary: String,
        now: Date = Date()
    ) throws {
        try lock.withLock {
            try insertEventLocked(missionID: id, event: MissionEvent(timestamp: now, phase: phase, kind: kind, summary: summary))
        }
    }

    @discardableResult
    public func remove(id: String) throws -> Bool {
        try lock.withLock {
            guard loadLocked(id: id) != nil else { return false }
            for sql in ["DELETE FROM mission_events WHERE mission_id = ?;", "DELETE FROM missions WHERE id = ?;"] {
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                    throw SQLiteHistoryError.prepareFailed(lastError())
                }
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_text(stmt, 1, id, -1, missionSQLiteTransient())
                if sqlite3_step(stmt) != SQLITE_DONE {
                    throw SQLiteHistoryError.executeFailed(lastError())
                }
            }
            return true
        }
    }

    // MARK: - One at a time

    /// Says that this program runs the mission now. Nil when it runs already, here or in another program. A claim holds as long
    /// as its program lives, however long the session takes.
    public func claim(id: String, now: Date = Date()) -> String? {
        lock.withLock {
            let token = UUID().uuidString
            let claimed: String?? = try? atomicallyLocked {
                if let claim = claimLocked(id: id), let started = Self.startOfProcess(claim.pid), abs(started - claim.processStarted) < 1 { return nil }
                let isClaimed = changeLocked("INSERT OR REPLACE INTO mission_claims (mission_id, pid, process_started, token) VALUES (?, ?, ?, ?);") {
                    sqlite3_bind_text($0, 1, id, -1, missionSQLiteTransient())
                    sqlite3_bind_int($0, 2, getpid())
                    sqlite3_bind_double($0, 3, Self.startOfProcess(getpid()) ?? 0)
                    sqlite3_bind_text($0, 4, token, -1, missionSQLiteTransient())
                }
                return isClaimed ? token : nil
            }
            return claimed ?? nil
        }
    }

    /// Only the one who has the claim can give it back.
    public func release(id: String, claim token: String) {
        lock.withLock {
            // Another program may be writing just now, and a claim that is left would hold as long as this one runs.
            for _ in 0..<3 {
                let isReleased = changeLocked("DELETE FROM mission_claims WHERE mission_id = ? AND token = ?;") {
                    sqlite3_bind_text($0, 1, id, -1, missionSQLiteTransient())
                    sqlite3_bind_text($0, 2, token, -1, missionSQLiteTransient())
                }
                if isReleased { return }
            }
        }
    }

    /// Nil when there is no such process. Its number alone may belong to another program by now.
    static func startOfProcess(_ pid: Int32) -> Double? {
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid], info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        guard pid > 0, sysctl(&query, u_int(query.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
    }

    private func claimLocked(id: String) -> (pid: Int32, processStarted: Double)? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT pid, process_started FROM mission_claims WHERE mission_id = ?;", -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, id, -1, missionSQLiteTransient())
        return sqlite3_step(stmt) == SQLITE_ROW ? (sqlite3_column_int(stmt, 0), sqlite3_column_double(stmt, 1)) : nil
    }

    /// Nobody else, also in another program, changes anything between the look and the change.
    private func atomicallyLocked<Value>(_ body: () throws -> Value) throws -> Value {
        try execute("BEGIN IMMEDIATE;")
        do {
            let value = try body()
            try execute("COMMIT;")
            return value
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    private func changeLocked(_ sql: String, bind: (OpaquePointer?) -> Void) -> Bool {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        bind(stmt)
        return sqlite3_step(stmt) == SQLITE_DONE
    }

    // MARK: - Helpers

    private func upsertLocked(_ m: MissionRecord) throws {
        let sql = """
        INSERT INTO missions (
            id, title, goal, mandate_id, phase, watch_mail_query, watch_mail_sender,
            last_seen_mail_ids_json, notes, candidates_json, sessions_run, created_at, updated_at, next_check_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            title = excluded.title,
            goal = excluded.goal,
            mandate_id = excluded.mandate_id,
            phase = excluded.phase,
            watch_mail_query = excluded.watch_mail_query,
            watch_mail_sender = excluded.watch_mail_sender,
            last_seen_mail_ids_json = excluded.last_seen_mail_ids_json,
            notes = excluded.notes,
            candidates_json = excluded.candidates_json,
            sessions_run = excluded.sessions_run,
            updated_at = excluded.updated_at,
            next_check_at = excluded.next_check_at;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SQLiteHistoryError.prepareFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }

        func bindOptional(_ index: Int32, _ value: String?) {
            if let value { sqlite3_bind_text(stmt, index, value, -1, missionSQLiteTransient()) }
            else { sqlite3_bind_null(stmt, index) }
        }
        let seenJSON = (try? JSONEncoder().encode(m.lastSeenMailIDs)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        sqlite3_bind_text(stmt, 1, m.id, -1, missionSQLiteTransient())
        sqlite3_bind_text(stmt, 2, m.title, -1, missionSQLiteTransient())
        sqlite3_bind_text(stmt, 3, m.goal, -1, missionSQLiteTransient())
        bindOptional(4, m.mandateID)
        sqlite3_bind_text(stmt, 5, m.phase.rawValue, -1, missionSQLiteTransient())
        bindOptional(6, m.watchMailQuery)
        bindOptional(7, m.watchMailSender)
        sqlite3_bind_text(stmt, 8, seenJSON, -1, missionSQLiteTransient())
        sqlite3_bind_text(stmt, 9, m.notes, -1, missionSQLiteTransient())
        sqlite3_bind_text(stmt, 10, m.candidatesJSON, -1, missionSQLiteTransient())
        sqlite3_bind_int(stmt, 11, Int32(m.sessionsRun))
        sqlite3_bind_double(stmt, 12, m.createdAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 13, m.updatedAt.timeIntervalSince1970)
        if let next = m.nextCheckAt {
            sqlite3_bind_double(stmt, 14, next.timeIntervalSince1970)
        } else {
            sqlite3_bind_null(stmt, 14)
        }
        if sqlite3_step(stmt) != SQLITE_DONE {
            throw SQLiteHistoryError.executeFailed(lastError())
        }
    }

    private func insertEventLocked(missionID: String, event: MissionEvent) throws {
        let sql = "INSERT INTO mission_events (mission_id, timestamp, phase, kind, summary) VALUES (?, ?, ?, ?, ?);"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SQLiteHistoryError.prepareFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, missionID, -1, missionSQLiteTransient())
        sqlite3_bind_double(stmt, 2, event.timestamp.timeIntervalSince1970)
        sqlite3_bind_text(stmt, 3, event.phase.rawValue, -1, missionSQLiteTransient())
        sqlite3_bind_text(stmt, 4, event.kind, -1, missionSQLiteTransient())
        sqlite3_bind_text(stmt, 5, event.summary, -1, missionSQLiteTransient())
        if sqlite3_step(stmt) != SQLITE_DONE {
            throw SQLiteHistoryError.executeFailed(lastError())
        }
    }

    private func loadLocked(id: String) -> MissionRecord? {
        let sql = """
        SELECT id, title, goal, mandate_id, phase, watch_mail_query, watch_mail_sender,
               last_seen_mail_ids_json, notes, candidates_json, sessions_run, created_at, updated_at, next_check_at
        FROM missions WHERE id = ?;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, id, -1, missionSQLiteTransient())
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }

        func text(_ col: Int32) -> String { sqlite3_column_text(stmt, col).map { String(cString: $0) } ?? "" }
        func optText(_ col: Int32) -> String? { sqlite3_column_type(stmt, col) == SQLITE_NULL ? nil : text(col) }

        let seenData = Data(text(7).utf8)
        let seenIDs = (try? JSONDecoder().decode([String].self, from: seenData)) ?? []
        let nextCheck: Date? = sqlite3_column_type(stmt, 13) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 13))
        let events = loadEventsLocked(missionID: id)
        return MissionRecord(
            id: text(0),
            title: text(1),
            goal: text(2),
            mandateID: optText(3),
            phase: MissionPhase(rawValue: text(4)) ?? .searching,
            watchMailQuery: optText(5),
            watchMailSender: optText(6),
            lastSeenMailIDs: seenIDs,
            notes: text(8),
            candidatesJSON: text(9),
            sessionsRun: Int(sqlite3_column_int(stmt, 10)),
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 11)),
            updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 12)),
            nextCheckAt: nextCheck,
            history: events
        )
    }

    private func loadEventsLocked(missionID: String) -> [MissionEvent] {
        let sql = "SELECT timestamp, phase, kind, summary FROM mission_events WHERE mission_id = ? ORDER BY id ASC;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, missionID, -1, missionSQLiteTransient())
        var events: [MissionEvent] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let ts = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0))
            let phase = MissionPhase(rawValue: sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? "") ?? .searching
            let kind = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
            let summary = sqlite3_column_text(stmt, 3).map { String(cString: $0) } ?? ""
            events.append(MissionEvent(timestamp: ts, phase: phase, kind: kind, summary: summary))
        }
        return events
    }

    private func execute(_ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let status = sqlite3_exec(db, sql, nil, nil, &errMsg)
        guard status == SQLITE_OK else {
            let message = errMsg.map { String(cString: $0) } ?? lastError()
            if let errMsg { sqlite3_free(errMsg) }
            throw SQLiteHistoryError.executeFailed(message)
        }
    }

    private func lastError() -> String {
        db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown sqlite error"
    }
}
