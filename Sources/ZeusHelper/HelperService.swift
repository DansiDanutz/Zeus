import AppKit
import Foundation
import ZeusCore
import ZeusDesktop

/// Thread-safe XPC implementation backing `com.danslab.zeus.agent`.
/// Serializes all hotkey/borrow state mutations on the main thread alongside Carbon callbacks.
final class HelperService: NSObject, ZeusHelperXPCProtocol, @unchecked Sendable {
    private let hotKeyCenter = CarbonHotKeyCenter()
    private let borrower = SystemShortcutBorrower()
    private let defaults = UserDefaults(suiteName: ZeusHelperConstants.sharedDefaultsSuite)


    private var currentRequest: HelperSyncRequest?
    private var registeredVoiceHotkey: String?
    private var registeredCommandHotkey: String?
    private var pendingAction: HelperHotkeyAction?

    override init() {
        super.init()
        currentRequest = loadLastRequest()
    }

    // MARK: - ZeusHelperXPCProtocol

    func ping(_ reply: @escaping (Data) -> Void) {
        let response = onMain { statusResponseLocked() }
        replyEncoded(response, to: reply)
    }

    func status(_ reply: @escaping (Data) -> Void) {
        let response = onMain { statusResponseLocked() }
        replyEncoded(response, to: reply)
    }

    func sync(_ request: Data, reply: @escaping (Data) -> Void) {
        guard let decoded = try? JSONDecoder().decode(HelperSyncRequest.self, from: request) else {
            replyEncoded(.failure("Invalid helper sync request"), to: reply)
            return
        }
        let response = onMain { applySyncLocked(decoded) }
        replyEncoded(response, to: reply)
    }

    func restoreBorrowed(_ reply: @escaping (Data) -> Void) {
        let response = onMain { () -> HelperResponse in
            let restored = borrower.restoreChecked()
            if var request = currentRequest {
                request.borrowSystemConflicts = false
                currentRequest = request
                persist(request)
            }
            guard let restored else { return HelperResponse.failure(SystemShortcutBorrower.restoreFailure) }
            var status = statusResponseLocked()
            status.message = restored.isEmpty
                ? "No borrowed shortcuts to restore"
                : "Restored \(restored.count) borrowed shortcut(s)"
            return status
        }
        replyEncoded(response, to: reply)
    }

    func consumePendingAction(_ reply: @escaping (Data) -> Void) {
        let data = onMain { () -> Data in
            guard let pending = pendingAction, pending.isFresh() else {
                pendingAction = nil
                return Data()
            }
            pendingAction = nil
            return (try? JSONEncoder().encode(pending)) ?? Data()
        }
        reply(data)
    }

    // MARK: - Lifecycle

    /// Re-registers the last synced shortcuts when launchd restarts the helper,
    /// so the shortcut keeps working even while Zeus is not running.
    func restoreLastSessionHotkeys() {
        onMain {
            guard let request = loadLastRequest() else { return }
            currentRequest = request
            _ = applySyncLocked(request, replay: true)
        }
    }

    func shutdown() {
        onMain { hotKeyCenter.shutdown() }
    }

    // MARK: - Sync

