import Foundation
import RegexBuilder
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
        guard let line = display.last, var shown = shownNumber(in: line), var claimed = claimedResults(in: answer) else { return nil }
        // "The loss is 5" is right for -5.
        let namesTheSign = /\b(?:minus|negative|loss|lost|owed?|debt|deficit|short|less(?!\s+than)|(?:below|under)\s+zero|down|overdrawn)\b/.ignoresCase()
        if answer.firstMatch(of: namesTheSign) != nil {
            shown = Set(shown.map(abs))
            claimed = Set(claimed.map(abs))
        }
        if claimed.isEmpty {
            guard let asked = askedResult(in: goal), !shown.contains(asked) else { return nil }
        } else if !claimed.isDisjoint(with: shown) {
            return nil
        }
        let sum = display.count > 1 ? "\(display[display.count - 2]) = " : ""
        return "Calculator shows \(sum)\(line), which is not the answer given. Compare the sum it shows with the task: "
            + "if a key was missed, clear it and enter the sum again, then answer with the number Calculator shows."
    }

    /// What the first number on the display can mean. Results such as 1.2e15 are rounded and cannot be compared.
    private static func shownNumber(in line: String) -> Set<Double>? {
        let visible = plain(line).filter { !$0.isWhitespace && !groupingMarks.contains($0) }
        guard visible.firstMatch(of: scientific) == nil else { return nil }
        return visible.firstMatch(of: /-?[.,]?[0-9]+(?:[.,][0-9]+)*/).map { readings(of: String($0.output)) }
    }

    /// The numbers an answer gives as results, not the sum itself or counts such as "2 calculations done".
    /// Empty when no number is clearly given as a result, nil when it is written in a way that cannot be compared.
    private static func claimedResults(in answer: String) -> Set<Double>? {
        let text = plain(answer)
        let withoutSums = strippingSums(from: text)
        if withoutSums.wholeMatch(of: /[^\w.,]*[.,]?[0-9][0-9.,'’\s]*[^\w]*/) != nil {
            return withoutSums.firstMatch(of: scientific) == nil ? numbers(in: withoutSums) : nil
        }
        let claim = /(?:=|\b(?:is|was|equals|shows|displays|gives|reads)\b|\b(?:result|answer|total|sum|done):)[^\w.,\-]*(?=-?[.,]?[0-9])/.ignoresCase()
        guard let start = text.firstMatch(of: claim)?.range.upperBound else { return [] }
        // Everything from the first result on, because "It is 102 and 91" gives two; but not the 68 in "102, not 68".
        let rest = text[start...]
        let end = rest.firstMatch(of: /\b(?:not|instead|rather)\b/.ignoresCase())?.range.lowerBound ?? rest.endIndex
        let results = String(rest[..<end]).replacing(/\b(?:after|within|in)\s+[0-9]+\s+[a-z]+/.ignoresCase(), with: " ") // "after 3 steps"
        return results.firstMatch(of: scientific) == nil ? numbers(in: strippingSums(from: results)) : nil
    }

    private static var scientific: Regex<Substring> { /[0-9]\s*(?:e[+\-]?[0-9]|[×x*]\s*10\s*[\^⁰¹²³⁴-⁹⁻])/.ignoresCase() }

    private static func strippingSums(from text: String) -> String {
        let number = /[.,]?[0-9]+(?:[.,'’][0-9]+)*(?:e[+\-]?[0-9]+|\^[0-9]+|[⁰¹²³⁴-⁹]+)?/.ignoresCase()
        return text.replacing(Regex { number; OneOrMore { /\s*[+\-×x*÷\/]\s*/; number } }, with: " ")
    }

    /// With one kind of minus and without the invisible direction marks Calculator adds.
    private static func plain(_ text: String) -> String {
        let marks: Set<Character> = ["\u{200E}", "\u{200F}", "\u{202A}", "\u{202C}"]
        return text.filter { !marks.contains($0) }.replacing("−", with: "-")
    }

    /// What the numbers in a text can mean. Spaces may group digits or separate two numbers, so both count.
    private static func numbers(in text: String) -> Set<Double> {
        Set(text.matches(of: /-?[.,]?[0-9]+(?:[.,'’\s][0-9]+)*/).flatMap { match in
            let parts = match.output.split(whereSeparator: \.isWhitespace).map(String.init)
            return (parts + [parts.joined()]).flatMap { readings(of: $0.filter { !groupingMarks.contains($0) }) }
        })
    }

    private static let groupingMarks: Set<Character> = ["'", "’"]

    /// "1.234" is 1234 in some regions and 1.234 in others; both count, so that a right answer is never rejected.
    private static func readings(of number: String) -> Set<Double> {
        if number.first == "-" { return Set(readings(of: String(number.dropFirst())).map { -$0 }) }
        if let first = number.first, ".,".contains(first) { return readings(of: "0" + number) }
        let parts = number.split(whereSeparator: { ".,".contains($0) }).map(String.init)
        guard parts.count > 1, let last = parts.last else { return Set([Double(number)].compactMap(\.self)) }
        let decimal = Double(parts.dropLast().joined() + "." + last)
        let grouped = parts.dropFirst().allSatisfy { $0.count == 3 } ? Double(parts.joined()) : nil
        return Set([decimal, grouped].compactMap(\.self))
    }

    /// The result of the only sum in the goal, unless more is to be done with it.
    /// "-" and "/" also occur in dates and paths, so they need spaces.
    private static func askedResult(in goal: String) -> Double? {
        let text = goal.replacing("×", with: "*").replacing("÷", with: " / ").replacing("−", with: "-")
        let sums = text.matches(of: /(?:^|\s)([0-9]+(?:\.[0-9]+)?(?:(?:\s*[+*]\s*|\s+[\-\/]\s+)[0-9]+(?:\.[0-9]+)?)+)(?=$|\s|[?!;]|[.,](?:\s|$))/)
        guard sums.count == 1, let sum = sums.first else { return nil }
        let before = text[..<sum.range.lowerBound], after = text[sum.range.upperBound...]
        let more = /[+*()^%]|\s[\-\/]\s|\b(?:plus|minus|times|divide|multipl|doubl|tripl|hal[fv]|squar|percent|add|subtract)/.ignoresCase()
        guard before.firstMatch(of: more) == nil, after.firstMatch(of: more) == nil else { return nil }
        return wholeResult(of: String(sum.output.1)).flatMap(Double.init)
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
        let visible = plain(text).filter { !$0.isWhitespace }
        guard visible.wholeMatch(of: /-?[0-9]{1,3}(?:[.,'][0-9]{3})+|-?[0-9]+/) != nil else { return nil }
        return visible.filter { $0.isNumber || $0 == "-" }
    }
}
