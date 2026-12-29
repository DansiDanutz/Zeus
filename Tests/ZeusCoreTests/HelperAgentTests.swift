import Synchronization
@testable import ZeusUI
import Foundation
import Testing
import ZeusCore
@testable import ZeusDesktop

private final class ReloadCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

private struct TempHelperDefaults {
    let hotkeys: UserDefaults
    let state: UserDefaults
    let hotkeySuite: String
    let stateSuite: String
}

private func makeTempHelperDefaults() -> TempHelperDefaults {
    let uuid = UUID().uuidString
    let hotkeySuite = "zeus.tests.symbolichotkeys.\(uuid)"
    let stateSuite = "zeus.tests.helper.\(uuid)"
    let hotkeys = UserDefaults(suiteName: hotkeySuite)!
    let state = UserDefaults(suiteName: stateSuite)!
    hotkeys.removePersistentDomain(forName: hotkeySuite)
    state.removePersistentDomain(forName: stateSuite)
    return TempHelperDefaults(
        hotkeys: hotkeys,
        state: state,
        hotkeySuite: hotkeySuite,
        stateSuite: stateSuite
    )
}

private func seedSymbolicHotkeys(_ defaults: UserDefaults) {
    // 60: previous input source (ctrl+space) — borrowable
    // 61: next input source (ctrl+opt+space) — borrowable, no conflict
    // 64: Spotlight (cmd+space) — borrowable
    // 32: Mission Control (cmd+space) — not borrowed by policy
    let raw: [String: Any] = [
        "60": ["enabled": 1, "value": ["parameters": [32, 49, 262144], "type": "standard"]],
        "61": ["enabled": 1, "value": ["parameters": [32, 49, 786432], "type": "standard"]],
        "64": ["enabled": 1, "value": ["parameters": [32, 49, 1048576], "type": "standard"]],
        "32": ["enabled": 1, "value": ["parameters": [32, 49, 1048576], "type": "standard"]],
    ]
    defaults.set(raw, forKey: "AppleSymbolicHotKeys")
    defaults.synchronize()
}

private func enabledMap(_ defaults: UserDefaults) -> [String: Bool] {
    let raw = defaults.dictionary(forKey: "AppleSymbolicHotKeys") ?? [:]
    var result: [String: Bool] = [:]
    for (key, value) in raw {
        guard let entry = value as? [String: Any] else { continue }
        if let intValue = entry["enabled"] as? Int {
            result[key] = intValue != 0
        } else if let boolValue = entry["enabled"] as? Bool {
            result[key] = boolValue
        }
    }
    return result
}

@Suite("ZeusHelper XPC Agent")
struct HelperAgentTests {
    // MARK: - Shortcut Parsing

    @Test("ShortcutSpec parses canonical chords into Carbon key codes and modifiers")
    func shortcutSpecParsing() {
        let voice = ShortcutSpec(shortcut: "Control+Space")
        #expect(voice != nil)
        #expect(voice?.keyCode == 49)
        #expect(voice?.carbonModifiers == ShortcutSpec.carbonControl)
        #expect(voice?.normalized == "ctrl+space")
        #expect(voice?.displaySymbol == "⌃Space")
        #expect(voice?.matches(keyCode: 49, carbonModifiers: ShortcutSpec.carbonControl) == true)
        #expect(voice?.matches(keyCode: 49, carbonModifiers: ShortcutSpec.carbonOption) == false)

        let command = ShortcutSpec(shortcut: "option + space")
        #expect(command?.keyCode == 49)
        #expect(command?.carbonModifiers == ShortcutSpec.carbonOption)
        #expect(command?.normalized == "opt+space")
        #expect(command?.displaySymbol == "⌥Space")

        let shiftCommandK = ShortcutSpec(shortcut: "Shift+Command+K")
        #expect(shiftCommandK?.keyCode == 40)
        #expect(shiftCommandK?.carbonModifiers == (ShortcutSpec.carbonCommand | ShortcutSpec.carbonShift))
        #expect(shiftCommandK?.normalized == "cmd+shift+k")
        #expect(shiftCommandK?.displaySymbol == "⇧⌘K")

        #expect(ShortcutSpec(shortcut: "cmd+notakey") == nil)
        #expect(ShortcutSpec(shortcut: "   ") == nil)
        #expect(ShortcutSpec(shortcut: "space") == nil)
        #expect(ShortcutSpec(shortcut: "a") == nil)
        #expect(ShortcutSpec(shortcut: "fn+space") == nil)
        #expect(ShortcutSpec(shortcut: "f5") != nil)
        #expect(ShortcutSpec(shortcut: "f5")?.carbonModifiers == 0)
        #expect(ShortcutNormalizer.normalizeShortcut("Option+Control+Space") == "ctrl+opt+space")
    }

