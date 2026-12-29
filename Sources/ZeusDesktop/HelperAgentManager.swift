import Foundation
import ServiceManagement
import ZeusCore

public enum HelperServiceState: String, Sendable, Equatable {
    case notRegistered
    case enabled
    case requiresApproval
    case notFound
    case unavailable
}

public struct HelperAgentStatus: Sendable, Equatable {
    public var serviceState: HelperServiceState
    public var reachable: Bool
    public var helperVersion: String?
    public var registeredVoiceHotkey: String?
    public var registeredCommandHotkey: String?
    public var borrowedShortcuts: [HelperBorrowedShortcut]
    public var conflicts: [ShortcutConflict]
    public var lastError: String?
    public var updatedAt: Date

    public init(
        serviceState: HelperServiceState,
        reachable: Bool,
        helperVersion: String? = nil,
        registeredVoiceHotkey: String? = nil,
        registeredCommandHotkey: String? = nil,
        borrowedShortcuts: [HelperBorrowedShortcut] = [],
        conflicts: [ShortcutConflict] = [],
        lastError: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.serviceState = serviceState
        self.reachable = reachable
        self.helperVersion = helperVersion
        self.registeredVoiceHotkey = registeredVoiceHotkey
        self.registeredCommandHotkey = registeredCommandHotkey
        self.borrowedShortcuts = borrowedShortcuts
        self.conflicts = conflicts
        self.lastError = lastError
        self.updatedAt = updatedAt
    }

    public var hasRegisteredHotkeys: Bool {
        registeredVoiceHotkey != nil || registeredCommandHotkey != nil
    }

    public var isVersionStale: Bool {
        reachable && HelperAgentManager.shouldUpgradeHelper(runningVersion: helperVersion)
    }

    public var restoreFailed = false
    /// macOS has not confirmed the last shortcut change, so it can be tried again.
    public var reloadPending = false
    public var canRestoreShortcuts: Bool {
        restoreFailed || reloadPending || !borrowedShortcuts.isEmpty
    }

    public var summaryText: String {
        if restoreFailed { return lastError ?? SystemShortcutBorrower.restoreFailure }
        if reachable, !hasRegisteredHotkeys, let lastError { return lastError }
        if reachable {
            let voice = registeredVoiceHotkey.map { ShortcutSpec(shortcut: $0)?.displaySymbol ?? $0 } ?? "off"
            let command = registeredCommandHotkey.map { ShortcutSpec(shortcut: $0)?.displaySymbol ?? $0 } ?? "off"
            let versionLabel = helperVersion.flatMap { $0.isEmpty ? nil : $0 } ?? zeusVersion
            var text = "Shortcuts are on: \(command) opens Zeus, \(voice) starts voice"
            if !borrowedShortcuts.isEmpty {
                text += " · \(borrowedShortcuts.count) taken over from macOS"
            }
            if isVersionStale {
                text += " (helper v\(versionLabel), upgrade to v\(zeusVersion) available)"
            }
            return text
        }
        switch serviceState {
        case .requiresApproval:
            return "Allow Zeus in System Settings → General → Login Items"
        case .enabled:
            return lastError ?? "The shortcut helper does not answer. Shortcuts work while Zeus is open."
        case .notRegistered:
            return "The shortcut helper is not set up. Shortcuts work while Zeus is open."
        case .notFound:
            return "This build has no shortcut helper. Shortcuts work while Zeus is open."
        case .unavailable:
            return lastError ?? "The shortcut helper is unavailable. Shortcuts work while Zeus is open."
        }
    }
}

/// Manages the `com.danslab.zeus.agent` LaunchAgent / XPC helper.
public enum HelperAgentManager {
    /// The `.app` bundle hosting the current process. Falls back to walking up
    /// from the executable for nested CLI binaries (`Zeus.app/Contents/Helpers/zeus`).
    public static func hostAppBundleURL() -> URL? {
        if Bundle.main.bundleURL.pathExtension == "app" {
            return Bundle.main.bundleURL
        }
        var cursor = URL(fileURLWithPath: CommandLine.arguments[0])
            .resolvingSymlinksInPath()
            .deletingLastPathComponent()
        for _ in 0..<6 {
            if cursor.pathExtension == "app" { return cursor }
            let parent = cursor.deletingLastPathComponent()
            if parent.path == cursor.path { break }
            cursor = parent
        }
        return nil
    }

