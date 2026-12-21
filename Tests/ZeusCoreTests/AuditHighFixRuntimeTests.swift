import AppKit
import CoreGraphics
import Foundation
import os
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop
@testable import ZeusUI
@testable import ZeusVoice

/// Regression tests for the high-severity findings of the 2026-12-20 audit that live in the
/// input, accessibility, remote-desktop, microphone and app-controller layers.
@Suite("Audit 2026-12-20 high-severity fixes (runtime)")
struct AuditHighFixRuntimeTests {
    // MARK: - H1: password fields are reported through the subrole

    @Test("A password field is recognised from its subrole, not only its role")
    func secureFieldIsRecognisedBySubrole() {
        #expect(AccessibilityInspector.secureAwareRole(role: "AXTextField", subrole: "AXSecureTextField") == "AXSecureTextField")
        #expect(AccessibilityInspector.secureAwareRole(role: "AXSecureTextField", subrole: "") == "AXSecureTextField")
        #expect(AccessibilityInspector.secureAwareRole(role: "AXTextField", subrole: "AXSearchField") == "AXTextField")
        #expect(AccessibilityInspector.secureAwareRole(role: "AXTextField", subrole: "") == "AXTextField")
        #expect(AccessibilityInspector.secureAwareRole(role: "AXButton", subrole: "AXCloseButton") == "AXButton")
    }

    @Test("The focused-field context of a password field is marked secure and carries no value")
    func passwordFieldContextIsSecure() {
        let context = AccessibilityInspector.windowContext(
            appName: "Safari", bundleID: "com.apple.Safari", windowTitle: "Sign in",
            focusedRole: "AXTextField", focusedSubrole: "AXSecureTextField", focusedValue: { "hunter2" }
        )
        #expect(context.isSecureTextFieldFocused)
        #expect(context.focusedRole == "AXSecureTextField")
        #expect(context.focusedValuePreview.isEmpty)
        for action in [DesktopAction.typeText(text: "hunter2", submit: false), .paste(text: "hunter2"), .hotkey(keys: ["cmd", "v"])] {
            #expect(SafetyGate.classifyRisk(action: action, context: context) == .destructive)
        }

        let plain = AccessibilityInspector.windowContext(
            appName: "Notes", bundleID: "com.apple.Notes", windowTitle: "List",
            focusedRole: "AXTextField", focusedSubrole: "", focusedValue: { "  milk\neggs " }
        )
        #expect(!plain.isSecureTextFieldFocused)
        #expect(plain.focusedRole == "AXTextField")
        #expect(plain.focusedValuePreview == "milk ↵ eggs")
    }

    @Test("The value of a password field is never read")
    func passwordFieldValueIsNeverRead() {
        let reads = OSAllocatedUnfairLock(initialState: 0)
        _ = AccessibilityInspector.windowContext(
            appName: "Safari", bundleID: "com.apple.Safari", windowTitle: "Sign in",
            focusedRole: "AXTextField", focusedSubrole: "AXSecureTextField",
            focusedValue: { reads.withLock { $0 += 1 }; return "hunter2" }
        )
        #expect(reads.withLock { $0 } == 0)
    }

