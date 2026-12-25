import Foundation
import Synchronization
import ZeusCore
import ZeusDesktop

/// Checks an action's effect without holding up the next step. The local vision model can take
/// seconds; its answer is used by whichever step comes after it arrives.
final class LateVerification: Sendable {
    /// Checks that need no model finish well within this.
    static let graceMs = 60
    static let pollMs = 2
    /// How long finishing a task waits for checks that could still contradict it. The local model only
    /// advises, so a task is not failed because the model is slow.
    static let closingMs = 3_000

    let step: Int
    private let before: AccessibilitySnapshot?
    private let result = Mutex<(isDone: Bool, verdict: ActionVerificationVerdict?)>((false, nil))
    private let work = Mutex<Task<Void, Never>?>(nil)

    init(step: Int, before: AccessibilitySnapshot? = nil, check: @escaping @Sendable () async -> ActionVerificationVerdict?) {
        self.step = step
        self.before = before
        let task = Task { [weak self] in
            let verdict = await check()
            self?.result.withLock { $0 = (true, verdict) }
        }
        work.withLock { $0 = task }
    }

    deinit { work.withLock { $0 }?.cancel() }

    /// Whether the next look at the app already shows that the action did something, so that the model need
    /// not be waited for: the text of its controls changed, such as Calculator now displaying the result.
    /// An unfinished check only; what a finished one says is always passed on.
    func isSettled(by after: AccessibilitySnapshot) -> Bool {
        guard let before,
              !before.windowContext.frontmostBundleID.isEmpty,
              before.windowContext.frontmostBundleID == after.windowContext.frontmostBundleID,
              before.windowContext.windowTitle == after.windowContext.windowTitle,
              !before.elements.isEmpty, !after.elements.isEmpty else { return false }
        let changed = Self.texts(before.elements) != Self.texts(after.elements)
        // Asked last, so an objection that arrives during the comparison is not dropped unread.
        return changed && !isDone
    }

    /// What the controls say, without where they are: a window that only moved shows no effect.
    private static func texts(_ elements: [UIElementSummary]) -> [[String]: Int] {
        Dictionary(elements.map { ([$0.role, $0.title, $0.label, $0.value], 1) }, uniquingKeysWith: +)
    }

    var isDone: Bool { result.withLock { $0.isDone } }

    /// What to tell the planner, once known and only when the action had no visible effect.
    var note: String? { finished?.note }

    /// Nil until the answer is in. Read once, so an answer arriving in between is never dropped unread.
    private var finished: (note: String?, Void)? {
        let (isDone, verdict) = result.withLock { $0 }
        guard isDone else { return nil }
        guard case let .contradicted(reason) = verdict else { return (nil, ()) }
        return ("Step \(step) [Verifier]: \(reason)", ())
    }

    /// Removes the checks that have finished and returns what they have to say.
    static func takeFinished(from pending: inout [(check: LateVerification, epoch: UInt64)]) -> [String] {
        let results = pending.map { (entry: $0, finished: $0.check.finished) }
        pending = results.filter { $0.finished == nil }.map(\.entry)
        return results.compactMap { $0.finished?.note }
    }

    static func waitForAll(_ pending: [LateVerification], atMostMs: Int = closingMs) async {
        let start = ContinuousClock.now
        for check in pending { await check.wait(atMostMs: atMostMs - Int(start.elapsedMilliseconds)) }
    }

    func waitBriefly() async { await wait(atMostMs: Self.graceMs) }

    private func wait(atMostMs limit: Int) async {
        let start = ContinuousClock.now
        while !isDone, start.elapsedMilliseconds < Double(limit) {
            do { try await Task.sleep(for: .milliseconds(Self.pollMs)) } catch { return }
        }
    }
}
