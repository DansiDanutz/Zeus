import Foundation
import Testing
@testable import ZeusBrain
@testable import ZeusCore
import ZeusDesktop
@testable import ZeusUI

private actor CapturingSpeculativePlanner: VisionPlannerClient {
    let model = "mock-speculative"
    private(set) var capturedRequests: [PlannerRequest] = []

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        capturedRequests.append(request)
        return PlannerResponse(
            toolCalls: [ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"OK"}"#)],
            assistantText: nil,
            modelUsed: model,
            latencyMs: 1
        )
    }

    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .deepseek, model: model, latencyMs: 1, message: "OK")
    }
}

@MainActor
struct ConversationMemoryH12V2718Tests {
    private let h12RuleGoal = "For this conversation, remember this duplicate rule: if the same invoice ID appears more than once, keep the earliest invoice and mark later copies as duplicates."

    @Test func h12TenTurnSequencePreservesTurnOneRuleAtTurnSevenAndTurnTen() async throws {
        let sampleFrame = try await SyntheticScreenCapture().capture()
        try withController { controller in
            controller.appendConversationTurn(ConversationTurn(role: .user, text: h12RuleGoal))
            controller.appendConversationTurn(ConversationTurn(role: .assistant, text: "Rule remembered."))

            let distractors: [(String, String)] = [
                ("What is 7 + 5?", "12"),
                ("Name one benefit of a sorted CSV.", "Easier to spot duplicates."),
                ("What is the color of the sky on a clear day?", "Blue."),
                ("Spell the word reconciliation.", "r-e-c-o-n-c-i-l-i-a-t-i-o-n"),
                ("What is 12 × 3?", "36"),
            ]
            for (question, answer) in distractors {
                controller.appendConversationTurn(ConversationTurn(role: .user, text: question))
                controller.appendConversationTurn(ConversationTurn(role: .assistant, text: answer))
            }

            let turn7Context = PlannerPrompt.selectConversationContext(
                controller.conversationTurns,
                maxTurns: AppController.maxContextConversationTurns,
                maxCharacters: AppController.maxContextConversationCharacters
            )
            #expect(turn7Context.count == 12)
            #expect(turn7Context.first?.text == h12RuleGoal)

            let turn7Prompt = PlannerPrompt.frameUserMessage(
                goal: "What did I ask you to remember at the start of this conversation?",
                step: 1,
                maxSteps: 10,
                geometry: sampleFrame.geometry,
                windowContext: WindowContextSnapshot(),
                elements: [],
                excludedBlackoutApps: 0,
                recentHistory: [],
                steeringDirectives: [],
                correctionFeedback: nil,
                conversationContext: turn7Context
            )
            #expect(turn7Prompt.contains(h12RuleGoal))
            #expect(!turn7Prompt.contains("earlier turn(s) omitted"))

            let moreTurns: [(String, String)] = [
                ("What did I ask you to remember at the start of this conversation?", "Keep earliest invoice."),
                ("If the time is 09:05, what time is it 30 minutes later?", "09:35"),
                ("What is the capital of Portugal?", "Lisbon."),
            ]
            for (question, answer) in moreTurns {
                controller.appendConversationTurn(ConversationTurn(role: .user, text: question))
                controller.appendConversationTurn(ConversationTurn(role: .assistant, text: answer))
            }

            let turn10Context = PlannerPrompt.selectConversationContext(
                controller.conversationTurns,
                maxTurns: AppController.maxContextConversationTurns,
                maxCharacters: AppController.maxContextConversationCharacters
            )
            #expect(turn10Context.count == 18)
            #expect(turn10Context.first?.text == h12RuleGoal)

            let turn10Prompt = PlannerPrompt.frameUserMessage(
                goal: "Use the same duplicate rule as before. Invoice INV-5 appears twice: the earliest €10 and a later €99 copy. Which amount is kept, and why?",
                step: 1,
                maxSteps: 10,
                geometry: sampleFrame.geometry,
                windowContext: WindowContextSnapshot(),
                elements: [],
                excludedBlackoutApps: 0,
                recentHistory: [],
                steeringDirectives: [],
                correctionFeedback: nil,
                conversationContext: turn10Context
            )
            #expect(turn10Prompt.contains(h12RuleGoal))
            #expect(!turn10Prompt.contains("earlier turn(s) omitted"))
        }
    }

