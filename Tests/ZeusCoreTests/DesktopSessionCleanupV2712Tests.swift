import ApplicationServices
import Foundation
import os
import Testing
@testable import ZeusBrain
import ZeusCore
@testable import ZeusDesktop

struct DesktopSessionCleanupV2712Tests {
    private func snapshot(_ apps: [RunningAppSnapshot], _ numbers: [UInt32]) -> DesktopWorkspaceSnapshot {
        .init(captureAvailable: true, runningApps: apps, windows: apps.flatMap { app in
            numbers.map { DesktopWindowSnapshot(windowNumber: UInt32(app.pid) * 10 + $0,
                ownerPID: app.pid, title: "Same title", bundleID: app.bundleID) }
        })
    }

    private func worked(titles: [String], in window: UInt32 = 1, numbers: [UInt32] = []) -> WorkedWindows {
        var windows = WorkedWindows()
        for title in titles { windows.note(WindowContextSnapshot(windowTitle: title, windowNumber: window)) }
        for number in numbers { windows.note(number: number) }
        return windows
    }

    /// Cmd+N, and the person's window came first: Zeus took number 2 for its own, and number 3 appeared later.
    @Test func aWindowThatMayBeThePersonsStaysOpen() {
        let app = RunningAppSnapshot(pid: 0, bundleID: "com.apple.Safari", appName: "Safari")
        func plan(_ numbers: [UInt32], worked: WorkedWindows) -> DesktopCleanupPlan {
            .build(before: snapshot([app], [1]), after: snapshot([app], numbers), observedBundleIDs: [app.bundleID],
                   observedAppNames: [], launchedAppNames: [], preserveBundleIDs: [], worked: worked)
        }
        let claimed = worked(titles: [], numbers: [2])
        let unsure = plan([1, 2, 3], worked: claimed)
        #expect(unsure.windowsToClose.isEmpty)
        #expect(unsure.skippedReasons == ["com.apple.Safari #2 may be the person's window"])
        #expect(plan([1, 2], worked: claimed).windowsToClose.map(\.windowNumber) == [2])
        #expect(plan([1, 2, 3], worked: worked(titles: [], numbers: [2, 3])).windowsToClose.count == 2)
    }

    @Test func onlyPagesZeusWorkedInAreClosed() {
        let old = ["Inbox", "Docs"]
        let both = old + ["Repair request", "Signed in"]
        #expect(browserPlan(old, both, workedIn: ["Repair request - Google Chrome - Dan"]).tabsToClose.map(\.title) == ["Repair request"])
        #expect(browserPlan(old, both, workedIn: []).tabsToClose.isEmpty)
        #expect(browserPlan(old, ["New window of the person"], newWindow: true, workedIn: []).windowsToClose.isEmpty)
    }

    private func browserPlan(_ old: [String], _ new: [String], captured: Bool = true,
                             newWindow: Bool = false, observed: Bool = true, openedURL: Bool = false,
                             protected: Bool = false, workedIn: [String]? = nil) -> DesktopCleanupPlan {
        let app = RunningAppSnapshot(pid: 8, bundleID: "com.apple.Safari", appName: "Safari")
        func workspace(_ titles: [String], number: UInt32, read: Bool) -> DesktopWorkspaceSnapshot {
            .init(captureAvailable: true, runningApps: [app],
                  windows: [.init(windowNumber: number, ownerPID: app.pid, title: "", bundleID: app.bundleID)],
                  browserTabs: titles.enumerated().map {
                      .init(windowNumber: number, ownerPID: app.pid, bundleID: app.bundleID, index: $0.offset, title: $0.element)
                  }, capturedTabWindowNumbers: read ? [number] : [])
        }
        return .build(before: workspace(old, number: 1, read: captured),
                      after: workspace(new, number: newWindow ? 2 : 1, read: true),
                      observedBundleIDs: observed ? [app.bundleID] : [], observedAppNames: [],
                      launchedAppNames: [], preserveBundleIDs: protected ? [app.bundleID] : [], openedURL: openedURL,
                      worked: worked(titles: workedIn ?? new, numbers: workedIn == nil ? [2] : []))
    }

