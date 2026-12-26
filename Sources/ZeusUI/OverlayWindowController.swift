import AppKit
import Combine
import CoreGraphics
import QuartzCore
import SwiftUI
import ZeusCore
import ZeusDesktop

public final class KeyableHUDPanel: NSPanel {
    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }

    public override func sendEvent(_ event: NSEvent) {
        if Self.isZeusInjectedEvent(event) {
            return
        }
        super.sendEvent(event)
    }

    /// Drops synthetic mouse and keyboard events tagged with `zeusEventMagic` so Zeus
    /// can never accidentally click its own Stop, Confirm, or Mode controls.
    public static func isZeusInjectedEvent(_ event: NSEvent) -> Bool {
        switch event.type {
        case .leftMouseDown, .leftMouseUp, .leftMouseDragged,
             .rightMouseDown, .rightMouseUp, .rightMouseDragged,
             .otherMouseDown, .otherMouseUp, .otherMouseDragged,
             .mouseMoved, .scrollWheel,
             .keyDown, .keyUp, .flagsChanged:
            if let cgEvent = event.cgEvent,
               cgEvent.getIntegerValueField(.eventSourceUserData) == zeusEventMagic {
                return true
            }
            return false
        default:
            return false
        }
    }
}

public final class CanvasOverlayPanel: NSPanel {
    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }
}

/// Custom `NSHostingView` subclass allowing borderless HUD dragging via AppKit.
private final class DraggableHostingView<Content: View>: NSHostingView<Content> {
    override var mouseDownCanMoveWindow: Bool { true }
}

/// Translucent `.hudWindow` container with a clean capsule / continuous rounded-rect mask.
final class HUDVisualEffectContainerView: NSVisualEffectView {
    private var currentCornerRadius: CGFloat = 26.0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        material = .hudWindow
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        applyCornerRadius(26.0)
    }

    func applyCornerRadius(_ radius: CGFloat) {
        let clamped = max(16.0, min(26.0 * BarScale.zoomRange.upperBound, radius))
        if abs(currentCornerRadius - clamped) < 0.5 && (layer?.cornerRadius ?? 0) > 0 {
            return
        }
        currentCornerRadius = clamped
        layer?.cornerRadius = clamped
    }
}

/// Explicit drag-handle `NSView` supporting single-drag repositioning and double-click snap-to-center.
public struct WindowDragArea: NSViewRepresentable {
    public let showsOpenHandCursor: Bool
    public let onDoubleClick: (() -> Void)?

    public init(
        showsOpenHandCursor: Bool = false,
        onDoubleClick: (() -> Void)? = nil
    ) {
        self.showsOpenHandCursor = showsOpenHandCursor
        self.onDoubleClick = onDoubleClick
    }

    public func makeNSView(context: Context) -> DragHandleNSView {
        let view = DragHandleNSView()
        view.showsOpenHandCursor = showsOpenHandCursor
        view.onDoubleClick = onDoubleClick
        return view
    }

