import Foundation
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop
struct FifthAuditV290Tests {
 @Test(arguments:["Account successfully created. Table for 4 people at 19:00.","Account created. Table for 4 people at 19:00.","Reservation confirmed for 4 people at 19:00. Restaurant: Bistro Red.","Reservation confirmed for 4 people at 19:00. Restaurant: Bistro Blue.","Booking failed."])
 func booking(_ text:String) async throws {
  let run = try await ScriptedRun(goal:"Book a table at Bistro Red for 4 people at 19:00",page:{_ in WindowText(texts:[text])}).start([.done("Booked at Bistro Red.")])
  #expect(run.succeeded == (text == "Reservation confirmed for 4 people at 19:00. Restaurant: Bistro Red."), "page=\(text) result=\(run.summary)")
 }
 @Test(arguments:["Dentist. Starts at 16:00.","Dentist follow-up. Starts at 16:00.","Dentist. Starts at 15:00."])
 func calendar(_ entry:String) async throws {
  let run = try await ScriptedRun(goal:"Add a calendar event called \"Dentist\" starting at 16:00",app:"com.apple.iCal",entries:[entry]).start([.type("Dentist"),.done("Added.")])
  #expect(run.succeeded == (entry == "Dentist. Starts at 16:00."),"\(entry) result=\(run.summary)")
 }
 @Test(arguments:["Next","Previous"])
 func namedClick(_ live:String) async throws {
  let button = UIElementSummary(elementID:1,role:"AXButton",title:"Next",frameX:300,frameY:300,frameWidth:100,frameHeight:20,normalizedCenterX:350,normalizedCenterY:310)
  let run = try await ScriptedRun(goal:"Go to the next page", elements:[button],hit:{_ in live}).start([.namedClick(x:276,y:276,"Next"),.done("Done.")])
  #expect(run.clicks == (live == "Next" ? 1 : 0),"live=\(live) ops=\(run.operations)")
 }
 @Test(arguments:[true,false])
 func mail(_ ready:Bool) async throws {
  let draft:MailDraftFields? = ready ? MailDraftFields(to:["ana@example.test"],subject:"Report") : nil
  let run = try await ScriptedRun(goal:"Create a draft in Mail to ana@example.test with subject \"Report\"",app:"com.apple.mail",draft:draft).start([.keys(["cmd","n"]),.done("The draft is ready.")])
  #expect(run.succeeded == ready,"ready=\(ready) ops=\(run.operations) result=\(run.summary)")
 }
}
extension FifthAuditV290Tests {
 @Test func unrelatedDocument() {
  let goal = "In Editor write \"Plan\" in bold in the Budget document"
  let place = LearnedWorkflow.Place(WindowContextSnapshot(frontmostBundleID:"com.example.editor", windowTitle:"Budget",focusedRole:"AXTextArea"))
  let steps:[LearnedWorkflow.Done] = [.keys(["cmd","b"]),.type("Plan",submit:false)]
  guard let workflow = LearnedWorkflow.learn(from:steps.map{($0,place)},goal:goal) else { return }
  let now = WindowContextSnapshot(frontmostBundleID:"com.example.editor",windowTitle:"Shopping list",focusedRole:"AXTextArea")
  var replay = WorkflowReplay(workflow:workflow,goal:goal)
  let first = replay.next(elements:[],context:now,isInFront:{ _ in false })
  let second = replay.next(elements:[],context:now,isInFront:{ _ in false })
  if case .act(.typeText) = second { Issue.record("Budget steps replayed in Shopping list: \(first), \(second)") }
 }
}
extension FifthAuditV290Tests {
 @Test func documentSession() async throws {
  let memory = SelfLearningStore(memoryURL:FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json"))
  var run = ScriptedRun(goal:"In Editor write \"Plan\" in bold in the Budget document",app:"com.example.editor",usesShortcuts:true,title:"Budget",focusedRole:"AXTextArea",memory:memory)
  for _ in 1...2 {
   let result = try await run.start([.keys(["cmd","b"]),.type("Plan"),.done("Added Plan.")])
   try #require(result.succeeded)
  }
  run.title = "Shopping list"
  let result = try await run.start([.done("The Budget document is not open.")])
  #expect(result.operations.isEmpty,"Shopping list operations=\(result.operations)")
 }
}

/// The same mistakes in other words.
struct FifthAuditRelatedV290Tests {
    private func book(_ page: String, goal: String = "Book a table at Bistro Red for 4 people at 19:00") async throws -> ScriptedRun.Outcome {
        try await ScriptedRun(goal: goal, page: { _ in WindowText(texts: [page]) }).start([.done("Booked.")])
    }