    @Test func browserTabs() {
        let old = ["Inbox", "Docs"]
        let new = old + ["Search A", "Search B"]
        let plan = browserPlan(old, new)
        #expect(plan.tabsToClose.map(\.title) == ["Search B", "Search A"])
        #expect(plan.windowsToClose.isEmpty && plan.appsToTerminate.isEmpty)
        #expect(browserPlan(["GitHub", "GitHub"], ["GitHub", "GitHub", "GitHub"]).tabsToClose.map(\.index) == [2])
        let renamedLeft = browserPlan(old, ["Inbox (1)", "Docs", "Search"])
        #expect(renamedLeft.tabsToClose.isEmpty)
        #expect(renamedLeft.skippedReasons == ["com.apple.Safari #1 ambiguous tab changes"])
        let renamedRight = browserPlan(old, ["Inbox", "Search", "Docs (1)"])
        #expect(renamedRight.tabsToClose.isEmpty)
        #expect(renamedRight.skippedReasons == ["com.apple.Safari #1 ambiguous tab changes"])
        #expect(browserPlan(old, ["Search", " Inbox ", "Docs"]).tabsToClose.map(\.index) == [0])
        #expect(browserPlan(old, ["Search", "Docs"]).tabsToClose.isEmpty)
        #expect(browserPlan(old, ["Search"]).tabsToClose.isEmpty)
        #expect(browserPlan(old, new, captured: false).tabsToClose.isEmpty)
        #expect(browserPlan([], new).tabsToClose.isEmpty)
        #expect(browserPlan(old, new, observed: false).tabsToClose.isEmpty)
        #expect(browserPlan(old, new, observed: false, openedURL: true).tabsToClose == plan.tabsToClose)
        #expect(browserPlan(old, new, openedURL: true, protected: true).tabsToClose.isEmpty)
        let fresh = browserPlan(old, new, newWindow: true, observed: false, openedURL: true)
        #expect(fresh.windowsToClose.map(\.windowNumber) == [2])
        #expect(fresh.tabsToClose.isEmpty && fresh.appsToTerminate.isEmpty)
        let chromeMem = browserPlan(["Inbox", "Docs"], ["Inbox - High memory usage - 1.1 GB", "Docs", "Example Domain"])
        #expect(chromeMem.tabsToClose.map(\.title) == ["Example Domain"])
        let unreadableBaseline = browserPlan(["Inbox", ""], ["Inbox", "Docs", ""])
        #expect(unreadableBaseline.tabsToClose.isEmpty)
        #expect(unreadableBaseline.skippedReasons == ["com.apple.Safari #1 unreadable baseline tab title"])
        let newUntitled = browserPlan(["Inbox"], ["Inbox", ""])
        #expect(newUntitled.tabsToClose.isEmpty)
        #expect(newUntitled.skippedReasons == ["com.apple.Safari #1 untitled tab"])
    }