    // MARK: - Borrowing & Restoring

    @Test("Helper borrows eligible Spotlight/input-source conflicts and restores them")
    func borrowSyncLifecycle() {
        let temp = makeTempHelperDefaults()
        defer {
            temp.hotkeys.removePersistentDomain(forName: temp.hotkeySuite)
            temp.state.removePersistentDomain(forName: temp.stateSuite)
        }
        seedSymbolicHotkeys(temp.hotkeys)
        let reloads = ReloadCounter()
        let borrower = SystemShortcutBorrower(
            defaults: temp.hotkeys,
            stateDefaults: temp.state,
            reloader: { reloads.increment() }
        )

        // Baseline conflicts: ctrl+space vs #60, cmd+space vs #64 and #32.
        let initial = ShortcutConflictChecker.conflicts(
            voiceHotkey: "ctrl+space",
            commandHotkey: "cmd+space",
            systemShortcuts: ShortcutConflictChecker.enabledSystemShortcuts(defaults: temp.hotkeys)
        )
        #expect(Set(initial.map(\.symbolID)) == [32, 60, 64])

        let first = borrower.sync(
            voiceHotkey: "ctrl+space",
            commandHotkey: "cmd+space",
            borrowSystemConflicts: true
        )
        #expect(Set(first.newlyBorrowed.map(\.symbolID)) == [60, 64])
        #expect(Set(first.borrowed.map(\.symbolID)) == [60, 64])
        #expect(first.skippedSymbolIDs == [32])
        #expect(reloads.value == 1)
        var map = enabledMap(temp.hotkeys)
        #expect(map["60"] == false)
        #expect(map["64"] == false)
        #expect(map["61"] == true)
        #expect(map["32"] == true)

        // Re-syncing must keep the borrowed shortcuts disabled rather than returning them.
        let second = borrower.sync(
            voiceHotkey: "ctrl+space",
            commandHotkey: "cmd+space",
            borrowSystemConflicts: true
        )
        #expect(second.newlyBorrowed.isEmpty)
        #expect(Set(second.borrowed.map(\.symbolID)) == [60, 64])
        #expect(second.restored.isEmpty)
        #expect(Set(second.conflicts.map(\.symbolID)) == [32, 60, 64])
        map = enabledMap(temp.hotkeys)
        #expect(map["60"] == false)
        #expect(map["64"] == false)

        // Status helper still reports conflicts while shortcuts are borrowed.
        let includingBorrowed = borrower.conflictsIncludingBorrowed(
            voiceHotkey: "ctrl+space",
            commandHotkey: "cmd+space"
        )
        #expect(Set(includingBorrowed.map(\.symbolID)) == [32, 60, 64])

        // Changing the command hotkey releases Spotlight (#64) but keeps input source (#60).
        let changed = borrower.sync(
            voiceHotkey: "ctrl+space",
            commandHotkey: "cmd+k",
            borrowSystemConflicts: true
        )
        #expect(Set(changed.borrowed.map(\.symbolID)) == [60])
        #expect(Set(changed.restored.map(\.symbolID)) == [64])
        map = enabledMap(temp.hotkeys)
        #expect(map["60"] == false)
        #expect(map["64"] == true)

        // A new borrower instance sees the persisted borrowed state.
        let restoredInstance = SystemShortcutBorrower(
            defaults: temp.hotkeys,
            stateDefaults: temp.state,
            reloader: {}
        )
        #expect(restoredInstance.activeBorrowed().map(\.symbolID) == [60])

        // Disabling borrowing returns all borrowed shortcuts.
        let disabled = restoredInstance.sync(
            voiceHotkey: "ctrl+space",
            commandHotkey: "cmd+k",
            borrowSystemConflicts: false
        )
        #expect(disabled.borrowed.isEmpty)
        #expect(disabled.restored.map(\.symbolID) == [60])
        map = enabledMap(temp.hotkeys)
        #expect(map["60"] == true)
        #expect(map["64"] == true)
        #expect(restoredInstance.activeBorrowed().isEmpty)

        // Explicit borrow + restoreAll restores every borrowed shortcut.
        _ = restoredInstance.borrow(voiceHotkey: "ctrl+space", commandHotkey: "cmd+space")
        #expect(Set(restoredInstance.activeBorrowed().map(\.symbolID)) == [60, 64])
        let restored = restoredInstance.restoreAll()
        #expect(Set(restored.map(\.symbolID)) == [60, 64])
        map = enabledMap(temp.hotkeys)
        #expect(map["60"] == true)
        #expect(map["64"] == true)
        #expect(restoredInstance.activeBorrowed().isEmpty)
    }

