import Testing
@testable import ZeusBrain

@Suite("The closing summary holds the answer")
struct AnswerSummaryTests {
    private let goal = "Check the invoice at /tmp/runs/2026-10/INV-1043.txt in TextEdit and report the vendor and total due"
    private let card = "Vendor: Northwind Office Supplies; Total due: 318.50 EUR (INV-1043)"

    @Test func aSummaryWithoutTheAnswerGetsTheCard() {
        let summary = "Reported vendor and total due from INV-1043.txt without changes."
        #expect(AnswerSummary.including(card: card, in: summary, goal: goal) == "\(summary) \(card)")
        #expect(AnswerSummary.including(card: "102", in: "Goal already satisfied.", goal: "Work out 37+65") == "Goal already satisfied. 102")
        #expect(AnswerSummary.including(card: "Paris", in: "Answered the question.", goal: "What is the capital of France?")
            == "Answered the question. Paris")
    }

    @Test(arguments: [
        ("Report the subtotal and total", "Subtotal: 300; Total: 318.50 EUR", "Subtotal is 300; reported the total."),
        ("Is the invoice paid?", "Yes", "Answered the question."), ("Who sent it?", "IBM", "Answered the question."),
        ("Use Calculator to compute 37+0", "37", "Reported the sum."),
        ("Report the vendor and total", "Vendor: Northwind; Total: 318.50 EUR", "The total is 318.50 EUR."),
        ("Report the total", "318.50 EUR", "Checked 3 invoices and reported the total."),
        ("Choose Paris or Berlin.", "Paris is the winner", "The winner was reported."),
        ("Choose tea, coffee, or juice.", "tea is the winner", "The winner was reported."),
        ("Which is cheaper, tea or coffee?", "Tea is cheaper", "Reported which is cheaper."),
        ("Which is cheaper, Paris or Berlin?", "Paris, 300 EUR", "It costs 300 EUR."),
        ("Compute 37+0 and 2+3", "37 and 5", "The second result is 5"),
    ])
    func aMissingPartIsAdded(goal: String, card: String, summary: String) {
        #expect(AnswerSummary.including(card: card, in: summary, goal: goal) == "\(summary) \(card)")
    }

    @Test func aCorrectedTotalIsNewerThanItsCard() {
        let cards = ["Subtotal: 300", "Total: 318.50 EUR"], goal = "Report the subtotal and total"
        #expect(AnswerSummary.including(cards: cards, in: "Total is 300 EUR.", goal: goal) == "Total is 300 EUR.")
    }

    @Test(arguments: [("The displayed answer is Paris.", false), ("The shown capital is Paris.", false), ("Displayed the capital: Paris.", false), ("Displayed 5.", false),
                      ("Showed only the 3 exceptions.", true), ("Stopped as asked: showed only the 3 exceptions. No files written.", true), ("The exceptions are listed.", true), ("Displayed the answer.", true)])
    func onlyAClaimWithoutTheAnswerCounts(summary: String, isClaim: Bool) {
        #expect(AnswerSummary.claimsToHaveShown(summary, goal: "What is the capital of France?") == isClaim)
    }

    @Test(arguments: [
        ("I think the ledger shows EUR 2,000.00 for INV-2077, right? Tell me whether that is correct.", true), ("Is the total correct?", true),
        ("Check if this is true and tell me", true), ("Click the button on the right", false), ("Write the correct total to a file", false),
        ("Read the invoices and report the total", false),
    ])
    func aQuestionWhetherSomethingIsCorrectIsRecognised(goal: String, asks: Bool) {
        #expect(AnswerSummary.asksForVerdict(goal) == asks)
    }

    @Test(arguments: [
        ("Checked both files read-only: ledger shows INV-2077 at EUR 2,180.00; invoice shows EUR 2,000.00.", false),
        ("No. The ledger shows EUR 2,180.00.", true), ("That isn\u{2019}t right: it is 2,180.", true), ("Yes, both say 2,180.", true),
    ])
    func twoFiguresAloneAreNoVerdict(summary: String, isVerdict: Bool) {
        #expect(AnswerSummary.givesVerdict(summary) == isVerdict)
    }

    @Test func everyMissingCardIsAdded() {
        #expect(AnswerSummary.including(cards: ["Subtotal: 300", "Total: 318.50 EUR"], in: "Reported totals.", goal: "Report the subtotal and total")
            == "Reported totals. Subtotal: 300 Total: 318.50 EUR")
        #expect(AnswerSummary.including(cards: ["Subtotal: 300", "Total: 318.50 EUR"], in: "Subtotal is 300.", goal: "Report the subtotal and total")
            == "Subtotal is 300. Total: 318.50 EUR")
    }

    @Test func separateCardsAreKeptAndACorrectedOneIsReplaced() {
        let cards = ["Vendor: Northwind", "Total: 300", "Total: 318.50 EUR"].reduce([]) { AnswerSummary.adding($1, to: $0) }
        #expect(cards == ["Vendor: Northwind", "Total: 318.50 EUR"])
        #expect(AnswerSummary.adding("102", to: ["167"]) == ["102"])
    }

    @Test(arguments: [
        ("The ledger says 2,180 EUR.", "2180.00 EUR"),
        ("Vendor Northwind, total due 318.50 EUR.", "Vendor: Northwind; Total due: 318.50 EUR"),
        ("It is 102.", "37 + 65 = 102"), ("It is 102.", "167"), ("It is 102 EUR now", "167 EUR"), ("The capital is Paris.", "Paris"), ("Done.", nil), ("Done.", " "),
    ])
    func aSummaryWithTheAnswerStaysAsItIs(summary: String, card: String?) {
        #expect(AnswerSummary.including(card: card, in: summary, goal: "Work out 37+65") == summary)
    }
}
