import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop

private final class Counter: Sendable {
    private let count = Mutex(0)
    var value: Int { count.withLock { $0 } }
    func add() { count.withLock { $0 += 1 } }
}

/// What went wrong in the ten things people use Skydive for.
@Suite("Skydive uses")
struct SkydiveUsesTests {
    // MARK: - Clicks beside the window

    private static func row(y: Double) -> UIElementSummary {
        UIElementSummary(elementID: 1, role: "AXButton", title: "Screen Recording", label: "", value: "", frameX: 300, frameY: y, frameWidth: 100,
                         frameHeight: 20, normalizedCenterX: 300, normalizedCenterY: 900)
    }

    @Test func aListedControlBelowItsWindowIsNotClickedHoweverOftenItIsTried() async throws {
        var run = ScriptedRun(goal: "Find the setting", elements: [Self.row(y: 873)])
        run.behind = { _ in WindowOwner(bundleID: "com.example.other", name: "Other", windowNumber: 0) }
        let held = try await run.start([.click, .click, .click, .click, .click, .done("Done.")])
        #expect(held.clicks == 0)
        #expect(held.hints.contains { $0.contains("not in view") && $0.contains("scroll down") })
    }

    @Test func aControlOutsideTheScreenIsNotClicked() async throws {
        var run = ScriptedRun(goal: "Find the setting", elements: [Self.row(y: 5000)])
        run.offScreen = { $0.y > 4000 }
        let held = try await run.start([.click, .done("Done.")])
        #expect(held.clicks == 0 && held.hints.contains { $0.contains("scroll down") })
        run.elements = [Self.row(y: 300)]
        #expect(try await run.start([.click, .done("Done."), .done("Done.")]).clicks == 1)
    }

    @Test func theWayToScrollIsMeasuredFromTheWindow() async throws {
        var run = ScriptedRun(goal: "Find the setting", elements: [Self.row(y: 390)])
        run.behind = { _ in WindowOwner(bundleID: "com.example.other", name: "Other", windowNumber: 0) }
        run.windowFrame = CGRect(x: 100, y: 50, width: 600, height: 300)
        let below = try await run.start([.click, .done("Done.")])
        #expect(below.hints.contains { $0.contains("scroll down by about 200") })
        run.windowFrame = CGRect(x: 100, y: 500, width: 600, height: 300)
        let above = try await run.start([.click, .done("Done.")])
        #expect(above.hints.contains { $0.contains("scroll up by about 250") })
    }

    @Test func theHintSaysWhichWayAndHowFar() {
        #expect(PlannerPrompt.outOfViewHint(action: "click #4", front: "Settings", distance: 343).contains("scroll down by about 343 (scroll X Y 0 -343)"))
        #expect(PlannerPrompt.outOfViewHint(action: "click #4", front: "Settings", distance: -200).contains("scroll up by about 200 (scroll X Y 0 200)"))
    }

    // MARK: - Leaving things open

