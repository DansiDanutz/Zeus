import Contacts
import Foundation
import ZeusCore

public struct ContactRecord: Sendable, Equatable {
    public let id: String
    public let name: String
    public let organization: String
    public let emails: [String]
    public let phones: [String]

    public init(id: String, name: String, organization: String = "", emails: [String] = [], phones: [String] = []) {
        (self.id, self.name, self.organization, self.emails, self.phones) = (id, name, organization, emails, phones)
    }
}

public protocol ContactStoring: Sendable {
    func access() -> NativeAccess
    func requestAccess() async -> NativeAccess
    func contacts(matching name: String) throws -> [ContactRecord]
}

public struct SystemContacts: ContactStoring {
    public init() {}

    public func access() -> NativeAccess {
        switch CNContactStore.authorizationStatus(for: .contacts) {
        // Limited access shows only some people, which the reading says.
        case .authorized, .limited: .allowed
        case .notDetermined:
            PrivacyRequest.missing(usage: "NSContactsUsageDescription", entitlement: "com.apple.security.personal-information.addressbook")
                .map { .unavailable("Contacts cannot be used directly: \($0)") } ?? .notAsked
        default: .denied("Zeus may not use Contacts. It can be allowed in System Settings > Privacy & Security > Contacts.")
        }
    }

    public func requestAccess() async -> NativeAccess {
        _ = try? await CNContactStore().requestAccess(for: .contacts)
        return access()
    }

    public func contacts(matching name: String) throws -> [ContactRecord] {
        let keys = [CNContactFormatter.descriptorForRequiredKeys(for: .fullName), CNContactOrganizationNameKey as CNKeyDescriptor,
                    CNContactEmailAddressesKey as CNKeyDescriptor, CNContactPhoneNumbersKey as CNKeyDescriptor]
        return try CNContactStore().unifiedContacts(matching: CNContact.predicateForContacts(matchingName: name), keysToFetch: keys).map { contact in
            ContactRecord(id: contact.identifier, name: CNContactFormatter.string(from: contact, style: .fullName) ?? contact.organizationName, organization: contact.organizationName,
                          emails: contact.emailAddresses.map { $0.value as String }, phones: contact.phoneNumbers.map(\.value.stringValue))
        }
    }
}

/// Looks people up. Nothing in Contacts is ever changed.
public struct ContactsCapability: NativeCapability {
    public let name = "Contacts"
    public let operations: [NativeCommand.Operation] = [.findContacts]
    public let support = "Finds people by name with their addresses and numbers. Not supported: adding or changing people."
    private let store: any ContactStoring

    public init(store: any ContactStoring = SystemContacts()) { self.store = store }

    public func bundleID(for operation: NativeCommand.Operation) -> String? { "com.apple.AddressBook" }
    public func access(for operation: NativeCommand.Operation) -> NativeAccess { store.access() }
    public func requestAccess(for operation: NativeCommand.Operation) async -> NativeAccess { await store.requestAccess() }

    public func read(_ command: NativeCommand) async throws -> NativeReading {
        let query = (command["query"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2 else { throw NativeFailure.refused("Say at least two letters of the name.") }
        let found = try store.contacts(matching: query).sorted { $0.name < $1.name }
        let lines = found.prefix(10).map(Self.line)
        let choice = found.count > 1 ? ["\(found.count) people fit. Unless the request says which one is meant, ask the person."]
            : found.first.map { $0.emails.count > 1 ? ["Several addresses: unless the request says which one, ask the person."] : [] } ?? []
        return NativeReading(heading: "Contacts for \"\(query)\"", lines: found.isEmpty ? ["nobody found"] : lines + choice)
    }

    private static func line(_ person: ContactRecord) -> String {
        let organization = person.organization.isEmpty || person.organization == person.name ? "" : " (\(person.organization))"
        let emails = person.emails.isEmpty ? "no email address" : person.emails.joined(separator: ", ")
        let phones = person.phones.isEmpty ? "" : " · \(person.phones.joined(separator: ", "))"
        return "\"\(person.name)\"\(organization) \(emails)\(phones)"
    }

    public func propose(_ command: NativeCommand) async throws -> NativeProposal { throw NativeFailure.refused("Zeus does not change contacts.") }
}
