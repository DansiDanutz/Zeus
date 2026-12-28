import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop

@Suite("A task is only called done when the destination says so")
struct TrustworthyCompletionTests {
    private static let goal = "Book a table at Bistro Red East on 2027-01-12 at 19:00 for 4 people"

    private func run(_ site: BookingSite, goal: String = Self.goal, steer: String? = nil, maxSteps: Int = 9, memory: SelfLearningStore? = nil,
                     calls: [ScriptedCall] = [.click, .click, .click, .done("Booked for you.")]) async throws -> ScriptedRun.Outcome {
        try await ScriptedRun(goal: goal, elements: [BookingSite.button], page: { _ in site.page() }, steer: steer, maxSteps: maxSteps,
                              driver: BookingDriver(site), memory: memory).start(calls)
    }

    @Test func aConfirmedBookingIsVerifiedAndMadeOnce() async throws {
        let site = BookingSite(.confirms)
        let run = try await run(site)
        #expect(site.bookings == [BookingSite.form])
        #expect(run.succeeded && run.outcome?.status == .verified, "\(run)")
        let change = try #require(run.outcome?.changes.first)
        #expect(change.destination == "Bistro Red East" && change.requested.contains("19:00") && change.observed?.contains("confirmed") == true, "\(change)")
        #expect(run.events == ["outcome:verified", "completed"])
        #expect(run.transcript?.outcome == "completed" && run.transcript?.taskOutcome?.status == .verified)
    }

    @Test func aBookingAtAnotherBranchIsNotDoneAndNotRepeated() async throws {
        for branch in ["Bistro Red West", "Bistro Blue"] {
            let site = BookingSite(.confirmsBranch(branch))
            let run = try await run(site)
            #expect(site.bookings.count == 1, "\(branch) \(site.bookings)")
            #expect(!run.succeeded && run.outcome?.status == .incomplete, "\(branch): \(run)")
            #expect(run.summary.contains(branch) && !run.summary.contains("Booked for you"), "\(run.summary)")
            #expect(run.transcript?.outcome == "stopped" && run.transcript?.taskOutcome?.status == .incomplete && !run.events.contains("completed"))
        }
    }

    @Test func aConfirmationWithoutTheBranchIsNotCalledDone() async throws {
        for text in ["Your table is confirmed for 4 people on 2027-01-12 at 19:00.", "Your table at Bistro Red is confirmed for 4 people on 2027-01-12 at 19:00."] {
            let site = BookingSite(.says(text), fields: ["Date: 2027-01-12", "Time: 19:00", "People: 4"])
            let run = try await run(site)
            #expect(site.bookings.count == 1)
            #expect(!run.succeeded && run.outcome?.status == .unverified, "\(text): \(run)")
            #expect(run.outcome?.changes.first?.missing == ["the place Bistro Red East"], "\(String(describing: run.outcome))")
            #expect(run.summary.contains("Bistro Red East") && !run.summary.contains("Booked for you"))
        }
    }

    @Test func aTimeOutIsNeverSentAgain() async throws {
        let site = BookingSite(.timesOut)
        let run = try await run(site)
        #expect(site.bookings.count == 1 && site.presses == 1, "\(site.bookings)")
        #expect(!run.succeeded && run.outcome?.status == .unverified && run.outcome?.mayHaveBeenSent == true, "\(run)")
        #expect(run.summary.contains("Not confirmed") && run.summary.contains("before you try again"), "\(run.summary)")
        #expect(run.events.last == "stopped" && run.events.contains("outcome:unverified"))
        #expect(run.outcome?.exitCode == 3)
    }

    @Test func theStepsRunningOutAfterAPressStaysUncertain() async throws {
        let site = BookingSite(.timesOut)
        let run = try await run(site, maxSteps: 4, calls: [.click, .click, .click, .click])
        #expect(site.presses == 1)
        #expect(run.outcome?.status == .unverified && run.summary.contains("may already have been sent"), "\(run)")
    }

    @Test func aLateConfirmationSettlesIt() async throws {
        let site = BookingSite(.confirmsLate(looks: 4))
        let run = try await run(site, maxSteps: 12, calls: [.click, .click, .wait, .wait, .wait, .done("Booked for you."), .done("Booked for you.")])
        #expect(site.bookings.count == 1)
        #expect(run.outcome?.status == .verified, "\(run)")
    }

    @Test func aRefusedFormMayBeSentAgain() async throws {
        let site = BookingSite(.refusesOnce("Please choose a time."))
        let run = try await run(site)
        #expect(site.presses == 2 && site.bookings.count == 1, "\(site.presses) \(run)")
        #expect(run.outcome?.status == .verified, "\(run)")
    }

    @Test func anEarlierConfirmationProvesNothing() async throws {
        let old = "Your table at Bistro Red East is confirmed for 4 people on 2027-01-12 at 19:00."
        let site = BookingSite(.says("Loading"), earlier: [old])
        let run = try await run(site)
        #expect(!run.succeeded && run.outcome?.status == .unverified, "\(run)")
        // When nothing was sent at all, it is only what the page says and no booking made now.
        let untouched = BookingSite(.says("Loading"), earlier: [old])
        let idle = try await self.run(untouched, calls: [.done("Booked.")])
        #expect(idle.outcome?.kind == .answer && idle.outcome?.status == .finished && untouched.presses == 0, "\(idle)")
    }

