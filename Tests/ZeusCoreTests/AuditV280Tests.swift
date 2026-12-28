import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop

/// The findings of the audit of 2.8.0, each with the case it describes.
@Suite("Audit of 2.8.0")
struct AuditV280Tests {
    // MARK: - Bookings (Z-01)

    static let booking = "Open example.test in the browser and book a table for 3 people on 12 January 2027 at 19:00. Tell me the confirmation number."

    @Test(arguments: ["Booked. Confirmation 94652. 12 January 2027 at 20:30, 3 people", "Booked. Confirmation 94652. 12 January 2027 at 19:00, 2 people",
                      "Booked. Confirmation 94652. 13 January 2027 at 19:00, 3 people"])
    func aBookingWithOtherDetailsIsNoSuccess(page: String) async throws {
        let run = try await ScriptedRun(goal: Self.booking, page: { _ in WindowText(texts: [page]) }).start([.done("Booked. Confirmation 94652.")])
        #expect(!run.succeeded)
        #expect(run.summary.contains("the person asked for"))
        #expect(run.hints.contains { $0.contains("This is not what was asked for") })
    }

    @Test func aRightBookingEndsAtOnce() async throws {
        let page = WindowText(texts: ["Booked", "Confirmation 94652", "12 January 2027", "7:00 PM", "Party of 3"])
        let run = try await ScriptedRun(goal: Self.booking, page: { _ in page }).start([.done("Booked. Confirmation 94652.")])
        #expect(run.succeeded)
        #expect(run.hints.count == 1)
        #expect(!run.summary.contains("check"))
    }

    @Test func whatThePageDoesNotShowIsSaid() async throws {
        let run = try await ScriptedRun(goal: Self.booking, page: { _ in WindowText(texts: ["Thank you", "Confirmation 94652"]) }).start([.done("Booked. Confirmation 94652.")])
        // Something was booked, but nobody can say what.
        #expect(!run.succeeded && run.outcome?.status == .unverified)
        #expect(run.summary.contains("The page does not show the time 19:00, the date 2027-01-12, the number of people 3"))
    }

    /// The quick judge sees buttons and fields only, so it must not declare a booking finished.
    @Test func theQuickJudgeDoesNotFinishABooking() async throws {
        let goal = "Open example.test in the browser and book a table for 3 people at 19:00."
        let shown = [element("Booked for 2 people at 20:30", role: "AXStaticText")]
        let run = try await ScriptedRun(goal: goal, elements: shown, judge: CompletingJudge()).start([.done("Booked.")])
        #expect(run.hints.count > 0)
        #expect(!run.succeeded)
        // A calculation still ends that way.
        let other = try await ScriptedRun(goal: "Press 5", app: "com.apple.calculator", elements: shown, judge: CompletingJudge()).start([.done("Pressed 5.")])
        #expect(other.succeeded && other.hints.isEmpty, "\(other)")
    }

    /// The booking that went wrong in a real run: the room was never chosen, but the form was sent.
    @Test func aFormIsComparedBeforeItIsSent() async throws {
        let room = Mutex("Small"), isRight = Mutex(false)
        let fields: @Sendable (Int) -> WindowText = { _ in WindowText(texts: isRight.withLock { $0 } ? ["Room booked"] : [], fields: ["Name: Ana Pop", "Room: \(room.withLock { $0 })", "People: 3"]) }
        let goal = "Open example.test in the browser and book the Garden room for Ana Pop, 3 people."
        let button = element("Book", role: "AXButton")
        // The page answers the press, not the check before it.
        let site = SlowDriver { isRight.withLock { $0 = true } }
        let run = try await ScriptedRun(goal: goal, elements: [button], page: fields, driver: site, onHint: { hint in
            if hint.contains("Not sent yet") { room.withLock { $0 = "Garden" } }
        }).start([.click, .click, .click, .done("Booked.")])
        #expect(run.hints.contains { $0.contains("Room: Small") && $0.contains("Garden room") })
        #expect(run.hints.contains { $0.contains("Room: Garden") })
        #expect(await site.pressed == 1, "Held back while the form was wrong, and once more to look at the correction")
        #expect(run.succeeded)
    }

