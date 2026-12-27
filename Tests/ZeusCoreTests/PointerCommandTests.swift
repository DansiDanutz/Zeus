import CoreGraphics
import Foundation
import Testing
@testable import ZeusBrain
import ZeusCore
import ZeusDesktop

@Suite("Commands for the place the pointer is at")
struct PointerCommandTests {
    private let geometry = DisplayGeometry(logicalOriginX: 100, logicalOriginY: 0, logicalWidth: 1_000, logicalHeight: 500, pixelWidth: 1_000, pixelHeight: 500, backingScaleFactor: 1, imageWidth: 1_000, imageHeight: 500)

    @Test(arguments: [
        ("click", PointerCommand.click), ("Click here.", .click), ("Zeus, please right click", .rightClick), ("double-click here", .doubleClick),
        ("label Budget", .label("Budget")), ("Label \"Next Year\"", .label("Next Year")),
    ])
    func commands(goal: String, command: PointerCommand) {
        #expect(PointerCommand(goal, interactionMode: .act) == command)
        #expect(FastCommandRouter.isInstant(goal, interactionMode: .act))
    }

    @Test(arguments: ["click Save", "click 2", "click here and type hello", "label", "label this chart", "label the axes in Numbers", "label all my mails", "label every photo from last summer"])
    func otherRequestsAreNoPointerCommands(goal: String) {
        #expect(PointerCommand(goal, interactionMode: .act) == nil)
    }

    @Test func guideModeLabelsButNeverClicks() {
        #expect(PointerCommand("click here", interactionMode: .guide) == nil)
        #expect(PointerCommand("label Budget", interactionMode: .guide) == .label("Budget"))
    }

    @Test func thePlaceIsOnlyKnownOnTheDisplayZeusWorksOn() {
        #expect(PointerCommand.place(of: CGPoint(x: 600, y: 125), on: geometry) == PointSpec(x: 500, y: 250, unit: .grid1000))
        #expect(PointerCommand.place(of: CGPoint(x: 50, y: 125), on: geometry) == nil)
        #expect(PointerCommand.place(of: CGPoint(x: 600, y: 500), on: geometry) == nil)
    }

    @Test func appSwitchingAndScreenshotsUseTheMacsOwnShortcuts() {
        let match = { FastCommandRouter.match(goal: $0, interactionMode: .act, appExists: { _ in false }) }
        #expect(match("switch apps") == .hotkey(keys: ["cmd", "tab"]))
        #expect(match("screenshot to clipboard") == .hotkey(keys: ["ctrl", "shift", "cmd", "3"]))
    }

    @Test(arguments: [("right click", "right", "Save", true), ("click here", "click", "Save", true), ("click here", "", "Delete", false)])
    func aClickNeedsNoAIAndADangerousOneIsAskedAbout(goal: String, operation: String, control: String, allowed: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var config = ZeusConfig()
        config.interactionMode = .act
        config.reviewMode = .safe
        config.selfLearningEnabled = false
        config.maxSteps = 2
        let driver = DryRunInputDriver()
        let session = AgentSession(
            goal: goal, config: config, planner: Planner(), capturer: SyntheticScreenCapture(), inputDriver: driver,
            auditLogger: AuditLogger(logURL: root.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(frontmostAppName: "TextEdit", frontmostBundleID: "com.apple.TextEdit"), elements: []) },
            ocrProvider: { _, _ in [] }, sessionsDirectory: root.appendingPathComponent("sessions"),
            pointerReader: { CGPoint(x: 300, y: 200) },
            closeButtonInspector: { _ in control },
            confirmationHandler: { _ in false }, screenLockChecker: { false }, keyboardFocusEnsurer: { _ in true }
        )
        _ = await session.run()
        let operations = await driver.recordedOperations
        #expect(operations.isEmpty != allowed)
        if allowed { #expect(operations.first?.lowercased().contains(operation) == true) }
    }

    private struct Planner: VisionPlannerClient {
        func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
            Issue.record("No AI is needed")
            return PlannerResponse(toolCalls: [ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Done."}"#)], assistantText: nil, modelUsed: "mock", latencyMs: 1)
        }
        func ping() async throws -> PingResult { PingResult(ok: true, provider: .deepseek, model: "mock", latencyMs: 1, message: "OK") }
    }
}
