import Carbon
import Foundation
import ZeusCore

private let zeusHotKeySignature: OSType = 0x5A455553 // 'ZEUS'

private let carbonHotKeyCallback: EventHandlerUPP = { _, event, userData in
    guard let event, let userData else { return OSStatus(eventNotHandledErr) }
    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )
    guard status == noErr else { return status }
    let center = Unmanaged<CarbonHotKeyCenter>.fromOpaque(userData).takeUnretainedValue()
    center.handle(hotKeyID: hotKeyID.id)
    return noErr
}

/// Registers process-wide Carbon hotkeys (`RegisterEventHotKey`) that work
/// without Accessibility permission and survive the main app quitting.
final class CarbonHotKeyCenter {
    private var handlerRef: EventHandlerRef?
    private var hotKeyRefs: [UInt32: EventHotKeyRef] = [:]
    private var actions: [UInt32: @Sendable () -> Void] = [:]

    private func ensureHandlerInstalled() {
        guard handlerRef == nil else { return }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        InstallEventHandler(
            GetApplicationEventTarget(),
            carbonHotKeyCallback,
            1,
            &eventType,
            Unmanaged.passUnretained(self).toOpaque(),
            &handlerRef
        )
    }

    @discardableResult
    func register(spec: ShortcutSpec, id: UInt32, action: @escaping @Sendable () -> Void) -> OSStatus {
        ensureHandlerInstalled()
        let hotKeyID = EventHotKeyID(signature: zeusHotKeySignature, id: id)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            spec.keyCode,
            spec.carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr, let ref {
            hotKeyRefs[id] = ref
            actions[id] = action
        }
        return status
    }

    func unregisterAll() {
        for (_, ref) in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        actions.removeAll()
    }

    func shutdown() {
        unregisterAll()
        if let handlerRef {
            RemoveEventHandler(handlerRef)
            self.handlerRef = nil
        }
    }

    fileprivate func handle(hotKeyID id: UInt32) {
        let action = actions[id]
        DispatchQueue.main.async {
            action?()
        }
    }
}
