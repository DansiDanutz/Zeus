import AppKit
import SwiftUI
import ZeusCore
import ZeusDesktop

@main
struct ZeusAppMain {
    @MainActor
    static func main() {
        let args = Set(CommandLine.arguments.dropFirst())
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

        ZeusSwiftUIApp.main()
    }
}

struct ZeusSwiftUIApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra("Zeus", systemImage: "bolt.fill") {
            Button("Show / Hide Command Bar (⌥Space)") {
                appDelegate.overlayController?.toggleCommandBar()
            }
            Button("Hold / Toggle Voice Talk (⌃Space)") {
                appDelegate.controller.toggleVoiceRecording()
            }
            Divider()
            Picker("Mode", selection: Binding(
                get: { appDelegate.controller.config.interactionMode },
                set: { mode in
                    appDelegate.controller.config.interactionMode = mode
                    appDelegate.controller.saveConfig()
                }
            )) {
                Text("Act (Control Desktop)").tag(InteractionMode.act)
                Text("Guide (Annotate Only)").tag(InteractionMode.guide)
            }
            Toggle("Dry-Run Preview", isOn: Binding(
                get: { appDelegate.controller.config.reviewMode == .dryRun },
                set: { enabled in
                    appDelegate.controller.config.reviewMode = enabled ? .dryRun : .safe
                    appDelegate.controller.saveConfig()
                }
            ))
            Toggle("Show # Element Numbers", isOn: Binding(
                get: { appDelegate.controller.config.showSetOfMarksOverlay },
                set: { enabled in
                    appDelegate.controller.config.showSetOfMarksOverlay = enabled
                    appDelegate.controller.saveConfig()
                }
            ))
            Divider()
            Menu("Workflows") {
                ForEach(appDelegate.controller.config.workflows) { wf in
                    Button(wf.name) {
                        appDelegate.overlayController?.showCommandBar()
                        appDelegate.controller.runWorkflow(wf)
                    }
                }
            }
            Button("Safe Dry-Run Preview") {
                appDelegate.overlayController?.showCommandBar()
                appDelegate.controller.runSafeDemoPreview()
            }
            Divider()
            Button("Setup & Onboarding…") {
                appDelegate.overlayController?.showOnboarding()
            }
            Button("Settings…") {
                appDelegate.overlayController?.showSettings()
            }
            Divider()
            Button("Quit Zeus") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        }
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
        controller.onAgentActiveChanged = { [weak self] active in
            self?.takeoverGuard.setAgentActive(active)
        }
        takeoverGuard.start()

        installGlobalHotkeys()

        Task {
            await controller.refreshReadiness()
        }

        let args = Set(CommandLine.arguments.dropFirst())
        if args.contains("--onboarding") || !controller.config.onboardingCompleted {
            overlays.showOnboarding()
        } else {
            overlays.showCommandBar()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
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
            }
        }
        globalHotkeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: handler)
        localHotkeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handler(event)
            return event
        }
    }
}
