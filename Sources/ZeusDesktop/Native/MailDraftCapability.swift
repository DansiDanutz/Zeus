import AppKit
import Synchronization
import ZeusCore

public struct MailDraft: Sendable, Equatable {
    public var to: [String]
    public var cc: [String]
    public var bcc: [String]
    public var subject: String
    public var body: String
    /// Paths when it is written, names when it is read. Nil when they could not be read.
    public var attachments: [String]?

    public init(to: [String], cc: [String] = [], bcc: [String] = [], subject: String, body: String, attachments: [String]? = []) {
        (self.to, self.cc, self.bcc, self.subject, self.body, self.attachments) = (to, cc, bcc, subject, body, attachments)
    }
}

public struct MailMessage: Sendable, Equatable {
    public var id: String
    public var mailbox: String
    public var sender: String
    public var to: [String]
    public var cc: [String]
    public var subject: String
    public var date: String
    /// `date` is written as the Mac's language writes it.
    public var receivedAt: Date?
    public var isRead: Bool
    public var body: String

    public init(
        id: String,
        mailbox: String = "INBOX",
        sender: String,
        to: [String] = [],
        cc: [String] = [],
        subject: String,
        date: String = "",
        receivedAt: Date? = nil,
        isRead: Bool = false,
        body: String = ""
    ) {
        self.id = id
        self.mailbox = mailbox
        self.sender = sender
        self.to = to
        self.cc = cc
        self.subject = subject
        self.date = date
        self.receivedAt = receivedAt
        self.isRead = isRead
        self.body = body
    }
}

/// Mail's drafts. Kept minimal so draft-only test doubles compile without implementing inbox reading or sending.
public protocol MailDrafting: Sendable {
    func access() -> NativeAccess
    func requestAccess() async -> NativeAccess
    /// Returns the number Mail gave the draft.
    func create(_ draft: MailDraft) async throws -> String
    func update(_ id: String, to draft: MailDraft, adding attachments: [String]) async throws
    func draft(_ id: String) async throws -> MailDraft?
}

/// Full Mail access: read inbox/mailboxes, read messages, reply, and send (verified in Sent).
public protocol MailMessaging: MailDrafting {
    func listMessages(mailbox: String, query: String?, sender: String?, unreadOnly: Bool, limit: Int) async throws -> [MailMessage]
    func readMessage(id: String, mailbox: String?) async throws -> MailMessage?
    func replyMessage(id: String, body: String, replyAll: Bool, sendNow: Bool, attachments: [String]) async throws -> String
    func sendMessage(_ draft: MailDraft) async throws -> String
    func sendDraft(id: String) async throws -> String
    /// The ids of the latest sent messages with this subject. With recipients, only those that went to the first of them.
    func sentMessages(subject: String, to: [String]) async throws -> Set<String>
    /// The drafts with this subject that Mail saved by itself.
    func autosavedDrafts(subject: String) async throws -> [MarkedMessage]
    func sentMessage(id: String) async throws -> MarkedMessage?
    /// Moves one draft to the Trash.
    func trashDraft(id: String) async throws
}

extension MailMessaging {
    public func autosavedDrafts(subject: String) async throws -> [MarkedMessage] { [] }
    public func sentMessage(id: String) async throws -> MarkedMessage? { nil }
    public func trashDraft(id: String) async throws {}
}

/// A message with the mark Mail gives it. A copy that Mail saves of a message has the same one, a message written separately has another.
public struct MarkedMessage: Sendable, Equatable {
    public let id: String
    public let mark: String?
    public let draft: MailDraft

    public init(id: String, mark: String?, draft: MailDraft) { (self.id, self.mark, self.draft) = (id, mark, draft) }
}

public typealias MailCapability = MailDraftCapability

/// Reads mailboxes, writes/changes drafts, replies to messages, and sends emails verified in Sent.
public struct MailDraftCapability: NativeCapability {
    public let name = "Mail"
    public let operations: [NativeCommand.Operation] = [.listMessages, .readMessage, .createDraft, .updateDraft, .replyMessage, .sendMessage]
    public let support = "Reads inbox/mailboxes, reads messages, writes/updates drafts, replies to messages, and sends emails (verified in Sent). "
        + "Not supported: deleting messages, formatted HTML editing."
    private let mail: any MailDrafting
    private let written = Written()

    /// The drafts Zeus wrote since it was opened. A number of any other window in Mail is never taken.
    private final class Written: Sendable {
        private let ids = Mutex<Set<String>>([])
        func add(_ id: String) { ids.withLock { _ = $0.insert(id) } }
        func contains(_ id: String) -> Bool { ids.withLock { $0.contains(id) } }
    }

    /// How long it waits between looks into Sent.
    private let waits: [Duration]
    /// How long it waits between looks for the copy Mail leaves in Drafts.
    private let copyWaits: [Duration]

    /// A Gmail account needed about 10 seconds to show a message in Sent.
    static let sentWaits: [Duration] = [1, 2, 3, 4, 5, 5, 5, 5].map { .seconds($0) }
    /// Mail saves its copy up to 30 seconds after the message was made.
    static let autosaveWaits: [Duration] = [0, 5, 10, 10, 10].map { .seconds($0) }

