import Foundation
import ZeusCore
import ZeusDesktop

/// Calendar, reminders, contacts, drafts, files and documents without a window.
extension AgentSession {
    enum NativeResolution {
        case step(NativeStep)
        /// It only looked, or found that nothing has to be done.
        case found(String)
        case refused(String)
        /// Everything was done and checked, and the planner only repeats it.
        case finished(String)
    }

    func nativeSection() -> String? {
        guard !isGuiding else { return nil }
        let visible = NativeDesk(nativeDesk.capabilities.filter { capability in !capability.operations.contains { capability.bundleID(for: $0).map(isHiddenFromPages) == true } })
        return NativeWork.section(
            goal: ([goal] + correctionsSoFar).joined(separator: "\n"),
            desk: visible,
            readings: native.readings,
            forceEmailOperations: effectiveMandate?.allows(.email) == true
        )
    }

    /// A message that is written directly and also in Mail's window exists twice, or is sent twice.
    /// Returns what the planner should do instead of this step.
    func mailWindowHint(_ action: DesktopAction, in context: WindowContextSnapshot) -> String? {
        let front = context.frontmostBundleID
        guard !isGuiding, let mail = nativeDesk.capability(for: .createDraft), mail.access(for: .createDraft) == .allowed else { return nil }
        switch action {
        case let .typeText(text, _), let .paste(text):
            guard front == MailDraftCheck.bundleID, native.isInFinishedMessage(text), isWritingMail(in: context) else { return nil }
            return "This message was already written and checked with mac. Do not write it in a window as well. If nothing else is left to do, call done."
        case let .openApp(name) where name.lowercased() == "mail": break
        case let .hotkey(keys) where front == MailDraftCheck.bundleID && Set(keys.map { $0.lowercased() }) == ["cmd", "n"]: break
        default: return nil
        }
        guard !native.remindedOfMail, native.changes.isEmpty, goal.lowercased().contains(#/\b(?:draft|compose|write|send|reply|respond)\b/#) else { return nil }
        native.remindedOfMail = true
        return "Mail's window is not needed: mac create_draft, send_message and reply_message do this directly and check the result. "
            + "Use the one that fits the request now. Open Mail only for what mac cannot do."
    }

    /// Looks something up, or finds out what exactly a change would do. Changes nothing.
    func resolveNative(_ command: NativeCommand) async -> NativeResolution {
        guard !isGuiding else { return .refused("In guide mode only the person changes things.") }
        do {
            if nativeDesk.capability(for: command.operation)?.bundleID(for: command.operation).map(isHiddenFromPages) == true {
                return .refused("The person keeps this app private from Zeus. Say so and leave it.")
            }
            let capability = try await nativeDesk.allowed(command.operation)
            guard command.operation.changesSomething else {
                let reading = try await capability.read(command)
                native.add(reading)
                return .found("Looked up: \(reading.heading), \(reading.lines.count) line(s). They are listed under [FOUND BY mac].")
            }
            let proposal = try await capability.propose(command)
            if native.isFinished(proposal.key) {
                if let report = native.reportAfterRepeat(requests: [goal] + correctionsSoFar) { return .finished(report) }
                return .refused("This was already done in this task, and checked. Do not do it again, also not in a window. If nothing else is left to do, call done.")
            }
            if native.isUncertain(command), !proposal.seesEarlier {
                return .refused("This may already have been done, and Zeus cannot tell. Do not do it again. Call done and say what the person should look at.")
            }
            return .step(NativeStep(proposal: proposal))
        } catch let NativeFailure.alreadyThere(text, destination, check) {
            guard native.isUncertain(command) else { return .refused(text) }
            // So the change that seemed lost did arrive.
            native.add(NativeWork.Change(made: check.note, command: command, destination: destination, check: check), key: nil)
            return .found("The change did arrive: \(check.observed). It is not needed again.")
        } catch {
            return .refused(error.localizedDescription)
        }
    }

    /// Makes the change once and looks at the destination. Throws `PageStepUncertain` when it may have been made.
    /// Returns nil when nothing was changed, with the reason in `refusal`.
    func carryOut(_ step: NativeStep) async throws -> (change: NativeWork.Change?, refusal: String?) {
        let proposal = step.proposal, made: String
        do { made = try await proposal.apply() } catch let NativeFailure.uncertain(reason) {
            native.addUncertain(step.command)
            throw PageStepUncertain(reason: reason, place: proposal.destination)
        } catch {
            return (nil, error.localizedDescription)
        }
        let check: NativeCheck
        do { check = try await proposal.check(made) } catch {
            check = NativeCheck(observed: "", missing: ["the result in \(proposal.destination) (\(error.localizedDescription))"])
        }
        let change = NativeWork.Change(made: made, command: step.command, destination: proposal.destination, check: check)
        native.add(change, key: check.problems.isEmpty ? proposal.key : nil)
        return (change, nil)
    }

    // MARK: - Finishing

    struct NativeReport {
        var wrong: String?
        var unverified: [String] = []
        var checked: [TaskOutcome.Change] = []
    }

    /// Compares what was read back with the latest request. The step can be right and still not be what was asked for.
    func nativeReport() -> NativeReport {
        var report = NativeReport()
        guard !isGuiding, !reviewModeIsDryRun else { return report }
        for change in native.changes where report.wrong == nil {
            if !change.check.problems.isEmpty { report.wrong = "\(change.command.summary): \(change.check.problems.joined(separator: " ")) Correct it, or say that it did not work." }
            if !change.check.missing.isEmpty { report.unverified.append(OrderCheck.notConfirmed + "I could not check \(change.check.missing.joined(separator: ", ")).") }
        }
        let corrections = correctionsSoFar
        for (bundleID, lines) in [("com.apple.iCal", lines { if case let .event(line) = $0 { line } else { nil } }), ("com.apple.reminders", lines { if case let .reminder(line) = $0 { line } else { nil } })]
            where report.wrong == nil && !lines.isEmpty {
            switch SavedEntryCheck.check(request: goal, corrections: corrections, typed: lines, shown: lines, bundleID: bundleID, heardAt: heardAt) {
            case .right, .nothingToCompare: break
            case let .wrong(text): report.wrong = "\(text). Change it with mac, using its id."
            case .unseen: report.wrong = "The entry is saved as \"\(lines.joined(separator: "\" and \""))\", which is not the name the person asked for. Change it with mac, using its id."
            }
        }
        if report.wrong == nil, let asked = NamedCalendar.name(in: [goal] + corrections), NamedCalendar.addsEvent(goal) {
            for change in native.changes where change.check.entry?.isEvent == true && change.destination.caseInsensitiveCompare(asked) != .orderedSame {
                report.wrong = "The event is in the calendar \"\(change.destination)\", but the person asked for \"\(asked)\". Change it with mac, using its id."
            }
        }
        for case let .draft(fields)? in native.changes.map(\.check.entry) where report.wrong == nil {
            guard let problem = MailDraftCheck.problem(in: fields, goal: goal, corrections: corrections, isFinished: true) else { continue }
            if problem.isCertain { report.wrong = "The draft goes to \(fields.to.joined(separator: ", ")) with the subject \"\(fields.subject)\", which is not what the person asked for. Correct it with mac update_draft and its id." }
            else { report.unverified.append(OrderCheck.notConfirmed + problem.note) }
        }
        if let open = native.uncertain.first { report.unverified.append(Self.uncertainNote(open)) }
        if report.wrong == nil {
            report.checked = native.changes.filter { $0.check.missing.isEmpty }.map {
                TaskOutcome.Change(requested: [SessionTranscript.sanitize($0.command.summary)], destination: SessionTranscript.sanitize($0.destination), observed: SessionTranscript.sanitize($0.check.observed))
            }
        }
        return report
    }

    private func lines(_ line: (NativeCheck.Entry) -> String?) -> [String] { native.changes.compactMap { $0.check.entry.flatMap(line) } }
}

private extension NativeCheck.Entry {
    var isEvent: Bool { if case .event = self { true } else { false } }
}
