import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
import ZeusCore
@testable import ZeusDesktop

private struct ScriptedPlanner: VisionPlannerClient {
    let calls: [(name: String, arguments: String)]
    var onPlan: @Sendable (Int) -> Void = { _ in }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        onPlan(request.step)
        let call = request.step <= calls.count ? calls[request.step - 1] : (name: "done", arguments: #"{"summary":"Finished."}"#)
        return PlannerResponse(toolCalls: [ToolCallPayload(name: call.name, argumentsJSON: call.arguments)],
                               assistantText: nil, modelUsed: "mock", latencyMs: 1)
    }

    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .deepseek, model: "mock", latencyMs: 1, message: "OK")
    }
}

private struct OneTurnPlanner: VisionPlannerClient {
    let onPlan: @Sendable () -> Void

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        onPlan()
        return PlannerResponse(toolCalls: [
            ToolCallPayload(name: "open_url", argumentsJSON: #"{"url":"https://example.com"}"#),
            ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Finished."}"#),
        ], assistantText: nil, modelUsed: "mock", latencyMs: 1)
    }

    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .deepseek, model: "mock", latencyMs: 1, message: "OK")
    }
}

private final class ClosableApps: DesktopCleanupManaging, @unchecked Sendable {
    private let lock = NSLock()
    private var seen: Set<String> = []
    private var windows = WorkedWindows()
    var worked: WorkedWindows { lock.withLock { windows } }
    var bundleIDs: Set<String> { lock.withLock { seen } }

