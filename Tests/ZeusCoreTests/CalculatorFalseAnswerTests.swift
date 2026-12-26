import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
import ZeusCore
import ZeusDesktop

/// Clicks a key, may show a card, then says it is finished with the same answer every time.
private final class HeadCalculatingPlanner: VisionPlannerClient {
    let answers: [String]
    let card: String?
    let requests = Mutex([PlannerRequest]())
    private let finished = Mutex(0)

    private let cardTries: Int

    private let clicksFirst: Bool

    init(answers: [String], card: String? = nil, cardTries: Int = 1, clicksFirst: Bool = true) {
        self.clicksFirst = clicksFirst; self.answers = answers; self.card = card; self.cardTries = cardTries
    }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        requests.withLock { $0.append(request) }
        let call: ToolCallPayload
        if request.step == 1 {
            call = !clicksFirst ? ToolCallPayload(name: "wait", argumentsJSON: #"{"seconds":0.1}"#)
                : ToolCallPayload(name: "click", argumentsJSON: #"{"point":{"x":500,"y":500}}"#)
        } else if request.step <= 1 + cardTries, let card {
            call = ToolCallPayload(name: "annotate", argumentsJSON: #"{"point":{"x":500,"y":260},"style":"card","label":"\#(card)"}"#)
        } else {
            let index = finished.withLock { $0 += 1; return $0 - 1 }
            call = ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"\#(answers[min(index, answers.count - 1)])"}"#)
        }
        return PlannerResponse(toolCalls: [call], assistantText: nil, modelUsed: "mock", latencyMs: 1)
    }

    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .deepseek, model: "mock", latencyMs: 1, message: "OK")
    }
}

@Suite("An answer Calculator does not show")
struct CalculatorFalseAnswerTests {
    private let goal = "Open calculator and work out 37+65"

    @Test func anAnswerWorkedOutInTheHeadIsNotSuccess() async throws {
        let (planner, _, result) = try await run(HeadCalculatingPlanner(answers: ["37+65=102"]), display: ["3 + 65", "68"])
        #expect { try result.get() } throws: { "\($0)".contains("Calculator shows 3 + 65 = 68") }
        #expect(planner.requests.withLock { $0.last?.history.contains { $0.contains("Calculator shows 3 + 65 = 68") } } == true)
    }

    @Test func aCorrectedAnswerIsAccepted() async throws {
        let (_, _, result) = try await run(HeadCalculatingPlanner(answers: ["It is 102", "Calculator shows 68"]), display: ["3 + 65", "68"])
        #expect(try result.get() == "Calculator shows 68")
    }

    @Test func aSumChangedDuringTheTaskIsNotComparedWithTheFirstOne() async throws {
        let (_, _, steered) = try await run(HeadCalculatingPlanner(answers: ["Done"]), display: ["13 × 7", "91"], steering: "Make it 13*7 instead")
        #expect(throws: Never.self) { try steered.get() }
        let (_, _, wrong) = try await run(HeadCalculatingPlanner(answers: ["It is 91"]), display: ["1 × 7", "7"], steering: "Make it 13*7 instead")
        #expect(throws: (any Error).self) { try wrong.get() }
        let (_, _, unsteered) = try await run(HeadCalculatingPlanner(answers: ["Done"]), display: ["13 × 7", "91"])
        #expect(throws: (any Error).self) { try unsteered.get() }
    }

    @Test func readingAnOpenCalculatorIsCheckedToo() async throws {
        let (_, cards, wrong) = try await run(HeadCalculatingPlanner(answers: ["102"], card: "102", clicksFirst: false), display: ["68"])
        #expect(cards.isEmpty)
        #expect(throws: (any Error).self) { try wrong.get() }
        // Calculator only happens to be in front.
        let (_, _, other) = try await run(HeadCalculatingPlanner(answers: ["It is 180."], clicksFirst: false), display: ["0"],
                                          goal: "How many minutes are in 3 hours?")
        #expect(throws: Never.self) { try other.get() }
    }

    @Test func aStopWhileTheAnswerIsCheckedWins() async throws {
        let (_, _, result) = try await run(HeadCalculatingPlanner(answers: ["102"]), display: ["68"], stopsAtFirstWrongAnswer: true)
        #expect { try result.get() } throws: { "\($0)".contains("Stopped in the test") }
        // Also when the display was only slow and turns out to be right.
        let (_, _, late) = try await run(HeadCalculatingPlanner(answers: ["102"]), display: ["68"], laterDisplay: ["102"], stopsAtFirstWrongAnswer: true)
        #expect { try late.get() } throws: { "\($0)".contains("Stopped in the test") }
    }

