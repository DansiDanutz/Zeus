import CoreGraphics
import Foundation
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop
@testable import ZeusMCP

/// The findings of the third audit, of the released 2.8.0.
@Suite("Third audit of 2.8.0")
struct ThirdAuditV280Tests {
    private static let vault = WindowContextSnapshot(frontmostAppName: "1Password", windowTitle: "All items")

    // MARK: - Pasting into a password field (R-01)

    @Test func pasteAsksBeforeAPasswordField() async throws {
        for (role, allows) in [("AXSecureTextField", false), ("AXSecureTextField", true), ("AXTextField", false)] {
            var run = ScriptedRun(goal: "paste")
            run.usesShortcuts = true
            run.reviewMode = .safe
            run.focusedRole = role
            run.allows = allows
            let outcome = try await run.start([.done("Done.")])
            let isSent = allows || role == "AXTextField"
            #expect(outcome.succeeded == isSent && outcome.operations.isEmpty == !isSent, "\(role), \(allows): \(outcome)")
        }
        for keys in [["cmd", "v"], ["shift", "command", "V"], ["cmd", "opt", "shift", "v"]] {
            #expect(SafetyGate.classifyRisk(action: .hotkey(keys: keys), context: WindowContextSnapshot(focusedRole: "AXSecureTextField")) == .destructive)
        }
        #expect(SafetyGate.classifyRisk(action: .hotkey(keys: ["cmd", "c"]), context: WindowContextSnapshot(focusedRole: "AXSecureTextField")) == .low)
    }

    @Test func aClickAndAPasteInOneAnswerStillWork() async throws {
        let field = UIElementSummary(elementID: 1, role: "AXTextField", title: "Name", frameX: 300, frameY: 300, frameWidth: 100, frameHeight: 20, normalizedCenterX: 350, normalizedCenterY: 310)
        let run = try await ScriptedRun(goal: "Put it in the field", elements: [field]).start([.turn([.click, .keys(["cmd", "v"])]), .done("Done.")])
        #expect(run.succeeded && run.operations.contains { $0.contains("cmd") }, "\(run)")
    }

    // MARK: - Screenshots over every route (R-02)