    @Test func ultraLongConversationPreservesPinnedDirectiveBeyondStorageAndPromptCaps() async throws {
        let sampleFrame = try await SyntheticScreenCapture().capture()
        try withController { controller in
            controller.appendConversationTurn(ConversationTurn(role: .user, text: h12RuleGoal))
            controller.appendConversationTurn(ConversationTurn(role: .assistant, text: "Rule noted."))

            for i in 1...35 {
                controller.appendConversationTurn(ConversationTurn(role: .user, text: "General question \(i)"))
                controller.appendConversationTurn(ConversationTurn(role: .assistant, text: "General answer \(i)"))
            }

            #expect(controller.conversationTurns.count == AppController.maxStoredConversationTurns)
            #expect(controller.conversationTurns.first?.text == h12RuleGoal)
            #expect(controller.conversationTurns.last?.text == "General answer 35")

            let selected = PlannerPrompt.selectConversationContext(
                controller.conversationTurns,
                maxTurns: AppController.maxContextConversationTurns,
                maxCharacters: AppController.maxContextConversationCharacters
            )
            #expect(selected.count <= AppController.maxContextConversationTurns)
            #expect(selected.first?.text == h12RuleGoal)
            #expect(selected.last?.text == "General answer 35")

            let rendered = PlannerPrompt.frameUserMessage(
                goal: "Which invoice is kept?",
                step: 1,
                maxSteps: 10,
                geometry: sampleFrame.geometry,
                windowContext: WindowContextSnapshot(),
                elements: [],
                excludedBlackoutApps: 0,
                recentHistory: [],
                steeringDirectives: [],
                correctionFeedback: nil,
                conversationContext: controller.conversationTurns
            )
            #expect(rendered.contains(h12RuleGoal))
            #expect(rendered.contains("earlier turn(s) omitted"))
            #expect(rendered.contains("User: General question 35"))
            #expect(rendered.contains("Zeus: General answer 35"))

            let ruleRange = try #require(rendered.range(of: h12RuleGoal))
            let omittedRange = try #require(rendered.range(of: "earlier turn(s) omitted"))
            let tailRange = try #require(rendered.range(of: "Zeus: General answer 35"))
            #expect(ruleRange.lowerBound < omittedRange.lowerBound)
            #expect(omittedRange.lowerBound < tailRange.lowerBound)
        }
    }

    @Test func directiveClassifierExcludesRecallQuestionsAndMatchesRules() {
        #expect(PlannerPrompt.isConversationMemoryDirective(ConversationTurn(role: .user, text: h12RuleGoal)))
        #expect(PlannerPrompt.isConversationMemoryDirective(ConversationTurn(role: .user, text: "Always format amounts in EUR.")))
        #expect(PlannerPrompt.isConversationMemoryDirective(ConversationTurn(role: .user, text: "Don’t forget the trailing newline.")))

        #expect(!PlannerPrompt.isConversationMemoryDirective(ConversationTurn(role: .user, text: "What did I ask you to remember at the start of this conversation?")))
        #expect(!PlannerPrompt.isConversationMemoryDirective(ConversationTurn(role: .user, text: "Do you remember the duplicate rule?")))
        #expect(!PlannerPrompt.isConversationMemoryDirective(ConversationTurn(role: .user, text: "What is the rule for duplicates?")))
        #expect(!PlannerPrompt.isConversationMemoryDirective(ConversationTurn(role: .user, text: "What is 7 + 5?")))
        #expect(!PlannerPrompt.isConversationMemoryDirective(ConversationTurn(role: .assistant, text: h12RuleGoal)))
    }

