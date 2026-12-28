import Foundation
import ZeusCore
import ZeusDesktop

/// What the last answer of a run left open.
struct Ending {
    var isUnverified = false
    /// The file, draft, entry or confirmation itself was read afterwards.
    var isDestinationRead = false
    var changes: [TaskOutcome.Change] = []
    /// The outcome was already told together with the closing event.
    var isAnnounced = false
}

/// What a page says about the booking or order of this task.
struct OrderReport {
    var wrong: String?
    var unseen: [String] = []
    var isConfirmed = false
    var waiting: String?
    /// The confirmation was there before anything was sent.
    var isStale = false
    /// The page that confirmed it is no longer the one that was read.
    var isRemembered = false
    var requested: [String] = []
    var place: String?
    var observed: String?

    var change: TaskOutcome.Change {
        TaskOutcome.Change(requested: requested, destination: place, observed: observed ?? waiting, missing: unseen)
    }

    /// Why this may not be called done, although nothing is known to be wrong.
    func doubt(stopsBeforeSending: Bool) -> String? {
        if stopsBeforeSending, waiting == nil {
            return unseen.isEmpty ? nil : OrderCheck.notConfirmed + OrderCheck.note(unseen: unseen)
        }
        guard isConfirmed else { return OrderCheck.unverified(waiting.map(SessionTranscript.sanitize)) }
        return unseen.isEmpty ? nil : "Not fully confirmed: something was booked or ordered. " + OrderCheck.note(unseen: unseen) + " Do not book it again before that."
    }
}

extension TaskOutcome {
    /// The word for the history. Nil when the earlier ones still say it; those older programs read as well.
    var transcriptWord: String? { status == .unverified ? status.rawValue : nil }

    /// Nobody knows whether an uncertain or cancelled run was right, so it neither proves nor disproves a way.
    var teaches: Bool { status != .unverified && status != .cancelled }

    /// The same result, with the outcome's words where they say more.
    func replacing(_ result: Result<String, Error>) -> Result<String, Error> {
        guard mayHaveBeenSent, case let .failure(error) = result, error.localizedDescription != summary else { return result }
        return .failure(AgentSessionError.stopped(summary))
    }
}

extension AgentSession {
    static let mayHaveBeenSentNote = "The booking or order may already have been sent, so check it before you try again."

    static func uncertainNote(_ command: NativeCommand) -> String { "Not confirmed: \(command.summary) may or may not have been done, so please look before you try again." }

    static func uncertainPageNote(_ step: PageStep) -> String { "Not confirmed: \(step.described.summary) may or may not have been done, so please look before you try again." }

    // MARK: - Ending

    /// Tells how the task ended before the event that ends it, so that nobody has to guess from its text.
    func announce(_ event: SessionEvent) {
        let result: Result<String, Error>
        switch event {
        case let .completed(summary): result = .success(summary)
        case let .failed(text), let .stopped(text): result = .failure(AgentSessionError.stopped(text))
        default: return yieldEvent(event)
        }
        var isFailure = false
        if case .failed = event { isFailure = true }
        let outcome = outcome(of: result, isFailure: isFailure)
        ending.isAnnounced = true
        yieldEvent(.outcome(outcome))
        switch event {
        case .failed where outcome.mayHaveBeenSent: yieldEvent(.stopped(reason: outcome.summary))
        case .stopped where outcome.mayHaveBeenSent: yieldEvent(.stopped(reason: outcome.summary))
        default: yieldEvent(event)
        }
    }

    func settledOutcome(of result: Result<String, Error>, isMemoryCommand: Bool) -> TaskOutcome {
        if isMemoryCommand {
            switch result {
            case let .success(text): return TaskOutcome(status: .finished, kind: .answer, summary: text)
            case let .failure(error): return TaskOutcome(status: .failed, kind: .answer, summary: error.localizedDescription)
            }
        }
        let outcome = outcome(of: result, isFailure: false)
        if !ending.isAnnounced { yieldEvent(.outcome(outcome)) }
        return outcome
    }

    private func outcome(of result: Result<String, Error>, isFailure: Bool) -> TaskOutcome {
        let kind: TaskOutcome.Kind = endedByAskUser ? .question : reviewModeIsDryRun ? .preview : isGuiding ? .guide : hasSentInput ? .change : .answer
        // Known as confirmed, or never sent: then nothing hangs in the air.
        let isOrderOpen = sentWrite?.state == .open, isOpen = isOrderOpen || !native.uncertain.isEmpty || !web.uncertain.isEmpty
        switch result {
        case let .success(summary):
            return TaskOutcome(status: ending.isDestinationRead && kind == .change ? .verified : .finished, kind: kind, summary: summary, changes: ending.changes)
        case let .failure(error):
            let text = SessionTranscript.sanitize(error.localizedDescription)
            let status: TaskOutcome.Status = if wasCancelled { .cancelled }
                else if ending.isUnverified || isOpen { .unverified }
                else if endedIncomplete || text.hasPrefix("Reached max steps") { .incomplete }
                else if isFailure || !isDenied(error) { .failed }
                else { .cancelled }
            let note = isOrderOpen
                ? Self.mayHaveBeenSentNote
                : native.uncertain.first.map { SessionTranscript.sanitize(Self.uncertainNote($0)) }
                    ?? web.uncertain.first.map { SessionTranscript.sanitize(Self.uncertainPageNote($0.step)) }
            let summary = note.map { text.contains("before you try again") ? text : "\(text) \($0)" } ?? text
            return TaskOutcome(status: status, kind: kind, summary: summary,
                               changes: ending.changes, mayHaveBeenSent: isOpen)
        }
    }

    private func isDenied(_ error: Error) -> Bool {
        error.localizedDescription == "Action denied by user." || error is CancellationError
    }

