import CoreGraphics
import Foundation
import Testing
import os
import ZeusCore
import ZeusBrain
@testable import ZeusDesktop

private actor Stability26Driver: DesktopInputDriver {
    private(set) var operations: [String] = []
    var delay: Duration = .zero
    func move(to point: CGPoint) async throws { operations.append("move-start"); try await Task.sleep(for: delay); operations.append("move-end") }
    func click(at point: CGPoint, button: MouseButton, clicks: Int) async throws { operations.append("click") }
    func holdMouse(button: MouseButton) async throws {}
    func releaseMouse(button: MouseButton) async throws {}
    func releaseAllHeld() async {}
    func drag(from start: CGPoint, to end: CGPoint) async throws {}
    func drawPath(_ points: [CGPoint]) async throws {}
    func scroll(at point: CGPoint?, deltaX: Double, deltaY: Double) async throws {
        operations.append("started")
        do { try await Task.sleep(for: delay) }
        catch {
            operations.append("cancelled")
            throw error
        }
        operations.append("posted")
    }
    func typeText(_ text: String, submit: Bool) async throws { operations.append("type") }
    func hotkey(_ keys: [String]) async throws {}
    func openApp(_ name: String) async throws {}
    func openURL(_ urlString: String) async throws {}
    func spotlight(_ query: String) async throws {}
    func pasteText(_ text: String) async throws {}
    func setDelay(_ value: Duration) { delay = value }
}

