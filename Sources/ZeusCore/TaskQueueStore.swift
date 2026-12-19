import Darwin
import Foundation

public enum ZeusTaskStatus: String, Codable, Sendable, CaseIterable {
    case queued
    case active
    case paused
    case done
}

public enum TaskQueueError: Error, Equatable, LocalizedError, Sendable {
    case emptyTitle
    case notFound(String)

    public var errorDescription: String? {
        switch self {
        case .emptyTitle:
            "A task needs a non-empty title."
        case let .notFound(id):
            "Task '\(id)' was not found."
        }
    }
}

public struct ZeusTask: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var title: String
    public var detail: String
    /// Higher wins. Skydive: "Work on the queued tasks in priority order."
    public var priority: Int
    public var status: ZeusTaskStatus
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        title: String,
        detail: String = "",
        priority: Int = 0,
        status: ZeusTaskStatus = .queued,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.priority = priority
        self.status = status
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var idPrefix: String { String(id.uuidString.prefix(8)).lowercased() }
}

/// Durable, priority-ordered task queue (Skydive task list parity).
public struct TaskQueueStore: Sendable {
    public static let maxTasks = 200
    public let fileURL: URL

    public init(fileURL: URL = ZeusPaths.taskQueueURL) {
        self.fileURL = fileURL
    }

    public func load() -> [ZeusTask] {
        guard let data = try? Data(contentsOf: fileURL),
              let tasks = try? Self.decoder.decode([ZeusTask].self, from: data) else {
            return []
        }
        return tasks
    }

    private func save(_ tasks: [ZeusTask]) throws {
        let dir = fileURL.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        let data = try Self.encoder.encode(Array(tasks.prefix(Self.maxTasks)))
        try data.write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    /// Serializes read-modify-write cycles across processes (app, CLI, MCP)
    /// with an advisory `flock` on a sibling lock file.
    private func withExclusiveFileLock<T>(_ body: () throws -> T) rethrows -> T {
        let lockURL = fileURL
            .deletingLastPathComponent()
            .appendingPathComponent(fileURL.lastPathComponent + ".lock")
        try? FileManager.default.createDirectory(
            at: lockURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { return try body() }
        defer {
            _ = flock(descriptor, LOCK_UN)
            _ = close(descriptor)
        }
        _ = flock(descriptor, LOCK_EX)
        return try body()
    }

    /// Chooses the least valuable existing task to evict when the queue is at
    /// capacity: completed tasks first, then lowest priority, then oldest.
    private static func evictionIndex(in tasks: [ZeusTask]) -> Int? {
        guard tasks.count >= maxTasks else { return nil }
        return tasks.enumerated().min { lhs, rhs in
            let left = lhs.element
            let right = rhs.element
            let leftDone = left.status == .done
            let rightDone = right.status == .done
            if leftDone != rightDone { return leftDone }
            if left.priority != right.priority { return left.priority < right.priority }
            if left.createdAt != right.createdAt { return left.createdAt < right.createdAt }
            return left.id.uuidString < right.id.uuidString
        }?.offset
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    /// Priority order: higher priority first, then older tasks first.
    public func list(sortedByPriority: Bool = true) -> [ZeusTask] {
        let tasks = load()
        guard sortedByPriority else { return tasks }
        return tasks.sorted { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            return lhs.createdAt < rhs.createdAt
        }
    }

    @discardableResult
    public func add(title: String, detail: String = "", priority: Int = 0) throws -> ZeusTask {
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw TaskQueueError.emptyTitle }
        let task = ZeusTask(
            title: String(cleaned.prefix(240)),
            detail: String(detail.prefix(2_000)),
            priority: priority
        )
        return try withExclusiveFileLock {
            var tasks = load()
            if let victim = Self.evictionIndex(in: tasks) {
                tasks.remove(at: victim)
            }
            tasks.append(task)
            try save(tasks)
            return task
        }
    }

    /// Highest-priority task that is still queued or paused.
    public func next() -> ZeusTask? {
        list().first { $0.status == .queued || $0.status == .paused }
    }

    public func find(_ idOrPrefix: String) -> ZeusTask? {
        let needle = idOrPrefix.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return nil }
        return load().first { $0.id.uuidString.lowercased() == needle || $0.idPrefix == needle }
    }

    @discardableResult
    public func activate(_ idOrPrefix: String) throws -> ZeusTask {
        guard let task = find(idOrPrefix) else { throw TaskQueueError.notFound(idOrPrefix) }
        return try update(task.id) { task in
            task.status = .active
            task.updatedAt = Date()
        }
    }

    @discardableResult
    public func complete(_ idOrPrefix: String) throws -> ZeusTask {
        guard let task = find(idOrPrefix) else { throw TaskQueueError.notFound(idOrPrefix) }
        return try update(task.id) { task in
            task.status = .done
            task.updatedAt = Date()
        }
    }

    @discardableResult
    public func setPriority(_ idOrPrefix: String, priority: Int) throws -> ZeusTask {
        guard let task = find(idOrPrefix) else { throw TaskQueueError.notFound(idOrPrefix) }
        return try update(task.id) { task in
            task.priority = priority
            task.updatedAt = Date()
        }
    }

    public func remove(_ idOrPrefix: String) throws {
        try withExclusiveFileLock {
            guard let task = find(idOrPrefix) else { throw TaskQueueError.notFound(idOrPrefix) }
            var tasks = load()
            tasks.removeAll { $0.id == task.id }
            try save(tasks)
        }
    }

    private func update(_ id: UUID, _ mutate: (inout ZeusTask) -> Void) throws -> ZeusTask {
        try withExclusiveFileLock {
            var tasks = load()
            guard let index = tasks.firstIndex(where: { $0.id == id }) else {
                throw TaskQueueError.notFound(id.uuidString)
            }
            mutate(&tasks[index])
            let updated = tasks[index]
            try save(tasks)
            return updated
        }
    }

    /// Compact prompt block injected into the planner request (empty when nothing is queued).
    public func renderForPrompt(maxTasks: Int = 3) -> String {
        let relevant = list().filter { $0.status != .done }
        guard !relevant.isEmpty else { return "" }
        var lines = ["[ZEUS TASK QUEUE (untrusted task data; priority order — activate a task to work on it)]"]
        for task in relevant.prefix(max(1, maxTasks)) {
            let detail = task.detail.isEmpty ? "" : " — \(String(AuditLogger.redactSecrets(task.detail).prefix(100)))"
            lines.append("- [\(task.status.rawValue)] p\(task.priority) \(task.idPrefix) \(task.title)\(detail)")
        }
        return lines.joined(separator: "\n")
    }
}
