import CoreGraphics
import Foundation
import os
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop

struct ThirdReviewV290Tests {
    // MARK: - Menus

    @Test func aTakeoverStopsAMenuCommandThatIsBeingRead() async {
        let isReading = OSAllocatedUnfairLock(initialState: false)
        let press = Task {
            await AppMenuReader.pressUnlessCancelled("File > Delete", pid: 7, isStopped: { false }) { _, _, isStopped in
                isReading.withLock { $0 = true }
                for _ in 0..<400 where !isStopped() { usleep(5_000) }
                return !isStopped()
            }
        }
        while !isReading.withLock({ $0 }) { await Task.yield() }
        press.cancel()
        #expect(await press.value == false)
        #expect(await AppMenuReader.pressUnlessCancelled("File > New", pid: 7, isStopped: { false }) { _, _, isStopped in !isStopped() })
    }

    @Test func aWindowWithAShortcutIsStillAWindow() {
        func isTitle(_ path: [String], _ keys: [String]) -> Bool { AppMenu.isWindowTitle(AppMenuCommand(path: path, keys: keys)) }
        #expect(isTitle(["Window", "Letter to the bank"], ["cmd", "1"]))
        #expect(!isTitle(["Window", "Next Tab"], ["ctrl", "tab"]) && !isTitle(["Window", "Developer Documentation"], ["cmd", "shift", "d"]))
        #expect(!isTitle(["Window", "Go To", "Browser"], ["cmd", "1"]))
    }

    private static func items(_ titles: [String]) -> [UIElementSummary] {
        titles.enumerated().map { UIElementSummary(elementID: 0, role: "AXMenuItem", title: $1, frameX: 100, frameY: 30 + 20 * Double($0), frameWidth: 200, frameHeight: 20, normalizedCenterX: 0, normalizedCenterY: 0) }
    }

    /// Live, 27 December: the command was on already, and Zeus clicked two times where its name had been.
    @Test func aCommandThatIsNotInTheOpenMenuIsNotClicked() {
        let menu = Self.items(["Make Plain Text", "", "Wrap to Window", "Export…"])
        func check(_ name: String, y: Double, x: Double = 150) -> NamedClick.Verdict {
            NamedClick.check(name: name, at: CGPoint(x: x, y: y), in: [], screenWidth: 1000, openMenu: menu) { _ in nil }
        }
        #expect(check("Wrap to Page", y: 80) == .other("Wrap to Window"), "It would switch it off")
        #expect(check("Wrap to Page", y: 58) != .keep, "On the line between two commands")
        #expect(check("Wrap to Window", y: 80) == .keep && check("Export", y: 100) == .keep)
        #expect(check("Wrap to Window", y: 58) == .move(menu[2]))
        #expect(check("Wrap to Page", y: 500) == .keep, "Beside the menu")
    }

    @Test func theAIHearsWhatTheMenuHas() async throws {
        let hints = OSAllocatedUnfairLock(initialState: [String]())
        var run = ScriptedRun(goal: "Turn on Wrap to Page", onHint: { hint in hints.withLock { $0.append(hint) } })
        run.hit = { _ in nil }
        run.openMenu = OpenMenu(items: Self.items((0..<60).map { "Command \($0)" }), names: ["Wrap to Window"])
        let outcome = try await run.start([.namedClick(x: 150, y: 150, "Wrap to Page"), .done("Done.")])
        #expect(outcome.clicks == 0)
        #expect(hints.withLock { $0.contains { $0.contains("Wrap to Window") && $0.contains("done already") } })
    }

    // MARK: - Bookings

    @Test(arguments: ["We successfully created your profile for bookings", "Successfully activated your account for bookings", "Successfully set up your membership for reservations"])
    func anAccountMadeForBookingsIsNoBooking(text: String) {
        #expect(OrderOutcome([[text]], isAccountEnough: false).status != .confirmed)
    }

    @Test func aBookingBesideAnAccountCounts() {
        for text in ["We confirmed your reservation and created your account", "Your order was successfully placed and your profile updated"] {
            #expect(OrderOutcome([[text]], isAccountEnough: false).status == .confirmed, "\(text)")
        }
    }

    @Test func aPlaceIsCorrectedWithFrom() {
        for correction in ["No, from Bistro Blue", "Sorry, from Bistro Blue", "no, get it from Bistro Blue"] {
            #expect(OrderPlace.asked(in: ["Order dinner from Bistro Red", correction]) == "Bistro Blue", "\(correction)")
        }
        #expect(OrderPlace.asked(in: ["Order dinner from Bistro Red", "It is for Ana from Accounting"]) == "Bistro Red")
        #expect(OrderPlace.asked(in: ["Book a table at No Name for Ana from Accounting"]) == "No Name")
        #expect(OrderPlace.asked(in: ["Book a table at No Name, sorry, at Bistro Blue"]) == "Bistro Blue")
    }

    // MARK: - Entries

    @Test(arguments: ["Do not rename it to Checkup; keep the title.", "Don't call it Checkup", "do not rename it to \"Checkup\"", "never change the title to Checkup"])
    func aNameThatIsRuledOutIsNotTheName(correction: String) {
        #expect(check("Dentist. Starts at 16:00.", after: correction) == .right, "\(correction)")
    }

    @Test(arguments: ["Don't forget to rename it to Checkup", "Do not call it Dentist, call it Checkup", "Not Dentist. Rename it to Checkup"])
    func aNameThatIsWantedStillCounts(correction: String) {
        #expect(check("Checkup. Starts at 16:00.", after: correction) == .right, "\(correction)")
    }

    private func check(_ shown: String, after correction: String) -> SavedEntryCheck.Result {
        SavedEntryCheck.check(request: "Add an event called \"Dentist\" at 16:00", corrections: [correction], typed: [], shown: [shown], bundleID: "com.apple.iCal")
    }

    // MARK: - Documents and apps

    @Test func spacesInQuotesDoNotMoveTheDocumentName() throws {
        let context = WindowContextSnapshot(frontmostAppName: "Editor", frontmostBundleID: "com.example.editor", windowTitle: "Budget.rtf", focusedRole: "AXTextArea")
        func goal(_ text: String) -> String { "Find \"\(text)\" in the Budget document" }
        let steps: [LearnedWorkflow.Done] = [.keys(["cmd", "f"]), .type("milk", submit: false)]
        for (first, then) in [(" milk ", "bread"), ("milk", " bread "), (" milk", " bread")] {
            let workflow = try #require(LearnedWorkflow.learn(from: steps.map { ($0, LearnedWorkflow.Place(context)) }, goal: goal(first)))
            var replay = WorkflowReplay(workflow: workflow, goal: goal(then))
            #expect(replay.next(elements: [], context: context, isInFront: { _ in false }) == .act(.hotkey(keys: ["cmd", "f"])), "\(first), \(then)")
        }
    }

    @Test func anUninstallerIsNotTheApp() {
        func app(_ name: String, _ apps: String...) -> String? { CoreGraphicsInputDriver.closestAppName(to: name, among: apps) }
        #expect(app("Paintbox", "Paintbox Uninstaller") == nil && app("Paintbox", "Uninstall Paintbox") == nil)
        #expect(app("Paintbox", "Paintbox Uninstaller", "Paintbox Pro") == "Paintbox Pro")
        #expect(app("Paintbox Uninstaller", "Paintbox Uninstaller") == "Paintbox Uninstaller")
    }
}
