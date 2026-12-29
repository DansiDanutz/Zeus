import Foundation
import Synchronization
import Testing
import ZeusCore
@testable import ZeusDesktop

/// Mail as it was seen with a Gmail account: Sent shows a message late, and a copy of it turns up in Drafts.
private final class SlowMail: MailMessaging {
    struct State {
        var sends = 0, looksIntoSent = 0
        var drafts: [MarkedMessage] = []
        var trashed: [String] = []
        var looksIntoDrafts = 0
    }

    let state: Mutex<State>
    /// After how many looks Sent shows the message. Nil when it never does.
    private let shownAfter: Int?
    /// What Mail saves by itself, and after how many looks into Drafts.
    private let saved: [MarkedMessage], savedAfter: Int
    /// What Mail marks the sent message with.
    private let mark: String?

    init(shownAfter: Int?, drafts: [MarkedMessage] = [], saves saved: [MarkedMessage] = [], savedAfter: Int = 1, mark: String? = "A") {
        state = Mutex(State(drafts: drafts))
        (self.shownAfter, self.saved, self.savedAfter, self.mark) = (shownAfter, saved, savedAfter, mark)
    }

    var trashed: [String] { state.withLock { $0.trashed } }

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
            $0.looksIntoSent += 1
            return shownAfter.map { [looks = $0.looksIntoSent] after in looks > after } == true ? ["old", "new"] : ["old"]
        }
    }

    func autosavedDrafts(subject: String) async throws -> [MarkedMessage] {
        state.withLock {
            guard $0.sends > 0 else { return $0.drafts }
            $0.looksIntoDrafts += 1
            if $0.looksIntoDrafts == savedAfter { $0.drafts += saved }
            return $0.drafts
        }
    }

    func sentMessage(id: String) async throws -> MarkedMessage? {
        id == "new" ? MarkedMessage(id: id, mark: mark, draft: MailDraft(to: ["ana@example.com"], subject: "Offer", body: "Yes, gladly\nAna's signature")) : nil
    }

    func trashDraft(id: String) async throws {
        state.withLock {
            $0.trashed.append(id)
            $0.drafts.removeAll { $0.id == id }
        }
    }
}

@Suite("Sending with a slow Mail")
struct MailSendingTests {
    private static let looks = Array(repeating: Duration.milliseconds(1), count: 5)

    private func copy(_ id: String, mark: String? = "A", to: [String] = ["Ana@example.com"], cc: [String] = [], bcc: [String] = [], subject: String = "Offer",
                      body: String = "\nYes, gladly\n\nAna's signature", files: [String]? = []) -> MarkedMessage {
        MarkedMessage(id: id, mark: mark, draft: MailDraft(to: to, cc: cc, bcc: bcc, subject: subject, body: body, attachments: files))
    }

    /// Sends one message and waits until Zeus has stopped looking for a copy.
    private func send(_ mail: SlowMail) async throws -> NativeCheck {
        let desk = MailDraftCapability(mail: mail, waits: Self.looks, copyWaits: Self.looks)
        let proposal = try await desk.propose(NativeCommand(operation: "send_message", fields: ["to": "ana@example.com", "subject": "Offer", "body": "Yes, gladly"]))
        let check = try await proposal.check(try await proposal.apply())
        try await Task.sleep(for: .milliseconds(300))
        return check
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

    @Test(arguments: [1, 4])
    func theCopyMailLeavesInDraftsIsRemoved(after looks: Int) async throws {
        let mail = SlowMail(shownAfter: 1, drafts: [copy("5", mark: "B")], saves: [copy("6")], savedAfter: looks)
        _ = try await send(mail)
        #expect(mail.trashed == ["6"], "A draft of its own with the same text stays")
    }

    @Test func theCopyStaysWhenTheMessageIsNotInSent() async throws {
        let mail = SlowMail(shownAfter: nil, saves: [copy("6")])
        _ = try await send(mail)
        #expect(mail.trashed.isEmpty)
    }

    @Test func otherDraftsStay() async throws {
        // One at a time, because several that fit would stay anyway.
        let others = [copy("6", mark: "B"), copy("7", mark: nil), copy("8", to: ["bob@example.com"]), copy("9", cc: ["bob@example.com"]), copy("10", bcc: ["bob@example.com"]),
                      copy("11", subject: "offer"), copy("12", body: "Something else"), copy("13", body: "Yes, gladly Ana's signature and more"), copy("14", body: "Yes, gladly"),
                      copy("15", files: ["plan.pdf"]), copy("16", files: nil)]
        for other in others {
            let mail = SlowMail(shownAfter: 0, saves: [other])
            _ = try await send(mail)
            #expect(mail.trashed.isEmpty, "\(other)")
        }
    }

    @Test func withoutAMarkNothingIsRemoved() async throws {
        let mail = SlowMail(shownAfter: 0, saves: [copy("6", mark: nil)], mark: nil)
        _ = try await send(mail)
        #expect(mail.trashed.isEmpty)
    }

    @Test func theMarkIsReadFromTheHeaders() {
        let headers = "Subject: X-Apple-Auto-Saved: 1\r\nX-Universally-Unique-Identifier: 7CC9\nX-Apple-Auto-Saved: 1"
        #expect(AppleMail.header("x-universally-unique-identifier", in: headers) == "7CC9")
        #expect(AppleMail.header("X-Apple-Auto-Saved", in: "Subject: X-Apple-Auto-Saved: 1") == nil)
    }

    @Test func nothingIsRemovedWhenItIsNotClearWhichOneIsTheCopy() async throws {
        let mail = SlowMail(shownAfter: 0, saves: [copy("6"), copy("7")])
        _ = try await send(mail)
        #expect(mail.trashed.isEmpty, "\(mail.trashed)")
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
