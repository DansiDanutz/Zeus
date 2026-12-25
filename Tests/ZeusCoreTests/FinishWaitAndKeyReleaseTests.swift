import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
import ZeusCore
@testable import ZeusDesktop

@Suite("The wait before finishing, stalled text reading, and released shortcuts")
struct FinishWaitAndKeyReleaseTests {
    private func calculator(_ display: String, app: String = "com.apple.calculator", x: Double = 0) -> AccessibilitySnapshot {
        AccessibilitySnapshot(
            windowContext: WindowContextSnapshot(frontmostAppName: "Calculator", frontmostBundleID: app),
            elements: [UIElementSummary(
                elementID: Int(x), role: "AXStaticText", title: "", value: display, frameX: x, frameY: 0,
                frameWidth: 10, frameHeight: 10, normalizedCenterX: 0, normalizedCenterY: 0)]
        )
    }

    @Test("A check is not waited for once the app's own text shows the effect", .timeLimit(.minutes(1)))
    func visibleEffectSettlesTheCheck() async throws {
        let slow = LateVerification(step: 1, before: calculator("0")) { try? await Task.sleep(for: .seconds(30)); return nil }
        #expect(slow.isSettled(by: calculator("102")))
        #expect(!slow.isSettled(by: calculator("0")))
        // Moved or renumbered controls, or another app, prove nothing about the action.
        #expect(!slow.isSettled(by: calculator("0", x: 50)))
        #expect(!slow.isSettled(by: calculator("102", app: "com.apple.Notes")))
        #expect(!slow.isSettled(by: AccessibilitySnapshot(windowContext: calculator("0").windowContext, elements: [])))
        #expect(!LateVerification(step: 1) { nil }.isSettled(by: calculator("102")))

        // An incomplete reading of the same window lists other controls without anything having changed.
        #expect(!slow.isSettled(by: calculator("Clear", x: 50)))
        let both = AccessibilitySnapshot(
            windowContext: calculator("0").windowContext, elements: calculator("0").elements + calculator("Clear", x: 50).elements)
        #expect(!slow.isSettled(by: both))
        #expect(!LateVerification(step: 1, before: both) { try? await Task.sleep(for: .seconds(30)); return nil }
            .isSettled(by: calculator("0")))

        // An objection that is already in is always passed on.
        let quick = LateVerification(step: 1, before: calculator("0")) { .contradicted(reason: "wrong field") }
        while !quick.isDone { try await Task.sleep(for: .milliseconds(1)) }
        #expect(!quick.isSettled(by: calculator("102")))
    }

    @Test("Reading text on screen gives up when macOS never answers", .timeLimit(.minutes(1)))
    func stalledReadEnds() async throws {
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        await #expect(throws: VisionOCREngine.TimedOut.self) {
            try await VisionOCREngine.limited(seconds: 0.05) { release.wait() }
        }
        #expect(try await VisionOCREngine.limited(seconds: 30) { 7 } == 7)
        await #expect(throws: CancellationError.self) {
            try await VisionOCREngine.limited(seconds: 30) { throw CancellationError() }
        }
    }

    @Test("A shortcut releases its modifiers, also when it is cut short", arguments: [false, true])
    func shortcutReleasesModifiers(cancelled: Bool) async {
        struct Posted: Equatable { let type: CGEventType; let command: Bool }
        let posted = Mutex([Posted]())
        let driver = CoreGraphicsInputDriver(
            screenLockChecker: { false }, accessibilityTrustChecker: { true }, eventPoster: { event in
                let entry = Posted(type: event.type, command: event.flags.contains(.maskCommand))
                posted.withLock { $0.append(entry) }
                if cancelled, entry.type == .keyDown { withUnsafeCurrentTask { $0?.cancel() } }
            }
        )
        let result = await Task { try await driver.hotkey(["cmd", "0"]) }.result
        #expect((try? result.get()) == nil ? cancelled : !cancelled)
        #expect(posted.withLock { $0 } == [
            Posted(type: .keyDown, command: true), Posted(type: .keyUp, command: true),
            Posted(type: .flagsChanged, command: false),
        ])
    }

    @Test("A plain key posts nothing more than the key")
    func plainKey() async throws {
        let types = Mutex([CGEventType]())
        let driver = CoreGraphicsInputDriver(
            screenLockChecker: { false }, accessibilityTrustChecker: { true },
            eventPoster: { event in let type = event.type; types.withLock { $0.append(type) } }
        )
        try await driver.hotkey(["return"])
        #expect(types.withLock { $0 } == [.keyDown, .keyUp])
    }
}
