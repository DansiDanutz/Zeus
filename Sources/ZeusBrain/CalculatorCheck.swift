import Foundation
import ZeusCore
import ZeusDesktop

/// Calculator is the one app where the right result is known before looking at the screen.
public enum CalculatorCheck {
    static let bundleID = "com.apple.calculator"

    /// "=" already calculates; Return after it repeats the last operation (37+65= Return shows 167).
    static func submits(_ text: String, submit: Bool, bundleID: String) -> Bool {
        submit && !(bundleID == Self.bundleID && text.trimmingCharacters(in: .whitespaces).hasSuffix("="))
    }

    /// Only the number being shown: history and other Calculator windows hold older results.
    public static func display(pid: Int32) -> [String] {
        AccessibilityInspector.staticTexts(pid: pid, underIdentifier: "StandardInputView")
    }

    /// False when Zeus typed a sum into Calculator and its result is not on screen, or cannot be told.
    static func resultIsShown(after action: DesktopAction?, context: WindowContextSnapshot, display: (Int32) -> [String]) -> Bool {
        guard context.frontmostBundleID == bundleID, case let .typeText(text, _) = action,
              text.contains(where: \.isNumber) else { return true }
        guard let expected = wholeResult(of: text) else { return false }
        return display(context.frontmostPID).last.flatMap(digits(of:)) == expected
    }

    /// The result as Calculator's digits, only for plain sums with a whole result.
    static func wholeResult(of text: String) -> String? {
        let sum = text.filter { !$0.isWhitespace && $0 != "=" }
        // NSExpression raises on input it cannot read: ASCII digits only, and no endless sums.
        guard sum.count <= 100, sum.wholeMatch(of: /[0-9]{1,9}(?:\.[0-9]{1,6})?(?:[+\-*\/][0-9]{1,9}(?:\.[0-9]{1,6})?)+/) != nil else { return nil }
        // Whole numbers would otherwise be divided as integers.
        let decimals = sum.replacing(/[0-9]+(?:\.[0-9]+)?/) { $0.output.contains(".") ? String($0.output) : "\($0.output).0" }
        guard let value = NSExpression(format: decimals).expressionValue(with: nil, context: nil) as? Double,
              value.isFinite, abs(value) < 1e15, value == value.rounded() else { return nil }
        return String(Int(value))
    }

    /// Without grouping marks and the invisible direction marks Calculator adds.
    private static func digits(of text: String) -> String? {
        let marks: Set<Character> = ["\u{200E}", "\u{200F}", "\u{202A}", "\u{202C}"]
        let visible = text.filter { !$0.isWhitespace && !marks.contains($0) }
            .replacing("−", with: "-")
        guard visible.wholeMatch(of: /-?[0-9]{1,3}(?:[.,'][0-9]{3})+|-?[0-9]+/) != nil else { return nil }
        return visible.filter { $0.isNumber || $0 == "-" }
    }
}