    @MainActor
    @Test("AppKit reports a real password field as AXTextField with the secure subrole")
    func appKitPasswordFieldUsesSubrole() {
        // AppKit exposes a text field's accessibility through its cell.
        let secureCell = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 120, height: 22)).cell
        let role = secureCell?.accessibilityRole()?.rawValue ?? ""
        let subrole = secureCell?.accessibilitySubrole()?.rawValue ?? ""
        #expect(role == "AXTextField")
        #expect(subrole == "AXSecureTextField")
        #expect(AccessibilityInspector.secureAwareRole(role: role, subrole: subrole) == "AXSecureTextField")

        let plainCell = NSTextField(frame: NSRect(x: 0, y: 0, width: 120, height: 22)).cell
        let plainRole = plainCell?.accessibilityRole()?.rawValue ?? ""
        let plainSubrole = plainCell?.accessibilitySubrole()?.rawValue ?? ""
        #expect(AccessibilityInspector.secureAwareRole(role: plainRole, subrole: plainSubrole) == "AXTextField")
    }

    // MARK: - H6: a cancelled click or drag must still release the button

    private static func recordingDriver(
        cancelOn trigger: CGEventType,
        events: OSAllocatedUnfairLock<[CGEventType]>
    ) -> CoreGraphicsInputDriver {
        CoreGraphicsInputDriver(
            screenLockChecker: { false },
            accessibilityTrustChecker: { true },
            eventPoster: { event in
                let type = event.type
                events.withLock { $0.append(type) }
                // Cancel the calling task at the exact moment the trigger event is posted.
                if type == trigger { withUnsafeCurrentTask { $0?.cancel() } }
            }
        )
    }

    private static func balance(_ events: [CGEventType], down: CGEventType, up: CGEventType) -> Int {
        events.filter { $0 == down }.count - events.filter { $0 == up }.count
    }

    @Test("A click cancelled while the button is down still sends the button-up", arguments: [MouseButton.left, .right])
    func cancelledClickReleasesButton(_ button: MouseButton) async {
        let down: CGEventType = button == .right ? .rightMouseDown : .leftMouseDown
        let up: CGEventType = button == .right ? .rightMouseUp : .leftMouseUp
        let events = OSAllocatedUnfairLock(initialState: [CGEventType]())
        let driver = Self.recordingDriver(cancelOn: down, events: events)
        let result = await Task { try await driver.click(at: CGPoint(x: 40, y: 40), button: button, clicks: 2) }.result
        #expect(throws: CancellationError.self) { try result.get() }
        let seen = events.withLock { $0 }
        #expect(seen.contains(down))
        #expect(Self.balance(seen, down: down, up: up) == 0)
        #expect(seen.last == up)
        #expect(driver.heldPointerButtonForTesting == nil)
    }

    @Test("A drag cancelled after the button went down still sends the button-up")
    func cancelledDragReleasesButton() async {
        let events = OSAllocatedUnfairLock(initialState: [CGEventType]())
        let driver = Self.recordingDriver(cancelOn: .leftMouseDown, events: events)
        let result = await Task {
            try await driver.drag(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 200, y: 120))
        }.result
        #expect(throws: CancellationError.self) { try result.get() }
        let seen = events.withLock { $0 }
        #expect(Self.balance(seen, down: .leftMouseDown, up: .leftMouseUp) == 0)
        #expect(seen.last == .leftMouseUp)
        #expect(driver.heldPointerButtonForTesting == nil)
    }

    @Test("A drawn path cancelled mid-stroke still sends the button-up")
    func cancelledDrawPathReleasesButton() async {
        let events = OSAllocatedUnfairLock(initialState: [CGEventType]())
        let driver = Self.recordingDriver(cancelOn: .leftMouseDragged, events: events)
        let path = [CGPoint(x: 10, y: 10), CGPoint(x: 80, y: 40), CGPoint(x: 160, y: 90)]
        let result = await Task { try await driver.drawPath(path) }.result
        #expect(throws: CancellationError.self) { try result.get() }
        let seen = events.withLock { $0 }
        #expect(Self.balance(seen, down: .leftMouseDown, up: .leftMouseUp) == 0)
        #expect(seen.last == .leftMouseUp)
        #expect(driver.heldPointerButtonForTesting == nil)
    }

    @Test("A drawn path cut short is released at the last point it reached, not where the segment began")
    func cancelledDrawPathReleasesWhereItStopped() async {
        struct Posted { let type: CGEventType; let location: CGPoint }
        let posted = OSAllocatedUnfairLock(initialState: [Posted]())
        let driver = CoreGraphicsInputDriver(
            screenLockChecker: { false },
            accessibilityTrustChecker: { true },
            eventPoster: { event in
                let entry = Posted(type: event.type, location: event.location)
                let dragged = posted.withLock { all -> Int in
                    all.append(entry)
                    return all.filter { $0.type == .leftMouseDragged }.count
                }
                // Cancel on the second dragged event, part-way along the first segment.
                if entry.type == .leftMouseDragged, dragged == 2 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        )
        let path = [CGPoint(x: 10, y: 10), CGPoint(x: 80, y: 40), CGPoint(x: 160, y: 90)]
        let result = await Task { try await driver.drawPath(path) }.result
        #expect(throws: CancellationError.self) { try result.get() }

        let seen = posted.withLock { $0 }
        let lastDragged = seen.last { $0.type == .leftMouseDragged }?.location
        #expect(seen.last?.type == .leftMouseUp)
        #expect(lastDragged != nil && lastDragged != path[0])
        #expect(seen.last?.location == lastDragged)
    }

    @Test("Emergency release cancels an active drawn path with one button-up and no trailing drags")
    func emergencyReleaseCancelsActiveDrawPathAtomically() async {
        let events = OSAllocatedUnfairLock(initialState: [CGEventType]())
        let releaseTask = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
        let driverBox = OSAllocatedUnfairLock<CoreGraphicsInputDriver?>(initialState: nil)
        let driver = CoreGraphicsInputDriver(
            screenLockChecker: { false },
            accessibilityTrustChecker: { true },
            eventPoster: { event in
                let type = event.type
                let shouldRelease = events.withLock { all -> Bool in
                    all.append(type)
                    return type == .leftMouseDragged && all.filter { $0 == .leftMouseDragged }.count == 2
                }
                if shouldRelease, let target = driverBox.withLock({ $0 }) {
                    let task = Task { await target.releaseAllHeld() }
                    releaseTask.withLock { $0 = task }
                }
            }
        )
        driverBox.withLock { $0 = driver }
        defer { driverBox.withLock { $0 = nil } }

        let path = [CGPoint(x: 10, y: 10), CGPoint(x: 120, y: 60), CGPoint(x: 240, y: 120)]
        let result = await Task { try await driver.drawPath(path) }.result
        await releaseTask.withLock { $0 }?.value
        #expect(throws: CancellationError.self) { try result.get() }

        let seen = events.withLock { $0 }
        let upIndices = seen.indices.filter { seen[$0] == .leftMouseUp }
        #expect(upIndices.count == 1)
        if let upIndex = upIndices.first {
            #expect(!seen[(upIndex + 1)...].contains(.leftMouseDragged))
        }
        #expect(Self.balance(seen, down: .leftMouseDown, up: .leftMouseUp) == 0)
        #expect(seen.last == .leftMouseUp)
        #expect(driver.heldPointerButtonForTesting == nil)
    }

    @Test("Emergency release immediately after mouse-down cancels click, drag, and drawn path", arguments: ["click", "drag", "drawPath"])
    func emergencyReleaseImmediatelyAfterMouseDownCancelsGesture(_ kind: String) async {
        let events = OSAllocatedUnfairLock(initialState: [CGEventType]())
        let releaseTask = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
        let driverBox = OSAllocatedUnfairLock<CoreGraphicsInputDriver?>(initialState: nil)
        let driver = CoreGraphicsInputDriver(
            screenLockChecker: { false },
            accessibilityTrustChecker: { true },
            eventPoster: { event in
                let type = event.type
                let shouldRelease = events.withLock { all -> Bool in
                    all.append(type)
                    return type == .leftMouseDown && all.filter { $0 == .leftMouseDown }.count == 1
                }
                if shouldRelease, let target = driverBox.withLock({ $0 }) {
                    let task = Task { await target.releaseAllHeld() }
                    releaseTask.withLock { $0 = task }
                }
            }
        )
        driverBox.withLock { $0 = driver }
        defer { driverBox.withLock { $0 = nil } }

        let result: Result<Void, Error>
        switch kind {
        case "click":
            result = await Task { try await driver.click(at: CGPoint(x: 40, y: 40), button: .left, clicks: 2) }.result
        case "drag":
            result = await Task { try await driver.drag(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 200, y: 120)) }.result
        default:
            result = await Task { try await driver.drawPath([CGPoint(x: 10, y: 10), CGPoint(x: 120, y: 60), CGPoint(x: 240, y: 120)]) }.result
        }
        await releaseTask.withLock { $0 }?.value
        #expect(throws: CancellationError.self) { try result.get() }

        let seen = events.withLock { $0 }
        #expect(seen.filter { $0 == .leftMouseDown }.count == 1)
        #expect(seen.filter { $0 == .leftMouseUp }.count == 1)
        #expect(!seen.contains(.leftMouseDragged))
        #expect(Self.balance(seen, down: .leftMouseDown, up: .leftMouseUp) == 0)
        #expect(seen.last == .leftMouseUp)
        #expect(driver.heldPointerButtonForTesting == nil)
    }

    @Test("Emergency release between down check and task registration prevents body execution", arguments: ["click", "drag", "drawPath"])
    func emergencyReleaseBetweenDownCheckAndTaskRegistrationPreventsBodyExecution(_ kind: String) async {
        let events = OSAllocatedUnfairLock(initialState: [CGEventType]())
        let driverBox = OSAllocatedUnfairLock<CoreGraphicsInputDriver?>(initialState: nil)
        let driver = CoreGraphicsInputDriver(
            screenLockChecker: { false },
            accessibilityTrustChecker: { true },
            eventPoster: { event in
                let type = event.type
                events.withLock { $0.append(type) }
            }
        )
        driver.onBeforeGestureTaskStartForTesting = {
            if let target = driverBox.withLock({ $0 }) {
                await target.releaseAllHeld()
            }
        }
        driverBox.withLock { $0 = driver }
        defer { driverBox.withLock { $0 = nil } }

        let result: Result<Void, Error>
        switch kind {
        case "click":
            result = await Task { try await driver.click(at: CGPoint(x: 40, y: 40), button: .left, clicks: 2) }.result
        case "drag":
            result = await Task { try await driver.drag(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 200, y: 120)) }.result
        default:
            result = await Task { try await driver.drawPath([CGPoint(x: 10, y: 10), CGPoint(x: 120, y: 60), CGPoint(x: 240, y: 120)]) }.result
        }
        #expect(throws: CancellationError.self) { try result.get() }

        let seen = events.withLock { $0 }
        #expect(seen.filter { $0 == .leftMouseDown }.count == 1)
        #expect(seen.filter { $0 == .leftMouseUp }.count == 1)
        #expect(!seen.contains(.leftMouseDragged))
        #expect(Self.balance(seen, down: .leftMouseDown, up: .leftMouseUp) == 0)
        #expect(seen.last == .leftMouseUp)
        #expect(driver.heldPointerButtonForTesting == nil)
    }

    /// Parks every gesture right after its button-down, so a test decides when each continues.
    private actor GestureGate {
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private var isOpen = false
        private var parkedCount = 0

        func wait() async {
            guard !isOpen else { return }
            parkedCount += 1
            await withCheckedContinuation { waiters.append($0) }
        }

        func open() {
            isOpen = true
            let parked = waiters
            waiters = []
            for waiter in parked { waiter.resume() }
        }

        func parked() -> Int { parkedCount }
    }

    /// True once `count` gestures are parked at the gate. Generous, because a small CI runner can
    /// stall the suite for seconds; only a failing test waits this long.
    private static func waitUntilParked(_ gate: GestureGate, count: Int) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline {
            if await gate.parked() >= count { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return await gate.parked() >= count
    }

    @Test("Two callers on one driver each get their own button-up", arguments: [MouseButton.left, .right])
    func concurrentGesturesEachSendTheirOwnButtonUp(_ secondButton: MouseButton) async {
        let secondDown: CGEventType = secondButton == .right ? .rightMouseDown : .leftMouseDown
        let secondUp: CGEventType = secondButton == .right ? .rightMouseUp : .leftMouseUp
        let events = OSAllocatedUnfairLock(initialState: [CGEventType]())
        let driver = CoreGraphicsInputDriver(
            screenLockChecker: { false },
            accessibilityTrustChecker: { true },
            eventPoster: { event in
                let type = event.type
                events.withLock { $0.append(type) }
            }
        )
        let gate = GestureGate()
        driver.onBeforeGestureTaskStartForTesting = { await gate.wait() }

        // Two Remote Desktop clients share one driver: both are past their button-down before
        // either may continue.
        let drag = Task { try await driver.drag(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 200, y: 120)) }
        let click = Task { try await driver.click(at: CGPoint(x: 300, y: 300), button: secondButton, clicks: 1) }
        #expect(await Self.waitUntilParked(gate, count: 2))
        await gate.open()
        let dragResult = await drag.result
        let clickResult = await click.result

        #expect(throws: Never.self) { try dragResult.get() }
        #expect(throws: Never.self) { try clickResult.get() }
        let seen = events.withLock { $0 }
        #expect(Self.balance(seen, down: .leftMouseDown, up: .leftMouseUp) == 0)
        #expect(Self.balance(seen, down: secondDown, up: secondUp) == 0)
        #expect(seen.filter { $0 == .leftMouseUp }.count == (secondButton == .left ? 2 : 1))
        #expect(seen.filter { $0 == secondUp }.count == (secondButton == .left ? 2 : 1))
        #expect(driver.heldPointerButtonForTesting == nil)
    }

    @Test("Emergency release ends every running gesture, not only the newest")
    func emergencyReleaseEndsEveryRunningGesture() async {
        let events = OSAllocatedUnfairLock(initialState: [CGEventType]())
        let driver = CoreGraphicsInputDriver(
            screenLockChecker: { false },
            accessibilityTrustChecker: { true },
            eventPoster: { event in
                let type = event.type
                events.withLock { $0.append(type) }
            }
        )
        let gate = GestureGate()
        driver.onBeforeGestureTaskStartForTesting = { await gate.wait() }

        let drag = Task { try await driver.drag(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 200, y: 120)) }
        let click = Task { try await driver.click(at: CGPoint(x: 300, y: 300), button: .right, clicks: 1) }
        #expect(await Self.waitUntilParked(gate, count: 2))
        await driver.releaseAllHeld()
        let seenWhenReleaseReturned = events.withLock { $0 }
        await gate.open()
        let dragResult = await drag.result
        let clickResult = await click.result

        // Both buttons were already up when the emergency release returned.
        #expect(Self.balance(seenWhenReleaseReturned, down: .leftMouseDown, up: .leftMouseUp) == 0)
        #expect(Self.balance(seenWhenReleaseReturned, down: .rightMouseDown, up: .rightMouseUp) == 0)
        #expect(throws: CancellationError.self) { try dragResult.get() }
        #expect(throws: CancellationError.self) { try clickResult.get() }
        let seen = events.withLock { $0 }
        #expect(seen.filter { $0 == .leftMouseUp }.count == 1)
        #expect(seen.filter { $0 == .rightMouseUp }.count == 1)
        #expect(!seen.contains(.leftMouseDragged))
        #expect(driver.heldPointerButtonForTesting == nil)
    }

    @Test("Starting a click releases a held button without cutting short another caller's drag")
    func startingAGestureWithAHeldButtonLeavesOtherGesturesRunning() async throws {
        let events = OSAllocatedUnfairLock(initialState: [CGEventType]())
        let driver = CoreGraphicsInputDriver(
            screenLockChecker: { false },
            accessibilityTrustChecker: { true },
            eventPoster: { event in
                let type = event.type
                events.withLock { $0.append(type) }
            }
        )
        let gate = GestureGate()
        driver.onBeforeGestureTaskStartForTesting = { await gate.wait() }

        // One caller is in the middle of a drag when a button is held, and a second caller
        // then starts a click: the click has to clear the hold first.
        let drag = Task { try await driver.drag(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 200, y: 120)) }
        #expect(await Self.waitUntilParked(gate, count: 1))
        try await driver.holdMouse(button: .right)
        let click = Task { try await driver.click(at: CGPoint(x: 300, y: 300), button: .left, clicks: 1) }
        #expect(await Self.waitUntilParked(gate, count: 2))
        await gate.open()
        let dragResult = await drag.result
        let clickResult = await click.result

        #expect(throws: Never.self) { try dragResult.get() }
        #expect(throws: Never.self) { try clickResult.get() }
        let seen = events.withLock { $0 }
        #expect(seen.contains(.leftMouseDragged))
        #expect(Self.balance(seen, down: .leftMouseDown, up: .leftMouseUp) == 0)
        #expect(seen.filter { $0 == .leftMouseUp }.count == 2)
        #expect(seen.filter { $0 == .rightMouseDown }.count == 1)
        #expect(seen.filter { $0 == .rightMouseUp }.count == 1)
        #expect(driver.heldPointerButtonForTesting == nil)
    }

    @Test("Emergency release cuts short two strokes that are both being drawn")
    func emergencyReleaseCutsShortTwoRunningStrokes() async {
        struct Seen {
            var types: [CGEventType] = []
            var upperDrawing = false
            var lowerDrawing = false
            var releaseStarted = false
        }
        // Long enough (two milliseconds a waypoint) that neither stroke can finish before the
        // other has started drawing, even when the runner stalls for seconds.
        let strokeLength = 5_000
        let lowerStrokeY = 500.0
        let seen = OSAllocatedUnfairLock(initialState: Seen())
        let releaseTask = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
        let driverBox = OSAllocatedUnfairLock<CoreGraphicsInputDriver?>(initialState: nil)
        let driver = CoreGraphicsInputDriver(
            screenLockChecker: { false },
            accessibilityTrustChecker: { true },
            eventPoster: { event in
                let type = event.type
                let isUpper = event.location.y < lowerStrokeY / 2
                // Release once both strokes have drawn at least one waypoint.
                let startRelease = seen.withLock { state -> Bool in
                    state.types.append(type)
                    if type == .leftMouseDragged {
                        if isUpper { state.upperDrawing = true } else { state.lowerDrawing = true }
                    }
                    guard state.upperDrawing, state.lowerDrawing, !state.releaseStarted else { return false }
                    state.releaseStarted = true
                    return true
                }
                if startRelease, let target = driverBox.withLock({ $0 }) {
                    let task = Task { await target.releaseAllHeld() }
                    releaseTask.withLock { $0 = task }
                }
            }
        )
        driverBox.withLock { $0 = driver }
        defer { driverBox.withLock { $0 = nil } }

        let upper = (0..<strokeLength).map { CGPoint(x: 10 + Double($0), y: 10) }
        let lower = (0..<strokeLength).map { CGPoint(x: 10 + Double($0), y: lowerStrokeY) }
        let upperStroke = Task { try await driver.drawPath(upper) }
        let lowerStroke = Task { try await driver.drawPath(lower) }
        let upperResult = await upperStroke.result
        let lowerResult = await lowerStroke.result
        await releaseTask.withLock { $0 }?.value

        #expect(throws: CancellationError.self) { try upperResult.get() }
        #expect(throws: CancellationError.self) { try lowerResult.get() }
        let types = seen.withLock { $0.types }
        #expect(types.filter { $0 == .leftMouseDown }.count == 2)
        #expect(types.filter { $0 == .leftMouseUp }.count == 2)
        #expect(types.last == .leftMouseUp)
        #expect(types.filter { $0 == .leftMouseDragged }.count < strokeLength)
        #expect(driver.heldPointerButtonForTesting == nil)
    }

    @Test("A click, drag or drawn path keeps its button to itself instead of publishing a hold")
    func gesturesNeverPublishTheirButtonAsAHold() async throws {
        let heldDuringEvents = OSAllocatedUnfairLock(initialState: [MouseButton?]())
        let eventCount = OSAllocatedUnfairLock(initialState: 0)
        let driverBox = OSAllocatedUnfairLock<CoreGraphicsInputDriver?>(initialState: nil)
        let driver = CoreGraphicsInputDriver(
            screenLockChecker: { false },
            accessibilityTrustChecker: { true },
            eventPoster: { _ in
                eventCount.withLock { $0 += 1 }
                // What `move` and `releaseAllHeld()` would see if they ran at this instant.
                let held = driverBox.withLock { $0 }?.heldPointerButtonForTesting
                heldDuringEvents.withLock { $0.append(held) }
            }
        )
        driverBox.withLock { $0 = driver }
        defer { driverBox.withLock { $0 = nil } }

        try await driver.click(at: CGPoint(x: 40, y: 40), button: .left, clicks: 2)
        try await driver.drag(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 120, y: 80))
        try await driver.drawPath([CGPoint(x: 10, y: 10), CGPoint(x: 80, y: 40)])

        let held = heldDuringEvents.withLock { $0 }
        #expect(!held.isEmpty)
        #expect(held.allSatisfy { $0 == nil })

        // Nothing is left for an emergency release to send a second button-up for.
        let before = eventCount.withLock { $0 }
        await driver.releaseAllHeld()
        #expect(eventCount.withLock { $0 } == before)
    }

    @Test("An uninterrupted click and drag post balanced events and leave nothing held")
    func completedGesturesStayBalanced() async throws {
        let events = OSAllocatedUnfairLock(initialState: [CGEventType]())
        let driver = Self.recordingDriver(cancelOn: .null, events: events)
        try await driver.click(at: CGPoint(x: 40, y: 40), button: .left, clicks: 3)
        try await driver.drag(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 120, y: 80))
        let seen = events.withLock { $0 }
        #expect(seen.filter { $0 == .leftMouseDown }.count == 4)
        #expect(Self.balance(seen, down: .leftMouseDown, up: .leftMouseUp) == 0)
        #expect(driver.heldPointerButtonForTesting == nil)
    }

    // MARK: - H10: pairing-free control is for this Mac only

    @Test("Without pairing, only a loopback Host is trusted; any other name must pair")
    func pairingIsForcedForNonLoopbackHosts() {
        func mustPair(_ headers: [String: String], configured: Bool = false) -> Bool {
            RemoteDesktopServer.pairingRequired(configuredRequirePairing: configured, headers: headers)
        }
        for host in ["127.0.0.1:8790", "localhost:8790", "LOCALHOST:8790", "[::1]:8790", "127.0.0.1"] {
            #expect(!mustPair(["host": host]), "\(host)")
        }
        let foreign = [
            "evil.example:8790", "evil.example", "192.168.1.20:8790", "mac.tailnet.ts.net",
            "127.0.0.1.evil.example:8790", "localhost.evil.example:8790", "0.0.0.0:8790", "", ":8790",
        ]
        for host in foreign {
            #expect(mustPair(["host": host]), "\(host)")
        }
        // Every browser and WebSocket client sends Host, so a request without one is not trusted.
        #expect(mustPair([:]))
        #expect(mustPair(["origin": "http://127.0.0.1:8790"]))
        for host in ["127.0.0.1:8790", "evil.example:8790"] {
            #expect(mustPair(["host": host], configured: true))
        }
    }

    @Test("A request relayed by a proxy or tunnel must pair even when its Host says loopback", arguments: [
        "x-forwarded-for", "x-forwarded-host", "x-forwarded-proto", "forwarded", "via", "x-real-ip",
        "tailscale-user-login",
    ])
    func proxiedRequestsMustPair(_ proxyHeader: String) {
        let headers = ["host": "localhost:8790", proxyHeader: "203.0.113.7"]
        #expect(RemoteDesktopServer.pairingRequired(configuredRequirePairing: false, headers: headers))
    }

    @Test("With pairing off, a page that reached the server under its own host name must still pair", arguments: [
        ("evil.example", "auth_required"),
        ("127.0.0.1", "paired"),
    ])
    func rebindingPageCannotSkipPairing(_ host: String, _ expectedFirstMessage: String) async throws {
        let server = RemoteDesktopServer(
            configuration: RemoteDesktopConfiguration(
                enabled: true, port: 0, remoteScale: 64, fps: 5, codec: .jpeg,
                requirePairing: false, allowRemoteInput: false
            ),
            pairingCode: RemotePairingCode(code: "424242")
        )
        let endpoint = try await server.start()
        defer { server.stop() }

        let authority = "\(host):\(endpoint.port)"
        let first = try await Self.firstWebSocketMessage(port: endpoint.port, host: authority, origin: "http://\(authority)")
        #expect(first["type"] as? String == expectedFirstMessage)
    }

    /// Generous on purpose: on a small CI runner the parallel suite can stall for several seconds.
    private static let socketPatienceSeconds: Double = 30

    /// Performs a WebSocket upgrade over a raw TCP stream (URLSession will not let a test set
    /// `Host`) and returns the first JSON text frame the server sends.
    private static func firstWebSocketMessage(port: UInt16, host: String, origin: String) async throws -> [String: Any] {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let stream = session.streamTask(withHostName: "127.0.0.1", port: Int(port))
        stream.resume()
        defer { stream.cancel() }
        let request = [
            "GET /stream HTTP/1.1", "Host: \(host)", "Upgrade: websocket", "Connection: Upgrade",
            "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==", "Sec-WebSocket-Version: 13", "Origin: \(origin)", "", "",
        ].joined(separator: "\r\n")
        try await stream.write(Data(request.utf8), timeout: socketPatienceSeconds)

        var buffer = Data()
        let headerEnd = Data("\r\n\r\n".utf8)
        let deadline = ContinuousClock.now + .seconds(socketPatienceSeconds)
        while ContinuousClock.now < deadline {
            if let header = buffer.range(of: headerEnd) {
                let frame = Data(buffer[header.upperBound...])
                // Server frames are unmasked: 0x81, a 7-bit length (or 126 + 16-bit length), payload.
                if frame.count >= 2, frame[0] == 0x81 {
                    var length = Int(frame[1] & 0x7F)
                    var offset = 2
                    if length == 126, frame.count >= 4 {
                        length = Int(frame[2]) << 8 | Int(frame[3])
                        offset = 4
                    }
                    if length < 126 || offset == 4, frame.count >= offset + length {
                        let payload = frame.subdata(in: offset..<(offset + length))
                        return try #require(JSONSerialization.jsonObject(with: payload) as? [String: Any])
                    }
                }
            }
            let (chunk, atEOF) = try await stream.readData(ofMinLength: 1, maxLength: 65_536, timeout: socketPatienceSeconds)
            if let chunk { buffer.append(chunk) }
            if atEOF { break }
        }
        throw URLError(.timedOut)
    }

    // MARK: - H11: a stop that overtakes the start must not leave the microphone open

    @Test("A recording stopped while the permission prompt is pending never opens the microphone")
    func stopDuringPermissionPromptCancelsStart() async {
        let recorderBox = OSAllocatedUnfairLock<AudioRecorder?>(initialState: nil)
        let recorder = AudioRecorder(requestMicrophoneAccess: {
            // The key is released while macOS is still answering the permission request.
            _ = recorderBox.withLock { $0 }?.stopRecording()
            return true
        })
        recorderBox.withLock { $0 = recorder }
        await #expect(throws: CancellationError.self) {
            _ = try await recorder.startRecording()
        }
        #expect(!recorder.isRecordingEngineRunningForTesting)
        // Nothing was started, so there is nothing left to stop and no file to transcribe.
        #expect(recorder.stopRecording() == nil)
    }

    @Test("A stop that arrives before the start has even begun still cancels it")
    func stopBeforeStartBeginsCancelsReservedRecording() async {
        let prompts = OSAllocatedUnfairLock(initialState: 0)
        let recorder = AudioRecorder(requestMicrophoneAccess: {
            prompts.withLock { $0 += 1 }
            return true
        })
        // Key down reserves the recording; key up is handled before the start task runs.
        let reservation = recorder.reserveRecording()
        #expect(recorder.stopRecording() == nil)
        await #expect(throws: CancellationError.self) {
            _ = try await recorder.startRecording(reservation: reservation)
        }
        #expect(prompts.withLock { $0 } == 0)
        #expect(!recorder.isRecordingEngineRunningForTesting)
    }

    @Test("A newer reservation cancels an older start that has not run yet")
    func newerReservationSupersedesOlderOne() async {
        let recorder = AudioRecorder(requestMicrophoneAccess: { false })
        let first = recorder.reserveRecording()
        let second = recorder.reserveRecording()
        await #expect(throws: CancellationError.self) {
            _ = try await recorder.startRecording(reservation: first)
        }
        // The current reservation gets as far as the (denied) permission request.
        await #expect(throws: AudioRecorderError.self) {
            _ = try await recorder.startRecording(reservation: second)
        }
    }

    @Test("A denied permission is still reported as a permission error")
    func deniedPermissionIsReported() async {
        let recorder = AudioRecorder(requestMicrophoneAccess: { false })
        await #expect(throws: AudioRecorderError.self) {
            _ = try await recorder.startRecording()
        }
        #expect(!recorder.isRecordingEngineRunningForTesting)
    }
}

