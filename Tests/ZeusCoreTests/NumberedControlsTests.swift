import Foundation
import Testing
@testable import ZeusBrain
import ZeusCore
import ZeusDesktop

@Suite("A control can be chosen by its number")
struct NumberedControlsTests {
    private func button(_ title: String, x: Double, y: Double = 100) -> UIElementSummary {
        UIElementSummary(elementID: 0, role: "AXButton", title: title, frameX: x, frameY: y, frameWidth: 80, frameHeight: 24,
                         normalizedCenterX: 500, normalizedCenterY: 500)
    }

    private func window(_ elements: [UIElementSummary], number: UInt32 = 1) -> AccessibilitySnapshot {
        AccessibilitySnapshot(windowContext: WindowContextSnapshot(frontmostAppName: "App", frontmostBundleID: "app", frontmostPID: 7, windowNumber: number),
                              elements: elements)
    }

    @Test(arguments: [("show numbers", NumberedControls.Command.show), ("Hey Zeus, show numbers please.", .show), ("hide numbers", .hide),
                      ("click 2", .pick(2)), ("Click number two.", .pick(2)), ("press button 12", .pick(12))])
    func commands(goal: String, command: NumberedControls.Command) {
        #expect(NumberedControls.command(in: goal) == command)
    }

    @Test(arguments: ["click Save", "show numbers in Excel", "click 2 and then 3", "press 100", "numbers"])
    func otherRequestsAreNotNumberCommands(goal: String) {
        #expect(NumberedControls.command(in: goal) == nil)
    }

    @Test func onlyNamedControlsWithRoomForABadge() {
        let chosen = NumberedControls.choose(from: [button("Back", x: 0), button("", x: 100), button("On top of Back", x: 10), button("Save", x: 200)])
        #expect(chosen.map(\.title) == ["Back", "Save"])
        #expect(NumberedControls.choose(from: (0..<60).map { button("B\($0)", x: Double($0) * 40) }).count == 48)
    }

    @Test func theNumberLeadsToItsControlOnce() {
        let numbers = NumberedControls()
        let screen = window([button("Back", x: 0), button("Save", x: 200)])
        #expect(numbers.show(screen).map(\.stepNumber) == [1, 2])
        #expect(numbers.areShown())
        #expect(numbers.take(2, from: screen)?.control.title == "Save")
        #expect(numbers.take(2, from: screen) == nil)
    }

    @Test func aChangedScreenOrAnOldListPressesNothing() {
        let now = ContinuousClock.now
        let screen = window([button("Back", x: 0), button("Save", x: 200)])
        func taken(_ number: Int, from later: AccessibilitySnapshot, after seconds: Int = 1) -> NumberedControls.Choice? {
            let numbers = NumberedControls()
            _ = numbers.show(screen, now: now)
            return numbers.take(number, from: later, now: now + .seconds(seconds))
        }
        #expect(taken(2, from: window([button("Back", x: 0), button("Save", x: 300)])) == nil)
        #expect(taken(2, from: window([button("Back", x: 0), button("Delete", x: 200)])) == nil)
        #expect(taken(2, from: window([button("Back", x: 0), button("Save", x: 200)], number: 2)) == nil)
        #expect(taken(3, from: screen) == nil)
        #expect(taken(0, from: screen) == nil)
        #expect(taken(2, from: screen, after: 21) == nil)
        #expect(taken(2, from: screen)?.control.title == "Save")
    }

    @Test func everyNumberStaysVisibleAndDrawingsKeepTheirLimit() {
        let numbers = (1...48).map { ScreenAnnotation(style: .step, logicalX: 0, logicalY: 0, stepNumber: $0, label: "", ttlSeconds: 20) }
        let drawings = (1...13).map { ScreenAnnotation(style: .step, logicalX: 0, logicalY: 0, stepNumber: $0, label: "Step", ttlSeconds: 20) }
        #expect(ScreenAnnotation.overflow(in: numbers).isEmpty)
        #expect(ScreenAnnotation.overflow(in: numbers + drawings) == [drawings[0].id])
        #expect(ScreenAnnotation.overflow(in: numbers + [ScreenAnnotation(style: .step, logicalX: 0, logicalY: 0, stepNumber: 1, label: "", ttlSeconds: 20)]) == [numbers[0].id])
    }