    public func updateNSView(_ nsView: DragHandleNSView, context: Context) {
        nsView.showsOpenHandCursor = showsOpenHandCursor
        nsView.onDoubleClick = onDoubleClick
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

    public var onDoubleClick: (() -> Void)?

    public override var mouseDownCanMoveWindow: Bool { true }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    public override func mouseDown(with event: NSEvent) {
        if event.clickCount >= 2, let onDoubleClick {
            onDoubleClick()
            return
        }
        window?.performDrag(with: event)
    }

    public override func resetCursorRects() {
        super.resetCursorRects()
        if showsOpenHandCursor {
            addCursorRect(bounds, cursor: .openHand)
        }
    }
}

public enum HUDDodgePolicy {
    /// Returns a non-overlapping AppKit frame inside `visibleFrameAppKit` when the logical CG target
    /// point lands inside `hudFrameAppKit` expanded by `padding`, or `nil` if no dodge is needed.
    public static func dodgedFrame(
        forTargetLogicalPoint point: CGPoint,
        hudFrameAppKit: CGRect,
        visibleFrameAppKit: CGRect,
        primaryScreenHeight: CGFloat,
        padding: CGFloat = 18.0
    ) -> CGRect? {
        let appKitPt = CGPoint(x: point.x, y: primaryScreenHeight - point.y)
        guard hudFrameAppKit.insetBy(dx: -padding, dy: -padding).contains(appKitPt) else {
            return nil
        }
        let width = hudFrameAppKit.width
        let height = hudFrameAppKit.height
        let minX = visibleFrameAppKit.minX + 8.0
        let maxX = max(minX, visibleFrameAppKit.maxX - width - 8.0)
        let minY = visibleFrameAppKit.minY + 12.0
        let maxY = max(minY, visibleFrameAppKit.maxY - height - 4.0)

        // 1) Prefer dropping directly below the target.
        let belowY = round(appKitPt.y - padding - height)
        if belowY >= minY {
            return CGRect(
                x: min(max(hudFrameAppKit.origin.x, minX), maxX),
                y: min(belowY, maxY),
                width: width,
                height: height
            )
        }
        // 2) Otherwise dodge right of the target.
        let rightX = round(appKitPt.x + padding)
        if rightX <= maxX {
            return CGRect(
                x: max(rightX, minX),
                y: min(max(hudFrameAppKit.origin.y, minY), maxY),
                width: width,
                height: height
            )
        }
        // 3) Otherwise dodge left of the target.
        let leftX = round(appKitPt.x - padding - width)
        if leftX >= minX {
            return CGRect(
                x: min(leftX, maxX),
                y: min(max(hudFrameAppKit.origin.y, minY), maxY),
                width: width,
                height: height
            )
        }
        // 4) Otherwise try positioning directly above the target.
        let aboveY = round(appKitPt.y + padding)
        if aboveY <= maxY {
            return CGRect(
                x: min(max(hudFrameAppKit.origin.x, minX), maxX),
                y: max(aboveY, minY),
                width: width,
                height: height
            )
        }
        // 5) Final fallback: clamp cleanly to the bottom edge inside the visible area.
        return CGRect(
            x: min(max(hudFrameAppKit.origin.x, minX), maxX),
            y: minY,
            width: width,
            height: height
        )
    }
}

/// Skydive-style composer docking: dragging the pill near either top corner snaps it flush.
public enum HUDSnapPolicy {
    public enum Corner: String, Sendable, Equatable {
        case topLeft
        case topRight
    }

    public static func snappedOrigin(
        for frame: CGRect,
        in visibleFrame: CGRect,
        threshold: CGFloat = 28.0,
        topInset: CGFloat = 8.0,
        sideInset: CGFloat = 8.0
    ) -> (origin: CGPoint, corner: Corner)? {
        guard frame.width > 0, frame.height > 0, visibleFrame.width > frame.width else { return nil }
        let topTargetY = round(visibleFrame.maxY - frame.height - topInset)
        guard abs(frame.origin.y - topTargetY) <= threshold else { return nil }
        let leftTargetX = round(visibleFrame.minX + sideInset)
        let rightTargetX = round(visibleFrame.maxX - frame.width - sideInset)
        let dLeft = abs(frame.origin.x - leftTargetX)
        let dRight = abs(frame.origin.x - rightTargetX)
        if dLeft <= threshold && dLeft <= dRight {
            return (CGPoint(x: leftTargetX, y: topTargetY), .topLeft)
        }
        if dRight <= threshold {
            return (CGPoint(x: rightTargetX, y: topTargetY), .topRight)
        }
        return nil
    }
}

@MainActor
public final class OverlayWindowController: NSObject, NSWindowDelegate {
    nonisolated private static let centerXKey = "zeus.hud.v2.centerX"
    nonisolated private static let topYKey = "zeus.hud.v2.topY"

