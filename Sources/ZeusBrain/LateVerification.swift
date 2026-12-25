import Foundation
import Synchronization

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
    private let result = Mutex<(isDone: Bool, verdict: ActionVerificationVerdict?)>((false, nil))
    private let work = Mutex<Task<Void, Never>?>(nil)

    init(step: Int, check: @escaping @Sendable () async -> ActionVerificationVerdict?) {
        self.step = step
        let task = Task { [weak self] in
            let verdict = await check()
            self?.result.withLock { $0 = (true, verdict) }
        }
        work.withLock { $0 = task }
    }

    deinit { work.withLock { $0 }?.cancel() }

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
