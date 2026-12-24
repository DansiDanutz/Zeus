import Foundation

public extension ZeusPaths {
    static var overlayIPCDirectory: URL {
        appSupportDirectory.appendingPathComponent("overlay-ipc", isDirectory: true)
    }
}

public enum OverlayIPCCommandKind: String, Codable, Sendable {
    case annotate
    case eraseAnnotation = "erase_annotation"
    case clearAnnotations = "clear_annotations"
    case ink
}

public struct OverlayIPCCommand: Codable, Sendable, Equatable {
    public let id: String
    public let attemptID: String?
    public let createdAtISO8601: String
    public let kind: OverlayIPCCommandKind
    public let annotation: ScreenAnnotation?
    public let eraseID: String?
    public let inkCommands: [InkCommand]?

    public init(
        id: String = UUID().uuidString,
        attemptID: String? = nil,
        createdAtISO8601: String = ISO8601DateFormatter().string(from: Date()),
        kind: OverlayIPCCommandKind,
        annotation: ScreenAnnotation? = nil,
        eraseID: String? = nil,
        inkCommands: [InkCommand]? = nil
    ) {
        self.id = id
        self.attemptID = attemptID
        self.createdAtISO8601 = createdAtISO8601
        self.kind = kind
        self.annotation = annotation
        self.eraseID = eraseID
        self.inkCommands = inkCommands
    }

    public func withAttemptID(_ attemptID: String) -> OverlayIPCCommand {
        OverlayIPCCommand(
            id: id,
            attemptID: attemptID,
            createdAtISO8601: createdAtISO8601,
            kind: kind,
            annotation: annotation,
            eraseID: eraseID,
            inkCommands: inkCommands
        )
    }

    public func validationError() -> String? {
        switch kind {
        case .annotate:
            return annotation == nil ? "Overlay annotate command is missing annotation payload." : nil
        case .eraseAnnotation:
            guard let eraseID, !ScreenAnnotation.normalizeID(eraseID).isEmpty else {
                return "Overlay erase_annotation command is missing a valid eraseID."
            }
            return nil
        case .clearAnnotations:
            return nil
        case .ink:
            guard let inkCommands, !inkCommands.isEmpty else {
                return "Overlay ink command is missing ink commands."
            }
            return nil
        }
    }

    public static func annotate(_ annotation: ScreenAnnotation) -> OverlayIPCCommand {
        OverlayIPCCommand(kind: .annotate, annotation: annotation)
    }

    public static func eraseAnnotation(id: String) -> OverlayIPCCommand {
        OverlayIPCCommand(kind: .eraseAnnotation, eraseID: id)
    }

    public static func clearAnnotations() -> OverlayIPCCommand {
        OverlayIPCCommand(kind: .clearAnnotations)
    }

    public static func ink(_ commands: [InkCommand]) -> OverlayIPCCommand {
        OverlayIPCCommand(kind: .ink, inkCommands: commands)
    }
}

public struct OverlayIPCAck: Codable, Sendable, Equatable {
    public let commandID: String
    public let attemptID: String?
    public let ok: Bool
    public let activeAnnotationCount: Int
    public let pid: Int32
    public let appliedAtISO8601: String
    public let error: String?

    public init(
        commandID: String,
        attemptID: String? = nil,
        ok: Bool,
        activeAnnotationCount: Int,
        pid: Int32,
        appliedAtISO8601: String = ISO8601DateFormatter().string(from: Date()),
        error: String? = nil
    ) {
        self.commandID = commandID
        self.attemptID = attemptID
        self.ok = ok
        self.activeAnnotationCount = activeAnnotationCount
        self.pid = pid
        self.appliedAtISO8601 = appliedAtISO8601
        self.error = error
    }
}

public struct OverlayIPCDeliveryResult: Sendable, Equatable {
    public let delivered: Bool
    public let ack: OverlayIPCAck?
    public let note: String?

    public init(delivered: Bool, ack: OverlayIPCAck?, note: String? = nil) {
        self.delivered = delivered
        self.ack = ack
        self.note = note
    }
}

private enum OverlayIPCHelpers {
    static func ensurePrivateDirectory(_ directory: URL) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            try fm.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } else {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        }
    }

    static func writePrivateJSON<T: Encodable>(_ value: T, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(value)
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func pruneStaleFiles(in directory: URL, maxAgeSeconds: TimeInterval = 120) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: []
        ) else {
            return
        }
        let cutoff = Date().addingTimeInterval(-maxAgeSeconds)
        for url in urls {
            let name = url.lastPathComponent
            guard name.hasSuffix(".cmd.json")
                || name.hasSuffix(".ack.json")
                || name.contains(".claimed-") else {
                continue
            }
            let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey])
            if let mtime = vals?.contentModificationDate, mtime < cutoff {
                try? fm.removeItem(at: url)
            }
        }
    }

    static func isSafeCommandID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 128 else { return false }
        return id.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57) // 0-9
                || (scalar.value >= 65 && scalar.value <= 90) // A-Z
                || (scalar.value >= 97 && scalar.value <= 122) // a-z
                || scalar == "-"
                || scalar == "_"
        }
    }
}

