import AppKit
import Foundation
import Testing
@testable import ZeusBrain
import ZeusCore
@testable import ZeusDesktop
@testable import ZeusUI

@Suite("Return in the command bar, the wait before finishing, and stalled text reading")
struct ReturnAndFinishWaitTests {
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

    @MainActor
    @Test("Return that no control took sends the typed text")
    func unhandledReturnIsSent() throws {
        let panel = KeyableHUDPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        var sent = 0
        panel.onUnhandledReturn = { sent += 1; return true }
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], repeats: Bool = false) throws -> NSEvent {
            try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: repeats, keyCode: code))
        }
        panel.sendEvent(try key(36))
        panel.sendEvent(try key(76))
        #expect(sent == 2)
        #expect(!KeyableHUDPanel.isPlainReturn(try key(36, .command)))
        #expect(!KeyableHUDPanel.isPlainReturn(try key(36, repeats: true)))
        #expect(!KeyableHUDPanel.isPlainReturn(try key(0)))
    }

    @MainActor
    @Test("Return never sends an empty command or answers a confirmation")
    func nothingToSend() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let controller = AppController(
            configStore: ConfigStore(configURL: folder.appendingPathComponent("config.json")),
            learningStore: SelfLearningStore(memoryURL: folder.appendingPathComponent("memory.json"))
        )
        controller.inputText = "  "
        #expect(!controller.submitTypedText())
        controller.inputText = "Open Notes"
        controller.pendingConfirmation = (step: 1, action: .wait(seconds: 1), reason: "test")
        #expect(!controller.submitTypedText())
        #expect(controller.inputText == "Open Notes")
    }
}