    @Test("Borrowing is a no-op for non-borrowable conflicts")
    func nonBorrowableConflict() {
        let temp = makeTempHelperDefaults()
        defer {
            temp.hotkeys.removePersistentDomain(forName: temp.hotkeySuite)
            temp.state.removePersistentDomain(forName: temp.stateSuite)
        }
        let raw: [String: Any] = [
            "32": ["enabled": 1, "value": ["parameters": [32, 49, 262144], "type": "standard"]],
        ]
        temp.hotkeys.set(raw, forKey: "AppleSymbolicHotKeys")
        let borrower = SystemShortcutBorrower(defaults: temp.hotkeys, stateDefaults: temp.state, reloader: {})
        let outcome = borrower.sync(
            voiceHotkey: "ctrl+space",
            commandHotkey: "opt+space",
            borrowSystemConflicts: true
        )
        #expect(outcome.borrowed.isEmpty)
        #expect(outcome.newlyBorrowed.isEmpty)
        #expect(outcome.skippedSymbolIDs == [32])
        #expect(enabledMap(temp.hotkeys)["32"] == true)
    }

    // MARK: - Protocol & Config

    @Test("Helper shared defaults suite is distinct from the helper and app bundle identifiers")
    func sharedDefaultsSuiteDistinct() {
        #expect(!ZeusHelperConstants.sharedDefaultsSuite.isEmpty)
        #expect(ZeusHelperConstants.sharedDefaultsSuite != ZeusHelperConstants.bundleIdentifier)
        #expect(ZeusHelperConstants.sharedDefaultsSuite != ZeusHelperConstants.mainAppBundleIdentifier)
    }

    @Test("Helper protocol envelopes round-trip through JSON")
    func protocolRoundTrip() throws {
        let borrowed = HelperBorrowedShortcut(
            symbolID: 60,
            name: "Select the previous input source",
            shortcut: "ctrl+space"
        )
        let conflict = ShortcutConflict(
            shortcut: "ctrl+space",
            zeusAction: "Voice",
            systemOwner: "Select the previous input source",
            symbolID: 60
        )
        let response = HelperResponse(
            ok: true,
            helperVersion: "2.0.3",
            registeredVoiceHotkey: "ctrl+space",
            registeredCommandHotkey: "opt+space",
            borrowedShortcuts: [borrowed],
            conflicts: [conflict],
            message: "Borrowed 1 shortcut"
        )
        let encoded = try #require(response.encoded())
        let decoded = try #require(HelperResponse.decoded(from: encoded))
        #expect(decoded == response)
        #expect(decoded.hasRegisteredHotkeys)

        let request = HelperSyncRequest(
            voiceHotkey: "ctrl+space",
            commandHotkey: "opt+space",
            borrowSystemConflicts: true
        )
        let requestData = try JSONEncoder().encode(request)
        #expect(try JSONDecoder().decode(HelperSyncRequest.self, from: requestData) == request)

        let action = HelperHotkeyAction(
            action: ZeusHelperConstants.voiceAction,
            timestamp: Date(timeIntervalSince1970: 1_000)
        )
        let actionData = try JSONEncoder().encode(action)
        let decodedAction = try JSONDecoder().decode(HelperHotkeyAction.self, from: actionData)
        #expect(decodedAction == action)
        #expect(decodedAction.isFresh(now: Date(timeIntervalSince1970: 1_002)))
        #expect(!decodedAction.isFresh(now: Date(timeIntervalSince1970: 1_010)))
    }

