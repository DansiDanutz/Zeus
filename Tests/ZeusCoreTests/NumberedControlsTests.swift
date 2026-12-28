import Foundation
import Testing
@testable import ZeusBrain
import ZeusCore
import ZeusDesktop
@testable import ZeusUI

@Suite("A control can be chosen by its number")
struct NumberedControlsTests {
    private func button(_ title: String, x: Double, y: Double = 100) -> UIElementSummary {
        UIElementSummary(elementID: 0, role: "AXButton", title: title, frameX: x, frameY: y, frameWidth: 80, frameHeight: 24,
                         normalizedCenterX: (x + 40) / display.logicalWidth * 1000, normalizedCenterY: (y + 12) / display.logicalHeight * 1000)
    }

    /// What the window holds, and which live control a click would reach. `page` stands for the tab or window.
    private struct Screen: Sendable {
        var elements: [UIElementSummary]
        var page = 1
        var snapshot: AccessibilitySnapshot {
            AccessibilitySnapshot(windowContext: WindowContextSnapshot(frontmostAppName: "App", frontmostBundleID: "app", frontmostPID: 7, windowNumber: 1),
                                  elements: elements)
        }

        func hit(_ point: CGPoint) -> AXClickTargetIdentity {
            guard let n = elements.firstIndex(where: { CGRect(x: $0.frameX, y: $0.frameY, width: $0.frameWidth, height: $0.frameHeight).contains(point) })
            else { return AXClickTargetIdentity() }
            return AXClickTargetIdentity(label: elements[n].title, role: "AXButton", pid: 7, elementIdentityHash: page * 1000 + n, matchesFocusedWindow: true,
                                         frame: CGRect(x: elements[n].frameX, y: elements[n].frameY, width: elements[n].frameWidth, height: elements[n].frameHeight))
        }
    }

    private let display = DisplayGeometry(logicalWidth: 1440, logicalHeight: 900)

    private func show(_ screen: Screen, in numbers: NumberedControls, now: ContinuousClock.Instant = .now) -> [ScreenAnnotation] {
        numbers.show(screen.snapshot, on: display, now: now, identify: screen.hit).badges
    }

    @Test(arguments: [("show numbers", NumberedControls.Command.show), ("Hey Zeus, show numbers please.", .show), ("hide numbers", .hide),
                      ("click 2", .pick(2)), ("Click number two.", .pick(2)), ("press button 12", .pick(12))])
    func commands(goal: String, command: NumberedControls.Command) {
        #expect(NumberedControls.command(in: goal) == command)
    }

    @Test(arguments: ["click Save", "show numbers in Excel", "click 2 and then 3", "press 100", "numbers"])
    func otherRequestsAreNotNumberCommands(goal: String) {
        #expect(NumberedControls.command(in: goal) == nil)
    }

    @Test func onlyNamedControlsWithRoomForABadge() {
        let chosen = NumberedControls.choose(from: [button("Back", x: 0), button("", x: 100), button("On top of Back", x: 10), button("Save", x: 200)])
        #expect(chosen.map(\.title) == ["Back", "Save"])
        #expect(NumberedControls.choose(from: (0..<60).map { button("B\($0)", x: Double($0) * 40) }).count == 48)
    }

    @Test func theNumberLeadsToItsControlOnce() {
        let numbers = NumberedControls(readingTime: .zero), screen = Screen(elements: [button("Back", x: 0), button("Save", x: 200)])
        #expect(show(screen, in: numbers).map(\.stepNumber) == [1, 2])
        #expect(numbers.currentList != nil)
        #expect(numbers.take(2, from: numbers.currentList)?.control.title == "Save")
        #expect(numbers.take(2, from: numbers.currentList) == nil)
    }

    @Test func aListThatReplacedTheOneSeenIsNotUsed() {
        let numbers = NumberedControls(readingTime: .zero)
        _ = show(Screen(elements: [button("Save", x: 200)]), in: numbers)
        let seen = numbers.currentList
        _ = show(Screen(elements: [button("Delete", x: 200)]), in: numbers)
        #expect(numbers.take(1, from: seen) == nil)
        #expect(numbers.take(1, from: numbers.currentList)?.control.title == "Delete")
        #expect(numbers.take(1, from: nil) == nil)
    }