/// App-controller tests need the main actor.
@MainActor
@Suite("Audit 2026-12-20 emergency stop")
struct AuditHighFixEmergencyStopTests {
    private func makeController() -> (AppController, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-audit-highs-\(UUID().uuidString)", isDirectory: true)
        let controller = AppController(configStore: ConfigStore(configURL: dir.appendingPathComponent("config.json")))
        return (controller, dir)
    }

    @Test func staleSocketFailureLeavesReplacementAlone() {
        let (controller, dir) = makeController()
        defer { try? FileManager.default.removeItem(at: dir) }
        func socket() -> LiveMultimodalCoordinator {
            LiveMultimodalCoordinator(backend: StubLiveBackend(), capturer: FailingCapture(),
                                      inputDriver: DryRunInputDriver(), config: ZeusConfig())
        }
        let old = socket()
        let current = socket()
        controller.isLiveVoiceMode = true
        controller.installLiveCoordinatorForTesting(current)
        controller.handleSocketFailure(old, reason: "late failure")
        #expect(controller.ownsLiveSocket(current))
        #expect(!controller.stepLogs.contains { $0.contains("late failure") })
        controller.handleSocketFailure(current, reason: "connection lost")
        #expect(!controller.hasLiveCoordinatorForTesting)
        #expect(controller.statusLabel == "Live Voice · Local")
        // Stop synchronously before the queued fallback can open a real microphone.
        controller.stopLiveVoiceMode()
    }

