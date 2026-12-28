import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ZeusBrain
import ZeusCore
@testable import ZeusUI

@Suite("AI services are found and can be switched")
struct ModelConnectionsTests {
    private func finder(status: Int = 200, body: String = "{}", signedIn: Bool? = true, file: URL = URL(fileURLWithPath: "/nowhere"),
                        fails: Bool = false) -> ModelConnectionFinder {
        ModelConnectionFinder(fetch: { _ in
            if fails { throw URLError(.cannotConnectToHost) }
            return (Data(body.utf8), status)
        }, signedIn: { _ in signedIn }, codexModelsFile: file)
    }

    @Test func aServiceShowsTheModelsThisKeyCanUse() async {
        let body = #"{"data":[{"id":"models/gemini-3-flash"},{"id":"models/gemini-3-flash"},{"id":"text-embedding-004"},{"id":"gemini-3-pro-image"},{"id":"plain-text"}]}"#
        let found = await finder(body: body).connection(to: .gemini, key: "k")
        #expect(found.state == .connected)
        #expect(found.models.map(\.id) == ["gemini-3-flash", "plain-text"])
        #expect(found.models.map(\.supportsVision) == [true, false])
    }

    @Test func whatAServiceSaysAboutPicturesCounts() async {
        let body = #"{"data":[{"id":"a/seer","name":"Seer","architecture":{"input_modalities":["text","image"]}},{"id":"a/gemini-text","architecture":{"input_modalities":["text"]}}]}"#
        let models = await finder(body: body).connection(to: .openrouter, key: "k").models
        #expect(Dictionary(uniqueKeysWithValues: models.map { ($0.id, $0.supportsVision) }) == ["a/seer": true, "a/gemini-text": false])
        #expect(models.contains { $0.displayName == "Seer" })
    }

    @Test(arguments: [(ProviderKind.openai, 401, ModelConnection.State.keyRefused), (.openai, 500, .noAnswer), (.openai, 404, .unconfirmed), (.custom, 405, .unconfirmed)])
    func theAnswerDecidesTheState(provider: ProviderKind, status: Int, state: ModelConnection.State) async {
        #expect(await finder(status: status).connection(to: provider, key: "k").state == state)
    }