/// Sends live overlay commands from external helper processes (`zeus mcp`) to the running
/// `Zeus.app` instance via a private `0700` IPC mailbox + instant directory wakeup and waits
/// briefly for an acknowledgement.
public final class OverlayIPCClient: @unchecked Sendable {
    public static let defaultNotificationName = Notification.Name("dev.danslab.zeus.overlay.ipc")

    public let directory: URL
    public let notificationName: Notification.Name
    public let defaultWaitForAckMs: Int

    public init(
        directory: URL = ZeusPaths.overlayIPCDirectory,
        notificationName: Notification.Name = OverlayIPCClient.defaultNotificationName,
        defaultWaitForAckMs: Int = 750
    ) {
        self.directory = directory
        self.notificationName = notificationName
        self.defaultWaitForAckMs = max(40, defaultWaitForAckMs)
    }

    public func send(
        _ command: OverlayIPCCommand,
        waitForAckMs: Int? = nil
    ) async -> OverlayIPCDeliveryResult {
        let effectiveWaitMs = max(40, waitForAckMs ?? defaultWaitForAckMs)
        guard OverlayIPCHelpers.isSafeCommandID(command.id) else {
            return OverlayIPCDeliveryResult(
                delivered: false,
                ack: nil,
                note: "Invalid overlay IPC command identifier."
            )
        }
        if Task.isCancelled {
            return OverlayIPCDeliveryResult(
                delivered: false,
                ack: nil,
                note: "Overlay IPC delivery cancelled."
            )
        }
        do {
            try OverlayIPCHelpers.ensurePrivateDirectory(directory)
        } catch {
            return OverlayIPCDeliveryResult(
                delivered: false,
                ack: nil,
                note: "Could not prepare overlay IPC directory: \(error.localizedDescription)"
            )
        }

        OverlayIPCHelpers.pruneStaleFiles(in: directory)

        let attemptID = UUID().uuidString
        let outboundCommand = command.withAttemptID(attemptID)
        let cmdURL = directory.appendingPathComponent("\(attemptID).cmd.json")
        let ackURL = directory.appendingPathComponent("\(attemptID).ack.json")

        do {
            try OverlayIPCHelpers.writePrivateJSON(outboundCommand, to: cmdURL)
        } catch {
            return OverlayIPCDeliveryResult(
                delivered: false,
                ack: nil,
                note: "Failed to write overlay IPC command: \(error.localizedDescription)"
            )
        }

        DistributedNotificationCenter.default().postNotificationName(
            notificationName,
            object: nil,
            userInfo: ["id": command.id, "attemptID": attemptID],
            deliverImmediately: true
        )

        let clock = ContinuousClock()
        let deadline = clock.now + .milliseconds(effectiveWaitMs)
        let fm = FileManager.default

        while true {
            if Task.isCancelled {
                try? fm.removeItem(at: cmdURL)
                return OverlayIPCDeliveryResult(
                    delivered: false,
                    ack: nil,
                    note: "Overlay IPC delivery cancelled."
                )
            }
            if fm.fileExists(atPath: ackURL.path),
               let data = try? Data(contentsOf: ackURL),
               let ack = try? JSONDecoder().decode(OverlayIPCAck.self, from: data),
               ack.commandID == command.id,
               ack.attemptID == attemptID {
                try? fm.removeItem(at: ackURL)
                try? fm.removeItem(at: cmdURL)
                return OverlayIPCDeliveryResult(delivered: ack.ok, ack: ack, note: ack.error)
            }
            // A delayed poll can resume past the deadline with a valid ack
            // already on disk. Check it before deciding to stop waiting.
            let now = clock.now
            guard now < deadline else { break }
            do {
                try await clock.sleep(until: min(deadline, now + .milliseconds(15)))
            } catch {
                try? fm.removeItem(at: cmdURL)
                return OverlayIPCDeliveryResult(
                    delivered: false,
                    ack: nil,
                    note: "Overlay IPC delivery cancelled."
                )
            }
        }

        // Clean up unconsumed command so a later Zeus launch doesn't replay stale annotations.
        try? fm.removeItem(at: cmdURL)
        return OverlayIPCDeliveryResult(
            delivered: false,
            ack: nil,
            note: "Zeus.app overlay did not acknowledge within \(effectiveWaitMs)ms; launch Zeus.app to display live annotations on screen."
        )
    }
}

/// Runs inside `Zeus.app` on `@MainActor`, waking via `DispatchSource` filesystem events and
/// `DistributedNotificationCenter` to apply external overlay commands and write acknowledgements.
@MainActor
public final class OverlayIPCReceiver {
    private final class Resources: @unchecked Sendable {
        let lock = NSLock()
        var observer: (any NSObjectProtocol)?
        var directorySource: (any DispatchSourceFileSystemObject)?
        var notificationName: Notification.Name

        init(notificationName: Notification.Name) {
            self.notificationName = notificationName
        }
    }

    public let directory: URL
    public let notificationName: Notification.Name
    private let onCommand: @MainActor (OverlayIPCCommand) -> Int
    private let resources: Resources
    private var isRunning: Bool = false
    private var startGeneration: UInt64 = 0

