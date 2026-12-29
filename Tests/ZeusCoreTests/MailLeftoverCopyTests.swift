import AppKit
import Synchronization
import Testing
import ZeusCore
@testable import ZeusDesktop

/// Marks as Mail makes them: of the message that was sent, and of another one.
private let sentMark = "F21D00EF-8252-478A-B8BD-F48792FB6A61", otherMark = "0B7C6E1D-93A4-4C55-A1F0-2D6E8B9C7A10"

private func message(_ id: String, mark: String = sentMark, isAutosaved: Bool = true, to: [String] = ["ana@example.com"], cc: [String] = [], bcc: [String] = [], subject: String = "Offer",
                     body: String = "\nYes, gladly\n\nAna's signature\n", files: [String]? = ["Plan.pdf"], headers: String? = nil) -> MarkedMessage {
    MarkedMessage(id: id, mark: mark, isAutosaved: isAutosaved, draft: MailDraft(to: to, cc: cc, bcc: bcc, subject: subject, body: body, attachments: files),
                  headers: headers ?? "Message-Id: <\(id)>\nX-Universally-Unique-Identifier: \(mark)\(isAutosaved ? "\nX-Apple-Auto-Saved: 1" : "")\n")
}

/// A mailbox in memory. Whether a draft may go is decided by the comparison Zeus's script makes; Mail itself is not asked anything.
private final class Drafts: MailMessaging {
    struct Unreadable: Error {}
    struct State {
        var hasSent = false, reads = 0
        var drafts: [MarkedMessage]
        var trashed: [String] = [], tries = 0
    }

    let state: Mutex<State>
    private let sent: MarkedMessage?, isReadable: Bool, appearsAt: Int
    /// What happens to the drafts after Zeus has read them.
    private let meanwhile: @Sendable ([MarkedMessage]) -> [MarkedMessage]

    init(_ drafts: [MarkedMessage], sent: MarkedMessage? = message("1", isAutosaved: false), isReadable: Bool = true, appearsAt: Int = 1,
         meanwhile: @escaping @Sendable ([MarkedMessage]) -> [MarkedMessage] = { $0 }) {
        state = Mutex(State(drafts: drafts))
        (self.sent, self.isReadable, self.appearsAt, self.meanwhile) = (sent, isReadable, appearsAt, meanwhile)
    }

    func access() -> NativeAccess { .allowed }
    func requestAccess() async -> NativeAccess { .allowed }
    func create(_ draft: MailDraft) async throws -> String { "1" }
    func update(_ id: String, to draft: MailDraft, adding attachments: [String]) async throws {}
    func draft(_ id: String) async throws -> MailDraft? { nil }
    func listMessages(mailbox: String, query: String?, sender: String?, unreadOnly: Bool, limit: Int) async throws -> [MailMessage] { [] }
    func readMessage(id: String, mailbox: String?) async throws -> MailMessage? { nil }
    func replyMessage(id: String, body: String, replyAll: Bool, sendNow: Bool, attachments: [String]) async throws -> String { "sent" }
    func sendDraft(id: String) async throws -> String { "sent" }
    func sendMessage(_ draft: MailDraft) async throws -> String {
        state.withLock { $0.hasSent = true }
        return "sent"
    }
    func sentMessages(subject: String, to: [String]) async throws -> Set<String> { state.withLock { $0.hasSent } ? ["1"] : [] }
    func sentMessage(id: String) async throws -> MarkedMessage? { sent }

    func markedDrafts(subject: String) async throws -> [MarkedMessage] {
        try state.withLock {
            $0.reads += 1
            guard isReadable else { throw Unreadable() }
            guard $0.reads >= appearsAt else { return [] }
            defer { $0.drafts = meanwhile($0.drafts) }
            return $0.drafts
        }
    }

    func trashUnchanged(_ copy: MarkedMessage) async throws -> Bool {
        let current = state.withLock { $0.tries += 1; return $0.drafts }
        guard try await AppleMail.isOnlyAndUnchanged(copy, in: current) else { return false }
        state.withLock { $0.trashed.append(copy.id); $0.drafts.removeAll { $0.id == copy.id } }
        return true
    }
}

@Suite("The copy Mail leaves in Drafts")
struct MailLeftoverCopyTests {
    /// Looks for the copy of a sent message, and returns when Zeus has stopped looking.
    private func trashed(_ mail: Drafts, ofSent ids: Set<String> = ["1"]) async throws -> [String] {
        await LeftoverCopy.remove(mail, ofSent: ids, waits: Array(repeating: .milliseconds(1), count: 5))
        return mail.state.withLock { $0.trashed }
    }

