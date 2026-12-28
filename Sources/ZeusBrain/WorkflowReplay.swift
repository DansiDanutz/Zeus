import Foundation
import ZeusCore

/// Does the steps of a proven workflow again, one per look at the screen. It gives up as soon as the screen
/// is not as it was, and the AI goes on from there.
struct WorkflowReplay {
    enum Next: Equatable {
        case act(DesktopAction)
        /// The window or control is not there yet.
        case wait
        case finished
        case giveUp(String)
    }

    static let maxWaits = 2
    static let waitSeconds = 0.6
    /// Controls whose name says what they do. A row or a text shows content, which is another one next time.
    static let lastingRoles: Set<String> = [
        "AXButton", "AXMenuButton", "AXPopUpButton", "AXMenuItem", "AXMenuBarItem", "AXRadioButton", "AXCheckBox", "AXTabButton",
        "AXDisclosureTriangle", "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXSwitch",
    ]
    static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"]

    let workflow: LearnedWorkflow
    let goal: String
    private(set) var index = 0
    private var waits = 0

    init(workflow: LearnedWorkflow, goal: String) {
        self.workflow = workflow
        self.goal = goal
    }

    mutating func next(elements: [UIElementSummary], context: WindowContextSnapshot, isInFront: (String) -> Bool) -> Next {
        while index < workflow.steps.count, case let .open(name) = workflow.steps[index], isInFront(name) { index += 1 }
        guard index < workflow.steps.count else { return .finished }
        let step = workflow.steps[index]
        if case let .open(name) = step { return send(.openApp(name: name)) }
        guard workflow.places.indices.contains(index) else { return .giveUp("the steps are incomplete") }
        let place = workflow.places[index], now = LearnedWorkflow.Place(context)
        guard place.app == now.app else {
            return index == 0 ? .giveUp("another app is in front") : waitOr("another app is in front")
        }
        if let naming = place.naming, !now.isNamed(at: naming, in: goal, typing: workflow.typedTexts(for: goal)) { return waitOr("another document is in front") }
        let isExact = place.isSettled != false || !Self.worksAnywhereInApp(step)
        guard !isExact || place.hasTitle == now.hasTitle else { return waitOr("another window is in front") }
        if case .click = step {} else if isExact, place.focusedRole != now.focusedRole { return waitOr("the keyboard is somewhere else") }
        switch step {
        case .open: return .finished
        case let .keys(keys): return send(.hotkey(keys: keys))
        case let .menu(path): return send(.menu(path: path))
        case let .click(role, name):
            guard let element = Self.only(role: role, name: name, in: elements) else { return waitOr("\"\(name)\" is not there") }
            return send(.click(target: .elementID(element.elementID), button: .left, clicks: 1))
        case let .type(slot, submit):
            guard let text = workflow.text(for: slot, goal: goal) else { return .giveUp("the text is not in the request") }
            guard Self.textRoles.contains(context.focusedRole), !context.isSecureTextFieldFocused else { return waitOr("no field has the keyboard") }
            return send(.typeText(text: text, submit: submit))
        }
    }

    /// A shortcut, a menu command, or text, which has its own check for a field. A bare key such as Return
    /// does something else in each window.
    private static func worksAnywhereInApp(_ step: LearnedWorkflow.Step) -> Bool {
        switch step {
        case let .keys(keys):
            keys.map(ShortcutNormalizer.normalizeKeyName).contains("cmd") && Set(keys.map(ShortcutNormalizer.normalizeKeyName)).isDisjoint(with: dependsOnWindow)
        case .menu, .type(_, submit: false): true
        case .open, .click, .type: false
        }
    }

    /// With Command, these close, delete, send or dismiss what is in front.
    private static let dependsOnWindow: Set<String> = ["w", "q", "d", "backspace", "delete", "return", "enter"]

    private mutating func send(_ action: DesktopAction) -> Next {
        index += 1
        waits = 0
        return .act(action)
    }

    private mutating func waitOr(_ reason: String) -> Next {
        guard waits < Self.maxWaits else { return .giveUp(reason) }
        waits += 1
        return .wait
    }

    private static func name(of element: UIElementSummary) -> String {
        (element.title.isEmpty ? element.label : element.title).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func only(role: String, name: String, in elements: [UIElementSummary]) -> UIElementSummary? {
        let fitting = elements.filter { $0.role == role && Self.name(of: $0) == name && $0.isOutOfView != true }
        return fitting.count == 1 ? fitting[0] : nil
    }

    /// How an action that was carried out can be done again; nil for one that only looked, waited or spoke.
    static func done(_ action: DesktopAction, risk: RiskLevel, at point: CGPoint?, elements: [UIElementSummary]) -> LearnedWorkflow.Done? {
        switch action {
        case .wait, .inspect, .zoomInspect, .say, .annotate, .eraseAnnotation, .clearAnnotations, .done, .move: return nil
        default: break
        }
        // Sending, deleting and paying are decided anew each time.
        guard risk != .destructive else { return .onlyByPlanning }
        switch action {
        case let .openApp(name): return .open(name)
        case let .hotkey(keys): return .keys(keys)
        case let .menu(path): return .menu(path)
        case let .typeText(text, submit): return .type(text, submit: submit)
        case let .paste(text): return .type(text, submit: false)
        case let .click(target, .left, 1):
            let element: UIElementSummary? = if case let .elementID(id) = target {
                elements.first { $0.elementID == id }
            } else if let point {
                elements.filter { $0.isOutOfView != true && CGRect(x: $0.frameX, y: $0.frameY, width: $0.frameWidth, height: $0.frameHeight).contains(point) }
                    .min { $0.frameWidth * $0.frameHeight < $1.frameWidth * $1.frameHeight }
            } else { nil }
            guard let element, lastingRoles.contains(element.role), only(role: element.role, name: name(of: element), in: elements) == element else { return .onlyByPlanning }
            return .click(role: element.role, name: name(of: element))
        default: return .onlyByPlanning
        }
    }
}
