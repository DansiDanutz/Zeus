import Darwin
import Foundation

/// Every helper program Zeus starts for a single piece of work, so that none is left running when Zeus quits.
public final class ChildProcesses: @unchecked Sendable {
    public static let shared = ChildProcesses()

    /// How long a program may take to end by itself after it was asked to.
    private static let grace: TimeInterval = 0.35

    private let lock = NSLock()
    private var running: [ObjectIdentifier: Process] = [:]
    private var isClosed = false

    public init() {}

    /// Starts `process` and remembers it. Throws once Zeus is quitting, so nothing starts behind its back.
    public func run(_ process: Process) throws {
        try lock.withLock {
            guard !isClosed else { throw CancellationError() }
            try process.run()
            running = running.filter { $0.value.isRunning }
            running[ObjectIdentifier(process)] = process
        }
    }

    /// Asks `process` to end and forces it after a moment. It stays known until then, so quitting still reaches it.
    public func end(_ process: Process) {
        Self.end(process) { [self] in forget(process) }
    }

    public func forget(_ process: Process) {
        lock.withLock { _ = running.removeValue(forKey: ObjectIdentifier(process)) }
    }

    /// Asks `process` to end, forces it after a moment, and then calls `ended`. Does not wait.
    public static func end(_ process: Process, ended: @escaping @Sendable () -> Void) {
        guard process.isRunning else { return ended() }
        process.terminate()
        nonisolated(unsafe) let process = process
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + grace) {
            forceEnd(process)
            ended()
        }
    }

    /// Ends everything and waits for it. For quitting.
    public func endAll() {
        let processes = lock.withLock { () -> [Process] in
            isClosed = true
            defer { running = [:] }
            return Array(running.values)
        }
        for process in processes where process.isRunning { process.terminate() }
        let deadline = Date().addingTimeInterval(Self.grace)
        while Date() < deadline, processes.contains(where: \.isRunning) { Thread.sleep(forTimeInterval: 0.02) }
        processes.forEach(Self.forceEnd)
    }

    private static func forceEnd(_ process: Process) {
        guard process.isRunning, process.processIdentifier > 0 else { return }
        kill(process.processIdentifier, SIGKILL)
    }
}
