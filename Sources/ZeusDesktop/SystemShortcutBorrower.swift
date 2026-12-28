import Foundation
import ZeusCore

public struct BorrowSyncOutcome: Sendable, Equatable {
    public var conflicts: [ShortcutConflict]
    public var borrowed: [HelperBorrowedShortcut]
    public var newlyBorrowed: [HelperBorrowedShortcut]
    public var restored: [HelperBorrowedShortcut]
    public var skippedSymbolIDs: [Int]

    public init(
        conflicts: [ShortcutConflict] = [],
        borrowed: [HelperBorrowedShortcut] = [],
        newlyBorrowed: [HelperBorrowedShortcut] = [],
        restored: [HelperBorrowedShortcut] = [],
        skippedSymbolIDs: [Int] = []
    ) {
        self.conflicts = conflicts
        self.borrowed = borrowed
        self.newlyBorrowed = newlyBorrowed
        self.restored = restored
        self.skippedSymbolIDs = skippedSymbolIDs
    }
}

/// Borrows conflicting macOS symbolic shortcuts (Spotlight / input source) by
/// disabling them in `com.apple.symbolichotkeys`, remembers what was borrowed,
/// and can restore the originals on demand.
public final class SystemShortcutBorrower: @unchecked Sendable {
    public typealias Reloader = @Sendable () -> Void

    private let defaults: UserDefaults?
    private let stateDefaults: UserDefaults?
    private let reloader: Reloader
    private let lock = NSLock()

    public init(
        defaults: UserDefaults? = UserDefaults(suiteName: ShortcutConflictChecker.symbolichotkeysSuite),
        stateDefaults: UserDefaults? = UserDefaults(suiteName: ZeusHelperConstants.sharedDefaultsSuite),
        reloader: Reloader? = nil
    ) {
        self.defaults = defaults
        self.stateDefaults = stateDefaults
        self.reloader = reloader ?? { Self.reloadSystemShortcuts() }
    }

    public func activeBorrowed() -> [HelperBorrowedShortcut] {
        lock.lock()
        defer { lock.unlock() }
        return readBorrowedLocked()
    }

    public func borrow(
        voiceHotkey: String,
        commandHotkey: String,
        reload: Bool = true
    ) -> BorrowSyncOutcome {
        sync(
            voiceHotkey: voiceHotkey,
            commandHotkey: commandHotkey,
            borrowSystemConflicts: true,
            reload: reload
        )
    }

    public func restoreAll(reload: Bool = true) -> [HelperBorrowedShortcut] {
        lock.lock()
        defer { lock.unlock() }
        var raw = rawHotKeysLocked()
        let active = readBorrowedLocked()
        guard !active.isEmpty else { return [] }
        var changed = false
        for item in active {
            let key = String(item.symbolID)
            guard var entry = raw[key] as? [String: Any] else { continue }
            if !Self.isEnabled(entry) {
                entry["enabled"] = 1
                raw[key] = entry
                changed = true
            }
        }
        if changed {
            writeRawLocked(raw)
            if reload { reloader() }
        }
        saveBorrowedLocked([])
        return active
    }