    @Test("ZeusConfig decodes legacy payloads with shortcut borrowing disabled by default")
    func configBorrowDefault() throws {
        let legacy = #"{"provider":"deepseek","model":"deepseek-flash","voiceHotkey":"ctrl+space","commandHotkey":"opt+space"}"#
        let decoded = try JSONDecoder().decode(ZeusConfig.self, from: Data(legacy.utf8))
        #expect(decoded.borrowSystemShortcuts == false)

        let enabled = #"{"borrowSystemShortcuts":true}"#
        let decodedEnabled = try JSONDecoder().decode(ZeusConfig.self, from: Data(enabled.utf8))
        #expect(decodedEnabled.borrowSystemShortcuts == true)

        let disabled = #"{"borrowSystemShortcuts":false}"#
        let decodedDisabled = try JSONDecoder().decode(ZeusConfig.self, from: Data(disabled.utf8))
        #expect(decodedDisabled.borrowSystemShortcuts == false)

        let roundTrip = ZeusConfig(borrowSystemShortcuts: false)
        let data = try JSONEncoder().encode(roundTrip)
        let encodedRoundTrip = try JSONDecoder().decode(ZeusConfig.self, from: data)
        #expect(encodedRoundTrip.borrowSystemShortcuts == false)
    }

    @Test("Embedded LaunchAgent plist targets the helper app and Mach service")
    func launchAgentPlist() throws {
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let plistURL = packageRoot.appendingPathComponent("packaging/com.danslab.zeus.agent.plist")
        let data = try Data(contentsOf: plistURL)
        let object = try PropertyListSerialization.propertyList(from: data, format: nil)
        let dict = try #require(object as? [String: Any])
        #expect(dict["Label"] as? String == ZeusHelperConstants.machServiceName)
        #expect(dict["BundleProgram"] as? String == "Contents/SharedSupport/ZeusHelper.app/Contents/MacOS/ZeusHelper")
        #expect(dict["RunAtLoad"] as? Bool == true)
        #expect(dict["KeepAlive"] as? Bool == true)
        let machServices = try #require(dict["MachServices"] as? [String: Any])
        #expect(machServices[ZeusHelperConstants.machServiceName] as? Bool == true)
    }

    @Test("HelperAgentManager detects stale helper versions and surfaces upgrade notice")
    func helperStaleVersionDetection() {
        #expect(HelperAgentManager.shouldUpgradeHelper(runningVersion: nil, expectedVersion: "2.1.1") == false)
        #expect(HelperAgentManager.shouldUpgradeHelper(runningVersion: "  ", expectedVersion: "2.1.1") == false)
        #expect(HelperAgentManager.shouldUpgradeHelper(runningVersion: "2.1.1", expectedVersion: "2.1.1") == false)
        #expect(HelperAgentManager.shouldUpgradeHelper(runningVersion: "2.0.4", expectedVersion: "2.1.1") == true)

        let staleStatus = HelperAgentStatus(
            serviceState: .enabled,
            reachable: true,
            helperVersion: "2.0.4",
            registeredVoiceHotkey: "ctrl+space",
            registeredCommandHotkey: "opt+space"
        )
        #expect(staleStatus.isVersionStale == true)
        #expect(staleStatus.summaryText.contains("v2.0.4"))
        #expect(staleStatus.summaryText.contains("upgrade to v\(zeusVersion) available"))

        let currentStatus = HelperAgentStatus(
            serviceState: .enabled,
            reachable: true,
            helperVersion: zeusVersion,
            registeredVoiceHotkey: "ctrl+space",
            registeredCommandHotkey: "opt+space"
        )
        #expect(currentStatus.isVersionStale == false)
        #expect(!currentStatus.summaryText.contains("upgrade to"))

        let failedRestartWithError = HelperAgentManager.resolvePostRestartStatus(
            latestResponse: nil,
            serviceState: .enabled,
            registrationError: "register denied"
        )
        #expect(failedRestartWithError.reachable == false)
        #expect(failedRestartWithError.hasRegisteredHotkeys == false)
        #expect(failedRestartWithError.lastError == "register denied")

        let failedRestartFallback = HelperAgentManager.resolvePostRestartStatus(
            latestResponse: nil,
            serviceState: .enabled,
            registrationError: nil
        )
        #expect(failedRestartFallback.reachable == false)
        #expect(failedRestartFallback.hasRegisteredHotkeys == false)
        #expect(failedRestartFallback.lastError?.contains("Login Items") == true, "It says what to do")
    }
}

