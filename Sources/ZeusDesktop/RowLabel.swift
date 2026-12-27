import CoreGraphics
import Foundation

/// Many panels show "Time" as a separate text beside a switch that has no name of its own. This finds the name.
enum RowLabel {
    struct Text: Equatable {
        let value: String
        let frame: CGRect
    }

    /// Roles that mean nothing to a reader without a name.
    static let roles: Set<String> = ["AXCheckBox", "AXSwitch", "AXPopUpButton", "AXSlider", dateRole]
    static let dateRole = "AXDateTimeArea"
    private static let rowTolerance: CGFloat = 14
    private static let maxLength = 40

    /// The text on the same row, to the left of the control. Of two lines the one closer to its middle counts.
    static func name(for control: CGRect, among texts: [Text]) -> String {
        let sameRow = texts.filter { $0.frame.minX < control.minX && abs($0.frame.midY - control.midY) <= rowTolerance }
        let nearest = sameRow.min { abs($0.frame.midY - control.midY) < abs($1.frame.midY - control.midY) }
        return String((nearest?.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxLength))
    }

    /// A date or time field stands below the switch that shows it.
    static func dateFieldName(for field: CGRect, among texts: [Text], switches: [CGRect]) -> String {
        let own = name(for: field, among: texts)
        guard own.isEmpty, let above = switches.filter({ $0.midY < field.midY }).max(by: { $0.midY < $1.midY }) else { return own }
        return name(for: above, among: texts)
    }

    /// The value of a field in a form. A field for a day alone holds midnight, which nobody chose.
    static func fieldValue(_ value: Any?, role: String, timeZone: TimeZone = .current) -> String {
        if let date = value as? Date {
            let text = shown(date, timeZone: timeZone)
            return text.hasSuffix(" 00:00:00") ? String(text.dropLast(9)) : text
        }
        let text = value.map { "\($0)" } ?? ""
        return ["AXCheckBox", "AXRadioButton"].contains(role) ? (text == "1" ? "on" : "off") : text
    }

    static func shown(_ date: Date, timeZone: TimeZone = .current) -> String {
        date.formatted(Date.ISO8601FormatStyle(dateSeparator: .dash, dateTimeSeparator: .space, timeZone: timeZone)
            .year().month().day().time(includingFractionalSeconds: false))
    }
}