    @Test func sendingAMessageAlsoRemovesItsCopy() async throws {
        let mail = Drafts([message("6")])
        let desk = MailDraftCapability(mail: mail, waits: [], copyWaits: [.milliseconds(1)])
        let proposal = try await desk.propose(NativeCommand(operation: "send_message", fields: ["to": "ana@example.com", "subject": "Offer", "body": "Yes, gladly"]))
        let check = try await proposal.check(try await proposal.apply())
        #expect(check.missing.isEmpty)
        // It goes on by itself after the answer, on a busy Mac with a delay.
        for _ in 0..<1000 where mail.state.withLock({ $0.trashed.isEmpty }) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(mail.state.withLock { $0.trashed } == ["6"])
    }

    @Test func aMessageThatWasSentStaysConfirmedWhenItsCopyCannotBeRead() async throws {
        let desk = MailDraftCapability(mail: Drafts([message("6")], isReadable: false), waits: [], copyWaits: [.milliseconds(1)])
        let proposal = try await desk.propose(NativeCommand(operation: "send_message", fields: ["to": "ana@example.com", "subject": "Offer", "body": "Yes, gladly"]))
        #expect(try await proposal.check(try await proposal.apply()).missing.isEmpty)
    }

    @Test(arguments: [1, 4])
    func anUnchangedCopyIsRemoved(appearsAt: Int) async throws {
        let mail = Drafts([message("5", mark: otherMark), message("6")], appearsAt: appearsAt)
        #expect(try await trashed(mail) == ["6"], "A draft of its own with the same text stays")
    }

    // MARK: - Before Zeus reads it

    private static let others: [MarkedMessage] = [
        message("6", mark: otherMark), message("6", isAutosaved: false), message("6", to: ["bob@example.com"]), message("6", cc: ["bob@example.com"]),
        message("6", bcc: ["bob@example.com"]), message("6", subject: "offer"), message("6", body: "Something else"), message("6", body: "\nYes, gladly\n\nAna's signature\nAnd more"),
        message("6", body: "\nYes, gladly\n"), message("6", body: "\nYes,  gladly\n\nAna's signature\n"), message("6", files: []), message("6", files: ["plan.pdf"]),
        message("6", files: ["Plan.pdf", "Plan.pdf"]), message("6", files: nil),
    ]

    @Test(arguments: others.indices)
    func aDraftThatDiffersStays(index: Int) async throws {
        #expect(try await trashed(Drafts([Self.others[index]])).isEmpty, "\(Self.others[index])")
    }

    @Test func nothingIsRemovedWhenSeveralFitOrMailCannotBeRead() async throws {
        #expect(try await trashed(Drafts([message("6"), message("7")])).isEmpty)
        #expect(try await trashed(Drafts([message("6"), message("7", isAutosaved: false)])).isEmpty, "Somebody saved it on their own as well")
        #expect(try await trashed(Drafts([message("6")], isReadable: false)).isEmpty)
        #expect(try await trashed(Drafts([message("6")], sent: nil)).isEmpty)
        #expect(try await trashed(Drafts([message("6")]), ofSent: ["1", "2"]).isEmpty, "Two new messages in Sent")
    }

    // MARK: - Between reading and removing it

    private static let changes: [@Sendable ([MarkedMessage]) -> [MarkedMessage]] = [
        { _ in [message("6", body: "\nYes, gladly\n\nAna's signature\nAnd more")] },
        { _ in [message("6", body: "\nYes, gladly \n\nAna's signature\n")] },
        { _ in [message("6", to: ["ana@example.com", "bob@example.com"])] },
        { _ in [message("6", cc: ["bob@example.com"])] },
        { _ in [message("6", bcc: ["bob@example.com"])] },
        { _ in [message("6", files: ["Plan.pdf", "Map.pdf"])] },
        { _ in [message("6", files: [])] },
        { _ in [message("6", files: ["plan.pdf"])] },
        { _ in [message("6", subject: "offer")] },
        { _ in [message("6", mark: otherMark)] },
        { _ in [message("7")] },
        { _ in [message("6", isAutosaved: false)] },
        { _ in [message("6", headers: "Message-Id: <saved again>\nX-Universally-Unique-Identifier: \(sentMark)\nX-Apple-Auto-Saved: 1\n")] },
        { _ in [] },
        { $0 + [message("7")] },
    ]

    @Test(arguments: changes.indices)
    func aDraftThatChangesMeanwhileStays(index: Int) async throws {
        let mail = Drafts([message("6")], meanwhile: Self.changes[index])
        #expect(try await trashed(mail).isEmpty)
        #expect(mail.state.withLock { $0.tries } == 1, "It is not tried again with what was read before")
    }