    func captureSnapshot() -> DesktopWorkspaceSnapshot { .init(captureAvailable: true, runningApps: [], windows: []) }
    func performCleanup(before: DesktopWorkspaceSnapshot, observedBundleIDs: Set<String>,
                        observedAppNames: Set<String>, launchedAppNames: Set<String>,
                        preserveBundleIDs: Set<String>, openedURL: Bool, worked: WorkedWindows) -> DesktopCleanupReport {
        lock.withLock { seen = observedBundleIDs; windows = worked }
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

    @Test func aNewWindowInAnotherAppGivesNoRightToThePersonsPage() {
        var pages = OwnPages(goal: "Open example.com", runningBrowsers: [chrome])
        pages.noteSent(.hotkey(keys: ["cmd", "n"]), in: WindowContextSnapshot(frontmostBundleID: "com.apple.TextEdit", windowNumber: 3))
        let theirs = WindowContextSnapshot(frontmostBundleID: chrome, focusedElementLabel: "Address and search bar", windowNumber: 1)
        pages.noteResult(theirs)
        #expect(pages.needsNewTab(for: "example.com", in: theirs))
    }

    @Test func aNewWindowInOneBrowserGivesNoRightToAPageInAnother() {
        let safari = "com.apple.Safari"
        var pages = OwnPages(goal: "Open example.com", runningBrowsers: [chrome, safari])
        pages.noteSent(.hotkey(keys: ["cmd", "n"]), in: WindowContextSnapshot(frontmostBundleID: chrome, windowNumber: 1))
        let theirs = WindowContextSnapshot(frontmostBundleID: safari, focusedElementLabel: "Smart search field", windowNumber: 2)
        #expect(pages.needsNewTab(for: "example.com", in: theirs))
        pages.noteResult(theirs)
        #expect(pages.needsNewTab(for: "example.com", in: theirs))
        // The window asked for is still recognised when it appears.
        let own = WindowContextSnapshot(frontmostBundleID: chrome, focusedElementLabel: "Address and search bar", windowNumber: 4)
        pages.noteResult(own)
        #expect(!pages.needsNewTab(for: "example.com", in: own))
    }

    @Test func workInAnotherAppEndsTheWaitForANewWindow() {
        let theirs = WindowContextSnapshot(frontmostBundleID: chrome, focusedElementLabel: "Address and search bar", windowNumber: 1)
        let notes = WindowContextSnapshot(frontmostBundleID: "com.apple.Notes", windowNumber: 9)
        func needsNewTab(after action: DesktopAction) -> Bool {
            var pages = OwnPages(goal: "Open example.com", runningBrowsers: [chrome])
            pages.noteSent(.hotkey(keys: ["cmd", "n"]), in: theirs)
            pages.noteSent(action, in: notes)
            return pages.needsNewTab(for: "example.com", in: theirs)
        }
        #expect(needsNewTab(after: .typeText(text: "Milk", submit: false)))
        #expect(!needsNewTab(after: .wait(seconds: 1)), "Waiting is not work in another app")
    }

    @Test func aPageOpenedJustBeforeTheEndIsKnown() async throws {
        let title = Mutex("Inbox")
        let worked = try await run([], planner: OneTurnPlanner { title.withLock { $0 = "Example Domain" } }, title: { title.withLock { $0 } }).worked
        #expect(worked.contains(DesktopBrowserTabSnapshot(windowNumber: 1, ownerPID: 7, bundleID: chrome, index: 0, title: "Example Domain")))
    }

    @Test func aWindowThePersonOpensMeanwhileStaysTheirs() async throws {
        let front = Mutex<UInt32>(1)
        let planner = ScriptedPlanner(calls: [chooseAddress, address, chooseAddress, address]) { step in
            // After the first address was typed, the person's new window comes to the front.
            if step == 3 { front.withLock { $0 = 2 } }
        }
        let result = try await run([], planner: planner, title: { front.withLock { $0 == 1 ? "Example Domain" : "Their page" } },
                                   window: { front.withLock { $0 } })
        #expect(result.operations.count { $0 == "hotkey(cmd+t)" } == 2, "Their page must not be typed over")
        #expect(result.worked.contains(number: 1))
        #expect(!result.worked.contains(number: 2))
    }

    /// The person's window is the first change Zeus sees after its own action.
    @Test func aWindowThatMayBeThePersonsIsNotClaimed() async throws {
        let click = (name: "left_click", arguments: #"{"x":100,"y":100}"#)
        let newWindow = (name: "hotkey", arguments: #"{"keys":["cmd","n"]}"#)
        func worked(after call: (name: String, arguments: String), visible: Set<UInt32>) async throws -> WorkedWindows {
            let front = Mutex<UInt32>(1)
            let planner = ScriptedPlanner(calls: [call]) { step in if step == 1 { front.withLock { $0 = 2 } } }
            return try await run([], owner: WindowOwner(bundleID: chrome, name: "Google Chrome", windowNumber: 1), planner: planner,
                                 title: { front.withLock { $0 == 1 ? "Example Domain" : "New window" } }, window: { front.withLock { $0 } }, visible: visible).worked
        }
        #expect(try await !worked(after: click, visible: [1, 2]).contains(number: 2))
        #expect(try await !worked(after: newWindow, visible: [1, 2, 3]).contains(number: 2), "Either of the two can be the person's")
        let openApp = (name: "open_app", arguments: #"{"name":"Google Chrome"}"#)
        #expect(try await !worked(after: openApp, visible: [1, 2, 3]).contains(number: 2))
        let behind = WindowOwner(bundleID: chrome, name: "Google Chrome", windowNumber: 5)
        #expect(try await !run([click], owner: behind).worked.contains(number: 5))
        #expect(try await worked(after: newWindow, visible: [1, 2]).contains(number: 2))
    }

    /// The person's window comes first and Zeus's own never appears, so only one new window is there.
    @Test(arguments: [(0.0, false), (3_600.0, true)])
    func aSingleNewWindowIsNotClaimedWhenThePersonPressedSomething(secondsSincePress: Double, isClaimed: Bool) async throws {
        let front = Mutex<UInt32>(1)
        let newWindow = (name: "hotkey", arguments: #"{"keys":["cmd","n"]}"#)
        let planner = ScriptedPlanner(calls: [newWindow]) { step in if step == 1 { front.withLock { $0 = 2 } } }
        let worked = try await run([], planner: planner, title: { front.withLock { $0 == 1 ? "Example Domain" : "New window" } },
                                   window: { front.withLock { $0 } }, visible: [1, 2], secondsSincePress: secondsSincePress).worked
        #expect(worked.contains(number: 2) == isClaimed)
    }

    @Test func aClickBelongsToTheAppItLandedOn() async throws {
        let click = (name: "left_click", arguments: #"{"x":100,"y":100}"#)
        let apps = try await run([click], owner: WindowOwner(bundleID: "com.apple.Preview", name: "Preview", windowNumber: 5)).closable
        #expect(apps == ["com.apple.Preview"])
    }

    private func run(_ calls: [(name: String, arguments: String)], goal: String = "Look up the price", running: Set<String> = ["com.google.Chrome"],
                     owner: WindowOwner? = nil, planner: (any VisionPlannerClient)? = nil,
                     title: @escaping @Sendable () -> String = { "Example Domain" },
                     window: @escaping @Sendable () -> UInt32 = { 1 }, visible: Set<UInt32> = [1], secondsSincePress: Double = .infinity) async throws -> (operations: [String], closable: Set<String>, worked: WorkedWindows) {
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
            goal: goal, config: config, planner: planner ?? ScriptedPlanner(calls: calls),
            capturer: SyntheticScreenCapture(), inputDriver: driver,
            auditLogger: AuditLogger(logURL: root.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in
                AccessibilitySnapshot(windowContext: WindowContextSnapshot(
                    frontmostAppName: "Google Chrome", frontmostBundleID: "com.google.Chrome", windowTitle: title(), frontmostPID: 7, windowNumber: window()), elements: [])
            }, ocrProvider: { _, _ in [] }, sessionsDirectory: root.appendingPathComponent("sessions"),
            runningBrowsersReader: { running }, windowOwnerReader: { _ in owner }, openWindowsReader: { [1] }, appWindowsReader: { _ in visible }, lastPressReader: { secondsSincePress },
            confirmationHandler: { _ in true }, screenLockChecker: { false }, keyboardFocusEnsurer: { _ in true },
            desktopCleanupManager: cleanup
        )
        _ = await session.run()
        return (await driver.recordedOperations, cleanup.bundleIDs, cleanup.worked)
    }
}