    @Test func windowTitleMatching() {
        let chrome = "Example Domain - Google Chrome - Dan"
        #expect(DesktopCleanupPlan.windowTitlesMatch(cgName: "Example Domain", axTitle: "Example Domain"))
        #expect(DesktopCleanupPlan.windowTitlesMatch(cgName: "Example Domain", axTitle: chrome))
        #expect(DesktopCleanupPlan.windowTitlesMatch(cgName: "  Docs\n", axTitle: "\nDocs — Brave "))
        #expect(DesktopCleanupPlan.windowTitlesMatch(cgName: "Docs", axTitle: "Docs – Microsoft Edge"))
        #expect(DesktopCleanupPlan.windowTitlesMatch(
            cgName: "796.99 | 804.48 | 808.55 | 799.…utures Trading | KuCoin Futures",
            axTitle: "796.99 | 804.48 | 808.55 | 799.50 | BTC Futures Trading | KuCoin Futures - Google Chrome - Dan"
        ))
        #expect(!DesktopCleanupPlan.windowTitlesMatch(cgName: "Inbox (19,980) - Gmail", axTitle: chrome))
        #expect(!DesktopCleanupPlan.windowTitlesMatch(cgName: "", axTitle: ""))
        #expect(!DesktopCleanupPlan.windowTitlesMatch(cgName: " \n", axTitle: chrome))
        #expect(!DesktopCleanupPlan.windowTitlesMatch(cgName: "Example Domain", axTitle: ""))
        #expect(!DesktopCleanupPlan.windowTitlesMatch(cgName: "a…b", axTitle: "alphabet b"))
        #expect(!DesktopCleanupPlan.windowTitlesMatch(cgName: "Example", axTitle: chrome))
    }

    @Test func tabReport() throws {
        let legacy = Data(#"{"closedWindows":[],"terminatedApps":[],"skippedReasons":[]}"#.utf8)
        let old = try JSONDecoder().decode(DesktopCleanupReport.self, from: legacy)
        #expect(old.closedTabs.isEmpty && !old.didMutateDesktop)
        #expect(old.summary == "Desktop cleanup closed 0 windows and terminated 0 apps.")
        let report = DesktopCleanupReport(closedTabs: ["Search"], skippedReasons: ["unresolved"])
        #expect(report.didMutateDesktop)
        #expect(report.summary == "Desktop cleanup closed 0 windows, 1 tabs and terminated 0 apps. Skipped unresolved")
        #expect(try JSONDecoder().decode(DesktopCleanupReport.self, from: JSONEncoder().encode(report)) == report)
    }

    @Test func planProtectsExistingAndUnrelatedApps() {
        let apps = ["Terminal", "TextEdit", "Safari", "Preview", "Music", "finder", "mail",
                    "Zeus", "T3"].enumerated().map { index, name in
            RunningAppSnapshot(pid: Int32(index + 1), bundleID: name == "Zeus" ? "dev.danslab.zeus" :
                name == "T3" ? "com.t3tools.t3code" : "com.apple." + name, appName: name)
        }
        let plan = DesktopCleanupPlan.build(before: snapshot(Array(apps.prefix(3)), [1]),
            after: snapshot(apps, [1, 2]), observedBundleIDs: Set(apps.dropFirst(5).map(\.bundleID)),
            observedAppNames: ["terminal", "TEXTEDIT", "Safari", "Music"], launchedAppNames: ["preview"],
            preserveBundleIDs: ["com.apple.mail"], worked: worked(titles: [], numbers: [12, 22, 32, 41, 42, 51, 61]))
        // 52 and 62 are in apps that were not running before, but Zeus did not work in them.
        #expect(plan.windowsToClose.map(\.windowNumber) == [12, 22, 32, 41, 42, 51, 61])
        // Music was started after baseline and observed, but NOT launched by Zeus -> never terminated.
        #expect(plan.appsToTerminate == [apps[3]])
    }

    @Test func protectsRelaunchedBundleAndReusedPID() {
        let old = RunningAppSnapshot(pid: 7, bundleID: "original", appName: "Original")
        let current = [RunningAppSnapshot(pid: 8, bundleID: "original", appName: "Original"),
                       RunningAppSnapshot(pid: 7, bundleID: "other", appName: "Other")]
        let before = snapshot([old], [1])
        let after = DesktopWorkspaceSnapshot(captureAvailable: true, runningApps: current,
            windows: current.map { .init(windowNumber: 71, ownerPID: $0.pid, title: "", bundleID: $0.bundleID) })
        let plan = DesktopCleanupPlan.build(before: before, after: after, observedBundleIDs: ["original", "other"],
                                            observedAppNames: [], launchedAppNames: [], preserveBundleIDs: [], worked: WorkedWindows())
        #expect(plan.windowsToClose.isEmpty)
        #expect(plan.appsToTerminate.isEmpty)
    }

    @Test func unavailableSnapshot() {
        let empty = NoOpDesktopCleanupManager().captureSnapshot()
        let live = snapshot([.init(pid: 1, bundleID: "test", appName: "Test")], [1])
        for (before, after) in [(empty, live), (live, empty)] {
            let plan = DesktopCleanupPlan.build(before: before, after: after, observedBundleIDs: ["test"],
                observedAppNames: [], launchedAppNames: [], preserveBundleIDs: [], worked: WorkedWindows())
            #expect(plan == DesktopCleanupPlan(windowsToClose: [], appsToTerminate: [],
                                               skippedReasons: ["window snapshot unavailable"]))
        }
    }

    @Test func openOnly() {
        for goal in ["Open Notes", "Launch Calculator", "Open https://example.com", "Please open Google Chrome"] {
            #expect(AgentSession.isOpenOnlyGoal(goal))
        }
        for goal in ["Open Notes and write a memo", "Launch Safari to search", "Open Mail, summarize it",
                     "Reconcile files", "Open https://example.com then summarize", "Open Terminal; run ls"] {
            #expect(!AgentSession.isOpenOnlyGoal(goal))
        }
    }

    @Test("Tidying up is skipped when the person wants the window left", arguments: [
        ("Open Calculator and compute 37 + 65. Leave the result 102 showing, then stop.", true),
        ("Please add 37 and 65 in Calculator, leaving the total on the screen when you finish.", true),
        ("Open Calculator and calculate 17 × 6. Leave the answer 102 on the display, then stop.", true),
        ("Keep the document open when you are done", true),
        ("Find the invoice and don’t close Preview", true),
        ("Read the invoice and tell me the total", false),
        ("Add 37 and 65 in Calculator and don't leave it open", false),
        ("Read the note and leave the file unchanged. Open Safari afterwards", false),
        ("Close everything, leave nothing open", false),
    ])
    func leavesWindowOpen(goal: String, expected: Bool) {
        #expect(AgentSession.asksToLeaveWindowOpen(goal) == expected)
    }

    @Test func persistence() throws {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        var config = try decoder.decode(ZeusConfig.self, from: Data("{}".utf8))
        #expect(config.autoCleanupOpenedWindows)
        config.autoCleanupOpenedWindows = false
        let restored = try decoder.decode(ZeusConfig.self, from: encoder.encode(config))
        #expect(!restored.autoCleanupOpenedWindows)
        var transcript = SessionTranscript(sessionID: "test", goal: "test", provider: .demo, model: "test",
                                            interactionMode: .act, reviewMode: .never)
        let legacy = try decoder.decode(SessionTranscript.self, from: encoder.encode(transcript))
        #expect(legacy.cleanupSummary == nil)
        transcript.cleanupSummary = "Closed one window"
        let decoded = try decoder.decode(SessionTranscript.self, from: encoder.encode(transcript))
        #expect(decoded == transcript)
    }

    @Test(arguments: ["completed", "stopped", "blocked", "failed", "ask", "guide", "dry", "disabled", "open", "url", "leave"])
    func lifecycle(_ scenario: String) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        var config = ZeusConfig()
        config.interactionMode = scenario == "guide" ? .guide : .act
        config.reviewMode = scenario == "dry" ? .dryRun : .never
        config.provider = .demo
        config.autoCleanupOpenedWindows = scenario != "disabled"
        config.fastCommandRoutingEnabled = false
        config.selfLearningEnabled = false
        config.useStreamingCommands = false
        config.enableVisualActionVerifier = false
        config.maxSteps = scenario == "stopped" ? 1 : 3
        config.speedProfile = .fastest
        let manager = CleanupSpy()
        let goal = scenario == "open" ? "Open Notes" :
            scenario == "leave" ? "Inspect this document and leave it open" :
            scenario == "completed" ? "Create a Mail draft" : "Inspect this document"
        let elements = scenario == "blocked" ? [UIElementSummary(elementID: 1, role: "AXButton", title: "Filter",
            frameX: 100, frameY: 100, frameWidth: 80, frameHeight: 30,
            normalizedCenterX: 140, normalizedCenterY: 115)] : []
        let session = AgentSession(goal: goal, config: config, planner: CleanupPlanner(scenario: scenario),
            capturer: SyntheticScreenCapture(), inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: dir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in
                AccessibilitySnapshot(windowContext: WindowContextSnapshot(frontmostAppName: "Mail",
                    frontmostBundleID: "com.apple.mail", windowTitle: "Inbox", focusedRole: "AXTextArea"), elements: elements)
            }, ocrProvider: { _, _ in [] }, sessionsDirectory: dir, screenLockChecker: { false },
            decision2Judge: scenario == "blocked" ? SafetyBlockedJudge() : nil,
            desktopCleanupManager: manager)
        async let result = session.run(autoDenyConfirmations: true)
        var completed = false
        for await event in session.events {
            if case .completed = event, scenario == "completed" {
                #expect(manager.calls == [["com.apple.mail"]])
                completed = true
            }
        }
        _ = await result
        let transcript = try #require(await session.lastTranscript)
        if scenario == "url" {
            #expect(manager.urls.withLock { $0 } == [true])
            #expect(transcript.cleanupSummary == "Desktop cleanup closed 0 windows, 1 tabs and terminated 0 apps.")
        } else if scenario == "leave" {
            #expect(manager.closable.withLock { $0 } == [[]])
        } else if ["completed", "stopped", "blocked", "failed"].contains(scenario) {
            #expect(transcript.outcome == scenario)
            #expect(completed == (scenario == "completed"))
            #expect(manager.calls.count == 1)
            #expect(manager.closable.withLock { $0 } == (["blocked", "failed"].contains(scenario) ? [[]] : [["com.apple.mail", "Mail"]]))
            #expect(transcript.cleanupSummary == manager.report.summary)
            #expect(transcript.steps.filter { $0.verdict == "cleanup" }.count == 1)
            #expect(transcript.steps.filter { $0.verdict == "executed" }.count == (["blocked", "failed"].contains(scenario) ? 0 : 1))
        } else {
            if scenario == "ask" { #expect(transcript.outcome == "asked_user") }
            #expect(manager.calls.isEmpty)
            #expect(transcript.cleanupSummary == nil)
        }
    }

    @Test func skipsCleanupWhenAnotherConcurrentLaneIsActive() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        var config = ZeusConfig()
        config.interactionMode = .act
        config.reviewMode = .never
        config.provider = .demo
        config.autoCleanupOpenedWindows = true
        config.fastCommandRoutingEnabled = false
        config.selfLearningEnabled = false
        config.useStreamingCommands = false
        config.enableVisualActionVerifier = false
        config.maxSteps = 3
        config.speedProfile = .fastest
        let arbiter = ConcurrentTaskArbiter(maxConcurrentLanes: 3)
        let acquiredOther = await arbiter.tryAcquireLane(id: "other-lane", targetApp: "com.apple.Notes")
        #expect(acquiredOther)
        let manager = CleanupSpy()
        let session = AgentSession(goal: "Inspect this document", config: config,
            planner: CleanupPlanner(scenario: "completed"),
            capturer: SyntheticScreenCapture(), inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: dir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in
                AccessibilitySnapshot(windowContext: WindowContextSnapshot(frontmostAppName: "Notes",
                    frontmostBundleID: "com.apple.Notes", windowTitle: "Note", focusedRole: "AXTextArea"), elements: [])
            }, ocrProvider: { _, _ in [] }, sessionsDirectory: dir, screenLockChecker: { false },
            taskArbiter: arbiter, desktopCleanupManager: manager)
        _ = await session.run(autoDenyConfirmations: true)
        let transcript = try #require(await session.lastTranscript)
        #expect(transcript.outcome == "completed")
        #expect(manager.calls.isEmpty)
        #expect(transcript.cleanupSummary?.contains("concurrent task lane active") == true)
        #expect(transcript.steps.filter { $0.verdict == "cleanup" }.count == 1)
        await arbiter.releaseLane(id: "other-lane")
    }

    @Test func axWindowDisambiguationHandlesOffScreenStackedWindows() {
        // Single candidate always resolves even if titles differ.
        #expect(DesktopCleanupPlan.selectUniqueAXMatchIndex(
            targetCGName: "Example Domain",
            candidateAXTitles: ["Different Title - Google Chrome - Dan"],
            onScreenOnly: true
        ) == 0)

        // Live Chrome onScreen case: off-screen Gmail window shares frame with on-screen Example Domain window.
        #expect(DesktopCleanupPlan.selectUniqueAXMatchIndex(
            targetCGName: "Example Domain",
            candidateAXTitles: [
                "Example Domain - Google Chrome - Dan",
                "Inbox (19,994) - semebitcoin@gmail.com - Gmail - Google Chrome - Dan",
            ],
            candidateMinimized: [false, false],
            onScreenOnly: true
        ) == 0)

        // Identical titles disambiguate via minimized state only in onScreenOnly mode.
        #expect(DesktopCleanupPlan.selectUniqueAXMatchIndex(
            targetCGName: "Fish Audio",
            candidateAXTitles: [
                "Fish Audio - Google Chrome - Dan",
                "Fish Audio - Google Chrome - Dan",
            ],
            candidateMinimized: [false, true],
            onScreenOnly: true
        ) == 0)
        #expect(DesktopCleanupPlan.selectUniqueAXMatchIndex(
            targetCGName: "Fish Audio",
            candidateAXTitles: [
                "Fish Audio - Google Chrome - Dan",
                "Fish Audio - Google Chrome - Dan",
            ],
            candidateMinimized: [false, true],
            onScreenOnly: false
        ) == nil)

        // Two identical non-minimized stacked AX windows stay ambiguous.
        #expect(DesktopCleanupPlan.selectUniqueAXMatchIndex(
            targetCGName: "Fish Audio",
            candidateAXTitles: [
                "Fish Audio - Google Chrome - Dan",
                "Fish Audio - Google Chrome - Dan",
            ],
            candidateMinimized: [false, false],
            onScreenOnly: true
        ) == nil)

        // Empty CG title with multiple non-minimized AX windows stays ambiguous.
        #expect(DesktopCleanupPlan.selectUniqueAXMatchIndex(
            targetCGName: "",
            candidateAXTitles: ["A - Google Chrome", "B - Google Chrome"],
            candidateMinimized: [false, false],
            onScreenOnly: true
        ) == nil)
    }

    @Test func openPanelCancelGuard() {
        #expect(DesktopCleanupPlan.canCancelOpenPanelWindow(
            buttonTitles: ["New Document", "Cancel", "Open"],
            hasCancelButton: true,
            isEdited: false
        ))
        #expect(DesktopCleanupPlan.canCancelOpenPanelWindow(
            buttonTitles: ["Cancel", "Choose File"],
            hasCancelButton: true,
            isEdited: false
        ))
        #expect(!DesktopCleanupPlan.canCancelOpenPanelWindow(
            buttonTitles: ["Cancel", "Save"],
            hasCancelButton: true,
            isEdited: false
        ))
        #expect(!DesktopCleanupPlan.canCancelOpenPanelWindow(
            buttonTitles: ["Delete", "Cancel", "Save"],
            hasCancelButton: true,
            isEdited: false
        ))
        #expect(!DesktopCleanupPlan.canCancelOpenPanelWindow(
            buttonTitles: ["Don't Save", "Cancel", "Save"],
            hasCancelButton: true,
            isEdited: false
        ))
        #expect(!DesktopCleanupPlan.canCancelOpenPanelWindow(
            buttonTitles: ["Don’t Save", "Cancel", "Open"],
            hasCancelButton: true,
            isEdited: false
        ))
        #expect(!DesktopCleanupPlan.canCancelOpenPanelWindow(
            buttonTitles: ["New Document", "Cancel", "Open"],
            hasCancelButton: true,
            isEdited: true
        ))
        #expect(!DesktopCleanupPlan.canCancelOpenPanelWindow(
            buttonTitles: ["New Document", "Open"],
            hasCancelButton: false,
            isEdited: false
        ))
        #expect(!DesktopCleanupPlan.canCancelOpenPanelWindow(
            buttonTitles: ["Cancel", "OK"],
            hasCancelButton: true,
            isEdited: false
        ))
    }

    @Test func untitledDocumentTitleDetection() {
        for title in ["Untitled", "Untitled 2", "Untitled 3.txt", "Untitled.rtf", "  untitled 12.rtfd  "] {
            #expect(DesktopCleanupPlan.isUntitledDocumentTitle(title))
        }
        for title in ["", "tip.txt", "reconciliation.csv", "Untitled Notes", "My Untitled", "Untitled.csv"] {
            #expect(!DesktopCleanupPlan.isUntitledDocumentTitle(title))
        }
    }

    @Test func emptyUntitledSaveSheetDiscardGuard() {
        let prompt = ["Do you want to keep this new document “Untitled 3”?"]
        let buttons = ["Delete", "Cancel", "Save"]
        #expect(DesktopCleanupPlan.canDiscardEmptyUntitledSaveSheet(
            windowTitle: "Untitled 3",
            textAreaValues: [""],
            documentByteSize: 0,
            sheetTexts: prompt,
            buttonTitles: buttons
        ))
        #expect(DesktopCleanupPlan.canDiscardEmptyUntitledSaveSheet(
            windowTitle: "Untitled",
            textAreaValues: [""],
            documentByteSize: nil,
            sheetTexts: prompt,
            buttonTitles: buttons
        ))
        #expect(!DesktopCleanupPlan.canDiscardEmptyUntitledSaveSheet(
            windowTitle: "Untitled 3",
            textAreaValues: [" "],
            documentByteSize: 0,
            sheetTexts: prompt,
            buttonTitles: buttons
        ))
        #expect(!DesktopCleanupPlan.canDiscardEmptyUntitledSaveSheet(
            windowTitle: "Untitled 3",
            textAreaValues: [],
            documentByteSize: 0,
            sheetTexts: prompt,
            buttonTitles: buttons
        ))
        #expect(!DesktopCleanupPlan.canDiscardEmptyUntitledSaveSheet(
            windowTitle: "Untitled 3",
            textAreaValues: [""],
            documentByteSize: 1,
            sheetTexts: prompt,
            buttonTitles: buttons
        ))
        #expect(!DesktopCleanupPlan.canDiscardEmptyUntitledSaveSheet(
            windowTitle: "Untitled 3",
            textAreaValues: [""],
            documentByteSize: -1,
            sheetTexts: prompt,
            buttonTitles: buttons
        ))
        #expect(!DesktopCleanupPlan.canDiscardEmptyUntitledSaveSheet(
            windowTitle: "tip.txt",
            textAreaValues: [""],
            documentByteSize: 0,
            sheetTexts: prompt,
            buttonTitles: buttons
        ))
        #expect(!DesktopCleanupPlan.canDiscardEmptyUntitledSaveSheet(
            windowTitle: "Untitled 3",
            textAreaValues: [""],
            documentByteSize: 0,
            sheetTexts: ["Save changes to this file?"],
            buttonTitles: buttons
        ))
        #expect(!DesktopCleanupPlan.canDiscardEmptyUntitledSaveSheet(
            windowTitle: "Untitled 3",
            textAreaValues: [""],
            documentByteSize: 0,
            sheetTexts: prompt,
            buttonTitles: ["Cancel", "Save"]
        ))
        #expect(!DesktopCleanupPlan.canDiscardEmptyUntitledSaveSheet(
            windowTitle: "Untitled 3",
            textAreaValues: [""],
            documentByteSize: 0,
            sheetTexts: prompt,
            buttonTitles: ["Delete", "Cancel", "Save", "Replace"]
        ))
        #expect(!DesktopCleanupPlan.canDiscardEmptyUntitledSaveSheet(
            windowTitle: "Untitled 3",
            textAreaValues: [""],
            documentByteSize: 0,
            sheetTexts: prompt,
            buttonTitles: ["Delete", "Cancel", "Save", "Overwrite"]
        ))
    }

    @Test func axAttributeAbsenceAndLeafErrorHelpers() {
        for absent in [AXError.noValue, .attributeUnsupported] {
            #expect(DesktopCleanupPlan.isConfirmedAbsentAXAttribute(absent))
            #expect(DesktopCleanupPlan.shouldTreatAXChildrenErrorAsLeaf(absent))
        }
        for failure in [AXError.cannotComplete, .failure, .invalidUIElement, .apiDisabled] {
            #expect(!DesktopCleanupPlan.isConfirmedAbsentAXAttribute(failure))
            #expect(!DesktopCleanupPlan.shouldTreatAXChildrenErrorAsLeaf(failure))
        }
    }

    @Test func sheetButtonIdentificationRejectsUnreadableOrUnlabeledButtons() {
        #expect(DesktopCleanupPlan.classifySheetButtonLabel(
            titleError: .success, title: " Delete ",
            descriptionError: .noValue, description: nil
        ) == "Delete")
        #expect(DesktopCleanupPlan.classifySheetButtonLabel(
            titleError: .noValue, title: nil,
            descriptionError: .success, description: "Cancel"
        ) == "Cancel")
        #expect(DesktopCleanupPlan.classifySheetButtonLabel(
            titleError: .noValue, title: nil,
            descriptionError: .attributeUnsupported, description: nil
        ) == nil)
        #expect(DesktopCleanupPlan.classifySheetButtonLabel(
            titleError: .success, title: "   ",
            descriptionError: .success, description: ""
        ) == nil)
        #expect(DesktopCleanupPlan.classifySheetButtonLabel(
            titleError: .cannotComplete, title: nil,
            descriptionError: .success, description: "Cancel"
        ) == nil)
        #expect(DesktopCleanupPlan.classifySheetButtonLabel(
            titleError: .success, title: "Delete",
            descriptionError: .cannotComplete, description: nil
        ) == nil)
    }
}