extension HelperAgentTests {
    @Test func offlineRestoreSurvivesHelperRestart() throws {
        let temp = makeTempHelperDefaults()
        defer {
            temp.hotkeys.removePersistentDomain(forName: temp.hotkeySuite)
            temp.state.removePersistentDomain(forName: temp.stateSuite)
        }
        seedSymbolicHotkeys(temp.hotkeys)
        let borrower = SystemShortcutBorrower(defaults: temp.hotkeys, stateDefaults: temp.state, reloader: {})
        var request = HelperSyncRequest(voiceHotkey: "ctrl+space", commandHotkey: "cmd+space", borrowSystemConflicts: true)
        let key = ZeusHelperConstants.lastSyncRequestKey
        temp.state.set(try JSONEncoder().encode(request), forKey: key)
        _ = borrower.borrow(voiceHotkey: request.voiceHotkey, commandHotkey: request.commandHotkey)
        #expect(borrower.activeBorrowed().count == 2)
        let restored = HelperAgentManager.restoreLocally(defaults: temp.state, borrower: borrower)
        #expect(restored?.count == 2)
        let restarted = try #require(UserDefaults(suiteName: temp.stateSuite))
        let data = try #require(restarted.data(forKey: key))
        #expect(try JSONDecoder().decode(HelperSyncRequest.self, from: data) == request)
        request.commandHotkey = "ctrl+shift+k"
        restarted.set(try JSONEncoder().encode(request), forKey: key)
        request.borrowSystemConflicts = false
        #expect(HelperSyncRequest.saved(in: restarted) == request)
        #expect(enabledMap(temp.hotkeys)["64"] == true)
        #expect(enabledMap(temp.hotkeys)["60"] == true)
    }
}

extension HelperAgentTests {
    @Test func readinessAloneCannotConfirmShortcutSync() {
        let ready = HelperResponse(ok: true, registeredVoiceHotkey: "ctrl+space")
        let old = HelperResponse(ok: true, helperVersion: "2.9.0", registeredVoiceHotkey: "ctrl+space")
        #expect(HelperAgentManager.syncReplacement(status: ready, sync: { nil }) == nil)
        #expect(HelperAgentManager.syncReplacement(status: old, sync: { ready }) == nil)
        #expect(HelperAgentManager.syncReplacement(status: ready, sync: { old }) == nil)
        #expect(HelperAgentManager.syncReplacement(status: ready, sync: { ready }) == ready)
    }

    @MainActor @Test func restoreRunsAfterOutstandingUpgrade() async {
        let queue = HelperOperationQueue()
        let order = Synchronization.Mutex<[String]>([])
        let status = HelperAgentStatus(serviceState: .enabled, reachable: true)
        let upgrade = queue.enqueue {
            usleep(100_000)
            order.withLock { $0.append("borrow") }
            return status
        }
        let restore = queue.enqueue {
            order.withLock { $0.append("restore") }
            return status
        }
        _ = await restore.value
        _ = await upgrade.value
        let events = order.withLock { $0 }
        #expect(events == ["borrow", "restore"])
    }
}

