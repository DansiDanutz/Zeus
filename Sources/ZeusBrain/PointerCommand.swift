import Foundation
import ZeusCore

/// Commands for the place the pointer is at: "click here", "right click", "double click" and "label Budget".
enum PointerCommand: Equatable {
    case click, doubleClick, rightClick
    case label(String)

    init?(_ goal: String, interactionMode: InteractionMode) {
        let text = FastCommandRouter.singlePhrase(goal)
        switch text.lowercased() {
        case "click", "click here", "left click", "left click here": self = .click
        case "double click", "double click here", "double-click", "double-click here": self = .doubleClick
        case "right click", "right click here", "right-click", "right-click here": self = .rightClick
        default:
            // "label this chart" asks for work; only "label" with up to three words is the text itself.
            guard let match = text.wholeMatch(of: /label\s+(\S+(?:\s\S+){0,2})/.ignoresCase()),
                  !String(match.1).lowercased().contains(/^(?:the|this|that|these|those|each|every|all|my|it|them)\b/) else { return nil }
            self = .label(String(match.1).trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”")))
        }
        guard interactionMode == .act || !isClick else { return nil }
    }

    private var isClick: Bool {
        if case .label = self { false } else { true }
    }

    func action(at point: PointSpec) -> DesktopAction {
        switch self {
        case .click: .click(target: .point(point), button: .left, clicks: 1)
        case .doubleClick: .doubleClick(target: .point(point))
        case .rightClick: .rightClick(target: .point(point))
        case let .label(text): .annotate(target: .point(point), style: .label, label: text, durationSeconds: nil)
        }
    }

    /// Nil when the pointer is on another display than the one Zeus works on.
    static func place(of pointer: CGPoint, on geometry: DisplayGeometry) -> PointSpec? {
        let x = (pointer.x - geometry.logicalOriginX) / geometry.logicalWidth
        let y = (pointer.y - geometry.logicalOriginY) / geometry.logicalHeight
        guard (0..<1).contains(x), (0..<1).contains(y) else { return nil }
        return PointSpec(x: x * 1_000, y: y * 1_000, unit: .grid1000)
    }
}
