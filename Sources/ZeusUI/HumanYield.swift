import AppKit
import CoreGraphics
import ZeusBrain
import ZeusDesktop

/// Lets a person and Zeus share one mouse and keyboard: sessions that stepped aside for the person
/// continue by themselves once the person has stopped using the computer for a moment.
@MainActor
final class HumanYield {
    /// Long enough to read or think between two inputs, short enough to use real gaps in the work.
    static let quietSeconds: Double = 5
    static let pollSeconds: Double = 0.25

    struct Environment {
        /// Seconds since the last mouse or keyboard input.
        var idleSeconds: @MainActor () -> Double
        /// True while continuing would be wrong however long it has been quiet.
        var isUnavailable: @MainActor () -> Bool
        var sleep: @MainActor (Double) async throws -> Void

        static let live = Environment(
            idleSeconds: {
                guard let anyInput = CGEventType(rawValue: ~0) else { return 0 }
                return CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyInput)
            },
            isUnavailable: { ScreenLockInspector.isScreenLocked() || NSEvent.pressedMouseButtons != 0 },
            sleep: { try await Task.sleep(for: .seconds($0)) }
        )
    }

    var environment = Environment.live
    private var sessions: [AgentSession] = []
    /// Paused by the person on purpose. A late safety pause of one of these must not continue it.
    private var held: [AgentSession] = []
    private var waiting: Task<Void, Never>?

    var isWaiting: Bool { waiting != nil }

    deinit { waiting?.cancel() }

    /// Calls `onQuiet` once with every waiting session. Adding sessions restarts the quiet period.
    func wait(
        for added: [AgentSession],
        holdWhile isHeld: @escaping @MainActor () async -> Bool,
        onQuiet: @escaping @MainActor ([AgentSession]) -> Void
    ) {
        let added = added.filter { new in !held.contains { $0 === new } }
        guard !added.isEmpty else { return }
        sessions = sessions.filter { known in !added.contains { $0 === known } } + added
        waiting?.cancel()
        waiting = Task { [weak self, environment] in
            var waited = 0.0
            @MainActor func isInUse() -> Bool {
                waited < Self.quietSeconds || environment.idleSeconds() < Self.quietSeconds || environment.isUnavailable()
            }
            // Looking takes a moment, in which the person may have come back.
            while true {
                if !isInUse(), await !isHeld(), !isInUse() { break }
                do { try await environment.sleep(Self.pollSeconds) } catch { return }
                waited += Self.pollSeconds
            }
            guard !Task.isCancelled, let self else { return }
            let ready = self.sessions
            self.stopWaiting()
            onQuiet(ready)
        }
    }

    /// Nothing continues by itself for now. Sessions the person paused on purpose stay held.
    func stopWaiting() {
        waiting?.cancel()
        waiting = nil
        sessions = []
    }

    /// The person resumed or stopped everything, so earlier pauses no longer count either.
    func cancel() {
        stopWaiting()
        held = []
    }

    /// The person paused these sessions on purpose: they stay paused until `cancel()`.
    func hold(_ paused: [AgentSession]) {
        cancel()
        held = paused
    }
}
