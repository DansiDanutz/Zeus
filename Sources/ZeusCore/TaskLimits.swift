import Foundation

/// The same bounds for the app, the command line and other programs.
public enum TaskLimits {
    public static let mostSteps = 50
    public static let executorMostSteps = 500
    /// Time in which Zeus works. Waiting for the person does not count.
    public static let longestTask: Double = 45 * 60
    public static let unlimitedDuration: Double = .infinity

    public static func steps(_ wanted: Int, executorMode: Bool = false) -> Int {
        min(executorMode ? executorMostSteps : mostSteps, max(1, wanted))
    }
}