    @Test func parallelCommandRequiresCapacityAndExplicitIntent() {
        let (controller, dir) = makeController()
        defer { try? FileManager.default.removeItem(at: dir) }
        controller.config.provider = .ollama
        controller.config.allowConcurrentLanes = true
        controller.config.showCompanionPointer = false
        controller.config.fastCommandRoutingEnabled = true
        controller.config.reviewMode = .dryRun
        controller.config.interactionMode = .act
        defer { controller.emergencyStop() }
        controller.startSession(goal: "scroll down")
        #expect(controller.canStartParallelTask)
        controller.config.allowConcurrentLanes = false
        #expect(!controller.canStartParallelTask)
        controller.config.allowConcurrentLanes = true
        controller.inputText = "steer"
        controller.submitOrSteer()
        #expect(controller.activeLaneCount == 1)
        // The takeover guard can pause the run while the user types into the popover.
        controller.isPaused = true
        #expect(controller.canStartParallelTask)
        for count in 2...3 {
            controller.parallelPrompt = "scroll up"
            controller.submitParallelTask()
            #expect(controller.activeLaneCount == count)
            #expect(controller.parallelPrompt.isEmpty)
        }
        controller.parallelPrompt = "keep my draft"
        controller.submitParallelTask()
        #expect(!controller.canStartParallelTask)
        #expect(controller.activeLaneCount == 3)
        #expect(controller.parallelPrompt == "keep my draft")
    }

