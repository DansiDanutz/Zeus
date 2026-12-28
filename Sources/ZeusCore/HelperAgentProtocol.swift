import Foundation

/// Shared identity and IPC constants for the `ZeusHelper` launch agent.
public enum ZeusHelperConstants {
    public static let machServiceName = "com.danslab.zeus.agent"
    public static let bundleIdentifier = "com.danslab.zeus.agent"
    public static let mainAppBundleIdentifier = "dev.danslab.zeus"
    public static let helperExecutableName = "ZeusHelper"
    public static let helperAppName = "ZeusHelper.app"
    public static let helperAppRelativePath = "Contents/SharedSupport/ZeusHelper.app"
    public static let launchAgentPlistName = "com.danslab.zeus.agent.plist"
    public static let sharedDefaultsSuite = "dev.danslab.zeus.shared"
    public static let hotkeyNotificationName = Notification.Name("com.danslab.zeus.agent.hotkey")
    public static let hotkeyActionKey = "action"
    public static let pendingActionKey = "pendingHotkeyAction"
    public static let borrowingSuspendedKey = "borrowingSuspended"
    public static let lastSyncRequestKey = "lastSyncRequest"
    public static let borrowedShortcutsKey = "borrowedSystemShortcuts"
    public static let pendingActionFreshness: TimeInterval = 3.0

    /// Skydive borrows Spotlight and the previous/next input-source shortcuts.
    /// Zeus also allows borrowing Finder Spotlight and the legacy Spotlight symbol.
    public static let borrowableSymbolIDs: Set<Int> = [60, 61, 64, 65, 163]

    public static let voiceAction = "voice"
    public static let commandAction = "command"

    /// Signed client identities allowed to drive the privileged helper. The CLI
    /// binary is signed with the identifier `zeus`; the app and helper use their
    /// bundle identifiers.
    public static let clientIdentifiers = ["dev.danslab.zeus", "zeus", "com.danslab.zeus.agent"]

    /// Builds an XPC code-signing requirement that pins clients to the Zeus
    /// binaries and, when signed with a team, to the same Apple Developer Team ID.
    public static func clientCodeSigningRequirement(teamIdentifier: String?) -> String {
        let identifiers = clientIdentifiers
            .map { "identifier \"\($0)\"" }
            .joined(separator: " or ")
        let base = "(\(identifiers))"
        guard let teamIdentifier, !teamIdentifier.isEmpty else { return base }
        return "\(base) and anchor apple generic and certificate leaf[subject.OU] = \"\(teamIdentifier)\""
    }
}

public struct HelperHotkeyAction: Codable, Sendable, Equatable {
    public var action: String
    public var timestamp: Date

    public init(action: String, timestamp: Date = Date()) {
        self.action = action
        self.timestamp = timestamp
    }

    public func isFresh(now: Date = Date()) -> Bool {
        let age = now.timeIntervalSince(timestamp)
        return age >= -0.5 && age <= ZeusHelperConstants.pendingActionFreshness
    }
}

public struct HelperSyncRequest: Codable, Sendable, Equatable {
    public var voiceHotkey: String
    public var commandHotkey: String
    public var borrowSystemConflicts: Bool

    public static func saved(in defaults: UserDefaults?) -> Self? {
        guard let defaults, let data = defaults.data(forKey: ZeusHelperConstants.lastSyncRequestKey),
              var request = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        if defaults.bool(forKey: ZeusHelperConstants.borrowingSuspendedKey) {
            request.borrowSystemConflicts = false
        }
        return request
    }

    public init(voiceHotkey: String, commandHotkey: String, borrowSystemConflicts: Bool) {
        self.voiceHotkey = voiceHotkey
        self.commandHotkey = commandHotkey
        self.borrowSystemConflicts = borrowSystemConflicts
    }
}

public struct HelperBorrowedShortcut: Codable, Sendable, Equatable, Identifiable {
    public var symbolID: Int
    public var name: String
    public var shortcut: String
    public var borrowedAt: Date

    public var id: Int { symbolID }

    public init(symbolID: Int, name: String, shortcut: String, borrowedAt: Date = Date()) {
        self.symbolID = symbolID
        self.name = name
        self.shortcut = shortcut
        self.borrowedAt = borrowedAt
    }
}

/// Uniform JSON reply for every helper XPC call.
public struct HelperResponse: Codable, Sendable, Equatable {
    public var ok: Bool
    public var helperVersion: String
    public var registeredVoiceHotkey: String?
    public var registeredCommandHotkey: String?
    public var borrowedShortcuts: [HelperBorrowedShortcut]
    public var conflicts: [ShortcutConflict]
    public var message: String?

