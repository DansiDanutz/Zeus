import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop

/// A shop with one button. The page says what became of the order.
private final class Shop: Sendable {
    enum Answer { case confirms, declines, silent }
    let answer: Answer, total: [String], isTotalHidden: Bool
    let presses = Mutex(0), questions = Mutex(0), isShown = Mutex(false)

    init(_ answer: Answer = .confirms, total: [String] = ["Total", "4.800 €"], isTotalHidden: Bool = false) {
        (self.answer, self.total, self.isTotalHidden) = (answer, total, isTotalHidden)
    }

    static let button = UIElementSummary(
        elementID: 1, role: "AXButton", title: "Place order", label: "", value: "", frameX: 100, frameY: 100, frameWidth: 80, frameHeight: 24,
        normalizedCenterX: 100, normalizedCenterY: 100)

    var page: WindowText {
        guard presses.withLock({ $0 }) > 0 else {
            return WindowText(texts: ["Your basket", "VW Passat"] + (isTotalHidden && !isShown.withLock { $0 } ? [] : total), fields: [])
        }
        switch answer {
        case .confirms: return WindowText(texts: ["Thank you", "Your order is confirmed.", "Order number: 1042"], fields: [])
        case .declines: return WindowText(texts: ["Your basket", "The payment was declined."], fields: [])
        case .silent: return WindowText(texts: ["Please wait"], fields: [])
        }
    }

    func run(goal: String = "Order the VW Passat from this page", mandate: MissionMandate? = nil, store: MandateStore? = nil, cap: Double = 0, isExecutor: Bool = false,
             allows: Bool = false, _ calls: [ScriptedCall]) async throws -> ScriptedRun.Outcome {
        var script = ScriptedRun(goal: goal, elements: [Self.button], page: { _ in self.page }, driver: SlowDriver { self.presses.withLock { $0 += 1 } })
        (script.mandate, script.mandateStore, script.spendCap, script.isExecutor, script.allows) = (mandate, store, cap, isExecutor, allows)
        script.onQuestion = { self.questions.withLock { $0 += 1 } }
        script.onHint = { if $0.contains("Bring the total into view") { self.isShown.withLock { $0 = true } } }
        return try await script.start(calls)
    }
}

