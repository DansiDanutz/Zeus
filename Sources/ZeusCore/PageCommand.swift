import Foundation

/// One step inside a web page, carried out by the browser itself: without the pointer, the keyboard or the clipboard.
public struct PageCommand: Codable, Sendable, Equatable {
    public enum Operation: String, Codable, Sendable, CaseIterable {
        case use, fill, fillVault = "fill_vault", select, check, click, scroll
    }

    public let operation: Operation
    /// "P12" for a control, "T2" for a tab, or "up" and "down" when the page itself is scrolled.
    public let target: String
    public let value: String?
    /// The control by its name and the page it is on, for the person and the history. Never asked of the planner.
    private var place: String?

    private enum CodingKeys: String, CodingKey { case operation, target, value }

    public func described(on place: String) -> PageCommand {
        var known = self
        known.place = place
        return known
    }

    public init(operation: Operation, target: String, value: String? = nil) {
        self.operation = operation
        self.target = target
        self.value = value
    }

    /// Nil for anything that is not exactly one of the known steps.
    public init?(operation: String, target: String, value: String?) {
        guard let operation = Operation(rawValue: operation.lowercased()) else { return nil }
        let target = target.trimmingCharacters(in: .whitespacesAndNewlines)
        let isControl = target.wholeMatch(of: #/(?i)P\d+(?:\.\d+)?/#) != nil
        let isTab = target.wholeMatch(of: #/(?i)T\d+/#) != nil
        switch operation {
        case .use: guard isTab, value == nil else { return nil }
        case .fill, .select: guard isControl, value != nil else { return nil }
        case .fillVault:
            guard isControl, let slot = value, BlindVaultSlot.isValid(slot) else { return nil }
        case .check: guard isControl, ["on", "off", nil].contains(value?.lowercased()) else { return nil }
        case .click: guard isControl, value == nil else { return nil }
        case .scroll: guard value == nil, isControl || ["up", "down"].contains(target.lowercased()) else { return nil }
        }
        let isWay = operation == .scroll && !isControl
        self.init(operation: operation, target: isWay ? target.lowercased() : target.uppercased(), value: operation == .check ? value?.lowercased() ?? "on" : value)
    }

    /// Whether the page can be different afterwards.
    public var changesPage: Bool { operation != .use && operation != .scroll }

    public var summary: String {
        if operation == .fillVault {
            return "page fill_vault \(target) [slot:\(value ?? "")]" + (place.map { " — \($0)" } ?? "")
        }
        let clipped = value.map { $0.count > 160 ? String($0.prefix(160)) + "…" : $0 }
        return "page \(operation.rawValue) \(target)" + (clipped.map { " \"\($0)\"" } ?? "") + (place.map { " — \($0)" } ?? "")
    }
}