    /// Syncs borrowed shortcuts with the current configured hotkeys.
    /// When `borrowSystemConflicts` is false, previously borrowed shortcuts are returned.
    public func sync(
        voiceHotkey: String,
        commandHotkey: String,
        borrowSystemConflicts: Bool,
        reload: Bool = true
    ) -> BorrowSyncOutcome {
        lock.lock()
        defer { lock.unlock() }

        var raw = rawHotKeysLocked()
        let initialRawSnapshot = raw.reduce(into: [String: Int]()) { acc, pair in
            if let entry = pair.value as? [String: Any] {
                acc[pair.key] = Self.isEnabled(entry) ? 1 : 0
            }
        }
        let active = readBorrowedLocked()

        // Re-enable every shortcut we currently borrow before evaluating conflicts,
        // otherwise a second sync would see them disabled and prematurely return them.
        for item in active {
            let key = String(item.symbolID)
            if var entry = raw[key] as? [String: Any], !Self.isEnabled(entry) {
                entry["enabled"] = 1
                raw[key] = entry
            }
        }

        let system = ShortcutConflictChecker.parseSymbolicHotKeys(raw)
        let conflicts = ShortcutConflictChecker.conflicts(
            voiceHotkey: voiceHotkey,
            commandHotkey: commandHotkey,
            systemShortcuts: system
        )
        let eligibleIDs = Set(
            conflicts
                .map(\.symbolID)
                .filter { ZeusHelperConstants.borrowableSymbolIDs.contains($0) }
        )
        let skipped = Array(Set(conflicts.map(\.symbolID)).subtracting(eligibleIDs)).sorted()

        var kept = borrowSystemConflicts ? active.filter { eligibleIDs.contains($0.symbolID) } : []
        let restored = borrowSystemConflicts
            ? active.filter { !eligibleIDs.contains($0.symbolID) }
            : active
        var changed = false

        var newlyBorrowed: [HelperBorrowedShortcut] = []
        if borrowSystemConflicts {
            let keptIDs = Set(kept.map(\.symbolID))
            for conflict in conflicts
            where ZeusHelperConstants.borrowableSymbolIDs.contains(conflict.symbolID)
                && !keptIDs.contains(conflict.symbolID) {
                let key = String(conflict.symbolID)
                guard var entry = raw[key] as? [String: Any], Self.isEnabled(entry) else { continue }
                entry["enabled"] = 0
                raw[key] = entry
                let borrowed = HelperBorrowedShortcut(
                    symbolID: conflict.symbolID,
                    name: conflict.systemOwner,
                    shortcut: conflict.shortcut
                )
                newlyBorrowed.append(borrowed)
                kept.append(borrowed)
            }
            // We re-enabled the previously borrowed entries above so conflicts could
            // be detected; disable every kept shortcut again before persisting.
            for item in kept {
                let key = String(item.symbolID)
                if var entry = raw[key] as? [String: Any], Self.isEnabled(entry) {
                    entry["enabled"] = 0
                    raw[key] = entry
                }
            }
        }
        for (key, before) in initialRawSnapshot {
            if let entry = raw[key] as? [String: Any], (Self.isEnabled(entry) ? 1 : 0) != before {
                changed = true
                break
            }
        }

        if changed {
            writeRawLocked(raw)
            saveBorrowedLocked(kept)
            if reload { reloader() }
        } else if kept != active {
            saveBorrowedLocked(kept)
        }

        return BorrowSyncOutcome(
            conflicts: conflicts,
            borrowed: kept,
            newlyBorrowed: newlyBorrowed,
            restored: restored,
            skippedSymbolIDs: skipped
        )
    }

    /// Conflicts as the user would see them if every currently borrowed
    /// shortcut were active again. Used for status reports without mutating prefs.
    public func conflictsIncludingBorrowed(
        voiceHotkey: String,
        commandHotkey: String
    ) -> [ShortcutConflict] {
        lock.lock()
        defer { lock.unlock() }
        var raw = rawHotKeysLocked()
        for item in readBorrowedLocked() {
            let key = String(item.symbolID)
            if var entry = raw[key] as? [String: Any], !Self.isEnabled(entry) {
                entry["enabled"] = 1
                raw[key] = entry
            }
        }
        let system = ShortcutConflictChecker.parseSymbolicHotKeys(raw)
        return ShortcutConflictChecker.conflicts(
            voiceHotkey: voiceHotkey,
            commandHotkey: commandHotkey,
            systemShortcuts: system
        )
    }

    // MARK: - Persistence Helpers

    private func rawHotKeysLocked() -> [String: Any] {
        defaults?.dictionary(forKey: "AppleSymbolicHotKeys") ?? [:]
    }

    private func writeRawLocked(_ raw: [String: Any]) {
        defaults?.set(raw, forKey: "AppleSymbolicHotKeys")
        defaults?.synchronize()
    }

    private func readBorrowedLocked() -> [HelperBorrowedShortcut] {
        guard let data = stateDefaults?.data(forKey: ZeusHelperConstants.borrowedShortcutsKey),
              let decoded = try? JSONDecoder().decode([HelperBorrowedShortcut].self, from: data) else {
            return []
        }
        return decoded
    }

    private func saveBorrowedLocked(_ items: [HelperBorrowedShortcut]) {
        guard let data = try? JSONEncoder().encode(items) else { return }
        stateDefaults?.set(data, forKey: ZeusHelperConstants.borrowedShortcutsKey)
        stateDefaults?.synchronize()
    }

    private static func isEnabled(_ entry: [String: Any]) -> Bool {
        if let intValue = entry["enabled"] as? Int { return intValue != 0 }
        if let boolValue = entry["enabled"] as? Bool { return boolValue }
        if let number = entry["enabled"] as? NSNumber { return number.intValue != 0 }
        return false
    }

    /// Asks cfprefsd and the SystemAdministration settings daemon to reload
    /// `com.apple.symbolichotkeys` so borrowed shortcuts apply immediately.
    public static func reloadSystemShortcuts() {
        runProcess("/usr/bin/defaults", arguments: ["read", "com.apple.symbolichotkeys"])
        let activate = "/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings"
        if FileManager.default.isExecutableFile(atPath: activate) {
            runProcess(activate, arguments: ["-u"])
        }
    }

    @discardableResult
    static func runProcess(_ path: String, arguments: [String], timeout: TimeInterval = 1) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do { try ChildProcesses.shared.run(process) } catch { return false }
        guard exited.wait(timeout: .now() + timeout) == .success else {
            ChildProcesses.shared.end(process)
            return false
        }
        ChildProcesses.shared.forget(process)
        return process.terminationStatus == 0
    }
}
