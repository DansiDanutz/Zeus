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
}
