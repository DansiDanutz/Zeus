import Foundation

/// Calendar and Reminders already show a change on screen, but keep it only when the person leaves the entry.
enum UnsavedEditCheck {
    static let bundleIDs: Set<String> = ["com.apple.iCal", "com.apple.reminders"]

    static func message(bundleID: String) -> String {
        let (app, entry, place) = bundleID == "com.apple.iCal"
            ? ("Calendar", "event", "such as the empty space beside the month name")
            : ("Reminders", "reminder", "such as the empty space below the list")
        return "\(app) has not saved the \(entry) yet: it is still open for editing. Do not press Escape, which can throw the change away, "
            + "and do not count on Return. Click an empty part of the \(app) window away from the \(entry), \(place). "
            + "Then look that the \(entry) is there and right, and call done."
    }

    static func left(bundleID: String) -> String {
        let (app, entry) = bundleID == "com.apple.iCal" ? ("Calendar", "event") : ("Reminders", "reminder")
        return "You left \(app) while the \(entry) is still open for editing, so it is not saved. Go back to \(app) before you do anything else, "
            + "check the \(entry), and click an empty part of the \(app) window away from it."
    }
}
