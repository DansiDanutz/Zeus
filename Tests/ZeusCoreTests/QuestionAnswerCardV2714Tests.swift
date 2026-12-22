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
            "Please answer the question", "Check how many remain",
            "Summarize this page", "In Safari, what's the page title", "In Safari, what’s the page title",
            "Hey Zeus, what's on my calendar today", "OK Zeus, in Notes, which note is newest",
            "Open https://example.org and give me the main heading",
            "How do I copy and export a chart?", "What's the difference between copy and move?",
            "Do I have unread mail", "Have they replied", "When's the meeting", "What is in notes.edit",
            "Translate \"delete\" to French", "List the files in Downloads", "Can I delete this file?",
            "Open Safari. What's the page title", "Open Safari\nWhat's the page title",
            "Do the invoices include tax", "Do my notes mention Bob",
            "Compare these two prices", "Open Safari and compare the two prices"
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
            "Tell me the total and create a report", "Can you open Safari?",
            "Can you click the Submit button?", "Do a search for flights to Paris",
            "Have Finder empty the Trash", "When the download finishes, click Install",
            "Type the answer 42 in the box", "Click the button that says What is New",
            "What is the total? Save it to a file", "What is due\nThen please export it",
            "Hey Zeus, open Safari", "In Safari, click Reload", "Type \"what is love?\" in the box",
            "Click 'What's New?'", "Open my shopping list", "Open Google Translate",
            "What is the total, and save it to a file", "What is the total and save it to a file",
            "What is due, then draft an email", "Where is the file, and can you delete it?",
            "Click the Compare button", "Click the Summarize button", "Open the Explain panel"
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
        #expect(controller.isShowingQuestionAnswerCard)
        #expect(controller.liveReplyText == "42")

        controller.dismissLiveReply()
        controller.handle(event: .completed(summary: "Saved"), from: taskSession)
        #expect(!controller.isShowingQuestionAnswerCard)
        #expect(controller.liveReplyText == "Saved")
    }

    @Test func completionSummaryDoesNotReplaceCardAnswer() throws {
        try withController { controller in
            let session = makeSession("What is the total?", controller)
            controller.handle(event: .annotated(card("  The total is $42  ")), from: session)
            controller.handle(event: .annotated(card("   ")), from: session)
            controller.handle(event: .completed(summary: "Answered the question"), from: session)
            #expect(controller.liveReplyText == "The total is $42")
            #expect(controller.isShowingQuestionAnswerCard)
            #expect(controller.conversationTurns.last?.text == "The total is $42")
        }
    }

    @Test func taskCardDoesNotReplaceCompletionSummary() throws {
        try withController { controller in
            let session = makeSession("Save the report", controller)
            controller.handle(event: .annotated(card("Saving")), from: session)
            controller.handle(event: .completed(summary: "Saved"), from: session)
            #expect(controller.liveReplyText == "Saved")
            #expect(!controller.isShowingQuestionAnswerCard)
            #expect(controller.conversationTurns.last?.text == "Saved")
        }
    }

    @Test func emergencyStopForgetsCardAnswers() throws {
        try withController { controller in
            let session = makeSession("What is the total?", controller)
            controller.installActiveLaneForTesting(id: "question", session: session)
            controller.handle(event: .annotated(card("Old answer")), from: session)
            controller.emergencyStop()
            controller.handle(event: .completed(summary: "New answer"), from: session)
            #expect(controller.liveReplyText == "New answer")
        }
    }

    @Test func concurrentQuestionLaneKeepsItsAnswer() throws {
        try withController { controller in
            let carded = makeSession("What is the total?", controller)
            let plain = makeSession("Who owns this?", controller)
            let task = makeSession("Save the report", controller)
            controller.installActiveLaneForTesting(id: "carded", session: carded)
            controller.installActiveLaneForTesting(id: "plain", session: plain)
            controller.installActiveLaneForTesting(id: "task", session: task)

            controller.handle(event: .completed(summary: "Ada"), from: plain)
            #expect(controller.liveReplyText == "Ada")
            #expect(controller.isShowingQuestionAnswerCard)
            #expect(controller.conversationTurns.last?.text == "Ada")

            controller.handle(event: .annotated(card("$42")), from: carded)
            controller.handle(event: .completed(summary: "Done"), from: carded)
            #expect(controller.liveReplyText == "$42")
            #expect(controller.conversationTurns.last?.text == "$42")
            #expect(controller.isRunning)

            controller.handle(event: .completed(summary: "Saved"), from: task)
            #expect(controller.liveReplyText == "$42")
            #expect(controller.isShowingQuestionAnswerCard)
            #expect(controller.conversationTurns.map(\.text) == ["Ada", "$42"])
        }
    }

    @Test func questionAnnotationIDsFollowEachCard() throws {
        try withController { controller in
            let question = makeSession("What is the total?", controller)
            let task = makeSession("Save the report", controller)
            let answer = card("$42", name: "answer")
            let status = card("Saving")
            controller.handle(event: .annotated(answer), from: question)
            controller.handle(event: .annotated(status), from: task)
            controller.isActiveGoalQuestion = false
            #expect(controller.questionAnnotationIDs == [answer.id])

            let label = ScreenAnnotation(style: .label, logicalX: 1, logicalY: 1, label: "Total")
            controller.handle(event: .annotated(label), from: question)
            #expect(controller.questionAnnotationIDs == [answer.id])

            let replacement = card("$43", name: "answer")
            controller.handle(event: .annotated(replacement), from: question)
            #expect(controller.questionAnnotationIDs == [replacement.id])

            controller.handle(event: .annotationErased(id: "answer"), from: question)
            #expect(controller.questionAnnotationIDs.isEmpty)

            controller.handle(event: .annotated(answer), from: question)
            controller.removeAnnotation(id: answer.id)
            #expect(controller.questionAnnotationIDs.isEmpty)

            controller.handle(event: .annotated(answer), from: question)
            for index in 0..<12 {
                controller.handle(event: .annotated(card("Status \(index)")), from: task)
            }
            #expect(controller.annotations.count == 12)
            #expect(controller.questionAnnotationIDs.isEmpty)

            controller.handle(event: .annotated(answer), from: question)
            controller.clearAnnotations()
            #expect(controller.questionAnnotationIDs.isEmpty)
        }
    }

    @Test func externalCardNeverOpensQuestionAnswerCard() throws {
        try withController { controller in
            controller.config.showCompanionPointer = false
            controller.isActiveGoalQuestion = true
            #expect(controller.applyExternalAnnotation(card("From MCP")) == 1)
            #expect(controller.questionAnnotationIDs.isEmpty)
            #expect(!controller.isShowingQuestionAnswerCard)
            #expect(controller.liveReplyText.isEmpty)
        }
    }

    @Test func openDrawerShrinksAnswerBody() {
        func limit(_ height: CGFloat, drawer: Bool, steps: Int = 0) -> CGFloat {
            CommandBarView.questionAnswerBodyLimit(hudHeight: height, isDrawerOpen: drawer, expandedStepCount: steps)
        }
        #expect(limit(680, drawer: false) == CommandBarView.questionAnswerMaxScrollHeight)
        #expect(limit(680, drawer: false, steps: 40) == CommandBarView.questionAnswerMaxScrollHeight)
        #expect(limit(680, drawer: true) == 306)
        #expect(limit(680, drawer: true, steps: 40) == 211)
        #expect(limit(300, drawer: true, steps: 40) == 48)
    }

    @Test func replySequenceAndHUDMirroringRespectVisibility() throws {
        try withController { controller in
            controller.showLiveReply("42", isQuestionAnswer: true)
            let first = controller.liveReplySequence
            #expect(OverlayWindowController.shouldPresentQuestionAnswer(
                isShowingCard: controller.isShowingQuestionAnswerCard,
                sequence: first,
                lastPresentedSequence: 0
            ))
            #expect(!OverlayWindowController.shouldPresentQuestionAnswer(
                isShowingCard: controller.isShowingQuestionAnswerCard,
                sequence: first,
                lastPresentedSequence: first
            ))

            controller.showLiveReply("42", isQuestionAnswer: true)
            let second = controller.liveReplySequence
            #expect(second != first)
            #expect(OverlayWindowController.shouldPresentQuestionAnswer(
                isShowingCard: controller.isShowingQuestionAnswerCard,
                sequence: second,
                lastPresentedSequence: first
            ))

            controller.receiveLiveInputTranscript("What is the total?")
            controller.receiveLiveCaptionChunk("Forty")
            let streamStart = controller.liveReplySequence
            #expect(streamStart != second)
            controller.receiveLiveCaptionChunk(" two")
            #expect(controller.liveReplySequence == streamStart)

            let answerCard = card(controller.liveReplyText)
            controller.isHUDVisible = true
            #expect(ReticleOverlayView(controller: controller).isMirroredInHUD(answerCard))
            controller.isHUDVisible = false
            #expect(!ReticleOverlayView(controller: controller).isMirroredInHUD(answerCard))
        }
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

    private func makeSession(_ goal: String, _ controller: AppController) -> AgentSession {
        AgentSession(
            goal: goal, config: controller.config, planner: DemoScriptedClient(),
            capturer: SyntheticScreenCapture(), inputDriver: DryRunInputDriver()
        )
    }

    private func card(_ label: String, name: String? = nil) -> ScreenAnnotation {
        ScreenAnnotation(style: .card, logicalX: 500, logicalY: 260, label: label, annotationID: name)
    }
}