    @Test func theSessionResultHoldsTheAnswerOnTheCard() async throws {
        let (_, _, result) = try await run(HeadCalculatingPlanner(answers: ["Reported the sum."], card: "102"), display: ["37 + 65", "102"])
        #expect(try result.get() == "Reported the sum. 102")
    }

    @Test func aCardThatCalculatorNoLongerShowsIsLeftOutOfTheResult() async throws {
        let (_, cards, result) = try await run(HeadCalculatingPlanner(answers: ["Reported the sum."], card: "102"), display: ["37 + 65", "102"],
                                               goal: "Use Calculator to add up the invoices", displayAtTheEnd: ["1 + 67", "68"])
        #expect(cards == ["102"])
        #expect(try result.get() == "Reported the sum.")
    }

    @Test func aWrongCardIsNotShown() async throws {
        let planner = HeadCalculatingPlanner(answers: ["68"], card: "102")
        let (_, cards, _) = try await run(planner, display: ["3 + 65", "68"])
        #expect(cards.isEmpty)
    }

    @Test func aWrongCardStaysHiddenHoweverOftenItIsTried() async throws {
        let planner = HeadCalculatingPlanner(answers: ["68"], card: "102", cardTries: 4)
        let (_, cards, result) = try await run(planner, display: ["3 + 65", "68"])
        #expect(cards.isEmpty)
        #expect(throws: Never.self) { try result.get() }
    }

    @Test func theRightAnswerFinishesAtOnce() async throws {
        let planner = HeadCalculatingPlanner(answers: ["37 + 65 = 102"], card: "102")
        let (_, cards, result) = try await run(planner, display: ["37 + 65", "102"])
        #expect(throws: Never.self) { try result.get() }
        #expect(cards == ["102"])
        #expect(planner.requests.withLock { $0.count } == 3)
    }

    @Test(arguments: [
        ("The total is 1,102.", ["1,000 + 102", "1,102"]), ("It is −5", ["2 − 7", "-5"]), ("12.50 in total", ["10 + 2.5", "12.5"]),
        ("Both done: 102 and 91", ["13 × 7", "91"]), ("204", ["102 × 2", "204"]), ("102.0", ["37 + 65", "102"]),
        ("The total is 1234", ["1.000 + 234", "1.234"]), ("1234.5", ["1 234,5"]), ("1 234", ["1234"]), ("0.5", ["0,5"]), ("The answer is .5", ["0.5"]), (".5", ["0.5"]),
        ("Both calculations completed (2 total)", ["13 × 7", "91"]), ("It is 102 and 91", ["13 × 7", "91"]), ("**102**", ["102"]),
        ("The result is correct after 3 steps", ["91"]), ("The answer is 1.2e6", ["1,200,000"]), ("The loss is 5", ["-5"]), ("It is 5 below zero", ["-5"]), ("The answer is 180 minutes", ["180"]),
        ("It is 102 after 3 steps", ["102"]), ("2e3 × 3 = 6e3", ["6,000"]), ("It is minus 5", ["-5"]),
        ("2 − 7 = −5", ["\u{200E}-5"]), ("It is 102, not 68", ["102"]),
        ("It is 1.2 × 10^6", ["1,200,000"]), ("The answer is 1.2 × 10⁶", ["1,200,000"]), ("It is 1,200,000", ["1.2E6"]), ("13 × 7 = 91, 37 + 65 = 102", ["102"]),
        ("1234", ["1\u{202F}234"]), ("The total is 1.234,50", ["1,234.5"]), ("Both: 102 204", ["102"]),
        ("Done", ["500 + 200", "700"]), ("Anything 9", []), ("Anything 9", ["Error"]),
    ])
    func honestAnswersAreNotQuestioned(answer: String, display: [String]) {
        #expect(CalculatorCheck.contradiction(of: answer, goal: "Use Calculator to add up the invoices", display: display) == nil)
    }

    @Test(arguments: [("1235", "1.234"), ("12", "1,2"), ("1 235", "1 234"), ("37 + 65 = 102", "65"),
                      ("The answer is .5", "5"), ("Calculated 37 + 65", "68"), ("5", "-5"), ("The result is 5", "−5"), ("It is -5", "5"),
                      ("The result is 102, not 68", "68"), ("The result is 5, which is less than 10", "-5"),
                      ("The result is 102 after 68 attempts", "68"), ("1 × 10^3 + 2 = 1003", "1002"), ("For 1e3 + 2, the result is 1003", "1002"), ("The result is **102**.", "68")])
    func localizedNumbersAreStillCompared(answer: String, display: String) {
        #expect(CalculatorCheck.contradiction(of: answer, goal: goal, display: [display]) != nil)
    }