@Suite("Gaps found in executor mode")
struct ExecutorGapsTests {
    private func budget(_ amount: Double, _ body: (MandateStore, MissionMandate) async throws -> Void) async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let store = MandateStore(url: folder.url.appendingPathComponent("mandates.json"))
        let mandate = MissionMandate(title: "VW Passat", maxSpend: amount, currency: "EUR")
        try store.save(mandate)
        try await body(store, mandate)
    }

    // MARK: - Prices

    @Test(arguments: [("4.800 €", 4800, "EUR"), ("€4,800", 4800, "EUR"), ("1.234,56 €", 1234.56, "EUR"), ("$1,234.56", 1234.56, "USD"), ("48,50 EUR", 48.5, "EUR"),
                      ("1250 lei", 1250, "RON"), ("1.250,50 RON", 1250.5, "RON"), ("4 800 €", 4800, "EUR"), ("£48.00", 48, "GBP"), ("CHF 1'200", 1200, "CHF"), ("1.234.567 €", 1_234_567, "EUR"), ("€0.99", 0.99, "EUR")])
    func pricesAreReadAsTheCountryWritesThem(_ text: String, _ value: Double, _ currency: String) {
        #expect(SpendAmount.all(in: "Buy for \(text) now") == [SpendAmount(value, currency)])
    }

    @Test func theTotalCountsAndNotEveryPrice() {
        func price(_ texts: [String], button: String = "Place order") -> SpendAmount? { SpendAmount.price(button: button, page: texts) }
        #expect(price(["Tyres 300 €", "Subtotal 300 €", "Delivery 20 €", "Total", "320 €"]) == SpendAmount(320, "EUR"))
        #expect(price(["Total de plată: 1.250 lei"]) == SpendAmount(1250, "RON"))
        #expect(price(["Now 20 €", "Was 30 €"]) == nil, "Nobody knows which one it is.")
        #expect(price(["Only 20 €"]) == SpendAmount(20, "EUR") && price(["Try 3 times"]) == nil)
        #expect(price(["Total 320 €"], button: "Pay 340 €") == SpendAmount(340, "EUR"))
    }

    // MARK: - The budget

    @Test func aPurchaseIsTakenOffTheBudgetAndTheNextOneTooManyIsNotMade() async throws {
        try await budget(5000) { store, mandate in
            let first = Shop()
            let run = try await first.run(mandate: mandate, store: store, [.click, .click, .done("Ordered."), .done("Ordered.")])
            #expect(first.presses.withLock { $0 } == 1 && first.questions.withLock { $0 } == 0, "\(run)")
            #expect(store.mandate(id: mandate.id)?.spentSoFar == 4800)
            let second = Shop()
            let next = try await second.run(mandate: store.mandate(id: mandate.id), store: store, [.click, .click, .done("Ordered.")])
            #expect(second.presses.withLock { $0 } == 0 && second.questions.withLock { $0 } > 0, "\(next)")
            #expect(store.mandate(id: mandate.id)?.spentSoFar == 4800)
        }
    }

    @Test func aBudgetThatIsUsedUpIsNoFreePass() async throws {
        #expect(MissionMandate(title: "x", maxSpend: 100, spentSoFar: 100).spendLimit == SpendLimit(0, "USD"))
        #expect(MissionMandate(title: "x").spendLimit == nil)
        #expect(!SpendLimit(0, "EUR").allows(SpendAmount(1, "EUR")) && SpendLimit(5000, "EUR").allows(SpendAmount(4800, "EUR")))
        #expect(SpendLimit(300, "EUR").allows(SpendAmount(1250, "RON")) && !SpendLimit(200, "EUR").allows(SpendAmount(1250, "RON")))
    }

    @Test func whatTheShopRefusedIsGivenBack() async throws {
        try await budget(5000) { store, mandate in
            let shop = Shop(.declines)
            let run = try await shop.run(mandate: mandate, store: store, [.click, .click, .wait, .done("It was declined.")])
            #expect(shop.presses.withLock { $0 } > 0 && store.mandate(id: mandate.id)?.spentSoFar == 0, "\(run)")
        }
    }

    @Test func whatNobodyKnowsCountsAsSpent() async throws {
        try await budget(5000) { store, mandate in
            let run = try await Shop(.silent).run(mandate: mandate, store: store, [.click, .click, .wait, .done("Ordered.")])
            #expect(store.mandate(id: mandate.id)?.spentSoFar == 4800, "\(run)")
        }
    }

    /// The order is out and unanswered. That something else could not be typed afterwards gives no money back.
    @Test func whatAnotherStepCouldNotSendIsNoRefund() async throws {
        try await budget(5000) { store, mandate in
            let shop = Shop(.silent)
            let run = try await shop.run(mandate: mandate, store: store, [.click, .type("<path>"), .wait, .done("Ordered.")])
            #expect(shop.presses.withLock { $0 } == 1 && run.transcript?.steps.contains { $0.actionSummary.hasPrefix("not sent") } == true, "\(run)")
            #expect(store.mandate(id: mandate.id)?.spentSoFar == 4800, "\(run)")
        }
    }

    /// "Buy now" went out, "Place order" did not: the first one still counts.
    @Test func anUnsentSecondPressLeavesTheFirstOneBooked() async throws {
        try await budget(5000) { store, mandate in
            let session = AgentSession(goal: "Order", config: ZeusConfig(), planner: DemoScriptedClient(), capturer: SyntheticScreenCapture(), inputDriver: DryRunInputDriver(),
                                       activeMandate: mandate, mandateStore: store)
            await session.noteSpending("Buy now", price: SpendAmount(300, "EUR"))
            await session.beginSpendingStep()
            await session.takeBackUnsentSpending()
            #expect(store.mandate(id: mandate.id)?.spentSoFar == 300)
            await session.noteSpending("Place order", price: SpendAmount(320, "EUR"))
            #expect(store.mandate(id: mandate.id)?.spentSoFar == 320)
            await session.takeBackUnsentSpending()
            #expect(store.mandate(id: mandate.id)?.spentSoFar == 300)
            await session.takeBackSpending()
            #expect(store.mandate(id: mandate.id)?.spentSoFar == 0)
        }
    }

    /// Zeus looks for the price itself. The person is not asked.
    @Test func aPriceOutOfSightIsLookedForWithoutAQuestion() async throws {
        try await budget(5000) { store, mandate in
            let shop = Shop(isTotalHidden: true)
            let run = try await shop.run(mandate: mandate, store: store, [.click, .scroll, .click, .click, .done("Ordered."), .done("Ordered.")])
            #expect(run.hints.contains { $0.contains("Bring the total into view") }, "\(run.hints)")
            #expect(shop.presses.withLock { $0 } == 1 && shop.questions.withLock { $0 } == 0 && store.mandate(id: mandate.id)?.spentSoFar == 4800, "\(run)")
        }
    }

    @Test func withoutABudgetMoneyIsNoReasonToStop() async throws {
        let shop = Shop(total: [])
        let run = try await shop.run(isExecutor: true, [.click, .click, .done("Ordered."), .done("Ordered.")])
        #expect(shop.presses.withLock { $0 } == 1 && shop.questions.withLock { $0 } == 0, "\(run)")
    }

    // MARK: - Mandates

    @Test func aMandateIsOnlyUsedForWhatItWasMadeFor() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let store = MandateStore(url: folder.url.appendingPathComponent("mandates.json"))
        let car = MissionMandate(title: "Buy a used VW Passat", criteria: "max 200k km, answer the seller by mail, diesel"), desk = MissionMandate(title: "car")
        try store.save(car)
        try store.save(desk)
        #expect(store.match(goal: "Look for a VW Passat near Berlin")?.id == car.id)
        #expect(store.match(goal: "Answer the mail about the diesel invoice") == nil)
        #expect(store.match(goal: "Send a birthday card to Ana") == nil)
    }

    /// Without the mandate Zeus would not ask, so it does not with one either.
    @Test func aMandateNeverMakesZeusMoreHesitant() {
        let context = WindowContextSnapshot(frontmostAppName: "Chrome", frontmostBundleID: "com.google.Chrome", windowTitle: "Shop")
        let buy = DesktopAction.click(target: .query("Buy now"), button: .left, clicks: 1)
        #expect(SafetyGate.evaluate(action: buy, context: context, reviewMode: .never, resolvedTargetLabel: "Buy now", allowDestructiveInNeverMode: true,
                                    executorPolicyMode: true, mandateCapabilities: [.email]) == .allow)
    }

    // MARK: - Mail

    private final class Outbox: MailMessaging {
        let sent: Mutex<[String]>, delivers: Bool
        init(_ sent: [String] = [], delivers: Bool) { self.sent = Mutex(sent); self.delivers = delivers }
        func access() -> NativeAccess { .allowed }
        func requestAccess() async -> NativeAccess { .allowed }
        func create(_ draft: MailDraft) async throws -> String { "1" }
        func update(_ id: String, to draft: MailDraft, adding attachments: [String]) async throws {}
        func draft(_ id: String) async throws -> MailDraft? { nil }
        func listMessages(mailbox: String, query: String?, sender: String?, unreadOnly: Bool, limit: Int) async throws -> [MailMessage] { [] }
        func readMessage(id: String, mailbox: String?) async throws -> MailMessage? { MailMessage(id: id, sender: "Ana Pop <ana@example.com>", subject: "Offer") }
        private func send() -> String { if delivers { sent.withLock { $0.append("new \($0.count)") } }; return "sent" }
        func replyMessage(id: String, body: String, replyAll: Bool, sendNow: Bool, attachments: [String]) async throws -> String { send() }
        func sendMessage(_ draft: MailDraft) async throws -> String { send() }
        func sendDraft(id: String) async throws -> String { send() }
        func sentMessages(subject: String, to: [String]) async throws -> Set<String> {
            #expect(to.allSatisfy { !$0.contains("<") }, "Mail compares plain addresses.")
            return sent.withLock { Set($0) }
        }
    }

    @Test func anEarlierMailWithTheSameSubjectProvesNothing() async throws {
        for delivers in [true, false] {
            let desk = MailDraftCapability(mail: Outbox(["old"], delivers: delivers), waits: [.milliseconds(1)])
            for command in [try NativeCommand(operation: "send_message", fields: ["to": "ana@example.com", "subject": "Offer", "body": "Yes"]),
                            try NativeCommand(operation: "reply_message", fields: ["id": "7", "body": "Yes"])] {
                let proposal = try await desk.propose(command)
                let check = try await proposal.check(try await proposal.apply())
                #expect(check.missing.isEmpty == delivers, "\(command.operation): \(check)")
            }
        }
    }

    // MARK: - Documents

    /// The new version vanishes right when the old one has gone to the Trash.
    @Test func aDocumentComesBackWhenSavingFails() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let file = try folder.write("notes.csv", "a,b\n1,2\n"), trash = folder.trash, place = folder.url
        let proposal = try await DocumentCapability(trash: { url in
            try trash(url)
            for name in try FileManager.default.contentsOfDirectory(atPath: place.path) where name.hasPrefix(".zeus-") && !name.hasPrefix(".zeus-old-") {
                try FileManager.default.removeItem(at: place.appendingPathComponent(name))
            }
        }).propose(NativeCommand(operation: "edit_document", fields: ["file": file, "cells": "A2=5"]))
        await #expect(throws: NativeFailure.self) { try await proposal.apply() }
        #expect(folder.text("notes.csv") == "a,b\n1,2\n" && folder.names() == ["notes.csv"], "\(folder.names())")
    }

    @Test func theLockOfAnotherDocumentLocksNothing() throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let file = URL(fileURLWithPath: try folder.write("Annual report.docx"))
        try folder.write("~$report.docx")
        #expect(!DocumentCapability.hasOfficeLock(for: file))
        try folder.write("~$nual report.docx")
        #expect(DocumentCapability.hasOfficeLock(for: file))
    }
}