private struct CleanupSpy: DesktopCleanupManaging {
    private let recorded = OSAllocatedUnfairLock(initialState: [Set<String>]())
    var calls: [Set<String>] { recorded.withLock { $0 } }
    let urls = OSAllocatedUnfairLock(initialState: [Bool]())
    /// Every app the cleanup was allowed to touch, per call.
    let closable = OSAllocatedUnfairLock(initialState: [Set<String>]())
    let report = DesktopCleanupReport(closedWindows: ["Terminal #1"])
    func captureSnapshot() -> DesktopWorkspaceSnapshot {
        .init(captureAvailable: true, runningApps: [], windows: [])
    }
    func performCleanup(before: DesktopWorkspaceSnapshot, observedBundleIDs: Set<String>,
                        observedAppNames: Set<String>, launchedAppNames: Set<String>,
                        preserveBundleIDs: Set<String>, openedURL: Bool, worked: WorkedWindows) -> DesktopCleanupReport {
        urls.withLock { $0.append(openedURL) }
        closable.withLock { $0.append(observedBundleIDs.union(observedAppNames).union(launchedAppNames)) }
        recorded.withLock { $0.append(preserveBundleIDs) }
        return openedURL ? .init(closedTabs: ["Search"]) : report
    }
}

private struct SafetyBlockedJudge: Decision2Judging {
    func judgeStep(goal: String, elements: [UIElementSummary], windowContext: WindowContextSnapshot,
                   previousAction: String?, screenshotJPEG: Data?) async throws -> Decision2StepVerdict {
        throw Decision2Error.safetyBlocked
    }

    func classifySpeech(transcript: String, isRunning: Bool, hasPendingConfirmation: Bool) async throws -> Decision2SpeechVerdict {
        throw Decision2Error.unavailable("Unexpected speech")
    }
}

private struct CleanupPlanner: VisionPlannerClient {
    let scenario: String
    func ping() async throws -> PingResult { throw CancellationError() }
    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        if scenario == "failed" { throw AgentSessionError.providerRefused("policy") }
        let call: ToolCallPayload
        if scenario == "url" && request.step == 1 {
            call = .init(name: "open_url", argumentsJSON: #"{"url":"https://example.com"}"#)
        } else if scenario == "ask" {
            call = .init(name: "ask_user", argumentsJSON: #"{"question":"Which folder?"}"#)
        } else if request.step == 1 && ["completed", "stopped", "leave"].contains(scenario) {
            call = .init(name: "hotkey", argumentsJSON: #"{"keys":["cmd","n"]}"#)
        } else {
            call = .init(name: "done", argumentsJSON: #"{"summary":"Finished."}"#)
        }
        return PlannerResponse(toolCalls: [call], assistantText: nil, modelUsed: "demo", latencyMs: 1)
    }
}
