import Foundation
import Testing
import ZeusCore
@testable import ZeusUI

@Suite("UI controller 2.6", .serialized)
@MainActor
struct UIController26Tests {
    private func fixture() throws -> (AppController, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-ui-controller-\(UUID().uuidString)", isDirectory: true)
        var config = ZeusConfig()
        config.provider = .demo
        config.remoteDesktop.enabled = false
        let store = ConfigStore(configURL: directory.appendingPathComponent("config.json"))
        try store.save(config)
        return (AppController(configStore: store), directory)
    }

    @Test func replacingScrollPreservesStopHandle() async throws {
        let (controller, directory) = try fixture()
        defer { controller.stopGlideScroll(); try? FileManager.default.removeItem(at: directory) }
        controller.beginGlideScroll { }
        let old = try #require(controller.glideScrollTask)
        controller.beginGlideScroll { }
        let replacement = try #require(controller.glideScrollTask)
        await old.value
        #expect(controller.glideScrollTask == replacement)
        controller.stopGlideScroll()
        #expect(replacement.isCancelled)
        await replacement.value
        #expect(controller.glideScrollTask == nil)
    }

    @Test("Public pill and live-caption actions transition deterministically")
    func pillAndCaptionTransitions() throws {
        let (controller, directory) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        controller.setPillHovered(true)
        #expect(controller.isPillHovered)
        #expect(controller.preferredPillWidth == 410)
        controller.setPillFocused(true)
        #expect(controller.isInputFocused)
        controller.toggleHistoryDrawer()
        #expect(controller.isHistoryDrawerOpen)

        controller.receiveLiveInputTranscript("  fixture request")
        #expect(controller.lastHeardTranscript == "fixture request")
        controller.receiveLiveCaptionChunk("Fixture")
        controller.receiveLiveCaptionChunk(" response")
        #expect(controller.liveReplyText == "Fixture response")
        controller.receiveLiveBanner("Fixture response")
        #expect(controller.liveReplyText == "Fixture response")
        controller.finishLiveReplyTurn()
        #expect(controller.conversationTurns.count == 2)
        controller.dismissLiveReply()
        #expect(controller.liveReplyText.isEmpty)
    }

    @Test("Cleanup actions clear transient UI without active sessions")
    func cleanupActions() async throws {
        let (controller, directory) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        controller.annotations = [ScreenAnnotation(
            style: .label, logicalX: 100, logicalY: 100, label: "Fixture"
        )]
        controller.reticleHighlight = ReticleHighlight(
            logicalX: 100, logicalY: 100, label: "Fixture", isDryRun: false
        )
        controller.companionPoint = .init(x: 12, y: 34)
        controller.clearAnnotations()
        #expect(controller.annotations.isEmpty)
        #expect(controller.reticleHighlight == nil)
        #expect(controller.companionPoint == nil)

        controller.isShowingDonePill = true
        controller.liveActionVerb = "Fixture action"
        controller.isSpeakingVoice = true
        controller.emergencyStop()
        await Task.yield()
        #expect(!controller.isShowingDonePill)
        #expect(controller.liveActionVerb.isEmpty)
        #expect(!controller.isSpeakingVoice)
        #expect(controller.statusLabel == "Stopped")
    }

    @Test("Workflow and blackout controls persist only fixture state")
    func workflowAndBlackoutActions() throws {
        let (controller, directory) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let initialCount = controller.config.workflows.count
        controller.addWorkflow(name: "Fixture", prompt: "Render fixture", mode: .guide, reviewMode: .dryRun)
        #expect(controller.config.workflows.count == initialCount + 1)
        let workflow = try #require(controller.config.workflows.last)
        controller.updateWorkflow(
            id: workflow.id, name: "Fixture updated", prompt: "Updated",
            mode: .act, reviewMode: .safe
        )
        #expect(controller.config.workflows.last?.name == "Fixture updated")
        controller.deleteWorkflow(id: workflow.id)
        #expect(controller.config.workflows.count == initialCount)
        controller.config.privacyBlackoutBundleIDs = []
        controller.restoreDefaultPrivacyBlackoutBundleIDs()
        #expect(!controller.config.privacyBlackoutBundleIDs.isEmpty)
    }
}
