import AppKit
import CoreGraphics
import Foundation
import ZeusCore

/// Monitors global user input so a click, a key press or double-Escape immediately pauses or stops
/// Zeus (mouse movement alone only when `pausesOnMouseMove`), while strictly ignoring Zeus's own `zeusEventMagic`-tagged events (Opensky #291 fix).
/// The two Zeus shortcuts (⌃Space voice, ⌥Space command bar) are control input, not a takeover.
@MainActor
public final class TakeoverGuard {
    public enum MonitoringMode: String, Sendable, Equatable {
        case stopped
        case eventTap
        case fallbackGlobalMonitor
    }

    private final class TapBox: @unchecked Sendable {
        let lock = NSLock()
        weak var target: TakeoverGuard?
        var tap: CFMachPort?
        var isInvalidated: Bool = false
        var activationEpoch: UInt64 = 0

        init(target: TakeoverGuard, activationEpoch: UInt64 = 0) {
            self.target = target
            self.activationEpoch = activationEpoch
        }
    }

    private final class LifetimeResources: @unchecked Sendable {
        let lock = NSLock()
        var eventTap: CFMachPort?
        var runLoopSource: CFRunLoopSource?
        var tapBox: TapBox?
        var tapBoxOpaque: UnsafeMutableRawPointer?
        var globalKeyMonitor: Any?
        var globalMouseMonitor: Any?
        var activationEpoch: UInt64 = 0
    }

    nonisolated public static let defaultReservedShortcuts = reservedShortcuts(voice: "", command: "")

    /// The shortcuts that open Zeus itself. One that cannot be read counts as its default, as when it is pressed.
    nonisolated public static func reservedShortcuts(voice: String, command: String) -> [ShortcutSpec] {
        [ShortcutSpec(shortcut: voice) ?? ShortcutSpec(shortcut: "ctrl+space"),
         ShortcutSpec(shortcut: command) ?? ShortcutSpec(shortcut: "opt+space")].compactMap { $0 }
    }

    /// Asked at every key press, so a shortcut changed in Settings counts at once.
    public var reservedShortcuts: () -> [ShortcutSpec] = { TakeoverGuard.defaultReservedShortcuts }

    public var onEmergencyStop: (() -> Void)?
    public var onHumanTakeover: (() -> Void)?
    public var onPermissionDegraded: ((String) -> Void)?
    public var onUserClick: ((CGPoint) -> Void)?

    /// Whether moving the mouse alone counts as taking over. When it does not, Zeus works in the gaps.
    public var pausesOnMouseMove: () -> Bool = { true }
    /// Replaced in tests, which share one process and would otherwise make each other wait.
    var noteMouseMove: () -> Void = PersonPointer.noteMove

    public private(set) var isAgentActive: Bool = false
    public private(set) var monitoringMode: MonitoringMode = .stopped
    public private(set) var currentActivationEpoch: UInt64 = 0

    private let resources = LifetimeResources()
    private var lastEscTimestamp: Date?
    private var lastPhysicalMoveOrigin: CGPoint?

    public init() {}

    deinit {
        Self.tearDown(resources: resources)
    }

    public func setAgentActive(_ active: Bool) {
        if active && monitoringMode == .fallbackGlobalMonitor { start() }
        currentActivationEpoch &+= 1
        let nextEpoch = currentActivationEpoch
        let activeTapBox = resources.lock.withLock { () -> TapBox? in
            resources.activationEpoch = nextEpoch
            return resources.tapBox
        }
        if let activeTapBox {
            activeTapBox.lock.withLock {
                activeTapBox.activationEpoch = nextEpoch
            }
        }
        isAgentActive = active
        lastPhysicalMoveOrigin = nil
    }

    @discardableResult
    public func start() -> MonitoringMode {
        stop()

        let mask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.mouseMoved.rawValue) |
            (1 << CGEventType.leftMouseDragged.rawValue)

