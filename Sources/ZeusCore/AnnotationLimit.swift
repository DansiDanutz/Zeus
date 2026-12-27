import Foundation

public extension ScreenAnnotation {
    private static let maxDrawings = 12
    private static let maxNumbers = 48

    /// A bare number on a control, as "show numbers" draws them. All of them have to stay visible, as each can be chosen.
    var isControlNumber: Bool { style == .step && label.isEmpty }

    /// The oldest annotations that have to go, so that the screen stays readable.
    static func overflow(in annotations: [ScreenAnnotation]) -> Set<ScreenAnnotation.ID> {
        let numbers = annotations.filter(\.isControlNumber), drawings = annotations.filter { !$0.isControlNumber }
        return Set((numbers.dropLast(maxNumbers) + drawings.dropLast(maxDrawings)).map(\.id))
    }
}