    public init(mail: any MailDrafting = AppleMail(), waits: [Duration]? = nil, copyWaits: [Duration]? = nil) {
        self.mail = mail
        self.waits = waits ?? Self.sentWaits
        self.copyWaits = copyWaits ?? Self.autosaveWaits
    }

    public func bundleID(for operation: NativeCommand.Operation) -> String? { AppleMail.bundleID }
    public func access(for operation: NativeCommand.Operation) -> NativeAccess { mail.access() }
    public func requestAccess(for operation: NativeCommand.Operation) async -> NativeAccess { await mail.requestAccess() }

    public func read(_ command: NativeCommand) async throws -> NativeReading {
        guard let messaging = mail as? any MailMessaging else {
            throw NativeFailure.refused("This mail backend supports drafts only.")
        }
        switch command.operation {
        case .listMessages:
            let mailbox = command["mailbox"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? command["mailbox"]! : "INBOX"
            let limit = min(25, max(1, Int(command["limit"] ?? "") ?? 10))
            let messages = try await messaging.listMessages(
                mailbox: mailbox,
                query: command["query"],
                sender: command["sender"],
                unreadOnly: command.isOn("unread"),
                limit: limit
            )
            let lines = messages.isEmpty ? ["none found"] : messages.map { msg in
                let snippetRaw = msg.body.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                let snippet = snippetRaw.isEmpty ? "" : " — \(snippetRaw.prefix(120))"
                return "\(msg.isRead ? "" : "[unread] ")id: \(msg.id) | From: \(msg.sender) | Subject: \(msg.subject) | \(msg.date)\(snippet)"
            }
            return NativeReading(heading: "Mail (\(mailbox))", lines: lines)
        case .readMessage:
            guard let id = command["id"]?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
                throw NativeFailure.refused("A message id is required.")
            }
            guard let msg = try await messaging.readMessage(id: id, mailbox: command["mailbox"]) else {
                throw NativeFailure.notFound("There is no message with id \(id).")
            }
            var lines = [
                "From: \(msg.sender)",
                "To: \(msg.to.joined(separator: ", "))",
            ]
            if !msg.cc.isEmpty { lines.append("Cc: \(msg.cc.joined(separator: ", "))") }
            lines += [
                "Subject: \(msg.subject)",
                "Date: \(msg.date)",
                "Read: \(msg.isRead ? "yes" : "no")",
                "Body:",
                String(msg.body.prefix(8_000)),
            ]
            return NativeReading(heading: "Mail message \(msg.id)", lines: lines)
        default:
            throw NativeFailure.refused("Unsupported Mail read operation: \(command.operation.rawValue).")
        }
    }