        let box = TapBox(target: self, activationEpoch: currentActivationEpoch)
        let unmanagedBox = Unmanaged.passRetained(box).toOpaque()
        if let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, refcon -> Unmanaged<CGEvent>? in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let boxRef = Unmanaged<TapBox>.fromOpaque(refcon).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    let tapToReenable: CFMachPort? = boxRef.lock.withLock {
                        boxRef.isInvalidated ? nil : boxRef.tap
                    }
                    if let tapToReenable {
                        CGEvent.tapEnable(tap: tapToReenable, enable: true)
                    }
                    return Unmanaged.passUnretained(event)
                }

                let userData = event.getIntegerValueField(.eventSourceUserData)
                if userData == zeusEventMagic {
                    return Unmanaged.passUnretained(event)
                }

                let (weakTarget, eventEpoch): (TakeoverGuard?, UInt64) = boxRef.lock.withLock {
                    (boxRef.isInvalidated ? nil : boxRef.target, boxRef.activationEpoch)
                }
                guard let target = weakTarget else {
                    return Unmanaged.passUnretained(event)
                }

                let keyCode = type == .keyDown ? event.getIntegerValueField(.keyboardEventKeycode) : -1
                let location = event.location
                let flags = type == .keyDown ? event.flags : []
                Task { @MainActor [weak target] in
                    target?.handlePhysicalEvent(type: type, keyCode: keyCode, location: location, flags: flags, expectedEpoch: eventEpoch)
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: unmanagedBox
        ) {
            box.lock.withLock {
                box.tap = tap
            }
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            resources.lock.withLock {
                resources.eventTap = tap
                resources.runLoopSource = source
                resources.tapBox = box
                resources.tapBoxOpaque = unmanagedBox
            }
            if let source {
                CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            }
            CGEvent.tapEnable(tap: tap, enable: true)
            monitoringMode = .eventTap
            return .eventTap
        }

        // Release the unused box because CGEvent.tapCreate failed.
        Unmanaged<TapBox>.fromOpaque(unmanagedBox).release()

        // Fallback if Accessibility / Input Monitoring tap cannot be created yet.
        let sharedResources = resources
        let keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if let cgEvent = event.cgEvent,
               cgEvent.getIntegerValueField(.eventSourceUserData) == zeusEventMagic {
                return
            }
            var flags: CGEventFlags = []
            if event.modifierFlags.contains(.control) { flags.insert(.maskControl) }
            if event.modifierFlags.contains(.option) { flags.insert(.maskAlternate) }
            if event.modifierFlags.contains(.command) { flags.insert(.maskCommand) }
            if event.modifierFlags.contains(.shift) { flags.insert(.maskShift) }
            let code = Int64(event.keyCode)
            let eventEpoch = sharedResources.lock.withLock { sharedResources.activationEpoch }
            Task { @MainActor [weak self] in
                self?.handlePhysicalEvent(type: .keyDown, keyCode: code, location: .zero, flags: flags, expectedEpoch: eventEpoch)
            }
        }
        let mouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .mouseMoved, .leftMouseDragged]
        ) { [weak self] event in
            if let cgEvent = event.cgEvent,
               cgEvent.getIntegerValueField(.eventSourceUserData) == zeusEventMagic {
                return
            }
            let cgType: CGEventType
            switch event.type {
            case .mouseMoved: cgType = .mouseMoved
            case .leftMouseDragged: cgType = .leftMouseDragged
            case .rightMouseDown: cgType = .rightMouseDown
            default: cgType = .leftMouseDown
            }
            let appKitLoc = NSEvent.mouseLocation
            let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
            let loc = CGPoint(x: appKitLoc.x, y: primaryHeight > 0 ? primaryHeight - appKitLoc.y : appKitLoc.y)
            let eventEpoch = sharedResources.lock.withLock { sharedResources.activationEpoch }
            Task { @MainActor [weak self] in
                self?.handlePhysicalEvent(type: cgType, keyCode: -1, location: loc, flags: [], expectedEpoch: eventEpoch)
            }
        }
        resources.lock.withLock {
            resources.globalKeyMonitor = keyMonitor
            resources.globalMouseMonitor = mouseMonitor
        }
        monitoringMode = .fallbackGlobalMonitor
        onPermissionDegraded?(
            "Accessibility / Input Monitoring permission required for full CGEventTap takeover protection; using fallback global monitor."
        )
        return .fallbackGlobalMonitor
    }

    public func stop() {
        Self.tearDown(resources: resources)
        monitoringMode = .stopped
    }

    private struct MainCleanupPayload: @unchecked Sendable {
        let tap: CFMachPort?
        let source: CFRunLoopSource?
        let box: TapBox?
        let opaque: UnsafeMutableRawPointer?
        let km: Any?
        let mm: Any?

        func releaseAllOnMainThread() {
            if let source {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
            if let opaque {
                Unmanaged<TapBox>.fromOpaque(opaque).release()
            }
            if let km {
                NSEvent.removeMonitor(km)
            }
            if let mm {
                NSEvent.removeMonitor(mm)
            }
        }
    }

    private nonisolated static func tearDown(resources: LifetimeResources) {
        let payload: MainCleanupPayload = resources.lock.withLock {
            let captured = MainCleanupPayload(
                tap: resources.eventTap,
                source: resources.runLoopSource,
                box: resources.tapBox,
                opaque: resources.tapBoxOpaque,
                km: resources.globalKeyMonitor,
                mm: resources.globalMouseMonitor
            )
            resources.eventTap = nil
            resources.runLoopSource = nil
            resources.tapBox = nil
            resources.tapBoxOpaque = nil
            resources.globalKeyMonitor = nil
            resources.globalMouseMonitor = nil
            return captured
        }

        if let box = payload.box {
            box.lock.withLock {
                box.isInvalidated = true
                box.target = nil
                box.tap = nil
            }
        }
        if let tap = payload.tap {
            CFMachPortInvalidate(tap)
        }

        if Thread.isMainThread {
            payload.releaseAllOnMainThread()
        } else {
            // Defer RunLoop source removal and retained box release to main queue so
            // any in-flight tap callback on the main RunLoop finishes before release.
            DispatchQueue.main.async {
                payload.releaseAllOnMainThread()
            }
        }
    }

    public static func shouldIgnoreSyntheticEvent(userData: Int64) -> Bool {
        userData == zeusEventMagic
    }

    /// ⌃Space and ⌥Space are Zeus's own global shortcuts (voice and command bar).
    /// They must not pause the running session before its handler can turn the
    /// spoken/text command into steering.
    nonisolated public static func isReservedShortcut(keyCode: Int64, flags: CGEventFlags) -> Bool {
        isReservedShortcut(keyCode: keyCode, flags: flags, shortcuts: defaultReservedShortcuts)
    }

    nonisolated public static func isReservedShortcut(
        keyCode: Int64,
        flags: CGEventFlags,
        shortcuts: [ShortcutSpec]
    ) -> Bool {
        var modifiers: UInt32 = 0
        if flags.contains(.maskControl) { modifiers |= ShortcutSpec.carbonControl }
        if flags.contains(.maskAlternate) { modifiers |= ShortcutSpec.carbonOption }
        if flags.contains(.maskCommand) { modifiers |= ShortcutSpec.carbonCommand }
        if flags.contains(.maskShift) { modifiers |= ShortcutSpec.carbonShift }
        guard let code = UInt32(exactly: keyCode) else { return false }
        return shortcuts.contains { $0.matches(keyCode: code, carbonModifiers: modifiers) }
    }

    public func handlePhysicalEvent(
        type: CGEventType,
        keyCode: Int64,
        location: CGPoint,
        flags: CGEventFlags,
        expectedEpoch: UInt64? = nil
    ) {
        if type == .keyDown, Self.isReservedShortcut(keyCode: keyCode, flags: flags, shortcuts: reservedShortcuts()) {
            return
        }
        if type == .keyDown && keyCode == 53 {
            let now = Date()
            if let prev = lastEscTimestamp, now.timeIntervalSince(prev) < 0.6 {
                lastEscTimestamp = nil
                onEmergencyStop?()
                return
            }
            lastEscTimestamp = now
            return
        }

        if let expectedEpoch, expectedEpoch != currentActivationEpoch {
            return
        }
        if type == .leftMouseDown {
            onUserClick?(location)
        }
        guard isAgentActive else { return }

        switch type {
        case .leftMouseDown, .rightMouseDown, .leftMouseDragged, .keyDown:
            onHumanTakeover?()
        case .mouseMoved:
            noteMouseMove()
            guard pausesOnMouseMove() else { return }
            if let origin = lastPhysicalMoveOrigin {
                let dx = location.x - origin.x
                let dy = location.y - origin.y
                if hypot(dx, dy) > 28.0 {
                    lastPhysicalMoveOrigin = location
                    onHumanTakeover?()
                }
            } else {
                lastPhysicalMoveOrigin = location
            }
        default:
            break
        }
    }
}
