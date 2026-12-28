import Darwin
import Foundation
import Synchronization
import ZeusCore

/// One program that Zeus runs for a step. What it prints can be read while it still runs.
final class ToolProcess: @unchecked Sendable {
    enum Ending: Equatable { case exited(Int32), timedOut, cancelled }

    private struct State {
        var output = Data()
        var errors = Data()
        var openPipes = 2
        var ending: Ending?
        var replyPipe: FileHandle?

        // The MCP waiter and deadline timer share one reader. At the cutoff, keep
        // bytes already in the pipe even if the waiter has not been scheduled.
        mutating func readReply(finish: Bool = false) {
            guard let replyPipe else { return }
            defer { if finish { self.replyPipe = nil } }
            // A single nonblocking read takes a snapshot without chasing a live writer.
            var bytes = [UInt8](repeating: 0, count: 256 * 1024)
            let count = bytes.withUnsafeMutableBytes { buffer in
                Darwin.read(replyPipe.fileDescriptor, buffer.baseAddress, buffer.count)
            }
            if count > 0, output.count + errors.count < ToolProcess.mostBytes {
                output.append(contentsOf: bytes.prefix(count))
            }
        }
    }

    /// More than this is never kept, so a program that prints forever cannot fill the memory.
    private static let mostBytes = 32 * 1_024 * 1_024
    private static let pollInterval = Duration.milliseconds(25)
    /// A program left in the background keeps the pipes open, and is not waited for.
    private static let drainTime = Duration.milliseconds(500)

    private let process = Process()
    private let input = Pipe()
    private let inputQueue = DispatchQueue(label: "zeus.tool.input")
    private let state = Mutex(State())

    init(executable: String, arguments: [String], folder: String?, environment: [String: String]) {
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        // An app is started in "/", where nobody keeps anything.
        process.currentDirectoryURL = folder.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            ?? FileManager.default.homeDirectoryForCurrentUser
    }

    var output: Data { state.withLock { $0.readReply(); return $0.output } }
    var errors: Data { state.withLock { $0.errors } }
    var isRunning: Bool { process.isRunning }

    func start(outputDeadline: ContinuousClock.Instant? = nil) throws {
        let output = Pipe(), errors = Pipe()
        (process.standardOutput, process.standardError, process.standardInput) = (output, errors, input)
        // A program that ended already must surface as a write error, not as SIGPIPE ending Zeus.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        if let outputDeadline {
            let handle = output.fileHandleForReading
            let fd = handle.fileDescriptor
            guard fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) != -1 else {
                throw POSIXError(.EIO)
            }
            state.withLock {
                $0.openPipes -= 1
                if outputDeadline > .now { $0.replyPipe = handle }
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: Self.dispatchTime(outputDeadline)) { [weak self] in
                self?.state.withLock { $0.readReply(finish: true) }
            }
        } else {
            collect(output) { $0.output.append($1) }
        }
        collect(errors) { $0.errors.append($1) }
        do { try ChildProcesses.shared.run(process) } catch {
            for pipe in [output, errors] { pipe.fileHandleForReading.readabilityHandler = nil }
            throw error
        }
    }

    private func collect(_ pipe: Pipe, _ add: @escaping @Sendable (inout State, Data) -> Void) {
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self, !data.isEmpty else {
                handle.readabilityHandler = nil
                self?.state.withLock { $0.openPipes -= 1 }
                return
            }
            state.withLock { if $0.output.count + $0.errors.count < Self.mostBytes { add(&$0, data) } }
        }
    }

    /// Does not wait: a program may print a lot before it reads its input.
    func write(_ data: Data) {
        let handle = input.fileHandleForWriting
        inputQueue.async { try? handle.write(contentsOf: data) }
    }

    func closeInput() {
        let handle = input.fileHandleForWriting
        inputQueue.async { try? handle.close() }
    }

    /// Waits until `isEnough` or the program ends. Nil when it was enough.
    func wait(until deadline: ContinuousClock.Instant, isEnough: () -> Bool = { false }) async -> Ending? {
        await withTaskCancellationHandler {
            await poll(until: deadline, isEnough: isEnough)
        } onCancel: {
            self.end(reason: .cancelled)
        }
    }

    private static func dispatchTime(_ deadline: ContinuousClock.Instant) -> DispatchTime {
        let remaining = ContinuousClock.now.duration(to: deadline).components
        return .now() + max(0, Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18)
    }

    private func poll(until deadline: ContinuousClock.Instant, isEnough: () -> Bool) async -> Ending? {
        // The cooperative executor can stall for seconds while the child keeps running.
        // Each MCP exchange shares the same absolute deadline.
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        timer.schedule(deadline: Self.dispatchTime(deadline))
        timer.setEventHandler { [weak self] in self?.end(reason: .timedOut) }
        timer.resume()
        defer { timer.cancel() }
        while true {
            let enough = isEnough()
            let ending = state.withLock { $0.ending }
            if enough { return nil }
            if ending == .cancelled { return isEnough() ? nil : .cancelled }
            if ending == nil, !process.isRunning { break }
            if ending == .timedOut || ContinuousClock.now >= deadline {
                // A reply may have arrived between the first read and the timer firing.
                return isEnough() ? nil : .timedOut
            }
            if Task.isCancelled { return .cancelled }
            try? await Task.sleep(for: Self.pollInterval)
        }
        ChildProcesses.shared.forget(process)
        let drained = ContinuousClock.now + Self.drainTime
        while state.withLock({ $0.openPipes > 0 }), ContinuousClock.now < drained, !Task.isCancelled {
            try? await Task.sleep(for: Self.pollInterval)
        }
        let ending = state.withLock { $0.ending }
        return isEnough() ? nil : (ending ?? .exited(process.terminationStatus))
    }

    /// Ends the program together with everything it started. Each one has a group of its own.
    func end(reason: Ending = .cancelled) {
        let shouldEnd = state.withLock { state in
            guard state.ending == nil, reason != .timedOut || process.isRunning else { return false }
            state.readReply(finish: true)
            state.ending = reason
            return true
        }
        guard shouldEnd else { return }
        let group = process.processIdentifier
        if process.isRunning, group > 0, getpgid(group) == group {
            kill(-group, SIGTERM)
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.35) { kill(-group, SIGKILL) }
        }
        ChildProcesses.shared.end(process)
    }
}