    private static let minHUDWidth: CGFloat = 276.0
    private static let maxHUDWidth: CGFloat = 420.0
    private static let minHUDHeight: CGFloat = 52.0
    private static let maxHUDHeight: CGFloat = 520.0
    private static let menuBarTopOffset: CGFloat = 8.0

    private let controller: AppController
    private var hudPanel: KeyableHUDPanel?
    private var hudEffectView: HUDVisualEffectContainerView?
    private var hudHostingView: NSView?
    private var canvasPanel: CanvasOverlayPanel?
    private var onboardingWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private let settingsState = SettingsUIState()
    private var historyConsoleWindow: NSWindow?
    nonisolated(unsafe) private var moveObserver: NSObjectProtocol?
    nonisolated(unsafe) private var screenChangeObserver: NSObjectProtocol?
    nonisolated(unsafe) private var historyConsoleCloseObserver: NSObjectProtocol?
    private static let maxQuestionHUDWidth: CGFloat = 800
    private static let maxQuestionHUDHeight: CGFloat = 680
    private var replyCancellable: AnyCancellable?
    private var lastPresentedQASequence: UInt64 = 0
    private var layoutCancellable: AnyCancellable?
    private var programmaticResizeDepth: Int = 0
    private var lastMeasuredSwiftUIHeight: CGFloat = OverlayWindowController.minHUDHeight
    private var isHUDGhosted: Bool = false
    private var isHUDDodged: Bool = false
    private var hudSnapCorner: HUDSnapPolicy.Corner?
    private var anchoredCenterX: CGFloat?
    private var anchoredTopY: CGFloat?

    static func resolvedAnchor(
        anchoredCenterX: CGFloat?,
        anchoredTopY: CGFloat?,
        fallbackFrame: CGRect
    ) -> (centerX: CGFloat, topY: CGFloat) {
        (
            centerX: anchoredCenterX ?? fallbackFrame.midX,
            topY: anchoredTopY ?? fallbackFrame.maxY
        )
    }

    public init(controller: AppController) {
        self.controller = controller
        super.init()
        controller.widestBar = { [weak self] in self?.widestBar ?? .infinity }
    }

    private var widestBar: CGFloat {
        max(Self.minHUDWidth, (safeVisibleFrame(for: hudPanel?.screen ?? NSScreen.main).width - 32) / controller.barScale.zoom)
    }

    deinit {
        if let moveObserver {
            NotificationCenter.default.removeObserver(moveObserver)
        }
        if let screenChangeObserver {
            NotificationCenter.default.removeObserver(screenChangeObserver)
        }
        if let historyConsoleCloseObserver {
            NotificationCenter.default.removeObserver(historyConsoleCloseObserver)
        }
    }

