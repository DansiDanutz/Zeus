import Foundation
import Testing
@testable import ZeusDesktop

/// Zeus's connection, the native host and the extension in a real browser of its own.
@Suite("Web pages through the browser extension", .serialized, .enabled(if: IsolatedBrowser.isAvailable, "Needs the test build of Chromium and a built zeus"))
struct BrowserRoundTripTests {
    private func with(_ path: String, _ body: (IsolatedBrowser, FixtureWebsite, Int) async throws -> Void) async throws {
        let site = try await FixtureWebsite()
        defer { site.stop() }
        let browser = try await IsolatedBrowser(site.address(path))
        defer { browser.close() }
        try await body(browser, site, try await browser.tab(path).tab)
    }

    @Test func aFormIsFilledAndSentOnce() async throws {
        try await with("/book") { browser, site, tab in
            let page = try await browser.read(tab)
            for (op, label, value) in [(BrowserRequest.Operation.fill, "Name", "Ana"), (.select, "Restaurant", "Bistro Red East"), (.fill, "Date", "2027-01-12"),
                                       (.select, "Time", "19:00"), (.select, "People", "4"), (.check, "Window seat", "on")] {
                let answer = try await browser.act(op, label, value, on: page, tab: tab)
                #expect(answer.ok && answer.value == value, "\(label): \(answer)")
            }
            #expect(site.submissions.isEmpty)
            let sent = try await browser.act(.click, "Book table", on: page, tab: tab)
            #expect(sent.ok && sent.sent == true, "\(sent)")
            let after = try await browser.read(tab)
            #expect(after.texts.contains("Your table at Bistro Red East is confirmed for 4 people on 2027-01-12 at 19:00."), "\(after.texts)")
            #expect(site.submissions == [.init(path: "/book", fields: ["name": "Ana", "branch": "Bistro Red East", "date": "2027-01-12", "time": "19:00", "people": "4", "window": "yes"])])
            // The page is another one now, so nothing chosen on the old one is pressed.
            let late = try await browser.act(.click, "Book table", on: page, tab: tab)
            #expect(late.code == "document_changed" && site.submissions.count == 1, "\(late)")
        }
    }

    @Test func onlyTheNamedTabIsUsed() async throws {
        try await with("/links") { browser, site, tab in
            let opened = try await browser.act(.click, "Open booking", on: try await browser.read(tab), tab: tab)
            #expect(opened.opened?.count == 1, "\(opened)")
            let first = try await browser.tab("/book").tab
            _ = try await browser.act(.click, "Open booking", on: try await browser.read(tab), tab: tab)
            let twins = try #require(await browser.ask(BrowserRequest(op: .tabs)).tabs).filter { $0.url.hasSuffix("/book") }.map(\.tab)
            #expect(twins.count == 2)
            let page = try await browser.read(first)
            #expect(try await browser.act(.fill, "Name", "Ana", on: page, tab: first).ok)
            // The same number and the same field in the tab beside it is another field.
            let twin = try #require(twins.first { $0 != first })
            let stray = try await browser.act(.fill, "Name", "Bob", on: page, tab: twin)
            #expect(stray.code == "document_changed" && stray.sent != true, "\(stray)")
            #expect(try await browser.read(twin).controls.first { $0.label == "Name" }?.value == "")
            #expect(try await browser.read(first).controls.first { $0.label == "Name" }?.value == "Ana")
            #expect(site.submissions.isEmpty)
        }
    }

    @Test func aFieldThatWasDrawnAgainIsNotGuessedAt() async throws {
        try await with("/redraws") { browser, _, tab in
            let page = try await browser.read(tab)
            #expect(try await browser.act(.select, "Restaurant", "Bistro Red East", on: page, tab: tab).ok)
            let gone = try await browser.act(.select, "People", "4", on: page, tab: tab)
            #expect(gone.code == "control_gone" && gone.sent != true, "\(gone)")
            #expect(try await browser.act(.select, "People", "4", on: try await browser.read(tab), tab: tab).value == "4")
        }
    }

    @Test func aButtonThatBecameAnotherOneIsNotPressed() async throws {
        try await with("/swaps") { browser, site, tab in
            let page = try await browser.read(tab)
            #expect(try await browser.act(.click, "Next", on: page, tab: tab).ok)
            let other = try await browser.act(.click, "Archive", on: page, tab: tab)
            #expect(other.code == "control_changed" && other.message?.contains("Delete all") == true, "\(other)")
            #expect(site.submissions.isEmpty)
        }
    }

