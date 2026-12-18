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
        let args = Set(rawArgs)
        if args.contains("--smoke-test") {
            var finished = false
            var output = "{\"ok\":false}"
            Task { @MainActor in
                let controller = AppController()
                output = await controller.smokeSummaryJSON()
                finished = true
            }
            let deadline = Date().addingTimeInterval(10.0)
            while !finished && Date() < deadline {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
            }
            print(output)
            return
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
                onShowSettings: { appDelegate.overlayController?.showSettings() }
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
        Button("Clear On-Screen Drawings") {
            controller.clearAnnotations()
        }
        .disabled(controller.annotations.isEmpty && controller.reticleHighlight == nil)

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
        Button("Control Center Settings…") {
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

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let overlays = OverlayWindowController(controller: controller)
        overlayController = overlays
        overlays.ensureOverlaysCreated()

        takeoverGuard.onEmergencyStop = { [weak self] in
            self?.controller.emergencyStop()
        }
        takeoverGuard.onHumanTakeover = { [weak self] in
            self?.controller.handleHumanTakeover()
        }
        takeoverGuard.onPermissionDegraded = { [weak self] reason in
            self?.controller.handleTakeoverGuardDegraded(reason)
        }
        controller.onAgentActiveChanged = { [weak self] active in
            self?.takeoverGuard.setAgentActive(active)
        }
        takeoverGuard.start()
        controller.startOverlayIPC()

        installGlobalHotkeys()

        Task {
            await controller.refreshReadiness()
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
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.stopOverlayIPC()
        controller.shutdownVoice()
        VoiceTranscriber.shutdownServerSync()
        takeoverGuard.stop()
        if let globalHotkeyMonitor { NSEvent.removeMonitor(globalHotkeyMonitor) }
        if let localHotkeyMonitor { NSEvent.removeMonitor(localHotkeyMonitor) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        overlayController?.showCommandBar()
        return true
    }

    private func installGlobalHotkeys() {
        let handler: (NSEvent) -> Void = { [weak self] event in
            guard let self else { return }
            let flags = event.modifierFlags.intersection([.control, .option, .command, .shift])
            if event.keyCode == 49 && flags == .option {
                Task { @MainActor in
                    self.overlayController?.toggleCommandBar()
                }
            } else if event.keyCode == 49 && flags == .control {
                Task { @MainActor in
                    self.overlayController?.showCommandBar()
                    self.controller.toggleVoiceRecording()
                }
            } else if event.keyCode == 53 && flags.isEmpty {
                Task { @MainActor in
                    if !self.controller.annotations.isEmpty && !self.controller.isRunning {
                        self.controller.clearAnnotations()
                    }
                }
            }
        }
        globalHotkeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: handler)
        localHotkeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handler(event)
            return event
        }
    }
}
