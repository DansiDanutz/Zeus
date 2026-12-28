import Foundation

/// What Zeus can do without a window, for Settings and `zeus mac`.
public struct NativeStatus: Sendable, Equatable, Identifiable {
    public let name: String
    public let state: String
    public let isReady: Bool
    /// What is supported and what is not.
    public let support: String
    public var id: String { name }
}

public extension NativeDesk {
    /// Only looks; it asks for no permission.
    func status() -> [NativeStatus] { capabilities.map(Self.status) }

    private static func status(_ capability: any NativeCapability) -> NativeStatus {
        // Calendar and Reminders are one line but two permissions.
        let states = capability.operations.reduce(into: [NativeAccess]()) { found, operation in
            let access = capability.access(for: operation)
            if !found.contains(access) { found.append(access) }
        }
        let texts = states.map { access in
            switch access {
            case .allowed: states.count == 1 ? "Ready" : "Partly ready"
            case .notAsked: "macOS asks you the first time a task needs it"
            case let .denied(text): "Not allowed. \(text)"
            case let .unavailable(text): "Not available: \(text)"
            }
        }
        return NativeStatus(name: capability.name, state: texts.joined(separator: " · "), isReady: states == [.allowed], support: capability.support)
    }
}