    @Test func parallelQuestionSurvivesAndReplyDoesNotSteerAnotherTask() {
        let (controller, dir) = makeController()
        defer { controller.emergencyStop(); try? FileManager.default.removeItem(at: dir) }
        controller.config.provider = .ollama
        controller.config.showCompanionPointer = false
        controller.config.voiceSpeakBackEnabled = false
        controller.config.fastCommandRoutingEnabled = true
        controller.config.allowConcurrentLanes = true
        controller.config.reviewMode = .dryRun
        controller.config.interactionMode = .act
        controller.startSession(goal: "scroll down")
        controller.startSession(goal: "scroll up")
        let asking = AgentSession(goal: "clarify", config: controller.config, planner: DemoScriptedClient(),
                                  capturer: FailingCapture(), inputDriver: DryRunInputDriver(), sessionsDirectory: dir)
        let question = "Which direction?"
        controller.handle(event: .askedUser(question: question), from: asking)
        #expect(controller.isRunning)
        #expect(controller.pendingQuestion == question)
        #expect(controller.conversationTurns.last?.isQuestion == true)
        #expect(controller.conversationTurns.last?.text == question)
        controller.submitOrSteer(text: "scroll down")
        #expect(controller.pendingQuestion == nil)
        #expect(controller.activeLaneCount == 3)
        #expect(controller.conversationTurns.last?.role == .user)
    }

