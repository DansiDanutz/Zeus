import AppKit
import CoreGraphics
import Foundation
import ZeusCore

/// Monitors global user input so physical mouse movement or double-Escape immediately pauses
/// or stops Zeus, while strictly ignoring Zeus's own `zeusEventMagic`-tagged events (Opensky #291 fix).
/// The two Zeus shortcuts (⌃Space voice, ⌥Space command bar) are control input, not a takeover.
@MainActor
public final class TakeoverGuard {
    public var onEmergencyStop: (() -> Void)?
    public var onHumanTakeover: (() -> Void)?

    public private(set) var isAgentActive: Bool = false

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var globalKeyMonitor: Any?
    private var globalMouseMonitor: Any?
    private var lastEscTimestamp: Date?
    private var lastPhysicalMoveOrigin: CGPoint?

    public init() {}

    public func setAgentActive(_ active: Bool) {
        isAgentActive = active
        lastPhysicalMoveOrigin = nil
    }

    public func start() {
        stop()

        let mask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.mouseMoved.rawValue) |
            (1 << CGEventType.leftMouseDragged.rawValue)

        let unmanagedSelf = Unmanaged.passUnretained(self).toOpaque()
        if let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, refcon -> Unmanaged<CGEvent>? in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let userData = event.getIntegerValueField(.eventSourceUserData)
                if userData == zeusEventMagic {
                    return Unmanaged.passUnretained(event)
                }

                let keyCode = type == .keyDown ? event.getIntegerValueField(.keyboardEventKeycode) : -1
                let location = event.location
                let flags = type == .keyDown ? event.flags : []
                let guardObj = Unmanaged<TakeoverGuard>.fromOpaque(refcon).takeUnretainedValue()
                Task { @MainActor in
                    guardObj.handlePhysicalEvent(type: type, keyCode: keyCode, location: location, flags: flags)
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: unmanagedSelf
        ) {
            eventTap = tap
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            runLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            return
        }

        // Fallback if Accessibility tap cannot be created yet.
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            Task { @MainActor in
                var flags: CGEventFlags = []
                if event.modifierFlags.contains(.control) { flags.insert(.maskControl) }
                if event.modifierFlags.contains(.option) { flags.insert(.maskAlternate) }
                if event.modifierFlags.contains(.command) { flags.insert(.maskCommand) }
                if event.modifierFlags.contains(.shift) { flags.insert(.maskShift) }
                self?.handlePhysicalEvent(type: .keyDown, keyCode: Int64(event.keyCode), location: .zero, flags: flags)
            }
        }
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            Task { @MainActor in
                self?.handlePhysicalEvent(type: .leftMouseDown, keyCode: -1, location: event.locationInWindow, flags: [])
            }
        }
    }

    public func stop() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        if let km = globalKeyMonitor {
            NSEvent.removeMonitor(km)
            globalKeyMonitor = nil
        }
        if let mm = globalMouseMonitor {
            NSEvent.removeMonitor(mm)
            globalMouseMonitor = nil
        }
    }

    public static func shouldIgnoreSyntheticEvent(userData: Int64) -> Bool {
        userData == zeusEventMagic
    }

    /// ⌃Space and ⌥Space are Zeus's own global shortcuts (voice and command bar).
    /// They must not pause the running session before its handler can turn the
    /// spoken/text command into steering.
    nonisolated public static func isReservedShortcut(keyCode: Int64, flags: CGEventFlags) -> Bool {
        guard keyCode == 49 else { return false }
        let mask = CGEventFlags.maskControl.rawValue | CGEventFlags.maskAlternate.rawValue
            | CGEventFlags.maskCommand.rawValue | CGEventFlags.maskShift.rawValue
        let relevant = flags.rawValue & mask
        return relevant == CGEventFlags.maskControl.rawValue
            || relevant == CGEventFlags.maskAlternate.rawValue
    }

    private func handlePhysicalEvent(type: CGEventType, keyCode: Int64, location: CGPoint, flags: CGEventFlags) {
        if type == .keyDown, Self.isReservedShortcut(keyCode: keyCode, flags: flags) {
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

        guard isAgentActive else { return }

        switch type {
        case .leftMouseDown, .rightMouseDown, .leftMouseDragged, .keyDown:
            onHumanTakeover?()
        case .mouseMoved:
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