    @Test(arguments: ["Find the green circle and leave the video paused there.", "Start the song and leave it playing", "Keep the timer running"])
    func whatShouldStayAsItIsStaysOpen(goal: String) { #expect(AgentSession.asksToLeaveWindowOpen(goal)) }

    @Test(arguments: ["Leave files with different contents where they are", "Stop the video, don't leave it playing"])
    func otherRequestsAreStillTidiedUp(goal: String) { #expect(!AgentSession.asksToLeaveWindowOpen(goal)) }

    @Test func aKeyInACalendarNameIsNotSentToTheAI() async throws {
        let key = "sk-" + String(repeating: "a1", count: 10)
        var run = ScriptedRun(goal: "Create an event called Review tomorrow at 15:00 in my Work calendar", app: "com.apple.iCal")
        run.eventBox = { _ in CalendarEventBox(title: "Review", calendar: "Team \(key)") }
        let hints = try await run.start([.type("Review"), .done("Done."), .done("Done.")]).hints
        #expect(hints.contains { $0.contains("is in the calendar \"Team [REDACTED") } && !hints.contains { $0.contains(key) })
    }

    // MARK: - Pointing

    static let pointing = "I am new to Freeform. Show me where on the screen I have to click to add a shape. Only point at it, I want to click it myself."

    @Test func theNamedAppIsOpenedBeforeAnythingIsMarked() async throws {
        var run = ScriptedRun(goal: Self.pointing)
        run.installed = ["Freeform"]
        let result = try await run.start([.done("Freeform is not visible. Open it first."), .annotate, .done("Marked.")])
        #expect(result.hints.first?.contains("Open Freeform first") == true)
        #expect(result.hints.contains { $0.contains("nothing is marked on the screen yet") })
        #expect(result.succeeded)
    }

    @Test func aMarkedControlNeedsNoReminder() async throws {
        let result = try await ScriptedRun(goal: Self.pointing).start([.annotate, .done("Marked.")])
        #expect(!result.hints.contains { $0.contains("nothing is marked") || $0.contains("is not in front") })
    }

    @Test func aMarkThatIsGoneAgainNoLongerCounts() async throws {
        let result = try await ScriptedRun(goal: Self.pointing).start([.shortMark, .longWait, .done("Marked."), .annotate, .done("Marked.")])
        #expect(result.hints.contains { $0.contains("nothing is marked") })
        var marks = VisibleMarks()
        let start = ContinuousClock.now
        marks.add(ScreenAnnotation(style: .box, logicalX: 1, logicalY: 1, label: "short", ttlSeconds: 20), at: start)
        marks.add(ScreenAnnotation(style: .box, logicalX: 1, logicalY: 1, label: "kept", ttlSeconds: 20, keep: true), at: start)
        #expect(marks.items(at: start + .seconds(19)).count == 2 && marks.items(at: start + .seconds(20)).map(\.label) == ["kept"])
    }

    @Test func anInkMarkCountsUntilItIsCleared() async throws {
        let marked = try await ScriptedRun(goal: Self.pointing).start([.ink("circle 300 300 20"), .done("Marked.")])
        #expect(!marked.hints.contains { $0.contains("nothing is marked") })
        let cleared = try await ScriptedRun(goal: Self.pointing).start([.ink("circle 300 300 20"), .ink("clear"), .done("Marked.")])
        #expect(cleared.hints.contains { $0.contains("nothing is marked") })
        let removed = try await ScriptedRun(goal: Self.pointing).start([.ink("circle 300 300 20"), .clearMarks, .done("Marked.")])
        #expect(removed.hints.contains { $0.contains("nothing is marked") })
    }

    @Test(arguments: [("Point at the Save button", true), ("Where do I click to print?", true), ("Please point to the menu", true), (pointing, true),
                      ("Open the file, at that point to be renamed", false), ("Show me the total", false), ("Click where the arrow is", false)])
    func pointingIsRecognised(goal: String, expected: Bool) { #expect(PointingRequest.applies(to: goal) == expected) }

    @Test func theLongestInstalledNameIsTheApp() {
        let apps: Set = ["Final", "Final Cut Pro"]
        #expect(PointingRequest.app(in: "Show me where to cut in Final Cut Pro.", exists: apps.contains) == "Final Cut Pro")
        #expect(PointingRequest.app(in: "Show me where to cut.", exists: apps.contains) == nil)
        #expect(PointingRequest.app(in: "", exists: apps.contains) == nil)
    }

    // MARK: - The right calendar

    private static let meeting = #"Put the review on 14 January 2027 at 14:00 in my "Zeus Test" calendar"#
    private static let shown = ["Review. Starts on 14 January 2027 at 14:00 and ends at 15:00."]

    private static func calendarRun(_ box: @escaping @Sendable (Int) -> CalendarEventBox?) -> ScriptedRun {
        var run = ScriptedRun(goal: meeting, app: "com.apple.iCal", entries: shown)
        run.eventBox = box
        return run
    }

    @Test func theWrongCalendarIsNoticedWhileTheEventIsOpen() async throws {
        let run = Self.calendarRun { CalendarEventBox(title: "Review", calendar: $0 < 2 ? "Home" : "zeus test") }
        let result = try await run.start([.type("Review"), .wait, .done("Added.")])
        #expect(result.hints[1].contains(#"is in the calendar "Home", but the person asked for "Zeus Test""#))
        #expect(result.succeeded)
    }

    @Test func anEventLeftInTheWrongCalendarIsNotDone() async throws {
        let result = try await Self.calendarRun { _ in CalendarEventBox(title: "Review", calendar: "Home") }.start([.type("Review"), .done("Added.")])
        #expect(!result.succeeded && result.summary.contains("Home"))
    }

    @Test func anUnseenCalendarIsAskedForOnceAndThenSaid() async throws {
        // Another event says nothing about the new one.
        let result = try await Self.calendarRun { _ in CalendarEventBox(title: "Lunch with Ana", calendar: "Home") }.start([.type("Review"), .done("Added.")])
        #expect(result.hints.count { $0.contains("look that its box shows") } == 1)
        #expect(result.outcome?.status == .unverified && result.summary.contains("could not see whether the event is in the calendar"))
    }

    @Test func aCorrectedCalendarWithItsBoxClosedIsNoLongerWrong() async throws {
        let run = Self.calendarRun { $0 < 2 ? CalendarEventBox(title: "Review", calendar: "Home") : nil }
        let result = try await run.start([.type("Review"), .rightClick, .done("Added.")])
        #expect(result.hints[1].contains(#"in the calendar "Home""#))
        #expect(!result.hints.dropFirst(2).contains { $0.contains(#"in the calendar "Home""#) })
        #expect(result.hints.contains { $0.contains("look that its box shows") } && result.outcome?.status == .unverified)
    }

    @Test func aCalendarChangedAndClosedInOneTurnIsNoticed() async throws {
        // The first click chooses another calendar, the second one closes the event.
        let clicks = Counter()
        var run = Self.calendarRun { _ in clicks.value < 2 ? CalendarEventBox(title: "Review", calendar: clicks.value == 0 ? "zeus test" : "Home") : nil }
        run.driver = SlowDriver { clicks.add() }
        let result = try await run.start([.type("Review"), .turn([.rightClick, .rightClick]), .done("Added.")])
        #expect(!result.succeeded && result.hints.contains { $0.contains(#"in the calendar "Home""#) })
    }

    @Test func theLastStepIsNoExceptionToTheGuards() async throws {
        let text = try await ScriptedRun(goal: "Open the page again").start([.paste("https://docs.google.[REDACTED]")])
        #expect(!text.operations.contains { $0.contains("REDACTED") })
        var run = ScriptedRun(goal: "Find the setting", elements: [Self.row(y: 873)])
        run.behind = { _ in WindowOwner(bundleID: "com.example.other", name: "Other", windowNumber: 0) }
        #expect(try await run.start([.click]).clicks == 0)
    }

    @Test func goingToAnotherAppBeforeSavingIsSaidAtOnce() async throws {
        var run = Self.calendarRun { _ in nil }
        run.appAtStep = { $0 < 2 ? "com.apple.iCal" : "com.apple.reminders" }
        run.unsaved = true
        let result = try await run.start([.type("Review"), .wait, .wait, .wait, .done("Added.")])
        #expect(result.hints.count { $0.contains("You left Calendar") } == 1)
    }

    @Test func anUnsavedReminderIsFoundBehindASavedEvent() async throws {
        var run = ScriptedRun(goal: "Add the review and a reminder")
        run.appAtStep = { $0 < 2 ? "com.apple.iCal" : $0 < 5 ? "com.apple.reminders" : "com.example.browser" }
        run.unsavedApps = ["com.apple.reminders"]
        let result = try await run.start([.type("Review"), .wait, .open("App"), .type("Bring it"), .wait, .wait, .done("Added.")])
        #expect(result.hints.contains { $0.contains("You left Reminders") })
    }

    @Test func lookingForAnEventDoesNotMoveIt() async throws {
        var run = ScriptedRun(goal: "Find the Review event in my Work calendar", app: "com.apple.iCal")
        run.eventBox = { _ in CalendarEventBox(title: "Review", calendar: "Home") }
        let result = try await run.start([.type("Review"), .done("It is on Monday."), .done("It is on Monday.")])
        #expect(!result.hints.contains { $0.contains("calendar \"") })
        // Whatever the wording: a search enters nothing.
        run.goal = "Add nothing, only see if the Review is in my Work calendar"
        run.typesInSearch = true
        #expect(try await !run.start([.type("Review"), .done("It is not."), .done("It is not.")]).hints.contains { $0.contains("calendar \"") })
        run.typesInSearch = false
        #expect(try await run.start([.type("Review"), .done("It is not."), .done("It is not.")]).hints.contains { $0.contains("calendar \"") })
        for goal in ["Add lunch to my Work calendar", "Please find the mail and add it to my Work calendar", "Schedule lunch in my Work calendar",
                     "Don’t forget to add lunch to my Work calendar", "Add lunch to my Work calendar, but do not invite anyone",
                     "Do not invite anyone, but add Review to my Work calendar", "Open Calendar and schedule Review in my Work calendar",
                     "Please open Calendar, then add lunch to my Work calendar", "Go to Calendar. Create lunch in my Work calendar"] { #expect(NamedCalendar.addsEvent(goal)) }
        for goal in ["Open Calendar and find Review in my Work calendar", "Open Calendar and don't add anything to my Work calendar",
                     "Do not add it, but do not delete it from my Work calendar", "Look into my Work calendar for the Review event", "Go to my Work calendar and open the Review", "Switch to my Work calendar",
                     "Find the Review event, but do not add a copy to my Work calendar", "Find the Review event, but do not add, copy, or move it to my Work calendar", "Find the Review without moving it to my Work calendar"] { #expect(!NamedCalendar.addsEvent(goal)) }
    }

    @Test(arguments: [(#"Put it in my "Zeus Test" calendar"#, "Zeus Test"), ("Add lunch to the calendar called “Private”", "Private"), ("Add it to my Work calendar", "Work"),
                      ("Add lunch to my calendar", nil), ("Open Calendar and add lunch", nil), ("Add it to my Google calendar", nil),
                      ("Copy it from my Work calendar to my Home calendar", nil)] as [(String, String?)])
    func theCalendarIsReadFromTheRequest(goal: String, expected: String?) { #expect(NamedCalendar.name(in: [goal]) == expected) }

    @Test func aCorrectionNamesTheCalendar() {
        #expect(NamedCalendar.name(in: ["Add it to my Work calendar", "No, my Home calendar"]) == "Home")
    }

    // MARK: - Web addresses and new files

    @Test func aWebAddressStaysReadableWithoutItsKey() {
        let id = "1p9IUk3FFylXasRnNDQ3AcaYbh1UvsQ9RdcjXy7osOs4"
        #expect(SelfLearningStore.redactSecrets("https://docs.google.com/presentation/d/\(id)/edit") == "https://docs.google.com/presentation/d/[REDACTED]/edit")
        #expect(SelfLearningStore.redactSecrets("docs.google.com/presentation/d/\(id)/edit") == "docs.google.com/presentation/d/[REDACTED]/edit")
        #expect(SelfLearningStore.redactSecrets("https://hooks.example.com/services/T0AB12CD3/B0AB12CD3/a1B2c3D4e5F6g7H8i9J0k1L2") == "https://hooks.example.com/services/T0AB12CD3/B0AB12CD3/[REDACTED]")
        #expect(SelfLearningStore.redactSecrets("https://example.com/reset/" + String(repeating: "abcdefghij", count: 5)) == "https://example.com/reset/[REDACTED]")
        #expect(SelfLearningStore.redactSecrets("example.com/reset/http://" + String(repeating: "abcdefghij", count: 4) + "/finish") == "example.com/reset/http://[REDACTED]/finish")
        let long = String(repeating: "abcdefghij", count: 4)
        #expect(SelfLearningStore.redactSecrets("https://user@\(long).example.com/docs") == "https://user@\(long).example.com/docs")
        #expect(!SelfLearningStore.redactSecrets("https://\(long)@example.com/docs").contains(long))
        #expect(SelfLearningStore.redactSecrets("https://example.com/?code=abcDEF123/ghiJKL456+mnoPQR789/stuVWX012==") == "https://example.com/?code=[REDACTED]")
        let server = "https://" + String(repeating: "abcdefghij", count: 4) + ".example.com/docs"
        #expect(SelfLearningStore.redactSecrets(server) == server)
        #expect(SelfLearningStore.redactSecrets("https://\(id)@example.com/docs") == "https://[REDACTED]@example.com/docs")
        for text in ["key \(id)", "abcDEF123/ghiJKL456+mnoPQR789/stuVWX012=="] { #expect(!SelfLearningStore.redactSecrets(text).contains("123/") && SelfLearningStore.redactSecrets(text).contains("[REDACTED]")) }
    }

    @Test func aHiddenPartIsNeverTyped() async throws {
        let result = try await ScriptedRun(goal: "Open the page again").start([.paste("https://docs.google.[REDACTED]"), .write("[REDACTED_KEY]"), .done("Done.")])
        #expect(!result.operations.contains { $0.contains("REDACTED") })
        #expect(result.hints.contains { $0.contains("hidden from you") })
        var earlier = ScriptedRun(goal: "Put that marker in the note")
        earlier.conversation = [ConversationTurn(role: .user, text: "Use [REDACTED] as the marker")]
        #expect(try await earlier.start([.type("[REDACTED]"), .done("Done."), .done("Done.")]).operations.contains { $0.contains("REDACTED") })
        earlier.conversation = [ConversationTurn(role: .assistant, text: "I saw [REDACTED]")]
        #expect(try await !earlier.start([.type("[REDACTED]"), .done("Done.")]).operations.contains { $0.contains("REDACTED") })
        earlier.goal = "Open the page again"
        for text in ["Why does this link contain [REDACTED]?", "Use [REDACTED] as the marker"] {
            earlier.conversation = [ConversationTurn(role: .user, text: text)]
            #expect(try await !earlier.start([.paste("https://example.com/[REDACTED]/edit"), .done("Done.")]).operations.contains { $0.contains("REDACTED") })
        }
        #expect(!HiddenText.isAskedFor("[REDACTED]", in: ["Why does this link contain [REDACTED]?", "Why did you write [REDACTED]?"]))
        let used = ["Use [REDACTED] as the marker"]
        #expect(HiddenText.isAskedFor("Name: [REDACTED]", in: used) && !HiddenText.isAskedFor("[REDACTED_KEY]", in: used))
        #expect(!HiddenText.isAskedFor("[REDACTED] and [REDACTED_KEY]", in: used) && !HiddenText.isAskedFor("[REDACTED]", in: ["Use [REDACTED_KEY]"]))
        #expect(!HiddenText.isAskedFor("[REDACTED_KEY]", in: ["Use [REDACTED] as the marker, not [REDACTED_KEY]"]))
        #expect(!HiddenText.isAskedFor("[REDACTED]", in: ["Don't write [REDACTED]"]) && !HiddenText.isAskedFor("[REDACTED]", in: ["Is [REDACTED] what I should use?"]))
        #expect(HiddenText.isAskedFor("[REDACTED]", in: ["Do not type the name, use [REDACTED]"]))
        let address = "https://example.com/[REDACTED]"
        #expect(HiddenText.isAskedFor(address, in: ["Write the exact text \"\(address)\" in the note"]))
        #expect(!HiddenText.isAskedFor(address + "/edit", in: ["Write \(address)."]) && !HiddenText.isAskedFor(address, in: used))
        #expect(!HiddenText.isAskedFor("[REDACTED]", in: ["Use [REDACTED] as the marker. Do not type [REDACTED]"]))
        #expect(!HiddenText.isAskedFor("[REDACTED]", in: used + ["Leave out [REDACTED]"]) && HiddenText.isAskedFor("[REDACTED]", in: ["Never type [REDACTED]"] + used))
        #expect(HiddenText.isAskedFor("[REDACTED]", in: used + ["Why does this link contain [REDACTED]?"]))
        #expect(HiddenText.isAskedFor("[REDACTED]", in: ["When writing the note, use [REDACTED] for each name"]))
        #expect(!HiddenText.isAskedFor("[REDACTED]", in: ["When did you write [REDACTED]?", "Should I use [REDACTED]?"]))
        #expect(!HiddenText.isAskedFor(address + "/a,more", in: ["Write the exact text \"\(address)/a\" in the note"]))
        #expect(!HiddenText.isAskedFor("[REDACTED_KEY]", in: ["Use [REDACTED] as the marker and the page contains [REDACTED_KEY]"]))
        #expect(HiddenText.isAskedFor("[REDACTED] [REDACTED_KEY]", in: ["Write [REDACTED], and [REDACTED_KEY]"]) && HiddenText.isAskedFor("[REDACTED]", in: ["Do not type the name, and use [REDACTED]"]))
        for text in ["Do not write, paste, and use [REDACTED]", "Do not write, paste and use [REDACTED]", "Do not write, paste, or use [REDACTED]", "Do not write, paste or use [REDACTED]", "Never type, insert, paste, or add [REDACTED]"] {
            #expect(!HiddenText.isAskedFor("[REDACTED]", in: [text]), "\(text)")
        }
        for text in ["Use [REDACTED] as the marker; [REDACTED_KEY] is a hidden key", "Use [REDACTED] as the marker, [REDACTED_KEY] was in the page",
                     "Use [REDACTED] and [REDACTED_KEY] is a hidden key"] {
            #expect(HiddenText.isAskedFor("[REDACTED]", in: [text]) && !HiddenText.isAskedFor("[REDACTED_KEY]", in: [text]), "\(text)")
        }
        for text in ["Use [REDACTED] for names and [REDACTED_KEY] for keys", "Use [REDACTED] for the names, and [REDACTED_KEY] for keys", "Use \"[REDACTED]\" as the name, \"[REDACTED_KEY]\" for keys"] {
            #expect(HiddenText.isAskedFor("[REDACTED] [REDACTED_KEY]", in: [text]), "\(text)")
        }
        for text in ["Use [REDACTED] for names and the page contains [REDACTED_KEY]", "Use [REDACTED] for names and [REDACTED_KEY] is a hidden key", "Use [REDACTED] for names, not [REDACTED_KEY]", "Use [REDACTED] for links with [REDACTED_KEY]"] {
            #expect(!HiddenText.isAskedFor("[REDACTED_KEY]", in: [text]), "\(text)")
        }
        #expect(HiddenText.isAskedFor("[REDACTED_KEY]", in: ["Replace names with [REDACTED] and keys with [REDACTED_KEY]"]))
        var corrected = ScriptedRun(goal: "Fill in the note. Do not type [REDACTED]")
        corrected.conversation = [ConversationTurn(role: .user, text: "Use [REDACTED] as the marker")]
        #expect(try await !corrected.start([.type("[REDACTED]"), .done("Done.")]).operations.contains { $0.contains("REDACTED") })
        // Only the newest eight corrections are kept, but not without the last word about a marker.
        for (correction, isTyped) in [("Do not type [REDACTED]", false), ("Write short lines", true)] {
            var long = ScriptedRun(goal: "Fill in the note. Use [REDACTED] for each name", steer: correction)
            long.moreCorrections = (1...9).map { "Line \($0) stays blank" }
            let run = try await long.start([.type("[REDACTED]"), .done("Done."), .done("Done.")])
            #expect(run.operations.contains { $0.contains("REDACTED") } == isTyped, "\(correction): \(run)")
        }
        #expect(HiddenText.latest(2, of: ["a", "no [REDACTED]", "b", "c"]) == ["no [REDACTED]", "b", "c"] && HiddenText.latest(8, of: ["a"]) == ["a"])
        let asked = try await ScriptedRun(goal: "Replace every name with [REDACTED] in the note").start([.type("[REDACTED]"), .done("Done."), .done("Done.")])
        #expect(asked.operations.contains { $0.contains("REDACTED") })
    }

    @Test func aNewSlidesFileIsMadeWithItsName() async throws {
        let result = try await ScriptedRun(goal: #"Make a new presentation in Google Slides called "Sales""#).start([.done("Done.")])
        #expect(result.hints.first?.contains("docs.google.com/presentation/create?title=NAME") == true)
        #expect(NewWebDocument.hint(for: "Read my Google Slides deck and create a Google Docs summary")?.contains("/document/create") == true)
        #expect(NewWebDocument.hint(for: "In Google Sheets, make a new file")?.contains("/spreadsheets/create") == true)
        #expect(NewWebDocument.hint(for: "Create a Google Docs file")?.contains("/document/create") == true)
        for goal in ["Make me a presentation about winter in Google Slides", "Start a new Google Sheets file", "Create a blank spreadsheet in Google Sheets"] { #expect(NewWebDocument.hint(for: goal) != nil) }
        for goal in ["Read my Google Docs file", "Write a summary in my existing Google Docs file", "Start the Google Slides presentation",
                     "Add a new slide in Google Slides", "Make the title bold in my Google Docs document"] { #expect(NewWebDocument.hint(for: goal) == nil) }
        #expect(NewWebDocument.hint(for: "Create a file in Pages") == nil)
    }
}