    /// Only a list of models proves that the address and the key are right.
    @Test(arguments: [("<html>Sign in to the Wi-Fi</html>", ModelConnection.State.unconfirmed), ("{}", .unconfirmed), ("{\"data\":[", .unconfirmed),
                      (#"{"data":"no"}"#, .unconfirmed), (#"{"data":[]}"#, .connected), (#"{"data":[{"id":"gpt-5"}]}"#, .connected)])
    func onlyAListOfModelsIsAConnection(body: String, state: ModelConnection.State) async {
        let found = await finder(body: body).connection(to: .openai, key: "k")
        #expect(found.state == state)
        // The known models stay on offer when nothing is proven, but a list that is empty offers none.
        #expect(found.models.isEmpty == (body == #"{"data":[]}"#))
        #expect(found.isUsable)
    }

    @Test func withoutAnswerOrKey() async {
        #expect(await finder(fails: true).connection(to: .ollama, key: nil).state == .notRunning)
        let silent = await finder(fails: true).connection(to: .deepseek, key: "k")
        #expect(silent.state == .noAnswer)
        #expect(silent.isUsable && !silent.models.isEmpty)
        #expect(await finder().connection(to: .deepseek, key: "  ").state == .needsKey)
        // Ollama without any model must not offer models that are not installed.
        #expect(await finder(body: #"{"data":null}"#).connection(to: .ollama, key: nil).models.isEmpty)
    }

    @Test(arguments: [(nil, ModelConnection.State.notInstalled), (false, .needsSignIn), (true, .connected)] as [(Bool?, ModelConnection.State)])
    func subscriptionsNeedNoKey(signedIn: Bool?, state: ModelConnection.State) async {
        for provider in [ProviderKind.chatgptCLI, .claudeCodeCLI] {
            let found = await finder(signedIn: signedIn).connection(to: provider, key: nil)
            #expect(found.state == state)
            #expect(found.models.isEmpty == (state != .connected))
        }
    }

    @Test func chatGPTOffersTheModelsOfTheAccount() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(#"{"models":[{"slug":"gpt-new","display_name":"GPT New","visibility":"list","input_modalities":["text","image"]},{"slug":"secret","visibility":"hide"}]}"#.utf8).write(to: file)
        let models = await finder(file: file).connection(to: .chatgptCLI, key: nil).models
        #expect(models.map(\.displayName) == ["GPT New"])
    }

    @Test func theKeyGoesOnlyWhereItBelongs() throws {
        let anthropic = try #require(ModelConnectionFinder.request(for: .anthropic, key: "secret", baseURL: "https://api.anthropic.com/v1/"))
        #expect(anthropic.url?.absoluteString == "https://api.anthropic.com/v1/models")
        #expect(anthropic.value(forHTTPHeaderField: "x-api-key") == "secret")
        #expect(anthropic.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(ModelConnectionFinder.request(for: .ollama, key: "secret", baseURL: "http://127.0.0.1:1/v1")?.allHTTPHeaderFields?["Authorization"] == nil)
        #expect(ModelConnectionFinder.request(for: .custom, key: "secret", baseURL: "not an address") == nil)
    }

    /// Before, the address of the person's own server stayed, and the next service's key was sent there.
    @Test func switchingRemembersModelAndAddressOfEachService() throws {
        var config = ZeusConfig()
        config.provider = .custom
        config.model = "mine"
        config.customBaseURL = "http://my-server/v1"
        let deepseek = config.using(.deepseek)
        #expect(deepseek.resolvedBaseURL() == ProviderKind.deepseek.defaultBaseURL)
        #expect(deepseek.model == ProviderKind.deepseek.defaultModel)
        #expect(deepseek.baseURL(enteredFor: .custom) == "http://my-server/v1")
        let back = try JSONDecoder().decode(ZeusConfig.self, from: JSONEncoder().encode(deepseek)).using(.custom)
        #expect(back.model == "mine")
        #expect(back.resolvedBaseURL() == "http://my-server/v1")
        #expect(back.using(.custom, model: "other").resolvedBaseURL() == "http://my-server/v1")
    }

    @Test func theSignInProgramIsStoppedInTheEnd() async {
        let start = ContinuousClock.now
        // A length nobody else uses, so that this very program can be looked for.
        let length = "30.\(Int.random(in: 100_000...999_999))"
        await CLISignIn.run(program: "/bin/sleep", arguments: [length], limit: .milliseconds(200))
        #expect(ContinuousClock.now - start < .seconds(20))
        #expect(await ProcessList.waitUntilGone(length))
        #expect(CLISignIn.command(for: .deepseek) == nil)
    }

    @MainActor private func controller() -> (AppController, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return (AppController(configStore: ConfigStore(configURL: root.appendingPathComponent("config.json")),
                              learningStore: SelfLearningStore(memoryURL: root.appendingPathComponent("memory.json"))), root)
    }

    @Test @MainActor func theSwitcherOffersWhatIsConnectedAndSearches() async {
        let (app, root) = controller()
        defer { try? FileManager.default.removeItem(at: root) }
        let body = #"{"data":[{"id":"llava:7b"},{"id":"words-only"}]}"#
        let switcher = ModelSwitcher(controller: app, finder: finder(body: body, signedIn: false))
        await switcher.check()
        #expect(switcher.connections.count == ModelConnectionFinder.providers.count)
        #expect(!switcher.choices.contains { $0.provider == .chatgptCLI })
        #expect(switcher.choices.first { $0.provider == .ollama }?.models.map(\.id) == ["llava:7b"])
        #expect(switcher.models(matching: "LLAVA ollama").map(\.id) == ["llava:7b"])
        #expect(switcher.models(matching: " ").isEmpty)
        switcher.use(.ollama)
        #expect(app.config.provider == .ollama)
        #expect(app.config.model == "llava:7b")
    }

    @Test func theBarKeepsASensibleSize() throws {
        let name = UUID().uuidString, defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(BarScale.load(from: defaults) == .normal)
        #expect(BarScale(width: 9, height: .nan, zoom: .infinity).limited == BarScale(width: 2, height: 1))
        BarScale.normal.larger.save(to: defaults)
        #expect(BarScale.load(from: defaults).zoom > 1)
        #expect(BarScale(width: 2, height: 1, zoom: 1.6).limited.width < 1.3)
        #expect((1...20).reduce(BarScale.normal) { scale, _ in scale.smaller }.zoom == BarScale.zoomRange.lowerBound)
    }
}
