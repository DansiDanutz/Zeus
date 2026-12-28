import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop

/// What two independent reviews of the 3.0 code found.
@Suite("Findings of the reviews of 3.0")
struct ReviewV300Tests {
    private static let booking = "Book a table at Bistro Red East on 2027-01-12 at 19:00 for 4 people"

    // MARK: - Sending once

    /// The second step of the turn is refused, which says nothing about the press before it.
    @Test func aLaterStepThatFailsDoesNotFreeThePressBeforeIt() async throws {
        let site = BookingSite(.confirmsLate(looks: 1000))
        let run = try await ScriptedRun(goal: Self.booking, elements: [BookingSite.button], page: { _ in site.page() }, driver: BookingDriver(site))
            .start([.click, .turn([.click, .type("<id>")]), .click, .click, .done("Booked.")])
        #expect(site.presses == 1, "\(site.presses) \(run.hints)")
        #expect(run.outcome?.status == .unverified && run.outcome?.mayHaveBeenSent == true, "\(run.summary)")
    }

    @Test func puttingSomethingInTheBasketIsNoOrder() {
        for label in ["Add to order", "Add 2 to order", "Add to my order", "Return to home", "Return home", "Return to cart"] { #expect(!SentWrite.isFinal(label), "\(label)") }
        for label in ["Place order and add points to account", "Order now", "Place order", "Book table", "Pay", "Return"] { #expect(SentWrite.isFinal(label), "\(label)") }
    }

    /// Return in the field for the name often does nothing, and afterwards nobody could tell. So the button is pressed.
    @Test func whereThereIsAButtonItIsPressedInsteadOfReturn() async throws {
        let site = BookingSite(.confirms)
        var script = ScriptedRun(goal: Self.booking, elements: [BookingSite.button], page: { _ in site.page() }, driver: BookingDriver(site))
        script.focusedRole = "AXTextField"
        let run = try await script.start([.keys(["return"]), .click, .click, .done("Booked."), .done("Booked.")])
        #expect(run.hints.contains { $0.contains("press \"Book table\"") } && site.presses == 1 && run.outcome?.status == .verified, "\(run)")
    }

    @Test func returnStaysHeldWhileTheButtonIsThere() async throws {
        let site = BookingSite(.confirms)
        var script = ScriptedRun(goal: Self.booking, elements: [BookingSite.button], page: { _ in site.page() }, driver: BookingDriver(site))
        script.focusedRole = "AXTextField"
        let run = try await script.start([.keys(["return"]), .keys(["return"]), .keys(["return"]), .click, .click, .done("Booked."), .done("Booked.")])
        #expect(run.hints.filter { $0.contains("Return may send the form") }.count == 3 && run.operations.allSatisfy { !$0.contains("return") }, "\(run)")
        #expect(site.presses == 1 && run.outcome?.status == .verified, "\(run)")
    }

    @Test func aButtonIsOnlyNamedWhenItIsTheOnlyOne() {
        func button(_ id: Int, _ name: String) -> UIElementSummary {
            UIElementSummary(elementID: id, role: "AXButton", title: name, label: "", value: "", frameX: 10, frameY: 10, frameWidth: 80, frameHeight: 8, normalizedCenterX: 50, normalizedCenterY: 14)
        }
        #expect(SentWrite.buttonInstead(ofReturnIn: [button(1, "Book a demo"), button(2, "Place order")]) == nil)
        #expect(SentWrite.buttonInstead(ofReturnIn: [button(1, "Place order"), button(2, "Return to home"), button(3, "Place order")]) == "Place order")
    }

    /// Time alone does not show that Return did nothing.
    @Test func whatReturnMayHaveSentIsNotSentAgain() {
        let form = WindowText(texts: ["Your order"], fields: ["Name: Ana"])
        #expect(SentWrite(button: "Return", page: form, earlier: [], step: 3).objection(button: "Place order", page: form, several: false) != nil)
    }

    @Test func aRefusedLiveStepOnlyFreesItsOwnPress() {
        var guardian = LiveSendGuard()
        let page = [BookingSite.button]
        func admit(_ label: String) -> Bool { guardian.admit(label: label, window: 1, elements: page) }
        let first = admit("Book table"), second = admit("Pay")
        guardian.forget()
        // Only the second one may be tried again.
        let secondAgain = admit("Pay")
        #expect(first && second && secondAgain)
        guardian.forget()
        let firstAgain = admit("Book table")
        #expect(!firstAgain)
    }

    // MARK: - Saying what is known

    @Test func anAnswerToAQuestionIsNoFailure() async throws {
        let answered = try await ScriptedRun(goal: "Are pets allowed in this hotel?").start([.done("Not allowed: the hotel bans pets.")])
        #expect(answered.succeeded, "\(answered)")
        for (goal, text) in [("What is on my calendar today?", "Not possible: Zeus may not use Calendar."), ("Is the file saved?", "Not possible: Zeus may not open the folder."), ("Save the file", "Not allowed: the folder is locked."),
                             ("Add the event. Is Friday free?", "Not possible: Calendar access is denied."), ("Add the event. Is Friday free?", "Not possible: there was an error.")] {
            let run = try await ScriptedRun(goal: goal).start([.done(text)])
            #expect(!run.succeeded, "\(goal): \(run)")
        }
    }

    /// The draft could be read once, and Mail no longer answers when the task ends; or nothing in it can be compared.
    @Test func aDraftIsOnlyCheckedWhenItWasCompared() async throws {
        func run(_ goal: String) async throws -> ScriptedRun.Outcome {
            var script = ScriptedRun(goal: goal, app: "com.apple.mail", maxSteps: 6)
            script.draft = MailDraftFields(to: ["maria@example.com"], cc: [], subject: "Lease")
            return try await script.start([.keys(["cmd", "n"]), .keys(["cmd", "s"]), .done("The draft is ready."), .done("The draft is ready.")])
        }
        let named = try await run("Create a draft email to maria@example.com with subject \"Lease\"")
        #expect(named.succeeded && named.outcome?.changes.isEmpty == false, "\(named)")
        let unnamed = try await run("Create a draft email to Maria")
        #expect(unnamed.outcome?.status != .verified && unnamed.outcome?.changes.isEmpty == true, "\(String(describing: unnamed.outcome))")
    }

    @Test func aChangeNobodyConfirmedIsToldAlsoWhenTheStepsRunOut() async throws {
        let mail = FakeMail(.lostAnswer)
        let run = try await ScriptedRun(goal: "Write a Mail draft to ana@example.com with the subject \"Lease\"", maxSteps: 3, desk: NativeDesk([MailDraftCapability(mail: mail)]))
            .start([.mac("create_draft", ["to": "ana@example.com", "subject": "Lease", "body": "Hello"]), .wait, .wait])
        #expect(run.outcome?.status == .unverified && run.outcome?.mayHaveBeenSent == true, "\(run)")
        #expect(run.summary.contains("before you try again"), "\(run.summary)")
    }

    @Test func aWarningDoesNotTakeAwayTheAnswer() async throws {
        let store = FakeCalendar(.lostAnswer)
        let run = try await ScriptedRun(goal: "Add an event called \"Dentist\" to my Work calendar on 2027-01-12 at 15:00 and tell me the price on this page", maxSteps: 6, desk: NativeDesk([CalendarCapability(store: store)]))
            .start([.mac("create_event", ["title": "Dentist", "start": "2027-01-12T15:00", "calendar": "Work"]), .done("The price is 45 euros."), .done("The price is 45 euros."), .done("The price is 45 euros.")])
        #expect(!run.succeeded && run.outcome?.status == .unverified, "\(run)")
        #expect(run.summary.hasPrefix("Not confirmed") && run.summary.contains("45 euros"), "\(run.summary)")
    }

    /// The event was looked at again, what was typed into another app was not.
    @Test func oneCheckedPartDoesNotVouchForTheRest() async throws {
        let store = FakeCalendar()
        let event = ScriptedCall.mac("create_event", ["title": "Dentist", "start": "2027-01-12T15:00", "calendar": "Work"])
        let goal = "Add an event called \"Dentist\" to my Work calendar on 2027-01-12 at 15:00"
        let both = try await ScriptedRun(goal: goal + " and write hello in the chat", desk: NativeDesk([CalendarCapability(store: store)])).start([event, .type("hello"), .wait, .done("Both done.")])
        #expect(both.succeeded && both.outcome?.status == .finished, "\(both)")
        let one = try await ScriptedRun(goal: goal, desk: NativeDesk([CalendarCapability(store: FakeCalendar())])).start([event, .done("Added.")])
        #expect(one.outcome?.status == .verified, "\(one)")
        // A file that macOS wrote itself does not vouch for what was typed elsewhere either.
        let folder = try TestFolder()
        defer { folder.remove() }
        let mixed = try await ScriptedRun(goal: "Write the text ok to \(folder.path("notes.txt")) and type the total into the sheet", app: "com.example.sheets", desk: NativeDesk([FilesCapability(trash: folder.trash)]))
            .start([.mac("write_file", ["file": folder.path("notes.txt"), "text": "ok"]), .type("42"), .wait, .done("Both done.")])
        #expect(mixed.succeeded && mixed.outcome?.status == .finished, "\(mixed)")
    }

    // MARK: - Clicking again

    /// "Next" in a picture viewer: its name stays, and the picture is another one each time.
    @Test func aButtonThatChangesThePictureIsNotDead() async throws {
        final class Viewer: DesktopInputDriver, ScreenCapturing, @unchecked Sendable {
            private let base = DryRunInputDriver()
            let shown = Mutex(0)
            func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame { TextPicture(offset: shown.withLock { Double($0) * 260 }).frame() }
            func click(at point: CGPoint, button: MouseButton, clicks: Int) async throws { shown.withLock { $0 += 1 } }
            func move(to point: CGPoint) async throws {}
            func holdMouse(button: MouseButton) async throws {}
            func releaseMouse(button: MouseButton) async throws {}
            func drag(from start: CGPoint, to end: CGPoint) async throws {}
            func scroll(at point: CGPoint?, deltaX: Double, deltaY: Double) async throws {}
            func typeText(_ text: String, submit: Bool) async throws {}
            func hotkey(_ keys: [String]) async throws {}
            func openApp(_ name: String) async throws {}
            func openURL(_ urlString: String) async throws {}
            func pasteText(_ text: String) async throws {}
        }
        let viewer = Viewer()
        var script = ScriptedRun(goal: "Go to picture 11", elements: [BookingSite.button])
        (script.maxSteps, script.screen, script.driver) = (14, viewer, viewer)
        let run = try await script.start([ScriptedCall](repeating: .click, count: 10) + [.done("Picture 11 is shown.")])
        #expect(viewer.shown.withLock { $0 } == 10, "\(run.transcript?.steps.map(\.actionSummary) ?? [])")
    }

    /// The clock of the menu bar and the caret go on by themselves, whatever the button does.
    @Test func aClockDoesNotMakeADeadButtonWork() async throws {
        final class Screen: ScreenCapturing, @unchecked Sendable {
            let pictures = Mutex(0)
            func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame { TextPicture(clock: pictures.withLock { $0 += 1; return $0 }).frame() }
        }
        var script = ScriptedRun(goal: "Go to the next page", elements: [BookingSite.button])
        (script.maxSteps, script.screen, script.windowFrame) = (14, Screen(), CGRect(x: 200, y: 60, width: 900, height: 800))
        let run = try await script.start([ScriptedCall](repeating: .click, count: 10) + [.done("Not completed: it does nothing.")])
        #expect(run.clicks == StuckLoopDetector.deadClickThreshold, "\(run.clicks)")
    }

    @Test func aNumberThatCountsUpIsAnEffect() {
        var pictures = WindowPictures()
        // The film stands for a counter: another picture each time, in one small place.
        func frame(_ count: Int) -> CapturedFrame { TextPicture(film: count).frame() }
        let results = (1...8).map { pictures.isUnchanged(from: frame($0 - 1), to: frame($0), window: CGRect(x: 1050, y: 200, width: 3000, height: 3000)) }
        #expect(!results.contains(true), "\(results)")
    }

    // MARK: - Web pages

    @Test func thePersonIsToldWhichButtonIsMeant() async throws {
        let browser = FakeBrowser()
        let run = try await ScriptedRun(goal: "Refresh my profile", reviewMode: .safe, maxSteps: 5, allows: false, browser: browser)
            .start([.page("use", "Profile"), .page("click", "Delete account"), .done("Done.")])
        let text = run.transcript?.steps.map(\.actionSummary).joined(separator: "\n") ?? ""
        #expect(text.contains("\"Delete account\"") && text.contains("Profile") && text.contains("example.com"), "\(text)")
    }

    /// Nobody knows what the first press did, and the page looks the same.
    @Test func anUncertainPressOnTheSamePageIsNotRepeated() async throws {
        let browser = FakeBrowser { $0.op == .click ? BrowserAnswer(ok: false, code: "connection_lost", message: "The browser did not answer.", sent: true) : nil }
        let run = try await ScriptedRun(goal: "Refresh my profile", browser: browser).start([.page("use", "Profile"), .page("click", "Refresh"), .page("click", "Refresh"), .done("Not completed: no answer.")])
        #expect(browser.changes.count == 1, "\(browser.changes) \(run.hints)")
    }

    @Test func everythingThePlannerReadsIsSearchedForInstructions() {
        var control = PageControl(element: 1, signature: "s", kind: "list", label: "Size", value: "S")
        (control.options, control.group, control.problem) = (["S", "option words"], "group words", "problem words")
        let page = WebPage(browser: 7, browserName: "Chrome", tab: 1, title: "Shop", documents: [PageDocument(document: "d", title: "frame words", url: "https://example.com", frame: 2, controls: [control], texts: [])])
        for words in ["option words", "group words", "problem words", "frame words"] { #expect(page.words.contains(words), "\(words)") }
    }

    // MARK: - Drafts and files

    @Test func anotherWordingIsNotAnotherDraft() async throws {
        let mail = FakeMail(.lostAnswer)
        func draft(_ body: String) -> ScriptedCall { .mac("create_draft", ["to": "ana@example.com", "subject": "Lease", "body": body]) }
        let run = try await ScriptedRun(goal: "Write a Mail draft to ana@example.com with the subject \"Lease\"", desk: NativeDesk([MailDraftCapability(mail: mail)]))
            .start([draft("Hello Ana"), draft("Hello Ana!"), .done("Ready.")])
        #expect(mail.drafts.count == 1 && run.outcome?.status == .unverified, "\(run)")
    }

    @Test func aDraftZeusDidNotWriteIsLeftAlone() async throws {
        let mail = FakeMail()
        mail.state.withLock { $0.drafts["55"] = MailDraft(to: ["boss@example.com"], subject: "Private", body: "Mine") }
        await #expect(throws: NativeFailure.self) { try await MailDraftCapability(mail: mail).propose(NativeCommand(operation: "update_draft", fields: ["id": "55", "subject": "A"])) }
        #expect(mail.drafts.first?.subject == "Private")
    }

    @Test func theOldVersionOfADocumentIsKept() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let file = try folder.write("a.csv", "a,b\n1,2\n")
        let change = NativeCommand.Operation.editDocument.rawValue
        let proposal = try await DocumentCapability(trash: folder.trash).propose(NativeCommand(operation: change, fields: ["file": file, "cells": "A2=5"]))
        _ = try await proposal.apply()
        #expect(folder.text("a.csv") == "a,b\n5,2\n" && folder.text("Trash/a.csv") == "a,b\n1,2\n" && proposal.command.summary.contains("Trash"))
        let refusing = try await DocumentCapability(trash: { _ in throw CocoaError(.fileWriteUnknown) }).propose(NativeCommand(operation: change, fields: ["file": file, "cells": "A2=6"]))
        await #expect(throws: NativeFailure.self) { try await refusing.apply() }
        #expect(folder.text("a.csv") == "a,b\n5,2\n")
    }

    @Test func aFormulaIsNotPutIntoATable() throws {
        for value in ["@SUM(A1)", "+cmd|' /C calc'!A0"] { #expect(throws: NativeFailure.self, "\(value)") { try CSVTable(Data("a,b\n1,2\n".utf8)).setting([CellChange("A2=\(value)")]) } }
        for value in ["+40 (700) 100 200", "-5", "- none", "@dansi", "@dansi (Cluj)"] { #expect(try CSVTable(Data("a,b\n1,2\n".utf8)).setting([CellChange("A2=\(value)")]).values[1][0] == value) }
        #expect(throws: NativeFailure.self) { try CSVTable(Data("a,b\n1,2\n".utf8)).setting([CellChange("A2==HYPERLINK(\"http://example.com\")")]) }
    }

    /// The new file has its place already, and only the old one could not be put away.
    @Test func whatWasAlreadyReplacedIsNotCalledUnchanged() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let file = try folder.write("a.txt", "new")
        try folder.write("Target/a.txt", "old")
        let trash = folder.trash
        let files = FilesCapability(trash: { url in
            if url.path == file { throw CocoaError(.fileWriteUnknown) }
            try trash(url)
        })
        let proposal = try await files.propose(NativeCommand(operation: "move_files", fields: ["files": file, "to": folder.path("Target"), "replace": "yes"]))
        await #expect { try await proposal.apply() } throws: { if case NativeFailure.uncertain = $0 { true } else { false } }
    }

    @Test func aStoppedCopyTakesBackWhatItMade() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let names = (1...3).map { "\($0).txt" }
        for name in names { try folder.write(name) }
        try folder.write("Target/x.txt")
        let proposal = try await FilesCapability(trash: folder.trash).propose(NativeCommand(operation: "copy_files", fields: ["files": names.map(folder.path).joined(separator: "\n"), "to": folder.path("Target")]))
        let copying = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await proposal.apply()
        }
        await #expect(throws: (any Error).self) { try await copying.value }
        #expect(folder.names("Target") == ["x.txt"])
    }
}
