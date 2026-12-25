import Foundation
import Testing
@testable import ZeusCore

@Suite("Playbook replay reliability")
struct PlaybookReplayReliabilityTests {
    private let goal = "Use TextEdit only. Open /tmp/in/INV-1043.txt in TextEdit and tell me its vendor and total due."
    private let working = [#"open app "TextEdit""#, "hotkey cmd+shift+g", #"type "/tmp/in/INV-1043.txt" + Enter"#, "hotkey enter"]

    private func record(_ store: SelfLearningStore, _ steps: [String], stuck: Bool = false) {
        _ = store.recordSessionOutcome(
            goal: goal, appBundleID: "com.apple.TextEdit", appName: "TextEdit", succeeded: true,
            steps: steps, avgLatencyMs: 1, recoveredFromStuckLoop: stuck
        )
    }

    @Test("Answer card text is not learned")
    func answerCardIsRedacted() {
        let card = #"annotate[card] (500, 260): "Vendor: Northwind; Total due: 318.50 EUR""#
        let steps = SelfLearningStore.distillPlaybookTemplate(goal: goal, steps: working + [card]).steps
        #expect(steps.last == #"annotate[card] (500, 260): "<answer from the current screen>""#)
        #expect(!steps.joined().contains("318.50") && !steps.joined().contains("Northwind"))
    }

    @Test("Card text is not learned however the card is anchored", arguments: [
        #"annotate[card] @total (500, 260): "Total due: 318.50 EUR""#,
        #"annotate[card] #2 (500, 260): "Total due: 318.50 EUR""#,
        #"annotate[card] @a #1 #9: "Total due: 318.50 EUR""#,
        #"annotate[card] "318.50 EUR": "Total due""#,
        #"annotate[card] (1, 2) → (3, 4): "Total due: 318.50 EUR""#,
    ])
    func anchoredCardsAreRedacted(card: String) {
        let steps = SelfLearningStore.distillPlaybookTemplate(goal: goal, steps: working + [card]).steps
        #expect(steps.last?.hasPrefix("annotate[card]") == true)
        #expect(!steps.joined().contains("318.50"))
        #expect(steps.last?.hasSuffix(#""<answer from the current screen>""#) == true)
    }

    @Test("Text shown or spoken by Zeus is not learned in any style", arguments: [
        #"annotate[callout] (500, 260): "Total due: 318.50 EUR""#,
        #"annotate[label] @a #9: "Total due: 318.50 EUR""#,
        #"annotate[text] (0.420, 0.259): "Total due: 318.50 EUR""#,
        #"say "The total due is 318.50 EUR""#,
    ])
    func shownTextIsRedacted(step: String) {
        let steps = SelfLearningStore.distillPlaybookTemplate(goal: goal, steps: working + [step]).steps
        #expect(steps.count == working.count + 1)
        #expect(!steps.joined().contains("318.50"))
    }

    @Test("Answers learned by an older version are removed when memory loads")
    func storedAnswersAreRedactedOnLoad() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("memory.json")
        let store = SelfLearningStore(memoryURL: url)
        record(store, working)
        var memory = store.load()
        memory.playbooks[0].steps += [#"annotate[card] (500, 260): "Total due: 318.50 EUR""#]
        try JSONEncoder().encode(memory).write(to: url)
        let steps = try #require(SelfLearningStore(memoryURL: url).load().playbooks.first).steps
        #expect(steps.last?.hasPrefix("annotate[card] (500, 260)") == true)
        #expect(!steps.joined().contains("318.50"))
    }

    @Test("Multi-click coordinates are not learned")
    func multiClickCoordinatesAreDropped() {
        let steps = SelfLearningStore.distillPlaybookTemplate(
            goal: goal, steps: working + ["2x left-click (420, 200)", "double-click (419, 259)", "2x left-click (420.500, 200)",
                                          "click box[100, 200, 300, 400]"]).steps
        #expect(!steps.contains { $0.contains("click") })
    }

    @Test("A run that got stuck counts as a success but keeps the working steps")
    func stuckRunDoesNotReplaceSteps() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json"))
        record(store, working)
        let learned = try #require(store.load().playbooks.first).steps
        record(store, working + ["click #9", "hotkey escape", "click #4"], stuck: true)
        let book = try #require(store.load().playbooks.first)
        #expect(book.steps == learned)
        #expect(book.successCount == 2)
    }
}
