import AppKit
import SwiftUI
import ZeusBrain
import ZeusCore
import ZeusDesktop
import ZeusUI
import ZeusVoice

@main
struct ZeusAppMain {
    @MainActor
    static func main() {
        let rawArgs = Array(CommandLine.arguments.dropFirst())
        if let reply = HelperService.reply(to: rawArgs) {
            print(reply)
            exit(0)
        }
        let args = Set(rawArgs)
        if args.contains("--smoke-test") {
            let skipKeychain = args.contains("--skip-keychain")
                || ProcessInfo.processInfo.environment["ZEUS_NO_KEYCHAIN"] == "1"
            var finished = false
            var output = "{\"ok\":false}"
            Task { @MainActor in
                let controller = AppController()
                output = await controller.smokeSummaryJSON(
                    refreshingReadiness: true,
                    allowKeychain: !skipKeychain
                )
                finished = true
            }
            let deadline = Date().addingTimeInterval(10.0)
            while !finished && Date() < deadline {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
            }
            if !finished {
                output = "{\"ok\":false,\"error\":\"smoke-test timed out\"}"
            }
            print(output)
            let okData = Data(output.utf8)
            let parsedOK = (try? JSONSerialization.jsonObject(with: okData) as? [String: Any])?["ok"] as? Bool ?? false
            exit(parsedOK ? 0 : 1)
        }

        if args.contains("--voice-e2e-test") {
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("zeus-app-voice-e2e-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            var finished = false
            var output = "{\"ok\":false}"
            Task { @MainActor in
                let configStore = ConfigStore(configURL: tempDir.appendingPathComponent("config.json"))
                let learningStore = SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json"))
                let controller = AppController(configStore: configStore, learningStore: learningStore)
                output = await controller.runVoiceE2ESelfTest()
                finished = true
            }
            let deadline = Date().addingTimeInterval(30.0)
            while !finished && Date() < deadline {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
            }
            try? FileManager.default.removeItem(at: tempDir)
            print(output)
            let okData = Data(output.utf8)
            let parsedOK = (try? JSONSerialization.jsonObject(with: okData) as? [String: Any])?["ok"] as? Bool ?? false
            exit(parsedOK ? 0 : 1)
        }

        if args.contains("--benchmark-speed") {
            var finished = false
            var result: (exitCode: Int32, output: String) = (1, "Benchmark timed out.")
            let filteredArgs = rawArgs.filter { $0 != "--benchmark-speed" }
            Task { @MainActor in
                result = await SpeedBenchmark.run(args: filteredArgs)
                finished = true
            }
            let deadline = Date().addingTimeInterval(240.0)
            while !finished && Date() < deadline {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
            }
            print(result.output)
            exit(result.exitCode)
        }

        ZeusSwiftUIApp.main()
    }
}

struct ZeusSwiftUIApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra("Zeus", systemImage: "bolt.fill") {
            ZeusMenuBarContentView(
                controller: appDelegate.controller,
                onToggleCommandBar: { appDelegate.overlayController?.toggleCommandBar() },
                onShowCommandBar: { appDelegate.overlayController?.showCommandBar() },
                onShowOnboarding: { appDelegate.overlayController?.showOnboarding() },
                onShowSettings: { appDelegate.overlayController?.showSettings() },
                onShowModels: { appDelegate.overlayController?.showSettings(pane: .models) }
            )
        }
    }
}

private struct ZeusMenuBarContentView: View {
    @ObservedObject var controller: AppController
    let onToggleCommandBar: () -> Void
    let onShowCommandBar: () -> Void
    let onShowOnboarding: () -> Void
    let onShowSettings: () -> Void
    let onShowModels: () -> Void

    private var voiceMenuTitle: String {
        if controller.isLiveVoiceMode {
            return "Mute Live Voice (⌃Space)"
        }
        if controller.config.voiceLiveAutoEndpoint {
            return "Start Live Voice — Talk to Act (⌃Space)"
        }
        return controller.isListeningVoice
            ? "Stop Voice Recording (⌃Space)"
            : "Hold / Toggle Voice Talk (⌃Space)"
    }

