@preconcurrency import AVFoundation
import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop
@testable import ZeusVoice

@Suite("Known issues fixed in 2.8.2")
struct KnownIssuesV282Tests {
    // MARK: - Camera

    /// The camera's permission question stays open until the test answers it.
    private func tracker() -> (GazeTracker, AsyncStream<Void>.Continuation) {
        let (answers, answer) = AsyncStream<Void>.makeStream()
        let tracker = GazeTracker(requestAccess: { for await _ in answers { return true }; return true }, makeSession: { AVCaptureSession() })
        return (tracker, answer)
    }

    @Test func theCameraStaysOffWhenSwitchedOffWhileStarting() async throws {
        let (tracker, answer) = tracker()
        async let isOn = tracker.start()
        try await Task.sleep(for: .milliseconds(50))
        tracker.stop()
        answer.yield()
        let didStart = await isOn
        #expect(!didStart && !tracker.isRunning)
    }

    @Test func theCameraStartsWhenItIsWanted() async throws {
        let (tracker, answer) = tracker()
        async let isOn = tracker.start()
        try await Task.sleep(for: .milliseconds(50))
        // Off and on again in the meantime.
        tracker.stop()
        async let isOnAgain = tracker.start()
        try await Task.sleep(for: .milliseconds(50))
        answer.yield()
        let both = await (isOn, isOnAgain)
        #expect(both.0 && both.1 && tracker.isRunning)
        tracker.stop()
        #expect(!tracker.isRunning)
    }

    // MARK: - Questions of macOS

    @Test func aCancelledQuestionDoesNotHoldUpTheTask() async {
        let question = Mutex<(@Sendable (Bool) -> Void)?>(nil)
        let task = Task { await VoiceTranscriber.answer { reply in question.withLock { $0 = reply } } }
        while question.withLock({ $0 == nil }) { await Task.yield() }
        task.cancel()
        #expect(await !task.value)
        // The late answer changes nothing.
        question.withLock { $0 }?(true)
        #expect(await VoiceTranscriber.answer { $0(true) })
        #expect(await !VoiceTranscriber.answer { $0(false) })
    }

    // MARK: - One waiting time

    @Test func aSecondTryGetsOnlyWhatIsLeft() throws {
        let now = ContinuousClock.now
        let left = try #require(CLISubscriptionHelpers.remaining(of: 45, since: now - .seconds(30)))
        #expect(left > 14 && left <= 15)
        #expect(CLISubscriptionHelpers.remaining(of: 45, since: now - .seconds(45)) == nil)
        #expect(CLISubscriptionHelpers.remaining(of: 0.5, since: now) != nil)
    }

    // MARK: - Copies of a mail