    public init(
        ok: Bool,
        helperVersion: String = zeusVersion,
        registeredVoiceHotkey: String? = nil,
        registeredCommandHotkey: String? = nil,
        borrowedShortcuts: [HelperBorrowedShortcut] = [],
        conflicts: [ShortcutConflict] = [],
        message: String? = nil
    ) {
        self.ok = ok
        self.helperVersion = helperVersion
        self.registeredVoiceHotkey = registeredVoiceHotkey
        self.registeredCommandHotkey = registeredCommandHotkey
        self.borrowedShortcuts = borrowedShortcuts
        self.conflicts = conflicts
        self.message = message
    }

    public var hasRegisteredHotkeys: Bool {
        registeredVoiceHotkey != nil || registeredCommandHotkey != nil
    }

    public static func failure(_ message: String) -> HelperResponse {
        HelperResponse(ok: false, message: message)
    }

    public func encoded() -> Data? {
        try? JSONEncoder().encode(self)
    }

    public static func decoded(from data: Data) -> HelperResponse? {
        try? JSONDecoder().decode(HelperResponse.self, from: data)
    }
}

@objc public protocol ZeusHelperXPCProtocol {
    func ping(_ reply: @escaping (Data) -> Void)
    func status(_ reply: @escaping (Data) -> Void)
    func sync(_ request: Data, reply: @escaping (Data) -> Void)
    func restoreBorrowed(_ reply: @escaping (Data) -> Void)
    func consumePendingAction(_ reply: @escaping (Data) -> Void)
}

/// Synchronous XPC client used by the app, CLI, and tests. Each call opens a
/// short-lived connection so a hung helper can never wedge callers.
public final class ZeusHelperClient {
    public let machServiceName: String

    public init(machServiceName: String = ZeusHelperConstants.machServiceName) {
        self.machServiceName = machServiceName
    }

    public func ping(timeout: TimeInterval = 0.8) -> HelperResponse? {
        call(timeout: timeout) { $0.ping($1) }
    }

    public func status(timeout: TimeInterval = 1.5) -> HelperResponse? {
        call(timeout: timeout) { $0.status($1) }
    }

    public func sync(_ request: HelperSyncRequest, timeout: TimeInterval = 2.5) -> HelperResponse? {
        guard let data = try? JSONEncoder().encode(request) else { return nil }
        return call(timeout: timeout) { $0.sync(data, reply: $1) }
    }

    public func restoreBorrowed(timeout: TimeInterval = 2.5) -> HelperResponse? {
        guard let data = callData(timeout: timeout, invoke: { $0.restoreBorrowed($1) }) else {
            return nil
        }
        return HelperResponse.decoded(from: data)
    }

    /// Fetches and clears the helper's in-memory pending hotkey action. The
    /// distributed notification is only a wake-up hint; the action itself always
    /// arrives over the code-signing-restricted XPC connection.
    public func consumePendingAction(timeout: TimeInterval = 0.8) -> HelperHotkeyAction? {
        guard let data = callData(timeout: timeout, invoke: { $0.consumePendingAction($1) }),
              !data.isEmpty else {
            return nil
        }
        return try? JSONDecoder().decode(HelperHotkeyAction.self, from: data)
    }

    private func callData(
        timeout: TimeInterval,
        invoke: (ZeusHelperXPCProtocol, @escaping (Data) -> Void) -> Void
    ) -> Data? {
        let connection = NSXPCConnection(machServiceName: machServiceName, options: [])
        connection.remoteObjectInterface = NSXPCInterface(with: ZeusHelperXPCProtocol.self)
        let semaphore = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var responseData: Data?

        connection.interruptionHandler = { semaphore.signal() }
        connection.invalidationHandler = { semaphore.signal() }
        connection.resume()
        defer { connection.invalidate() }

        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ _ in
            semaphore.signal()
        }) as? ZeusHelperXPCProtocol else {
            return nil
        }

        invoke(proxy) { data in
            lock.lock()
            responseData = data
            lock.unlock()
            semaphore.signal()
        }

        guard semaphore.wait(timeout: .now() + timeout) == .success else {
            return nil
        }
        lock.lock()
        defer { lock.unlock() }
        return responseData
    }

    private func call(
        timeout: TimeInterval,
        invoke: (ZeusHelperXPCProtocol, @escaping (Data) -> Void) -> Void
    ) -> HelperResponse? {
        guard let data = callData(timeout: timeout, invoke: invoke) else { return nil }
        return HelperResponse.decoded(from: data)
    }
}
