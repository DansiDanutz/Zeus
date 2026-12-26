import CoreGraphics
import Foundation
import ZeusCore

/// A mutating action that was actually dispatched, with the point it landed on.
struct ExecutedMutatingRecord: Sendable {
    let action: DesktopAction
    let resolvedPoint: CGPoint?
}

/// Counts consecutive steps that repeat a similar mutating action without changing the screen.
struct StuckLoopDetector: Sendable {
    static let recoveryThreshold = 2

    /// Last mutating action dispatched since the previous `observeStep`.
    private(set) var lastExecutedAction: ExecutedMutatingRecord?
    private(set) var baseline: ExecutedMutatingRecord?
    private(set) var consecutiveUnchangedCount = 0
    /// The last action of each of the latest steps, to notice the same one being done and taken back again.
    private var recent: [ExecutedMutatingRecord] = []

    /// The same click again and again while something else on the screen keeps moving, such as a spinner or a video.
    static let repeatedClickThreshold = 4
    private var repeated: (record: ExecutedMutatingRecord, count: Int)?
    private var lastContent: Int?

    private var repeatsClick: Bool { (repeated?.count ?? 0) >= Self.repeatedClickThreshold }
    var isStuck: Bool { consecutiveUnchangedCount >= Self.recoveryThreshold || undoneAction != nil || repeatsClick }
    /// How often the action was done without any effect.
    var repeatCount: Int { max(consecutiveUnchangedCount, repeatsClick ? repeated?.count ?? 0 : 0) }

    /// An action that was taken back twice, such as a click that opens a menu and Escape. The screen changes
    /// each time, so counting unchanged steps does not see it.
    private var undoneAction: DesktopAction? {
        guard recent.count == 4, Self.takesBack(recent[1].action), Self.takesBack(recent[3].action),
              !Self.takesBack(recent[0].action), Self.areSimilarMutatingActions(recent[0], recent[2]) else { return nil }
        return recent[2].action
    }

    private static func takesBack(_ action: DesktopAction) -> Bool {
        guard case let .hotkey(keys) = action else { return false }
        return [["esc"], ["escape"], ["cmd", "z"]].contains(keys.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
    }

    /// Planner hint describing the repeated action, or `nil` while the session is not stuck.
    var recoveryHint: String? {
        guard isStuck else { return nil }
        if let undoneAction { return PlannerPrompt.undoneLoopRecoveryHint(actionSummary: undoneAction.summary) }
        return PlannerPrompt.stuckLoopRecoveryHint(
            repeatedActionSummary: (repeatsClick ? repeated?.record : baseline)?.action.summary ?? "previous action",
            repeatCount: repeatCount
        )
    }

    mutating func recordExecuted(_ record: ExecutedMutatingRecord) {
        lastExecutedAction = record
    }

    /// Folds the outcome of the previous step into the loop state, consuming `lastExecutedAction`.
    /// `content` stands for the names and values of the controls, which a moving picture does not change.
    mutating func observeStep(frameChanged: Bool, hasPreviousFrame: Bool, content: Int = 0) {
        let executed = lastExecutedAction
        lastExecutedAction = nil
        noteRepeat(of: executed, madeProgress: lastContent.map { $0 != content } ?? false)
        lastContent = content
        if let executed { recent = (recent + [executed]).suffix(4) }

        if frameChanged {
            reset()
        } else if let executed {
            if let baseline, Self.areSimilarMutatingActions(executed, baseline) {
                consecutiveUnchangedCount += 1
            } else {
                baseline = executed
                consecutiveUnchangedCount = 1
            }
        } else if hasPreviousFrame {
            reset()
        }
    }

    /// Waiting between two clicks does not make them different ones.
    private mutating func noteRepeat(of executed: ExecutedMutatingRecord?, madeProgress: Bool) {
        if madeProgress { repeated = nil }
        guard let executed else { return }
        guard Self.isClick(executed.action), !madeProgress else { repeated = nil; return }
        if let repeated, Self.areSimilarMutatingActions(executed, repeated.record) {
            self.repeated = (repeated.record, repeated.count + 1)
        } else {
            repeated = (executed, 1)
        }
    }

    private static func isClick(_ action: DesktopAction) -> Bool {
        switch action {
        case .click, .doubleClick, .tripleClick, .rightClick: true
        default: false
        }
    }

    private mutating func reset() {
        baseline = nil
        consecutiveUnchangedCount = 0
    }

    static func areSimilarMutatingActions(
        _ lhs: ExecutedMutatingRecord,
        _ rhs: ExecutedMutatingRecord
    ) -> Bool {
        if lhs.action == rhs.action {
            return true
        }

        switch (lhs.action, rhs.action) {
        case (.click, .click), (.click, .doubleClick), (.doubleClick, .click),
             (.doubleClick, .doubleClick), (.tripleClick, .tripleClick),
             (.rightClick, .rightClick), (.move, .move):
            return targetsAreSimilar(lhs.action.primaryTarget, lhs.resolvedPoint, rhs.action.primaryTarget, rhs.resolvedPoint)

        case let (.drag(_, to1), .drag(_, to2)):
            return targetsAreSimilar(lhs.action.primaryTarget, lhs.resolvedPoint, rhs.action.primaryTarget, rhs.resolvedPoint) && to1 == to2

        case let (.drawPath(p1), .drawPath(p2)):
            return p1 == p2

        case let (.drawArc(c1, r1, s1, e1), .drawArc(c2, r2, s2, e2)):
            return c1 == c2 && r1 == r2 && s1 == s2 && e1 == e2

        case let (.typeText(t1, _), .typeText(t2, _)):
            return t1.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ==
                t2.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        case let (.hotkey(k1), .hotkey(k2)):
            let norm1 = k1.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            let norm2 = k2.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            return norm1 == norm2

        case let (.scroll(_, dx1, dy1), .scroll(_, dx2, dy2)):
            return (dx1 == 0 && dx2 == 0 || (dx1 * dx2 > 0)) &&
                (dy1 == 0 && dy2 == 0 || (dy1 * dy2 > 0))

        case let (.openApp(n1), .openApp(n2)):
            return n1.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ==
                n2.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        default:
            return false
        }
    }

    static func targetsAreSimilar(
        _ lhsTarget: ActionTarget?,
        _ lhsPoint: CGPoint?,
        _ rhsTarget: ActionTarget?,
        _ rhsPoint: CGPoint?
    ) -> Bool {
        if let lhsTarget, let rhsTarget {
            switch (lhsTarget, rhsTarget) {
            case let (.elementID(a), .elementID(b)):
                return a == b
            case let (.query(a), .query(b)):
                return a.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ==
                    b.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            default:
                break
            }
        }
        if let pt1 = lhsPoint, let pt2 = rhsPoint {
            return hypot(pt1.x - pt2.x, pt1.y - pt2.y) <= 24.0
        }
        return lhsTarget == rhsTarget
    }
}