    private func applySyncLocked(_ request: HelperSyncRequest, replay: Bool = false) -> HelperResponse {
        let voiceSpec = ShortcutSpec(shortcut: request.voiceHotkey)
        let commandSpec = ShortcutSpec(shortcut: request.commandHotkey)
        var notes: [String] = []
        if voiceSpec == nil && !request.voiceHotkey.trimmingCharacters(in: .whitespaces).isEmpty {
            notes.append("Invalid voice hotkey: \(request.voiceHotkey)")
        }
        if commandSpec == nil && !request.commandHotkey.trimmingCharacters(in: .whitespaces).isEmpty {
            notes.append("Invalid command hotkey: \(request.commandHotkey)")
        }

        let normalizedRequest = HelperSyncRequest(
            voiceHotkey: voiceSpec?.normalized ?? "",
            commandHotkey: commandSpec?.normalized ?? "",
            borrowSystemConflicts: request.borrowSystemConflicts
        )
        currentRequest = normalizedRequest
        if !replay { persist(normalizedRequest) }

        // Borrow conflicting macOS symbolic shortcuts BEFORE registering our
        // Carbon hotkeys so a first-time conflicting chord succeeds immediately.
        let outcome = borrower.sync(
            voiceHotkey: normalizedRequest.voiceHotkey,
            commandHotkey: normalizedRequest.commandHotkey,
            borrowSystemConflicts: normalizedRequest.borrowSystemConflicts,
            reload: true
        )
        guard outcome.applied else {
            return .failure("Could not confirm the macOS shortcut update. Retry shortcut sync.")
        }
        if !outcome.newlyBorrowed.isEmpty {
            let names = outcome.newlyBorrowed.map(\.name).joined(separator: ", ")
            notes.append("Borrowed system shortcut(s): \(names)")
        }

        let (voiceRegistered, voiceStatus) = onMain { () -> (String?, OSStatus) in
            hotKeyCenter.unregisterAll()
            guard let voiceSpec else { return (nil, noErr) }
            let status = hotKeyCenter.register(spec: voiceSpec, id: 1) { [weak self] in
                self?.emit(action: ZeusHelperConstants.voiceAction)
            }
            return (status == noErr ? voiceSpec.normalized : nil, status)
        }
        if voiceSpec != nil, voiceStatus != noErr {
            notes.append("macOS rejected voice shortcut (status \(voiceStatus))")
        }

        let (commandRegistered, commandStatus) = onMain { () -> (String?, OSStatus) in
            guard let commandSpec else { return (nil, noErr) }
            let status = hotKeyCenter.register(spec: commandSpec, id: 2) { [weak self] in
                self?.emit(action: ZeusHelperConstants.commandAction)
            }
            return (status == noErr ? commandSpec.normalized : nil, status)
        }
        if commandSpec != nil, commandStatus != noErr {
            notes.append("macOS rejected command shortcut (status \(commandStatus))")
        }

        registeredVoiceHotkey = voiceRegistered
        registeredCommandHotkey = commandRegistered

        return HelperResponse(
            ok: true,
            helperVersion: zeusVersion,
            registeredVoiceHotkey: registeredVoiceHotkey,
            registeredCommandHotkey: registeredCommandHotkey,
            borrowedShortcuts: outcome.borrowed,
            conflicts: outcome.conflicts,
            message: notes.isEmpty ? nil : notes.joined(separator: "; ")
        )
    }

    private func statusResponseLocked() -> HelperResponse {
        let request = currentRequest
        let conflicts = request.map {
            borrower.conflictsIncludingBorrowed(
                voiceHotkey: $0.voiceHotkey,
                commandHotkey: $0.commandHotkey
            )
        } ?? []
        return HelperResponse(
            ok: true,
            helperVersion: zeusVersion,
            registeredVoiceHotkey: registeredVoiceHotkey,
            registeredCommandHotkey: registeredCommandHotkey,
            borrowedShortcuts: borrower.activeBorrowed(),
            conflicts: conflicts
        )
    }

    private func loadLastRequest() -> HelperSyncRequest? {
        HelperSyncRequest.saved(in: defaults)
    }

    private func persist(_ request: HelperSyncRequest) {
        guard let data = try? JSONEncoder().encode(request) else { return }
        defaults?.set(data, forKey: ZeusHelperConstants.lastSyncRequestKey)
        defaults?.removeObject(forKey: ZeusHelperConstants.borrowingSuspendedKey)
        defaults?.synchronize()
    }

    // MARK: - Hotkey Dispatch

    private func emit(action: String) {
        let pending = HelperHotkeyAction(action: action)
        onMain { pendingAction = pending }
        DistributedNotificationCenter.default().postNotificationName(
            ZeusHelperConstants.hotkeyNotificationName,
            object: nil,
            userInfo: [ZeusHelperConstants.hotkeyActionKey: action],
            deliverImmediately: true
        )
        let isRunning = !NSRunningApplication
            .runningApplications(withBundleIdentifier: ZeusHelperConstants.mainAppBundleIdentifier)
            .isEmpty
        if !isRunning {
            launchMainApp()
        }
    }

    private func launchMainApp() {
        let helperBundle = Bundle.main.bundleURL
        let candidate = helperBundle
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let appURL: URL?
        if candidate.pathExtension == "app", FileManager.default.fileExists(atPath: candidate.path) {
            appURL = candidate
        } else {
            appURL = NSWorkspace.shared.urlForApplication(
                withBundleIdentifier: ZeusHelperConstants.mainAppBundleIdentifier
            )
        }
        guard let appURL else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = false
        NSWorkspace.shared.openApplication(
            at: appURL,
            configuration: configuration,
            completionHandler: nil
        )
    }

    // MARK: - Helpers

    private func replyEncoded(_ response: HelperResponse, to reply: @escaping (Data) -> Void) {
        reply(response.encoded() ?? Data())
    }

    private func onMain<T>(_ body: () -> T) -> T {
        if Thread.isMainThread { return body() }
        return DispatchQueue.main.sync(execute: body)
    }
}
