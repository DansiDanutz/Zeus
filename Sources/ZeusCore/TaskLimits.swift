import Foundation

/// The same bounds for the app, the command line and other programs.
public enum TaskLimits {
    public static let mostSteps = 50
    /// Time in which Zeus works. Waiting for the person does not count.
    public static let longestTask: Double = 45 * 60

    public static func steps(_ wanted: Int) -> Int { min(mostSteps, max(1, wanted)) }
}