    @Test func overlappingRequestsKeepTheirOriginalOwner() async throws {
        let (controller, dir) = makeController()
        defer { try? FileManager.default.removeItem(at: dir) }
        controller.config.showCompanionPointer = false
        controller.config.voiceSpeakBackEnabled = false
        controller.config.reviewMode = .always
        controller.config.interactionMode = .act
        controller.config.fastCommandRoutingEnabled = true
        controller.config.selfLearningEnabled = false
        func lane(_ goal: String) -> AgentSession {
            AgentSession(goal: goal, config: controller.config, planner: DemoScriptedClient(),
                         capturer: FailingCapture(), inputDriver: DryRunInputDriver(),
                         auditLogger: AuditLogger(logURL: dir.appendingPathComponent("audit")),
                         sessionsDirectory: dir, screenLockChecker: { false })
        }
        let a = lane("scroll down")
        let b = lane("scroll up")
        func request(_ session: AgentSession) async throws {
            for await event in session.events {
                if case .awaitingConfirmation = event {
                    controller.handle(event: event, from: session)
                    return
                }
            }
            Issue.record("Expected an approval prompt")
        }
        let first = Task { await a.run() }
        let second = Task { await b.run() }
        let timeout = Task {
            try await Task.sleep(for: .seconds(30))
            await a.emergencyStop(reason: "test timeout")
            await b.emergencyStop(reason: "test timeout")
        }
        defer { timeout.cancel() }
        try await request(a)
        try await request(b)
        #expect(controller.confirmationOwner === a)
        controller.denyConfirmation()
        #expect(controller.confirmationOwner === b)
        controller.approveConfirmation(sessionWide: false, fromUserClick: false)
        #expect(controller.confirmationOwner == nil)
        #expect(controller.pendingConfirmation == nil)
        if case .success = await first.value { Issue.record("Denied lane ran") }
        _ = try await second.value.get()
    }

