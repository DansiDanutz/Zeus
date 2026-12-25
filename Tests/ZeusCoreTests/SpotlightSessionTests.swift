import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
import ZeusCore
import ZeusDesktop

/// A Spotlight that stays open when it is clicked, as its own search field does.
private final class SpotlightDriver: DesktopInputDriver {
    private let isOpen = Mutex(false)
    let typed = Mutex([String]())

    var spotlightHasKeys: Bool { isOpen.withLock { $0 } }

    func hotkey(_ keys: [String]) async throws { isOpen.withLock { $0 = keys == ["cmd", "space"] } }
    func typeText(_ text: String, submit: Bool) async throws { typed.withLock { $0.append(text) } }
    func move(to point: CGPoint) async throws {}
    func click(at point: CGPoint, button: MouseButton, clicks: Int) async throws {}
    func holdMouse(button: MouseButton) async throws {}
    func releaseMouse(button: MouseButton) async throws {}
    func drag(from start: CGPoint, to end: CGPoint) async throws {}
    func scroll(at point: CGPoint?, deltaX: Double, deltaY: Double) async throws {}
    func openApp(_ name: String) async throws {}
    func openURL(_ urlString: String) async throws {}
}

private struct SpotlightPlanner: VisionPlannerClient {
    static let calls: [ToolCallPayload] = [
        .init(name: "hotkey", argumentsJSON: #"{"keys":["cmd","space"]}"#),
        .init(name: "double_click", argumentsJSON: #"{"target":{"x":500,"y":300}}"#),
        .init(name: "type_text", argumentsJSON: #"{"text":"quarterly report","submit":false}"#),
        .init(name: "done", argumentsJSON: #"{"summary":"Finished"}"#),
    ]

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        let call = Self.calls[min(request.step, Self.calls.count) - 1]
        return PlannerResponse(toolCalls: [call], assistantText: nil, modelUsed: "mock", latencyMs: 1)
    }

    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .deepseek, model: "mock", latencyMs: 1, message: "OK")
    }
}

@Suite
struct SpotlightSessionTests {
    @Test("After a click in Spotlight's field, a query is still never written into the app beneath it")
    func backgroundTypingStaysOutOfTheAppBeneath() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var config = ZeusConfig()
        config.interactionMode = .act
        config.reviewMode = .never
        config.selfLearningEnabled = false
        config.preferBackgroundAXClicks = true
        let driver = SpotlightDriver()
        let writtenBeneath = Mutex([String]())
        let session = AgentSession(
            goal: "Search for the quarterly report", config: config, planner: SpotlightPlanner(),
            capturer: SyntheticScreenCapture(), inputDriver: driver,
            auditLogger: AuditLogger(logURL: root.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in
                AccessibilitySnapshot(windowContext: WindowContextSnapshot(
                    frontmostAppName: "TextEdit", frontmostBundleID: "com.apple.TextEdit", frontmostPID: 7), elements: [])
            }, ocrProvider: { _, _ in [] }, sessionsDirectory: root.appendingPathComponent("sessions"),
            backgroundPressProvider: { _, _ in false },
            backgroundTypeProvider: { text, _, _ in writtenBeneath.withLock { $0.append(text) }; return true },
            confirmationHandler: { _ in true }, screenLockChecker: { false }, keyboardFocusEnsurer: { _ in true }
        )
        async let result = session.run()
        for await event in session.events {
            if case .paused = event { await session.resume() }
        }
        _ = try await result.get()
        #expect(driver.typed.withLock { $0 } == ["quarterly report"])
        #expect(writtenBeneath.withLock { $0 }.isEmpty)
    }
}
