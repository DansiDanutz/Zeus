import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop

struct NamedClickTests {
    private static func control(_ id: Int, _ title: String, x: Double, role: String = "AXButton") -> UIElementSummary {
        UIElementSummary(elementID: id, role: role, title: title, frameX: x, frameY: 300, frameWidth: 100, frameHeight: 20,
                         normalizedCenterX: x + 50, normalizedCenterY: 310)
    }

    private static let allow = control(1, "Allow", x: 420), refuse = control(2, "Don\u{2019}t Allow", x: 300)

    private func check(_ name: String, x: Double, y: Double = 310, in elements: [UIElementSummary] = [allow, refuse], live: String? = nil) -> NamedClick.Verdict {
        NamedClick.check(name: name, at: CGPoint(x: x, y: y), in: elements, screenWidth: 1000) { _ in live }
    }

    @Test func aClickGoesToTheControlItNames() {
        #expect(check("Allow", x: 450) == .keep)
        #expect(check("allow", x: 395) == .move(Self.allow), "in Don't Allow, but Allow is right beside it")
        #expect(check("Allow", x: 450, y: 345) == .move(Self.allow), "just below")
        #expect(check("Allow", x: 310, in: [Self.refuse]) == .other("Don\u{2019}t Allow"))
        #expect(check("Allow", x: 305) == .other("Don\u{2019}t Allow"), "too far to be moved")
        #expect(check("Don't Allow", x: 350) == .keep)
    }

    @Test func aDoubtfulNameChangesNothing() {
        let delete = Self.control(3, "Move to Trash", x: 300)
        #expect(check("trash icon", x: 350, in: [delete]) == .keep)
        #expect(check("Save", x: 350, in: [Self.control(3, "Save draft", x: 300)]) == .keep)
        #expect(check("−", x: 350, in: [Self.control(3, "Subtract", x: 300)]) == .keep)
        #expect(check("OK", x: 350, in: [Self.control(3, "好", x: 300)]) == .keep)
        #expect(check("Name", x: 350, in: [Self.control(3, "Ana", x: 300, role: "AXTextField")]) == .keep, "a field shows its value")
        #expect(check("Save", x: 900) == .keep, "nothing is known there")
        #expect(check(" ", x: 350) == .keep)
        // Two of that name, neither clearly the nearer one.
        #expect(check("Edit", x: 415, in: [Self.control(3, "Edit", x: 300), Self.control(4, "Edit", x: 430)]) == .keep)
    }

    @Test func whatIsOnTheScreenNowCountsMoreThanTheList() {
        #expect(check("Allow", x: 350, live: "Allow") == .keep)
        #expect(check("Allow", x: 395, live: "Later") == .keep, "the list is out of date")
        #expect(check("Allow", x: 310, in: [Self.refuse], live: "Don't Allow") == .other("Don\u{2019}t Allow"))
    }

    @Test func aPositionCanCarryAName() throws {
        func target(_ line: String) -> String? { StreamCommandParser.parse(line: line)?.summary }
        #expect(target("click 458 656 \"Save\"") == "click (458, 656) \"Save\"")
        #expect(target("click 458 656 \"Save\" right") == "right-click (458, 656) \"Save\"")
        #expect(target("double 10 20 \"notes.txt\"") == "double-click (10, 20) \"notes.txt\"")
        #expect(target("click 458 656 \" \"") == "click (458, 656)")
        #expect(target("click 458 \"Save\"") == nil && target("click \"Save\"") == "click \"Save\"")
        for json in [#"{"target":{"point":{"x":5,"y":6}},"name":"Save"}"#, #"{"x":5,"y":6,"name":"Save"}"#] {
            let args = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            #expect(try ActionParser.parseAction(name: "click", args: args).summary == "click (5, 6) \"Save\"")
        }
        #expect(try JSONDecoder().decode(PointSpec.self, from: Data(#"{"x":1,"y":2,"unit":"auto"}"#.utf8)).name == nil, "older session files")
    }

