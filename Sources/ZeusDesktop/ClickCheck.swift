import Foundation

/// The last look at what is under the pointer. Moving there takes a moment, in which a window can change, so a
/// driver asks right before the button goes down.
public enum ClickCheck {
    /// Set around a driver call by whoever chose the control. It throws when the click must not happen.
    @TaskLocal public static var beforePress: (@Sendable () throws -> Void)?

    public static func run() throws { try beforePress?() }
}