    public init(
        directory: URL = ZeusPaths.overlayIPCDirectory,
        notificationName: Notification.Name = OverlayIPCClient.defaultNotificationName,
        onCommand: @escaping @MainActor (OverlayIPCCommand) -> Int
    ) {
        self.directory = directory
        self.notificationName = notificationName
        self.onCommand = onCommand
        self.resources = Resources(notificationName: notificationName)
    }

    deinit {
        Self.tearDown(resources: resources)
    }

    public func start() {
        stop()
        do {
            try OverlayIPCHelpers.ensurePrivateDirectory(directory)
        } catch {
            return
        }

        startGeneration &+= 1
        isRunning = true
        let generation = startGeneration

        Self.installWatchers(
            directory: directory,
            notificationName: notificationName,
            generation: generation,
            receiver: self,
            resources: resources
        )

        drainPendingCommands()
    }

    public func stop() {
        isRunning = false
        startGeneration &+= 1
        Self.tearDown(resources: resources)
    }

    public func drainPendingCommands() {
        let fm = FileManager.default
        OverlayIPCHelpers.pruneStaleFiles(in: directory)

        guard let entries = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        let cmdFiles = entries
            .filter { $0.lastPathComponent.hasSuffix(".cmd.json") }
            .sorted { lhs, rhs in
                let lm = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let rm = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if lm != rm { return lm < rm }
                return lhs.lastPathComponent < rhs.lastPathComponent
            }

        for cmdURL in cmdFiles {
            let claimURL = directory.appendingPathComponent(
                ".\(cmdURL.lastPathComponent).claimed-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)"
            )
            do {
                try fm.moveItem(at: cmdURL, to: claimURL)
            } catch {
                // Another receiver or sender timeout cleanup already claimed/removed this command.
                continue
            }
            defer { try? fm.removeItem(at: claimURL) }

            guard let data = try? Data(contentsOf: claimURL),
                  let command = try? JSONDecoder().decode(OverlayIPCCommand.self, from: data),
                  OverlayIPCHelpers.isSafeCommandID(command.id) else {
                continue
            }

            let safeAttemptKey: String?
            if let attemptID = command.attemptID {
                guard OverlayIPCHelpers.isSafeCommandID(attemptID) else { continue }
                safeAttemptKey = attemptID
            } else {
                safeAttemptKey = nil
            }
            let ackKey = safeAttemptKey ?? command.id
            let ackURL = directory.appendingPathComponent("\(ackKey).ack.json")

            if let validationError = command.validationError() {
                let ack = OverlayIPCAck(
                    commandID: command.id,
                    attemptID: command.attemptID,
                    ok: false,
                    activeAnnotationCount: 0,
                    pid: ProcessInfo.processInfo.processIdentifier,
                    error: validationError
                )
                try? OverlayIPCHelpers.writePrivateJSON(ack, to: ackURL)
                continue
            }

            let activeCount = onCommand(command)
            let ack = OverlayIPCAck(
                commandID: command.id,
                attemptID: command.attemptID,
                ok: true,
                activeAnnotationCount: activeCount,
                pid: ProcessInfo.processInfo.processIdentifier
            )
            try? OverlayIPCHelpers.writePrivateJSON(ack, to: ackURL)
        }
    }

    private struct TeardownPayload: @unchecked Sendable {
        let observer: (any NSObjectProtocol)?
        let source: (any DispatchSourceFileSystemObject)?
    }

    private nonisolated static func installWatchers(
        directory: URL,
        notificationName: Notification.Name,
        generation: UInt64,
        receiver: OverlayIPCReceiver,
        resources: Resources
    ) {
        let wake: @Sendable () -> Void = { [weak receiver] in
            Task { @MainActor [weak receiver] in
                guard let receiver, receiver.isRunning, receiver.startGeneration == generation else { return }
                receiver.drainPendingCommands()
            }
        }
        let observer = DistributedNotificationCenter.default().addObserver(
            forName: notificationName,
            object: nil,
            queue: nil
        ) { _ in wake() }

        var dirSource: (any DispatchSourceFileSystemObject)?
        let fd = open(directory.path, O_EVTONLY)
        if fd >= 0 {
            let watchQueue = DispatchQueue(label: "dev.danslab.zeus.overlay-ipc.watch", qos: .userInteractive)
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .rename, .extend],
                queue: watchQueue
            )
            // Registration is asynchronous. Once armed, drain any writes
            // that raced the initial scan in start().
            source.setRegistrationHandler(handler: wake)
            source.setEventHandler(handler: wake)
            source.setCancelHandler {
                close(fd)
            }
            source.resume()
            dirSource = source
        }

        resources.lock.withLock {
            resources.observer = observer
            resources.directorySource = dirSource
        }
    }

    private nonisolated static func tearDown(resources: Resources) {
        let payload: TeardownPayload = resources.lock.withLock {
            let captured = TeardownPayload(observer: resources.observer, source: resources.directorySource)
            resources.observer = nil
            resources.directorySource = nil
            return captured
        }
        if let observer = payload.observer {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
        if let source = payload.source {
            source.cancel()
        }
    }
}
