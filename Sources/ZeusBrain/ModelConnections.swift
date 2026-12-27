import Foundation
import ZeusCore

/// One AI service and whether Zeus can use it now.
public struct ModelConnection: Sendable, Equatable, Identifiable {
    public enum State: Sendable, Equatable {
        case connected
        /// The program is installed, but nobody is signed in.
        case needsSignIn
        case needsKey
        case keyRefused
        /// A program on this Mac that is not running or not installed.
        case notRunning
        case notInstalled
        /// The service did not answer. The key may be fine.
        case noAnswer
        /// Something answered, but not with a list of models, so neither the address nor the key is proven.
        case unconfirmed
    }

    public let provider: ProviderKind
    public let state: State
    public let models: [ModelDescriptor]

    public init(provider: ProviderKind, state: State, models: [ModelDescriptor] = []) {
        self.provider = provider
        self.state = state
        self.models = models
    }

    public var id: ProviderKind { provider }
    /// A service that did not answer once, or that does not list its models, can still be chosen.
    public var isUsable: Bool { [.connected, .noAnswer, .unconfirmed].contains(state) }
}

/// Finds out which AI services are ready on this Mac and which models they offer to this person.
public struct ModelConnectionFinder: Sendable {
    public typealias Fetch = @Sendable (URLRequest) async throws -> (Data, Int)

    /// Services in the order they are shown: signing in first, then this Mac, then keys.
    public static let providers: [ProviderKind] = [
        .chatgptCLI, .claudeCodeCLI, .ollama, .lmstudio, .freellmapi, .deepseek, .openai, .anthropic, .gemini,
        .openrouter, .kimi, .venice, .openuncensored, .custom,
    ]
    private static let timeout: TimeInterval = 6

    private let fetch: Fetch
    private let signedIn: @Sendable (ProviderKind) async -> Bool?
    private let codexModelsFile: URL

