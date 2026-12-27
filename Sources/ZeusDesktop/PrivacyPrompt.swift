import CoreGraphics
import Foundation

/// The windows in which macOS itself asks the person something, such as "Allow Calendar to use your location?".
/// Only the person answers those.
public enum PrivacyPrompt {
    private static let bundleIDs: Set = [
        "com.apple.corelocationagent", "com.apple.usernotificationcenter", "com.apple.accessibility.universalaccessauthwarn",
        "com.apple.securityagent", "com.apple.localauthentication.uiagent",
    ]
    private static let processes: Set = ["corelocationagent", "usernotificationcenter", "universalaccessauthwarn", "securityagent", "coreauthui"]

    public static func isAsking(bundleID: String) -> Bool { bundleIDs.contains(bundleID.lowercased()) }

    /// Such a window floats above the app in front, so a click meant for that app can land in it.
    public static func isAsking(at point: CGPoint) -> Bool {
        isAsking(at: point, rows: CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [])
    }

    static func isAsking(at point: CGPoint, rows: [[String: Any]]) -> Bool {
        rows.contains { row in
            guard let owner = row[kCGWindowOwnerName as String] as? String, processes.contains(owner.lowercased()),
                  (row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue != 0,
                  let bounds = row[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds) else { return false }
            return frame.contains(point)
        }
    }
}