    @Test func theSessionAimsAgainOrMoves() async throws {
        let missed = try await ScriptedRun(goal: "Allow the app to go on", elements: [Self.refuse], hit: { _ in nil }).start([.namedClick(x: 276, y: 276, "Allow"), .done("Done.")])
        #expect(missed.clicks == 0 && missed.hints.contains { $0.contains("would press") }, "\(missed)")
        let moved = try await ScriptedRun(goal: "Allow the app to go on", elements: [Self.allow, Self.refuse], hit: { _ in nil }).start([.namedClick(x: 351, y: 276, "Allow"), .done("Done.")])
        #expect(moved.operations.contains { $0.hasPrefix("click") && $0.contains("470") }, "\(moved)")
    }

    // MARK: - Forms

    private static let save = control(1, "Save draft", x: 300)
    private static let filled = ["Name: Ana", "City: Cluj", "Years: 7", "Referral code: ABC1", "Start: empty"]

    @Test func aLongFormIsLookedOverOnceBeforeItIsSaved() async throws {
        let page: @Sendable (Int) -> WindowText = { _ in WindowText(fields: Self.filled) }
        let outcome = try await ScriptedRun(goal: "Fill in the application form from my CV", elements: [Self.save], page: page).start([.click, .click, .done("Saved.")])
        #expect(outcome.clicks == 1 && outcome.hints.count { $0.contains("Not pressed yet") } == 1, "\(outcome)")
        #expect(outcome.hints.contains { $0.contains("Referral code: ABC1") })
        let short = try await ScriptedRun(goal: "Sign in", elements: [Self.save], page: { _ in WindowText(fields: ["Name: Ana", "City: Cluj"]) }).start([.click, .done("Done.")])
        #expect(short.clicks == 1 && !short.hints.contains { $0.contains("Not pressed yet") })
    }

    /// Safari sends the whole form when Return is pressed on a list that has just closed.
    @Test(arguments: [("AXPopUpButton", true), ("AXCheckBox", true), ("AXTextField", true), ("AXTextArea", false), ("AXMenuItem", false)])
    func returnDoesNotSendAHalfFilledForm(role: String, isHeld: Bool) async throws {
        var run = ScriptedRun(goal: "Fill in the application form from my CV", page: { _ in WindowText(fields: Self.filled) })
        run.focusedRole = role
        let outcome = try await run.start([.keys(["enter"]), .wait, .done("Filled in.")])
        #expect(outcome.hints.contains { $0.contains("Return can send") } == isHeld, "\(role): \(outcome)")
        #expect(outcome.operations.contains { $0.hasPrefix("hotkey") } == !isHeld, "\(role): \(outcome)")
        let meant = try await run.start([.keys(["enter"]), .keys(["enter"]), .done("Sent.")])
        #expect(meant.operations.contains { $0.hasPrefix("hotkey") }, "pressed again on purpose")
    }

    @Test func theTextIsTypedWithoutTheReturn() async throws {
        var run = ScriptedRun(goal: "Fill in the application form from my CV", page: { _ in WindowText(fields: Self.filled) })
        run.focusedRole = "AXIncrementor"
        let outcome = try await run.start([.write("05012027"), .done("Filled in.")])
        #expect(outcome.operations.contains { $0.contains("05012027") && !$0.lowercased().contains("submit:true") }, "\(outcome)")
        #expect(outcome.hints.contains { $0.contains("Return can send") })
    }

