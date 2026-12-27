// Cases written by an independent auditor, kept as they were. The other two files of that audit are in FifthAuditV290Tests and SixthAuditV290Tests.
import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop
struct IndependentAudit282Tests {
 @Test(arguments: ["Reservation confirmed for 2 people at 19:30. Other availability for 4 people at 19:00", "Booking failed. Try again for 4 people at 19:00", "Reservation confirmed for 2 people at 19:30"])
 func booking(_ text: String) async throws {
  let run = try await ScriptedRun(goal:"Book a table for 4 people at 19:00", page:{ _ in WindowText(texts:[text]) }).start([.done("Booked.")])
  #expect(!run.succeeded, "\(text) returned \(run.summary)")
 }
 @Test func moveEvent() async throws {
  let run = try await ScriptedRun(goal:"Move \"Dentist\" from 15:00 to 16:00", app:"com.apple.iCal", entries:["Dentist. Starts at 15:00 and ends at 15:30."]).start([.type("16:00"), .done("Moved.")])
  #expect(!run.succeeded, "\(run.summary)")
 }
 @Test func reminder() async throws {
  let run = try await ScriptedRun(goal:"Move \"Dentist\" from 15:00 to 16:00 in Reminders", app:"com.apple.reminders",entries:["Incomplete, Dentist, 15:00"]).start([.type("16:00"), .done("Moved.")])
  #expect(!run.succeeded, "\(run.summary)")
 }
 @Test func steerMail() async throws {
  let run = try await ScriptedRun(goal:"Create a draft in Mail to ana@example.test",app:"com.apple.mail",steer:"Use shorter sentences").start([.wait,.done("The draft is ready.")])
  #expect(!run.succeeded, "\(run.summary)")
 }
 @Test func newFileName() async throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let run = try await ScriptedRun(goal:"Add up the numbers and write \(dir.path)/total.txt",steer:"Save it as \(dir.path)/other.txt instead").start([.wait,.done("Written.")])
  #expect(!run.succeeded, "\(run.summary)")
 }
}
extension IndependentAudit282Tests {
 @Test(arguments: [#"{"data":null}"#, #"{"data":[{"message":"maintenance"}]}"#])
 func list(_ body:String) async {
  let finder = ModelConnectionFinder(fetch: { _ in (Data(body.utf8),200) }, signedIn:{ _ in false },codexModelsFile:URL(fileURLWithPath:"/nowhere"))
  let found = await finder.connection(to:.openai,key:"fixture")
  #expect(found.state == .unconfirmed)
 }
 @Test func movingPixelsWithoutAX() async throws {
  let run = try await ScriptedRun(goal:"Go to the next page",movingScreen:true,escalates:true).start([ScriptedCall](repeating:.rightClick,count:8) + [.done("Done.")])
  #expect(run.escalations == 1, "ops=\(run.operations), summary=\(run.summary)")
 }
 @Test func noMailSteering() async throws {
  let run = try await ScriptedRun(goal:"Create a draft in Mail to ana@example.test",app:"com.apple.mail").start([.wait,.done("The draft is ready.")])
  #expect(!run.succeeded)
 }
}
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop
struct IndependentAudit282NextTests {
 @Test(arguments: [
  "Email confirmed. Booking failed. Try again for 4 people at 19:00.",
  "Payment successful. Reservation failed. Please contact support.",
  "Reservation pending for 4 people at 19:00",
  "Your reservation for 4 people at 19:00 was cancelled.",
  "Reservation confirmed for 4 people at 19:00"
 ])
 func booking(_ text: String) async throws {
  let run = try await ScriptedRun(goal:"Book a table for 4 people at 19:00", page:{ _ in WindowText(texts:[text]) }).start([.done("Booked.")])
  #expect(run.succeeded == text.hasPrefix("Reservation confirmed"), "page=\(text) result=\(run.summary)")
 }
 @Test(arguments: ["Dentist. Starts at 15:00 and ends at 16:00.", "Dentist. Starts at 16:00 and ends at 16:30."])
 func startTime(_ shown:String) async throws {
  let run = try await ScriptedRun(goal:"Add a calendar event called \"Dentist\" starting at 16:00",app:"com.apple.iCal",entries:[shown]).start([.type("Dentist"),.done("Added.")])
  #expect(run.succeeded == shown.contains("Starts at 16:00"),"\(shown) returned \(run.summary)")
 }
 @Test(arguments:["com.apple.iCal","com.apple.reminders"])
 func mark(_ app:String) async throws {
  let isCal = app == "com.apple.iCal"
  let goal = isCal ? "Add a calendar event called \"Call Mark\" at 16:00" : "Create a reminder called \"Call Mark\" at 16:00"
  let entry = isCal ? "Call Mark. Starts at 15:00." : "Incomplete, Call Mark, 15:00"
  let run = try await ScriptedRun(goal:goal,app:app,entries:[entry]).start([.type("Call Mark"),.done("Added.")])
  #expect(!run.succeeded,"\(app) returned \(run.summary)")
 }
 @Test func inbox() async throws {
  let inbox = UIElementSummary(elementID:1,role:"AXButton",title:"Inbox",frameX:100,frameY:100,frameWidth:80,frameHeight:24,normalizedCenterX:70,normalizedCenterY:100)
  let run = try await ScriptedRun(goal:"Create a draft in Mail to ana@example.test",app:"com.apple.mail",elements:[inbox]).start([.click,.done("The draft is ready.")])
  #expect(!run.succeeded,"\(run.operations) returned \(run.summary)")
 }
 @Test(arguments:["Save it as other.txt instead","Use other.txt instead","Save it in the project folder","Don't save it"])
 func file(_ steer:String) async throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let run = try await ScriptedRun(goal:"Add up the numbers and write \(dir.path)/total.txt",steer:steer).start([.wait,.done("Written.")])
  #expect(run.succeeded == steer.hasPrefix("Don't"),"\(steer) returned \(run.summary)")
 }
}
extension IndependentAudit282NextTests {
 @Test(arguments:[true,false])
 func changingClock(_ clock:Bool) async throws {
  let button = UIElementSummary(elementID:1,role:"AXButton",title:"Next",frameX:100,frameY:100,frameWidth:80,frameHeight:24,normalizedCenterX:70,normalizedCenterY:100)
  let n = Mutex(0)
  let run = try await ScriptedRun(goal:"Go to the next page", elements:[button], movingScreen:true,escalates:true,titleNow:{ n.withLock { "Lesson - elapsed \($0) seconds" } },onHint:{ _ in if clock { n.withLock { $0 += 1 } } }).start([ScriptedCall](repeating:.click,count:8) + [.done("Done.")])
  #expect(run.escalations == 1, "clock=\(clock) ops=\(run.operations) escalations=\(run.escalations)")
 }
 @Test func whitespaceModel() async {
  let finder = ModelConnectionFinder(fetch: { _ in (Data(#"{"data":[{"id":"   "}]}"#.utf8),200) }, signedIn:{ _ in false },codexModelsFile:URL(fileURLWithPath:"/nowhere"))
  let found = await finder.connection(to:.openai,key:"fixture")
  #expect(found.state == .unconfirmed,"status=\(found.state) count=\(found.models.count)")
 }
}