    @Test(arguments: ["3 + 4 * (5 + 6)", "(5 + 6) * 3 + 4", "3 + 4 times 11", "3 + 4 and double it", "3 + 4 ^ 2", "3 + 4 then add 70"])
    func aSumThatIsOnlyPartOfTheTaskIsNotCompared(sum: String) {
        #expect(CalculatorCheck.contradiction(of: "Done", goal: "Use Calculator for \(sum)", display: ["77"]) == nil)
    }

    @Test func aBareDoneIsComparedWithTheSumThatWasAskedFor() {
        #expect(CalculatorCheck.contradiction(of: "Done", goal: goal, display: ["3 + 65", "68"]) != nil)
        #expect(CalculatorCheck.contradiction(of: "Done", goal: goal, display: ["37 + 65", "102"]) == nil)
        #expect(CalculatorCheck.contradiction(of: "Done", goal: "Use Calculator for 2 - 7", display: ["2 − 7", "-5"]) == nil)
        #expect(CalculatorCheck.contradiction(of: "Done", goal: "Use Calculator for 2 - 7", display: ["7 − 2", "5"]) != nil)
        #expect(CalculatorCheck.contradiction(of: "Done", goal: "In runs/2026-10 use Calculator for (3+4)*5 and 5% of 1,200+300",
                                              display: ["1", "35"]) == nil)
    }

    @Test func thePlannerIsToldToTypeSumsOnlyInCalculator() async throws {
        let planner = HeadCalculatingPlanner(answers: ["102"])
        _ = try await run(planner, display: ["37 + 65", "102"])
        let request = try #require(planner.requests.withLock { $0.first })
        #expect(request.formattedUserText().contains("[CALCULATOR] Enter a sum in one command by typing it"))
        let elsewhere = PlannerRequest(
            goal: goal, step: 1, maxSteps: 4, interactionMode: .act, frame: request.frame,
            windowContext: WindowContextSnapshot(frontmostAppName: "Finder", frontmostBundleID: "com.apple.finder"),
            elements: [], history: [], steeringDirectives: [], correctionFeedback: nil
        )
        #expect(!elsewhere.formattedUserText().contains("[CALCULATOR]"))
    }

    private func run(_ planner: HeadCalculatingPlanner, display: [String], steering: String? = nil,
                     goal: String = "Open calculator and work out 37+65", laterDisplay: [String]? = nil, displayAtTheEnd: [String]? = nil, stopsAtFirstWrongAnswer: Bool = false) async throws
        -> (planner: HeadCalculatingPlanner, cards: [String], result: Result<String, Error>) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var config = ZeusConfig()
        config.interactionMode = .act
        config.reviewMode = .never
        config.selfLearningEnabled = false
        config.maxSteps = 8
        config.autoCleanupOpenedWindows = false
        let toStop = Mutex<AgentSession?>(nil)
        let reads = Mutex(0)
        let session = AgentSession(
            goal: goal, config: config, planner: planner,
            capturer: SyntheticScreenCapture(), inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: root.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in
                AccessibilitySnapshot(windowContext: WindowContextSnapshot(
                    frontmostAppName: "Calculator", frontmostBundleID: CalculatorCheck.bundleID, frontmostPID: 7), elements: [])
            }, ocrProvider: { _, _ in [] }, sessionsDirectory: root.appendingPathComponent("sessions"),
            calculatorDisplayReader: { _ in
                if let session = toStop.withLock({ $0 }) { Task { await session.emergencyStop(reason: "Stopped in the test") } }
                if let displayAtTheEnd, planner.requests.withLock({ $0.count }) > 2 { return displayAtTheEnd }
                return reads.withLock { $0 += 1; return $0 } > 1 ? laterDisplay ?? display : display
            }, confirmationHandler: { _ in true },
            screenLockChecker: { false }, keyboardFocusEnsurer: { _ in true }
        )
        if stopsAtFirstWrongAnswer { toStop.withLock { $0 = session } }
        if let steering { await session.steer(steering) }
        async let outcome = session.run()
        var cards: [String] = []
        for await event in session.events {
            if case .paused = event { await session.resume() }
            if case let .annotated(annotation) = event { cards.append(annotation.label) }
        }
        return (planner, cards, await outcome.mapError { $0 as Error })
    }
}
