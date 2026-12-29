import Foundation
import Synchronization
import Testing
import ZeusCore
@testable import ZeusDesktop

/// Mail as it was seen with a Gmail account: Sent shows a message late.
private final class SlowMail: MailMessaging {
    let state = Mutex((sends: 0, looks: 0))
    /// After how many looks Sent shows the message. Nil when it never does.
    private let shownAfter: Int?

    init(shownAfter: Int?) { self.shownAfter = shownAfter }

    func access() -> NativeAccess { .allowed }
    func requestAccess() async -> NativeAccess { .allowed }
    func create(_ draft: MailDraft) async throws -> String { "1" }
    func update(_ id: String, to draft: MailDraft, adding attachments: [String]) async throws {}
    func draft(_ id: String) async throws -> MailDraft? { nil }
    func listMessages(mailbox: String, query: String?, sender: String?, unreadOnly: Bool, limit: Int) async throws -> [MailMessage] { [] }
    func readMessage(id: String, mailbox: String?) async throws -> MailMessage? {
        MailMessage(id: id, mailbox: id == "9" ? "Drafts" : "INBOX", sender: "Ana Pop <ana@example.com>", subject: "Offer", body: "Text \(id)")
    }
    func replyMessage(id: String, body: String, replyAll: Bool, sendNow: Bool, attachments: [String]) async throws -> String { send() }
    func sendMessage(_ draft: MailDraft) async throws -> String { send() }
    func sendDraft(id: String) async throws -> String { send() }

    private func send() -> String {
        state.withLock { $0.sends += 1 }
        return "sent"
    }

    func sentMessages(subject: String, to: [String]) async throws -> Set<String> {
        state.withLock {
            guard $0.sends > 0 else { return ["old"] }
            $0.looks += 1
            guard let shownAfter, $0.looks > shownAfter else { return ["old"] }
            return ["old", "new"]
        }
    }
}

@Suite("Sending with a slow Mail")
struct MailSendingTests {
    private static let looks = Array(repeating: Duration.milliseconds(1), count: 5)

    private func send(_ mail: SlowMail) async throws -> NativeCheck {
        let desk = MailDraftCapability(mail: mail, waits: Self.looks, copyWaits: Self.looks)
        let proposal = try await desk.propose(NativeCommand(operation: "send_message", fields: ["to": "ana@example.com", "subject": "Offer", "body": "Yes, gladly"]))
        return try await proposal.check(try await proposal.apply())
    }

    @Test func aMessageThatSentShowsLateIsConfirmedAndSentOnce() async throws {
        let mail = SlowMail(shownAfter: 5)
        let check = try await send(mail)
        #expect(check.missing.isEmpty, "\(check)")
        #expect(mail.state.withLock { $0.sends } == 1)
    }

    @Test func aMessageThatNeverShowsUpStaysUnconfirmed() async throws {
        let mail = SlowMail(shownAfter: nil)
        let check = try await send(mail)
        #expect(!check.missing.isEmpty, "\(check)")
        #expect(mail.state.withLock { $0.sends } == 1)
    }

    /// The real Sent mailbox needed about 10 seconds.
    @Test func itWaitsLongEnoughForAGmailAccount() {
        let total = MailDraftCapability.sentWaits.reduce(.zero, +)
        #expect(total >= .seconds(25) && total <= .seconds(45))
        #expect(MailDraftCapability.autosaveWaits.reduce(.zero, +) >= .seconds(30))
    }

    @Test func aDraftCanBeReadButNotAnswered() async throws {
        let mail = SlowMail(shownAfter: 0), desk = MailDraftCapability(mail: mail, waits: Self.looks)
        let reading = try await desk.read(NativeCommand(operation: "read_message", fields: ["id": "9"]))
        #expect(reading.lines.contains("Text 9"), "\(reading)")
        await #expect(throws: NativeFailure.self) { try await desk.propose(NativeCommand(operation: "reply_message", fields: ["id": "9", "body": "Yes"])) }
        #expect(mail.state.withLock { $0.sends } == 0)
    }

    /// Going through a list that Mail has not handed over yet fails with -1700, but only once there is a message to compare.
    @Test func listsAreReadFromMailBeforeTheyAreGoneThrough() {
        let live = AppleMail.source.split(separator: "\n").filter { $0.contains(#/repeat with \w+ in \((?!get )/#) }
        #expect(live.isEmpty, "\(live)")
    }

    /// `mailbox "Drafts"` is another mailbox than Mail's own Drafts, and mostly there is none.
    @Test func aMessageIsAlsoLookedForInMailsOwnDrafts() throws {
        let start = try #require(AppleMail.source.range(of: "on readMessageByID")), end = try #require(AppleMail.source.range(of: "end readMessageByID"))
        let script = AppleMail.source[start.upperBound..<end.lowerBound]
        #expect(script.contains("{inbox, sent mailbox, drafts mailbox}"))
        #expect(script.contains("{drafts mailbox, inbox, sent mailbox}"))
    }
}
