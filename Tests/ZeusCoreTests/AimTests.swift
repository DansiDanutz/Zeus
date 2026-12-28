import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
import ZeusCore
@testable import ZeusDesktop

@Suite("Nothing else is pressed than what was meant")
struct AimTests {
    private func button(_ title: String) -> UIElementSummary {
        UIElementSummary(elementID: 1, role: "AXButton", title: title, frameX: 300, frameY: 300, frameWidth: 90, frameHeight: 24, normalizedCenterX: 240, normalizedCenterY: 347)
    }

    @Test(arguments: [("Next Page", "Previous Page", false), ("Next Page", "Next Chapter", false), ("Next Page", "Next Page", true),
                      ("Resend in 12 s", "Resend in 11 s", true), ("Delete “A”", "Delete “B”", false), ("1", "2", false), ("Page 2", "Page 3", false), ("Delete item 1", "Delete item 2", false), ("Song 12:01", "Song 12:02", true)])
    func sameLabel(meant: String, now: String, isSame: Bool) {
        #expect(AimBaseline.isSameLabel(meant, now) == isSame)
    }

    /// The button changes while the pointer is on its way; both names are harmless.
    @Test(arguments: ["Previous Page", "Next Chapter"]) func aButtonThatBecomesAnotherIsNotPressed(other: String) async throws {
        let name = Mutex("Next Page"), run = Shared(name)
        let driver = SlowDriver { run.set(other) }
        var script = ScriptedRun(goal: "Go to the next page")
        script.elements = [button("Next Page")]
        script.hit = { _ in run.value }
        script.driver = driver
        let result = try await script.start([.click, .done("Nothing to press.")])
        #expect(await driver.pressed == 0)
        #expect(result.transcript?.steps.contains { $0.actionSummary.contains("not sent") } == true)
    }

    @Test func aButtonThatStaysIsPressed() async throws {
        let driver = SlowDriver {}
        var script = ScriptedRun(goal: "Go to the next page")
        script.elements = [button("Next Page")]
        script.driver = driver
        _ = try await script.start([.click, .done("Went on.")])
        #expect(await driver.pressed == 1)
    }

    /// The window is dragged away, or a screen is plugged in, after Zeus looked.
    @Test(arguments: [true, false]) func aPlaceFromAnOldPictureIsNotUsed(movesWindow: Bool) async throws {
        let reads = Shared(Mutex("before"))
        let driver = SlowDriver { reads.set("after") }
        var script = ScriptedRun(goal: "Go to the next page")
        script.elements = [button("Next Page")]
        script.driver = driver
        if movesWindow {
            script.windowFrameNow = { CGRect(x: reads.value == "before" ? 100 : 140, y: 100, width: 800, height: 600) }
        } else {
            script.displayNow = { DisplayGeometry(logicalWidth: reads.value == "before" ? 1440 : 1920, logicalHeight: 900) }
        }
        let result = try await script.start([.click, .done("Nothing to press.")])
        #expect(await driver.pressed == 0)
        #expect(result.transcript?.steps.contains { $0.actionSummary.contains(movesWindow ? "window was moved" : "screen was rearranged") } == true)
    }

    /// After looking again, the new place is good.
    @Test func afterAnotherLookTheClickIsMade() async throws {
        let reads = Shared(Mutex("before"))
        let driver = SlowDriver { reads.set("after") }
        var script = ScriptedRun(goal: "Go to the next page")
        script.elements = [button("Next Page")]
        script.driver = driver
        script.windowFrameNow = { CGRect(x: reads.value == "before" ? 100 : 140, y: 100, width: 800, height: 600) }
        _ = try await script.start([.click, .click, .done("Went on.")])
        #expect(await driver.pressed == 1)
    }

    @Test func aSmallerWindowAtTheSamePlaceIsTheSame() {
        let aim = AimBaseline(display: nil, windowNumber: 4, windowOrigin: CGPoint(x: 10, y: 20))
        #expect(aim.change(display: nil, windowFrame: { _ in CGRect(x: 10, y: 20, width: 10, height: 10) }) == nil)
        #expect(aim.change(display: nil, windowFrame: { _ in nil }) == nil)
        #expect(aim.change(display: nil, windowFrame: { $0 == 4 ? CGRect(x: 10, y: 60, width: 10, height: 10) : nil }) != nil)
    }

    /// The controls can be read and say the same after every click.
    @Test func aClickWithoutEffectIsNotRepeatedForEver() async throws {
        var script = ScriptedRun(goal: "Go to the next page")
        script.elements = [button("Next Page")]
        script.maxSteps = 12
        let result = try await script.start([ScriptedCall](repeating: .click, count: 10) + [.done("It does nothing.")])
        #expect(result.clicks == StuckLoopDetector.deadClickThreshold)
        #expect(result.transcript?.steps.contains { $0.actionSummary.contains("had no effect several times") } == true)
    }

    @Test func theTimeForOneTaskIsLimited() async throws {
        var script = ScriptedRun(goal: "Go to the next page")
        script.longestTask = 0
        let result = try await script.start([.click])
        #expect(!result.succeeded && result.clicks == 0)
        #expect(result.summary.contains("the most for one task"))
    }

    @Test func noTaskTakesMoreStepsThanAllowed() {
        #expect(AgentSession.effectiveStepLimit(configuredMaxSteps: 5000, goal: "Go on", hasOutputFiles: false, needsDraft: false) == TaskLimits.mostSteps)
        #expect(TaskLimits.steps(0) == 1 && TaskLimits.steps(7) == 7)
    }

    private final class Shared: Sendable {
        private let text: Mutex<String>
        init(_ text: consuming Mutex<String>) { self.text = text }
        var value: String { text.withLock { $0 } }
        func set(_ new: String) { text.withLock { $0 = new } }
    }
}