    @Test func whichTasksAreOrders() {
        for goal in ["Book a table for 2", "Open the page and book the Garden room", "Please order 2 pizzas", "Go to the shop, buy a ticket"] {
            #expect(OrderCheck.applies(to: goal), "\(goal)")
        }
        for goal in ["Open the book list", "Sort the files in order to find the newest", "Write \"book a table\" in Notes", "Read the order and tell me the total"] {
            #expect(!OrderCheck.applies(to: goal), "\(goal)")
        }
    }

    @Test func offersAndOpeningHoursAreNoDetails() {
        let asked = OrderCheck.request(goal: Self.booking, corrections: [])
        #expect(OrderCheck.findings(asked: asked, shown: ["Up to 8 people", "Open from 9:00", "12 January 2027"]).allSatisfy { if case .unseen = $0 { true } else { false } })
        let corrected = OrderCheck.request(goal: Self.booking, corrections: ["make it 4 people"])
        #expect(corrected.counts["people"] == [4] && corrected.times == [19 * 60])
    }

    // MARK: - Calendar and Reminders (Z-02)

    static let event = #"Add a dentist appointment to my calendar: title "Dentist", on 12 January 2027 from 15:00 to 15:30."#

    @Test(arguments: ["Dentist. Starts on 12 January 2027 at 00:45 and ends at 01:15.", "Dentist. Starts on 13 January 2027 at 15:00 and ends at 15:30.",
                      "Dentist. Starts on 12 January 2027 at 15:00 and ends at 16:00."])
    func aWrongEntryIsNoSuccess(entry: String) async throws {
        let run = try await ScriptedRun(goal: Self.event, app: "com.apple.iCal", entries: [entry]).start([.type("Dentist"), .done("Added.")])
        #expect(!run.succeeded)
        #expect(run.hints.contains { $0.contains(entry) })
    }

    @Test func aRightEntryEndsAtOnce() async throws {
        let entries = ["Lunch. Starts on 12 January 2027 at 12:00 and ends at 13:00.", "Dentist. Starts on January 12, 2027 at 3:00 PM and ends at 3:30 PM."]
        let run = try await ScriptedRun(goal: Self.event, app: "com.apple.iCal", entries: entries).start([.type("Dentist"), .done("Added.")])
        #expect(run.succeeded)
        #expect(run.hints.count == 2)
        let reminder = try await ScriptedRun(goal: "Remind me to call the accountant on 4 January 2027 at 9:00", app: "com.apple.reminders",
                                     entries: ["Incomplete, ScriptedCall the accountant, 4 Jan 2027 at 09:00"]).start([.type("ScriptedCall the accountant"), .done("Set.")])
        #expect(reminder.succeeded && reminder.hints.count == 2)
    }

    /// Another app in front does not make a wrong entry right, nor save an open one.
    @Test func goingToAnotherAppDoesNotSkipTheCheck() async throws {
        let apps: @Sendable (Int) -> String = { $0 > 1 ? "com.apple.Notes" : "com.apple.iCal" }
        let wrong = try await ScriptedRun(goal: Self.event, appAtStep: apps, entries: ["Dentist. Starts on 12 January 2027 at 00:45 and ends at 01:15."])
            .start([.type("Dentist"), .done("Added.")])
        #expect(!wrong.succeeded)
        let open = try await ScriptedRun(goal: Self.event, appAtStep: apps, entries: ["Dentist. Starts on 12 January 2027 at 15:00 and ends at 15:30."], unsaved: true)
            .start([.type("Dentist"), .done("Added.")])
        #expect(!open.succeeded)
        #expect(open.summary.contains("not saved the event"))
    }

    @Test func anEntryOutOfSightIsMentioned() async throws {
        let run = try await ScriptedRun(goal: Self.event, app: "com.apple.iCal", entries: []).start([.type("Dentist"), .done("Added.")])
        #expect(!run.succeeded)
        #expect(run.hints.contains { $0.contains("not in sight in Calendar") })
        #expect(run.summary.contains("please check its date and time"))
    }