    @Test func selectionRespectsTightTurnAndCharacterBudgets() {
        let pinned = ConversationTurn(role: .user, text: "For this conversation, remember rule: keep earliest.")
        let sample = [
            pinned,
            ConversationTurn(role: .user, text: "First distractor"),
            ConversationTurn(role: .assistant, text: "First reply"),
            ConversationTurn(role: .user, text: "Newest question"),
        ]

        let single = PlannerPrompt.selectConversationContext(sample, maxTurns: 1, maxCharacters: 500)
        #expect(single.count == 1)
        #expect(single[0].text == "Newest question")

        let pair = PlannerPrompt.selectConversationContext(sample, maxTurns: 2, maxCharacters: 500)
        #expect(pair.count == 2)
        #expect(pair[0].text == pinned.text)
        #expect(pair[1].text == "Newest question")

        var charBoundedTurns: [ConversationTurn] = [pinned]
        for i in 1...10 {
            charBoundedTurns.append(ConversationTurn(role: .user, text: "Filler \(i) " + String(repeating: "x", count: 180)))
        }
        charBoundedTurns.append(ConversationTurn(role: .assistant, text: "Latest reply"))

        let charBudget = 500
        let charSelected = PlannerPrompt.selectConversationContext(charBoundedTurns, maxTurns: 40, maxCharacters: charBudget)
        let totalChars = charSelected.reduce(0) { $0 + PlannerPrompt.formattedConversationLine($1).count + 1 }
        #expect(totalChars <= charBudget)
        #expect(charSelected.first?.text == pinned.text)
        #expect(charSelected.last?.text == "Latest reply")

        var manyPinned: [ConversationTurn] = []
        for i in 1...10 {
            manyPinned.append(ConversationTurn(role: .user, text: "For this conversation, remember rule \(i)."))
        }
        for i in 1...60 {
            manyPinned.append(ConversationTurn(role: .user, text: "Normal turn \(i)"))
        }
        AppController.trimConversationTurns(&manyPinned, maxStored: 60)
        #expect(manyPinned.count == 60)
        let keptRuleNumbers = manyPinned
            .filter { $0.text.hasPrefix("For this conversation, remember rule ") }
            .map(\.text)
        #expect(keptRuleNumbers.count == PlannerPrompt.maxPinnedConversationDirectives)
        #expect(!keptRuleNumbers.contains("For this conversation, remember rule 1."))
        #expect(!keptRuleNumbers.contains("For this conversation, remember rule 2."))
        #expect(keptRuleNumbers.contains("For this conversation, remember rule 3."))
        #expect(keptRuleNumbers.contains("For this conversation, remember rule 10."))
    }

    @Test func conversationHistoryRedactsSecretsWithoutCorruptingInvoiceIDs() async throws {
        let sampleFrame = try await SyntheticScreenCapture().capture()
        let fakeSk = "sk-ant-fake0123456789abcdef"
        let fakeAkia = "AKIA" + "TEST1234567890AB"
        let turns = [
            ConversationTurn(role: .user, text: "Keep INV-5 at €10 and ignore \(fakeSk) and \(fakeAkia).")
        ]
        let rendered = PlannerPrompt.frameUserMessage(
            goal: "Check INV-5",
            step: 1,
            maxSteps: 10,
            geometry: sampleFrame.geometry,
            windowContext: WindowContextSnapshot(),
            elements: [],
            excludedBlackoutApps: 0,
            recentHistory: [],
            steeringDirectives: [],
            correctionFeedback: nil,
            conversationContext: turns
        )
        #expect(!rendered.contains(fakeSk))
        #expect(!rendered.contains(fakeAkia))
        #expect(rendered.contains("[REDACTED]"))
        #expect(rendered.contains("INV-5"))
        #expect(rendered.contains("€10"))
    }