    @Test func aDialogKeepsWhatIsBehindItUntouched() async throws {
        try await with("/dialog") { browser, _, tab in
            let page = try await browser.read(tab)
            #expect(try await browser.act(.click, "Open details", on: page, tab: tab).ok)
            #expect(try await browser.act(.fill, "Email", "a@b.c", on: page, tab: tab).code == "control_covered")
            let open = try await browser.read(tab)
            #expect(open.dialog?.contains("Are these details right?") == true)
            #expect(open.controls.first { $0.label == "Email" }?.covered == true)
            #expect(try await browser.act(.fill, "Nickname", "Ani", on: open, tab: tab).ok)
            #expect(try await browser.act(.click, "Close details", on: open, tab: tab).ok)
            #expect(try await browser.act(.fill, "Email", "a@b.c", on: page, tab: tab).ok)
        }
    }

    @Test func framesAreReadWhereAllowedAndCountedWhereNot() async throws {
        try await with("/frames") { browser, site, tab in
            let answer = await browser.ask(BrowserRequest(op: .read, tab: tab))
            #expect(answer.documents?.count == 2 && answer.unreadableFrames == 1, "\(answer)")
            let inner = try #require(answer.documents?.first { $0.title == "Inner" })
            #expect(inner.frame != 0)
            #expect(try await browser.act(.fill, "Voucher", "ZX-1", on: inner, tab: tab).ok)
            _ = try await browser.act(.click, "Apply voucher", on: inner, tab: tab)
            #expect(site.submissions == [.init(path: "/inner", fields: ["voucher": "ZX-1"])])
        }
    }

    @Test func secretsAreNeitherReadNorWritten() async throws {
        try await with("/secrets") { browser, _, tab in
            let answer = await browser.ask(BrowserRequest(op: .read, tab: tab))
            #expect(!"\(answer)".contains("hunter2") && !"\(answer)".contains("4111111111111111"), "\(answer)")
            let page = try #require(answer.documents?.first)
            #expect(page.controls.first { $0.label == "User" }?.value == "ana")
            for label in ["Password", "Card number"] {
                #expect(page.controls.first { $0.label == label }?.protected == true)
                #expect(try await browser.act(.fill, label, "x", on: page, tab: tab).code == "protected")
            }
        }
    }

    @Test func aSecretIsKnownByItsNameToo() async throws {
        try await with("/hidden-secrets") { browser, _, tab in
            let answer = await browser.ask(BrowserRequest(op: .read, tab: tab))
            #expect(!"\(answer)".contains("4111111111111111") && !"\(answer)".contains("918273"), "\(answer)")
            let controls = try #require(answer.documents?.first).controls
            #expect(controls.filter { $0.protected == true }.map(\.label) == ["Number", "Digits", "Verification code", "One-time code", "CVV2", "Parolă", "PIN", "Enter your 4-digit PIN", "PIN (4 digits)", "ATM PIN", "Secret", "Last field"], "\(controls)")
            #expect(controls.filter { $0.protected != true }.map(\.value) == ["Ana", "Milk", "TEN", "Cluj", "400001", "Garden", "Park", "Your password is in the letter"], "\(controls)")
        }
    }

    /// The text of such a field is part of the page, so it could come back as a text, a name, a row or a dialog.
    @Test func aSecretInAnEditableTextIsReadNowhere() async throws {
        try await with("/editable-secrets") { browser, _, tab in
            let answer = await browser.ask(BrowserRequest(op: .read, tab: tab))
            #expect(!"\(answer)".contains("hunter2"), "\(answer)")
            let page = try #require(answer.documents?.first)
            #expect(page.controls.filter { $0.protected == true }.count == 5, "\(page.controls)")
            #expect(page.controls.first { $0.label == "Notes" }?.value == "Water the plants")
            #expect(page.texts.contains("Water the plants") && page.texts.contains("Mail account") && page.dialog?.contains("Change the entry") == true, "\(page)")
        }
    }

