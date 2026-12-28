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

/// Mail's drafts. There is no way to send one through here.
public protocol MailDrafting: Sendable {
    func access() -> NativeAccess
    func requestAccess() async -> NativeAccess
    /// Returns the number Mail gave the draft.
    func create(_ draft: MailDraft) async throws -> String
    func update(_ id: String, to draft: MailDraft, adding attachments: [String]) async throws
    func draft(_ id: String) async throws -> MailDraft?
}

/// Writes and changes drafts in Mail, each read back afterwards.
public struct MailDraftCapability: NativeCapability {
    public let name = "Mail drafts"
    public let operations: [NativeCommand.Operation] = [.createDraft, .updateDraft]
    public let support = "Writes a draft with recipients, copies, subject, text and attachments, and changes a draft that Zeus wrote while it is still open. "
        + "Never sends. Not supported: drafts written elsewhere, replies, formatted text, taking attachments out."
    private let mail: any MailDrafting
    private let written = Written()

    /// The drafts Zeus wrote since it was opened. A number of any other window in Mail is never taken.
    private final class Written: Sendable {
        private let ids = Mutex<Set<String>>([])
        func add(_ id: String) { ids.withLock { _ = $0.insert(id) } }
        func contains(_ id: String) -> Bool { ids.withLock { $0.contains(id) } }
    }

    public init(mail: any MailDrafting = AppleMail()) { self.mail = mail }

    public func bundleID(for operation: NativeCommand.Operation) -> String? { AppleMail.bundleID }
    public func access(for operation: NativeCommand.Operation) -> NativeAccess { mail.access() }
    public func requestAccess(for operation: NativeCommand.Operation) async -> NativeAccess { await mail.requestAccess() }
    public func read(_ command: NativeCommand) async throws -> NativeReading { throw NativeFailure.refused("Zeus does not read the mailbox this way.") }

    public func propose(_ command: NativeCommand) async throws -> NativeProposal {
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

    /// A signature may stand below, and Mail ends lines in its own way.
    private static func plain(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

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

/// Mail through its own scripting. The texts are passed as values and never become part of a script.
public struct AppleMail: MailDrafting {
    static let bundleID = "com.apple.mail"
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
    """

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