    public func propose(_ command: NativeCommand) async throws -> NativeProposal {
        switch command.operation {
        case .replyMessage:
            return try await proposeReply(command)
        case .sendMessage:
            return try await proposeSend(command)
        case .createDraft, .updateDraft:
            break
        default:
            throw NativeFailure.refused("Unsupported Mail operation: \(command.operation.rawValue).")
        }
        let known: MailDraft?
        if command.operation == .updateDraft {
            guard let id = command["id"], written.contains(id), let found = try await mail.draft(id) else { throw NativeFailure.notFound("There is no open draft with this id. Zeus can only change a draft it wrote and that is still open.") }
            known = found
        } else {
            known = nil
        }
        var draft = known ?? MailDraft(to: [], subject: "", body: "")
        if command["to"] != nil { draft.to = try Self.addresses(command, "to") }
        if command["cc"] != nil { draft.cc = try Self.addresses(command, "cc") }
        if command["bcc"] != nil { draft.bcc = try Self.addresses(command, "bcc") }
        if let subject = command["subject"] { draft.subject = subject.replacing(#/\s*\n\s*/#, with: " ") }
        if let body = command["body"] { draft.body = body }
        guard !draft.to.isEmpty else { throw NativeFailure.refused("The draft has nobody in To.") }
        let files = try command.list("attachments").map(Self.attachment)
        let names = files.map { ($0 as NSString).lastPathComponent }
        draft.attachments = (known == nil ? [] : known?.attachments ?? nil).map { $0 + files }
        let wanted = draft, expected = known == nil ? names : known?.attachments.map { $0.map { ($0 as NSString).lastPathComponent } + names }
        let copies = [("Cc", draft.cc), ("Bcc", draft.bcc)].filter { !$0.1.isEmpty }.map { ", \($0.0) \($0.1.joined(separator: ", "))" }.joined()
        let preview = (known == nil ? "Write a Mail draft" : "Change the Mail draft") + " to \(draft.to.joined(separator: ", "))\(copies), subject \"\(draft.subject)\""
            + (names.isEmpty ? "" : ", with \(names.joined(separator: ", "))") + ". It is not sent"
        let mail = mail, written = written
        return NativeProposal(command: command, preview: preview, destination: "Mail", key: preview + draft.body, seesEarlier: known != nil, apply: {
            guard known != nil, let id = command["id"] else {
                let id = try await mail.create(wanted)
                written.add(id)
                return id
            }
            try await mail.update(id, to: wanted, adding: files)
            return id
        }, check: { id in
            guard let saved = try await mail.draft(id) else { return NativeCheck(observed: "nothing", problems: ["Mail does not show the draft."]) }
            let same = { (one: [String], other: [String]) in one.map { $0.lowercased() }.sorted() == other.map { $0.lowercased() }.sorted() }
            var problems = [("To", same(saved.to, wanted.to)), ("Cc", same(saved.cc, wanted.cc)), ("Bcc", same(saved.bcc, wanted.bcc)), ("subject", saved.subject == wanted.subject),
                            ("text", Self.plain(saved.body).contains(Self.plain(wanted.body)))].filter { !$0.1 }.map { "Its \($0.0) is not what was asked for." }
            var missing: [String] = []
            if let shown = saved.attachments, let expected {
                if !same(shown, expected) { problems.append("Its attachments are \(shown.isEmpty ? "missing" : shown.joined(separator: ", ")).") }
            } else if !names.isEmpty {
                missing.append("whether \(names.joined(separator: ", ")) is attached")
            }
            return NativeCheck(observed: "a draft to \(saved.to.joined(separator: ", ")) with the subject \"\(saved.subject)\"", problems: problems, missing: missing,
                               entry: .draft(MailDraftFields(to: saved.to, cc: saved.cc, bcc: saved.bcc, subject: saved.subject, attachments: saved.attachments)), note: "id: \(id)")
        })
    }

    private func proposeReply(_ command: NativeCommand) async throws -> NativeProposal {
        guard let messaging = mail as? any MailMessaging else {
            throw NativeFailure.refused("This mail backend supports drafts only.")
        }
        guard let id = command["id"]?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
            throw NativeFailure.refused("A message id is required to reply.")
        }
        guard let body = command["body"], !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NativeFailure.refused("Reply body cannot be empty.")
        }
        guard let original = try await messaging.readMessage(id: id, mailbox: nil) else {
            throw NativeFailure.notFound("There is no message with id \(id).")
        }
        guard original.mailbox != AppleMail.draftsName else { throw NativeFailure.refused("This is a draft, so there is nothing to reply to.") }
        let replyAll = command.isOn("all")
        let sendNow = command["send"] == nil ? true : command.isOn("send")
        let sent = SentBefore(waits: waits)
        let files = try command.list("attachments").map(Self.attachment)
        let preview = "\(sendNow ? "Send" : "Draft") Mail reply\(replyAll ? " (all)" : "") to \(original.sender), subject \"\(original.subject)\""
            + (files.isEmpty ? "" : ", with \(files.map { ($0 as NSString).lastPathComponent }.joined(separator: ", "))")
        return NativeProposal(
            command: command,
            preview: preview,
            effect: sendNow ? .tellsOthers : .ordinary,
            destination: "Mail",
            key: preview + body,
            seesEarlier: false,
            apply: {
                // The answer may go to another address than the sender's, so the subject has to do.
                if sendNow { await sent.look(messaging, subject: original.subject, to: []) }
                return try await messaging.replyMessage(id: id, body: body, replyAll: replyAll, sendNow: sendNow, attachments: files)
            },
            check: { made in
                if sendNow {
                    let new = await sent.new(messaging)
                    return NativeCheck(
                        observed: "reply sent to \(original.sender) (\"\(original.subject)\")",
                        missing: new.isEmpty ? ["confirmation in Sent mailbox"] : [],
                        note: "id: \(made)"
                    )
                }
                return NativeCheck(observed: "reply draft saved for \"\(original.subject)\"", note: "id: \(made)")
            }
        )
    }

