import ServiceManagement

/// Opens Zeus when the person logs in. macOS keeps the choice, so it also shows a change made in System Settings.
public enum LoginItem {
    public static var isOn: Bool { SMAppService.mainApp.status == .enabled }

    /// True when macOS waits for the person to allow it in System Settings.
    public static var needsApproval: Bool { SMAppService.mainApp.status == .requiresApproval }

    public static func set(_ on: Bool) throws {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }

    public static func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}
