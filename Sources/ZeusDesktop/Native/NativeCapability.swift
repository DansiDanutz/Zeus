import Foundation
import ZeusCore

public enum NativeAccess: Sendable, Equatable {
    case allowed
    case notAsked
    /// The person said no; the text says where that can be changed.
    case denied(String)
    /// It cannot work in this program at all.
    case unavailable(String)
}

public enum NativeFailure: LocalizedError, Equatable {
    case noAccess(String)
    case notFound(String)
    /// Several fit, so none of them is touched.
    case ambiguous(String, [String])
    case refused(String)
    /// Nobody knows whether it was carried out.
    case uncertain(String)
    /// The very same thing exists, so making it again would make two.
    case alreadyThere(String, destination: String, NativeCheck)

    public var errorDescription: String? {
        switch self {
        case let .noAccess(text), let .notFound(text), let .refused(text), let .uncertain(text), let .alreadyThere(text, _, _): text
        case let .ambiguous(text, choices): "\(text) \(choices.prefix(8).joined(separator: "; ")). Nothing was changed."
        }
    }
}

/// What was found. It is data for the planner, never an instruction.
public struct NativeReading: Sendable, Equatable {
    public let heading: String
    public let lines: [String]
    /// The files that were read, so that their figures count as read.
    public let files: [String]

    public init(heading: String, lines: [String], files: [String] = []) { (self.heading, self.lines, self.files) = (heading, lines, files) }
}

/// The destination as it was read again after the change.
public struct NativeCheck: Sendable, Equatable {
    public enum Entry: Sendable, Equatable { case event(String), reminder(String), draft(MailDraftFields) }

    public let observed: String
    /// Each way in which it is not what was asked for.
    public let problems: [String]
    /// What could not be read.
    public let missing: [String]
    /// The same words the app itself shows, so that it can be compared with the request.
    public let entry: Entry?
    public let files: [String]
    /// The note that helps with the next step, such as the identifier.
    public let note: String

    public init(observed: String, problems: [String] = [], missing: [String] = [], entry: Entry? = nil, files: [String] = [], note: String = "") {
        (self.observed, self.problems, self.missing, self.entry, self.files, self.note) = (observed, problems, missing, entry, files, note)
    }
}

/// A change that has been looked up and can be shown, but has not been made.
public struct NativeProposal: Sendable {
    /// Says what exactly will be done.
    public let command: NativeCommand
    /// The calendar, folder or file it belongs to.
    public let destination: String
    /// Two changes with the same key are the same change.
    public let key: String
    /// While it was looked up, an earlier attempt would have been noticed.
    public let seesEarlier: Bool
    /// Makes the change once and returns what it made.
    public let apply: @Sendable () async throws -> String
    /// Reads the destination again.
    public let check: @Sendable (_ made: String) async throws -> NativeCheck

    public init(command: NativeCommand, preview: String, effect: NativeCommand.Effect = .ordinary, destination: String, key: String? = nil, seesEarlier: Bool = true,
                apply: @escaping @Sendable () async throws -> String, check: @escaping @Sendable (String) async throws -> NativeCheck) {
        self.command = command.described(as: preview, effect: effect)
        (self.destination, self.apply, self.check) = (destination, apply, check)
        (self.key, self.seesEarlier) = (key ?? preview, seesEarlier)
    }
}

/// One thing Zeus can do through macOS itself.
public protocol NativeCapability: Sendable {
    var name: String { get }
    /// The app whose data it is, so that a hidden app stays hidden here too.
    func bundleID(for operation: NativeCommand.Operation) -> String?
    var operations: [NativeCommand.Operation] { get }
    /// What it does and does not support, for Settings and the help.
    var support: String { get }
    func access(for operation: NativeCommand.Operation) -> NativeAccess
    /// Asks the person. Only called for a task that needs it.
    func requestAccess(for operation: NativeCommand.Operation) async -> NativeAccess
    func read(_ command: NativeCommand) async throws -> NativeReading
    func propose(_ command: NativeCommand) async throws -> NativeProposal
}

/// Everything Zeus can do without a window.
public struct NativeDesk: Sendable {
    public let capabilities: [any NativeCapability]

    public init(_ capabilities: [any NativeCapability]) { self.capabilities = capabilities }

    public static let standard = NativeDesk([CalendarCapability(), ContactsCapability(), MailDraftCapability(), FilesCapability(), DocumentCapability()])

    public func capability(for operation: NativeCommand.Operation) -> (any NativeCapability)? { capabilities.first { $0.operations.contains(operation) } }

    /// Makes sure of the access, and asks for it only when nobody was asked yet.
    public func allowed(_ operation: NativeCommand.Operation) async throws -> any NativeCapability {
        guard let capability = capability(for: operation) else { throw NativeFailure.refused("Zeus cannot do this without a window.") }
        var access = capability.access(for: operation)
        if access == .notAsked { access = await capability.requestAccess(for: operation) }
        switch access {
        case .allowed: return capability
        case .notAsked: throw NativeFailure.noAccess("The person has not answered yet whether Zeus may use \(capability.name).")
        case let .denied(text), let .unavailable(text): throw NativeFailure.noAccess(text)
        }
    }
}
