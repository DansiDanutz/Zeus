import ServiceManagement

/// Opens Zeus when the person logs in.
public enum LoginItem {
    public enum Status: Sendable { case off, needsApproval, on }

    public static var status: Status {
        switch SMAppService.mainApp.status {
        case .enabled: .on
        case .requiresApproval: .needsApproval
        default: .off
        }
    }

    public static func set(_ on: Bool) throws {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }

    public static func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}