    // H5: the duplex live coordinator runs its own action queue, outside the task lanes.
    @Test("The emergency stop ends a duplex Live Voice session")
    func emergencyStopEndsDuplexLiveSession() async throws {
        let (controller, dir) = makeController()
        defer { try? FileManager.default.removeItem(at: dir) }
        let backend = StubLiveBackend()
        let coordinator = LiveMultimodalCoordinator(
            backend: backend, capturer: FailingCapture(), inputDriver: DryRunInputDriver(), config: ZeusConfig(),
            snapshotProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            closeButtonInspector: { _ in nil }
        )
        try await coordinator.start()
        controller.isLiveVoiceMode = true
        controller.isListeningVoice = true
        controller.installLiveCoordinatorForTesting(coordinator)
        #expect(controller.hasLiveCoordinatorForTesting)

        controller.emergencyStop()

        #expect(!controller.hasLiveCoordinatorForTesting)
        #expect(!controller.isLiveVoiceMode)
        #expect(!controller.isListeningVoice)
        #expect(controller.statusLabel != "Live Voice…")
        let deadline = ContinuousClock.now + .seconds(30)
        while !backend.disconnected.withLock({ $0 }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(backend.disconnected.withLock { $0 })
    }

    @Test("Clearing a run before starting another keeps the duplex session connected")
    func restartStopKeepsDuplexLiveSession() async throws {
        let (controller, dir) = makeController()
        defer { try? FileManager.default.removeItem(at: dir) }
        let backend = StubLiveBackend()
        let coordinator = LiveMultimodalCoordinator(
            backend: backend, capturer: FailingCapture(), inputDriver: DryRunInputDriver(), config: ZeusConfig(),
            snapshotProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            closeButtonInspector: { _ in nil }
        )
        try await coordinator.start()
        controller.isLiveVoiceMode = true
        controller.installLiveCoordinatorForTesting(coordinator)

        controller.emergencyStop(endLiveSession: false)

        #expect(controller.hasLiveCoordinatorForTesting)
        #expect(controller.isLiveVoiceMode)
        #expect(!backend.disconnected.withLock { $0 })
        controller.stopLiveVoiceMode()
        #expect(!controller.hasLiveCoordinatorForTesting)
    }

    @Test("Without a duplex session the emergency stop keeps local Live Voice listening, as before")
    func emergencyStopKeepsLocalLiveVoice() {
        let (controller, dir) = makeController()
        defer { try? FileManager.default.removeItem(at: dir) }
        controller.isLiveVoiceMode = true
        controller.emergencyStop()
        #expect(controller.isLiveVoiceMode)
        #expect(controller.statusLabel == "Live Voice…")
    }
}

private final class StubLiveBackend: LiveMultimodalBackend {
    let backendName = "audit-stub"
    let maxVideoFPS = 1.0
    let audioSampleRate = 16_000
    let stream = AsyncStream<LiveMultimodalEvent>.makeStream()
    var events: AsyncStream<LiveMultimodalEvent> { stream.stream }
    let disconnected = OSAllocatedUnfairLock(initialState: false)

    func connect(interactionMode: InteractionMode, speakAudio: Bool) async throws {}
    func sendAudioPCM16(_ pcmData: Data, sampleRate: Int) async {}
    func sendVideoFrame(_ jpegData: Data) async {}
    func sendText(_ text: String) async {}
    func sendToolResponse(callID: String, name: String, responseJSON: String) async {}
    func disconnect() async {
        disconnected.withLock { $0 = true }
        stream.continuation.finish()
    }
}

private struct FailingCapture: ScreenCapturing {
    func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame {
        throw URLError(.cannotLoadFromNetwork)
    }
}