@Suite("Saved cards in a real page", .serialized, .enabled(if: IsolatedBrowser.isAvailable, "Needs the test build of Chromium and a built zeus"))
struct VaultInPageTests {
    @Test func aSavedCardGoesOnlyIntoACardFieldAndIsNeverReadBack() async throws {
        let site = try await FixtureWebsite()
        defer { site.stop() }
        let browser = try await IsolatedBrowser(site.address("/card"))
        defer { browser.close() }
        let tab = try await browser.tab("/card").tab
        let page = try await browser.read(tab)
        let stray = try await browser.act(.fillVault, "Note", "4111222233334444", on: page, tab: tab)
        #expect(!stray.ok && stray.code == "wrong_kind", "\(stray)")
        for (label, secret) in [("Name on card", "ANA POP"), ("Card number", "4111222233334444")] {
            #expect(try await browser.act(.fillVault, label, secret, on: page, tab: tab).ok, "\(label)")
        }
        let after = try await browser.read(tab)
        #expect(after.controls.filter { $0.vaultHint != nil }.map(\.value) == ["(hidden)", "(hidden)"], "\(after.controls)")
        #expect(after.controls.first { $0.label == "Note" }?.value == "" && !"\(after)".contains("4111222233334444") && !"\(after)".contains("ANA POP"))
    }
}