    @Test func aRequestMeansOnlyAListThePersonCouldRead() {
        let numbers = NumberedControls(), now = ContinuousClock.now
        #expect(numbers.listSeen(now: now) == nil)
        _ = show(Screen(elements: [button("Save", x: 200)]), in: numbers, now: now)
        #expect(numbers.listSeen(now: now + .milliseconds(500)) == [])
        #expect(numbers.listSeen(now: now + .seconds(2)) == numbers.currentList)
        #expect(numbers.listSeen(now: now + .seconds(20.5)) == numbers.currentList)
        #expect(numbers.listSeen(now: now + .seconds(22)) == nil)
    }

    @Test func theReadingTimeStartsWhenTheNumbersAppear() {
        let numbers = NumberedControls(), screen = Screen(elements: [button("Save", x: 200)]), start = ContinuousClock.now
        _ = numbers.show(screen.snapshot, on: display, identify: { Thread.sleep(forTimeInterval: 0.3); return screen.hit($0) })
        #expect(numbers.listSeen(now: start + .milliseconds(1200)) == [])
        #expect(numbers.listSeen(now: .now + .seconds(2)) == numbers.currentList)
    }

    /// Another request can start before the used numbers are off the screen. It must not become a request to press a key called 2.
    @Test func rightAfterAListWasUsedANumberStillMeansThatList() {
        let numbers = NumberedControls()
        _ = show(Screen(elements: [button("Save", x: 200)]), in: numbers)
        _ = numbers.take(1, from: numbers.currentList)
        #expect(numbers.listSeen() == [])
        #expect(numbers.listSeen(now: .now + .seconds(5)) == nil)
    }

    @Test func numbersHiddenWhileTheyAreBeingMadeDoNotAppear() {
        let numbers = NumberedControls(), screen = Screen(elements: [button("Save", x: 200)])
        let made = numbers.show(screen.snapshot, on: display, identify: { _ = numbers.hide(); return screen.hit($0) })
        #expect(made.badges.isEmpty)
        #expect(numbers.currentList == nil)
    }

    /// The person says something else before the first click: the planner's own click must not be measured against the old number.
    @Test func aNumberDoesNotAffectLaterClicks() async throws {
        let numbers = NumberedControls(readingTime: .zero), screen = Screen(elements: [button("Back", x: 0), button("Save", x: 200)])
        _ = show(screen, in: numbers)
        let result = try await run("click 2", numbers: numbers, steer: "Click Back instead", plannerClicksFirst: true) { screen }
        #expect(result.plannerCalls == 2)
        #expect(result.operations.contains { $0.hasPrefix("click") })
        #expect(result.summary.contains("Done."))
    }

    @Test func aWindowThatChangedMeanwhileGetsNoNumbers() {
        let numbers = NumberedControls(), screen = Screen(elements: [button("Save", x: 200)])
        #expect(numbers.show(screen.snapshot, on: display, identify: screen.hit, isSameWindow: { false }).badges.isEmpty)
        #expect(numbers.currentList == nil)
    }

    /// The list goes away between the request and its start, for instance through another request.
    @Test func aChoiceWhoseListIsGoneNeedsNoAIAndPressesNothing() async throws {
        let numbers = NumberedControls(readingTime: .zero), screen = Screen(elements: [button("Save", x: 200)])
        _ = show(screen, in: numbers)
        let result = try await run("click 1", numbers: numbers, beforeStart: { _ = numbers.hide() }) { screen }
        #expect(result.plannerCalls == 0)
        #expect(result.operations.isEmpty)
        #expect(result.summary.contains("show numbers"))
    }

    @Test func aNumberIsOnlyGoodForItsListAndTime() {
        let now = ContinuousClock.now, screen = Screen(elements: [button("Back", x: 0), button("Save", x: 200)])
        func taken(_ number: Int, after seconds: Int = 1) -> NumberedControls.Choice? {
            let numbers = NumberedControls(readingTime: .zero)
            _ = show(screen, in: numbers, now: now)
            return numbers.take(number, from: numbers.currentList, now: now + .seconds(seconds))
        }
        #expect(taken(3) == nil)
        #expect(taken(0) == nil)
        #expect(taken(2, after: 21) == nil)
        #expect(taken(2) != nil)
    }

    @Test func onlyTheSameControlCountsEvenIfAnotherLooksTheSame() throws {
        let numbers = NumberedControls(readingTime: .zero), point = CGPoint(x: 240, y: 112)
        let screen = Screen(elements: [button("Back", x: 0), button("Save", x: 200)])
        _ = show(screen, in: numbers)
        let choice = try #require(numbers.take(2, from: numbers.currentList))
        #expect(choice.isReached(by: screen.hit(point)))
        #expect(!choice.isReached(by: Screen(elements: screen.elements, page: 2).hit(point)))
        #expect(!choice.isReached(by: Screen(elements: [button("Back", x: 0), button("Delete", x: 200)]).hit(point)))
        #expect(!choice.isReached(by: AXClickTargetIdentity(timedOut: true)))
    }

