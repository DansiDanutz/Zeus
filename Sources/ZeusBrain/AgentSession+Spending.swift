import Foundation
import ZeusCore
import ZeusDesktop

/// What was spent in this task, as long as the page may still take it back.
struct Spending: Equatable {
    let price: SpendAmount
    /// What was taken off the budget, in its currency.
    let taken: Double
}

/// What the step that is being carried out did to the budget.
enum SpendingOfStep: Equatable {
    case none, booked(insteadOf: Spending?)
}

extension AgentSession {
    /// How often Zeus looks for a price by itself before it presses.
    static let maxPriceLooks = 2

    /// The tighter of the two that the person set. Nil when there is none: then money is no reason to stop.
    func spendLimit(for price: SpendAmount?) -> SpendLimit? {
        let own = config.maxAutoSpendUSD > 0 ? SpendLimit(config.maxAutoSpendUSD, "USD") : nil
        guard let mandate = effectiveMandate, let budget = budget(of: mandate) else { return own }
        guard let own else { return budget }
        return price.map(own.allows) == false ? own : budget
    }

    /// Another task may have spent from the same budget meanwhile. An unfinished order that is sent again counts once.
    private func budget(of mandate: MissionMandate) -> SpendLimit? {
        guard let limit = (mandateStore?.mandate(id: mandate.id) ?? mandate).spendLimit else { return nil }
        return SpendLimit(limit.amount + (openSpending?.taken ?? 0), limit.currency)
    }

    func price(of label: String?, in context: WindowContextSnapshot) -> SpendAmount? {
        guard let label, SafetyGate.isSpendLabel(label) else { return nil }
        return SpendAmount.price(button: label, page: pageText(context).texts)
    }

    static func presses(_ action: DesktopAction) -> Bool {
        switch action {
        case .click, .doubleClick, .menu: true
        case let .page(command): command.operation == .click
        default: false
        }
    }

    private func isPriceMissing(_ label: String?, price: SpendAmount?) -> Bool {
        effectiveExecutorPolicyMode && price == nil && label.map(SafetyGate.isFinalSpend) == true && spendLimit(for: nil) != nil
    }

    /// Zeus has looked, and still nobody knows whether it stays within the budget that the person set.
    func isPriceUnknown(_ action: DesktopAction, label: String?, price: SpendAmount?) -> Bool {
        Self.presses(action) && isPriceMissing(label, price: price) && priceLooks >= Self.maxPriceLooks
    }

    /// With a budget and no price in sight, Zeus looks for the price itself instead of asking the person.
    func hintToFindPrice(_ label: String?, price: SpendAmount?) -> String? {
        guard isPriceMissing(label, price: price), let label, let limit = spendLimit(for: nil), priceLooks < Self.maxPriceLooks else { return nil }
        priceLooks += 1
        return "Not pressed yet: the price of \"\(SessionTranscript.sanitize(label))\" is not in sight, and \(String(format: "%.2f %@", limit.amount, limit.currency)) may be spent. "
            + "Bring the total into view (scroll, or open the basket or order summary), then press it. Do not ask the person for it."
    }

    /// The press goes out now, so the money counts as spent until the page says otherwise.
    func noteSpending(_ label: String?, price: SpendAmount?) {
        guard let label, SafetyGate.isFinalSpend(label), let price else { return }
        // "Buy now" and then "Place order" is one purchase.
        let earlier = openSpending
        takeBackSpending()
        spendingOfStep = .booked(insteadOf: earlier)
        guard let mandate = effectiveMandate, mandate.maxSpend > 0 else { return }
        let amount = price.converted(to: mandate.currency) ?? price.value
        openSpending = Spending(price: price, taken: amount)
        book(amount, on: mandate)
    }

    /// What the steps before booked was sent. Only what this one books can turn out to be unsent.
    func beginSpendingStep() { spendingOfStep = .none }

    /// This press did not leave this Mac. What an earlier one booked stays booked.
    func takeBackUnsentSpending() {
        guard case let .booked(earlier) = spendingOfStep else { return }
        spendingOfStep = .none
        takeBackSpending()
        guard let earlier, let mandate = activeMandate else { return }
        openSpending = earlier
        book(earlier.taken, on: mandate)
    }

    /// The shop refused it.
    func takeBackSpending() {
        guard let spending = openSpending else { return }
        openSpending = nil
        if let mandate = activeMandate { book(-spending.taken, on: mandate) }
    }

    /// The shop confirmed it. A next purchase is another one.
    func settleSpending() { openSpending = nil }

    private func book(_ amount: Double, on mandate: MissionMandate) {
        do {
            if let mandateStore, let updated = try mandateStore.recordSpend(id: mandate.id, amount: amount) { return activeMandate = updated }
        } catch {
            history.append("The budget of \"\(mandate.title)\" could not be saved: \(error.localizedDescription)")
        }
        activeMandate?.spentSoFar = max(0, mandate.spentSoFar + amount)
    }
}
