import Foundation
import Testing
@testable import ZeusCore

@Suite("Forgetting a saved rule in plain words")
struct ForgetSavedRulesTests {
    private func withStore(_ rules: [String], _ body: (SelfLearningStore) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json"))
        for rule in rules { _ = try store.teachLesson(rule) }
        try body(store)
    }

    private func forget(_ command: String, in store: SelfLearningStore) throws -> [String] {
        guard case .forget(let query) = SelfLearningStore.parseMemoryCommand(command) else {
            Issue.record("Not understood as a forget command: \(command)")
            return []
        }
        return try store.forgetMatchingMemory(query: query).removedLessons.map(\.rule)
    }

    @Test(arguments: ["Forget that rule", "Please forget that rule.", "Forget the last rule", "Can you forget this preference?", "Forget that rule please",
                      "Forget that saved rule, please", "Forget the rule you just learned"])
    func aRuleWithoutADescriptionIsTheNewestOne(command: String) throws {
        try withStore(["Always save invoices as PDF", "Prefer metric units"]) { store in
            try #expect(forget(command, in: store) == ["Prefer metric units"])
            #expect(store.load().lessons.map(\.rule) == ["Always save invoices as PDF"])
        }
    }

    @Test func forgettingTheNewestRuleOfAnEmptyMemoryRemovesNothing() throws {
        try withStore([]) { store in
            try #expect(forget("Forget that rule", in: store).isEmpty)
        }
    }

    @Test(arguments: ["Can you forget the rule about invoices?", "Could you please forget the rule about invoices",
                      "Zeus, forget the rule about invoices", "Hey Zeus, can you forget my rule about invoices, please?",
                      "I want you to forget the rule about invoices", "Forget the rule about invoices please", "I’d like you to forget the rule about invoices, thanks",
                      "Would you delete the saved rule about invoices for me?"])
    func politeRequestsRemoveTheRule(command: String) throws {
        try withStore(["Always save invoices as PDF", "Prefer metric units"]) { store in
            try #expect(forget(command, in: store) == ["Always save invoices as PDF"])
            #expect(store.load().lessons.map(\.rule) == ["Prefer metric units"])
        }
    }

    @Test func aQuotedRuleKeepsItsCurlyApostrophe() throws {
        let rule = "Don’t overwrite existing files"
        try withStore([rule, "Prefer metric units"]) { store in
            try #expect(forget("Can you forget the rule “\(rule)”?", in: store) == [rule])
        }
    }

    @Test(arguments: ["Forget the rule about saying thanks",
                      "Can you forget the rule about saying thank you?"])
    func aDescriptionEndingInAPoliteWordNeverWidensTheMatch(command: String) throws {
        try withStore(["Avoid saying goodbye", "Prefer metric units"]) { store in
            try #expect(forget(command, in: store).isEmpty)
        }
    }

    @Test func aRuleAboutAPoliteWordCanBeForgotten() throws {
        try withStore(["Avoid saying thanks", "Avoid saying goodbye"]) { store in
            try #expect(forget("Forget the rule about saying thanks", in: store) == ["Avoid saying thanks"])
        }
    }

    @Test(arguments: ["Can you delete old.txt from Desktop?", "Could you remove the rule line in my document?",
                      "Can you clear the memory card?", "Delete the last rule in the table", "Don't forget the rule about invoices"])
    func ordinaryTasksAreNotMemoryCommands(task: String) {
        #expect(SelfLearningStore.parseMemoryCommand(task) == nil)
    }

    @Test func thePlannerIsToldItCannotForgetSavedRules() throws {
        let rule = LearnedLesson(rule: "Prefer metric units", source: "user")
        let text = MemoryGuidance(playbooks: [], anchors: [], lessons: [rule]).formattedPromptSection()
        #expect(text.contains("never say a saved rule was forgotten"))
    }
}