    @Test func coveredControlsAndThoseOffTheScreenGetNoNumber() {
        let numbers = NumberedControls(readingTime: .zero)
        let screen = Screen(elements: [button("Save", x: 200), button("Far", x: 1600), button("Covered", x: 400)])
        let badges = numbers.show(screen.snapshot, on: display) { $0.x > 400 && $0.x < 500 ? AXClickTargetIdentity() : screen.hit($0) }.badges
        #expect(badges.map(\.stepNumber) == [1] && badges.map(\.logicalX) == [212])
    }

    @Test func aControlUnderAnotherOneGetsNoNumber() {
        let save = button("Save", x: 200)
        let whole = CGRect(x: save.frameX, y: save.frameY, width: save.frameWidth, height: save.frameHeight)
        func hit(_ role: String, _ frame: CGRect?, _ label: String = "Save") -> Bool {
            AXClickTargetIdentity(label: label, role: role, frame: frame).belongs(to: save)
        }
        #expect(hit("AXButton", whole))
        #expect(hit("AXStaticText", whole.insetBy(dx: 5, dy: 5)))
        #expect(!hit("AXButton", whole.insetBy(dx: 5, dy: 5)))
        #expect(!hit("AXButton", whole.offsetBy(dx: 10, dy: 0)))
        #expect(!hit("AXButton", whole.insetBy(dx: -30, dy: -30)))
        #expect(!hit("AXButton", nil))
        #expect(!hit("AXButton", whole, "Delete"))
        #expect(!hit("AXCheckBox", whole))
        let long = String(repeating: "a", count: 90), cut = button(String(long.prefix(80)), x: 200)
        #expect(AXClickTargetIdentity(label: long, role: "AXButton", frame: CGRect(x: cut.frameX, y: cut.frameY, width: cut.frameWidth, height: cut.frameHeight)).belongs(to: cut))

        for x in [190.0, 200] {
            let covering = Screen(elements: [button("Delete", x: x)])
            #expect(NumberedControls().show(Screen(elements: [save]).snapshot, on: display) { covering.hit($0) }.badges.isEmpty)
        }
    }

    @Test func numbersThatWentOffTheScreenMeanNothing() {
        let numbers = NumberedControls(readingTime: .zero), screen = Screen(elements: [button("Save", x: 200)])
        let old = show(screen, in: numbers), new = show(screen, in: numbers)
        numbers.withdraw(Set(old.map(\.id)))
        #expect(numbers.currentList != nil)
        numbers.withdraw(Set(new.map(\.id)))
        #expect(numbers.currentList == nil)
    }

    @Test @MainActor func clearingTheDrawingsInTheAppWithdrawsTheNumbers() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = AppController(configStore: ConfigStore(configURL: root.appendingPathComponent("config.json")),
                                learningStore: SelfLearningStore(memoryURL: root.appendingPathComponent("memory.json")))
        app.annotations = show(Screen(elements: [button("Save", x: 200)]), in: .shared)
        #expect(NumberedControls.shared.currentList != nil)
        app.clearAnnotations()
        #expect(NumberedControls.shared.currentList == nil)

