import Foundation
import Testing
import os
@testable import ZeusBrain

struct LaneRegressionTests {
    @Test func switchingAppsDoesNotCreateACycle() async throws {
        let arbiter = ConcurrentTaskArbiter()
        for (lane, app) in [("A", "Safari"), ("B", "Notes")] {
            #expect(await arbiter.tryAcquireLane(id: lane, targetApp: app))
        }
        let first = Task { try await arbiter.waitForAppAvailability(laneID: "A", targetApp: "Notes") }
        let deadline = ContinuousClock.now + .seconds(2)
        while await arbiter.waiterCountForTesting(targetApp: "Notes") == 0, ContinuousClock.now < deadline {
            await Task.yield()
        }
        defer { first.cancel() }
        try #require(await arbiter.waiterCountForTesting(targetApp: "Notes") == 1)
        let second = Task { try await arbiter.waitForAppAvailability(laneID: "B", targetApp: "Safari") }
        defer { second.cancel() }
        while await arbiter.waiterCountForTesting(targetApp: "Notes") != 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(await arbiter.waiterCountForTesting(targetApp: "Notes") == 0)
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
        let deadline = ContinuousClock.now + .seconds(2)
        while await arbiter.inputWaiterCountForTesting == 0, ContinuousClock.now < deadline {
            await Task.yield()
        }
        try #require(await arbiter.inputWaiterCountForTesting == 1)
        queued.cancel()
        while await arbiter.inputWaiterCountForTesting != 0, ContinuousClock.now < deadline {
            await Task.yield()
        }
        #expect(await arbiter.inputWaiterCountForTesting == 0)
        release.finish()
        try await owner.value
        let result = await queued.result
        #expect(throws: CancellationError.self) { try result.get() }
        #expect(!entered.withLock { $0 })
    }
}
