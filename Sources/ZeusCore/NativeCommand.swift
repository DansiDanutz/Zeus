import Foundation

/// One step that macOS or the file itself carries out: no window, pointer, keyboard or clipboard is needed.
public struct NativeCommand: Codable, Sendable, Equatable {
    public enum Operation: String, Codable, Sendable, CaseIterable {
        case findEvents = "find_events", createEvent = "create_event", updateEvent = "update_event"
        case findReminders = "find_reminders", createReminder = "create_reminder", updateReminder = "update_reminder"
        case findContacts = "find_contacts"
        case listMessages = "list_messages", readMessage = "read_message", replyMessage = "reply_message", sendMessage = "send_message"
        case createDraft = "create_draft", updateDraft = "update_draft"
        case listFiles = "list_files", copyFiles = "copy_files", moveFiles = "move_files", renameFile = "rename_file", writeFile = "write_file"
        case readDocument = "read_document", editDocument = "edit_document"

        public var changesSomething: Bool {
            switch self {
            case .findEvents, .findReminders, .findContacts, .listMessages, .readMessage, .listFiles, .readDocument: false
            default: true
            }
        }

        var required: [String] {
            switch self {
            case .findEvents, .findReminders, .listMessages, .sendMessage: []
            case .readMessage: ["id"]
            case .replyMessage: ["id", "body"]
            case .createEvent: ["title", "start"]
            case .updateEvent, .updateReminder, .updateDraft: ["id"]
            case .createReminder: ["title"]
            case .findContacts: ["query"]
            case .createDraft: ["to", "subject", "body"]
            case .listFiles: ["folder"]
            case .copyFiles, .moveFiles: ["files", "to"]
            case .renameFile: ["file", "name"]
            case .writeFile: ["file", "text"]
            case .readDocument, .editDocument: ["file"]
            }
        }

        var optional: [String] {
            switch self {
            case .findEvents: ["query", "from", "to", "calendar"]
            case .listMessages: ["mailbox", "query", "sender", "unread", "limit"]
            case .readMessage: ["mailbox"]
            case .replyMessage: ["all", "send", "attachments"]
            case .sendMessage: ["id", "to", "cc", "bcc", "subject", "body", "attachments"]
            case .createEvent: ["end", "all_day", "calendar", "time_zone", "location", "notes", "duplicate"]
            case .updateEvent: ["title", "start", "end", "all_day", "calendar", "time_zone", "location", "notes", "scope"]
            case .findReminders: ["query", "list", "completed"]
            case .createReminder: ["due", "list", "notes", "time_zone", "duplicate"]
            case .updateReminder: ["title", "due", "list", "notes", "completed", "time_zone"]
            case .findContacts, .renameFile: []
            case .createDraft: ["cc", "bcc", "attachments"]
            case .updateDraft: ["to", "cc", "bcc", "subject", "body", "attachments"]
            case .listFiles: ["query"]
            case .copyFiles, .moveFiles, .writeFile: ["replace"]
            case .readDocument: ["pages", "sheet", "range"]
            case .editDocument: ["cells", "find", "with", "all", "slide", "save_as"]
            }
        }

        public static var allFields: [String] { Set(allCases.flatMap { $0.required + $0.optional }).sorted() }
        /// "title, start, end?": those with a question mark can be left out.
        public var fieldNames: String { (required + optional.map { $0 + "?" }).joined(separator: ", ") }
    }

    /// What a change does beyond the thing it is made to.
    public enum Effect: String, Codable, Sendable {
        case ordinary
        /// Something that is there now is replaced.
        case replaces
        /// Other people get a message about it.
        case tellsOthers
    }

    public enum Failure: LocalizedError, Equatable {
        case unknownOperation(String), missing(String), unknownFields([String])

        public var errorDescription: String? {
            switch self {
            case let .unknownOperation(name): "There is no operation \"\(name)\"."
            case let .missing(field): "\"\(field)\" is missing."
            case let .unknownFields(fields): "Not supported here: \(fields.joined(separator: ", "))."
            }
        }
    }

    public let operation: Operation
    /// Lists have one entry per line.
    public let fields: [String: String]
    /// What exactly will be done, once it has been looked up.
    public private(set) var preview: String?
    public private(set) var effect = Effect.ordinary

    /// Refuses whatever it does not know, so that nothing asked for is left out silently.
    public init(operation name: String, fields: [String: String]) throws {
        guard let operation = Operation(rawValue: name.lowercased()) else { throw Failure.unknownOperation(name) }
        let given = fields.filter { !$0.value.isEmpty || ["with", "text", "body", "notes", "location", "cc", "bcc"].contains($0.key) }
        if let missing = operation.required.first(where: { given[$0] == nil }) { throw Failure.missing(missing) }
        let unknown = Set(given.keys).subtracting(operation.required + operation.optional).sorted()
        guard unknown.isEmpty else { throw Failure.unknownFields(unknown) }
        self.operation = operation
        self.fields = given
    }

    /// The fields as a model writes them: texts, numbers, yes and no, and lists. Nested objects are refused.
    public init(arguments: [String: Any]) throws {
        guard let name = arguments["operation"] as? String else { throw Failure.missing("operation") }
        var fields: [String: String] = [:]
        for (key, value) in arguments where key != "operation" {
            switch value {
            case let text as String: fields[key] = text
            case let list as [String]: fields[key] = list.joined(separator: "\n")
            // JSON's true is a number too, so it comes first.
            case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID(): fields[key] = number.boolValue ? "yes" : "no"
            case let number as NSNumber: fields[key] = number.stringValue
            case is NSNull: continue
            default: throw Failure.unknownFields([key])
            }
        }
        try self.init(operation: name, fields: fields)
    }

    public subscript(_ field: String) -> String? { fields[field] }

    public func list(_ field: String) -> [String] {
        (fields[field] ?? "").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    public func isOn(_ field: String) -> Bool { ["yes", "true", "on", "1"].contains(fields[field]?.lowercased()) }

    public func described(as preview: String, effect: Effect) -> NativeCommand {
        var known = self
        (known.preview, known.effect) = (preview, effect)
        return known
    }

    public var summary: String {
        if let preview { return preview }
        let shown = fields.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value.replacingOccurrences(of: "\n", with: ", ").prefix(80))" }
        return ([operation.rawValue.replacingOccurrences(of: "_", with: " ")] + shown).joined(separator: " · ")
    }
}