    public static func embeddedPlistURL() -> URL? {
        guard let appBundle = hostAppBundleURL() else { return nil }
        let url = appBundle
            .appendingPathComponent("Contents/Library/LaunchAgents/\(ZeusHelperConstants.launchAgentPlistName)")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    public static func service() -> SMAppService {
        SMAppService.agent(plistName: ZeusHelperConstants.launchAgentPlistName)
    }

    public static func serviceState() -> HelperServiceState {
        guard embeddedPlistURL() != nil else { return .notFound }
        switch service().status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        // SMAppService reports `.notFound` until an embedded agent is registered
        // for the first time, so both states mean "needs registration" here.
        case .notFound, .notRegistered: return .notRegistered
        @unknown default: return .unavailable
        }
    }

    @discardableResult
    public static func registerIfEmbedded() -> String? {
        guard embeddedPlistURL() != nil else { return nil }
        let service = service()
        guard service.status == .notRegistered || service.status == .notFound else { return nil }
        do {
            try service.register()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    @discardableResult
    public static func unregister() -> String? {
        guard embeddedPlistURL() != nil else {
            return "ZeusHelper is not embedded in this build"
        }
        // Return any borrowed macOS shortcuts before the agent goes away.
        if restoreBorrowed().restoreFailed { return SystemShortcutBorrower.restoreFailure }
        do {
            try service().unregister()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    public static func status(timeout: TimeInterval = 1.5) -> HelperAgentStatus {
        addingRecovery(to: currentStatus(timeout: timeout), from: SystemShortcutBorrower())
    }

    /// Adds what is still to be put right, from the preferences the app, CLI and helper share.
    /// A helper that answers reports its own borrowed shortcuts, but may not know of a restore that failed without it.
    static func addingRecovery(to status: HelperAgentStatus, from borrower: SystemShortcutBorrower) -> HelperAgentStatus {
        var result = status
        result.reloadPending = borrower.reloadPending
        if borrower.restoreFailed {
            result.restoreFailed = true
            result.lastError = SystemShortcutBorrower.restoreFailure
        }
        guard !status.reachable else { return result }
        result.borrowedShortcuts = borrower.activeBorrowed()
        return result
    }

    /// The same for the helper's own answer, which the command line prints.
    public static func addingRecovery(to response: HelperResponse, from borrower: SystemShortcutBorrower = SystemShortcutBorrower()) -> HelperResponse {
        guard borrower.restoreFailed else { return response }
        var result = response
        (result.ok, result.message) = (false, SystemShortcutBorrower.restoreFailure)
        return result
    }

    /// What the command line reports when the helper does not answer.
    public static func noAnswer(from borrower: SystemShortcutBorrower = SystemShortcutBorrower()) -> HelperResponse {
        .failure("helper not reachable" + (borrower.restoreFailed ? ". \(SystemShortcutBorrower.restoreFailure)" : ""))
    }

    private static func currentStatus(timeout: TimeInterval) -> HelperAgentStatus {
        let state = serviceState()
        if let response = ZeusHelperClient().status(timeout: timeout) {
            return makeStatus(response: response, state: serviceState(), reachable: true)
        }
        return HelperAgentStatus(
            serviceState: state,
            reachable: false,
            lastError: unreachableMessage(state),
            updatedAt: Date()
        )
    }

    public static func shouldUpgradeHelper(
        runningVersion: String?,
        expectedVersion: String = zeusVersion
    ) -> Bool {
        guard let v = runningVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
              !v.isEmpty else {
            return false
        }
        return v != expectedVersion
    }

    @discardableResult
    private static func relaunchEmbeddedAgent() -> String? {
        guard embeddedPlistURL() != nil else { return nil }
        // Release macOS shortcuts before the old helper can disappear. The replacement
        // borrows them again only after it answers and receives a fresh sync.
        if restoreBorrowed().restoreFailed { return SystemShortcutBorrower.restoreFailure }
        let svc = service()
        if svc.status == .enabled || svc.status == .requiresApproval {
            try? svc.unregister()
        }
        var registrationError: String?
        do {
            try svc.register()
        } catch {
            registrationError = error.localizedDescription
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["kickstart", "-k", "gui/\(geteuid())/\(ZeusHelperConstants.machServiceName)"]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        do {
            try process.run()
            let deadline = Date().addingTimeInterval(2.0)
            while process.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
            if process.isRunning {
                process.terminate()
            }
        } catch {
            // Best-effort kickstart; SMAppService registration above handles cold launches.
        }
        return registrationError
    }

    static func syncReplacement(status: HelperResponse?, sync: () -> HelperResponse?) -> HelperResponse? {
        guard let status, status.helperVersion == zeusVersion,
              let reply = sync(), reply.helperVersion == zeusVersion, reply.ok else { return nil }
        return reply
    }

    public static func resolvePostRestartStatus(
        latestResponse: HelperResponse?,
        serviceState: HelperServiceState,
        registrationError: String? = nil
    ) -> HelperAgentStatus {
        if let latestResponse {
            return makeStatus(response: latestResponse, state: serviceState, reachable: true)
        }
        return HelperAgentStatus(
            serviceState: serviceState,
            reachable: false,
            lastError: registrationError ?? unreachableMessage(serviceState),
            updatedAt: Date()
        )
    }

    /// Forces an embedded helper relaunch and re-syncs shortcuts.
    public static func restartHelper(
        voiceHotkey: String,
        commandHotkey: String,
        borrowSystemConflicts: Bool
    ) -> HelperAgentStatus {
        if embeddedPlistURL() != nil, let error = relaunchEmbeddedAgent() {
            let status = HelperAgentStatus(serviceState: serviceState(), reachable: false, lastError: error)
            return addingRecovery(to: status, from: SystemShortcutBorrower())
        }
        return syncShortcuts(
            voiceHotkey: voiceHotkey,
            commandHotkey: commandHotkey,
            borrowSystemConflicts: borrowSystemConflicts
        )
    }

    /// Ensures the helper is registered, syncs the configured shortcuts, and
    /// optionally borrows conflicting Spotlight/input-source shortcuts.
    public static func syncShortcuts(
        voiceHotkey: String,
        commandHotkey: String,
        borrowSystemConflicts: Bool
    ) -> HelperAgentStatus {
        let status = requestSync(voiceHotkey: voiceHotkey, commandHotkey: commandHotkey,
                                 borrowSystemConflicts: borrowSystemConflicts)
        return addingRecovery(to: status, from: SystemShortcutBorrower())
    }

    private static func requestSync(
        voiceHotkey: String,
        commandHotkey: String,
        borrowSystemConflicts: Bool
    ) -> HelperAgentStatus {
        let client = ZeusHelperClient()
        let request = HelperSyncRequest(
            voiceHotkey: ShortcutNormalizer.normalizeShortcut(voiceHotkey),
            commandHotkey: ShortcutNormalizer.normalizeShortcut(commandHotkey),
            borrowSystemConflicts: borrowSystemConflicts
        )

        if let response = client.sync(request, timeout: 1.0) {
            if shouldUpgradeHelper(runningVersion: response.helperVersion), embeddedPlistURL() != nil {
                let registrationError = relaunchEmbeddedAgent()
                let upgradeDeadline = Date().addingTimeInterval(2.5)
                repeat {
                    Thread.sleep(forTimeInterval: 0.15)
                    if let refreshed = syncReplacement(status: client.status(timeout: 0.8), sync: {
                        client.sync(request, timeout: 0.8)
                    }) {
                        return makeStatus(response: refreshed, state: serviceState(), reachable: true)
                    }
                } while Date() < upgradeDeadline
                return resolvePostRestartStatus(
                    latestResponse: nil,
                    serviceState: serviceState(),
                    registrationError: registrationError
                )
            }
            return makeStatus(response: response, state: serviceState(), reachable: true)
        }

        var registrationError: String?
        if embeddedPlistURL() != nil {
            let service = service()
            if service.status == .notRegistered || service.status == .notFound {
                do {
                    try service.register()
                } catch {
                    registrationError = error.localizedDescription
                }
            }
        }

        let deadline = Date().addingTimeInterval(2.0)
        repeat {
            if let response = client.sync(request, timeout: 0.8) {
                return makeStatus(response: response, state: serviceState(), reachable: true)
            }
            Thread.sleep(forTimeInterval: 0.15)
        } while Date() < deadline

        let state = serviceState()
        return HelperAgentStatus(
            serviceState: state,
            reachable: false,
            lastError: registrationError ?? unreachableMessage(state),
            updatedAt: Date()
        )
    }

    public static func restoreBorrowed() -> HelperAgentStatus {
        let client = ZeusHelperClient()
        if let response = client.restoreBorrowed(timeout: 1.5) {
            var status = makeStatus(response: response, state: serviceState(), reachable: true)
            status.restoreFailed = !response.ok
            return status
        }
        guard let restored = restoreLocally(defaults: UserDefaults(suiteName: ZeusHelperConstants.sharedDefaultsSuite),
                                      borrower: SystemShortcutBorrower()) else {
            var status = HelperAgentStatus(serviceState: serviceState(), reachable: false, lastError: SystemShortcutBorrower.restoreFailure)
            status.restoreFailed = true
            return status
        }
        let state = serviceState()
        return HelperAgentStatus(
            serviceState: state,
            reachable: false,
            lastError: restored.isEmpty
                ? unreachableMessage(state)
                : "Restored \(restored.count) borrowed shortcut(s) locally; helper not running",
            updatedAt: Date()
        )
    }

    public static func restoreLocally(defaults: UserDefaults?, borrower: SystemShortcutBorrower) -> [HelperBorrowedShortcut]? {
        guard let defaults else { return nil }
        // Only the helper owns the saved hotkeys. A CLI sync may be updating them now.
        defaults.set(true, forKey: ZeusHelperConstants.borrowingSuspendedKey)
        guard defaults.synchronize() else {
            borrower.recordRestore(failed: true)
            return nil
        }
        return borrower.restoreChecked()
    }

    private static func makeStatus(
        response: HelperResponse,
        state: HelperServiceState,
        reachable: Bool
    ) -> HelperAgentStatus {
        var status = HelperAgentStatus(
            serviceState: state,
            reachable: reachable,
            helperVersion: response.helperVersion,
            registeredVoiceHotkey: response.registeredVoiceHotkey,
            registeredCommandHotkey: response.registeredCommandHotkey,
            borrowedShortcuts: response.borrowedShortcuts,
            conflicts: response.conflicts,
            lastError: response.ok ? nil : response.message,
            updatedAt: Date()
        )
        status.restoreFailed = !response.ok && response.message == SystemShortcutBorrower.restoreFailure
        return status
    }

    private static func unreachableMessage(_ state: HelperServiceState) -> String {
        switch state {
        case .requiresApproval:
            return "Helper registration requires approval in System Settings → General → Login Items"
        case .notRegistered:
            return "Helper could not be registered; using in-process hotkeys"
        case .notFound:
            return "Helper not embedded in this build; using in-process hotkeys"
        case .enabled:
            return "Helper is registered but did not respond; using in-process hotkeys"
        case .unavailable:
            return "Helper is unavailable; using in-process hotkeys"
        }
    }
}

/// Main-thread state for the helper. A requested shortcut is not a registration.
package struct HelperShortcutState {
    package private(set) var generation: UInt64 = 0
    package private(set) var status = HelperResponse(ok: true)
    private var hotkeyRejected = false

    /// The sync failed, or macOS refused a requested shortcut. Both may work a moment later at startup.
    package var needsReplay: Bool { !status.ok || hotkeyRejected }

    package init() {}

    package mutating func supersedeReplay() { generation &+= 1 }

    package func retryDelay(for token: UInt64, attempt: Int) -> TimeInterval? {
        guard token == generation, attempt < 2 else { return nil }
        return attempt == 0 ? 0.5 : 2
    }

    package mutating func failed(_ message: String) {
        status = .failure(message)
        hotkeyRejected = false
    }

    package mutating func registered(voice: String?, command: String?, rejected: Bool = false) {
        hotkeyRejected = rejected
        status = HelperResponse(ok: true, registeredVoiceHotkey: voice, registeredCommandHotkey: command)
    }
}
