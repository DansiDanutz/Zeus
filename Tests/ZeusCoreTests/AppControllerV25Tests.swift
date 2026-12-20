import Foundation
import Testing
import ZeusBrain
import ZeusCore
@testable import ZeusUI

@MainActor
struct AppControllerV25Tests {
    @Test func liveProviderPrivacy() {
        var config = ZeusConfig()
        for provider in [ProviderKind.ollama, .lmstudio, .demo] {
            config.provider = provider
            #expect(AppController.resolveLiveMultimodalProvider(config: config, hasGeminiKey: true, hasOpenAIKey: true) == nil)
        }
        config.provider = .gemini
        #expect(AppController.resolveLiveMultimodalProvider(config: config, hasGeminiKey: true, hasOpenAIKey: true) == .gemini)
        #expect(AppController.resolveLiveMultimodalProvider(config: config, hasGeminiKey: false, hasOpenAIKey: true) == nil)
        config.provider = .openai
        #expect(AppController.resolveLiveMultimodalProvider(config: config, hasGeminiKey: true, hasOpenAIKey: true) == .openai)
        #expect(AppController.resolveLiveMultimodalProvider(config: config, hasGeminiKey: true, hasOpenAIKey: false) == nil)
        config.provider = .deepseek
        #expect(AppController.resolveLiveMultimodalProvider(config: config, hasGeminiKey: true, hasOpenAIKey: true) == .gemini)
        #expect(AppController.resolveLiveMultimodalProvider(config: config, hasGeminiKey: false, hasOpenAIKey: true) == .openai)
        #expect(AppController.resolveLiveMultimodalProvider(config: config, hasGeminiKey: false, hasOpenAIKey: false) == nil)
    }

    @Test func arbiterCapacityAndRelease() async {
        let arbiter = ConcurrentTaskArbiter(maxConcurrentLanes: 2)
        #expect(await arbiter.tryAcquireLane(id: "a", targetApp: "Safari"))
        #expect(await arbiter.tryAcquireLane(id: "a", targetApp: "Safari"))
        #expect(await arbiter.activeLaneCount == 1)
        #expect(await arbiter.tryAcquireLane(id: "b", targetApp: "Mail"))
        #expect(!(await arbiter.tryAcquireLane(id: "c", targetApp: "Notes")))
        await arbiter.releaseLane(id: "a")
        #expect(await arbiter.tryAcquireLane(id: "c", targetApp: "Notes"))
        #expect(await arbiter.activeLaneCount == 2)
    }

    @Test func deferredAppOwnershipDoesNotDeadlock() async throws {
        let arbiter = ConcurrentTaskArbiter(maxConcurrentLanes: 2)
        #expect(await arbiter.tryAcquireLane(id: "lane-1"))
        #expect(await arbiter.tryAcquireLane(id: "lane-2"))

        // First lane acquires Safari immediately; second waits until first releases it.
        try await arbiter.waitForAppAvailability(laneID: "lane-1", targetApp: "Safari")
        async let secondWait: Void = arbiter.waitForAppAvailability(laneID: "lane-2", targetApp: "Safari")
        try? await Task.sleep(for: .milliseconds(30))
        await arbiter.releaseLane(id: "lane-1")
        try await secondWait
        await arbiter.releaseLane(id: "lane-2")
        #expect(await arbiter.activeLaneCount == 0)
    }

    @Test func stopLiveVoiceCleansUpConfirmationAndState() async {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-appctrl-v25-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ConfigStore(configURL: dir.appendingPathComponent("config.json"))
        let controller = AppController(configStore: store)
        controller.isLiveVoiceMode = true
        controller.isListeningVoice = true

        async let approved = controller.requestLiveConfirmation(
            action: .click(target: .query("Delete"), button: .left, clicks: 1),
            reason: "Destructive test"
        )
        try? await Task.sleep(for: .milliseconds(30))
        controller.stopLiveVoiceMode()

        #expect(await approved == false)
        #expect(controller.isLiveVoiceMode == false)
        #expect(controller.isListeningVoice == false)
        #expect(controller.pendingConfirmation == nil)
    }
}