        // Two requests at once: the older list's events arrive after the newer list, in any order.
        let old = show(Screen(elements: [button("Save", x: 200)]), in: .shared)
        let new = show(Screen(elements: [button("Open", x: 200)]), in: .shared)
        let planned = ScreenAnnotation(style: .step, logicalX: 1, logicalY: 1, stepNumber: 1, label: "")
        for badge in new + old + [planned] { app.handle(event: .annotated(badge), from: nil) }
        for badge in old { app.handle(event: .annotationErased(id: badge.id), from: nil) }
        #expect(app.annotations.map(\.id) == (new + [planned]).map(\.id))
        #expect(NumberedControls.shared.currentList != nil)
        app.clearAnnotations()
    }

    @Test func everyNumberStaysVisibleAndDrawingsKeepTheirLimit() {
        let numbers = (1...48).map { ScreenAnnotation(style: .step, logicalX: 0, logicalY: 0, stepNumber: $0, label: "", ttlSeconds: 20) }
        let drawings = (1...13).map { ScreenAnnotation(style: .step, logicalX: 0, logicalY: 0, stepNumber: $0, label: "Step", ttlSeconds: 20) }
        #expect(ScreenAnnotation.overflow(in: numbers).isEmpty)
        #expect(ScreenAnnotation.overflow(in: numbers + drawings) == [drawings[0].id])
        #expect(ScreenAnnotation.overflow(in: numbers + [ScreenAnnotation(style: .step, logicalX: 0, logicalY: 0, stepNumber: 1, label: "", ttlSeconds: 20)]) == [numbers[0].id])
    }

    @Test(arguments: [true, false]) func showingAndClickingNeedNoAI(sharesNames: Bool) async throws {
        let numbers = NumberedControls(readingTime: .zero), screen = Screen(elements: [button("Back", x: 0), button("Save", x: 200)])
        let shown = try await run("show numbers", numbers: numbers) { screen }
        #expect(shown.badges == 2)
        #expect(shown.plannerCalls == 0)
        #expect(shown.operations.isEmpty)
        let list = numbers.currentList
        let again = try await run("show numbers", numbers: numbers) { screen }
        #expect(again.erased == list)
        #expect(!again.clearedAll)
        let newList = numbers.currentList
        let clicked = try await run("click 2", numbers: numbers, sharesNames: sharesNames) { screen }
        #expect(clicked.erased == newList)
        #expect(!clicked.clearedAll)
        #expect(clicked.plannerCalls == 0)
        #expect(clicked.summary == (sharesNames ? "Pressed number 2, “Save”." : "Pressed number 2."))
        #expect(clicked.operations.map { $0.prefix(5) } == ["move(", "click"])
    }

    /// The window changes before the n-th look at the control: right away, or while the person is asked.
    @Test(arguments: [1, 2, 3]) func aWindowThatChangesMeanwhileIsNotClicked(look: Int) async throws {
        let numbers = NumberedControls(readingTime: .zero), screen = Screen(elements: [button("Save", x: 200)])
        _ = show(screen, in: numbers)
        let looks = LockedCount()
        let result = try await run("click 1", numbers: numbers, identify: { point in
            looks.add()
            return (looks.value < look ? screen : Screen(elements: screen.elements, page: 2)).hit(point)
        }) { screen }
        // The new numbers look at the control as well.
        #expect(looks.value > look)
        #expect(result.badges == 1)
        #expect(numbers.currentList?.isEmpty == false)
        #expect(!result.operations.contains { $0.hasPrefix("click") })
        #expect(result.plannerCalls == 0)
        #expect(result.summary.contains("show numbers"))
    }

    /// Pressing without the pointer looks at a point again and may reach another control there.
    @Test func aChosenControlIsNotPressedThroughAPoint() async throws {
        let numbers = NumberedControls(readingTime: .zero), screen = Screen(elements: [button("Save", x: 200)])
        _ = show(screen, in: numbers)
        let presses = LockedCount()
        let result = try await run("click 1", numbers: numbers, pressAtPoint: { _, _ in presses.add(); return true }) { screen }
        #expect(presses.value == 0)
        #expect(result.operations.contains { $0.hasPrefix("click") })
        #expect(result.summary == "Pressed number 1, “Save”.")
        #expect(result.succeeded && result.ending == "completed")
    }

    /// "Nothing was pressed" is no success, neither for the person nor for a program that asked.
    @Test func aNumberThatIsGoneIsNoSuccess() async throws {
        let numbers = NumberedControls(readingTime: .zero), screen = Screen(elements: [button("Save", x: 200)])
        _ = show(screen, in: numbers)
        let missing = try await run("click 7", numbers: numbers) { screen }
        #expect(missing.summary.contains("Nothing was pressed"))
        #expect(!missing.succeeded && missing.ending == "stopped")
        _ = show(screen, in: numbers)
        let changed = try await run("click 1", numbers: numbers) { Screen(elements: [button("Delete", x: 200)]) }
        #expect(changed.summary.contains("Nothing was pressed"))
        #expect(!changed.succeeded && changed.ending == "stopped")
        // The new list means what the window shows now, and only what the person chooses from it.
        #expect(changed.badges == 1 && missing.badges == 1)
        #expect(numbers.take(1, from: numbers.currentList)?.control.title == "Delete")
        #expect(!(missing.operations + changed.operations).contains { $0.hasPrefix("click") })
    }

    /// While Zeus asks for approval, the person pauses and goes on without saying anything new: the bare number must not reach the AI.
    @Test func anUnusedNumberEndsTheRequest() async throws {
        let numbers = NumberedControls(readingTime: .zero), screen = Screen(elements: [button("Save", x: 200)])
        _ = show(screen, in: numbers)
        let result = try await run("click 1", numbers: numbers, pausesWhenAsked: true, plannerClicksFirst: true) { screen }
        #expect(result.plannerCalls == 0)
        #expect(!result.operations.contains { $0.hasPrefix("click") })
        #expect(result.summary.contains("show numbers"))
        #expect(!result.succeeded)
    }

    private final class Planner: VisionPlannerClient {
        let calls = LockedCount()
        let clicksFirst: Bool
        init(clicksFirst: Bool) { self.clicksFirst = clicksFirst }
        func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
            calls.add()
            if clicksFirst, calls.value == 1 {
                return PlannerResponse(toolCalls: [ToolCallPayload(name: "click", argumentsJSON: #"{"x":27.8,"y":124.4}"#)], assistantText: nil, modelUsed: "mock", latencyMs: 1)
            }
            return PlannerResponse(toolCalls: [ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Done."}"#)], assistantText: nil, modelUsed: "mock", latencyMs: 1)
        }
        func ping() async throws -> PingResult { PingResult(ok: true, provider: .deepseek, model: "mock", latencyMs: 1, message: "OK") }
    }

    /// Something can happen while Zeus looks at the screen for the first time.
    private actor Capturer: ScreenCapturing {
        private var action: (@Sendable () async -> Void)?
        func beforeFirstCapture(_ action: @escaping @Sendable () async -> Void) { self.action = action }
        func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame {
            let first = action
            action = nil
            await first?()
            return try await SyntheticScreenCapture().capture(maxDimension: maxDimension, blackoutBundleIDs: blackoutBundleIDs)
        }
    }

    private actor Once {
        private var action: (@Sendable () async -> Void)?
        func set(_ action: @escaping @Sendable () async -> Void) { self.action = action }
        func run() async {
            let first = action
            action = nil
            await first?()
        }
    }

    private final class LockedCount: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func add() { lock.withLock { count += 1 } }
    }

    private func run(_ goal: String, numbers: NumberedControls, sharesNames: Bool = true, beforeStart: () -> Void = {},
                     steer: String? = nil, pausesWhenAsked: Bool = false, plannerClicksFirst: Bool = false,
                     pressAtPoint: (@Sendable (CGPoint, String?) -> Bool)? = nil,
                     identify: (@Sendable (CGPoint) -> AXClickTargetIdentity)? = nil, read: @escaping @Sendable () -> Screen) async throws
        -> (summary: String, badges: Int, erased: Set<String>, clearedAll: Bool, plannerCalls: Int, operations: [String], succeeded: Bool, ending: String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var config = ZeusConfig()
        config.interactionMode = .act
        config.reviewMode = pausesWhenAsked ? .always : .never
        config.selfLearningEnabled = false
        config.maxSteps = 4
        config.preferBackgroundAXClicks = pressAtPoint != nil
        config.includeAccessibilityContext = sharesNames
        let driver = DryRunInputDriver()
        let planner = Planner(clicksFirst: plannerClicksFirst)
        let capturer = Capturer()
        let pauser = Once()
        let session = AgentSession(
            goal: goal, config: config, planner: planner, capturer: capturer, inputDriver: driver,
            auditLogger: AuditLogger(logURL: root.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in read().snapshot }, ocrProvider: { _, _ in [] }, sessionsDirectory: root.appendingPathComponent("sessions"),
            backgroundPressProvider: pressAtPoint ?? { _, _ in false },
            numberedControls: numbers,
            clickTargetIdentityInspector: identify ?? { read().hit($0) },
            confirmationHandler: { _ in await pauser.run(); return true }, screenLockChecker: { false }, keyboardFocusEnsurer: { _ in true }
        )
        beforeStart()
        if pausesWhenAsked { await pauser.set { await session.pause(); await session.resume() } }
        if let steer { await capturer.beforeFirstCapture { await session.steer(steer) } }
        async let outcome = session.run()
        var badges = 0, erased: Set<String> = [], clearedAll = false, ending = ""
        for await event in session.events {
            switch event {
            case .annotated: badges += 1
            case let .annotationErased(id): erased.insert(id)
            case .annotationsCleared: clearedAll = true
            case .completed: ending = "completed"
            case .stopped: ending = "stopped"
            default: break
            }
        }
        let (summary, succeeded) = switch await outcome {
        case let .success(text): (text, true)
        case let .failure(error): (error.localizedDescription, false)
        }
        return (summary, badges, erased, clearedAll, planner.calls.value, await driver.recordedOperations, succeeded, ending)
    }
}
