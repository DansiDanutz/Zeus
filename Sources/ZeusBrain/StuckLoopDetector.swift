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
    private var recent: [(record: ExecutedMutatingRecord, content: Int?)] = []

    /// The same click again and again while something else on the screen keeps moving, such as a spinner or a video.
    static let repeatedClickThreshold = 4
    /// Without readable controls it is only known that nothing changed around the click, which is also so for a
    /// "next page" button. So it takes longer, and the hint leaves it open.
    static let blindClickThreshold = 6
    private var repeated: (record: ExecutedMutatingRecord, count: Int, isBlind: Bool)?
    private var lastContent: Int?
    private var lastSteadyContent: Int?

    private var repeatsClick: Bool { repeated.map { $0.count >= ($0.isBlind ? Self.blindClickThreshold : Self.repeatedClickThreshold) } ?? false }
    /// After so many times the same click is not sent any more, unless something changed in between.
    static let deadClickThreshold = 6
    /// Only when the controls say the same and the picture is the same: a "next" button may change what only a picture
    /// shows, and beside a film nobody can tell.
    var deadClick: ExecutedMutatingRecord? {
        guard let repeated, !repeated.isBlind, lastContent != nil, samePictures >= Self.deadClickThreshold else { return nil }
        return repeated.record
    }
    /// How often in a row the same click left the picture as it was.
    private var samePictures = 0
    /// Whether the last step did the same click as the one before, so that the pictures are worth comparing.
    var repeatsSameClick: Bool { lastExecutedAction.map { Self.isClick($0.action) } ?? (repeated != nil) }
    /// Where a repeated click would show an effect.
    var watchedPoint: CGPoint? { lastExecutedAction?.resolvedPoint ?? repeated?.record.resolvedPoint }
    var isStuck: Bool { consecutiveUnchangedCount >= Self.recoveryThreshold || undoneAction != nil || repeatedPair != nil || repeatsClick }
    /// How often the action was done without any effect.
    var repeatCount: Int { max(consecutiveUnchangedCount, repeatsClick ? repeated?.count ?? 0 : 0) }

    /// An action that was taken back twice, such as a click that opens a menu and Escape. The screen changes
    /// each time, so counting unchanged steps does not see it.
    private var undoneAction: DesktopAction? {
        let recent = recent.suffix(4).map(\.record)
        guard recent.count == 4, Self.takesBack(recent[1].action), Self.takesBack(recent[3].action),
              !Self.takesBack(recent[0].action), Self.areSimilarMutatingActions(recent[0], recent[2]) else { return nil }
        return recent[2].action
    }

    /// Two steps done in turn three times, such as opening an app and clicking beside it, while the screen looks the same
    /// after one of them each time.
    private var repeatedPair: (first: DesktopAction, second: DesktopAction)? {
        guard recent.count == 6, Self.isClick(recent[4].record.action) || Self.isClick(recent[5].record.action),
              !Self.areSimilarMutatingActions(recent[4].record, recent[5].record),
              (2..<6).allSatisfy({ Self.areSimilarMutatingActions(recent[$0].record, recent[$0 - 2].record) }),
              [0, 1].contains(where: { recent[$0].content != nil && recent[$0].content == recent[$0 + 2].content && recent[$0].content == recent[$0 + 4].content })
        else { return nil }
        return (recent[4].record.action, recent[5].record.action)
    }

    private static func takesBack(_ action: DesktopAction) -> Bool {
        guard case let .hotkey(keys) = action else { return false }
        return [["esc"], ["escape"], ["cmd", "z"]].contains(keys.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
    }

    /// Planner hint describing the repeated action, or `nil` while the session is not stuck.
    var recoveryHint: String? {
        guard isStuck else { return nil }
        if let undoneAction { return PlannerPrompt.undoneLoopRecoveryHint(actionSummary: undoneAction.summary) }
        if let repeatedPair { return PlannerPrompt.repeatedPairRecoveryHint(first: repeatedPair.first.summary, second: repeatedPair.second.summary) }
        if repeatsClick, let repeated, repeated.isBlind {
            return PlannerPrompt.blindRepeatRecoveryHint(actionSummary: repeated.record.action.summary, repeatCount: repeated.count)
        }
        return PlannerPrompt.stuckLoopRecoveryHint(
            repeatedActionSummary: (repeatsClick ? repeated?.record : baseline)?.action.summary ?? "previous action",
            repeatCount: repeatCount
        )
    }

    mutating func recordExecuted(_ record: ExecutedMutatingRecord) {
        lastExecutedAction = record
    }

    /// Whether only the picture around the click can tell if it did anything: the controls cannot be read, or nothing
    /// changed but the window title or a clock.
    func needsPicture(content: Int?, steadyContent: Int?) -> Bool {
        guard let content else { return true }
        return lastContent.map { $0 != content } == true && steadyContent != nil && steadyContent == lastSteadyContent
    }

    /// Folds the outcome of the previous step into the loop state, consuming `lastExecutedAction`.
    /// `content` stands for the names and values of the controls, which a moving picture does not change. Nil when they
    /// cannot be read: then a changed picture may as well be the next page, unless nothing changed around the click.
    mutating func observeStep(frameChanged: Bool, hasPreviousFrame: Bool, content: Int? = nil, steadyContent: Int? = nil, targetChanged: Bool? = nil, isSamePicture: Bool = false) {
        let executed = lastExecutedAction
        lastExecutedAction = nil
        let madeProgress = content == nil ? frameChanged : lastContent.map { $0 != content } ?? false
        let isBlind = frameChanged && targetChanged == false && needsPicture(content: content, steadyContent: steadyContent)
        noteRepeat(of: executed, madeProgress: madeProgress && !isBlind, isBlind: isBlind)
        samePictures = repeated == nil || !isSamePicture ? 0 : repeated?.count == 1 ? 1 : samePictures + (executed == nil ? 0 : 1)
        lastContent = content
        lastSteadyContent = steadyContent
        if let executed {
            recent = (recent + [(executed, steadyContent ?? content)]).suffix(6)
        } else if madeProgress {
            // Waiting was what helped.
            recent = []
        }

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
    private mutating func noteRepeat(of executed: ExecutedMutatingRecord?, madeProgress: Bool, isBlind: Bool) {
        if madeProgress { repeated = nil }
        guard let executed else { return }
        guard Self.isClick(executed.action), !madeProgress else { repeated = nil; return }
        if let repeated, Self.areSimilarMutatingActions(executed, repeated.record) {
            self.repeated = (repeated.record, repeated.count + 1, repeated.isBlind || isBlind)
        } else {
            repeated = (executed, 1, isBlind)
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
