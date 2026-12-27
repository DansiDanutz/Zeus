import CoreGraphics
import Foundation
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop

/// The findings of the second audit, of 2.8.2, each with the case it describes and the cases that must keep working.
@Suite("Audit of 2.8.2")
struct AuditV282Tests {
    // MARK: - Bookings (R-01)

    static let booking = "Book a table for 4 people at 19:00"

    private func book(_ texts: [String], goal: String = booking) async throws -> ScriptedRun.Outcome {
        try await ScriptedRun(goal: goal, page: { _ in WindowText(texts: texts) }).start([.done("Booked.")])
    }

    @Test(arguments: [["Reservation confirmed for 2 people at 19:30. Other availability for 4 people at 19:00"], ["Booking failed. Try again for 4 people at 19:00"],
                      ["Reservation confirmed for 2 people at 19:30"], ["Your reservation is confirmed", "19:30", "2 people", "Other times", "19:00", "4 people"],
                      ["Payment declined", "Table for 4 people at 19:00"], ["We could not complete your booking for 4 people at 19:00."],
                      ["Booked for 2 people, 19:30 to 21:00", "You searched for 4 people at 19:00"]])
    func aWrongOrFailedBookingIsNoSuccess(page: [String]) async throws {
        let run = try await book(page)
        #expect(!run.succeeded, "\(page) returned \(run.summary)")
    }

    @Test func aFailedBookingIsReportedInTheWordsOfThePage() async throws {
        #expect(try await book(["Booking failed. Try again for 4 people at 19:00"]).summary.contains("Booking failed"))
    }

    @Test(arguments: [["Reservation confirmed for 4 people at 19:00. Other availability for 2 people at 19:30"], ["Booking confirmed at 18:02", "4 people", "19:00"],
                      ["Booked", "7:00 p.m. for 4 people", "Free cancellation until 18:00"], ["Thank you for your reservation", "Party of 4", "7 PM", "Similar restaurants", "20:00"],
                      ["Booking confirmed. If your payment failed, call us.", "4 people at 19:00"]])
    func aRightBookingEndsAtOnce(page: [String]) async throws {
        let run = try await book(page)
        #expect(run.succeeded && run.hints.count == 1 && run.summary == "Booked.", "\(page) returned \(run.summary), \(run.hints)")
    }

    @Test func aPageWithoutAConfirmationIsLookedAtOnceMoreAndMentioned() async throws {
        for page in [["Table for 4 people at 19:00"], ["Your booking for 4 people at 19:00 will be confirmed by e-mail"]] {
            let run = try await book(page)
            #expect(run.succeeded && run.hints.count == 2 && run.summary.contains("does not show a confirmation"), "\(run)")
        }
    }

