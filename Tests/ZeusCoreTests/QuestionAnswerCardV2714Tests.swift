import AppKit
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop
@testable import ZeusUI

@MainActor
struct QuestionAnswerCardV2714Tests {
    @Test func questions() {
        for goal in [
            "Ready?", "What's due", "Who owns this", "Where's the file", "When is dinner",
            "Why did it fail", "How do I save this?", "Which tab", "Whose invoice",
            "Is it ready", "Are we done", "Did it work", "Has it shipped",
            "Check INV-1043.txt and tell me the amount due", "Explain the graph",
            "Open https://example.com in a new tab and tell me the page's main heading.",
            "Please answer the question", "Check how many remain"
        ] {
            #expect(AppController.isQuestionGoal(goal), "\(goal)")
        }
    }

    @Test func tasks() {
        for goal in [
            "", "  ", "Open Safari", "Open https://example.com?q=1", "Check https://example.com?q=1",
            "Reconcile October's invoices. Create reconciliation.csv and draft email",
            "Save a note", "Forget this rule", "Remember this rule", "Draw a rectangle",
            "Can you save a CSV and draft an email?", "Could you please delete it?",
            "Move the document", "Rename the file", "Export the answer", "Point at the menu",
            "Tell me the total and create a report", "Can you open Safari?"
        ] {
            #expect(!AppController.isQuestionGoal(goal), "\(goal)")
        }
    }

    @Test func typography() {
        #expect(CommandBarView.normalReplyFontSize == 12.5)
        #expect(ReticleOverlayView.normalAnswerFontSize == 12.5)
        #expect(CommandBarView.questionAnswerFontSize >= 3 * CommandBarView.normalReplyFontSize)
        #expect(ReticleOverlayView.questionAnswerFontSize >= 3 * ReticleOverlayView.normalAnswerFontSize)
        #expect(CommandBarView.questionAnswerCardWidth >= 700)
        #expect(ReticleOverlayView.questionAnswerCardMaxWidth >= 700)
    }

    @Test func wrapping() {
        func large(_ text: String) -> CGFloat {
            CommandBarView.measuredReplyTextHeight(text, width: 688, fontSize: 40, weight: .semibold, lineSpacing: 6)
        }
        let paragraph = String(repeating: "The balance is due tomorrow. ", count: 4)
        #expect(large("") == 20)
        #expect(large(paragraph) > 3 * CommandBarView.measuredReplyTextHeight(paragraph))
        #expect(large(paragraph) > large("Short answer"))
        #expect(large(String(repeating: paragraph + "\n\n", count: 6)) > CommandBarView.questionAnswerMaxScrollHeight)
    }

    @Test func replyLifecycle() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let controller = AppController(
            configStore: ConfigStore(configURL: dir.appendingPathComponent("config.json")),
            learningStore: SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json"))
        )
        controller.config.voiceSpeakBackEnabled = false
        controller.showLiveReply("Saved", isQuestionAnswer: false)
        #expect(controller.preferredPillWidth == 410)
        #expect(!controller.isShowingQuestionAnswerCard)
        controller.receiveLiveInputTranscript("What is due?")
        controller.receiveLiveCaptionChunk("Four")
        #expect(controller.isShowingQuestionAnswerCard)
        #expect(controller.preferredPillWidth == 760)
        controller.receiveLiveBanner("dollars")
        #expect(controller.isLiveReplyQuestionAnswer)
        controller.handle(event: .completed(summary: String(repeating: "A", count: 1300)))
        #expect(controller.liveReplyText.count == 1200)
        #expect(controller.lastSpokenText == String(repeating: "A", count: 200) + "…")
        controller.dismissLiveReply()
        #expect(!controller.isShowingQuestionAnswerCard)
        #expect(!controller.isLiveReplyQuestionAnswer)
        #expect(controller.preferredPillWidth != 760)
        controller.receiveLiveInputTranscript("Save the file")
        controller.receiveLiveBanner("Saved")
        #expect(!controller.isShowingQuestionAnswerCard)
        #expect(controller.preferredPillWidth == 410)
        controller.showLiveReply("Answer", isQuestionAnswer: true)
        controller.liveReplyText = ""
        #expect(!controller.isLiveReplyQuestionAnswer)
    }

    @Test func nonAnswerEventsAndClarificationResume() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let controller = AppController(
            configStore: ConfigStore(configURL: dir.appendingPathComponent("config.json")),
            learningStore: SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json"))
        )
        controller.config.voiceSpeakBackEnabled = false

        controller.receiveLiveInputTranscript("What is due?")
        controller.handle(event: .paused(reason: "Waiting for page"))
        #expect(!controller.isShowingQuestionAnswerCard)
        controller.handle(event: .askedUser(question: "Which invoice?"))
        #expect(!controller.isShowingQuestionAnswerCard)

        controller.pendingQuestionOriginalGoal = "What is the total?"
        controller.pendingQuestion = "Which month?"
        let merged = controller.consumeSessionGoal("October")
        #expect(AppController.isQuestionGoal(AppController.originalGoal(from: merged)))

        controller.receiveLiveInputTranscript("What is due?")
        controller.handle(event: .spoke("The balance is $42"))
        #expect(controller.isShowingQuestionAnswerCard)
        #expect(controller.preferredPillWidth == 760)
    }

    @Test func annotationOverflowMirrorAndPerSessionClassification() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let controller = AppController(
            configStore: ConfigStore(configURL: dir.appendingPathComponent("config.json")),
            learningStore: SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json"))
        )
        controller.config.voiceSpeakBackEnabled = false

        let longAnswer = String(repeating: "Detailed answer line. ", count: 25)
        let card = ScreenAnnotation(style: .card, logicalX: 500, logicalY: 260, label: longAnswer)
        controller.isActiveGoalQuestion = true
        controller.handle(event: .annotated(card))
        #expect(controller.isShowingQuestionAnswerCard)
        #expect(controller.liveReplyText == longAnswer.trimmingCharacters(in: .whitespacesAndNewlines))

        controller.dismissLiveReply()
        controller.isActiveGoalQuestion = false
        controller.handle(event: .annotated(card))
        #expect(!controller.isShowingQuestionAnswerCard)

        let questionSession = AgentSession(
            goal: "What is the total?",
            config: controller.config,
            planner: DemoScriptedClient(),
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver()
        )
        let taskSession = AgentSession(
            goal: "Save the report",
            config: controller.config,
            planner: DemoScriptedClient(),
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver()
        )
        controller.isActiveGoalQuestion = false
        #expect(controller.isQuestionSession(questionSession))
        #expect(!controller.isQuestionSession(taskSession))
        controller.handle(event: .completed(summary: "42"), from: questionSession)
        #expect(controller.isShowingQuestionAnswerCard)

        controller.isActiveGoalQuestion = true
        controller.handle(event: .completed(summary: "Saved"), from: taskSession)
        #expect(!controller.isShowingQuestionAnswerCard)
    }
}
