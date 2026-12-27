import ApplicationServices
import CoreGraphics
import Foundation
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop

/// The audit of build 1a95dd0: another branch was reported as booked, and a changed button was clicked.
struct SixthAuditV290Tests {
    @Test(arguments: ["Bistro Red East", "Bistro Red West", "Bistro Blue", "Bistro Red Eastside"])
    func onlyTheBranchThatWasAskedForIsBooked(venue: String) async throws {
        let text = "Reservation confirmed for 4 people at 19:00. Restaurant: \(venue)."
        let run = try await ScriptedRun(goal: "Book a table at Bistro Red East for 4 people at 19:00", page: { _ in WindowText(texts: [text]) }).start([.done("Booked at Bistro Red East.")])
        #expect(run.succeeded == (venue == "Bistro Red East"), "\(venue): \(run.summary)")
        #expect(venue == "Bistro Red East" || !run.summary.contains("Booked at Bistro Red East"), "\(run.summary)")
    }

    @Test(arguments: ["Next Page", "Previous Page", "Previous", "Next Chapter", "Next Page Group"])
    func aButtonThatChangedIsNotClicked(live: String) async throws {
        let button = UIElementSummary(elementID: 1, role: "AXButton", title: "Next Page", frameX: 300, frameY: 300, frameWidth: 100, frameHeight: 20, normalizedCenterX: 350, normalizedCenterY: 310)
        let run = try await ScriptedRun(goal: "Go to the next page", elements: [button], hit: { _ in live }).start([.namedClick(x: 276, y: 276, "Next Page"), .done("Done.")])
        #expect(run.clicks == (live == "Next Page" ? 1 : 0), "\(live): \(run.operations)")
    }

    @Test func namesAreComparedAsAWhole() {
        func finding(_ asked: String, _ shown: String) -> OrderCheck.Finding? {
            OrderPlace.finding(asked: asked, confirming: ["Your booking is confirmed"], details: ["Restaurant: \(shown)"])
        }
        func isWrong(_ asked: String, _ shown: String) -> Bool { if case .wrong = finding(asked, shown) { true } else { false } }
        #expect(isWrong("Hilton Garden Bucharest", "Hilton Garden Otopeni") && isWrong("Pizza Place 1", "Pizza Place 2"))
        #expect(!isWrong("Trattoria Pulcinella Vecchia", "Pulcinela Vecchia"), "One letter")
        #expect(!isWrong("Bistro Red East", "Bistro Red") && finding("Bistro Red", "Bistro Red West") == nil, "Not every page names the branch")
    }

    @Test func aNameIsNotAnotherOneWithACommonWord() {
        func check(_ name: String, listed: String, value: String = "", live: String?) -> NamedClick.Verdict {
            let control = UIElementSummary(elementID: 1, role: "AXButton", title: listed, value: value, frameX: 300, frameY: 300, frameWidth: 100, frameHeight: 20, normalizedCenterX: 350, normalizedCenterY: 310)
            return NamedClick.check(name: name, at: CGPoint(x: 350, y: 310), in: [control], screenWidth: 1000) { _ in live }
        }
        #expect(check("Next Page", listed: "Previous Page", live: nil) == .other("Previous Page"))
        #expect(check("Next Page", listed: "Next Page", live: "Next Page button") == .keep)
        #expect(check("Helvetica", listed: "", value: "Helvetica", live: "Format bar") == .keep, "Only its value has that name")
        let long = String(repeating: "word ", count: 15)
        #expect(check(long, listed: long, live: long + "and more") == .keep, "The list cuts long names")
    }

    // MARK: - Fifth review

    @Test(arguments: ["Rename the calendar to \"Health\"", "Rename the calendar to Health", "rename my Work calendar to \"Health\"", "Change the calendar's name to \"Health\"", "Put it in the calendar called \"Health\""])
    func aNewNameOfTheCalendarIsNotThatOfTheEntry(correction: String) {
        #expect(entry("Dentist. Starts at 16:00.", after: correction) == .right, "\(correction)")
    }

    @Test(arguments: ["Rename the event in the Work calendar to \"Checkup\"", "Rename the event to Checkup"])
    func aNewNameOfTheEntryStillCounts(correction: String) {
        #expect(entry("Checkup. Starts at 16:00.", after: correction) == .right, "\(correction)")
    }

    private func entry(_ shown: String, after correction: String) -> SavedEntryCheck.Result {
        SavedEntryCheck.check(request: "Add an event called \"Dentist\" at 16:00", corrections: [correction], typed: [], shown: [shown], bundleID: "com.apple.iCal")
    }

    @Test func aMenuCommandStaysWithItsWindow() {
        func window(_ pid: pid_t, _ title: String) -> AppMenuReader.FrontWindow { .init(element: AXUIElementCreateApplication(pid), title: title) }
        #expect(AppMenuReader.isSame(window(1, "Letter"), window(1, "Letter")))
        #expect(!AppMenuReader.isSame(window(1, "Letter"), window(2, "Letter")) && !AppMenuReader.isSame(window(1, "Letter"), window(1, "Budget")))
        #expect(!AppMenuReader.isSame(window(1, ""), .init(element: nil, title: "")) && AppMenuReader.isSame(.init(element: nil, title: ""), .init(element: nil, title: "")))
    }
}