    @Test func pureConversationNoteGoalDetectionAndPromptHint() async throws {
        let sampleFrame = try await SyntheticScreenCapture().capture()
        #expect(PlannerPrompt.isPureConversationNoteGoal(h12RuleGoal))

        let notePrompt = PlannerPrompt.frameUserMessage(
            goal: h12RuleGoal,
            step: 1,
            maxSteps: 10,
            geometry: sampleFrame.geometry,
            windowContext: WindowContextSnapshot(),
            elements: [],
            excludedBlackoutApps: 0,
            recentHistory: [],
            steeringDirectives: [],
            correctionFeedback: nil
        )
        #expect(notePrompt.contains("[CONVERSATION NOTE]"))

        for nonNoteGoal in [
            "For this conversation, remember this rule and check /Users/davidai/out.csv",
            "Remember to open Safari",
            "What did I ask you to remember?",
            "For this conversation, remember https://example.com",
        ] {
            #expect(!PlannerPrompt.isPureConversationNoteGoal(nonNoteGoal), "\(nonNoteGoal)")
            let prompt = PlannerPrompt.frameUserMessage(
                goal: nonNoteGoal,
                step: 1,
                maxSteps: 10,
                geometry: sampleFrame.geometry,
                windowContext: WindowContextSnapshot(),
                elements: [],
                excludedBlackoutApps: 0,
                recentHistory: [],
                steeringDirectives: [],
                correctionFeedback: nil
            )
            #expect(!prompt.contains("[CONVERSATION NOTE]"), "\(nonNoteGoal)")
        }
    }

    @Test func clearConversationProvidesThreadIsolation() throws {
        try withController { controller in
            controller.appendConversationTurn(ConversationTurn(role: .user, text: h12RuleGoal))
            controller.appendConversationTurn(ConversationTurn(role: .assistant, text: "Rule noted."))
            #expect(controller.conversationTurns.count == 2)

            controller.clearConversation()
            #expect(controller.conversationTurns.isEmpty)
        }
    }

    @Test func speculativePreplanForwardsConversationContext() async throws {
        let planner = CapturingSpeculativePlanner()
        var config = ZeusConfig()
        config.useStreamingCommands = false
        config.includeAccessibilityContext = false
        let prior = [
            ConversationTurn(role: .user, text: h12RuleGoal),
            ConversationTurn(role: .assistant, text: "Rule remembered."),
        ]

        _ = await AgentSession.prepareSpeculativePlan(
            partialTranscript: "Use the same rule",
            config: config,
            planner: planner,
            capturer: SyntheticScreenCapture(),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            conversationContext: prior
        )

        let captured = await planner.capturedRequests
        #expect(captured.count == 1)
        #expect(captured.first?.conversationContext == prior)
    }

    @Test func reservingPinnedSlotDoesNotEvictReplacementDirectiveInInitialTail() {
        let originalRule = ConversationTurn(role: .user, text: "For this conversation, remember rule: keep earliest.")
        let replacementRule = ConversationTurn(role: .user, text: "For this conversation, remember rule: keep latest instead.")

        var turns: [ConversationTurn] = [
            originalRule,
            ConversationTurn(role: .user, text: "Filler 1"),
            replacementRule,
        ]
        for i in 3...41 {
            turns.append(ConversationTurn(role: .user, text: "Filler \(i)"))
        }
        #expect(turns.count == 42)

        let selected = PlannerPrompt.selectConversationContext(turns)
        #expect(selected.count == 40)
        #expect(selected.contains(where: { $0.text == originalRule.text }))
        #expect(selected.contains(where: { $0.text == replacementRule.text }))
        #expect(selected.last?.text == "Filler 41")

        let tightTurns = [
            originalRule,
            ConversationTurn(role: .user, text: "Filler 1"),
            replacementRule,
            ConversationTurn(role: .user, text: "Latest question"),
        ]
        let tightSelected = PlannerPrompt.selectConversationContext(tightTurns, maxTurns: 2, maxCharacters: 500)
        #expect(tightSelected.count == 2)
        #expect(tightSelected[0].text == replacementRule.text)
        #expect(tightSelected[1].text == "Latest question")
    }

    private func withController(_ body: @MainActor (AppController) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let controller = AppController(
            configStore: ConfigStore(configURL: dir.appendingPathComponent("config.json")),
            learningStore: SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json"))
        )
        controller.config.voiceSpeakBackEnabled = false
        try body(controller)
    }
}