    public func ensureOverlaysCreated() {
        controller.onRequestOpenHistoryConsole = { [weak self] in
            self?.showHistoryConsole()
        }
        if canvasPanel == nil {
            let screenFrame = NSScreen.screens.first?.frame ?? NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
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
            // Canvas sharingType dynamically honors letModelSeeDrawings.
            panel.sharingType = controller.config.letModelSeeDrawings ? .readOnly : .none
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.contentView = NSHostingView(rootView: ReticleOverlayView(controller: controller))
            panel.orderFrontRegardless()
            canvasPanel = panel
            OwnWindowAccessibility.setClickThroughWindow(panel.windowNumber)

            controller.onDrawingVisibilityChanged = { [weak panel] visible in
                panel?.sharingType = visible ? .readOnly : .none
            }
        }

        if hudPanel == nil {
            let zoom = controller.barScale.zoom
            let initialWidth = (clampedHUDWidth(controller.preferredPillWidth) * zoom).rounded()
            let initialHeight = (Self.minHUDHeight * zoom).rounded(.up)
            let initialOrigin = restoredHUDOrigin(width: initialWidth, height: initialHeight)
            anchoredCenterX = initialOrigin.x + initialWidth / 2.0
            anchoredTopY = initialOrigin.y + initialHeight

            let panel = KeyableHUDPanel(
                contentRect: NSRect(x: initialOrigin.x, y: initialOrigin.y, width: initialWidth, height: initialHeight),
                styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView, .resizable],
                backing: .buffered,
                defer: false
            )
            panel.level = .floating
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.isMovable = true
            panel.isMovableByWindowBackground = true
            panel.delegate = self
            // HUD is ALWAYS invisible to ScreenCaptureKit / vision captures.
            panel.sharingType = .none
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

            let effectView = HUDVisualEffectContainerView(
                frame: NSRect(x: 0, y: 0, width: initialWidth, height: initialHeight)
            )
            effectView.autoresizingMask = [.width, .height]

            controller.onSnapHUDToCenter = { [weak self] in
                self?.snapHUDToCenter()
            }
            controller.onResignHUDFocus = { [weak panel] in
                panel?.makeFirstResponder(panel?.contentView)
                panel?.resignKey()
            }
            controller.onSpatialTargetUpdated = { [weak self] point in
                self?.updateHUDGhosting(forTargetLogicalPoint: point)
            }

            let hosting = DraggableHostingView(
                rootView: CommandBarView(
                    controller: controller,
                    onOpenSettings: { [weak self] in self?.showSettings() },
                    onOpenModels: { [weak self] in self?.showSettings(pane: .models) },
                    onOpenOnboarding: { [weak self] in self?.showOnboarding() },
                    onHideCommandBar: { [weak self] in self?.hideCommandBar() },
                    onSnapToCenter: { [weak self] in self?.snapHUDToCenter() },
                    onOpenHistoryConsole: { [weak self] in self?.showHistoryConsole() },
                    onMeasuredContentHeight: { [weak self] height in
                        Task { @MainActor [weak self] in
                            guard let self, height.isFinite, height >= Self.minHUDHeight else { return }
                            let rounded = ceil(height)
                            if abs(self.lastMeasuredSwiftUIHeight - rounded) > 0.5 {
                                self.lastMeasuredSwiftUIHeight = rounded
                                self.resizeHUDToFit(animated: true)
                            }
                        }
                    }
                )
            )
            hosting.sizingOptions = []
            hosting.translatesAutoresizingMaskIntoConstraints = false
            hosting.wantsLayer = true
            hosting.layer?.backgroundColor = NSColor.clear.cgColor

            effectView.addSubview(hosting)
            NSLayoutConstraint.activate([
                hosting.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
                hosting.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
                hosting.topAnchor.constraint(equalTo: effectView.topAnchor),
                hosting.bottomAnchor.constraint(equalTo: effectView.bottomAnchor),
            ])

            panel.contentView = effectView
            hudEffectView = effectView
            hudHostingView = hosting

            moveObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didMoveNotification,
                object: panel,
                queue: .main
            ) { [weak self, weak panel] _ in
                MainActor.assumeIsolated {
                    guard let self, self.programmaticResizeDepth == 0, let frame = panel?.frame else { return }
                    self.anchoredCenterX = frame.midX
                    self.anchoredTopY = frame.maxY
                    UserDefaults.standard.set(Double(frame.midX), forKey: OverlayWindowController.centerXKey)
                    UserDefaults.standard.set(Double(frame.maxY), forKey: OverlayWindowController.topYKey)
                    let visible = self.safeVisibleFrame(for: panel?.screen ?? NSScreen.main)
                    if let snap = HUDSnapPolicy.snappedOrigin(for: frame, in: visible) {
                        self.hudSnapCorner = snap.corner
                        self.anchoredCenterX = snap.origin.x + frame.width / 2.0
                        self.anchoredTopY = snap.origin.y + frame.height
                        UserDefaults.standard.set(Double(self.anchoredCenterX ?? frame.midX), forKey: OverlayWindowController.centerXKey)
                        UserDefaults.standard.set(Double(self.anchoredTopY ?? frame.maxY), forKey: OverlayWindowController.topYKey)
                        self.applyHUDFrame(NSRect(origin: snap.origin, size: frame.size), animated: !ZeusTheme.shouldReduceMotion)
                    } else {
                        self.hudSnapCorner = nil
                    }
                }
            }