    var body: some View {
        Button("Show / Hide Command Bar (⌥Space)") {
            onToggleCommandBar()
        }
        Button(voiceMenuTitle) {
            onShowCommandBar()
            controller.toggleVoiceRecording()
        }
        Button(controller.isFishTalkModeActive
            ? "Stop Talk Mode (Fish Audio)"
            : "Start Talk Mode — Fish Audio conversation") {
            onShowCommandBar()
            controller.toggleFishTalkMode()
        }
        Button("History Console…") {
            controller.requestHistoryConsole()
        }
        Button("Clear On-Screen Drawings") {
            controller.clearAnnotations()
        }
        .disabled(controller.annotations.isEmpty && controller.inkCanvas.items.isEmpty && controller.reticleHighlight == nil)

        Divider()

        Picker("Mode", selection: Binding(
            get: { controller.config.interactionMode },
            set: { mode in
                controller.config.interactionMode = mode
                controller.saveConfig()
            }
        )) {
            Text("Act (Control Desktop)").tag(InteractionMode.act)
            Text("Guide (Annotate Only)").tag(InteractionMode.guide)
        }
        Menu("AI Model") {
            ModelMenuItems(switcher: controller.modelSwitcher, onManage: onShowModels)
        }
        Toggle("Dry-Run Preview", isOn: Binding(
            get: { controller.config.reviewMode == .dryRun },
            set: { enabled in
                controller.config.reviewMode = enabled ? .dryRun : .safe
                controller.saveConfig()
            }
        ))
        Toggle("Show # Element Numbers", isOn: Binding(
            get: { controller.config.showSetOfMarksOverlay },
            set: { enabled in
                controller.config.showSetOfMarksOverlay = enabled
                controller.saveConfig()
            }
        ))

        Divider()

        Menu("Workflows") {
            ForEach(controller.config.workflows) { wf in
                Button(wf.name) {
                    onShowCommandBar()
                    controller.runWorkflow(wf)
                }
            }
        }
        Button("Safe Dry-Run Preview") {
            onShowCommandBar()
            controller.runSafeDemoPreview()
        }

        Divider()

        Button("Setup & Onboarding…") {
            onShowOnboarding()
        }
        if case let .updateAvailable(info) = controller.updateStatus {
            Button("Install Zeus v\(info.version)…") {
                onShowSettings()
                Task { await controller.installAvailableUpdate() }
            }
        } else if case let .installedReadyToRelaunch(version, bundlePath) = controller.updateStatus {
            Button("Relaunch to Activate v\(version)") {
                controller.relaunchApp(bundlePath: bundlePath)
            }
        } else if controller.updateStatus.blocksUpdateCheck {
            Button(controller.updateStatus.summaryText) {}
                .disabled(true)
        } else {
            Button("Check for Updates…") {
                onShowSettings()
                Task { await controller.checkForUpdates(userInitiated: true) }
            }
        }
        Button("Settings…") {
            onShowSettings()
        }

        Divider()

        Button("Quit Zeus") {
            NSApplication.shared.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let controller = AppController()
    var overlayController: OverlayWindowController?
    private let takeoverGuard = TakeoverGuard()
    private var globalHotkeyMonitor: Any?
    private var localHotkeyMonitor: Any?
    private var helperNotificationObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    private var resignObserver: NSObjectProtocol?
    private var screenLockObserver: NSObjectProtocol?
    private var lastHelperAction: (action: String, date: Date)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let overlays = OverlayWindowController(controller: controller)
        overlayController = overlays
        overlays.ensureOverlaysCreated()

        takeoverGuard.onEmergencyStop = { [weak self] in
            self?.controller.emergencyStop()
        }
        takeoverGuard.pausesOnMouseMove = { [weak self] in
            self?.controller.config.resumeAfterTakeover == false
        }
        takeoverGuard.onHumanTakeover = { [weak self] in
            self?.controller.handleHumanTakeover()
        }
        takeoverGuard.onPermissionDegraded = { [weak self] reason in
            self?.controller.handleTakeoverGuardDegraded(reason)
        }
        takeoverGuard.onUserClick = { [weak self] screenPoint in
            guard let self,
                  self.controller.config.gazeTrackingEnabled,
                  GazeTracker.shared.isRunning else { return }
            let geo = DisplayManager.displayContaining(point: screenPoint) ?? DisplayManager.primaryDisplay()
            let nx = (screenPoint.x - geo.logicalOriginX) / max(1.0, geo.logicalWidth)
            let ny = (screenPoint.y - geo.logicalOriginY) / max(1.0, geo.logicalHeight)
            GazeTracker.shared.recordUserClick(normalizedPoint: CGPoint(x: nx, y: ny))
        }
        controller.onAgentActiveChanged = { [weak self] active in
            self?.takeoverGuard.setAgentActive(active)
        }
        takeoverGuard.reservedShortcuts = { [weak controller] in
            TakeoverGuard.reservedShortcuts(
                voice: controller?.config.voiceHotkey ?? "", command: controller?.config.commandHotkey ?? ""
            )
        }
        takeoverGuard.start()
        controller.syncRemoteDesktopWithConfig()
        controller.startOverlayIPC()
        controller.startMissionLoop()

        installGlobalHotkeys()
        installHelperNotificationObserver()
        installSystemLifecycleObservers()
        controller.syncHelperAgent()

        Task {
            await controller.refreshReadiness()
            await controller.modelSwitcher.check()
            if controller.config.autoCheckUpdates {
                await controller.checkForUpdates(userInitiated: false)
            }
        }

        let args = Set(CommandLine.arguments.dropFirst())
        if args.contains("--onboarding") || !controller.config.onboardingCompleted {
            overlays.showOnboarding()
        } else {
            overlays.showCommandBar()
        }
        consumePendingHelperAction()
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.stopOverlayIPC()
        controller.stopGlideScroll()
        controller.shutdownVoice()
        GazeTracker.shared.stop()
        CLISubscriptionPools.shutdownAll()
        ChildProcesses.shared.endAll()
        ParakeetTranscriber.shutdownSync()
        VoiceTranscriber.shutdownServerSync()
        takeoverGuard.stop()
        if let globalHotkeyMonitor { NSEvent.removeMonitor(globalHotkeyMonitor) }
        if let localHotkeyMonitor { NSEvent.removeMonitor(localHotkeyMonitor) }
        if let helperNotificationObserver {
            DistributedNotificationCenter.default().removeObserver(helperNotificationObserver)
        }
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
        if let resignObserver { NSWorkspace.shared.notificationCenter.removeObserver(resignObserver) }
        if let screenLockObserver { DistributedNotificationCenter.default().removeObserver(screenLockObserver) }
    }

    private func installSystemLifecycleObservers() {
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.controller.pauseVoiceForSystemEvent(reason: "Paused hands-free voice (display sleep)")
            }
        }
        resignObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.sessionDidResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.controller.pauseVoiceForSystemEvent(reason: "Paused hands-free voice (user session inactive)")
            }
        }
        screenLockObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.controller.pauseVoiceForSystemEvent(reason: "Paused hands-free voice (screen locked)")
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        overlayController?.showCommandBar()
        return true
    }

    private func installGlobalHotkeys() {
        globalHotkeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let keyCode = event.keyCode
            let mask = Self.carbonMask(from: event.modifierFlags)
            Task { @MainActor in
                self?.handleInProcessHotkey(keyCode: keyCode, carbonModifiers: mask)
            }
        }
        localHotkeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let keyCode = event.keyCode
            let mask = Self.carbonMask(from: event.modifierFlags)
            Task { @MainActor in
                self?.handleInProcessHotkey(keyCode: keyCode, carbonModifiers: mask)
            }
            return event
        }
    }

    private static func carbonMask(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.control) { mask |= ShortcutSpec.carbonControl }
        if flags.contains(.option) { mask |= ShortcutSpec.carbonOption }
        if flags.contains(.command) { mask |= ShortcutSpec.carbonCommand }
        if flags.contains(.shift) { mask |= ShortcutSpec.carbonShift }
        return mask
    }

    /// Runs when no XPC helper is registered. When the helper is active its
    /// Carbon hotkeys and XPC notifications own voice/command; only Escape
    /// drawing-clear remains in-process.
    private func handleInProcessHotkey(keyCode: UInt16, carbonModifiers: UInt32) {
        if keyCode == 53 && carbonModifiers == 0 {
            if (!controller.annotations.isEmpty || !controller.inkCanvas.items.isEmpty) && !controller.isRunning {
                controller.clearAnnotations()
            }
            return
        }
        guard !controller.helperHotkeysActive else { return }
        let voice = ShortcutSpec(shortcut: controller.config.voiceHotkey)
            ?? ShortcutSpec(shortcut: "ctrl+space")
        let command = ShortcutSpec(shortcut: controller.config.commandHotkey)
            ?? ShortcutSpec(shortcut: "opt+space")
        if let command, command.matches(keyCode: UInt32(keyCode), carbonModifiers: carbonModifiers) {
            overlayController?.toggleCommandBar()
        } else if let voice, voice.matches(keyCode: UInt32(keyCode), carbonModifiers: carbonModifiers) {
            overlayController?.showCommandBar()
            controller.toggleVoiceRecording()
        }
    }

    private func installHelperNotificationObserver() {
        helperNotificationObserver = DistributedNotificationCenter.default().addObserver(
            forName: ZeusHelperConstants.hotkeyNotificationName,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // The distributed notification is only a wake-up hint; the action itself
            // is fetched over the code-signing-restricted XPC connection.
            Task { @MainActor in
                self?.consumePendingHelperAction()
            }
        }
    }

    private func consumePendingHelperAction() {
        Task { [weak self] in
            let pending = await Task.detached(priority: .userInitiated) {
                ZeusHelperClient().consumePendingAction(timeout: 0.8)
            }.value
            guard let pending, pending.isFresh() else { return }
            self?.handleHelperAction(pending.action)
        }
    }

    private func handleHelperAction(_ action: String) {
        let now = Date()
        if let last = lastHelperAction,
           last.action == action,
           now.timeIntervalSince(last.date) < 0.45 {
            return
        }
        lastHelperAction = (action: action, date: now)
        switch action {
        case ZeusHelperConstants.voiceAction:
            overlayController?.showCommandBar()
            controller.toggleVoiceRecording()
        case ZeusHelperConstants.commandAction:
            overlayController?.toggleCommandBar()
        default:
            break
        }
    }
}