    // MARK: - Orders

    /// Compares the page with the latest request. A confirmation that has gone from the page meanwhile still counts.
    func orderReport(_ page: WindowText, elements: [UIElementSummary], sent: [String]) -> OrderReport {
        let requests = [goal] + correctionsSoFar
        let request = OrderCheck.request(goal: goal, corrections: correctionsSoFar, heardAt: heardAt)
        let place = OrderPlace.asked(in: requests)
        var outcome = orderOutcome(page, elements: elements), isRemembered = false
        if outcome.status == .unknown, let confirmation = sentWrite?.confirmation { (outcome, isRemembered) = (confirmation, true) }
        var report = OrderReport(isRemembered: isRemembered, requested: request.described, place: place)
        if case let .failed(words) = outcome.status {
            report.wrong = OrderCheck.message(failed: words)
            return report
        }
        if case let .pending(words) = outcome.status { report.waiting = words }
        report.isStale = outcome.status == .confirmed && isEarlier(outcome.confirming)
        report.isConfirmed = outcome.status == .confirmed && !report.isStale
        report.observed = report.isConfirmed ? outcome.confirming.first.map { SessionTranscript.sanitize(String($0.prefix(160))) } : nil
        func wrong(in findings: [OrderCheck.Finding]) -> String? {
            for case let .wrong(text) in findings { return OrderCheck.message(wrong: text) }
            return nil
        }
        // What another booking says is no reason to correct this one.
        if report.isStale { return report }
        if let text = outcome.decidingText, let problem = wrong(in: OrderCheck.findings(asked: request, shown: [text], isBooking: true)) {
            report.wrong = problem
            return report
        }
        let fields = page.fields.isEmpty ? sent : page.fields
        let placeFinding = OrderPlace.finding(asked: place, confirming: outcome.confirming, details: outcome.details, fields: fields).map { [$0] } ?? []
        // What the page says counts more than a form that is still filled in.
        let said = OrderCheck.findings(asked: request, shown: outcome.details) + placeFinding
        report.wrong = wrong(in: said)
        guard report.wrong == nil, !said.isEmpty else { return report }
        let held = OrderCheck.findings(asked: request, shown: outcome.details + fields) + placeFinding
        report.wrong = wrong(in: held)
        if report.wrong == nil { report.unseen = held.compactMap { if case let .unseen(text) = $0 { text } else { nil } } }
        return report
    }

    private func orderOutcome(_ page: WindowText, elements: [UIElementSummary]) -> OrderOutcome {
        // The page came from the browser itself; the elements may belong to another window.
        OrderOutcome([page.texts, web.page != nil ? [] : elements.filter { $0.role == "AXStaticText" }.flatMap { [$0.title, $0.label, $0.value] }],
                     isPaymentEnough: OrderCheck.isPaymentEnough([goal] + correctionsSoFar),
                     isAccountEnough: OrderCheck.isAccountEnough([goal] + correctionsSoFar))
    }

    private func isEarlier(_ confirming: [String]) -> Bool {
        guard let sentWrite else { return false }
        return sentWrite.state == .open && confirming.allSatisfy(sentWrite.earlier.contains)
    }

    /// Looks what became of the order after each step.
    func reconcileSentWrite(_ snapshot: AccessibilitySnapshot) {
        guard let write = sentWrite, write.state == .open else {
            if sentWrite == nil, openSpending != nil, orderOutcome(pageText(snapshot.windowContext), elements: snapshot.elements).status == .confirmed { settleSpending() }
            return
        }
        updateSentWrite(write, page: pageText(snapshot.windowContext), context: snapshot.windowContext, elements: snapshot.elements)
    }

    private func updateSentWrite(_ write: SentWrite, page: WindowText, context: WindowContextSnapshot, elements: [UIElementSummary]) {
        sentWrite = write.updated(by: orderOutcome(page, elements: elements))
        if sentWrite == nil { takeBackSpending() }
        if sentWrite?.state == .confirmed {
            confirmedIn = placeOfPage(context)
            settleSpending()
        }
    }

    /// Where the text of `pageText` comes from: a tab that the browser handed over, or the app in front.
    func placeOfPage(_ context: WindowContextSnapshot) -> String {
        web.page.map(Self.place) ?? context.frontmostBundleID
    }

    static func place(of page: WebPage) -> String { "page \(page.browser) \(page.tab)" }

    func objectionToSending(_ button: String, context: WindowContextSnapshot, elements: [UIElementSummary]) -> String? {
        guard sentWrite != nil else { return nil }
        let page = pageText(context)
        if let write = sentWrite, write.state == .open { updateSentWrite(write, page: page, context: context, elements: elements) }
        return sentWrite?.objection(button: button, page: page, several: SentWrite.asksForSeveral([goal] + correctionsSoFar))
    }

    func noteSending(_ button: String, step: Int, context: WindowContextSnapshot, elements: [UIElementSummary]) {
        guard SentWrite.isFinal(button) else { return }
        let page = pageText(context)
        (sentWriteBefore, isSendingInAction) = (sentWrite, true)
        sentWrite = SentWrite(button: button, page: page, earlier: Set(orderOutcome(page, elements: elements).confirming), step: step)
    }

    /// This action did not leave this Mac. What an earlier one of the same turn sent stays sent.
    func forgetSending() {
        guard isSendingInAction else { return }
        (sentWrite, isSendingInAction) = (sentWriteBefore, false)
    }
}

extension RequestedDetails {
    /// "19:00", "2027-01-12", "4 people"
    var described: [String] {
        times.map(Self.clock) + days.map(\.text) + counts.sorted { $0.key < $1.key }.flatMap { entry in entry.value.sorted().map { "\($0) \(entry.key)" } }
    }
}