extension HelperAgentTests {
    @Test func stalledReloadReturnsPromptly() {
        let start = ContinuousClock.now
        let ok = SystemShortcutBorrower.runProcess("/bin/sleep", arguments: ["5"], timeout: 0.1)
        #expect(!ok)
        #expect(start.duration(to: .now) < .seconds(3))
        #expect(SystemShortcutBorrower.runProcess("/usr/bin/true", arguments: []))
    }
}

extension HelperAgentTests {
    @Test func failedShortcutReloadCanBeRetriedAfterRestart() throws {
        let temp = makeTempHelperDefaults()
        defer {
            temp.hotkeys.removePersistentDomain(forName: temp.hotkeySuite)
            temp.state.removePersistentDomain(forName: temp.stateSuite)
        }
        seedSymbolicHotkeys(temp.hotkeys)
        let first = SystemShortcutBorrower(defaults: temp.hotkeys, stateDefaults: temp.state, checkedReload: { false })
        _ = first.borrow(voiceHotkey: "ctrl+space", commandHotkey: "cmd+space", reload: false)
        #expect(first.restoreChecked() == nil)
        let reloads = ReloadCounter()
        let next = SystemShortcutBorrower(defaults: temp.hotkeys, stateDefaults: temp.state, reloader: { reloads.increment() })
        #expect(next.restoreChecked() != nil)
        #expect(reloads.value == 1)
        #expect(next.activeBorrowed().isEmpty)
    }

    @Test func staleReplayCannotUndoLocalRestore() throws {
        let temp = makeTempHelperDefaults()
        defer {
            temp.hotkeys.removePersistentDomain(forName: temp.hotkeySuite)
            temp.state.removePersistentDomain(forName: temp.stateSuite)
        }
        seedSymbolicHotkeys(temp.hotkeys)
        let helper = SystemShortcutBorrower(defaults: temp.hotkeys, stateDefaults: temp.state, reloader: {})
        let stale = HelperSyncRequest(voiceHotkey: "ctrl+space", commandHotkey: "cmd+space", borrowSystemConflicts: true)
        _ = HelperAgentManager.restoreLocally(defaults: temp.state, borrower: helper)
        let result = helper.sync(voiceHotkey: stale.voiceHotkey, commandHotkey: stale.commandHotkey,
                                 borrowSystemConflicts: stale.borrowSystemConflicts)
        #expect(result.borrowed.isEmpty)
        #expect(enabledMap(temp.hotkeys)["64"] == true)
        #expect(enabledMap(temp.hotkeys)["60"] == true)
    }
}

extension HelperAgentTests {
    @Test func restoreRemainsAvailableWithoutReportedHotkeys() {
        for reachable in [true, false] {
            var status = HelperAgentStatus(serviceState: .enabled, reachable: reachable)
            #expect(!status.canRestoreShortcuts)
            status.restoreFailed = true
            #expect(status.canRestoreShortcuts)
        }
    }

    @Test func startupRetryIsBoundedAndSupersededByNewWork() {
        var state = HelperShortcutState()
        let generation = state.generation
        #expect(state.retryDelay(for: generation, attempt: 0) != nil)
        #expect(state.retryDelay(for: generation, attempt: 1) != nil)
        #expect(state.retryDelay(for: generation, attempt: 2) == nil)
        state.supersedeReplay()
        #expect(state.retryDelay(for: generation, attempt: 0) == nil)
    }

    @Test func failedSyncCannotAdvertiseOldRegistrationsOnRefresh() {
        var state = HelperShortcutState()
        state.registered(voice: "ctrl+space", command: "cmd+space")
        #expect(state.status.hasRegisteredHotkeys)
        state.failed("reload failed")
        #expect(!state.status.ok)
        #expect(!state.status.hasRegisteredHotkeys)
        #expect(state.status.message == "reload failed")
        state.registered(voice: "ctrl+k", command: nil)
        #expect(state.status.ok)
        #expect(state.status.registeredVoiceHotkey == "ctrl+k")
    }
}

extension HelperAgentTests {
    @MainActor @Test func busyLockDoesNotConsumeTheXPCBudget() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let held = try #require(SystemShortcutBorrower.lockPreferences(at: url))
        defer { close(held) }
        let start = ContinuousClock.now
        let second = SystemShortcutBorrower.lockPreferences(at: url)
        if let second { close(second) }
        #expect(second == nil)
        #expect(start.duration(to: .now) < .milliseconds(800))
    }
}