    @Test func everyCopyIsCompared() {
        func problem(_ goal: String, cc: [String] = [], bcc: [String] = [], isFinished: Bool = true) -> String? {
            MailDraftCheck.problem(in: MailDraftFields(to: ["a@x.test"], cc: cc, bcc: bcc, subject: "Hi"), goal: goal, corrections: [], isFinished: isFinished)?.message
        }
        let two = "Draft email to a@x.test, cc b@x.test and c@x.test", blind = "Draft email to a@x.test, cc b@x.test, bcc d@x.test"
        #expect(problem(two, cc: ["b@x.test", "c@x.test"]) == nil)
        #expect(problem(two, cc: ["b@x.test"])?.contains("no copy to c@x.test") == true)
        #expect(problem(two, cc: ["b@x.test", "z@x.test"])?.contains("z@x.test") == true)
        #expect(problem(blind, cc: ["b@x.test"], bcc: ["D@x.test"]) == nil)
        #expect(problem(blind, cc: ["b@x.test"])?.contains("no blind copy to d@x.test") == true)
        #expect(problem(blind, cc: ["b@x.test"], isFinished: false) == nil)
        #expect(problem(blind, cc: ["b@x.test", "d@x.test"])?.contains("d@x.test") == true, "Everybody would see a blind copy in Cc")
        #expect(problem("Draft email to a@x.test", bcc: ["z@x.test"])?.contains("Bcc field") == true)
        #expect(problem("Draft email to a@x.test", bcc: ["Me"]) == nil, "Mail can add the sender")
        for unclear in ["Draft email to a@x.test, cc my boss", "Draft email to a@x.test, cc b@x.test and Bob"] { #expect(problem(unclear, cc: ["b@x.test", "Bob"]) == nil, "\(unclear)") }
    }

    @Test func aDraftThatCannotBeReadIsMentioned() async throws {
        func run(_ draft: MailDraftFields?) async throws -> String {
            let new = UIElementSummary(elementID: 1, role: "AXButton", title: "New Message", label: "", value: "", frameX: 300, frameY: 300,
                                       frameWidth: 100, frameHeight: 20, normalizedCenterX: 300, normalizedCenterY: 300)
            return try await ScriptedRun(goal: "Create a draft in Mail to ana@example.test", app: "com.apple.mail", elements: [new], draft: draft)
                .start([.click, .type("ana@example.test"), .keys(["cmd", "s"]), .done("The draft is ready.")]).summary
        }
        let unread = try await run(nil), read = try await run(MailDraftFields(to: ["ana@example.test"], subject: "Hello"))
        #expect(unread.contains(MailDraftCheck.unreadNote) && !read.contains(MailDraftCheck.unreadNote))
    }

    // MARK: - A name that is not finished yet

    @Test func anAppOpensEarlyOnlyWhenItsNameIsFinished() {
        func early(_ text: String) -> String? { FastCommandRouter.extractEarlyAppLaunch(fromPartialTranscript: text) { ["TextEdit", "Notes", "Safari"].contains($0) } }
        #expect(early("open Safari and search") == "Safari" && early("open TextEdit, write hello") == "TextEdit" && early("open Safari then") == "Safari")
        for unfinished in ["open TextEdit", "open notepad", "open TextEdit,", "open TextEdit, no", "open TextEdit, no, open Notes", "open Safari, I mean Notes", "open TextEdit, sorry, Notes"] {
            #expect(early(unfinished) == nil, "\(unfinished)")
        }
    }

    // MARK: - A service that stopped answering

    private actor Service: VisionPlannerClient {
        private var isUp: Bool
        private(set) var asked = 0
        init(isUp: Bool) { self.isUp = isUp }
        func recover() { isUp = true }
        func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
            asked += 1
            guard isUp else { throw URLError(.timedOut) }
            return PlannerResponse(toolCalls: [ScriptedCall.done("ok").payload], assistantText: nil, modelUsed: "m", latencyMs: 1)
        }
        func ping() async throws -> PingResult { PingResult(ok: true, provider: .deepseek, model: "m", latencyMs: 1, message: "OK") }
    }

    @Test(arguments: [true, false])
    func aSilentServiceIsNotAskedAgainAtEachStep(streaming: Bool) async throws {
        let time = Mutex(ContinuousClock.now)
        let main = Service(isUp: false), broken = Service(isUp: false), spare = Service(isUp: true)
        let client = FallbackVisionPlannerClient(primaryName: "main", primary: main, fallbacks: [(.openai, "broken", broken), (.openai, "spare", spare)],
                                                 now: { time.withLock { $0 } })
        let request = PlannerRequest(
            goal: "g", step: 1, maxSteps: 5, interactionMode: .act, frame: try await SyntheticScreenCapture().capture(maxDimension: 64, blackoutBundleIDs: []),
            windowContext: WindowContextSnapshot(), elements: [], history: [], steeringDirectives: [], correctionFeedback: nil)
        func ask() async throws {
            if streaming { for try await _ in client.streamNextStep(request: request) {} } else { _ = try await client.planNextStep(request: request) }
        }
        for _ in 1...3 { try await ask() }
        let early = await (main.asked, broken.asked, spare.asked)
        #expect(early == (1, 1, 3))
        await main.recover()
        time.withLock { $0 += FallbackVisionPlannerClient.restTime }
        for _ in 1...2 { try await ask() }
        let late = await (main.asked, spare.asked)
        #expect(late == (3, 3), "The chosen service is used again once it answers")
    }
}
