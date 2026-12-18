import AppKit
import Combine
import SwiftUI

public final class KeyableHUDPanel: NSPanel {
    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }
}

public final class CanvasOverlayPanel: NSPanel {
    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }
}

/// Custom `NSHostingView` subclass allowing borderless HUD dragging via AppKit.
private final class DraggableHostingView<Content: View>: NSHostingView<Content> {
    override var mouseDownCanMoveWindow: Bool { true }
}

/// Explicit drag-handle `NSView` so SwiftUI overlays never block window repositioning.
public struct WindowDragArea: NSViewRepresentable {
    public let showsOpenHandCursor: Bool

    public init(showsOpenHandCursor: Bool = false) {
        self.showsOpenHandCursor = showsOpenHandCursor
    }

    public func makeNSView(context: Context) -> DragHandleNSView {
        let view = DragHandleNSView()
        view.showsOpenHandCursor = showsOpenHandCursor
        return view
    }

    public func updateNSView(_ nsView: DragHandleNSView, context: Context) {
        nsView.showsOpenHandCursor = showsOpenHandCursor
    }
}

public final class DragHandleNSView: NSView {
    public var showsOpenHandCursor: Bool = false {
        didSet {
            if oldValue != showsOpenHandCursor {
                window?.invalidateCursorRects(for: self)
            }
        }
    }

    public override var mouseDownCanMoveWindow: Bool { true }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    public override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }

    public override func resetCursorRects() {
        super.resetCursorRects()
        if showsOpenHandCursor {
            addCursorRect(bounds, cursor: .openHand)
        }
    }
}

@MainActor
public final class OverlayWindowController {
    nonisolated private static let originXKey = "zeus.hud.originX"
    nonisolated private static let originYKey = "zeus.hud.originY"

    private let controller: AppController
    private var hudPanel: KeyableHUDPanel?
    private var canvasPanel: CanvasOverlayPanel?
    private var onboardingWindow: NSWindow?
    private var settingsWindow: NSWindow?
    nonisolated(unsafe) private var moveObserver: NSObjectProtocol?
    private var layoutCancellable: AnyCancellable?

    public init(controller: AppController) {
        self.controller = controller
    }

    deinit {
        if let moveObserver {
            NotificationCenter.default.removeObserver(moveObserver)
        }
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
            panel.sharingType = controller.config.letModelSeeDrawings ? .readOnly : .none
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.contentView = NSHostingView(rootView: ReticleOverlayView(controller: controller))
            panel.orderFrontRegardless()
            canvasPanel = panel

            controller.onDrawingVisibilityChanged = { [weak panel] visible in
                panel?.sharingType = visible ? .readOnly : .none
            }
        }

        if hudPanel == nil {
            let width: CGFloat = 648
            let height: CGFloat = 152
            let initialOrigin = restoredHUDOrigin(width: width, height: height)

            let panel = KeyableHUDPanel(
                contentRect: NSRect(x: initialOrigin.x, y: initialOrigin.y, width: width, height: height),
                styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            panel.level = .floating
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.isMovable = true
            panel.isMovableByWindowBackground = true
            panel.sharingType = .none // HUD is ALWAYS invisible to vision captures
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.contentView = DraggableHostingView(
                rootView: CommandBarView(
                    controller: controller,
                    onOpenSettings: { [weak self] in self?.showSettings() },
                    onOpenOnboarding: { [weak self] in self?.showOnboarding() },
                    onHideCommandBar: { [weak self] in self?.hideCommandBar() }
                )
            )
            moveObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didMoveNotification,
                object: panel,
                queue: .main
            ) { [weak panel] _ in
                MainActor.assumeIsolated {
                    guard let frame = panel?.frame else { return }
                    UserDefaults.standard.set(Double(frame.origin.x), forKey: OverlayWindowController.originXKey)
                    UserDefaults.standard.set(Double(frame.origin.y), forKey: OverlayWindowController.originYKey)
                }
            }
            hudPanel = panel
            layoutCancellable = controller.objectWillChange
                .debounce(for: .milliseconds(30), scheduler: DispatchQueue.main)
                .sink { [weak self] _ in
                    self?.resizeHUDToFit()
                }
            DispatchQueue.main.async { [weak self] in
                self?.resizeHUDToFit()
            }
        }
    }

    private func resizeHUDToFit() {
        guard let panel = hudPanel, let contentView = panel.contentView else { return }
        contentView.layoutSubtreeIfNeeded()
        let desiredHeight = min(440, max(124, ceil(contentView.fittingSize.height)))
        let current = panel.frame
        guard abs(current.height - desiredHeight) > 2.0 else { return }

        let visible = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        // Anchor top edge of HUD so opening the conversation drawer grows smoothly downward.
        var newY = current.maxY - desiredHeight
        if newY < visible.minY + 12 {
            newY = min(visible.maxY - desiredHeight - 12, visible.minY + 12)
        }
        let targetFrame = NSRect(x: current.origin.x, y: newY, width: current.width, height: desiredHeight)
        panel.setFrame(targetFrame, display: true, animate: false)
    }

    private func restoredHUDOrigin(width: CGFloat, height: CGFloat) -> NSPoint {
        let fallbackVisible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.originXKey) != nil,
           defaults.object(forKey: Self.originYKey) != nil {
            let savedX = defaults.double(forKey: Self.originXKey)
            let savedY = defaults.double(forKey: Self.originYKey)
            let midPoint = NSPoint(x: savedX + width / 2.0, y: savedY + height / 2.0)
            let targetVisible = NSScreen.screens.first { $0.frame.contains(midPoint) }?.visibleFrame ?? fallbackVisible
            let minX = targetVisible.minX
            let maxX = max(minX, targetVisible.maxX - width)
            let minY = targetVisible.minY
            let maxY = max(minY, targetVisible.maxY - height)
            return NSPoint(
                x: min(max(CGFloat(savedX), minX), maxX),
                y: min(max(CGFloat(savedY), minY), maxY)
            )
        }
        return NSPoint(
            x: fallbackVisible.midX - width / 2.0,
            y: fallbackVisible.minY + 34.0
        )
    }

    public func showCommandBar() {
        ensureOverlaysCreated()
        guard let hudPanel else { return }
        hudPanel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    public func hideCommandBar() {
        hudPanel?.orderOut(nil)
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
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 580),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Zeus Control Center"
        window.minSize = NSSize(width: 740, height: 540)
        window.center()
        window.isReleasedWhenClosed = false
        let uiState = SettingsUIState()
        window.contentView = NSHostingView(rootView: SettingsView(controller: controller, uiState: uiState))
        settingsWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
