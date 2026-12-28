import Foundation
import ZeusCore

/// A long form is looked over once before it is saved or sent. Planners fill a field that nobody gave a value for,
/// or leave a list on its first choice, and after saving the page often no longer shows what it held.
enum FormCheck {
    /// A form with fewer fields is seen at a glance.
    private static let leastFields = 5
    private static let leastFilled = 3
    /// Each page of a long form once, but not without end.
    static let maxReviews = 4

    /// Enough fields that Return can do harm, also before much is filled in.
    static func isForm(_ fields: [String]) -> Bool { fields.count >= leastFields }

    static func applies(to fields: [String]) -> Bool {
        isForm(fields) && fields.count(where: { !$0.hasSuffix(": empty") && !$0.hasSuffix(": off") }) >= leastFilled
    }

    static func saves(_ label: String) -> Bool {
        OrderCheck.sends(label) || (label.count <= 60 && label.lowercased().contains(#/\b(?:save|apply|next|done)\b/#))
    }

    /// Return in a field, a date, on a box or on a closed list sends the whole form. In an open menu it chooses, and in a text area it starts a line.
    static func mayBeSent(by action: DesktopAction, focusedRole: String) -> Bool {
        switch action {
        case let .hotkey(keys): OrderCheck.isReturn(keys) && !["AXTextArea", "AXMenu", "AXMenuItem", "AXList", "AXButton", "AXLink"].contains(focusedRole)
        // Typing in a list chooses an entry, and Return takes it.
        case .typeText(_, submit: true): !["AXTextArea", "AXMenu", "AXMenuItem", "AXList", "AXPopUpButton", "AXComboBox"].contains(focusedRole)
        default: false
        }
    }

    /// A Return that was held back. The same one again in the same field is meant; one from the next field is not.
    struct HeldReturn: Equatable {
        let step: Int
        let field: String
        /// Nil for the key alone.
        let text: String?

        init(_ action: DesktopAction, in context: WindowContextSnapshot, step: Int) {
            self.step = step
            field = "\(context.frontmostPID)|\(context.windowNumber)|\(context.focusedRole)|\(context.focusedElementLabel)"
            text = if case let .typeText(text, _) = action { text } else { nil }
        }

        /// The text is already there after the first time, so then the key alone means the same.
        func isMeant(by next: HeldReturn) -> Bool {
            step == next.step - 1 && field == next.field && (next.text == nil || next.text == text)
        }
    }

    static func returnHint(action: String, fields: [String]) -> String {
        "Return can send the whole form, so Return was left out of (\(action)). The form now holds: \(fields.joined(separator: " · ")). "
            + "A list that shows its choice needs no Return. Fill in what is missing without Return; go on with a click or Tab, and send the form with its button at the end. "
            + "If Return is really what you want here, do it again."
    }

    /// The same page has the same names, whatever is filled in.
    static func names(of fields: [String]) -> [String] {
        fields.map { String($0.prefix { $0 != ":" }) }
    }

    static func review(fields: [String], button: String, request: String) -> String {
        "Not pressed yet. Look the form over first. It now holds: \(fields.joined(separator: " · ")). The person asked: \(request). "
            + "Every value has to come from the request or from what you read for it. Empty a field that neither gives a value for, unless the form requires it; "
            + "never make one up. A list or box that still shows its first choice was probably not set. Work out totals, dates and durations again. "
            + "Correct what differs, then press \(button). If all is right, press it now."
    }
}