    @Test func showingAndClickingNeedNoAI() async throws {
        let numbers = NumberedControls()
        let screen = window([button("Back", x: 0), button("Save", x: 200)])
        let shown = try await run("show numbers", numbers: numbers, screen: screen)
        #expect(shown.badges == 2)
        #expect(shown.plannerCalls == 0)
        #expect(shown.operations.isEmpty)
        let clicked = try await run("click 2", numbers: numbers, screen: screen)
        #expect(clicked.plannerCalls == 0)
        #expect(clicked.summary == "Pressed number 2, “Save”.")
        #expect(clicked.operations.count == 1)
        #expect(clicked.operations.first?.contains("click") == true)
    }

    @Test func aNumberThatIsGoneIsExplainedAndNothingIsPressed() async throws {
        let numbers = NumberedControls()
        _ = numbers.show(window([button("Save", x: 200)]))
        let result = try await run("click 1", numbers: numbers, screen: window([button("Delete", x: 200)]))
        #expect(result.operations.isEmpty)
        #expect(result.plannerCalls == 0)
        #expect(result.summary.contains("show numbers"))
    }

    @Test func aWindowThatChangesWhileZeusLooksIsNotClicked() async throws {
        let numbers = NumberedControls()
        let screen = window([button("Save", x: 200)]), changed = window([button("Delete", x: 200)])
        _ = numbers.show(screen)
        let calls = LockedCount()
        let result = try await run("click 1", numbers: numbers) { calls.add(); return calls.value == 1 ? screen : changed }
        #expect(calls.value > 1)
        #expect(result.operations.isEmpty)
        #expect(result.summary.contains("show numbers"))
    }

    private final class Planner: VisionPlannerClient {
        let calls = LockedCount()
        func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
            calls.add()
            return PlannerResponse(toolCalls: [ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Done."}"#)], assistantText: nil, modelUsed: "mock", latencyMs: 1)
        }
        func ping() async throws -> PingResult { PingResult(ok: true, provider: .deepseek, model: "mock", latencyMs: 1, message: "OK") }
    }

    private final class LockedCount: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func add() { lock.withLock { count += 1 } }
    }

    private func run(_ goal: String, numbers: NumberedControls, screen: AccessibilitySnapshot) async throws
        -> (summary: String, badges: Int, plannerCalls: Int, operations: [String]) {
        try await run(goal, numbers: numbers) { screen }
    }

    private func run(_ goal: String, numbers: NumberedControls, read: @escaping @Sendable () -> AccessibilitySnapshot) async throws
        -> (summary: String, badges: Int, plannerCalls: Int, operations: [String]) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var config = ZeusConfig()
        config.interactionMode = .act
        config.reviewMode = .never
        config.selfLearningEnabled = false
        config.maxSteps = 4
        let driver = DryRunInputDriver()
        let planner = Planner()
        let session = AgentSession(
            goal: goal, config: config, planner: planner, capturer: SyntheticScreenCapture(), inputDriver: driver,
            auditLogger: AuditLogger(logURL: root.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in read() }, ocrProvider: { _, _ in [] }, sessionsDirectory: root.appendingPathComponent("sessions"),
            numberedControls: numbers,
            confirmationHandler: { _ in true }, screenLockChecker: { false }, keyboardFocusEnsurer: { _ in true }
        )
        async let outcome = session.run()
        var badges = 0
        for await event in session.events { if case .annotated = event { badges += 1 } }
        let summary = switch await outcome {
        case let .success(text): text
        case let .failure(error): error.localizedDescription
        }
        return (summary, badges, planner.calls.value, await driver.recordedOperations)
    }
}
