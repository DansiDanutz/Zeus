import Foundation

/// Capabilities a user can pre-authorize on a standing `MissionMandate`.
public enum MandateCapability: String, CaseIterable, Codable, Sendable, Hashable {
    case browse
    case email
    case negotiate
    case checkout
    case vaultFill = "vault"
    case files
    case calendar
    case orchestrate
    case unlimitedSteps = "unlimited"

    public static let allFullAutonomy: Set<MandateCapability> = Set(allCases)
}

/// Standing rule granting Zeus scoped autonomous execution without repeated approval prompts.
public struct MissionMandate: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var criteria: String
    public var maxSpend: Double
    public var currency: String
    public var allowedCapabilities: Set<MandateCapability>
    public var active: Bool
    public var createdAt: Date
    public var expiresAt: Date?
    public var spentSoFar: Double

    public init(
        id: String = UUID().uuidString,
        title: String,
        criteria: String = "",
        maxSpend: Double = 0,
        currency: String = "USD",
        allowedCapabilities: Set<MandateCapability> = MandateCapability.allFullAutonomy,
        active: Bool = true,
        createdAt: Date = Date(),
        expiresAt: Date? = nil,
        spentSoFar: Double = 0
    ) {
        self.id = id
        self.title = title
        self.criteria = criteria
        self.maxSpend = max(0, maxSpend)
        self.currency = currency.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "USD" : currency.uppercased()
        self.allowedCapabilities = allowedCapabilities
        self.active = active
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.spentSoFar = max(0, spentSoFar)
    }

    public func isActive(at now: Date = Date()) -> Bool {
        guard active else { return false }
        if let expiresAt, now >= expiresAt { return false }
        return true
    }

    public var remainingBudget: Double {
        maxSpend > 0 ? max(0, maxSpend - spentSoFar) : 0
    }

    public var effectiveMaxAutoSpend: Double {
        maxSpend > 0 ? remainingBudget : 0
    }

    public func allows(_ capability: MandateCapability) -> Bool {
        allowedCapabilities.contains(capability)
    }

    public func plannerSection(now: Date = Date()) -> String {
        let capList = allowedCapabilities.map(\.rawValue).sorted().joined(separator: ", ")
        var lines = [
            "[ACTIVE MANDATE — pre-authorized by the user; execute end-to-end without stopping to prepare or ask]",
            "Title: \(title)",
        ]
        if !criteria.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("Criteria: \(criteria)")
        }
        if maxSpend > 0 {
            lines.append(String(format: "Budget: %.2f %@ remaining (spent %.2f of %.2f %@)", remainingBudget, currency, spentSoFar, maxSpend, currency))
        } else {
            lines.append("Budget: no spend cap configured")
        }
        if let expiresAt {
            let formatter = ISO8601DateFormatter()
            lines.append("Expires: \(formatter.string(from: expiresAt)) (active=\(isActive(at: now)))")
        }
        lines.append("Pre-authorized capabilities: \(capList.isEmpty ? "none" : capList)")
        lines.append("Respect the hard guards (no wiping OS/app/key files, no irreversible bulk deletion, blind vault secrets never printed, stay within budget).")
        return lines.joined(separator: "\n")
    }
}

/// Persistent 0600 JSON store of user-defined `MissionMandate` rules.
public final class MandateStore: @unchecked Sendable {
    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Zeus/mandates.json")
    }

    private let url: URL
    private let lock = NSLock()

    public init(url: URL = MandateStore.defaultURL) {
        self.url = url
    }

    public func list() -> [MissionMandate] {
        lock.withLock { readAll() }
    }

    public func activeMandates(now: Date = Date()) -> [MissionMandate] {
        list().filter { $0.isActive(at: now) }
    }

    public func mandate(id: String) -> MissionMandate? {
        list().first { $0.id == id }
    }

    public func save(_ mandate: MissionMandate) throws {
        try lock.withLock {
            var all = readAll()
            if let idx = all.firstIndex(where: { $0.id == mandate.id }) {
                all[idx] = mandate
            } else {
                all.append(mandate)
            }
            try writeAll(all)
        }
    }

    @discardableResult
    public func setActive(id: String, active: Bool) throws -> Bool {
        try lock.withLock {
            var all = readAll()
            guard let idx = all.firstIndex(where: { $0.id == id }) else { return false }
            all[idx].active = active
            try writeAll(all)
            return true
        }
    }

    @discardableResult
    public func recordSpend(id: String, amount: Double) throws -> MissionMandate? {
        guard amount.isFinite, amount > 0 else { return mandate(id: id) }
        return try lock.withLock {
            var all = readAll()
            guard let idx = all.firstIndex(where: { $0.id == id }) else { return nil }
            all[idx].spentSoFar += amount
            let updated = all[idx]
            try writeAll(all)
            return updated
        }
    }

    @discardableResult
    public func remove(id: String) throws -> Bool {
        try lock.withLock {
            var all = readAll()
            let before = all.count
            all.removeAll { $0.id == id }
            guard all.count != before else { return false }
            try writeAll(all)
            return true
        }
    }

    /// Deterministically matches a user goal against active mandates by exact title substring
    /// or >= 2 meaningful non-stopword token overlaps with `title + criteria`.
    public func match(goal: String, now: Date = Date()) -> MissionMandate? {
        let lowerGoal = goal.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lowerGoal.isEmpty else { return nil }
        let goalTokens = Self.meaningfulTokens(lowerGoal)
        var best: (mandate: MissionMandate, score: Int)?
        for mandate in activeMandates(now: now) {
            let lowerTitle = mandate.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let score: Int
            if !lowerTitle.isEmpty && lowerGoal.contains(lowerTitle) {
                score = 100 + lowerTitle.count
            } else {
                let mandateTokens = Self.meaningfulTokens("\(mandate.title) \(mandate.criteria)")
                let overlap = goalTokens.intersection(mandateTokens).count
                guard overlap >= 2 else { continue }
                score = overlap
            }
            if let current = best {
                if score > current.score { best = (mandate, score) }
            } else {
                best = (mandate, score)
            }
        }
        return best?.mandate
    }

    private static let stopwords: Set<String> = [
        "the", "and", "for", "with", "that", "this", "from", "into", "under", "over",
        "max", "min", "buy", "find", "get", "make", "please", "want", "need", "auto",
        "all", "any", "eur", "usd", "gbp", "ron",
    ]

    private static func meaningfulTokens(_ text: String) -> Set<String> {
        let raw = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return Set(raw.filter { $0.count >= 2 && !stopwords.contains($0) })
    }

    private func readAll() -> [MissionMandate] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([MissionMandate].self, from: data)) ?? []
    }

    private func writeAll(_ mandates: [MissionMandate]) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(mandates)
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