    @Test(arguments: ["Your account has been successfully created for bookings. Table for 4 people at 19:00.", "Registration successful. Table for 4 people at 19:00.", "Login successful. Table for 4 people at 19:00.",
                      "Your table at Bistro Blue is confirmed for 4 people at 19:00.", "Reservation confirmed for 4 people at 19:00. Venue: Bistro Redwood."])
    func noBookingAtThisPlace(page: String) async throws {
        let run = try await book(page)
        #expect(!run.succeeded, "\(page): \(run.summary)")
    }

    @Test(arguments: ["Your table at Bistro Red is confirmed for 4 people at 19:00.", "Account created. Reservation confirmed for 4 people at 19:00 at Bistro Red.", "Reservation confirmed at OpenTable for 4 people at 19:00. Restaurant: Bistro Red"])
    func theRightPlaceIsASuccessWithoutANote(page: String) async throws {
        let run = try await book(page)
        #expect(run.succeeded && !run.summary.contains("the place"), "\(page): \(run.summary)")
    }

    @Test func aPlaceThatIsNotShownIsMentioned() async throws {
        let run = try await book("Reservation confirmed for 4 people at 19:00.")
        #expect(!run.succeeded && run.outcome?.status == .unverified && run.summary.contains("the place Bistro Red"), "\(run.summary)")
    }

    @Test func thePlaceIsReadFromTheRequest() {
        func asked(_ requests: String...) -> String? { OrderPlace.asked(in: requests) }
        #expect(asked("Book a table at Bistro Red for 4 people at 19:00") == "Bistro Red")
        #expect(asked("book a table at bistro red for 4 people at 19:00") == "bistro red")
        #expect(asked("Reserve a room at the Grand Hotel on 12 January") == "the Grand Hotel")
        #expect(asked("Order a pizza from Luigi's at 19:00") == "Luigi's")
        #expect(asked("Book a table at Bistro Red at 19:00", "no, at Bistro Blue instead") == "Bistro Blue")
        #expect(asked("Book a table at Bistro Red at 19:00", "make it at 20:00") == "Bistro Red")
        for goal in ["Book a table at 19:00", "Book a table at Noon", "Book a table at a restaurant near me", "Look at Notes and book a table", "Buy a book at shop.example.com", "Book a table for 4 people at the restaurant"] {
            #expect(asked(goal) == nil, "\(goal): \(asked(goal) ?? "")")
        }
    }

    @Test func aNamedAccountStaysASuccess() {
        #expect(OrderCheck.isAccountEnough(["Register on the site with my name"]) && OrderCheck.isAccountEnough(["Create an account on the site"]))
        #expect(!OrderCheck.isAccountEnough(["Register on the site and book a table"]) && !OrderCheck.isAccountEnough(["Book a table"]))
    }

    private func entry(_ request: String, _ shown: String, app: String = "com.apple.iCal", corrections: [String] = []) -> SavedEntryCheck.Result {
        SavedEntryCheck.check(request: request, corrections: corrections, typed: [], shown: [shown], bundleID: app)
    }

