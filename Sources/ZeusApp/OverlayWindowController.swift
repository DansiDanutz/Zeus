import AppKit
import SwiftUI

public final class KeyableHUDPanel: NSPanel {
    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }
}

public final class CanvasOverlayPanel: NSPanel {
    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }
}

@MainActor
public final class OverlayWindowController {
    private let controller: AppController
    private var hudPanel: KeyableHUDPanel?
    private var canvasPanel: CanvasOverlayPanel?
    private var onboardingWindow: NSWindow?
    private var settingsWindow: NSWindow?

    public init(controller: AppController) {
        self.controller = controller
    }

    public func ensureOverlaysCreated() {
        if canvasPanel == nil {
            let screenFrame = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let panel = CanvasOverlayPanel(
                contentRect: screenFrame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.level = .screenSaver
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.ignoresMouseEvents = true
            panel.hasShadow = false
            panel.sharingType = .none // Excluded from macOS screen capture
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.contentView = NSHostingView(rootView: ReticleOverlayView(controller: controller))
            panel.orderFrontRegardless()
            canvasPanel = panel
        }

        if hudPanel == nil {
            let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let width: CGFloat = 680
            let height: CGFloat = 220
            let originX = screen.midX - width / 2.0
            let originY = screen.minY + 34.0

            let panel = KeyableHUDPanel(
                contentRect: NSRect(x: originX, y: originY, width: width, height: height),
                styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            panel.level = .floating
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.isMovableByWindowBackground = true
            panel.sharingType = .none // Invisible to all vision captures
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.contentView = NSHostingView(
                rootView: CommandBarView(
                    controller: controller,
                    onOpenSettings: { [weak self] in self?.showSettings() },
                    onOpenOnboarding: { [weak self] in self?.showOnboarding() }
                )
            )
            hudPanel = panel
        }
    }

    public func showCommandBar() {
        ensureOverlaysCreated()
        guard let hudPanel else { return }
        hudPanel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    public func toggleCommandBar() {
        ensureOverlaysCreated()
        guard let hudPanel else { return }
        if hudPanel.isVisible {
            hudPanel.orderOut(nil)
        } else {
            showCommandBar()
        }
    }

    public func showOnboarding() {
        if let existing = onboardingWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 560),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Welcome to Zeus"
        window.center()
        window.isReleasedWhenClosed = false
        let uiState = OnboardingUIState()
        window.contentView = NSHostingView(
            rootView: OnboardingView(controller: controller, uiState: uiState) { [weak window, weak self] in
                window?.close()
                self?.showCommandBar()
            }
        )
        onboardingWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    public func showSettings() {
        if let existing = settingsWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 660, height: 520),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Zeus Settings"
        window.center()
        window.isReleasedWhenClosed = false
        let uiState = SettingsUIState()
        window.contentView = NSHostingView(rootView: SettingsView(controller: controller, uiState: uiState))
        settingsWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