    private func proposeSend(_ command: NativeCommand) async throws -> NativeProposal {
        guard let messaging = mail as? any MailMessaging else {
            throw NativeFailure.refused("This mail backend supports drafts only.")
        }
        let sent = SentBefore(waits: waits), copyWaits = copyWaits
        let hasComposeFields = command["to"] != nil || command["subject"] != nil || command["body"] != nil
        if let id = command["id"], !hasComposeFields {
            guard written.contains(id), let found = try await mail.draft(id) else {
                throw NativeFailure.notFound("There is no open draft with this id. Zeus can only send a draft it wrote and that is still open.")
            }
            let preview = "Send Mail draft \(id) to \(found.to.joined(separator: ", ")), subject \"\(found.subject)\""
            return NativeProposal(
                command: command,
                preview: preview,
                effect: .tellsOthers,
                destination: "Mail",
                key: preview,
                seesEarlier: false,
                apply: {
                    await sent.look(messaging, subject: found.subject, to: found.to)
                    return try await messaging.sendDraft(id: id)
                },
                check: { made in
                    let new = await sent.new(messaging)
                    LeftoverCopy.removeLater(messaging, ofSent: new, waits: copyWaits)
                    return NativeCheck(
                        observed: "mail sent to \(found.to.joined(separator: ", ")) (\"\(found.subject)\")",
                        missing: new.isEmpty ? ["confirmation in Sent mailbox"] : [],
                        note: "id: \(made)"
                    )
                }
            )
        }
        guard command["to"] != nil else { throw NativeFailure.refused("Specify either draft id or to/subject/body.") }
        let to = try Self.addresses(command, "to")
        guard !to.isEmpty else { throw NativeFailure.refused("The email has nobody in To.") }
        let cc = command["cc"] != nil ? try Self.addresses(command, "cc") : []
        let bcc = command["bcc"] != nil ? try Self.addresses(command, "bcc") : []
        let subject = (command["subject"] ?? "").replacing(#/\s*\n\s*/#, with: " ")
        guard !subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NativeFailure.refused("The email subject cannot be empty.")
        }
        let body = command["body"] ?? ""
        let files = try command.list("attachments").map(Self.attachment)
        let wanted = MailDraft(to: to, cc: cc, bcc: bcc, subject: subject, body: body, attachments: files)
        let copies = [("Cc", cc), ("Bcc", bcc)].filter { !$0.1.isEmpty }.map { ", \($0.0) \($0.1.joined(separator: ", "))" }.joined()
        let preview = "Send Mail to \(to.joined(separator: ", "))\(copies), subject \"\(subject)\""
            + (files.isEmpty ? "" : ", with \(files.map { ($0 as NSString).lastPathComponent }.joined(separator: ", "))")
        return NativeProposal(
            command: command,
            preview: preview,
            effect: .tellsOthers,
            destination: "Mail",
            key: preview + body,
            seesEarlier: false,
            apply: {
                await sent.look(messaging, subject: wanted.subject, to: wanted.to)
                return try await messaging.sendMessage(wanted)
            },
            check: { made in
                let new = await sent.new(messaging)
                LeftoverCopy.removeLater(messaging, ofSent: new, waits: copyWaits)
                return NativeCheck(
                    observed: "mail sent to \(wanted.to.joined(separator: ", ")) (\"\(wanted.subject)\")",
                    missing: new.isEmpty ? ["confirmation in Sent mailbox"] : [],
                    note: "id: \(made)"
                )
            }
        )
    }

