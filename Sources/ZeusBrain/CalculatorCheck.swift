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

    /// Why an answer cannot be what Calculator worked out, or nil when it can be or cannot be told.
    /// An answer worked out in the head is not proof that the right keys were pressed.
    static func contradiction(of answer: String, goal: String, display: [String]) -> String? {
        guard let line = display.last, let shown = numbers(in: line).first, line.contains(where: \.isNumber) else { return nil }
        let claimed = numbers(in: answer)
        if claimed.isEmpty {
            guard let asked = askedResult(in: goal), asked != shown else { return nil }
        } else if claimed.contains(shown) {
            return nil
        }
        let sum = display.count > 1 ? "\(display[display.count - 2]) = " : ""
        return "Calculator shows \(sum)\(line), which is not the answer given. Compare the sum it shows with the task: "
            + "if a key was missed, clear it and enter the sum again, then answer with the number Calculator shows."
    }

    /// Sizes only, so that the different minus signs do not matter: "−1,102.50" is 1102.5.
    private static func numbers(in text: String) -> [Double] {
        text.matches(of: /[0-9]{1,3}(?:,[0-9]{3})+(?:\.[0-9]+)?|[0-9]+(?:\.[0-9]+)?/)
            .compactMap { Double($0.output.filter { $0 != "," }) }
    }

    /// The result of the only sum in the goal. "-" and "/" also occur in dates and paths, so they need spaces.
    private static func askedResult(in goal: String) -> Double? {
        let sums = goal.replacing("×", with: "*").replacing("÷", with: " / ").replacing("−", with: "-")
            .matches(of: /(?:^|\s)([0-9]+(?:\.[0-9]+)?(?:(?:\s*[+*]\s*|\s+[\-\/]\s+)[0-9]+(?:\.[0-9]+)?)+)(?=$|\s|[?!;]|[.,](?:\s|$))/)
        guard sums.count == 1, let sum = sums.first else { return nil }
        return wholeResult(of: String(sum.output.1)).flatMap(Double.init).map(abs)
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
