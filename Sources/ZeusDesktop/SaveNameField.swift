import ApplicationServices
import Foundation

/// The "Save As" field of the standard Save window. macOS can put its own suggested name there while
/// Zeus is typing, so that part of the suggestion stays behind the name: "report.csvance".
enum SaveNameField {
    private static let identifier = "saveAsNameTextField"
    private static let readTimeout: Float = 0.25

    /// Whether something was left behind the complete name just typed. Text added to a name, such as ".csv", is not one.
    static func needsRetyping(typed: String, shown: String?) -> Bool {
        guard let shown, !typed.contains("/"), !typed.hasPrefix("."), !(typed as NSString).pathExtension.isEmpty else { return false }
        guard shown.hasPrefix(typed), let next = shown.dropFirst(typed.count).first else { return false }
        // "report.csvance" is what a suggestion leaves behind; "report.csv.bak" or "report.csv-old" is an edit.
        return (next.isLetter || next.isNumber || next == " ") && !shown.dropFirst(typed.count).contains(".")
    }

    /// Selects everything in the field when it holds something else than `typed`, so that typing again replaces it.
    static func selectWrongName(typed: String, pid: Int32?) -> Bool {
        guard let pid, let field = focusedField(pid: pid),
              needsRetyping(typed: typed, shown: string(field, kAXValueAttribute)), let shown = string(field, kAXValueAttribute) else { return false }
        var range = CFRange(location: 0, length: shown.utf16.count)
        guard let value = AXValueCreate(.cfRange, &range) else { return false }
        return AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, value) == .success
    }

    private static func focusedField(pid: Int32) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, readTimeout)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let field = unsafeDowncast(focused, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(field, readTimeout)
        return string(field, kAXIdentifierAttribute) == identifier ? field : nil
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }
}