    @Test func onlyTheWholeNameIsTheEntry() {
        let request = "Add an event called \"Dentist\" at 16:00"
        #expect(entry(request, "dentist. Starts at 16:00.") == .right)
        for other in ["Dentist follow-up. Starts at 16:00.", "Call the Dentist. Starts at 16:00.", "Dentistry. Starts at 16:00."] { #expect(entry(request, other) == .unseen("Calendar"), "\(other)") }
        #expect(entry("Add an event called \"Dentist follow-up\" at 16:00", "Dentist. Starts at 16:00.") == .unseen("Calendar"))
        #expect(entry("Add an event called \"Dr. Smith\" at 16:00", "Dr. Smith. Starts at 16:00.") == .right)
        #expect(entry("Add an event called \"Dentist\" at 16:00 in Cluj", "Dentist, Cluj. Starts at 16:00.") == .right)
        #expect(entry("Add the dentist at 16:00 to the \"Work\" calendar", "Dentist. Starts at 16:00.") == .right)
        #expect(entry("Add the dentist at 16:00 with the note \"bring papers\"", "Dentist. Starts at 16:00.") == .right)
        #expect(entry(request, "Checkup. Starts at 16:00.", corrections: ["call it \"Checkup\""]) == .right)
        #expect(entry(request, "Dentist. Starts at 16:00.", corrections: ["call it \"Checkup\""]) != .right)
        #expect(entry("Rename the event \"Dentist\" to \"Checkup\" at 16:00", "Checkup. Starts at 16:00.") == .right)
    }

    @Test func onlyTheWholeNameIsTheReminder() {
        let request = "Create a reminder called \"Call Ana, then Bob\" at 16:00"
        #expect(entry(request, "Incomplete, Call Ana, then Bob, 16:00", app: "com.apple.reminders") == .right)
        #expect(entry("Create a reminder called \"Call Ana\" at 16:00", "Incomplete, Call Ana again, 16:00", app: "com.apple.reminders") == .unseen("Reminders"))
    }

    @Test func aDraftThatCannotBeReadNeedsWhatWasAskedFor() async throws {
        func run(_ calls: [ScriptedCall]) async throws -> ScriptedRun.Outcome {
            try await ScriptedRun(goal: "Create a draft in Mail to ana@example.test with subject \"Report\"", app: "com.apple.mail").start([.keys(["cmd", "n"])] + calls + [.keys(["cmd", "s"]), .done("The draft is ready.")])
        }
        let full = try await run([.type("ana@example.test"), .keys(["tab"]), .type("Report")])
        #expect(full.outcome?.status == .unverified && full.summary.contains(MailDraftCheck.unreadNote), "\(full.summary)")
        let half = try await run([.type("ana@example.test")])
        #expect(half.outcome?.status == .incomplete && half.summary.contains("Report"), "\(half.summary)")
    }

    @Test func shortcutsForANamedDocumentStayInIt() throws {
        func context(_ title: String) -> WindowContextSnapshot { WindowContextSnapshot(frontmostAppName: "Editor", frontmostBundleID: "com.example.editor", windowTitle: title, focusedRole: "AXTextArea") }
        func learn(_ goal: String, in title: String) -> LearnedWorkflow? {
            let steps: [LearnedWorkflow.Done] = [.keys(["cmd", "a"]), .keys(["cmd", "b"])]
            return LearnedWorkflow.learn(from: steps.map { ($0, LearnedWorkflow.Place(context(title))) }, goal: goal)
        }
        let goal = "Make the text in the Budget document bold"
        let workflow = try #require(learn(goal, in: "Budget.rtf — Edited"))
        let kept = try JSONDecoder().decode(LearnedWorkflow.self, from: JSONEncoder().encode(workflow))
        let text = String(decoding: try JSONEncoder().encode(workflow), as: UTF8.self)
        #expect(kept == workflow && !text.contains("Budget"), "The name itself is not kept")
        var other = WorkflowReplay(workflow: kept, goal: goal), same = WorkflowReplay(workflow: kept, goal: goal)
        #expect(other.next(elements: [], context: context("Shopping list"), isInFront: { _ in false }) == .wait)
        #expect(same.next(elements: [], context: context("Budget.rtf"), isInFront: { _ in false }) == .act(.hotkey(keys: ["cmd", "a"])))
        #expect(learn(goal, in: "Shopping list") == nil, "Not done in the document that was named")
        #expect(learn("Make all text bold", in: "Shopping list") != nil)
    }
}
