import Foundation
import Testing
import ZeusCore
@testable import ZeusBrain
@testable import ZeusUI
@testable import ZeusVoice

@Suite("Doing what was just discussed")
@MainActor
struct GoAheadAfterTalkTests {
    @Test(arguments: ["Now do it", "Do it.", "OK, do that please", "Go ahead", "Go ahead and do it", "Yes, now do it for me"])
    func shortGoAheadsAreRecognised(text: String) {
        #expect(VoiceIntentRouter.isGoAhead(text))
    }

    @Test(arguments: ["We should do it next year", "Do it yourself projects", "Now", "Don't do it", "I told them to go ahead", ""])
    func otherTalkIsNot(text: String) {
        #expect(!VoiceIntentRouter.isGoAhead(text))
    }

    @Test func doItAfterTalkStartsATask() throws {
        try withController { controller in
            controller.receiveLiveInputTranscript("Give me a plan for 37+65 in Calculator")
            controller.receiveLiveCaptionChunk("Type 37+65 and press equals.")
            finishTalk(controller)
            controller.isLiveVoiceMode = true

            controller.processVoiceTranscriptForTesting("Now do it")

            #expect(controller.conversationTurns.map(\.text) == [
                "Give me a plan for 37+65 in Calculator", "Type 37+65 and press equals.", "Now do it",
            ])
        }
    }

    @Test func doItWithoutAConversationIsBackgroundTalk() throws {
        try withController { controller in
            controller.processVoiceTranscriptForTesting("Now do it")
            #expect(controller.conversationTurns.isEmpty)
        }
    }

    @Test func anOverheardDoItDoesNotRepeatATask() throws {
        try withController { controller in
            controller.receiveLiveCaptionChunk("Type 37+65 and press equals.")
            finishTalk(controller)
            controller.processVoiceTranscriptForTesting("Now do it")
            controller.isRunning = false
            let turns = controller.conversationTurns.count

            controller.processVoiceTranscriptForTesting("Now do it")

            #expect(controller.conversationTurns.count == turns)
        }
    }

    @Test func anAnswerOutsideTalkDoesNotCount() throws {
        try withController { controller in
            controller.receiveLiveCaptionChunk("Type 37+65 and press equals.")
            controller.finishLiveReplyTurn()
            controller.processVoiceTranscriptForTesting("Now do it")
            #expect(controller.conversationTurns.count == 1)
        }
    }

    @Test func stopTakesTheGoAheadBack() throws {
        try withController { controller in
            controller.receiveLiveCaptionChunk("Type 37+65 and press equals.")
            finishTalk(controller)
            controller.emergencyStop()
            controller.isLiveVoiceMode = true
            controller.processVoiceTranscriptForTesting("Now do it")
            #expect(controller.conversationTurns.count == 1)
        }
    }

    /// Without the switch to Act itself, which would open the microphone.
    private func finishTalk(_ controller: AppController) {
        controller.setFishTalkModeActiveForTesting(true)
        controller.finishLiveReplyTurn()
        controller.setFishTalkModeActiveForTesting(false)
        controller.isLiveVoiceMode = true
    }

    private func withController(_ body: (AppController) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let controller = AppController(
            configStore: ConfigStore(configURL: folder.appendingPathComponent("config.json")),
            learningStore: SelfLearningStore(memoryURL: folder.appendingPathComponent("memory.json"))
        )
        controller.config.provider = .demo // Plans nothing real and only pretends to use the desktop.
        controller.config.reviewMode = .dryRun
        controller.config.decisionModelEnabled = true
        controller.config.decisionModelUseOllama = false
        controller.isLiveVoiceMode = true
        defer { controller.emergencyStop() }
        try body(controller)
    }
}
