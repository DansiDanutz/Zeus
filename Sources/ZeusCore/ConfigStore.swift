import Foundation

public enum ZeusPaths {
    /// Test runs get their own folder, so they never touch the person's sessions, memory or settings.
    private static let testDirectory: URL? = {
        let process = ProcessInfo.processInfo
        guard ["swiftpm-testing-helper", "xctest"].contains(process.processName) else { return nil }
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-tests-\(process.processIdentifier)", isDirectory: true)
            .appendingPathComponent("Zeus", isDirectory: true)
    }()

    public static var appSupportDirectory: URL {
        if let testDirectory { return testDirectory }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("Zeus", isDirectory: true)
    }

    public static var configURL: URL {
        appSupportDirectory.appendingPathComponent("config.json")
    }

    public static var readinessURL: URL {
        appSupportDirectory.appendingPathComponent("readiness.json")
    }

    public static var auditLogURL: URL {
        appSupportDirectory.appendingPathComponent("audit.jsonl")
    }

    public static var memoryURL: URL {
        appSupportDirectory.appendingPathComponent("memory.json")
    }

    /// Skydive-style notes VFS root (`notes.md`, `task1/notes.md`, `memory.md`, `preferences.md`).
    public static var notesDirectory: URL {
        appSupportDirectory.appendingPathComponent("notes", isDirectory: true)
    }

    /// Priority task queue persisted across launches.
    public static var taskQueueURL: URL {
        appSupportDirectory.appendingPathComponent("tasks.json")
    }