            hudPanel = panel
            controller.isHUDVisible = panel.isVisible
            replyCancellable = controller.$isLiveReplyQuestionAnswer
                .combineLatest(controller.$liveReplyText, controller.$liveReplySequence)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    self?.resizeHUDToFit(animated: false)
                    self?.presentNewQuestionAnswer()
                }
            layoutCancellable = controller.objectWillChange
                .throttle(for: .milliseconds(32), scheduler: DispatchQueue.main, latest: true)
                .sink { [weak self] _ in
                    self?.resizeHUDToFit(animated: true)
                }

            DispatchQueue.main.async { [weak self] in
                self?.resizeHUDToFit(animated: false)
            }

            if screenChangeObserver == nil {
                screenChangeObserver = NotificationCenter.default.addObserver(
                    forName: NSApplication.didChangeScreenParametersNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        let screenFrame = NSScreen.screens.first?.frame ?? NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
                        self.canvasPanel?.setFrame(screenFrame, display: true)
                        self.resizeHUDToFit(animated: false)
                    }
                }
            }
        }
    }

    // MARK: - Resizing the bar by its edges

    public func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        guard sender === hudPanel, sender.inLiveResize else { return frameSize }
        let isQA = controller.isShowingQuestionAnswerCard
        let zoom = controller.barScale.zoom
        // The content is laid out at its usual text size and then enlarged.
        let content = CGSize(width: frameSize.width / zoom, height: frameSize.height / zoom)
        var scale = controller.barScale
        scale.width = content.width / controller.naturalPillWidth
        // The height follows the content, so only a real change of the edge counts.
        if controller.hasExpandedSheet, abs(frameSize.height - sender.frame.height) > 1 {
            scale = scale.pulled(to: content.height, content: lastMeasuredSwiftUIHeight, limit: isQA ? Self.maxQuestionHUDHeight : Self.maxHUDHeight)
        }
        controller.setBarScale(scale)
        let width = clampedHUDWidth(controller.preferredPillWidth)
        if isQA { controller.questionHUDSize = CGSize(width: width, height: content.height) }
        return NSSize(width: (width * zoom).rounded(), height: (controller.hasExpandedSheet ? max(Self.minHUDHeight, content.height) : Self.minHUDHeight) * zoom)
    }

    public func windowDidEndLiveResize(_ notification: Notification) {
        guard let panel = hudPanel, notification.object as? NSWindow === panel else { return }
        hudSnapCorner = nil
        anchoredCenterX = panel.frame.midX
        anchoredTopY = panel.frame.maxY
        UserDefaults.standard.set(Double(panel.frame.midX), forKey: Self.centerXKey)
        UserDefaults.standard.set(Double(panel.frame.maxY), forKey: Self.topYKey)
        resizeHUDToFit(animated: true)
    }

    public func snapHUDToCenter() {
        guard let panel = hudPanel else { return }
        hudSnapCorner = nil
        UserDefaults.standard.removeObject(forKey: Self.centerXKey)
        UserDefaults.standard.removeObject(forKey: Self.topYKey)

        let visible = safeVisibleFrame(for: panel.screen ?? NSScreen.main)
        let current = panel.frame
        let targetOrigin = defaultTopCenterOrigin(width: current.width, height: current.height, in: visible)
        anchoredCenterX = targetOrigin.x + current.width / 2.0
        anchoredTopY = targetOrigin.y + current.height
        let targetFrame = NSRect(origin: targetOrigin, size: current.size)
        applyHUDFrame(targetFrame, animated: !ZeusTheme.shouldReduceMotion)
    }

    static func shouldPresentQuestionAnswer(
        isShowingCard: Bool,
        sequence: UInt64,
        lastPresentedSequence: UInt64
    ) -> Bool {
        isShowingCard && sequence != 0 && sequence != lastPresentedSequence
    }

    /// Brings a hidden HUD back once per new answer, without taking focus, so it can be hidden again.
    private func presentNewQuestionAnswer() {
        guard Self.shouldPresentQuestionAnswer(
            isShowingCard: controller.isShowingQuestionAnswerCard,
            sequence: controller.liveReplySequence,
            lastPresentedSequence: lastPresentedQASequence
        ) else { return }
        lastPresentedQASequence = controller.liveReplySequence
        if hudPanel?.isVisible == false {
            hudPanel?.orderFrontRegardless()
            controller.isHUDVisible = true
        }
    }

    private func resizeHUDToFit(animated: Bool) {
        guard !isHUDDodged,
              let panel = hudPanel, !panel.inLiveResize,
              let hosting = hudHostingView,
              let effectView = hudEffectView else { return }

        let visible = safeVisibleFrame(for: panel.screen ?? NSScreen.main)
        let isQA = controller.isShowingQuestionAnswerCard
        let zoom = controller.barScale.zoom
        let openHeight = controller.barScale.openHeight ?? 0
        let heightLimit = min(max(openHeight, (isQA ? Self.maxQuestionHUDHeight : Self.maxHUDHeight) * controller.barScale.height), (visible.height - 48) / zoom)
        let contentWidth = clampedHUDWidth(controller.preferredPillWidth)
        let desiredWidth = (contentWidth * zoom).rounded()
        let bounds = CGSize(width: contentWidth, height: heightLimit)
        if isQA && controller.questionHUDSize != bounds { controller.questionHUDSize = bounds }
        let contentHeight: CGFloat
        if controller.hasExpandedSheet {
            hosting.layoutSubtreeIfNeeded()
            let fitting = ceil(hosting.fittingSize.height)
            let measured = max(fitting, lastMeasuredSwiftUIHeight, openHeight)
            contentHeight = min(heightLimit, max(Self.minHUDHeight, measured))
        } else {
            lastMeasuredSwiftUIHeight = Self.minHUDHeight
            contentHeight = Self.minHUDHeight
        }
        let desiredHeight = (contentHeight * zoom).rounded(.up)

        let isCollapsedPill = contentHeight <= Self.minHUDHeight + 2.0
        effectView.applyCornerRadius((isCollapsedPill ? 26.0 : 22.0) * zoom)

        var (centerX, topY) = Self.resolvedAnchor(
            anchoredCenterX: anchoredCenterX,
            anchoredTopY: anchoredTopY,
            fallbackFrame: panel.frame
        )
        if let corner = hudSnapCorner {
            switch corner {
            case .topLeft:
                centerX = visible.minX + 8.0 + desiredWidth / 2.0
            case .topRight:
                centerX = visible.maxX - 8.0 - desiredWidth / 2.0
            }
            anchoredCenterX = centerX
        }

        // Smoothly anchor horizontal center AND top edge so expanding never jumps.
        var newX = round(centerX - desiredWidth / 2.0)
        let minX = visible.minX + 8.0
        let maxX = max(minX, visible.maxX - desiredWidth - 8.0)
        newX = min(max(newX, minX), maxX)

        var newY = round(topY - desiredHeight)
        let minY = visible.minY + 12.0
        let maxY = max(minY, visible.maxY - desiredHeight - 4.0)
        newY = min(max(newY, minY), maxY)

        let current = panel.frame
        guard abs(current.origin.x - newX) > 1.0
                || abs(current.origin.y - newY) > 1.0
                || abs(current.width - desiredWidth) > 1.0
                || abs(current.height - desiredHeight) > 1.5 else {
            return
        }

        let targetFrame = NSRect(x: newX, y: newY, width: desiredWidth, height: desiredHeight)
        applyHUDFrame(targetFrame, animated: animated && !ZeusTheme.shouldReduceMotion)
    }

    private func applyHUDFrame(_ targetFrame: NSRect, animated: Bool) {
        guard let panel = hudPanel else { return }
        // Guarantee HUD stays invisible to capture on every state transition.
        if panel.sharingType != .none {
            panel.sharingType = .none
        }

        programmaticResizeDepth += 1
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().setFrame(targetFrame, display: true)
            } completionHandler: { [weak self, weak panel] in
                Task { @MainActor [weak self, weak panel] in
                    panel?.invalidateShadow()
                    guard let self else { return }
                    self.programmaticResizeDepth = max(0, self.programmaticResizeDepth - 1)
                }
            }
        } else {
            panel.setFrame(targetFrame, display: true, animate: false)
            panel.invalidateShadow()
            programmaticResizeDepth = max(0, programmaticResizeDepth - 1)
        }
    }

    private func safeVisibleFrame(for screen: NSScreen?) -> NSRect {
        guard let screen else {
            return NSRect(x: 0, y: 0, width: 1440, height: 900)
        }
        var rect = screen.visibleFrame
        let safeTop = screen.frame.maxY - screen.safeAreaInsets.top
        if rect.maxY > safeTop {
            rect.size.height = max(120.0, safeTop - rect.minY)
        }
        return rect
    }

    private func clampedHUDWidth(_ width: CGFloat) -> CGFloat {
        if controller.isShowingQuestionAnswerCard {
            return max(Self.minHUDWidth, min(Self.maxQuestionHUDWidth * controller.barScale.width, widestBar, round(width)))
        }
        let scale = controller.barScale.width
        return min(Self.maxHUDWidth * max(1, scale), widestBar, max(Self.minHUDWidth * min(1, scale), round(width)))
    }

    private func defaultTopCenterOrigin(width: CGFloat, height: CGFloat, in visible: NSRect) -> NSPoint {
        NSPoint(
            x: round(visible.midX - width / 2.0),
            y: round(visible.maxY - height - Self.menuBarTopOffset)
        )
    }

    private func restoredHUDOrigin(width: CGFloat, height: CGFloat) -> NSPoint {
        let fallbackVisible = safeVisibleFrame(for: NSScreen.main)
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.centerXKey) != nil,
           defaults.object(forKey: Self.topYKey) != nil {
            let savedCenterX = CGFloat(defaults.double(forKey: Self.centerXKey))
            let savedTopY = CGFloat(defaults.double(forKey: Self.topYKey))
            let probePoint = NSPoint(x: savedCenterX, y: savedTopY - height / 2.0)
            let matchedScreen = NSScreen.screens.first { $0.frame.contains(probePoint) }
            let targetVisible = matchedScreen.map { safeVisibleFrame(for: $0) } ?? fallbackVisible

            let minX = targetVisible.minX + 8.0
            let maxX = max(minX, targetVisible.maxX - width - 8.0)
            let minY = targetVisible.minY + 12.0
            let maxY = max(minY, targetVisible.maxY - height - 4.0)

            let originX = min(max(round(savedCenterX - width / 2.0), minX), maxX)
            let originY = min(max(round(savedTopY - height), minY), maxY)
            return NSPoint(x: originX, y: originY)
        }
        return defaultTopCenterOrigin(width: width, height: height, in: fallbackVisible)
    }

    /// Returns true when a CG/logical target coordinate falls inside (or within `padding` pt of)
    /// the HUD's AppKit screen rectangle so the pill can turn click-through automatically.
    public static func shouldGhostHUD(
        forLogicalPoint point: CGPoint,
        hudFrameAppKit: CGRect,
        primaryScreenHeight: CGFloat,
        padding: CGFloat = 14.0
    ) -> Bool {
        DisplayManager.isLogicalPointInsideAppKitRect(
            point,
            appKitRect: hudFrameAppKit,
            primaryScreenHeight: primaryScreenHeight,
            padding: padding
        )
    }

    public func updateHUDGhosting(forTargetLogicalPoint point: CGPoint?) {
        guard let point, let panel = hudPanel else {
            setHUDGhostPassthrough(false)
            if isHUDDodged {
                isHUDDodged = false
                resizeHUDToFit(animated: true)
            }
            return
        }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? panel.screen?.frame.height ?? 900.0
        let visible = safeVisibleFrame(for: panel.screen ?? NSScreen.main)
        let size = panel.frame.size
        let (centerX, topY) = Self.resolvedAnchor(
            anchoredCenterX: anchoredCenterX,
            anchoredTopY: anchoredTopY,
            fallbackFrame: panel.frame
        )
        let minX = visible.minX + 8.0
        let maxX = max(minX, visible.maxX - size.width - 8.0)
        let minY = visible.minY + 12.0
        let maxY = max(minY, visible.maxY - size.height - 4.0)
        let anchoredFrame = NSRect(
            x: min(max(round(centerX - size.width / 2.0), minX), maxX),
            y: min(max(round(topY - size.height), minY), maxY),
            width: size.width,
            height: size.height
        )

        if let dodged = HUDDodgePolicy.dodgedFrame(
            forTargetLogicalPoint: point,
            hudFrameAppKit: anchoredFrame,
            visibleFrameAppKit: visible,
            primaryScreenHeight: primaryHeight
        ) {
            isHUDDodged = true
            setHUDGhostPassthrough(true)
            applyHUDFrame(dodged, animated: !ZeusTheme.shouldReduceMotion)
        } else {
            setHUDGhostPassthrough(false)
            if isHUDDodged {
                isHUDDodged = false
                resizeHUDToFit(animated: true)
            }
        }
    }

    public func setHUDGhostPassthrough(_ ghost: Bool) {
        guard ghost != isHUDGhosted else { return }
        isHUDGhosted = ghost
        guard let panel = hudPanel else { return }
        panel.ignoresMouseEvents = ghost
        let targetAlpha: CGFloat = ghost ? 0.22 : 1.0
        if ZeusTheme.shouldReduceMotion {
            panel.alphaValue = targetAlpha
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                panel.animator().alphaValue = targetAlpha
            }
        }
    }

    public func showCommandBar() {
        controller.recordExternalFrontmostAppIfNeeded()
        ensureOverlaysCreated()
        guard let hudPanel else { return }
        setHUDGhostPassthrough(false)
        hudPanel.sharingType = .none
        hudPanel.makeKeyAndOrderFront(nil)
        controller.isHUDVisible = true
        NSApp.activate(ignoringOtherApps: true)
    }

    public func hideCommandBar() {
        setHUDGhostPassthrough(false)
        hudPanel?.orderOut(nil)
        controller.isHUDVisible = false
    }

    public func toggleCommandBar() {
        ensureOverlaysCreated()
        guard let hudPanel else { return }
        if hudPanel.isVisible {
            hideCommandBar()
        } else {
            showCommandBar()
        }
    }

    /// Opens in the middle the first time, and later where and as large as the person left it.
    private func rememberFrame(of window: NSWindow, as name: String) {
        window.center()
        window.setFrameAutosaveName("Zeus.\(name)")
    }

    public func showOnboarding() {
        if let existing = onboardingWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 690),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Welcome to Zeus"
        window.minSize = NSSize(width: 600, height: 480)
        rememberFrame(of: window, as: "Welcome")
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

    public func showSettings(pane: SettingsPane? = nil) {
        if let pane { settingsState.selectedPane = pane }
        if let existing = settingsWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 860, height: 660),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Zeus Settings"
        window.minSize = NSSize(width: 640, height: 440)
        rememberFrame(of: window, as: "Settings")
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SettingsView(controller: controller, uiState: settingsState))
        settingsWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    public func showHistoryConsole() {
        controller.openHistoryConsole()
        if let existing = historyConsoleWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Zeus History"
        window.minSize = NSSize(width: 700, height: 480)
        rememberFrame(of: window, as: "History")
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(
            rootView: HistoryConsoleView(
                controller: controller,
                onClose: { [weak window] in window?.close() }
            )
        )
        historyConsoleWindow = window
        historyConsoleCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.controller.closeHistoryConsole()
            }
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