    @Test func aButtonBesideAnotherInvoiceIsNotPressed() async throws {
        try await with("/rows") { browser, site, tab in
            let page = try await browser.read(tab)
            #expect(try await browser.act(.click, "Refresh", on: page, tab: tab).ok)
            let other = try await browser.act(.click, "Remove", on: page, tab: tab)
            #expect(other.code == "control_changed" && other.sent != true && site.submissions.isEmpty, "\(other)")
            let next = try await browser.read(tab)
            #expect(try await browser.act(.click, "Wait", on: next, tab: tab).ok)
            #expect(try await browser.act(.click, "Remove", on: next, tab: tab).ok, "A clock in the row is no other invoice")
            #expect(try await browser.act(.click, "Later", on: next, tab: tab).ok)
            #expect(try await browser.act(.click, "Remove", on: next, tab: tab).code == "control_changed", "Another arrival is another booking")
        }
    }

    @Test func whatThePageMakesOfAValueIsTold() async throws {
        try await with("/limits") { browser, _, tab in
            let page = try await browser.read(tab)
            let short = try await browser.act(.fill, "Code", "abcdef", on: page, tab: tab)
            #expect(short.code == "not_accepted" && short.value == "ABC", "\(short)")
            let mail = try await browser.act(.fill, "Mail", "nonsense", on: page, tab: tab)
            #expect(mail.ok && mail.problem?.isEmpty == false, "\(mail)")
            #expect(try await browser.act(.fill, "Fixed", "y", on: page, tab: tab).code == "control_disabled")
            #expect(try await browser.act(.click, "Pay", on: page, tab: tab).code == "control_disabled")
            #expect(try await browser.act(.scroll, "Far away", on: page, tab: tab).ok)
            let up = await browser.ask(BrowserRequest(op: .scroll, tab: tab, document: page.document, value: "-5000"))
            #expect(up.ok && (up.moved ?? 0) < 0, "\(up)")
            let end = await browser.ask(BrowserRequest(op: .scroll, tab: tab, document: page.document, value: "-500"))
            #expect(end.moved == 0, "\(end)")
        }
    }

    @Test func aSiteThatWasNotAllowedIsLeftAlone() async throws {
        let site = try await FixtureWebsite()
        defer { site.stop() }
        let browser = try await IsolatedBrowser(site.address("/book", host: "localhost"))
        defer { browser.close() }
        #expect(await browser.ask(BrowserRequest(op: .tabs)).tabs == [])
        // Numbers of tabs are easy to guess, so the site is looked at again for every request.
        for number in 1...40 {
            let answer = await browser.ask(BrowserRequest(op: .read, tab: number))
            #expect(!answer.ok && ["tab_gone", "not_allowed"].contains(answer.code), "\(answer)")
        }
    }

    @Test func aLostConnectionAfterAPressIsUncertain() async throws {
        try await with("/message") { browser, _, tab in
            // The page waits for a person to close its message, so there is no answer.
            let answer = try await browser.act(.click, "Say hello", on: try await browser.read(tab), tab: tab)
            #expect(answer.ok || answer.sent == true, "\(answer)")
        }
        let site = try await FixtureWebsite()
        defer { site.stop() }
        let browser = try await IsolatedBrowser(site.address("/book"))
        defer { browser.close() }
        let tab = try await browser.tab("/book").tab, page = try await browser.read(tab)
        browser.quit()
        let gone = try await browser.act(.click, "Book table", on: page, tab: tab)
        #expect(gone.code == "not_connected" && gone.sent != true, "\(gone)")
        #expect(browser.link.browsers().isEmpty && site.submissions.isEmpty)
    }

    @Test func aCancelledRequestIsNotSentAgain() async throws {
        try await with("/silent") { browser, site, tab in
            let page = try await browser.read(tab)
            for (label, value) in [("Name", "Ana"), ("Date", "2027-01-12")] { _ = try await browser.act(.fill, label, value, on: page, tab: tab) }
            let button = try #require(page.controls.first { $0.label == "Book table" })
            let press = BrowserRequest(op: .click, tab: tab, frame: 0, document: page.document, element: button.element, signature: button.signature)
            let link = browser.link, id = browser.id
            let asking = Task { await link.ask(press, browser: id) }
            try await Task.sleep(for: .milliseconds(40))
            asking.cancel()
            let answer = await asking.value
            #expect(!answer.ok && answer.sent == true || site.submissions.isEmpty, "\(answer)")
            // The same request again, as after a lost answer: it is recognised and not carried out.
            let again = await browser.ask(press)
            #expect(!again.ok, "\(again)")
            #expect(site.submissions.count <= 1)
        }
    }
}