    public static func ensureAppSupportDirectory() throws {
        let dir = appSupportDirectory
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: dir.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory,
              (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else {
            throw CocoaError(.fileWriteNoPermission)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
    }
}

public final class ConfigStore: @unchecked Sendable {
    private let configURL: URL

    public init(configURL: URL = ZeusPaths.configURL) {
        self.configURL = configURL
    }

    public func load() -> ZeusConfig {
        guard FileManager.default.fileExists(atPath: configURL.path) else { return ZeusConfig() }
        var fallback = ZeusConfig()
        fallback.interactionMode = .guide
        fallback.reviewMode = .dryRun
        guard let data = try? Data(contentsOf: configURL) else { return fallback }
        let decoder = JSONDecoder()
        if let config = try? decoder.decode(ZeusConfig.self, from: data) { return config }

        // Preserve the original before a later settings save. Never guess a safety policy.
        let backup = configURL.appendingPathExtension("invalid")
        if !FileManager.default.fileExists(atPath: backup.path) {
            try? data.write(to: backup, options: .withoutOverwriting)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
        }
        NSLog("Zeus settings contain invalid values. Check settings before continuing.")
        guard var fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return fallback }
        // Replace only the malformed top-level field with its default. Restrict
        // recovery to a bounded number of attempts on damaged files.
        for _ in 0..<16 {
            do {
                return try decoder.decode(ZeusConfig.self, from: JSONSerialization.data(withJSONObject: fields))
            } catch let error as DecodingError {
                let context: DecodingError.Context
                switch error {
                case let .typeMismatch(_, ctx), let .valueNotFound(_, ctx), let .dataCorrupted(ctx): context = ctx
                default: return fallback
                }
                guard let key = context.codingPath.first?.stringValue,
                      !["reviewMode", "interactionMode", "privacyBlackoutBundleIDs", "provider"].contains(key),
                      fields.removeValue(forKey: key) != nil else { return fallback }
            } catch { return fallback }
        }
        return fallback
    }

    public func save(_ config: ZeusConfig) throws {
        let dir = configURL.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)
        try data.write(to: configURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
    }
}

public enum ReadinessStore {
    public static func write(_ report: ReadinessReport, to url: URL = ZeusPaths.readinessURL) throws {
        let dir = url.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(report)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

public struct AuditEntry: Codable, Sendable {
    public let timestampISO8601: String
    public let sessionID: String
    public let step: Int
    public let action: String
    public let risk: String
    public let verdict: String
    public let durationMs: Int
    public let note: String
}

public actor AuditLogger {
    private let logURL: URL
    private let maxBytes: Int = 1 * 1024 * 1024

    public init(logURL: URL = ZeusPaths.auditLogURL) {
        self.logURL = logURL
    }

    public func append(
        sessionID: String,
        step: Int,
        action: String,
        risk: RiskLevel,
        verdict: String,
        durationMs: Int,
        note: String = ""
    ) {
        do {
            let dir = logURL.deletingLastPathComponent()
            if dir.standardizedFileURL == ZeusPaths.appSupportDirectory.standardizedFileURL {
                try ZeusPaths.ensureAppSupportDirectory()
            }
            if !FileManager.default.fileExists(atPath: dir.path) {
                try FileManager.default.createDirectory(
                    at: dir,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
            }

            if let attrs = try? FileManager.default.attributesOfItem(atPath: logURL.path) {
                guard attrs[.type] as? FileAttributeType == .typeRegular,
                      (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else { return }
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: logURL.path)
            }
            if let attrs = try? FileManager.default.attributesOfItem(atPath: logURL.path),
               let size = attrs[.size] as? Int,
               size >= maxBytes {
                let rotated = logURL.deletingLastPathComponent().appendingPathComponent("audit.prev.jsonl")
                try? FileManager.default.removeItem(at: rotated)
                try? FileManager.default.moveItem(at: logURL, to: rotated)
            }

            let entry = AuditEntry(
                timestampISO8601: ISO8601DateFormatter().string(from: Date()),
                sessionID: sessionID,
                step: step,
                action: Self.redactSecrets(action),
                risk: risk.rawValue,
                verdict: verdict,
                durationMs: durationMs,
                note: Self.redactSecrets(note)
            )
            var data = try JSONEncoder().encode(entry)
            data.append(0x0A)

            if FileManager.default.fileExists(atPath: logURL.path) {
                let handle = try FileHandle(forWritingTo: logURL)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } else {
                guard FileManager.default.createFile(atPath: logURL.path, contents: data,
                                                     attributes: [.posixPermissions: 0o600]) else { return }
            }
        } catch {
            // Audit logging must never crash desktop execution.
        }
    }

    /// Retains only the most recent `keepLast` non-empty JSONL audit lines with `0600` permissions.
    public func prune(keepLast: Int = 500) throws -> (before: Int, after: Int) {
        guard FileManager.default.fileExists(atPath: logURL.path) else {
            return (0, 0)
        }
        let raw = try String(contentsOf: logURL, encoding: .utf8)
        let lines = raw.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let limit = max(0, keepLast)
        let kept = limit == 0 ? [] : Array(lines.suffix(limit))
        let body = kept.isEmpty ? "" : (kept.joined(separator: "\n") + "\n")
        try Data(body.utf8).write(to: logURL, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: logURL.path)
        return (lines.count, kept.count)
    }

    public static func redactSecrets(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        let patterns: [(String, String)] = [
            (#"\b(?:xai-|github_pat_|gh[usr]_|hf_|xox[baprs]-)[A-Za-z0-9_-]{10,}"#, "[REDACTED_KEY]"),
            (#"\b(?:AKIA|ASIA)[A-Z0-9]{16}\b"#, "[REDACTED_KEY]"),
            (#"(?i)\b(api[_-]?key|access[_-]?token|token|secret|password)(\s*[:=]\s*["']?)[^\s&"',;]{6,}"#, "$1$2[REDACTED_KEY]"),
            (#"(?i)\bBearer\s+[A-Za-z0-9._\-~+/]+=*"#, "Bearer [REDACTED]"),
            (#"\bsk-(?:ant|proj|or-v1)?-?[A-Za-z0-9_\-]{12,}\b"#, "[REDACTED_KEY]"),
            (#"\bAIza[0-9A-Za-z\-_]{20,}\b"#, "[REDACTED_KEY]"),
            (#"\b(?:gsk|ghp|gho|xai)_[A-Za-z0-9_\-]{12,}\b"#, "[REDACTED_KEY]"),
        ]
        var result = text
        for (pattern, replacement) in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(result.startIndex..<result.endIndex, in: result)
                result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: replacement)
            }
        }
        return result
    }

    public func recentEntries(limit: Int = 50) -> [AuditEntry] {
        guard let text = try? String(contentsOf: logURL, encoding: .utf8) else { return [] }
        let lines = text.split(separator: "\n").suffix(limit)
        let decoder = JSONDecoder()
        return lines.compactMap { line in
            guard let data = line.data(using: .utf8) else { return nil }
            return try? decoder.decode(AuditEntry.self, from: data)
        }
    }
}
