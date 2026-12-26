import Foundation
import ZeusDesktop

/// Calendar already shows a changed event in the month behind its box, but keeps the change only when the box closes.
enum CalendarEventCheck {
    static let bundleID = "com.apple.iCal"

    static let boxIsOpen = "Calendar has not saved the event yet: its box is still open. Do not press Escape, which throws the change away, "
        + "and Return does not save it. Click an empty part of the Calendar window outside the box, such as the empty space beside the month name. "
        + "Then look that the event is there, and call done."
}
