import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
import ZeusCore
@testable import ZeusDesktop

@Suite("The wait before finishing, stalled text reading, and released shortcuts")
struct FinishWaitAndKeyReleaseTests {
    @Test("A check is not waited for once the display shows the effect", .timeLimit(.minutes(1)))
    func changedDisplaySettlesTheCheck() async throws {
        func display(_ lines: String..., pid: Int32 = 7) -> LateVerification.AppText { .init(pid: pid, lines: lines) }
        let slow = LateVerification(step: 1, shown: display("0")) { try? await Task.sleep(for: .seconds(30)); return nil }
        #expect(slow.isSettled(by: display("102")))
        #expect(!slow.isSettled(by: display("0")))
        // Another app or an unreadable display proves nothing about the action.
        #expect(!slow.isSettled(by: display("102", pid: 8)))
        #expect(!slow.isSettled(by: display()))
        #expect(!slow.isSettled(by: nil))
        #expect(!LateVerification(step: 1) { nil }.isSettled(by: display("102")))

        // An objection that is already in is always passed on.
        let quick = LateVerification(step: 1, shown: display("0")) { .contradicted(reason: "wrong key") }
        while !quick.isDone { try await Task.sleep(for: .milliseconds(1)) }
        #expect(!quick.isSettled(by: display("102")))
    }

    @Test("A check is not waited for once the field shows the typed text", .timeLimit(.minutes(1)))
    func shownTextSettlesTheCheck() async throws {
        func field(pid: Int32 = 7, window: UInt32 = 9) -> WindowContextSnapshot {
            WindowContextSnapshot(focusedRole: "AXTextArea", frontmostPID: pid, windowNumber: window)
        }
        let slow = LateVerification(step: 1, typed: "Yellow field", typedIn: field()) { try? await Task.sleep(for: .seconds(30)); return nil }
        #expect(slow.isSettled(byFieldText: "Notes↵Yellow field", in: field()))
        #expect(!slow.isSettled(byFieldText: "Yellow", in: field()))
        // The same words in another app or window say nothing about this step.
        #expect(!slow.isSettled(byFieldText: "Yellow field", in: field(pid: 8)))
        #expect(!slow.isSettled(byFieldText: "Yellow field", in: field(window: 10)))
        #expect(!LateVerification(step: 1, typed: "Yellow field") { try? await Task.sleep(for: .seconds(30)); return nil }.isSettled(byFieldText: "Yellow field", in: field()))
        #expect(!LateVerification(step: 1, typed: "ab", typedIn: field()) { nil }.isSettled(byFieldText: "cab", in: field()))
        #expect(!LateVerification(step: 1, typedIn: field()) { nil }.isSettled(byFieldText: "Yellow field", in: field()))
        let quick = LateVerification(step: 1, typed: "Yellow field", typedIn: field()) { .contradicted(reason: "wrong window") }
        while !quick.isDone { try await Task.sleep(for: .milliseconds(1)) }
        #expect(!quick.isSettled(byFieldText: "Yellow field", in: field()))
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

    @Test("A slow app is asked again, but its silence is not overruled")
    func slowAppIsAskedAgain() {
        var asked = 0
        let late = AccessibilityInspector.askAgain(while: { $0 == nil }) { () -> String? in
            asked += 1
            return asked == 2 ? "Equals" : nil
        }
        #expect(late == "Equals" && asked == 2)

        asked = 0
        let silent = AccessibilityInspector.askAgain(while: { $0 == nil }) { () -> String? in asked += 1; return nil }
        #expect(silent == nil && asked == 3)

        asked = 0
        _ = AccessibilityInspector.askAgain(attempts: 1, while: { $0 == nil }) { () -> String? in asked += 1; return nil }
        #expect(asked == 1)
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