    /// A signature may stand below, and Mail ends lines in its own way.
    fileprivate static func plain(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    private static func addresses(_ command: NativeCommand, _ field: String) throws -> [String] {
        let parts = (command[field] ?? "").split(whereSeparator: { ",;\n".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        // A name could be anybody, so it is looked up first.
        if let name = parts.first(where: { $0.wholeMatch(of: #/[^\s@<>"]+@[^\s@<>".]+(?:\.[^\s@<>".]+)+/#) == nil }) {
            throw NativeFailure.refused("\"\(name)\" is not an email address. Look the person up with find_contacts, and ask if several fit.")
        }
        return parts
    }

    private static func attachment(_ path: String) throws -> String {
        let url = try FilePolicy.existing(path)
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { throw NativeFailure.refused("\(path) is not a file that can be attached.") }
        return url.path
    }
}

/// What stood in Sent before, so that an earlier mail with the same subject does not pass for the new one.
private actor SentBefore {
    private let waits: [Duration]
    private var subject = "", to: [String] = [], earlier: Set<String>?

    init(waits: [Duration]) { self.waits = waits }

    func look(_ mail: any MailMessaging, subject: String, to: [String]) async {
        (self.subject, self.to) = (subject, to)
        earlier = try? await mail.sentMessages(subject: subject, to: to)
    }

    /// The ids of what came to Sent since then. Mail needs a few seconds to hand a message over.
    func new(_ mail: any MailMessaging) async -> Set<String> {
        guard let earlier else { return [] }
        for wait in [.zero] + waits {
            if wait > .zero { do { try await Task.sleep(for: wait) } catch { return [] } }
            if let now = try? await mail.sentMessages(subject: subject, to: to), !now.isSubset(of: earlier) { return now.subtracting(earlier) }
        }
        return []
    }
}

/// Mail saves a message it is sending as a draft, sometimes only after it went out, and then forgets that copy.
/// It is only removed when the message is in Sent: otherwise it could be the only one.
private enum LeftoverCopy {
    /// The person does not have to wait for it.
    static func removeLater(_ mail: any MailMessaging, ofSent ids: Set<String>, waits: [Duration]) {
        // With several new ones, it is not clear which of them was sent now.
        guard ids.count == 1, let id = ids.first else { return }
        Task.detached(priority: .utility) {
            guard let sent = try? await mail.sentMessage(id: id), sent.mark != nil else { return }
            for wait in waits {
                do { try await Task.sleep(for: wait) } catch { return }
                guard let found = try? await mail.autosavedDrafts(subject: sent.draft.subject) else { continue }
                let copies = found.filter { $0.mark == sent.mark && Self.isSame($0.draft, sent.draft) }
                guard let copy = copies.first else { continue }
                if copies.count == 1 { try? await mail.trashDraft(id: copy.id) }
                return
            }
        }
    }

    /// Somebody may have opened the copy and gone on writing in it.
    private static func isSame(_ one: MailDraft, _ other: MailDraft) -> Bool {
        func same(_ one: [String], _ other: [String]) -> Bool { one.map { $0.lowercased() }.sorted() == other.map { $0.lowercased() }.sorted() }
        guard let files = one.attachments, let others = other.attachments else { return false }
        return one.subject == other.subject && same(one.to, other.to) && same(one.cc, other.cc) && same(one.bcc, other.bcc) && same(files, others)
            && MailDraftCapability.plain(one.body) == MailDraftCapability.plain(other.body)
    }
}

/// Mail through its own scripting. The texts are passed as values and never become part of a script.
public struct AppleMail: MailMessaging {
    static let bundleID = "com.apple.mail"
    static let draftsName = "Drafts"
    public init() {}

    public func access() -> NativeAccess { Self.access(asking: false) }

    public func requestAccess() async -> NativeAccess {
        await withCheckedContinuation { done in DispatchQueue.global().async { done.resume(returning: Self.access(asking: true)) } }
    }

    private static func access(asking: Bool) -> NativeAccess {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        let answer = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, asking)
        return switch Int(answer) {
        case Int(noErr): .allowed
        case errAEEventWouldRequireUserConsent: .notAsked
        // Mail has to be open before macOS can say it.
        case procNotFound: asking ? .denied("Mail is not open.") : .notAsked
        default: .denied("Zeus may not control Mail. It can be allowed in System Settings > Privacy & Security > Automation.")
        }
    }

    static let source = """
    on addAll(m, kind, addresses)
        tell application id "com.apple.mail"
            repeat with a in addresses
                if kind is "to" then
                    tell m to make new to recipient at end of to recipients with properties {address:(contents of a)}
                else if kind is "cc" then
                    tell m to make new cc recipient at end of cc recipients with properties {address:(contents of a)}
                else
                    tell m to make new bcc recipient at end of bcc recipients with properties {address:(contents of a)}
                end if
            end repeat
        end tell
    end addAll

    on attachAll(m, paths)
        tell application id "com.apple.mail"
            repeat with p in paths
                tell content of m to make new attachment with properties {file name:(POSIX file (contents of p))} at after the last paragraph
            end repeat
        end tell
    end attachAll

    on createDraft(theSubject, theBody, toList, ccList, bccList, paths)
        tell application id "com.apple.mail"
            set m to make new outgoing message with properties {visible:false, subject:theSubject, content:theBody}
        end tell
        addAll(m, "to", toList)
        addAll(m, "cc", ccList)
        addAll(m, "bcc", bccList)
        attachAll(m, paths)
        tell application id "com.apple.mail"
            save m
            return (id of m) as text
        end tell
    end createDraft

    on updateDraft(theID, theSubject, theBody, toList, ccList, bccList, paths, changesBody)
        tell application id "com.apple.mail"
            set m to first outgoing message whose id is (theID as integer)
            set subject of m to theSubject
            if changesBody is "yes" then set content of m to theBody
            delete every to recipient of m
            delete every cc recipient of m
            delete every bcc recipient of m
        end tell
        addAll(m, "to", toList)
        addAll(m, "cc", ccList)
        addAll(m, "bcc", bccList)
        attachAll(m, paths)
        tell application id "com.apple.mail" to save m
        return theID
    end updateDraft

    on readDraft(theID)
        tell application id "com.apple.mail"
            set found to every outgoing message whose id is (theID as integer)
            if found is {} then return {}
            set m to item 1 of found
            set theSubject to subject of m
            set theNames to "unknown"
            try
                set kept to (messages of drafts mailbox whose subject is theSubject)
                if (count of kept) is 1 then set theNames to name of every mail attachment of item 1 of kept
            end try
            return {theSubject, (content of m) as text, address of every to recipient of m, address of every cc recipient of m, address of every bcc recipient of m, theNames}
        end tell
    end readDraft

    on listMessages(boxName, queryText, senderText, unreadOnly, maxCount)
        tell application id "com.apple.mail"
            set targetBox to inbox
            if boxName is not "" and boxName is not "INBOX" and boxName is not "inbox" then
                if boxName is "Sent" or boxName is "sent" then
                    set targetBox to sent mailbox
                else if boxName is "Drafts" or boxName is "drafts" then
                    set targetBox to drafts mailbox
                else
                    set targetBox to mailbox boxName
                end if
            end if
            set totalCount to count of messages of targetBox
            set scanLimit to 200
            if totalCount < scanLimit then set scanLimit to totalCount
            set outList to {}
            repeat with i from 1 to scanLimit
                if (count of outList) >= maxCount then exit repeat
                set msg to message i of targetBox
                set msgSender to sender of msg as text
                set msgSubject to subject of msg as text
                set msgRead to read status of msg
                set matches to true
                if unreadOnly is "yes" and msgRead is true then set matches to false
                if matches and senderText is not "" then
                    ignoring case
                        if msgSender does not contain senderText then set matches to false
                    end ignoring
                end if
                set msgContent to ""
                if matches then
                    try
                        set msgContent to content of msg as text
                    end try
                    if queryText is not "" then
                        ignoring case
                            if (msgSubject does not contain queryText) and (msgContent does not contain queryText) then set matches to false
                        end ignoring
                    end if
                end if
                if matches then
                    set msgAge to ""
                    try
                        set msgAge to (current date) - (date received of msg)
                    end try
                    set end of outList to {(id of msg) as text, boxName, msgSender, msgSubject, (date received of msg) as text, msgRead, msgContent, msgAge}
                end if
            end repeat
            return outList
        end tell
    end listMessages

    on readMessageByID(theID, boxName)
        tell application id "com.apple.mail"
            set targetID to theID as integer
            set boxes to {inbox, sent mailbox, drafts mailbox}
            set boxNames to {"INBOX", "Sent", "Drafts"}
            if boxName is not "" and boxName is not "INBOX" and boxName is not "inbox" then
                if boxName is "Sent" or boxName is "sent" then
                    set boxes to {sent mailbox, inbox}
                    set boxNames to {"Sent", "INBOX"}
                else if boxName is "Drafts" or boxName is "drafts" then
                    set boxes to {drafts mailbox, inbox, sent mailbox}
                    set boxNames to {"Drafts", "INBOX", "Sent"}
                else
                    set boxes to {mailbox boxName, inbox, sent mailbox}
                    set boxNames to {boxName, "INBOX", "Sent"}
                end if
            end if
            repeat with n from 1 to count of boxes
                set b to item n of boxes
                set found to (every message of b whose id is targetID)
                if (count of found) > 0 then
                    set msg to item 1 of found
                    set toList to {}
                    try
                        set toList to address of every to recipient of msg
                    end try
                    set ccList to {}
                    try
                        set ccList to address of every cc recipient of msg
                    end try
                    set msgBody to ""
                    try
                        set msgBody to content of msg as text
                    end try
                    return {(id of msg) as text, item n of boxNames, sender of msg as text, toList, ccList, subject of msg as text, (date received of msg) as text, read status of msg, msgBody}
                end if
            end repeat
            return {}
        end tell
    end readMessageByID

    on replyToMessage(theID, theBody, replyAllFlag, sendNowFlag, paths)
        tell application id "com.apple.mail"
            set targetID to theID as integer
            set found to (every message of inbox whose id is targetID)
            if (count of found) is 0 then set found to (every message of sent mailbox whose id is targetID)
            if (count of found) is 0 then error "Message not found."
            set orig to item 1 of found
            if replyAllFlag is "yes" then
                set r to reply orig with reply to all without opening window
            else
                set r to reply orig without opening window
            end if
            set existing to ""
            try
                set existing to content of r as text
            end try
            set content of r to theBody & return & return & existing
            repeat with p in paths
                tell content of r to make new attachment with properties {file name:(POSIX file (contents of p))} at after the last paragraph
            end repeat
            if sendNowFlag is "yes" then
                send r
                return "sent"
            else
                save r
                return (id of r) as text
            end if
        end tell
    end replyToMessage

    on sendNewMessage(theSubject, theBody, toList, ccList, bccList, paths)
        tell application id "com.apple.mail"
            set m to make new outgoing message with properties {visible:false, subject:theSubject, content:theBody}
        end tell
        addAll(m, "to", toList)
        addAll(m, "cc", ccList)
        addAll(m, "bcc", bccList)
        attachAll(m, paths)
        tell application id "com.apple.mail"
            send m
            return "sent"
        end tell
    end sendNewMessage

    on sendExistingDraft(theID)
        tell application id "com.apple.mail"
            set found to every outgoing message whose id is (theID as integer)
            if found is {} then error "Draft not found."
            set m to item 1 of found
            send m
            return "sent"
        end tell
    end sendExistingDraft

    on autosavedDrafts(theSubject)
        tell application id "com.apple.mail"
            set found to {}
            repeat with msg in (get every message of drafts mailbox whose subject is theSubject)
                set end of found to my details(contents of msg)
            end repeat
            return found
        end tell
    end autosavedDrafts

    on sentMessage(theID)
        tell application id "com.apple.mail"
            set found to (get every message of sent mailbox whose id is (theID as integer))
            if found is {} then return {}
            return my details(item 1 of found)
        end tell
    end sentMessage

    on details(msg)
        tell application id "com.apple.mail"
            return {(id of msg) as text, subject of msg, address of every to recipient of msg, address of every cc recipient of msg, address of every bcc recipient of msg, (content of msg) as text, name of every mail attachment of msg, all headers of msg}
        end tell
    end details

    on trashDraft(theID)
        tell application id "com.apple.mail" to delete (first message of drafts mailbox whose id is (theID as integer))
    end trashDraft

    on sentWith(theSubject, firstRecipient)
        tell application id "com.apple.mail"
            set found to {}
            set scanLimit to count of messages of sent mailbox
            if scanLimit > 25 then set scanLimit to 25
            repeat with i from 1 to scanLimit
                set msg to message i of sent mailbox
                ignoring case
                    if (subject of msg as text) contains theSubject then
                        if firstRecipient is "" then
                            set end of found to (id of msg) as text
                        else
                            set addresses to address of every to recipient of msg
                            repeat with addr in addresses
                                if (contents of addr) contains firstRecipient then
                                    set end of found to (id of msg) as text
                                    exit repeat
                                end if
                            end repeat
                        end if
                    end if
                end ignoring
            end repeat
            return found
        end tell
    end sentWith
    """

    public func listMessages(mailbox: String, query: String?, sender: String?, unreadOnly: Bool, limit: Int) async throws -> [MailMessage] {
        let clampedLimit = min(25, max(1, limit))
        let found = try await Self.call(
            "listMessages",
            [.text(mailbox), .text(query ?? ""), .text(sender ?? ""), .text(unreadOnly ? "yes" : "no"), .text("\(clampedLimit)")],
            changes: false
        )
        guard found.numberOfItems > 0 else { return [] }
        var results: [MailMessage] = []
        for idx in 1...found.numberOfItems {
            guard let item = found.atIndex(idx), item.numberOfItems >= 7 else { continue }
            results.append(MailMessage(
                id: item.atIndex(1)?.stringValue ?? "",
                mailbox: item.atIndex(2)?.stringValue ?? mailbox,
                sender: item.atIndex(3)?.stringValue ?? "",
                subject: item.atIndex(4)?.stringValue ?? "",
                date: item.atIndex(5)?.stringValue ?? "",
                receivedAt: Self.receivedAt(age: item.atIndex(8)),
                isRead: item.atIndex(6)?.booleanValue ?? false,
                body: item.atIndex(7)?.stringValue ?? ""
            ))
        }
        return results
    }

    /// Mail says how many seconds ago it was.
    static func receivedAt(age: NSAppleEventDescriptor?, now: Date = Date()) -> Date? {
        guard let age, [typeSInt16, typeSInt32, typeSInt64, typeIEEE64BitFloatingPoint].contains(age.descriptorType) else { return nil }
        return now.addingTimeInterval(-age.doubleValue)
    }

    public func readMessage(id: String, mailbox: String?) async throws -> MailMessage? {
        guard Int(id) != nil else { return nil }
        let found = try await Self.call("readMessageByID", [.text(id), .text(mailbox ?? "")], changes: false)
        guard found.numberOfItems >= 9 else { return nil }
        return MailMessage(
            id: found.atIndex(1)?.stringValue ?? id,
            mailbox: found.atIndex(2)?.stringValue ?? (mailbox ?? "INBOX"),
            sender: found.atIndex(3)?.stringValue ?? "",
            to: Self.texts(found.atIndex(4)),
            cc: Self.texts(found.atIndex(5)),
            subject: found.atIndex(6)?.stringValue ?? "",
            date: found.atIndex(7)?.stringValue ?? "",
            isRead: found.atIndex(8)?.booleanValue ?? false,
            body: found.atIndex(9)?.stringValue ?? ""
        )
    }

    public func replyMessage(id: String, body: String, replyAll: Bool, sendNow: Bool, attachments: [String]) async throws -> String {
        guard Int(id) != nil else { throw NativeFailure.refused("Message id must be numeric.") }
        let made = try await Self.call(
            "replyToMessage",
            [.text(id), .text(body), .text(replyAll ? "yes" : "no"), .text(sendNow ? "yes" : "no"), .list(attachments)],
            changes: true
        )
        return made.stringValue ?? (sendNow ? "sent" : id)
    }

    public func sendMessage(_ draft: MailDraft) async throws -> String {
        let made = try await Self.call(
            "sendNewMessage",
            [.text(draft.subject), .text(draft.body), .list(draft.to), .list(draft.cc), .list(draft.bcc), .list(draft.attachments ?? [])],
            changes: true
        )
        return made.stringValue ?? "sent"
    }

    public func sendDraft(id: String) async throws -> String {
        guard Int(id) != nil else { throw NativeFailure.refused("Draft id must be numeric.") }
        let made = try await Self.call("sendExistingDraft", [.text(id)], changes: true)
        return made.stringValue ?? "sent"
    }

    public func sentMessages(subject: String, to: [String]) async throws -> Set<String> {
        let found = try await Self.call("sentWith", [.text(subject.replacing(#/^(?:\s*Re:\s*)+/#.ignoresCase(), with: "")), .text(to.first ?? "")], changes: false)
        return Set(Self.texts(found))
    }

    public func autosavedDrafts(subject: String) async throws -> [MarkedMessage] {
        let found = try await Self.call("autosavedDrafts", [.text(subject)], changes: false)
        guard found.numberOfItems > 0 else { return [] }
        return (1...found.numberOfItems).compactMap { index in
            guard let item = found.atIndex(index), Self.header("X-Apple-Auto-Saved", in: item.atIndex(8)?.stringValue ?? "") == "1" else { return nil }
            return Self.marked(item)
        }
    }

    public func sentMessage(id: String) async throws -> MarkedMessage? {
        guard Int(id) != nil else { return nil }
        return Self.marked(try await Self.call("sentMessage", [.text(id)], changes: false))
    }

    private static func marked(_ item: NSAppleEventDescriptor) -> MarkedMessage? {
        guard item.numberOfItems >= 8, let id = item.atIndex(1)?.stringValue, let body = item.atIndex(6)?.stringValue else { return nil }
        return MarkedMessage(id: id, mark: header("X-Universally-Unique-Identifier", in: item.atIndex(8)?.stringValue ?? ""),
                             draft: MailDraft(to: texts(item.atIndex(3)), cc: texts(item.atIndex(4)), bcc: texts(item.atIndex(5)), subject: item.atIndex(2)?.stringValue ?? "",
                                              body: body, attachments: texts(item.atIndex(7))))
    }

    static func header(_ name: String, in headers: String) -> String? {
        headers.split(whereSeparator: \.isNewline).lazy
            .compactMap { line -> String? in
                guard let colon = line.firstIndex(of: ":"), line[..<colon].lowercased() == name.lowercased() else { return nil }
                return line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
            .first { !$0.isEmpty }
    }

    public func trashDraft(id: String) async throws {
        guard Int(id) != nil else { throw NativeFailure.refused("Draft id must be numeric.") }
        _ = try await Self.call("trashDraft", [.text(id)], changes: true)
    }

    public func create(_ draft: MailDraft) async throws -> String {
        let made = try await Self.call("createDraft", [.text(draft.subject), .text(draft.body), .list(draft.to), .list(draft.cc), .list(draft.bcc), .list(draft.attachments ?? [])], changes: true)
        guard let id = made.stringValue, !id.isEmpty else { throw NativeFailure.uncertain("Mail did not say whether the draft was made.") }
        return id
    }

    public func update(_ id: String, to draft: MailDraft, adding attachments: [String]) async throws {
        let known = try await self.draft(id)
        // Setting the text again would throw the attachments away.
        let changesBody = known?.body != draft.body
        if changesBody, known?.attachments?.isEmpty != true { throw NativeFailure.refused("The text of a draft with attachments cannot be changed without losing them. Change it in Mail.") }
        _ = try await Self.call("updateDraft", [.text(id), .text(draft.subject), .text(draft.body), .list(draft.to), .list(draft.cc), .list(draft.bcc), .list(attachments), .text(changesBody ? "yes" : "no")], changes: true)
    }

    public func draft(_ id: String) async throws -> MailDraft? {
        guard Int(id) != nil else { return nil }
        // What was saved reaches the mailbox a moment later.
        for attempt in 0..<4 {
            let found = try await Self.call("readDraft", [.text(id)], changes: false)
            guard found.numberOfItems >= 6 else { return nil }
            let names = found.atIndex(6)
            let isKnown = names?.stringValue != "unknown"
            if !isKnown, attempt < 3 { try await Task.sleep(for: .milliseconds(400)); continue }
            return MailDraft(to: Self.texts(found.atIndex(3)), cc: Self.texts(found.atIndex(4)), bcc: Self.texts(found.atIndex(5)), subject: found.atIndex(1)?.stringValue ?? "",
                             body: found.atIndex(2)?.stringValue ?? "", attachments: isKnown ? Self.texts(names) : nil)
        }
        return nil
    }

    // MARK: - Scripting

    enum Value { case text(String), list([String]) }

    private static func texts(_ list: NSAppleEventDescriptor?) -> [String] {
        guard let list, list.numberOfItems > 0 else { return [] }
        return (1...list.numberOfItems).compactMap { list.atIndex($0)?.stringValue }
    }

    private static func descriptor(_ value: Value) -> NSAppleEventDescriptor {
        switch value {
        case let .text(text): return NSAppleEventDescriptor(string: text)
        case let .list(texts):
            let list = NSAppleEventDescriptor.list()
            texts.enumerated().forEach { list.insert(NSAppleEventDescriptor(string: $0.element), at: $0.offset + 1) }
            return list
        }
    }

    private static func call(_ handler: String, _ values: [Value], changes: Bool) async throws -> NSAppleEventDescriptor {
        let answer = await MainActor.run { () -> Answer in
            guard let script = NSAppleScript(source: source) else { return Answer(error: "Mail's scripting is not available.", number: 0) }
            // 'ascr', 'psbr' and 'snam': the call of a handler with its name.
            let event = NSAppleEventDescriptor(eventClass: 0x61736372, eventID: 0x70736272, targetDescriptor: nil,
                                               returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
            let list = NSAppleEventDescriptor.list()
            values.enumerated().forEach { list.insert(descriptor($0.element), at: $0.offset + 1) }
            // Compiled handlers have lower-case names.
            event.setDescriptor(NSAppleEventDescriptor(string: handler.lowercased()), forKeyword: 0x736E616D)
            event.setDescriptor(list, forKeyword: AEKeyword(keyDirectObject))
            var problem: NSDictionary?
            let result = script.executeAppleEvent(event, error: &problem)
            guard let problem else { return Answer(value: result) }
            return Answer(error: problem[NSAppleScript.errorMessage] as? String ?? "Mail refused.", number: problem[NSAppleScript.errorNumber] as? Int ?? 0)
        }
        if let value = answer.value { return value }
        let reason = answer.error ?? "Mail refused."
        if answer.number == -1743 { throw NativeFailure.noAccess("Zeus may not control Mail. It can be allowed in System Settings > Privacy & Security > Automation.") }
        // A draft may be half written when Mail stops answering.
        throw changes ? NativeFailure.uncertain("Mail reported: \(reason)") : NativeFailure.refused("Mail reported: \(reason)")
    }

    private struct Answer: @unchecked Sendable {
        var value: NSAppleEventDescriptor?
        var error: String?
        var number = 0
    }
}