    /// The script looks at the drafts again itself, and removes one only after that.
    @Test func theScriptChecksRightBeforeItRemoves() throws {
        let source = AppleMail.source
        let start = try #require(source.range(of: "on trashUnchanged")), end = try #require(source.range(of: "end trashUnchanged"))
        let script = source[start.upperBound..<end.lowerBound]
        let look = try #require(script.range(of: "my details(")), check = try #require(script.range(of: "my placeOfUnchanged(")), removal = try #require(script.range(of: "delete "))
        #expect(look.lowerBound < check.lowerBound && check.lowerBound < removal.lowerBound)
        #expect(source.components(separatedBy: "delete (").count == 2, "Nothing else removes a message")
    }

    // MARK: - Reading Mail's answers

    private static let headers = "Subject: Offer\r\nX-Universally-Unique-Identifier: 7CC9\r\nX-Apple-Auto-Saved: 1\r\n"

    /// AppleScript's `missing value`.
    private func missing() -> NSAppleEventDescriptor { NSAppleEventDescriptor(typeCode: 0x6D736E67) }
    private func text(_ text: String) -> NSAppleEventDescriptor { NSAppleEventDescriptor(string: text) }

    private func list(_ items: [NSAppleEventDescriptor]) -> NSAppleEventDescriptor {
        let list = NSAppleEventDescriptor.list()
        items.enumerated().forEach { list.insert($0.element, at: $0.offset + 1) }
        return list
    }

    /// Mail's answer about one draft, with one part replaced.
    private func answer(_ part: Int? = nil, _ other: NSAppleEventDescriptor? = nil) -> NSAppleEventDescriptor {
        let parts = [text("6"), text("Offer"), list([text("ana@example.com")]), list([]), list([]), text("Yes "), list([]), text(Self.headers)]
        return list(parts.enumerated().map { $0.offset + 1 == part ? other ?? missing() : $0.element })
    }

    @Test func aCompleteAnswerIsReadAsItIs() throws {
        let read = try MailAnswer.message(answer())
        #expect(read == MarkedMessage(id: "6", mark: "7CC9", isAutosaved: true, draft: MailDraft(to: ["ana@example.com"], subject: "Offer", body: "Yes ", attachments: []), headers: Self.headers))
        let none = try MailAnswer.messages(list([])), empty = try MailAnswer.message(answer(6, text("")))
        #expect(none.isEmpty)
        #expect(empty.draft.body == "")
    }

    @Test(arguments: 1...8)
    func aMissingPartIsNotTakenAsEmpty(part: Int) {
        #expect(throws: MailAnswer.Unreadable.self) { try MailAnswer.message(answer(part)) }
    }

    @Test(arguments: [3, 4, 5, 7])
    func aListIsReadCompletelyOrNotAtAll(part: Int) {
        #expect(throws: MailAnswer.Unreadable.self) { try MailAnswer.message(answer(part, list([text("ana@example.com"), missing()]))) }
        #expect(throws: MailAnswer.Unreadable.self) { try MailAnswer.message(answer(part, text("ana@example.com"))) }
        #expect(throws: MailAnswer.Unreadable.self) { try MailAnswer.message(answer(part, NSAppleEventDescriptor(int32: 0))) }
    }

    @Test func anUnreadableDraftMakesTheWholeAnswerUnreadable() {
        #expect(throws: MailAnswer.Unreadable.self) { try MailAnswer.messages(list([answer(), answer(6)])) }
        #expect(throws: MailAnswer.Unreadable.self) { try MailAnswer.messages(missing()) }
        #expect(throws: MailAnswer.Unreadable.self) { try MailAnswer.message(list([text("6"), text("Offer")])) }
    }

    @Test(arguments: [
        "Subject: Offer\nX-Apple-Auto-Saved: 1", "X-Universally-Unique-Identifier:\nX-Apple-Auto-Saved: 1", "Subject: X-Universally-Unique-Identifier: 7CC9",
        "X-Universally-Unique-Identifier: 7CC9\nX-Universally-Unique-Identifier: 8DD0", "X-Universally-Unique-Identifier: 7CC9\nx-universally-unique-identifier:",
        "X-Universally-Unique-Identifier: 7CC9\nX-Apple-Auto-Saved: 1\nX-Apple-Auto-Saved: 0", "X-Universally-Unique-Identifier: 7CC9\nX-Apple-Auto-Saved: maybe",
    ])
    func aMessageWithoutOneClearMarkIsNotRead(headers: String) {
        #expect(throws: MailAnswer.Unreadable.self) { try MailAnswer.message(answer(8, text(headers))) }
    }

    @Test func aHeaderCanGoOnInTheNextLine() {
        #expect(MailAnswer.values(of: "X-Universally-Unique-Identifier", in: "x-universally-unique-identifier:\n 7CC9\nSubject: A\n\tB") == ["7CC9"])
    }
}