    @Test func whatAPageSaysAboutTheBooking() {
        func status(_ text: String) -> OrderOutcome.Status { OrderOutcome([[text]]).status }
        for text in ["Your order has been placed", "Confirmation number: AB-1234", "Payment successful", "Your table is reserved"] { #expect(status(text) == .confirmed, "\(text)") }
        for text in ["All rights reserved", "Booked 24 times today", "Not yet confirmed by us?", "If your booking fails, call us", "Reservation pending", "Please confirm your booking"] {
            #expect(status(text) != .confirmed, "\(text)")
        }
        for text in ["Your card was declined", "Sorry, something went wrong", "This table is no longer available", "Reservation unsuccessful", "Your booking was not completed"] {
            guard case .failed = status(text) else { Issue.record("\(text)"); continue }
        }
        for text in ["If your booking failed, call us", "Free cancellation of your booking", "Your order can't be changed later"] { #expect(status(text) == .unknown, "\(text)") }
    }

    // MARK: - Moving an entry (R-02)

    @Test(arguments: [("com.apple.iCal", "", "Dentist. Starts at 15:00 and ends at 15:30.", false), ("com.apple.iCal", "", "Dentist. Starts at 15:00 and ends at 16:00.", false),
                      ("com.apple.iCal", "", "Dentist. Starts at 16:00 and ends at 17:00.", true), ("com.apple.reminders", " in Reminders", "Incomplete, Dentist, 15:00", false),
                      ("com.apple.reminders", " in Reminders", "Incomplete, Dentist, 16:00", true)])
    func anEntryThatDidNotMoveIsNoSuccess(app: String, place: String, entry: String, succeeds: Bool) async throws {
        let run = try await ScriptedRun(goal: "Move \"Dentist\" from 15:00 to 16:00\(place)", app: app, entries: [entry]).start([.type("16:00"), .done("Moved.")])
        #expect(run.succeeded == succeeds, "\(entry) returned \(run.summary)")
    }

    @Test func whatAMoveAsksFor() {
        func isRight(_ request: String, _ shown: String, corrections: [String] = []) -> Bool {
            SavedEntryCheck.check(request: request, corrections: corrections, typed: ["Dentist"], shown: ["Dentist. " + shown], bundleID: "com.apple.iCal") == .right
        }
        let old = "Starts on 12 January 2027 at 15:00 and ends at 16:00.", later = "Starts on 12 January 2027 at 16:00 and ends at 17:00.", nextDay = "Starts on 13 January 2027 at 15:00 and ends at 16:00."
        for request in ["Move the 15:00 dentist to 16:00", "Reschedule the dentist on 12 January 2027 from 15:00 to 16:00", "Move the dentist from 15:00 to 16:00 to 16:00 to 17:00",
                        "Change the dentist to 16:00 instead of 15:00", "Change the dentist to be from 16:00 to 17:00", "Move the dentist from 3 PM to 4 PM"] {
            #expect(isRight(request, later) && !isRight(request, old), "\(request)")
        }
        #expect(isRight("Move the dentist from 12 January to 13 January 2027", nextDay) && !isRight("Move the dentist from 12 January to 13 January 2027", old))
        #expect(isRight("Move the 15:00 dentist to 13 January 2027", nextDay) && !isRight("Move the 15:00 dentist to 13 January 2027", "Starts on 13 January 2027 at 17:00 and ends at 18:00."))
        #expect(isRight("Change the end of the dentist from 15:30 to 16:00", old))
        #expect(isRight("Move the dentist from 14:00 to 15:00", later, corrections: ["no, to 16:00"]) && !isRight("Move the dentist from 14:00 to 15:00", old, corrections: ["no, to 16:00"]))
        #expect(isRight("Rename the event at 15:00 to Dentist", old))
    }

    // MARK: - A Mail draft after a correction (R-03)

    @Test(arguments: [(nil, false), ("Use shorter sentences", false), ("Make the subject shorter and attach nothing else", false), ("Forget the draft", true), ("Write it in Notes instead", true),
                      ("Use the existing draft", true)] as [(String?, Bool)])
    func aDraftStaysWantedAfterAnUnrelatedCorrection(steer: String?, succeeds: Bool) async throws {
        let run = try await ScriptedRun(goal: "Create a draft in Mail to ana@example.test", app: "com.apple.mail", steer: steer).start([.wait, .done("The draft is ready.")])
        #expect(run.succeeded == succeeds, "\(steer ?? "none") returned \(run.summary)")
        #expect(succeeds || run.hints.contains { $0.contains("without composing a new draft") })
    }

    // MARK: - Another name for the file (R-04)

    @Test func theFileWithTheNewNameHasToExist() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for steer in ["Save it as \(folder.path)/other.txt instead", "call it other.txt"] {
            let other = folder.appendingPathComponent("other.txt")
            try? FileManager.default.removeItem(at: other)
            func run(writes: Bool) async throws -> ScriptedRun.Outcome {
                try await ScriptedRun(goal: "Add up the numbers and write \(folder.path)/total.txt", steer: steer, onHint: { hint in
                    if writes, hint.contains("other.txt") { try? Data("42".utf8).write(to: other) }
                }).start([.wait, .done("Written.")])
            }
            let missing = try await run(writes: false)
            #expect(!missing.succeeded && missing.summary.contains("other.txt"), "\(steer) returned \(missing.summary)")
            #expect(try await run(writes: true).succeeded, "\(steer)")
        }
    }

    @Test func whichFilesAreWanted() {
        let folder = NSTemporaryDirectory() + "x", first = folder + "/total.txt", home = NSHomeDirectory()
        func wanted(_ corrections: String..., from files: [String]? = nil) -> [String] { WantedFiles.after(corrections, from: files ?? [first]) }
        #expect(wanted("be quick") == [first])
        #expect(wanted("save it as other.csv") == [folder + "/other.csv"])
        #expect(wanted("rename total.txt to sum.txt", "use a comma") == [folder + "/sum.txt"])
        #expect(wanted("save it as \"my total.txt\" instead") == [folder + "/my total.txt"])
        #expect(wanted("save it to my desktop") == [home + "/Desktop/total.txt"])
        #expect(wanted("save it in /tmp") == ["/tmp/total.txt"])
        #expect(wanted("also save it as /tmp/copy.txt") == [first, "/tmp/copy.txt"])
        #expect(wanted("call it a.txt", "no, call it b.txt") == [folder + "/b.txt"])
        #expect(wanted("save it as /tmp/new folder/x", from: []).isEmpty && wanted("save it as /nowhere/x.txt", from: []) == ["/nowhere/x.txt"])
        #expect(wanted("don't save it", "be quick").isEmpty && wanted("stop").isEmpty)
        #expect(wanted("stop", "go on") == [first])
        #expect(wanted("rename b.txt to c.txt", from: ["/tmp/a.txt", "/tmp/b.txt"]) == ["/tmp/a.txt", "/tmp/c.txt"])
        // Nobody can tell which name that will be.
        #expect(wanted("save it in the project folder").isEmpty)
        // Another file to read is no file to write.
        #expect(!wanted("use data2.csv instead").contains { $0.contains("data2") })
    }

    // MARK: - The same click without readable controls (R-05)

    @Test func repeatedClicksWithoutReadableControlsGetHelp() async throws {
        let run = try await ScriptedRun(goal: "Go to the next page", movingScreen: true, escalates: true).start([ScriptedCall](repeating: .rightClick, count: 8) + [.done("Done.")])
        #expect(run.escalations == 1)
        #expect(run.hints.contains { $0.contains("nothing changed around that point") })
    }

    @Test func aChangeAroundTheClickIsProgress() {
        func isStuck(after clicks: Int, changed: Bool, waits: Bool = false) -> Bool {
            var detector = StuckLoopDetector()
            let click = ExecutedMutatingRecord(action: .click(target: .point(PointSpec(x: 5, y: 5)), button: .left, clicks: 1), resolvedPoint: CGPoint(x: 5, y: 5))
            for _ in 0..<clicks {
                detector.recordExecuted(click)
                detector.observeStep(frameChanged: true, hasPreviousFrame: true, targetChanged: changed)
                if waits { detector.observeStep(frameChanged: true, hasPreviousFrame: true, targetChanged: false) }
            }
            return detector.isStuck
        }
        #expect(!isStuck(after: 5, changed: false) && isStuck(after: 6, changed: false))
        #expect(isStuck(after: 6, changed: false, waits: true), "Waiting is no progress")
        #expect(!isStuck(after: 9, changed: true))
    }

    @Test func thePictureAroundThePointDecides() throws {
        func frame(boxAt x: Int) throws -> CapturedFrame {
            let context = try #require(CGContext(data: nil, width: 400, height: 400, bitsPerComponent: 8, bytesPerRow: 1600, space: CGColorSpaceCreateDeviceRGB(),
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            // Counted from the bottom, so this is at the top.
            context.fill(CGRect(x: x, y: 300, width: 60, height: 60))
            return CapturedFrame(geometry: DisplayGeometry(logicalWidth: 400, logicalHeight: 400), imageData: Data(), mimeType: "image/png", cgImage: context.makeImage(), thumbnail16x16: [])
        }
        let before = try frame(boxAt: 40), after = try frame(boxAt: 300)
        #expect(TargetSample.changed(from: before, to: after, around: CGPoint(x: 70, y: 70)) == true)
        #expect(TargetSample.changed(from: before, to: after, around: CGPoint(x: 70, y: 330)) == false)
        #expect(TargetSample.changed(from: before, to: after, around: CGPoint(x: 900, y: 900)) == nil)
    }

    // MARK: - Lists of models (R-06)

    @Test(arguments: [(#"{"data":null}"#, ProviderKind.openai, false), (#"{"data":[{"message":"maintenance"}]}"#, .openai, false), (#"{"data":[{"id":""}]}"#, .openai, false),
                      (#"{"data":["gpt-5"]}"#, .openai, false), (#"{"data":[]}"#, .openai, true), (#"{"data":[{"id":"gpt-5"},{"note":1}]}"#, .openai, true), (#"{"data":null}"#, .ollama, true)])
    func onlyRowsWithModelNamesAreAList(body: String, provider: ProviderKind, isConnected: Bool) async {
        let finder = ModelConnectionFinder(fetch: { _ in (Data(body.utf8), 200) }, signedIn: { _ in false }, codexModelsFile: URL(fileURLWithPath: "/nowhere"))
        #expect(await finder.connection(to: provider, key: "fixture").state == (isConnected ? .connected : .unconfirmed))
    }
}
