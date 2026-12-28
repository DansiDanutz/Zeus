import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop

/// The findings of the fourth audit, of 2.8.2 (a91149d), each with variations and the cases that must keep working.
@Suite("Fourth audit, of 2.8.2")
struct FourthAuditV282Tests {
    private static func button(_ title: String) -> UIElementSummary {
        UIElementSummary(elementID: 1, role: "AXButton", title: title, frameX: 100, frameY: 100, frameWidth: 80, frameHeight: 24, normalizedCenterX: 70, normalizedCenterY: 100)
    }

    // MARK: - Bookings that failed or still wait (A-01, A-02)

    private func book(_ texts: [String], goal: String = AuditV282Tests.booking) async throws -> ScriptedRun.Outcome {
        try await ScriptedRun(goal: goal, page: { _ in WindowText(texts: texts) }).start([.done("Booked.")])
    }

    @Test(arguments: ["Payment successful. Reservation failed. Please contact support.", "Email confirmed. Booking failed. Try again for 4 people at 19:00.",
                      "Reservation confirmed for 4 people at 19:00. Your card was declined.", "Reservation pending for 4 people at 19:00", "Payment successful. 4 people at 19:00",
                      "Your booking request for 4 people at 19:00 has been received", "Email address confirmed. 4 people at 19:00", "Your reservation for 4 people at 19:00 is awaiting confirmation",
                      "Thank you for your booking. Your reservation will be confirmed by the restaurant. 4 people at 19:00", "We are processing your booking for 4 people at 19:00",
                      "Your booking for 4 people at 19:00 is not yet confirmed", "You are on the waiting list for a table, 4 people at 19:00", "Rezervarea pentru 4 persoane la 19:00 este în așteptare",
                      "Signed in successfully. Table for 4 people at 19:00"])
    func whatIsNotConfirmedIsNoSuccess(page: String) async throws {
        let run = try await book([page])
        #expect(!run.succeeded && !run.summary.contains("Booked."), "\(page) returned \(run.summary)")
    }

    @Test(arguments: ["Payment pending. Reservation confirmed for 4 people at 19:00.", "Reservation confirmed for 4 people at 19:00. Didn't get the email? Try again.",
                      "Booking confirmed for 4 people at 19:00. Changes are not possible.", "Booking confirmed for 4 people at 19:00. 20:00 is sold out for all tables.",
                      "Your previous booking was cancelled. Reservation confirmed for 4 people at 19:00."])
    func aConfirmedBookingStaysASuccess(page: String) async throws {
        let run = try await book([page])
        #expect(run.succeeded, "\(page) returned \(run.summary)")
    }