@Suite("Desktop stability 26")
struct DesktopStability26Tests {
    @Test func pauseWaitsForInFlightInputToQuiesce() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        var config = ZeusConfig()
        config.interactionMode = .act
        config.reviewMode = .safe
        config.provider = .demo
        config.fastCommandRoutingEnabled = true
        config.selfLearningEnabled = false
        let input = Stability26Driver()
        await input.setDelay(.seconds(30))
        let session = AgentSession(goal: "scroll down", config: config, planner: DemoScriptedClient(),
                                   capturer: SyntheticScreenCapture(), inputDriver: input,
                                   auditLogger: AuditLogger(logURL: dir.appendingPathComponent("audit")),
                                   sessionsDirectory: dir, screenLockChecker: { false })
        let run = Task { await session.run(autoDenyConfirmations: true) }
        defer { run.cancel() }
        let deadline = ContinuousClock.now + .seconds(10)
        while await input.operations.isEmpty && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        await session.pause()
        #expect(await input.operations == ["started", "cancelled"])
        await session.emergencyStop()
        guard case .failure = await run.value else {
            Issue.record("Interrupted input reported success")
            return
        }
    }

    @Test("remote input transactions do not overlap")
    func remoteTransactionsSerialize() async {
        let input = Stability26Driver()
        await input.setDelay(.milliseconds(40))
        let remote = RemoteDesktopInputDriver(driver: input, contextProvider: { WindowContextSnapshot() }, actionLabelProvider: { _ in nil }, reviewMode: .never)
        async let first = remote.handle(RemoteInputEvent(kind: .move, x: 0.1, y: 0.1))
        async let second = remote.handle(RemoteInputEvent(kind: .move, x: 0.2, y: 0.2))
        _ = await (first, second)
        #expect(await input.operations == ["move-start", "move-end", "move-start", "move-end"])
    }

    @Test("remote dispatch rechecks changed secure-field context")
    func contextIsRecheckedBeforeDispatch() async {
        let input = Stability26Driver()
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let remote = RemoteDesktopInputDriver(
            driver: input,
            contextProvider: {
                calls.withLock { count in
                    count += 1
                    return count == 1 ? WindowContextSnapshot() : WindowContextSnapshot(focusedRole: "AXSecureTextField")
                }
            },
            actionLabelProvider: { _ in nil },
            reviewMode: .safe
        )
        #expect(await remote.handle(RemoteInputEvent(kind: .type, text: "secret")) == false)
        #expect(await input.operations.isEmpty)
    }

    @Test("remote safety uses the label at the final logical point")
    func finalPointLabelIsSafetyGated() async {
        let input = Stability26Driver()
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let remote = RemoteDesktopInputDriver(
            driver: input,
            actionLabelProvider: { _ in calls.withLock { count in count += 1; return count == 1 ? nil : "Delete All" } },
            reviewMode: .safe
        )
        #expect(await remote.handle(RemoteInputEvent(kind: .click, x: 0.5, y: 0.5)) == false)
        #expect(await input.operations.isEmpty)
    }

    @Test("AX role timeout fails closed as secure")
    func roleTimeoutFailsClosed() {
        #expect(AccessibilityInspector.secureAwareRole(role: "", subrole: "", readTimedOut: true) == "AXSecureTextField")
    }

    @Test("releaseAllHeld cancels typing before the next chunk")
    func emergencyReleaseStopsTyping() async {
        let releases = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
        let driverBox = OSAllocatedUnfairLock<CoreGraphicsInputDriver?>(initialState: nil)
        let posted = OSAllocatedUnfairLock(initialState: 0)
        let driver = CoreGraphicsInputDriver(
            screenLockChecker: { false },
            accessibilityTrustChecker: { true },
            eventPoster: { _ in
                let shouldRelease = posted.withLock { count in count += 1; return count == 2 }
                if shouldRelease, let driver = driverBox.withLock({ $0 }) {
                    releases.withLock { $0 = Task { await driver.releaseAllHeld() } }
                }
            }
        )
        driverBox.withLock { $0 = driver }
        let result = await Task { try await driver.typeText("abcd", submit: false) }.result
        await releases.withLock { $0 }?.value
        #expect(throws: CancellationError.self) { try result.get() }
        #expect(posted.withLock { $0 } == 2)
    }

    @Test("releaseAllHeld retries every independently failed button-up")
    func emergencyReleaseRetriesMultipleButtons() async {
        let types = OSAllocatedUnfairLock(initialState: [CGEventType]())
        let driver = CoreGraphicsInputDriver(
            screenLockChecker: { false },
            accessibilityTrustChecker: { true },
            eventPoster: { event in let type = event.type; types.withLock { $0.append(type) } }
        )
        driver.setFailedReleaseButtonsForTesting([.left, .right])
        await driver.releaseAllHeld()
        let posted = types.withLock { $0 }
        #expect(posted.contains(.leftMouseUp))
        #expect(posted.contains(.rightMouseUp))
        #expect(driver.failedReleaseButtonsForTesting.isEmpty)
    }

    @Test("releaseMouse preserves a failed release when its event source cannot be created")
    func releaseMousePreservesSourceFailure() async {
        let driver = CoreGraphicsInputDriver(
            screenLockChecker: { false }, accessibilityTrustChecker: { true },
            eventPoster: { _ in }, releaseSourceProvider: { nil }
        )
        driver.setHeldPointerButtonForTesting(.right)
        await #expect(throws: InputExecutionError.self) { try await driver.releaseMouse(button: .right) }
        #expect(driver.heldPointerButtonForTesting == nil)
        #expect(driver.failedReleaseButtonsForTesting == [.right])
    }

    @Test("releaseMouse preserves a failed release when button-up creation fails")
    func releaseMousePreservesUpFailure() async {
        let driver = CoreGraphicsInputDriver(
            screenLockChecker: { false }, accessibilityTrustChecker: { true },
            eventPoster: { _ in }, releaseSourceProvider: { CGEventSource(stateID: .hidSystemState) },
            releaseUpEventProvider: { _, _, _, _ in nil }
        )
        driver.setHeldPointerButtonForTesting(.left)
        await #expect(throws: InputExecutionError.self) { try await driver.releaseMouse(button: .left) }
        #expect(driver.heldPointerButtonForTesting == nil)
        #expect(driver.failedReleaseButtonsForTesting == [.left])
    }
}