extension HelperAgentTests {
    @Test func rejectedHotkeyIsRetriedAtStartupWithoutFailingTheSync() {
        var state = HelperShortcutState()
        state.registered(voice: nil, command: "cmd+space", rejected: true)
        #expect(state.status.ok)
        #expect(state.needsReplay)
        state.registered(voice: "ctrl+space", command: "cmd+space")
        #expect(!state.needsReplay)
        // A shortcut that is switched off is not a rejected one.
        state.registered(voice: nil, command: nil)
        #expect(!state.needsReplay)
        state.failed("reload failed")
        #expect(state.needsReplay)
    }

    @Test func failedLocalRestoreSurvivesRefreshUntilItSucceeds() {
        let temp = makeTempHelperDefaults()
        defer {
            temp.hotkeys.removePersistentDomain(forName: temp.hotkeySuite)
            temp.state.removePersistentDomain(forName: temp.stateSuite)
        }
        seedSymbolicHotkeys(temp.hotkeys)
        let failing = SystemShortcutBorrower(defaults: temp.hotkeys, stateDefaults: temp.state, checkedReload: { false })
        _ = failing.borrow(voiceHotkey: "ctrl+space", commandHotkey: "cmd+space", reload: false)
        #expect(HelperAgentManager.restoreLocally(defaults: temp.state, borrower: failing) == nil)

        let unreachable = HelperAgentStatus(serviceState: .enabled, reachable: false, lastError: "no answer")
        let working = SystemShortcutBorrower(defaults: temp.hotkeys, stateDefaults: temp.state, reloader: {})
        for _ in 0..<2 {
            let refreshed = HelperAgentManager.addingRecovery(to: unreachable, from: working)
            #expect(refreshed.restoreFailed)
            #expect(refreshed.lastError == SystemShortcutBorrower.restoreFailure)
            #expect(refreshed.canRestoreShortcuts)
        }

        #expect(HelperAgentManager.restoreLocally(defaults: temp.state, borrower: working) != nil)
        let recovered = HelperAgentManager.addingRecovery(to: unreachable, from: working)
        #expect(!recovered.restoreFailed)
        #expect(recovered.lastError == "no answer")
        #expect(!recovered.canRestoreShortcuts)
    }

    @Test func pendingReloadCanBeRetriedWithBorrowingOff() {
        let temp = makeTempHelperDefaults()
        defer {
            temp.hotkeys.removePersistentDomain(forName: temp.hotkeySuite)
            temp.state.removePersistentDomain(forName: temp.stateSuite)
        }
        seedSymbolicHotkeys(temp.hotkeys)
        let failing = SystemShortcutBorrower(defaults: temp.hotkeys, stateDefaults: temp.state, checkedReload: { false })
        _ = failing.borrow(voiceHotkey: "ctrl+space", commandHotkey: "cmd+space", reload: false)
        let off = failing.sync(voiceHotkey: "ctrl+space", commandHotkey: "cmd+space", borrowSystemConflicts: false)
        #expect(!off.applied)
        #expect(failing.activeBorrowed().isEmpty)

        let reloads = ReloadCounter()
        let working = SystemShortcutBorrower(defaults: temp.hotkeys, stateDefaults: temp.state, reloader: { reloads.increment() })
        for reachable in [true, false] {
            let status = HelperAgentStatus(serviceState: .enabled, reachable: reachable)
            #expect(HelperAgentManager.addingRecovery(to: status, from: working).canRestoreShortcuts)
        }

        #expect(working.restoreChecked() != nil)
        #expect(reloads.value == 1)
        let status = HelperAgentStatus(serviceState: .enabled, reachable: true)
        #expect(!HelperAgentManager.addingRecovery(to: status, from: working).canRestoreShortcuts)
    }

