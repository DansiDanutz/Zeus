import Foundation

/// Coordinates up to 3 concurrent Zeus task lanes (OsmoDive parity).
/// Multiple tasks may think/plan in parallel while mouse/keyboard mutations are strictly
/// serialized — and requests targeting the same busy app wait their turn cleanly.
public actor ConcurrentTaskArbiter {
    public static let shared = ConcurrentTaskArbiter()

    public let maxConcurrentLanes: Int
    private var activeLanes: [String: String] = [:] // laneID -> normalized app key
    private var inputHeldByLane: String?
    private var inputWaiters: [(id: UUID, lane: String, continuation: CheckedContinuation<Void, Error>)] = []
    private var appWaiters: [String: [(id: UUID, continuation: CheckedContinuation<Void, Error>)]] = [:]

    public init(maxConcurrentLanes: Int = 3) {
        self.maxConcurrentLanes = max(1, maxConcurrentLanes)
    }

    public var activeLaneCount: Int {
        activeLanes.count
    }

    public func hasOtherActiveLanes(excluding laneID: String) -> Bool {
        activeLanes.keys.contains { $0 != laneID }
    }

    var inputWaiterCountForTesting: Int { inputWaiters.count }

    /// Number of lanes parked on `targetApp`. Tests use it to know a waiter is really waiting.
    func waiterCountForTesting(targetApp: String) -> Int {
        appWaiters[Self.normalizeApp(targetApp)]?.count ?? 0
    }

    /// Registers a new planning lane when capacity allows; returns `false` if all slots are busy.
    public func tryAcquireLane(id: String, targetApp: String = "") -> Bool {
        if activeLanes[id] != nil {
            return true
        }
        guard activeLanes.count < maxConcurrentLanes else {
            return false
        }
        activeLanes[id] = Self.normalizeApp(targetApp)
        return true
    }

    /// Waits until no other active lane owns `targetApp` before binding this lane to it.
    public func waitForAppAvailability(laneID: String, targetApp: String) async throws {
        try Task.checkCancellation()
        let key = Self.normalizeApp(targetApp)
        guard !key.isEmpty else { return }
        // Never hold one app while waiting for another. Keep the planning slot reserved.
        if let previous = activeLanes[laneID], previous != key, !previous.isEmpty {
            activeLanes[laneID] = ""
            resumeAppWaiters(for: previous)
        }
        while activeLanes.contains(where: { $0.key != laneID && $0.value == key }) {
            try Task.checkCancellation()
            let waiterID = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    appWaiters[key, default: []].append((id: waiterID, continuation: continuation))
                }
            } onCancel: {
                Task { await self.cancelAppWaiter(for: key, waiterID: waiterID) }
            }
        }
        try Task.checkCancellation()
        activeLanes[laneID] = key
    }

    /// Hand off ownership directly to the next waiter, even if the previous lane
    /// was removed while its driver was still unwinding.
    public func withInputLock<T: Sendable>(
        laneID: String,
        operation: @Sendable () async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        if inputHeldByLane != nil {
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    inputWaiters.append((id, laneID, continuation))
                }
            } onCancel: {
                Task { await self.cancelInputWaiter(id) }
            }
        } else {
            inputHeldByLane = laneID
        }
        defer {
            if inputWaiters.isEmpty {
                inputHeldByLane = nil
            } else {
                let next = inputWaiters.removeFirst()
                inputHeldByLane = next.lane
                next.continuation.resume()
            }
        }
        try Task.checkCancellation()
        return try await operation()
    }

    private func cancelInputWaiter(_ id: UUID) {
        guard let index = inputWaiters.firstIndex(where: { $0.id == id }) else { return }
        inputWaiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    public func releaseLane(id: String) {
        guard let appKey = activeLanes.removeValue(forKey: id) else { return }
        resumeAppWaiters(for: appKey)
    }

    private func cancelAppWaiter(for appKey: String, waiterID: UUID) {
        guard var waiters = appWaiters[appKey],
              let idx = waiters.firstIndex(where: { $0.id == waiterID }) else { return }
        let removed = waiters.remove(at: idx)
        if waiters.isEmpty {
            appWaiters.removeValue(forKey: appKey)
        } else {
            appWaiters[appKey] = waiters
        }
        removed.continuation.resume(throwing: CancellationError())
    }

    /// Wakes every lane parked on `appKey`; each re-checks ownership and parks again if needed.
    private func resumeAppWaiters(for appKey: String) {
        guard !appKey.isEmpty, let waiters = appWaiters.removeValue(forKey: appKey) else { return }
        for waiter in waiters {
            waiter.continuation.resume()
        }
    }

    private static func normalizeApp(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
