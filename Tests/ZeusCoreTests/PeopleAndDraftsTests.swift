import Foundation
import Testing
@testable import ZeusCore
@testable import ZeusDesktop
@testable import ZeusUI

/// Looking people up, and drafts in Mail. Only stand-ins are used; nothing is sent anywhere.
struct PeopleAndDraftsTests {
    private func change(_ mail: MailDraftCapability, _ operation: String, _ fields: [String: String]) async throws -> (command: NativeCommand, check: NativeCheck) {
        let proposal = try await mail.propose(NativeCommand(operation: operation, fields: fields))
        return (proposal.command, try await proposal.check(try await proposal.apply()))
    }

    @Test func `people are found with everything needed to tell them apart`() async throws {
        let people = [ContactRecord(id: "1", name: "Ana Pop", organization: "Bistro", emails: ["ana@example.com", "pop@example.com"], phones: ["0700 1"]), ContactRecord(id: "2", name: "Ana Popa")]
        let contacts = ContactsCapability(store: FakeContacts(people: people))
        #expect(try await contacts.read(NativeCommand(operation: "find_contacts", fields: ["query": "ana"])).lines
            == ["\"Ana Pop\" (Bistro) ana@example.com, pop@example.com · 0700 1", "\"Ana Popa\" no email address", "2 people fit. Unless the request says which one is meant, ask the person."])
        #expect(try await contacts.read(NativeCommand(operation: "find_contacts", fields: ["query": "ana pop"])).lines.count == 3)
        #expect(try await contacts.read(NativeCommand(operation: "find_contacts", fields: ["query": "Zoe"])).lines == ["nobody found"])
        await #expect(throws: NativeFailure.self) { try await contacts.read(NativeCommand(operation: "find_contacts", fields: ["query": "a"])) }
    }

    @Test func `everything in a draft is written and compared`() async throws {
        let folder = try TestFolder(), mail = FakeMail(), capability = MailDraftCapability(mail: mail)
        defer { folder.remove() }
        let file = try folder.write("lease.txt")
        let made = try await change(capability, "create_draft", ["to": "ana@example.com, ion@example.com", "cc": "eva@example.com", "bcc": "dan@example.com", "subject": "Lease", "body": "Hello", "attachments": file])
        #expect(made.check.problems.isEmpty && made.check.missing.isEmpty && made.command.effect == .ordinary)
        #expect(made.command.summary.contains("Cc eva@example.com, Bcc dan@example.com") && made.command.summary.contains("lease.txt") && made.command.summary.contains("not sent"), "\(made.command.summary)")
        let changed = try await change(capability, "update_draft", ["id": "1", "to": "ion@example.com", "subject": "Lease 2027"])
        #expect(changed.check.problems.isEmpty && mail.drafts == [MailDraft(to: ["ion@example.com"], cc: ["eva@example.com"], bcc: ["dan@example.com"], subject: "Lease 2027", body: "Hello", attachments: ["lease.txt"])])
    }

    @Test func `names, unknown drafts and files that are not there are refused`() async throws {
        let mail = FakeMail()
        for fields in [["to": "Ana"], ["to": "Ana <ana@example.com>"], ["to": "ana@example"], ["to": ""], ["to": "ana@example.com", "attachments": "/tmp/zeus-no-such-file.pdf"], ["to": "ana@example.com", "attachments": "/tmp"]] {
            await #expect(throws: (any Error).self) { try await change(MailDraftCapability(mail: mail), "create_draft", fields.merging(["subject": "A", "body": "B"]) { $1 }) }
        }
        await #expect(throws: NativeFailure.self) { try await change(MailDraftCapability(mail: mail), "update_draft", ["id": "9", "subject": "A"]) }
        #expect(mail.drafts.isEmpty)
    }

    @Test func `sending and replying require confirmation in safe mode and there is no delete operation`() throws {
        #expect(!NativeCommand.Operation.allCases.contains { $0.rawValue.contains("delete") })
        let context = WindowContextSnapshot(frontmostAppName: "Mail", frontmostBundleID: "com.apple.mail")
        let send = try NativeCommand(operation: "send_message", fields: ["to": "ana@example.com", "subject": "Hi", "body": "Hello"])
            .described(as: "Send Mail to ana@example.com", effect: .tellsOthers)
        let reply = try NativeCommand(operation: "reply_message", fields: ["id": "1", "body": "Sounds good"])
            .described(as: "Send Mail reply", effect: .tellsOthers)
        for cmd in [send, reply] {
            #expect(SafetyGate.classifyRisk(action: .mac(cmd), context: context) == .destructive)
            if case .confirm = SafetyGate.evaluate(action: .mac(cmd), context: context, reviewMode: .safe) {} else {
                Issue.record("Expected safe mode to confirm \(cmd.operation.rawValue)")
            }
            #expect(SafetyGate.evaluate(action: .mac(cmd), context: context, reviewMode: .safe, executorPolicyMode: true) == .allow)
        }
    }

    // MARK: - Risk and status

    @Test func `looking is low, changing is elevated, replacing and telling others is destructive`() throws {
        let context = WindowContextSnapshot(frontmostAppName: "Finder", frontmostBundleID: "com.apple.finder")
        let look = try NativeCommand(operation: "find_events", fields: [:]), add = try NativeCommand(operation: "create_event", fields: ["title": "A", "start": "2027-01-12"])
        #expect(SafetyGate.classifyRisk(action: .mac(look), context: context) == .low)
        #expect(SafetyGate.classifyRisk(action: .mac(add), context: context) == .elevated)
        for effect in [NativeCommand.Effect.replaces, .tellsOthers] { #expect(SafetyGate.classifyRisk(action: .mac(add.described(as: "x", effect: effect)), context: context) == .destructive) }
    }

    @MainActor @Test func `Settings say what is ready, what is denied and what is not supported`() {
        let desk = NativeDesk([CalendarCapability(store: FakeCalendar(.denied)), ContactsCapability(store: FakeContacts(isDenied: true)), MailDraftCapability(mail: FakeMail())])
        let rows = NativeCapabilitiesState(desk: desk).rows
        #expect(rows.map(\.name) == ["Calendar and Reminders", "Contacts", "Mail"] && rows.map(\.isReady) == [false, false, true])
        #expect(rows[0].state.contains("asks you the first time") && rows[1].state == "Not allowed. Zeus may not use Contacts." && rows[2].state == "Ready")
        #expect(rows.allSatisfy { $0.support.contains("Not supported") })
    }
}