    @Test(arguments: [true, false])
    func noRouteTakesAScreenshotOfAProtectedWindow(isProtected: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let shown = isProtected ? Self.vault : WindowContextSnapshot(frontmostAppName: "Notes", windowTitle: "All items")
        let audit = AuditLogger(logURL: folder.appendingPathComponent("audit.jsonl"))

        let remoteDriver = DryRunInputDriver()
        let remote = RemoteDesktopInputDriver(driver: remoteDriver, contextProvider: { WindowContextSnapshot(frontmostAppName: "Notes", frontmostBundleID: "com.apple.Notes") },
                                              actionLabelProvider: { _ in nil }, windowsInSight: { [shown] }, reviewMode: .never, auditLogger: audit)
        #expect(await remote.handle(RemoteInputEvent(kind: .key, key: "cmd+shift+3")) == !isProtected)
        #expect(await remoteDriver.recordedOperations.isEmpty == isProtected)

        // The Mac's real front window decides whether the rest of the checks pass, so only the refusal is looked at.
        let store = ConfigStore(configURL: folder.appendingPathComponent("config.json"))
        var config = ZeusConfig()
        config.interactionMode = .act
        config.reviewMode = .never
        try store.save(config)
        let mcpDriver = DryRunInputDriver()
        let server = MCPServer(configStore: store, inputDriver: mcpDriver, auditLogger: audit, learningStore: SelfLearningStore(memoryURL: folder.appendingPathComponent("memory.json")),
                               screenLockChecker: { false }, windowsInSight: { [shown] })
        let answer = await server.handleLine(#"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"zeus_hotkey","arguments":{"keys":["ctrl","shift","cmd","3"]}}}"#)
        if isProtected {
            #expect(await mcpDriver.recordedOperations.isEmpty)
        } else {
            #expect(answer?.contains("screenshot would show") == false)
        }
    }

    @Test func whichKeysShowAProtectedWindow() {
        func isShown(_ keys: [String], _ windows: [WindowContextSnapshot]) -> Bool {
            WindowOwner.screenshotShowsProtected(.hotkey(keys: keys), blackoutBundleIDs: ["com.example.bank"], incognitoShieldEnabled: true, windows: { windows })
        }
        #expect(isShown(["cmd", "shift", "4"], [WindowContextSnapshot(), Self.vault]))
        #expect(isShown(["cmd", "shift", "5"], [WindowContextSnapshot(frontmostBundleID: "com.example.bank")]))
        #expect(!isShown(["cmd", "shift", "t"], [Self.vault]) && !isShown(["cmd", "shift", "3"], []))
    }

    // MARK: - Dates in forms (R-03)

    @Test func aDateFieldShowsTheDayOfThePerson() throws {
        let east = try #require(TimeZone(secondsFromGMT: 7200))
        let midnight = try #require(ISO8601DateFormatter().date(from: "2027-01-11T22:00:00Z"))
        #expect(RowLabel.fieldValue(midnight, role: "AXDateTimeArea", timeZone: east) == "2027-01-12")
        let evening = RequestedDetails(RowLabel.fieldValue(midnight.addingTimeInterval(19 * 3600), role: "AXDateTimeArea", timeZone: east))
        #expect(evening.times == [19 * 60] && evening.days.map(\.day) == [12])
        #expect(RowLabel.fieldValue(1, role: "AXCheckBox") == "on" && RowLabel.fieldValue(nil, role: "AXRadioButton") == "off")
        #expect(RowLabel.fieldValue("Ana", role: "AXTextField") == "Ana" && RowLabel.fieldValue(nil, role: "AXTextField").isEmpty)
    }

    // MARK: - Bookings (R-04)

    private static let send = UIElementSummary(elementID: 1, role: "AXButton", title: "Next", frameX: 300, frameY: 300, frameWidth: 100, frameHeight: 20, normalizedCenterX: 350, normalizedCenterY: 310)

    @Test func theLastStepIsNoSuccessWithoutALook() async throws {
        let unseen = try await ScriptedRun(goal: "Go to the next page", elements: [Self.send], maxSteps: 1).start([.turn([.click, .done("Done.")])])
        #expect(!unseen.succeeded && unseen.summary.contains("could be looked at"), "\(unseen)")
        #expect(try await ScriptedRun(goal: "Go to the next page", elements: [Self.send], maxSteps: 2).start([.turn([.click, .done("Done.")]), .done("Done.")]).succeeded)
    }

    @Test func typingWithReturnIsComparedBeforeItSends() async throws {
        let form: @Sendable (Int) -> WindowText = { _ in WindowText(fields: ["Name: empty", "People: 2"]) }
        for (role, isHeld) in [("AXTextField", true), ("AXTextArea", false)] {
            var run = ScriptedRun(goal: "Book a table for 4 people", page: form)
            run.focusedRole = role
            let outcome = try await run.start([.write("Ana"), .wait, .done("Booked.")])
            #expect(outcome.hints.contains { $0.contains("Not sent yet") } == isHeld && outcome.operations.contains { $0.contains("Ana") } == !isHeld, "\(role): \(outcome)")
        }
    }

    @Test func aBookingAskedForLaterIsCheckedToo() async throws {
        let page: @Sendable (Int) -> WindowText = { _ in WindowText(texts: ["Booking failed"]) }
        #expect(try await !ScriptedRun(goal: "Open the restaurant page", page: page, steer: "Book a table for 4").start([.wait, .done("Booked.")]).succeeded)
        #expect(try await ScriptedRun(goal: "Open the restaurant page", page: page, steer: "Use the English page").start([.wait, .done("Opened.")]).succeeded)
        #expect(try await ScriptedRun(goal: "Book a table for 4", page: page, steer: "Stop, just tell me the opening hours").start([.wait, .done("Open until ten.")]).succeeded)
    }

    @Test func whatElseIsAnOrder() {
        for goal in ["Make a reservation for 4", "Open the site and make a dinner booking", "Please place an order for pens", "Don't forget to book a table"] { #expect(OrderCheck.applies(to: goal), "\(goal)") }
        for goal in ["Create a booking form in Numbers", "Make an order list", "Fill the form, but do not order anything", "There is no need to book a room", "Make the reservation number bold"] {
            #expect(!OrderCheck.applies(to: goal), "\(goal)")
        }
    }

    // MARK: - Files to read, after a correction (R-05)

    @Test func theFilesStillHaveToBeReadAfterAnUnrelatedCorrection() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // A PDF has to be opened. The text of a short text file goes along with each step.
        for (name, succeeds) in [("a.pdf", false), ("a.txt", true)] {
            let file = folder.appendingPathComponent(name)
            try Data("4".utf8).write(to: file)
            let run = try await ScriptedRun(goal: "Read \(file.path) and tell me the total. Do not use the Terminal.", steer: "keep it short").start([.wait, .done("The total is 4.")])
            #expect(run.succeeded == succeeds, "\(name): \(run)")
        }
        var evidence = AgentSession.CompletionEvidence(goal: "Read \(folder.path)/a.pdf and tell me the total. Do not use the Terminal.")
        #expect(evidence.unreadFailure(summary: "The total is 4.") != nil)
        evidence.follow(correction: "keep it short")
        #expect(evidence.unreadFailure(summary: "The total is 4.") != nil)
        evidence.follow(correction: "do not read that file")
        #expect(evidence.unreadFailure(summary: "I read nothing.") == nil)
    }

    // MARK: - Windows that are only about secrets (R-06)

    @Test func harmlessTitlesStayUsable() {
        func isProtected(_ title: String, _ bundle: String = "com.google.Chrome") -> Bool {
            SafetyGate.isProtectedWindow(WindowContextSnapshot(frontmostBundleID: bundle, windowTitle: title))
        }
        for title in ["Incognito - Wikipedia", "Private Browsing - Apple Support", "New Private Page - Notion", "Private - acme/repo - GitHub", "Tor - Wikipedia", "Incognito - Wikipedia - Google Chrome"] {
            #expect(!isProtected(title), "\(title)")
        }
        for title in ["KeychainStore.swift — Zeus", "PasswordsView.swift", "authenticator.ts - shop - Visual Studio Code", "1password.go"] { #expect(!isProtected(title, "com.microsoft.VSCode"), "\(title)") }
        for title in ["Bank - Google Chrome (Incognito)", "New Incognito tab - Google Chrome", "Private Browsing", "Bank - InPrivate - Microsoft Edge", "Bank - [InPrivate] - Microsoft Edge",
                      "[InPrivate] Bank - Microsoft Edge", "Incognito - Google Chrome", "Bank — Private Browsing", "passwords.csv - Google Sheets"] {
            #expect(isProtected(title), "\(title)")
        }
        for title in ["passwords.sh", "passwords.json", "vault backup.zip", "passwords.html"] { #expect(isProtected(title, "com.apple.TextEdit"), "\(title)") }
    }
}