    @Test func aLaterSyncClearsAFailedRestore() {
        let temp = makeTempHelperDefaults()
        defer {
            temp.hotkeys.removePersistentDomain(forName: temp.hotkeySuite)
            temp.state.removePersistentDomain(forName: temp.stateSuite)
        }
        seedSymbolicHotkeys(temp.hotkeys)
        let failing = SystemShortcutBorrower(defaults: temp.hotkeys, stateDefaults: temp.state, checkedReload: { false })
        _ = failing.borrow(voiceHotkey: "ctrl+space", commandHotkey: "cmd+space", reload: false)
        #expect(failing.restoreChecked() == nil)
        #expect(failing.restoreFailed)
        let working = SystemShortcutBorrower(defaults: temp.hotkeys, stateDefaults: temp.state, reloader: {})
        #expect(working.sync(voiceHotkey: "ctrl+space", commandHotkey: "cmd+space", borrowSystemConflicts: false).applied)
        #expect(!working.restoreFailed)
        #expect(!working.reloadPending)
    }
}

/// Notes whether the shortcut lock was held when a failed restore was recorded.
private final class LockWatchingDefaults: UserDefaults, @unchecked Sendable {
    private(set) var recordedUnderLock: Bool?

    override func set(_ value: Bool, forKey defaultName: String) {
        if defaultName == "shortcutRestoreFailed" {
            let lock = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Caches/dev.danslab.zeus.shortcuts.lock")
            let fd = open(lock.path, O_RDWR | O_CLOEXEC)
            recordedUnderLock = flock(fd, LOCK_EX | LOCK_NB) != 0
            close(fd)
        }
        super.set(value, forKey: defaultName)
    }
}

extension HelperAgentTests {
    @Test func savedRestoreFailureShowsWhenTheHelperAnswersAgain() {
        let temp = makeTempHelperDefaults()
        defer {
            temp.hotkeys.removePersistentDomain(forName: temp.hotkeySuite)
            temp.state.removePersistentDomain(forName: temp.stateSuite)
        }
        seedSymbolicHotkeys(temp.hotkeys)
        let borrower = SystemShortcutBorrower(defaults: temp.hotkeys, stateDefaults: temp.state, checkedReload: { false })
        _ = borrower.borrow(voiceHotkey: "ctrl+space", commandHotkey: "cmd+space", reload: false)
        #expect(borrower.restoreChecked() == nil)

        let answering = HelperAgentStatus(serviceState: .enabled, reachable: true)
        let status = HelperAgentManager.addingRecovery(to: answering, from: borrower)
        #expect(status.restoreFailed)
        #expect(status.lastError == SystemShortcutBorrower.restoreFailure)
        #expect(status.borrowedShortcuts.isEmpty, "a helper that answers reports its own borrowed shortcuts")

        // The command line prints the helper's answer.
        let answer = HelperAgentManager.addingRecovery(to: HelperResponse(ok: true), from: borrower)
        #expect(!answer.ok)
        #expect(answer.message == SystemShortcutBorrower.restoreFailure)
        #expect(HelperAgentManager.noAnswer(from: borrower).message == "helper not reachable. \(SystemShortcutBorrower.restoreFailure)")
        borrower.recordRestore(failed: false)
        #expect(HelperAgentManager.addingRecovery(to: HelperResponse(ok: true), from: borrower).ok)
        #expect(HelperAgentManager.noAnswer(from: borrower) == .failure("helper not reachable"))
    }

    @Test func restoreFailureIsRecordedBeforeTheLockIsReleased() throws {
        let temp = makeTempHelperDefaults()
        defer {
            temp.hotkeys.removePersistentDomain(forName: temp.hotkeySuite)
            temp.state.removePersistentDomain(forName: temp.stateSuite)
        }
        seedSymbolicHotkeys(temp.hotkeys)
        let state = try #require(LockWatchingDefaults(suiteName: temp.stateSuite))
        let borrower = SystemShortcutBorrower(defaults: temp.hotkeys, stateDefaults: state, checkedReload: { false })
        _ = borrower.borrow(voiceHotkey: "ctrl+space", commandHotkey: "cmd+space", reload: false)
        #expect(borrower.restoreChecked() == nil)
        #expect(state.recordedUnderLock == true)
    }
}