    @Test func aFieldIsFilledByItsNumber() async throws {
        #expect(StreamCommandParser.parseAll(line: "type #12 \"Ana Pop\"").map(\.summary) == ["click #12", "type \"Ana Pop\""])
        #expect(StreamCommandParser.parseAll(line: "type @\"First name\" \"Ana\" +enter").map(\.summary) == ["click \"First name\"", "type \"Ana\" + Enter"])
        #expect(StreamCommandParser.parseAll(line: "type \"Ana\"").count == 1 && StreamCommandParser.parseAll(line: "type #x \"Ana\"").isEmpty)
        #expect(StreamCommandParser.isMalformedCommand(line: "type #x \"Ana\"") && !StreamCommandParser.isMalformedCommand(line: "type #1 \"Ana\""))
    }

    /// A form that goes on below the window is filled in one turn; places read before the scrolling are not used again.
    @Test func thePageScrollsToAFieldOutOfView() async throws {
        func field(_ id: Int, _ title: String, y: Double, hidden: Bool) -> UIElementSummary {
            let field = UIElementSummary(elementID: id, role: "AXTextField", title: title, frameX: 300, frameY: y, frameWidth: 200, frameHeight: 20, normalizedCenterX: 400, normalizedCenterY: 500)
            return hidden ? field.outOfView : field
        }
        var run = ScriptedRun(goal: "Fill in the form", elements: [field(1, "Name", y: 300, hidden: false), field(2, "City", y: 1900, hidden: true), field(3, "School", y: 400, hidden: false)])
        run.revealed = { $0.title == "City" ? CGPoint(x: 400, y: 700) : $0.title == "School" ? CGPoint(x: 400, y: 110) : nil }
        let outcome = try await run.start([.turn([.fill(1, "Ana"), .fill(2, "Cluj"), .fill(3, "UBB")]), .done("Filled in.")])
        #expect(outcome.operations.filter { $0.hasPrefix("click") }.map { $0.prefix(15) } == ["click(400, 310,", "click(400, 700,", "click(400, 110,"], "\(outcome)")
        run.revealed = { _ in nil }
        let blocked = try await run.start([.fill(2, "Cluj"), .done("Filled in.")])
        #expect(blocked.clicks == 0 && blocked.hints.contains { $0.contains("out of view") } && !blocked.operations.contains { $0.contains("Cluj") }, "\(blocked)")
    }

    /// A click that just missed "Format" in the menu bar hit the desktop and brought the Finder to the front.
    @Test func aMissedMenuTitleIsStillReached() async throws {
        var run = ScriptedRun(goal: "Open the Format menu")
        run.hit = { $0.y < 25 ? "Format" : nil }
        run.menuTitles = [UIElementSummary(elementID: 0, role: "AXMenuBarItem", title: "Format", frameX: 90, frameY: 0, frameWidth: 40, frameHeight: 24, normalizedCenterX: 0, normalizedCenterY: 0)]
        let near = try await run.start([.namedClick(x: 100, y: 30, "Format"), .done("Open.")])
        #expect(near.operations.contains { $0.hasPrefix("click(110, 12,") }, "\(near)")

        run.menuTitles = []
        run.behind = { _ in WindowOwner(bundleID: "com.apple.finder", name: "Finder", windowNumber: 0) }
        let missed = try await run.start([.namedClick(x: 100, y: 30, "Format"), .done("Open.")])
        #expect(missed.clicks == 0, "\(missed)")
        #expect(try await run.start([.rightClick, .done("Done.")]).operations.contains { $0.lowercased().contains("click") })
    }

