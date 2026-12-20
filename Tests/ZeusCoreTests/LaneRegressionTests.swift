import Foundation
import Testing
import os
@testable import ZeusBrain

struct LaneRegressionTests {
    // Match the existing arbiter tests' allowance for a loaded CI runner.
    private func waitUntil(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while !(await condition()) {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func switchingAppsDoesNotCreateACycle() async throws {
        let arbiter = ConcurrentTaskArbiter()
        for (lane, app) in [("A", "Safari"), ("B", "Notes")] {
            #expect(await arbiter.tryAcquireLane(id: lane, targetApp: app))
        }
        let first = Task { try await arbiter.waitForAppAvailability(laneID: "A", targetApp: "Notes") }
        defer { first.cancel() }
        try await waitUntil { await arbiter.waiterCountForTesting(targetApp: "Notes") == 1 }
        let second = Task { try await arbiter.waitForAppAvailability(laneID: "B", targetApp: "Safari") }
        defer { second.cancel() }
        try await waitUntil { await arbiter.waiterCountForTesting(targetApp: "Notes") == 0 }
        try await first.value
        try await second.value
    }

    @Test func cancelledInputNeverRuns() async throws {
        let arbiter = ConcurrentTaskArbiter()
        let entered = OSAllocatedUnfairLock(initialState: false)
        let (ready, signal) = AsyncStream<Void>.makeStream()
        let (hold, release) = AsyncStream<Void>.makeStream()
        let owner = Task {
            try await arbiter.withInputLock(laneID: "A") {
                signal.finish()
                for await _ in hold {}
            }
        }
        for await _ in ready {}
        let queued = Task {
            try await arbiter.withInputLock(laneID: "B") {
                entered.withLock { $0 = true }
            }
        }
        defer { release.finish(); queued.cancel() }
        try await waitUntil { await arbiter.inputWaiterCountForTesting == 1 }
        queued.cancel()
        try await waitUntil { await arbiter.inputWaiterCountForTesting == 0 }
        release.finish()
        try await owner.value
        let result = await queued.result
        #expect(throws: CancellationError.self) { try result.get() }
        #expect(!entered.withLock { $0 })
    }
}