    @Test func confirmationsInOtherWordsAndLanguages() {
        func status(_ text: String, payment: Bool = true) -> OrderOutcome.Status { OrderOutcome([[text]], isPaymentEnough: payment).status }
        for text in ["Rezervarea ta este confirmată", "Ihre Buchung ist bestätigt", "Votre réservation est confirmée", "Su reserva está confirmada", "La prenotazione è confermata",
                     "Thank you for your order. Your order is being processed.", "You are registered", "Your order number is 48213", "Account created"] {
            #expect(status(text) == .confirmed, "\(text)")
        }
        for text in ["Rezervarea nu este confirmată", "Ihre Buchung wird bestätigt", "Adresa de email confirmată", "Added to cart successfully"] { #expect(status(text) != .confirmed, "\(text)") }
        for text in ["Rezervarea a eșuat", "Ihre Buchung ist fehlgeschlagen", "Votre commande a échoué"] {
            guard case .failed = status(text) else { Issue.record("\(text)"); continue }
        }
        #expect(status("Payment successful") == .confirmed && status("Payment successful", payment: false) == .unknown)
        #expect(status("Ihre Buchung ist bestätigt. Sie kann kostenlos storniert werden.") == .confirmed)
    }

    @Test func aPendingBookingIsNotSentAgain() async throws {
        let run = try await book(["Reservation pending for 4 people at 19:00"])
        #expect(run.hints.contains { $0.contains("Do not send it again") } && run.summary.contains("Reservation pending") && run.summary.contains("before you try again"), "\(run)")
    }

    @Test func aFormThatIsNotToBeSentNeedsNoConfirmation() async throws {
        let page = ["Table for 4 people at 19:00"]
        for goal in ["Book a table for 4 people at 19:00, but stop before you confirm it", "Book a table for 4 people at 19:00 but do not submit the form, I will submit it myself"] {
            let run = try await book(page, goal: goal)
            #expect(run.succeeded, "\(goal)")
            #expect(!run.hints.contains { $0.contains("send the form") } && !run.summary.contains("went through"), "Nothing may tell the AI to send it")
        }
        #expect(try await !book(page, goal: "Don't forget to book a table for 4 people at 19:00").succeeded)
    }

    @Test func whatIsNoOrder() {
        for goal in ["Create a reminder to buy milk", "Remind me to book a table", "Write an email to Ana to ask her to order pens", "Order the files by date", "Tell me how to register", "Add a task to pay the rent"] {
            #expect(!OrderCheck.applies(to: goal), "\(goal)")
        }
        for goal in ["Buy milk", "Check my notes and then go to the site to book a table", "Order a pizza", "Book a table and remind me to pay"] { #expect(OrderCheck.applies(to: goal), "\(goal)") }
    }

    // MARK: - New events and names (A-03, A-04)

    @Test func aNewEventHasToBeginThen() {
        func isRight(_ request: String, _ times: String, corrections: [String] = []) -> Bool {
            SavedEntryCheck.check(request: request, corrections: corrections, typed: ["Dentist"], shown: ["Dentist. \(times)"], bundleID: "com.apple.iCal") == .right
        }
        let early = "Starts at 15:00 and ends at 16:00.", right = "Starts at 16:00 and ends at 17:00."
        for request in ["Add a calendar event called \"Dentist\" starting at 16:00", "Add Dentist at 16:00", "Schedule Dentist at 4 PM with an alert at 15:45", "Create the event Dentist, ending at 17:00, starting at 16:00",
                        "Add Dentist from 16:00 to 17:00"] {
            #expect(isRight(request, right) && !isRight(request, early), "\(request)")
        }
        #expect(isRight("Add the event Dentist ending at 16:00", early))
        #expect(isRight("Add Dentist at 15:00", right, corrections: ["at 16:00 please"]) && !isRight("Add Dentist at 15:00", early, corrections: ["at 16:00 please"]))
    }

    @Test(arguments: [("Create a reminder called \"Call Mark\" at 16:00", "Call Mark"), ("Create a reminder to call Mark at 16:00", "Call Mark"), ("Remind me to cancel the gym at 16:00", "Cancel the gym"),
                      ("Add a reminder to change the tyres at 16:00", "Change the tyres"), ("New reminder: complete the form at 16:00", "Complete the form")])
    func aWordInTheNameChangesNothing(request: String, name: String) {
        func check(_ time: String) -> SavedEntryCheck.Result {
            SavedEntryCheck.check(request: request, corrections: [], typed: [name], shown: ["Incomplete, \(name), \(time)"], bundleID: "com.apple.reminders")
        }
        #expect(check("16:00") == .right)
        guard case .wrong = check("15:00") else { Issue.record("\(request): \(check("15:00"))"); return }
    }

    @Test func whatIsTakenAwayIsNotLookedFor() {
        for (request, corrections) in [("Delete the reminder \"Call Mark\" at 16:00", []), ("Mark the 16:00 reminder as completed", []), ("Can you cancel the dentist at 16:00", []),
                                       ("Add a reminder at 16:00", ["no, delete it"]), ("Add a reminder at 16:00 and then delete the old one", [])] as [(String, [String])] {
            #expect(SavedEntryCheck.check(request: request, corrections: corrections, typed: [], shown: [], bundleID: "com.apple.reminders") == .nothingToCompare, "\(request)")
        }
    }

    // MARK: - A draft that was never begun (A-05)

    @Test func onlyABegunMailIsADraft() async throws {
        func run(_ title: String, _ calls: [ScriptedCall], draft: MailDraftFields? = nil) async throws -> Bool {
            let run = try await ScriptedRun(goal: "Create a draft in Mail to ana@example.test", app: "com.apple.mail", elements: [Self.button(title)], draft: draft).start(calls + [.done("The draft is ready.")])
            // A draft that Mail does not let Zeus read is one, but it is not confirmed.
            #expect(run.succeeded == (draft != nil), "\(title): \(run.summary)")
            return run.succeeded || run.outcome?.status == .unverified
        }
        let written: [ScriptedCall] = [.type("ana@example.test"), .keys(["cmd", "s"])]
        for title in ["Inbox", "Drafts", "Get Mail", "New Mailbox…"] { #expect(try await !run(title, [.click]), "\(title)") }
        for calls in [[.keys(["cmd", "s"])], [.type("Hello")], [.keys(["cmd", "v"])]] as [[ScriptedCall]] { #expect(try await !run("Inbox", calls), "\(calls)") }
        for title in ["New Message", "Reply All", "Compose"] { #expect(try await run(title, [.click] + written), "\(title)") }
        #expect(try await run("Inbox", [.keys(["cmd", "n"])] + written))
        // Seen as an open compose window, whatever opened it.
        #expect(try await run("E-Mail schreiben", [.click], draft: MailDraftFields(to: ["ana@example.test"], subject: "Hello")))
    }

    // MARK: - Files whose place is not clear (A-06)

    @Test(arguments: ["Save it as other.txt instead", "Use other.txt instead", "Save it in the project folder", "Call it other.txt"], [true, false])
    func aFileHasToExistSomewhere(steer: String, folderExists: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        if folderExists { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        defer { try? FileManager.default.removeItem(at: folder) }
        let goal = "Add up the numbers and write \(folder.path)/total.txt"
        #expect(try await !ScriptedRun(goal: goal, steer: steer).start([.wait, .done("Written.")]).succeeded, "\(steer)")

        let isElsewhere = steer.contains("project")
        let place = isElsewhere ? folder.appendingPathComponent("project") : folder
        let file = place.appendingPathComponent(isElsewhere ? "total.txt" : "other.txt")
        let run = try await ScriptedRun(goal: goal, steer: steer, onHint: { _ in
            try? FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            try? Data("42".utf8).write(to: file)
        }).start([.wait, .done(isElsewhere ? "Written to \(file.path)." : "Written.")])
        #expect(run.succeeded, "\(steer) returned \(run.summary)")
    }

    @Test func whatStillCountsAsWanted() {
        let first = NSTemporaryDirectory() + "x/total.txt"
        func wanted(_ corrections: String...) -> (files: [String], unclear: [String]) { WantedFiles.wanted(after: corrections, from: [first]) }
        #expect(wanted("save it in the project folder", "be quick").unclear == [first])
        #expect(wanted("save it in the project folder", "call it b.txt").files == [NSTemporaryDirectory() + "x/b.txt"])
        #expect(wanted("save it in the project folder", "don't save it").unclear.isEmpty && wanted("save it in the project folder", "stop").unclear.isEmpty)
        #expect(WantedFiles.wanted(after: ["save it in the project folder"], from: []).unclear.isEmpty)
        #expect(WantedFiles.named(in: "Saved to /tmp/a.txt, and \"/tmp/my file.txt\".") == ["/tmp/a.txt", "/tmp/my file.txt"])
        #expect(AgentSession.goalOutputFilePaths(from: "Create /api/users.json").isEmpty)
    }

    @Test func anOldFileIsNoResult() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("1".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(WantedFiles.isWritten(file.path, since: Date(timeIntervalSinceNow: -60)) && !WantedFiles.isWritten(file.path, since: Date(timeIntervalSinceNow: 60)))
        #expect(!WantedFiles.isWritten(NSTemporaryDirectory(), since: .distantPast))
    }

    // MARK: - Clicks without effect beside a clock (A-07)

    @Test(arguments: ["Lesson - elapsed %d seconds", "Lesson 0:%02d", "Lesson"])
    func aClockIsNoProgress(title: String) async throws {
        let count = Mutex(0)
        let run = try await ScriptedRun(goal: "Go to the next page", elements: [Self.button("Next")], movingScreen: true, escalates: true,
                                        titleNow: { count.withLock { String(format: title, $0) } }, onHint: { _ in count.withLock { $0 += 1 } })
            .start([ScriptedCall](repeating: .click, count: 8) + [.done("Done.")])
        #expect(run.escalations == 1, "\(title)")
    }

    @Test func aChangedControlOrPictureIsProgress() {
        func isStuck(steady: (Int) -> Int, targetChanged: Bool?) -> Bool {
            var detector = StuckLoopDetector()
            let click = ExecutedMutatingRecord(action: .click(target: .point(PointSpec(x: 5, y: 5)), button: .left, clicks: 1), resolvedPoint: CGPoint(x: 5, y: 5))
            for step in 0..<9 {
                detector.recordExecuted(click)
                detector.observeStep(frameChanged: true, hasPreviousFrame: true, content: step, steadyContent: steady(step), targetChanged: targetChanged)
            }
            return detector.isStuck
        }
        #expect(isStuck(steady: { _ in 0 }, targetChanged: false))
        #expect(!isStuck(steady: { _ in 0 }, targetChanged: true) && !isStuck(steady: { _ in 0 }, targetChanged: nil) && !isStuck(steady: { $0 }, targetChanged: false))
    }

    // MARK: - Models without a name (A-08)

    @Test func modelNamesAreTrimmed() async {
        func connection(_ body: String) async -> ModelConnection {
            await ModelConnectionFinder(fetch: { _ in (Data(body.utf8), 200) }, signedIn: { _ in false }, codexModelsFile: URL(fileURLWithPath: "/nowhere")).connection(to: .openai, key: "fixture")
        }
        for id in ["   ", "\\n\\t", "models/", " models/ "] { #expect(await connection(#"{"data":[{"id":"\#(id)"}]}"#).state == .unconfirmed, "\(id)") }
        let mixed = await connection(#"{"data":[{"id":" gpt-5 "},{"id":"  "}]}"#)
        #expect(mixed.state == .connected && mixed.models.map(\.id) == ["gpt-5"])
    }
}
