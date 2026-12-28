import Foundation

/// First-class action for delegating work to structured tools and apps
/// (shell CLI, T3 Code, external stdio MCP servers, Apple Shortcuts, or AppleScript).
public struct OrchestrateCommand: Codable, Sendable, Equatable {
    public enum Kind: String, CaseIterable, Codable, Sendable {
        case shell
        case t3
        case mcp
        case shortcut
        case applescript
    }

    /// A build, an export or an agent that writes code takes a while.
    public static let longestSeconds = 3_600
    private static let usualSeconds = 120
    private static let agentSeconds = 1_800

    public let kind: Kind
    public let target: String
    public let input: String?
    public let cwd: String?
    public let timeoutSeconds: Int

    public init(
        kind: Kind,
        target: String,
        input: String? = nil,
        cwd: String? = nil,
        timeoutSeconds: Int? = nil
    ) {
        self.kind = kind
        self.target = target.trimmingCharacters(in: .whitespacesAndNewlines)
        self.input = input
        self.cwd = cwd?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? cwd?.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        self.timeoutSeconds = min(Self.longestSeconds, max(1, timeoutSeconds ?? (kind == .t3 ? Self.agentSeconds : Self.usualSeconds)))
    }

    public init?(
        kind rawKind: String,
        target: String,
        input: String? = nil,
        cwd: String? = nil,
        timeoutSeconds: Int? = nil
    ) {
        guard let kind = Kind(rawValue: rawKind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) else {
            return nil
        }
        let trimmedTarget = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTarget.isEmpty else { return nil }
        if kind == .mcp {
            let parts = trimmedTarget.split(separator: ":", maxSplits: 1)
            guard parts.count == 2,
                  !parts[0].trimmingCharacters(in: .whitespaces).isEmpty,
                  !parts[1].trimmingCharacters(in: .whitespaces).isEmpty else {
                return nil
            }
        }
        self.init(kind: kind, target: trimmedTarget, input: input, cwd: cwd, timeoutSeconds: timeoutSeconds)
    }

    public var summary: String {
        let safeTarget = AuditLogger.redactSecrets(target).replacingOccurrences(of: "\n", with: " ")
        let clipped = safeTarget.count > 160 ? String(safeTarget.prefix(160)) + "…" : safeTarget
        return "orchestrate \(kind.rawValue) \"\(clipped)\""
    }
}

public struct OrchestrateResult: Codable, Sendable, Equatable {
    public let ok: Bool
    public let exitCode: Int32
    public let output: String
    public let error: String?
    public let durationMs: Int

    public init(ok: Bool, exitCode: Int32, output: String, error: String? = nil, durationMs: Int = 0) {
        self.ok = ok
        self.exitCode = exitCode
        self.output = output
        self.error = error
        self.durationMs = durationMs
    }
}

public struct MCPServerEntry: Codable, Sendable, Equatable, Identifiable {
    public var id: String { name }
    public var name: String
    public var command: String
    public var args: [String]
    public var env: [String: String]

    public init(name: String, command: String, args: [String] = [], env: [String: String] = [:]) {
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        self.args = args
        self.env = env
    }
}

/// Persistent 0600 registry of external stdio MCP servers callable via `orchestrate mcp server:tool`.
public final class MCPClientRegistry: @unchecked Sendable {
    public static var defaultURL: URL {
        ZeusPaths.appSupportDirectory.appendingPathComponent("mcp-servers.json")
    }

    private let url: URL
    private let lock = NSLock()

    public init(url: URL = MCPClientRegistry.defaultURL) {
        self.url = url
    }

    public func list() -> [MCPServerEntry] {
        lock.withLock { readAll().sorted { $0.name.lowercased() < $1.name.lowercased() } }
    }

    public func server(named name: String) -> MCPServerEntry? {
        let lower = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return list().first { $0.name.lowercased() == lower }
    }

    public func save(_ entry: MCPServerEntry) throws {
        try lock.withLock {
            var all = readAll()
            if let idx = all.firstIndex(where: { $0.name.caseInsensitiveCompare(entry.name) == .orderedSame }) {
                all[idx] = entry
            } else {
                all.append(entry)
            }
            try writeAll(all)
        }
    }

    @discardableResult
    public func remove(named name: String) throws -> Bool {
        try lock.withLock {
            var all = readAll()
            let before = all.count
            all.removeAll { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            guard all.count != before else { return false }
            try writeAll(all)
            return true
        }
    }

    private func readAll() -> [MCPServerEntry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([MCPServerEntry].self, from: data)) ?? []
    }

    private func writeAll(_ entries: [MCPServerEntry]) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(entries)
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
