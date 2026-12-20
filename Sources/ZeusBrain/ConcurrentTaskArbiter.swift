import Foundation

/// Coordinates up to 3 concurrent Zeus task lanes (OsmoDive parity).
/// Multiple tasks may think/plan in parallel while mouse/keyboard mutations are strictly
/// serialized — and requests targeting the same busy app wait their turn cleanly.
public actor ConcurrentTaskArbiter {
    public static let shared = ConcurrentTaskArbiter()

    public let maxConcurrentLanes: Int
    private var activeLanes: [String: String] = [:] // laneID -> normalized app key
    private var inputHeldByLane: String?
    private var inputWaiters: [CheckedContinuation<Void, Never>] = []
    private var appWaiters: [String: [(id: UUID, continuation: CheckedContinuation<Void, Error>)]] = [:]

    public init(maxConcurrentLanes: Int = 3) {
        self.maxConcurrentLanes = max(1, maxConcurrentLanes)
    }

    public var activeLaneCount: Int {
        activeLanes.count
    }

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
        let previousKey = activeLanes.updateValue(key, forKey: laneID)
        if let previousKey, previousKey != key {
            // The lane left its old app without releasing: that app is free now, and the lanes
            // parked on it would otherwise sleep until some unrelated lane released it.
            resumeAppWaiters(for: previousKey)
        }
    }

    /// Serializes physical mouse/keyboard actions across concurrent lanes.
    public func withInputLock<T: Sendable>(
        laneID: String,
        operation: @Sendable () async throws -> T
    ) async rethrows -> T {
        while inputHeldByLane != nil && inputHeldByLane != laneID {
            await withCheckedContinuation { continuation in
                inputWaiters.append(continuation)
            }
        }
        let previous = inputHeldByLane
        inputHeldByLane = laneID
        defer {
            inputHeldByLane = previous
            if inputHeldByLane == nil && !inputWaiters.isEmpty {
                let next = inputWaiters.removeFirst()
                next.resume()
            }
        }
        return try await operation()
    }

    public func releaseLane(id: String) {
        guard let appKey = activeLanes.removeValue(forKey: id) else { return }
        if inputHeldByLane == id {
            inputHeldByLane = nil
            if !inputWaiters.isEmpty {
                let next = inputWaiters.removeFirst()
                next.resume()
            }
        }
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
