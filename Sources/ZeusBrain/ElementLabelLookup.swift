import CoreGraphics
import ZeusCore

extension Array where Element == UIElementSummary {
    /// Label of the innermost element whose frame contains `point` (logical screen coordinates),
    /// or `nil` when the point is over no known element. Used to give `SafetyGate` a label for
    /// clicks that name a position instead of a control. The smallest frame wins because a
    /// button sits inside the rows, groups and text areas that also contain the point.
    func bestLabel(at point: CGPoint) -> String? {
        let x = Double(point.x)
        let y = Double(point.y)
        return self
            .filter { element in
                x >= element.frameX && x <= element.frameX + element.frameWidth
                    && y >= element.frameY && y <= element.frameY + element.frameHeight
            }
            .min { $0.frameWidth * $0.frameHeight < $1.frameWidth * $1.frameHeight }?
            .bestLabel
    }
}
