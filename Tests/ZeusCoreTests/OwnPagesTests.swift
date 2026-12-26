import CoreGraphics
import Foundation
import Testing
@testable import ZeusBrain
import ZeusCore
@testable import ZeusDesktop

private struct ScriptedPlanner: VisionPlannerClient {
    let calls: [(name: String, arguments: String)]

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        let call = request.step <= calls.count ? calls[request.step - 1] : (name: "done", arguments: #"{"summary":"Finished."}"#)
        return PlannerResponse(toolCalls: [ToolCallPayload(name: call.name, argumentsJSON: call.arguments)],
                               assistantText: nil, modelUsed: "mock", latencyMs: 1)
    }

    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .deepseek, model: "mock", latencyMs: 1, message: "OK")
    }
}

private final class ClosableApps: DesktopCleanupManaging, @unchecked Sendable {
    private let lock = NSLock()
    private var seen: Set<String> = []
    var bundleIDs: Set<String> { lock.withLock { seen } }

    func captureSnapshot() -> DesktopWorkspaceSnapshot { .init(captureAvailable: true, runningApps: [], windows: []) }
    func performCleanup(before: DesktopWorkspaceSnapshot, observedBundleIDs: Set<String>,
                        observedAppNames: Set<String>, launchedAppNames: Set<String>,
                        preserveBundleIDs: Set<String>, openedURL: Bool, worked: WorkedWindows) -> DesktopCleanupReport {
        lock.withLock { seen = observedBundleIDs }
        return .init()
    }
}

@Suite("Zeus leaves the person's tabs and windows alone")
struct OwnPagesTests {
    private let chrome = "com.google.Chrome"
    private let address = (name: "type_text", arguments: #"{"text":"example.com","submit":true}"#)
    private let chooseAddress = (name: "hotkey", arguments: #"{"keys":["cmd","l"]}"#)

    @Test func anAddressGoesIntoANewTab() async throws {
        let sent = try await run([chooseAddress, address]).operations
        let newTab = try #require(sent.firstIndex { $0 == "hotkey(cmd+t)" })
        let typed = try #require(sent.firstIndex { $0.contains("example.com") })
        #expect(newTab < typed)
    }

    @Test func theSecondAddressStaysInZeusOwnTab() async throws {
        let sent = try await run([chooseAddress, address, chooseAddress, address]).operations
        #expect(sent.count { $0 == "hotkey(cmd+t)" } == 1)
    }

    @Test func noTabIsAddedWhenItIsNotNeeded() async throws {
        let newBrowser = try await run([chooseAddress, address], running: []).operations
        let thisTab = try await run([chooseAddress, address], goal: "Go to example.com in this tab").operations
        let ownTab = try await run([(name: "hotkey", arguments: #"{"keys":["cmd","t"]}"#), address]).operations
        #expect(!(newBrowser + thisTab).contains { $0 == "hotkey(cmd+t)" })
        #expect(ownTab.count { $0 == "hotkey(cmd+t)" } == 1)
    }

    @Test func textInAPageIsNotAnAddress() {
        let pages = OwnPages(goal: "Fill in the form", runningBrowsers: [chrome])
        #expect(!pages.needsNewTab(for: "Ana", in: WindowContextSnapshot(frontmostBundleID: chrome, focusedElementLabel: "Name")))
        #expect(pages.needsNewTab(for: "x.com", in: WindowContextSnapshot(frontmostBundleID: chrome, focusedElementLabel: "Address and search bar")))
    }

    @Test func aClickBelongsToTheAppItLandedOn() async throws {
        let click = (name: "left_click", arguments: #"{"x":100,"y":100}"#)
        let apps = try await run([click], owner: WindowOwner(bundleID: "com.apple.Preview", name: "Preview", windowNumber: 5)).closable
        #expect(apps == ["com.apple.Preview"])
    }

    private func run(_ calls: [(name: String, arguments: String)], goal: String = "Look up the price", running: Set<String> = ["com.google.Chrome"],
                     owner: WindowOwner? = nil) async throws -> (operations: [String], closable: Set<String>) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var config = ZeusConfig()
        config.interactionMode = .act
        config.reviewMode = .never
        config.selfLearningEnabled = false
        config.fastCommandRoutingEnabled = false
        config.maxSteps = 8
        let driver = DryRunInputDriver()
        let cleanup = ClosableApps()
        let session = AgentSession(
            goal: goal, config: config, planner: ScriptedPlanner(calls: calls),
            capturer: SyntheticScreenCapture(), inputDriver: driver,
            auditLogger: AuditLogger(logURL: root.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in
                AccessibilitySnapshot(windowContext: WindowContextSnapshot(
                    frontmostAppName: "Google Chrome", frontmostBundleID: "com.google.Chrome", frontmostPID: 7), elements: [])
            }, ocrProvider: { _, _ in [] }, sessionsDirectory: root.appendingPathComponent("sessions"),
            runningBrowsersReader: { running }, windowOwnerReader: { _ in owner },
            confirmationHandler: { _ in true }, screenLockChecker: { false }, keyboardFocusEnsurer: { _ in true },
            desktopCleanupManager: cleanup
        )
        _ = await session.run()
        return (await driver.recordedOperations, cleanup.bundleIDs)
    }
}
