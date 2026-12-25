import Foundation
import Testing
@testable import ZeusBrain
@testable import ZeusCore

@Suite("Silent AI service")
struct SilentServiceTimeoutTests {
    private func silenceLimit(_ provider: ProviderKind, fastMode: Bool) throws -> TimeInterval {
        try OpenAICompatibleClient(provider: provider, baseURL: "http://127.0.0.1:9/v1", model: "test", apiKey: nil)
            .chatRequest(fastMode: fastMode).timeoutInterval
    }

    @Test func fastDeepSeekIsGivenUpQuickly() throws {
        try #expect(silenceLimit(.deepseek, fastMode: true) == 15)
    }

    @Test func slowStartersKeepTheLongLimit() throws {
        try #expect(silenceLimit(.deepseek, fastMode: false) == 60)
        try #expect(silenceLimit(.ollama, fastMode: true) == 60)
        try #expect(silenceLimit(.openai, fastMode: true) == 60)
    }
}