    @Test func requestsThatNameMoreThanOneTime() {
        func result(_ request: String, _ shown: String, corrections: [String] = []) -> SavedEntryCheck.Result {
            SavedEntryCheck.check(request: request, corrections: corrections, typed: ["Dentist"], shown: [shown], bundleID: "com.apple.iCal")
        }
        let four = "Dentist. Starts on 12 January 2027 at 16:00 and ends at 17:00."
        #expect(result("Move my dentist appointment from 15:00 to 16:00", four) == .right)
        #expect(result("Delete the dentist appointment at 15:00", four) == .nothingToCompare)
        #expect(result("Add the dentist an hour before 17:00", four) == .nothingToCompare)
        #expect(result("Add the dentist at 15:00", four, corrections: ["no, at 16:00"]) == .right)
    }

    // MARK: - Files after a later instruction (Z-03)

    @Test func aFileStaysWantedAfterAnUnrelatedInstruction() async throws {
        for (steering, succeeds) in [(nil, false), ("be quick please", false), ("don't write the file, just tell me the total", true)] as [(String?, Bool)] {
            let path = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)-total.txt").path
            let run = try await ScriptedRun(goal: "Add up the numbers and write \(path)", steer: steering).start([.wait, .done("The total is 42, written.")])
            #expect(run.succeeded == succeeds, "\(steering ?? "none")")
        }
    }

    @Test func whatTakesAFileBack() {
        for text in ["forget the file", "don't save it", "save it as other.csv", "call it totals.txt", "stop", "just tell me the total", "no csv please"] {
            #expect(AgentSession.steeringReplacesFiles([text]), "\(text)")
        }
        for text in ["be quick", "also add a total", "use TextEdit instead", "don't close the window", "the date is 4 May", "sort it by name"] {
            #expect(!AgentSession.steeringReplacesFiles([text]), "\(text)")
        }
    }

    // MARK: - Mail attachments (Z-04)

    static let mail = "Create a draft in Mail to ana@example.test with the subject \"Report\" and attach /tmp/report.csv. Do not send it."

    private func draft(_ attachments: [String]?) -> MailDraftFields {
        MailDraftFields(to: ["ana@example.test"], subject: "Report", attachments: attachments)
    }

    @Test func onlyWhatTheDraftHoldsCounts() async throws {
        // The chooser was opened, but no file was chosen.
        let opened = [ScriptedCall.keys(["cmd", "n"]), .type("Report"), .keys(["cmd", "shift", "a"]), .keys(["cmd", "s"]), .done("The draft is ready.")]
        for (attachments, succeeds) in [([], false), (["other.csv, 2 KB"], false), (["report.csv, 2 KB"], true), (nil, false)] as [([String]?, Bool)] {
            let run = try await ScriptedRun(goal: Self.mail, app: "com.apple.mail", draft: draft(attachments)).start(opened)
            #expect(run.succeeded == succeeds, "\(String(describing: attachments)): \(run.summary)")
        }
    }

    @Test func usingMailIsNotWritingADraft() async throws {
        let calls = [ScriptedCall.keys(["cmd", "1"]), .rightClick, .done("The draft is ready.")]
        let run = try await ScriptedRun(goal: "Create a draft in Mail to ana@example.test", app: "com.apple.mail").start(calls)
        #expect(!run.succeeded)
    }

    // MARK: - Marking on the screen (Z-05)

    @Test func aMarkOnTheScreenOnlyFinishesARequestToPoint() async throws {
        let pointed = try await ScriptedRun(goal: "Highlight the total").start([.annotate, .nothing])
        #expect(pointed.succeeded)
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)-report.txt").path
        let asked = try await ScriptedRun(goal: "Highlight the total and write \(path)").start([.annotate, .nothing])
        #expect(!asked.succeeded)
        #expect(!AgentSession.goalAsksOnlyToPoint("Rename the files"))
    }

    // MARK: - The same click again and again (Z-06)

    @Test func repeatedClicksOnAMovingScreenGetHelp() async throws {
        let button = element("Next", role: "AXButton")
        let calls = [ScriptedCall](repeating: .click, count: 6) + [.done("Done.")]
        let stuck = try await ScriptedRun(goal: "Go to the next page", elements: [button], movingScreen: true, escalates: true).start(calls)
        #expect(stuck.hints.contains { $0.contains("Stuck-loop detected") })
        #expect(stuck.escalations == 1)
    }

    @Test func aClickThatChangesSomethingIsNotStuck() {
        var clicks = StuckLoopDetector()
        let click = ExecutedMutatingRecord(action: .click(target: .point(PointSpec(x: 5, y: 5)), button: .left, clicks: 1), resolvedPoint: CGPoint(x: 5, y: 5))
        clicks.observeStep(frameChanged: false, hasPreviousFrame: false, content: 0)
        for value in 1...8 {
            clicks.recordExecuted(click)
            clicks.observeStep(frameChanged: true, hasPreviousFrame: true, content: value)
        }
        #expect(!clicks.isStuck)
        for _ in 1...4 {
            clicks.recordExecuted(click)
            clicks.observeStep(frameChanged: true, hasPreviousFrame: true, content: 8)
            // Waiting in between is no progress.
            clicks.observeStep(frameChanged: true, hasPreviousFrame: true, content: 8)
        }
        #expect(clicks.isStuck && clicks.repeatCount == 4)
        #expect(clicks.recoveryHint != nil)
        clicks.recordExecuted(ExecutedMutatingRecord(action: .openApp(name: "Notes"), resolvedPoint: nil))
        clicks.observeStep(frameChanged: true, hasPreviousFrame: true, content: 8)
        #expect(!clicks.isStuck)
    }

    // MARK: - Protected windows (Z-07)

    @Test(arguments: ["How to manage passwords - Google Chrome", "Incognito mode explained", "What is a private window? - Mozilla Firefox",
                      "Best authenticator apps of 2026 – The Times", "Private browsing: what it hides", "Is InPrivate really private? - Microsoft Edge"])
    func aPageAboutPrivacyIsNotPrivate(title: String) {
        #expect(!SafetyGate.isProtectedWindow(WindowContextSnapshot(frontmostAppName: "Google Chrome", frontmostBundleID: "com.google.Chrome", windowTitle: title)))
    }

    @Test(arguments: ["New Incognito tab - Google Chrome (Incognito)", "Bank - Google Chrome (Incognito)", "Bank — Mozilla Firefox Private Browsing",
                      "Bank — Mozilla Firefox (Private Browsing)", "New InPrivate tab - Microsoft Edge", "[InPrivate] Bank - Microsoft Edge",
                      "Private Browsing", "Bank - Brave (Private)", "Bitwarden Web Vault - Google Chrome", "Passwords.xlsx - Google Sheets", "1Password"])
    func aPrivateWindowStaysProtected(title: String) {
        #expect(SafetyGate.isProtectedWindow(WindowContextSnapshot(frontmostAppName: "Google Chrome", frontmostBundleID: "com.google.Chrome", windowTitle: title)))
    }

    @Test func aVaultAppIsKnownByItself() {
        for app in ["Bitwarden", "KeePassXC", "Keychain Access", "Passwords"] {
            #expect(SafetyGate.isVaultWindow(windowTitle: "Untitled", appName: app))
        }
    }

    // MARK: - The last look before a click (Z-09)

    @Test func aControlThatChangesOnTheWayThereIsNotClicked() async throws {
        let label = Mutex("Next")
        let driver = SlowDriver { label.withLock { $0 = "Delete account" } }
        let button = element("Next", role: "AXButton")
        _ = try await ScriptedRun(goal: "Go to the next page", elements: [button], driver: driver, hit: { _ in label.withLock { $0 } }).start([.click, .done("Done.")])
        #expect(await driver.pressed == 0)
        let steady = SlowDriver {}
        _ = try await ScriptedRun(goal: "Go to the next page", elements: [button], driver: steady, hit: { _ in "Next" }).start([.click, .done("Done.")])
        #expect(await steady.pressed == 1)
    }

    // MARK: - Addresses (Z-11)

    @Test func switchingFallbackAndEscalationUseTheSameAddress() throws {
        var config = ZeusConfig()
        config.provider = .lmstudio
        config.model = "theirs"
        config.customBaseURL = "http://studio.test:9/v1/"
        config = config.using(.ollama, model: "mine")
        config.customBaseURL = "http://ollama.test:9/v1"
        config.escalateModelOnStuck = true
        config.fallbackChain = [ModelFallbackTarget(provider: .lmstudio, model: "theirs")]
        let keychain = KeychainStore(service: "dev.danslab.zeus.tests-\(UUID().uuidString)")
        let escalated = try #require(ProviderFactory.buildEscalatedClient(from: config, keychain: keychain)?.client as? OpenAICompatibleClient)
        #expect(escalated.baseURL == "http://studio.test:9/v1")
        #expect(config.using(.lmstudio).resolvedBaseURL() == escalated.baseURL)
        #expect(config.resolvedBaseURL(for: .lmstudio) == escalated.baseURL)
        #expect(config.resolvedBaseURL(for: .ollama) == "http://ollama.test:9/v1")
        #expect(config.resolvedBaseURL(for: .deepseek) == ProviderKind.deepseek.defaultBaseURL)
    }

    // MARK: - Windows of the person (Z-12)

    @Test func aWindowThePersonOpensInANewAppStays() {
        let app = RunningAppSnapshot(pid: 5, bundleID: "com.example.editor", appName: "Editor")
        func window(_ number: UInt32) -> DesktopWindowSnapshot { DesktopWindowSnapshot(windowNumber: number, ownerPID: 5, title: "\(number)", bundleID: app.bundleID) }
        func plan(_ numbers: [UInt32]) -> DesktopCleanupPlan {
            var worked = WorkedWindows()
            worked.note(number: 1)
            return DesktopCleanupPlan.build(
                before: DesktopWorkspaceSnapshot(captureAvailable: true, runningApps: [], windows: []),
                after: DesktopWorkspaceSnapshot(captureAvailable: true, runningApps: [app], windows: numbers.map(window)),
                observedBundleIDs: [app.bundleID], observedAppNames: [], launchedAppNames: ["editor"], preserveBundleIDs: [], worked: worked)
        }
        #expect(plan([1]).windowsToClose.map(\.windowNumber) == [1])
        #expect(plan([1]).appsToTerminate == [app])
        #expect(plan([1, 2]).windowsToClose.map(\.windowNumber) == [1])
        #expect(plan([1, 2]).appsToTerminate.isEmpty)
        #expect(plan([1, 2]).skippedReasons.count == 1)
    }

    // MARK: - A helper that never ends (Z-13)

    @Test(.timeLimit(.minutes(1))) func aHelperThatHangsIsEndedInTime() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func script(_ name: String, _ body: String) throws -> String {
            let file = folder.appendingPathComponent(name)
            try Data("#!/bin/sh\n\(body)\n".utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
            return file.path
        }
        // It ignores a polite request to end.
        let hanging = try script("hanging", "trap '' TERM\nwhile :; do sleep 0.05; done")
        let pool = WarmCodexAppServerPool()
        func ask(_ path: String) async -> Bool {
            await pool.runTurn(binaryPath: path, model: "m", systemPrompt: "", userText: "", imageDataURL: nil, timeoutSeconds: 1, onDelta: { _ in }) != nil
        }
        let start = ContinuousClock.now
        #expect(await !ask(hanging))
        // The next request is not kept waiting by the first one.
        #expect(await !ask(hanging))
        #expect(ContinuousClock.now - start < .seconds(20))
        #expect(await ProcessList.waitUntilGone(hanging))

        let cancelled = Task { await WarmCodexAppServerPool.run(hanging, [], until: Date().addingTimeInterval(30)) }
        try await Task.sleep(for: .milliseconds(200))
        let cancelledAt = ContinuousClock.now
        cancelled.cancel()
        #expect(await cancelled.value == nil)
        #expect(ContinuousClock.now - cancelledAt < .seconds(20))
        #expect(await WarmCodexAppServerPool.run(try script("quick", "echo fine"), [], until: Date().addingTimeInterval(20)) == "fine\n")
    }
}

// MARK: - A session with a scripted planner

private func element(_ title: String, role: String) -> UIElementSummary {
    UIElementSummary(elementID: 1, role: role, title: title, frameX: 100, frameY: 100, frameWidth: 80, frameHeight: 24, normalizedCenterX: 70, normalizedCenterY: 100)
}