    public init() {
        self.init(fetch: { request in
            let (data, response) = try await URLSession.shared.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        }, signedIn: Self.isSignedIn, codexModelsFile: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/models_cache.json"))
    }

    init(fetch: @escaping Fetch, signedIn: @escaping @Sendable (ProviderKind) async -> Bool?, codexModelsFile: URL) {
        self.fetch = fetch
        self.signedIn = signedIn
        self.codexModelsFile = codexModelsFile
    }

    /// Nil when the program is not installed.
    private static func isSignedIn(_ provider: ProviderKind) async -> Bool? {
        switch provider {
        case .chatgptCLI: ChatGPTCodexCLIClient.locateBinary() == nil ? nil : await ChatGPTCodexCLIClient.isAuthenticatedReady()
        case .claudeCodeCLI: ClaudeCodeCLIClient.locateBinary() == nil ? nil : await ClaudeCodeCLIClient.isAuthenticatedReady()
        default: nil
        }
    }

    /// `baseURL` is the address the person entered for this service, or nil for its own.
    public func connection(to provider: ProviderKind, key: String?, baseURL: String? = nil) async -> ModelConnection {
        switch provider {
        case .chatgptCLI, .claudeCodeCLI:
            guard let isSignedIn = await signedIn(provider) else { return ModelConnection(provider: provider, state: .notInstalled) }
            guard isSignedIn else { return ModelConnection(provider: provider, state: .needsSignIn) }
            let found = provider == .chatgptCLI ? codexModels() : []
            return ModelConnection(provider: provider, state: .connected, models: found.isEmpty ? builtIn(provider) : found)
        case .demo:
            return ModelConnection(provider: provider, state: .connected, models: builtIn(provider))
        default:
            return await askService(provider, key: key?.trimmingCharacters(in: .whitespacesAndNewlines), baseURL: baseURL)
        }
    }

    private func askService(_ provider: ProviderKind, key: String?, baseURL: String?) async -> ModelConnection {
        let runsHere = [.ollama, .lmstudio, .freellmapi].contains(provider)
        if provider.requiresAPIKey, key?.isEmpty != false { return ModelConnection(provider: provider, state: .needsKey) }
        guard let request = Self.request(for: provider, key: key, baseURL: baseURL ?? provider.defaultBaseURL) else {
            return ModelConnection(provider: provider, state: .noAnswer)
        }
        guard let (data, status) = try? await fetch(request) else {
            return ModelConnection(provider: provider, state: runsHere ? .notRunning : .noAnswer, models: runsHere ? [] : builtIn(provider))
        }
        switch status {
        case 200..<300:
            guard Self.isModelList(data, from: provider) else { return ModelConnection(provider: provider, state: .unconfirmed, models: runsHere ? [] : builtIn(provider)) }
            let live = Self.models(in: data, from: provider)
            // The gateway's own "auto:" choices are not all in its list.
            let extra = provider == .freellmapi ? builtIn(provider).filter { known in !live.contains { $0.id == known.id } } : []
            return ModelConnection(provider: provider, state: .connected, models: extra + live)
        case 401, 403: return ModelConnection(provider: provider, state: .keyRefused)
        // Not every service lists its models, but a wrong address answers like this too.
        case 404, 405: return ModelConnection(provider: provider, state: .unconfirmed, models: builtIn(provider))
        default: return ModelConnection(provider: provider, state: .noAnswer, models: builtIn(provider))
        }
    }

    private func builtIn(_ provider: ProviderKind) -> [ModelDescriptor] {
        let known = ModelCatalog.models(for: provider, includeNonVision: true)
        guard known.isEmpty else { return known }
        return [ModelDescriptor(id: provider.defaultModel, displayName: provider.defaultModel, provider: provider, supportsVision: true, isDefault: true)]
    }

    static func request(for provider: ProviderKind, key: String?, baseURL: String) -> URLRequest? {
        let base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: (base.hasSuffix("/") ? String(base.dropLast()) : base) + "/models"), url.host != nil else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        guard let key, !key.isEmpty, !provider.isLocalOnly else { return request }
        // A key must never cross a network in the clear.
        guard (try? HTTPTransportHelper.validateEndpointURL(url, hasCredentials: true, isLocalOnly: false)) != nil else { return nil }
        if provider == .anthropic {
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    /// Kinds of models that cannot plan a task: they make sound or pictures, or only compare texts.
    private static let otherKinds = ["embed", "whisper", "tts", "transcri", "moderation", "dall-e", "image", "imagen", "veo", "sora",
                                     "audio", "realtime", "rerank", "guard", "lyria", "aqa", "native-audio", "video"]

    /// A list may be empty; Ollama without any model sends null. Rows without a model name are something else.
    static func isModelList(_ data: Data, from provider: ProviderKind) -> Bool {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let rows = json["data"] else { return false }
        if rows is NSNull { return provider == .ollama }
        guard let rows = rows as? [Any] else { return false }
        return rows.isEmpty || rows.contains { ($0 as? [String: Any]).flatMap(modelID) != nil }
    }

    /// The name of a model in a row, or nil when it has none.
    private static func modelID(in row: [String: Any]) -> String? {
        guard let listed = (row["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        let id = listed.hasPrefix("models/") ? String(listed.dropFirst("models/".count)) : listed
        return id.isEmpty ? nil : id
    }

    static func models(in data: Data, from provider: ProviderKind) -> [ModelDescriptor] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let rows = (json["data"] as? [Any])?.compactMap({ $0 as? [String: Any] }) else { return [] }
        var seen: Set<String> = []
        return rows.compactMap { row -> ModelDescriptor? in
            guard let id = modelID(in: row) else { return nil }
            let lower = id.lowercased()
            guard id.count <= 200, !otherKinds.contains(where: lower.contains), seen.insert(id).inserted else { return nil }
            let name = (row["display_name"] ?? row["name"]) as? String
            let takes = (row["architecture"] as? [String: Any])?["input_modalities"] as? [String]
            return ModelDescriptor(id: id, displayName: name.map { String($0.prefix(80)) } ?? id, provider: provider,
                                   supportsVision: takes?.contains("image") ?? (provider == .custom || ModelCatalog.isLikelyVisionModel(name: id)))
        }
        .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    /// The models ChatGPT offers this account, which Codex keeps in a file without any credentials.
    private func codexModels() -> [ModelDescriptor] {
        guard let data = try? Data(contentsOf: codexModelsFile),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let rows = json["models"] as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard let id = row["slug"] as? String, row["visibility"] as? String == "list" else { return nil }
            return ModelDescriptor(id: id, displayName: row["display_name"] as? String ?? id, provider: .chatgptCLI,
                                   supportsVision: (row["input_modalities"] as? [String])?.contains("image") ?? true)
        }
    }
}

public extension ProviderKind {
    /// The name without technical additions.
    var shortName: String {
        switch self {
        case .chatgptCLI: "ChatGPT"
        case .claudeCodeCLI: "Claude"
        case .ollama: "Ollama"
        case .lmstudio: "LM Studio"
        case .freellmapi: "FreeLLMAPI"
        case .openai: "OpenAI API"
        case .anthropic: "Anthropic API"
        case .kimi: "Kimi"
        case .venice: "Venice"
        case .openuncensored: "OpenUncensored"
        case .custom: "Your own server"
        default: displayName
        }
    }

    /// Where the person can make a key, or get the program.
    var setupPage: URL? {
        let page: String? = switch self {
        case .deepseek: "https://platform.deepseek.com/api_keys"
        case .openai: "https://platform.openai.com/api-keys"
        case .anthropic: "https://console.anthropic.com/settings/keys"
        case .gemini: "https://aistudio.google.com/apikey"
        case .kimi: "https://platform.moonshot.ai/console/api-keys"
        case .openrouter: "https://openrouter.ai/settings/keys"
        case .venice: "https://venice.ai/settings/api"
        case .openuncensored: "https://openuncensored.com"
        case .ollama: "https://ollama.com/download"
        case .lmstudio: "https://lmstudio.ai/download"
        case .chatgptCLI: "https://developers.openai.com/codex/cli"
        case .claudeCodeCLI: "https://code.claude.com/docs/en/setup"
        case .freellmapi, .custom, .demo: nil
        }
        return page.flatMap(URL.init(string:))
    }
}