    @Test func theLatestInstructionIsCompared() async throws {
        let site = BookingSite(.confirms)
        let run = try await run(site, steer: "Make it 20:00 instead")
        #expect(site.bookings.count == 1)
        #expect(!run.succeeded && run.outcome?.status == .incomplete && run.summary.contains("20:00"), "\(run)")
    }

    @Test func paymentPendingCancelledAndAccountAreNoBooking() async throws {
        for (text, status) in [("Your booking is pending.", TaskOutcome.Status.unverified), ("Your payment was successful.", .unverified),
                               ("Your account has been created successfully.", .unverified), ("Your booking was cancelled.", .incomplete),
                               ("Your booking failed.", .incomplete)] {
            let site = BookingSite(.says(text))
            let run = try await run(site, calls: [.click, .click, .done("Booked for you.")])
            #expect(!run.succeeded && run.outcome?.status == status, "\(text): \(run)")
            #expect(site.presses == 1)
        }
    }

    @Test func aHalfFinishedTaskSaysWhichHalfWorked() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)/booking.txt")
        let site = BookingSite(.confirms)
        let run = try await run(site, goal: Self.goal + " and write the confirmation number to \(file.path)")
        #expect(site.bookings.count == 1)
        #expect(!run.succeeded && run.outcome?.status == .incomplete && run.summary.contains("booking.txt"), "\(run)")
        #expect(run.outcome?.changes.first?.destination?.contains("Bistro Red East") == true, "The booking that was made must not be lost: \(String(describing: run.outcome))")
    }

    @Test func stoppingAfterAPressSaysThatItMayHaveArrived() async throws {
        let site = BookingSite(.timesOut), session = Mutex(AgentSession?.none)
        let run = try await ScriptedRun(goal: Self.goal, elements: [BookingSite.button], page: { _ in site.page() }, driver: BookingDriver(site), onHint: { hint in
            guard hint.contains("UNCERTAIN"), let running = session.withLock({ $0 }) else { return }
            Task { await running.emergencyStop() }
        }, onSession: { started in session.withLock { $0 = started } }).start([.click, .click, .longWait, .done("Booked.")])
        #expect(run.outcome?.status == .cancelled && run.outcome?.mayHaveBeenSent == true, "\(run)")
        #expect(run.summary.contains("may already have been sent") && site.presses == 1)
    }

    @Test func onlyACertainRunTeaches() async throws {
        for (answer, learns) in [(BookingSite.Answer.confirms, true), (.timesOut, false), (.confirmsBranch("Bistro Red West"), false)] {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: folder) }
            let memory = SelfLearningStore(memoryURL: folder.appendingPathComponent("memory.json"))
            _ = try await run(BookingSite(answer), memory: memory)
            #expect(memory.load().playbooks.isEmpty == !learns, "\(answer): \(memory.load().playbooks)")
        }
    }

    @Test func answersGuidesAndPreviewsAreNoChanges() async throws {
        let answer = try await ScriptedRun(goal: "What is on the screen?").start([.done("A window.")])
        #expect(answer.outcome?.kind == .answer && answer.outcome?.status == .finished)
        let guide = try await ScriptedRun(goal: "Show me where to click", interactionMode: .guide).start([.annotate, .done("There.")])
        #expect(guide.outcome?.kind == .guide, "\(String(describing: guide.outcome))")
        let preview = try await ScriptedRun(goal: "Click send", elements: [BookingSite.button], reviewMode: .dryRun).start([.click, .done("Clicked.")])
        #expect(preview.outcome?.kind == .preview && preview.outcome?.headline == "Previewed")
    }

    @Test func aHeadlineNeverContradictsItsStatus() {
        for status in TaskOutcome.Status.allCases {
            let outcome = TaskOutcome(status: status, summary: "x")
            #expect(outcome.isSuccess == (outcome.exitCode == 0))
            #expect(outcome.headline.hasPrefix("Done") == outcome.isSuccess)
            #expect(!TaskOutcome(status: status, kind: .answer, summary: "x").headline.hasPrefix("Done") || status == .verified)
        }
    }

    @Test func anOutcomeSurvivesTheHistory() throws {
        let outcome = TaskOutcome(status: .unverified, summary: "x", changes: [.init(requested: ["19:00"], missing: ["the place"])], mayHaveBeenSent: true)
        let copy = try JSONDecoder().decode(TaskOutcome.self, from: JSONEncoder().encode(outcome))
        #expect(copy == outcome)
        #expect(JSONSerialization.isValidJSONObject(outcome.json))
    }

    @Test func aLiveVoicePressIsSentOnce() {
        var guardian = LiveSendGuard()
        let page = [BookingSite.button]
        #expect(LiveSendGuard.isFinal(.click(target: .elementID(1), button: .left, clicks: 1), label: "Book table"))
        #expect(!LiveSendGuard.isFinal(.click(target: .elementID(1), button: .left, clicks: 1), label: "Cancel booking"))
        let admitted = [page, page, []].map { guardian.admit(label: "Book table", window: 1, elements: $0) }
        #expect(admitted == [true, false, true])
    }
}
