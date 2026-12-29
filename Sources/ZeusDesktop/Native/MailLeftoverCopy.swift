import AppKit
import ZeusCore

/// Everything about a stored message that decides whether it is a copy of another one. It only exists when Mail gave all of it.
public struct MarkedMessage: Sendable, Equatable {
    public let id: String
    /// Mail's own mark. A copy that Mail saves of a message has the same one, a message written separately has another.
    public let mark: String
    /// Mail saved it by itself.
    public let isAutosaved: Bool
    public let draft: MailDraft
    /// All of its headers. They change each time the message is saved.
    public let headers: String

    public init(id: String, mark: String, isAutosaved: Bool, draft: MailDraft, headers: String) {
        (self.id, self.mark, self.isAutosaved, self.draft, self.headers) = (id, mark, isAutosaved, draft, headers)
    }
}

/// Mail saves a message it is sending as a draft, sometimes only after it went out, and then forgets that copy.
/// It is only removed when the message is in Sent, and stays whenever anything is unclear: a copy too many is better than lost work.
enum LeftoverCopy {
    /// The person does not have to wait for it, and what comes out of it changes nothing about the message that was sent.
    static func removeLater(_ mail: any MailMessaging, ofSent ids: Set<String>, waits: [Duration]) {
        Task.detached(priority: .utility) { await remove(mail, ofSent: ids, waits: waits) }
    }

    static func remove(_ mail: any MailMessaging, ofSent ids: Set<String>, waits: [Duration]) async {
        // With several new ones, it is not clear which of them was sent now.
        guard ids.count == 1, let id = ids.first, let sent = try? await mail.sentMessage(id: id) else { return }
        for wait in waits {
            do { try await Task.sleep(for: wait) } catch { return }
            // A draft that cannot be read could be a second one that fits.
            guard let drafts = try? await mail.markedDrafts(subject: sent.draft.subject) else { continue }
            let related = drafts.filter { $0.mark == sent.mark }
            guard let copy = related.first else { continue }
            // Tried once only. Afterwards, what was read here is out of date.
            if related.count == 1, copy.isAutosaved, isSame(copy.draft, sent.draft) { _ = try? await mail.trashUnchanged(copy) }
            return
        }
    }

    /// Somebody may have opened the copy and gone on writing in it, so spaces and the case of file names count too.
    static func isSame(_ one: MailDraft, _ other: MailDraft) -> Bool {
        guard let files = one.attachments, let others = other.attachments else { return false }
        return one.subject == other.subject && one.body == other.body && files.sorted() == others.sorted()
            && one.to.sorted() == other.to.sorted() && one.cc.sorted() == other.cc.sorted() && one.bcc.sorted() == other.bcc.sorted()
    }
}

/// Reads what Mail answers without guessing. Elsewhere a missing text counts as empty; here it would make another draft look like the copy.
enum MailAnswer {
    struct Unreadable: Error, Equatable {
        let field: String
    }

    private static let textTypes: Set<DescType> = [typeUnicodeText, typeUTF8Text, typeUTF16ExternalRepresentation, typeText]

    static func message(_ item: NSAppleEventDescriptor) throws -> MarkedMessage {
        guard item.descriptorType == typeAEList, item.numberOfItems == 8 else { throw Unreadable(field: "message") }
        let id = try text(item.atIndex(1), "id"), headers = try text(item.atIndex(8), "headers")
        guard Int(id) != nil else { throw Unreadable(field: "id") }
        let marks = values(of: "X-Universally-Unique-Identifier", in: headers), saved = values(of: "X-Apple-Auto-Saved", in: headers)
        guard marks.count == 1, let mark = marks.first, !mark.isEmpty else { throw Unreadable(field: "mark") }
        guard saved.isEmpty || saved == ["1"] || saved == ["0"] else { throw Unreadable(field: "autosaved") }
        let draft = MailDraft(to: try texts(item.atIndex(3), "to"), cc: try texts(item.atIndex(4), "cc"), bcc: try texts(item.atIndex(5), "bcc"),
                              subject: try text(item.atIndex(2), "subject"), body: try text(item.atIndex(6), "body"), attachments: try texts(item.atIndex(7), "attachments"))
        return MarkedMessage(id: id, mark: mark, isAutosaved: saved == ["1"], draft: draft, headers: headers)
    }

    /// One that cannot be read makes the whole answer unreadable.
    static func messages(_ list: NSAppleEventDescriptor) throws -> [MarkedMessage] {
        try items(list, "messages").map(message)
    }

    static func text(_ item: NSAppleEventDescriptor?, _ field: String) throws -> String {
        guard let item, textTypes.contains(item.descriptorType), let text = item.stringValue else { throw Unreadable(field: field) }
        return text
    }

    static func texts(_ list: NSAppleEventDescriptor?, _ field: String) throws -> [String] {
        try items(list, field).map { try text($0, field) }
    }

    private static func items(_ list: NSAppleEventDescriptor?, _ field: String) throws -> [NSAppleEventDescriptor] {
        guard let list, list.descriptorType == typeAEList else { throw Unreadable(field: field) }
        guard list.numberOfItems > 0 else { return [] }
        return try (1...list.numberOfItems).map { index in
            guard let item = list.atIndex(index) else { throw Unreadable(field: field) }
            return item
        }
    }

    /// Every value of this header, also empty ones. A line that begins with a space belongs to the one before.
    static func values(of name: String, in headers: String) -> [String] {
        var found: [String] = [], isInside = false
        for line in headers.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            if line.first == " " || line.first == "\t" {
                if isInside, let last = found.popLast() { found.append((last + " " + line.trimmingCharacters(in: .whitespaces)).trimmingCharacters(in: .whitespaces)) }
                continue
            }
            let colon = line.firstIndex(of: ":")
            isInside = colon.map { line[..<$0].trimmingCharacters(in: .whitespaces).lowercased() == name.lowercased() } ?? false
            if isInside, let colon { found.append(line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)) }
        }
        return found
    }
}

extension AppleMail {
    public func markedDrafts(subject: String) async throws -> [MarkedMessage] {
        try MailAnswer.messages(try await Self.call("draftsWith", [.text(subject)], changes: false))
    }

    public func sentMessage(id: String) async throws -> MarkedMessage? {
        guard Int(id) != nil else { return nil }
        return try MailAnswer.message(try await Self.call("sentMessage", [.text(id)], changes: false))
    }

    public func trashUnchanged(_ copy: MarkedMessage) async throws -> Bool {
        guard let expected = Self.details(copy) else { return false }
        return try await Self.call("trashUnchanged", [expected, .text(copy.mark)], changes: true).stringValue == "trashed"
    }

    /// What the script decides just before it removes a draft. Mail is not asked anything here.
    static func isOnlyAndUnchanged(_ copy: MarkedMessage, in current: [MarkedMessage]) async throws -> Bool {
        let found = current.compactMap(details)
        guard found.count == current.count, let expected = details(copy) else { return false }
        return try await call("placeOfUnchanged", [.items(found), expected, .text(copy.mark)], changes: false).int32Value > 0
    }

    /// In the order in which the script reads them.
    private static func details(_ message: MarkedMessage) -> Value? {
        guard let files = message.draft.attachments else { return nil }
        return .items([.text(message.id), .text(message.draft.subject), .list(message.draft.to), .list(message.draft.cc), .list(message.draft.bcc),
                       .text(message.draft.body), .list(files), .text(message.headers)])
    }
}