    /// Scrolling changes the person's page: never in Guide mode, and not when another window came in front.
    @Test func thePageOnlyScrollsWhenInputIsAllowed() async throws {
        let field = UIElementSummary(elementID: 2, role: "AXTextField", title: "City", frameX: 300, frameY: 1900, frameWidth: 200, frameHeight: 20, normalizedCenterX: 400, normalizedCenterY: 500).outOfView
        let scrolls = Mutex(0)
        var run = ScriptedRun(goal: "Fill in the city", elements: [field])
        run.revealed = { _ in scrolls.withLock { $0 += 1 }; return CGPoint(x: 400, y: 700) }
        run.interactionMode = .guide
        let guided = try await run.start([.fill(2, "Cluj"), .done("Scroll down to City.")])
        #expect(scrolls.withLock { $0 } == 0 && guided.clicks == 0 && guided.hints.contains { $0.contains("Tell the person to scroll") }, "\(guided)")

        run.interactionMode = .act
        let first = UIElementSummary(elementID: 1, role: "AXButton", title: "Next", frameX: 300, frameY: 300, frameWidth: 200, frameHeight: 20, normalizedCenterX: 400, normalizedCenterY: 500)
        run.elements = [first, field]
        let isOtherWindow = Mutex(false)
        run.windowNow = { isOtherWindow.withLock { $0 } ? 10 : 9 }
        run.driver = SlowDriver { isOtherWindow.withLock { $0 = true } }
        _ = try await run.start([.turn([.click, .fill(2, "Cluj")]), .done("Done.")])
        #expect(scrolls.withLock { $0 } == 0)
        isOtherWindow.withLock { $0 = false }
        run.driver = nil
        _ = try await run.start([.fill(2, "Cluj"), .done("Filled in.")])
        #expect(scrolls.withLock { $0 } == 1)
    }

    @Test func thePlannerSeesTheWholeForm() throws {
        func control(_ role: String, _ id: Int) -> UIElementSummary {
            UIElementSummary(elementID: id, role: role, title: "T\(id)", frameX: 0, frameY: 0, frameWidth: 9, frameHeight: 9, normalizedCenterX: 1, normalizedCenterY: 1)
        }
        #expect(WebPageControls.keepsRest([control("AXTextField", 1), control("AXPopUpButton", 2)], seen: [control("AXTextField", 3)]))
        #expect(!WebPageControls.keepsRest([control("AXButton", 1), control("AXTextField", 2)], seen: [control("AXTextField", 3)]))
        #expect(WebPageControls.choose(page: [control("AXTextField", 1), control("AXTextField", 2).outOfView], toolbar: []).map(\.isOutOfView) == [nil, true])
    }

    @Test func anOldStepLimitFollowsTheDefault() throws {
        func limit(_ json: String) throws -> Int { try JSONDecoder().decode(ZeusConfig.self, from: Data(json.utf8)).maxSteps }
        #expect(try limit(#"{"maxSteps":20}"#) == 30 && limit(#"{"maxSteps":12}"#) == 12)
        #expect(try limit(#"{"maxSteps":20,"hasChosenStepLimit":true}"#) == 20)
        var chosen = ZeusConfig()
        chosen.maxSteps = 20
        #expect(try JSONDecoder().decode(ZeusConfig.self, from: JSONEncoder().encode(chosen)).maxSteps == 20)
    }

    @Test func returnInASearchFieldOrShortPageIsLeftAlone() async throws {
        var search = ScriptedRun(goal: "Look for flights", page: { _ in WindowText(fields: Self.filled) })
        (search.focusedRole, search.typesInSearch) = ("AXTextField", true)
        #expect(try await search.start([.write("Rome"), .done("Done.")]).operations.contains { $0.contains("Rome") })
        var short = ScriptedRun(goal: "Sign in", page: { _ in WindowText(fields: ["Name: Ana"]) })
        short.focusedRole = "AXTextField"
        #expect(try await short.start([.write("Ana"), .done("Done.")]).operations.contains { $0.contains("Ana") })
    }

    @Test func whatCountsAsAForm() {
        #expect(FormCheck.applies(to: Self.filled))
        #expect(!FormCheck.applies(to: ["A: empty", "B: empty", "C: empty", "D: x", "E: off"]))
        #expect(FormCheck.saves("Save draft") && FormCheck.saves("Submit application") && !FormCheck.saves("Add another job"))
        #expect(FormCheck.names(of: ["Start: 10:30", "City: Cluj"]) == FormCheck.names(of: ["Start: 11:30", "City: Iasi"]))
    }
}
