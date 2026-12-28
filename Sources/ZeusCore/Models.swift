import Foundation

public let zeusVersion = "2.9.0"
public let zeusBundleIdentifier = "dev.danslab.zeus"
public let zeusEventMagic: Int64 = 0x5A45_5553 // "ZEUS"

/// Default bundle identifiers excluded at the ScreenCaptureKit compositor level so sensitive
/// password managers and private messengers never appear in screenshots sent to vision models.
public let defaultPrivacyBlackoutBundleIDs: [String] = [
    "com.apple.Passwords",
    "com.1password.1password",
    "com.agilebits.onepassword7",
    "com.apple.keychainaccess",
    "com.bitwarden.desktop",
    "org.whispersystems.signal-desktop",
]

public enum ProviderKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case deepseek
    case ollama
    case lmstudio
    case openai
    case anthropic
    case gemini
    case kimi
    case freellmapi
    case openrouter
    case chatgptCLI = "chatgpt"
    case claudeCodeCLI = "claudecode"
    case openuncensored
    case venice
    case custom
    case demo

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .deepseek: "DeepSeek"
        case .ollama: "Ollama (Local)"
        case .lmstudio: "LM Studio (Local :1234)"
        case .openai: "OpenAI"
        case .anthropic: "Anthropic"
        case .gemini: "Gemini"
        case .kimi: "Kimi (Moonshot AI)"
        case .freellmapi: "FreeLLMAPI (Local :31415)"
        case .openrouter: "OpenRouter"
        case .chatgptCLI: "ChatGPT (Codex CLI)"
        case .claudeCodeCLI: "Claude (Claude Code CLI)"
        case .openuncensored: "OpenUncensored (Abliterated)"
        case .venice: "Venice AI (Uncensored / Abliterated)"
        case .custom: "Custom OpenAI-Compatible"
        case .demo: "Demo (Offline)"
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .deepseek: "https://api.deepseek.com/v1"
        case .ollama: "http://127.0.0.1:11434/v1"
        case .lmstudio: "http://127.0.0.1:1234/v1"
        case .openai: "https://api.openai.com/v1"
        case .anthropic: "https://api.anthropic.com/v1"
        case .gemini: "https://generativelanguage.googleapis.com/v1beta/openai"
        case .kimi: "https://api.moonshot.ai/v1"
        case .freellmapi: "http://127.0.0.1:31415/v1"
        case .openrouter: "https://openrouter.ai/api/v1"
        case .chatgptCLI: "cli://codex"
        case .claudeCodeCLI: "cli://claude"
        case .openuncensored: "https://api.openuncensored.com/v1"
        case .venice: "https://api.venice.ai/api/v1"
        case .custom: "http://127.0.0.1:8080/v1"
        case .demo: "local://demo"
        }
    }

    public var defaultModel: String {
        switch self {
        case .deepseek: "deepseek-flash"
        case .ollama: "qwen3-vl:8b-instruct"
        case .lmstudio: "local-model"
        case .openai: "gpt-6-luna"
        case .anthropic: "claude-sonnet-5-5"
        case .gemini: "gemini-2.5-flash"
        case .kimi: "kimi-k2.5"
        case .freellmapi: "auto:free-first"
        case .openrouter: "openrouter/auto"
        case .chatgptCLI: "gpt-6-luna"
        case .claudeCodeCLI: "sonnet"
        case .openuncensored: "deepseek-v4.1-flash-1214-uncensored"
        case .venice: "deepseek-v4-1-flash-uncensored"
        case .custom: "gpt-4o"
        case .demo: "demo-scripted"
        }
    }

    public var envVarName: String? {
        switch self {
        case .deepseek: "DEEPSEEK_API_KEY"
        case .ollama, .lmstudio: nil
        case .openai: "OPENAI_API_KEY"
        case .anthropic: "ANTHROPIC_API_KEY"
        case .gemini: "GEMINI_API_KEY"
        case .kimi: "MOONSHOT_API_KEY"
        case .freellmapi: "FREELMAPI_API_KEY"
        case .openrouter: "OPENROUTER_API_KEY"
        case .chatgptCLI, .claudeCodeCLI: nil
        case .openuncensored: "OPENUNCENSORED_API_KEY"
        case .venice: "VENICE_API_KEY"
        case .custom: "ZEUS_CUSTOM_API_KEY"
        case .demo: nil
        }
    }

    public var requiresAPIKey: Bool {
        switch self {
        case .ollama, .lmstudio, .demo, .freellmapi, .chatgptCLI, .claudeCodeCLI: false
        case .deepseek, .openai, .anthropic, .gemini, .kimi, .openrouter, .openuncensored, .venice, .custom: true
        }
    }

    public var isLocalOnly: Bool {
        switch self {
        case .ollama, .lmstudio, .demo: true
        default: false
        }
    }

    public static func isLoopbackEndpoint(_ baseURL: String) -> Bool {
        guard let host = URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines))?.host?.lowercased() else {
            return false
        }
        return host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]"
    }

    public var privacyDisclosure: String {
        privacyDisclosure(baseURL: defaultBaseURL)
    }

    public func privacyDisclosure(baseURL: String) -> String {
        switch self {
        case .deepseek:
            "Screenshots, prompts, and UI metadata are sent to api.deepseek.com (DeepSeek). Privacy-blackout apps are excluded before capture."
        case .ollama:
            if Self.isLoopbackEndpoint(baseURL) {
                "100% Local on this Mac via Ollama (\(URL(string: baseURL)?.host ?? "127.0.0.1")). Nothing leaves your computer."
            } else {
                "Screenshots, prompts, and UI metadata are sent to your configured Ollama server (\(URL(string: baseURL)?.host ?? baseURL)). Privacy-blackout apps are excluded before capture."
            }
        case .lmstudio:
            if Self.isLoopbackEndpoint(baseURL) {
                "100% Local on this Mac via LM Studio (\(URL(string: baseURL)?.host ?? "127.0.0.1")). Nothing leaves your computer."
            } else {
                "Screenshots, prompts, and UI metadata are sent to your configured LM Studio server (\(URL(string: baseURL)?.host ?? baseURL)). Privacy-blackout apps are excluded before capture."
            }
        case .openai:
            "Screenshots, prompts, and UI metadata are sent to api.openai.com. Privacy-blackout apps are excluded before capture."
        case .anthropic:
            "Screenshots, prompts, and UI metadata are sent to api.anthropic.com. Privacy-blackout apps are excluded before capture."
        case .gemini:
            "Screenshots, prompts, and UI metadata are sent to Google Gemini API. Privacy-blackout apps are excluded before capture."
        case .kimi:
            "Screenshots, prompts, and UI metadata are sent to api.moonshot.ai (Kimi). Privacy-blackout apps are excluded before capture."
        case .freellmapi:
            "Routed through your local FreeLLMAPI gateway (127.0.0.1:31415). Free upstream providers or local models are selected according to the pool alias."
        case .openrouter:
            "Screenshots, prompts, and UI metadata are sent to openrouter.ai. Privacy-blackout apps are excluded before capture."
        case .chatgptCLI:
            "Runs your locally signed-in Codex CLI (`codex login`) in locked-down read-only mode without reading API keys or keychain credentials. Screenshots and prompts go to OpenAI via Codex CLI."
        case .claudeCodeCLI:
            "Runs your locally signed-in Claude Code CLI in restricted no-tool mode without reading API keys or keychain credentials. Screenshots and prompts go to Anthropic via Claude Code CLI."
        case .openuncensored:
            "Screenshots, prompts, and UI metadata are sent to api.openuncensored.com (OpenUncensored abliterated models). Privacy-blackout apps are excluded before capture."
        case .venice:
            "Screenshots, prompts, and UI metadata are sent to api.venice.ai (Venice AI uncensored/abliterated models). Privacy-blackout apps are excluded before capture."
        case .custom:
            "Screenshots, prompts, and UI metadata are sent to your configured custom endpoint. Privacy-blackout apps are excluded before capture."
        case .demo:
            "Offline scripted dry-run mode. No screenshots leave this Mac and no network calls are made."
        }
    }
}

public struct ModelDescriptor: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let displayName: String
    public let provider: ProviderKind
    public let supportsVision: Bool
    public let isDefault: Bool
    public let notes: String

    public init(
        id: String,
        displayName: String,
        provider: ProviderKind,
        supportsVision: Bool,
        isDefault: Bool = false,
        notes: String = ""
    ) {
        self.id = id
        self.displayName = displayName
        self.provider = provider
        self.supportsVision = supportsVision
        self.isDefault = isDefault
        self.notes = notes
    }
}

public enum ModelCatalog {
    public static let allBuiltIn: [ModelDescriptor] = [
        // DeepSeek (canonical #1 default)
        ModelDescriptor(
            id: "deepseek-flash",
            displayName: "DeepSeek Flash (Vision + Computer Use)",
            provider: .deepseek,
            supportsVision: true,
            isDefault: true,
            notes: "Recommended default. Fast multimodal vision & tool calling."
        ),
        ModelDescriptor(
            id: "deepseek-v4-pro",
            displayName: "DeepSeek V4 Pro (Text-only)",
            provider: .deepseek,
            supportsVision: false,
            isDefault: false,
            notes: "Hidden by default: text-only model cannot inspect desktop screenshots."
        ),
        ModelDescriptor(
            id: "deepseek-reasoner",
            displayName: "DeepSeek Reasoner (Text-only)",
            provider: .deepseek,
            supportsVision: false,
            isDefault: false,
            notes: "Hidden by default: text-only reasoning model."
        ),

        // Ollama (Local)
        ModelDescriptor(
            id: "qwen3-vl:8b-instruct",
            displayName: "Qwen3-VL 8B Instruct (Local Vision)",
            provider: .ollama,
            supportsVision: true,
            isDefault: true,
            notes: "Local multimodal vision model via Ollama."
        ),
        ModelDescriptor(
            id: "qwen2.5vl:7b",
            displayName: "Qwen2.5-VL 7B (Local Vision)",
            provider: .ollama,
            supportsVision: true,
            isDefault: false,
            notes: "Local vision model via Ollama."
        ),
        ModelDescriptor(
            id: "qwen3:8b",
            displayName: "Qwen3 8B (Text-only)",
            provider: .ollama,
            supportsVision: false,
            isDefault: false,
            notes: "Text-only local model."
        ),

        // OpenAI
        ModelDescriptor(
            id: "gpt-6-luna",
            displayName: "GPT-6 Luna (Fast Computer Use)",
            provider: .openai,
            supportsVision: true,
            isDefault: true,
            notes: "Ultra-fast OpenAI multimodal vision model for interactive control."
        ),
        ModelDescriptor(
            id: "gpt-6.1-terra",
            displayName: "GPT-6.1 Terra",
            provider: .openai,
            supportsVision: true,
            isDefault: false,
            notes: "High-precision computer use model."
        ),
        ModelDescriptor(
            id: "gpt-6.3-astra",
            displayName: "GPT-6.3 Astra (Flagship Vision)",
            provider: .openai,
            supportsVision: true,
            isDefault: false,
            notes: "Frontier OpenAI multimodal reasoning model."
        ),
        ModelDescriptor(
            id: "gpt-5.4",
            displayName: "GPT-5.4 (Vision)",
            provider: .openai,
            supportsVision: true,
            isDefault: false,
            notes: "OpenAI multimodal model."
        ),
        ModelDescriptor(
            id: "gpt-4.1",
            displayName: "GPT-4.1 (Vision)",
            provider: .openai,
            supportsVision: true,
            isDefault: false,
            notes: "OpenAI vision model."
        ),

        // Anthropic
        ModelDescriptor(
            id: "claude-sonnet-5-5",
            displayName: "Claude Sonnet 5.5 (Computer Use Flagship)",
            provider: .anthropic,
            supportsVision: true,
            isDefault: true,
            notes: "Fast, accurate Anthropic computer use model."
        ),
        ModelDescriptor(
            id: "claude-opus-5-5",
            displayName: "Claude Opus 5.5 (Frontier Vision)",
            provider: .anthropic,
            supportsVision: true,
            isDefault: false,
            notes: "Deepest Anthropic multimodal planning model."
        ),
        ModelDescriptor(
            id: "claude-haiku-5-5",
            displayName: "Claude Haiku 5.5 (Ultra-Low Latency)",
            provider: .anthropic,
            supportsVision: true,
            isDefault: false,
            notes: "Sub-second Anthropic lightweight vision model."
        ),
        ModelDescriptor(
            id: "claude-sonnet-4-6",
            displayName: "Claude Sonnet 4.6 (Vision)",
            provider: .anthropic,
            supportsVision: true,
            isDefault: false,
            notes: "Anthropic multimodal model."
        ),

        // Gemini
        ModelDescriptor(
            id: "gemini-4-live",
            displayName: "Gemini 4 Live (Duplex Audio + Video)",
            provider: .gemini,
            supportsVision: true,
            isDefault: false,
            notes: "Real-time bidirectional WebSocket audio + screen streaming via Gemini Live API."
        ),
        ModelDescriptor(
            id: "gemini-3.1-flash-lite",
            displayName: "Gemini 3.1 Flash Lite (Ultra-Fast Vision)",
            provider: .gemini,
            supportsVision: true,
            isDefault: false,
            notes: "Sub-second Gemini lightweight vision model."
        ),
        ModelDescriptor(
            id: "gemini-2.5-flash",
            displayName: "Gemini 2.5 Flash (Vision)",
            provider: .gemini,
            supportsVision: true,
            isDefault: true,
            notes: "Fast Google Gemini multimodal model."
        ),
        ModelDescriptor(
            id: "gemini-2.5-pro",
            displayName: "Gemini 2.5 Pro (Vision)",
            provider: .gemini,
            supportsVision: true,
            isDefault: false,
            notes: "High-accuracy Gemini multimodal model."
        ),

        // Kimi (Moonshot AI)
        ModelDescriptor(
            id: "kimi-k2.5",
            displayName: "Kimi K2.5 (Multimodal Vision)",
            provider: .kimi,
            supportsVision: true,
            isDefault: true,
            notes: "Moonshot AI native multimodal model with visual GUI grounding."
        ),
        ModelDescriptor(
            id: "kimi-k3",
            displayName: "Kimi K3 (Flagship)",
            provider: .kimi,
            supportsVision: true,
            isDefault: false,
            notes: "High-capacity Moonshot AI frontier model."
        ),
        ModelDescriptor(
            id: "kimi-latest",
            displayName: "Kimi Latest (Auto)",
            provider: .kimi,
            supportsVision: true,
            isDefault: false,
            notes: "Automatically resolves to the latest Moonshot AI vision model."
        ),

        // FreeLLMAPI (:31415 router & free pools)
        ModelDescriptor(
            id: "auto:free-first",
            displayName: "FreeLLMAPI Auto (Free First Pool)",
            provider: .freellmapi,
            supportsVision: true,
            isDefault: true,
            notes: "Tries zero-cost upstream models first via 127.0.0.1:31415."
        ),
        ModelDescriptor(
            id: "auto:free-only",
            displayName: "FreeLLMAPI Free-Only ($0 Strict)",
            provider: .freellmapi,
            supportsVision: true,
            isDefault: false,
            notes: "Strict $0 free upstream pool via 127.0.0.1:31415."
        ),
        ModelDescriptor(
            id: "auto:coding",
            displayName: "FreeLLMAPI Auto Coding Pool",
            provider: .freellmapi,
            supportsVision: true,
            isDefault: false,
            notes: "Routes technical and coding desktop workflows via :31415."
        ),
        ModelDescriptor(
            id: "auto:local",
            displayName: "FreeLLMAPI Local Pool",
            provider: .freellmapi,
            supportsVision: true,
            isDefault: false,
            notes: "Routes exclusively to local LAN/Ollama workers via :31415."
        ),
        ModelDescriptor(
            id: "kimi-subscription-k3-256k",
            displayName: "Kimi Subscription K3 256K (:31415)",
            provider: .freellmapi,
            supportsVision: true,
            isDefault: false,
            notes: "Kimi K3 256K via FreeLLMAPI subscription bridge."
        ),
        ModelDescriptor(
            id: "kimi-subscription-k3",
            displayName: "Kimi Subscription K3 (:31415)",
            provider: .freellmapi,
            supportsVision: true,
            isDefault: false,
            notes: "Kimi K3 via FreeLLMAPI subscription bridge."
        ),
        ModelDescriptor(
            id: "kimi-subscription-kimi-for-coding",
            displayName: "Kimi Subscription For Coding (:31415)",
            provider: .freellmapi,
            supportsVision: true,
            isDefault: false,
            notes: "Kimi Coding via FreeLLMAPI subscription bridge."
        ),
        ModelDescriptor(
            id: "z.ai-subscription-glm-5.3",
            displayName: "Z.ai GLM 5.3 (:31415)",
            provider: .freellmapi,
            supportsVision: true,
            isDefault: false,
            notes: "GLM 5.3 routed via FreeLLMAPI."
        ),
        ModelDescriptor(
            id: "z.ai-subscription-glm-5.3-flash",
            displayName: "Z.ai GLM 5.3 Flash (:31415)",
            provider: .freellmapi,
            supportsVision: true,
            isDefault: false,
            notes: "Fast GLM 5.3 Flash routed via FreeLLMAPI."
        ),
        ModelDescriptor(
            id: "codex-subscription-gpt-5.4",
            displayName: "Codex Subscription GPT-5.4 (:31415)",
            provider: .freellmapi,
            supportsVision: true,
            isDefault: false,
            notes: "OpenAI Codex subscription routed via FreeLLMAPI."
        ),
        ModelDescriptor(
            id: "kimi-subscription-kimi-for-coding-highspeed",
            displayName: "Kimi Subscription Highspeed (:31415)",
            provider: .freellmapi,
            supportsVision: true,
            isDefault: false,
            notes: "High-speed Kimi subscription routed via FreeLLMAPI."
        ),
        ModelDescriptor(
            id: "gemma-4-31b-heretic",
            displayName: "Gemma 4 31B Heretic Abliterated (:31415)",
            provider: .freellmapi,
            supportsVision: true,
            isDefault: false,
            notes: "Abliterated/heretic model routed via FreeLLMAPI."
        ),
        ModelDescriptor(
            id: "gemma-4-e4b-uncensored-aggressive",
            displayName: "Gemma 4 E4B Uncensored (:31415)",
            provider: .freellmapi,
            supportsVision: true,
            isDefault: false,
            notes: "Uncensored local/routed model via FreeLLMAPI."
        ),

        // OpenUncensored (Abliterated)
        ModelDescriptor(
            id: "deepseek-v4.1-flash-1214-uncensored",
            displayName: "DeepSeek V4.1 Flash Uncensored (OpenUncensored)",
            provider: .openuncensored,
            supportsVision: true,
            isDefault: true,
            notes: "Top-ranked abliterated multimodal model on api.openuncensored.com."
        ),
        ModelDescriptor(
            id: "kimi-k3.1-pro-uncensored",
            displayName: "Kimi K3.1 Pro Uncensored (OpenUncensored)",
            provider: .openuncensored,
            supportsVision: true,
            isDefault: false,
            notes: "Kimi K3.1 Pro abliterated model via OpenUncensored."
        ),
        ModelDescriptor(
            id: "abliterated-large-flash",
            displayName: "Abliterated Large Flash (Vision)",
            provider: .openuncensored,
            supportsVision: true,
            isDefault: false,
            notes: "Fast abliterated vision model via OpenUncensored."
        ),
        ModelDescriptor(
            id: "abliterated-model",
            displayName: "Abliterated Model (Vision)",
            provider: .openuncensored,
            supportsVision: true,
            isDefault: false,
            notes: "General abliterated vision model via OpenUncensored."
        ),
        ModelDescriptor(
            id: "glm-5.3-flash-uncensored",
            displayName: "GLM 5.3 Flash Uncensored (OpenUncensored)",
            provider: .openuncensored,
            supportsVision: true,
            isDefault: false,
            notes: "Fast GLM 5.3 Flash abliterated model via OpenUncensored."
        ),

        // Venice AI (Uncensored / Abliterated)
        ModelDescriptor(
            id: "deepseek-v4-1-flash-uncensored",
            displayName: "DeepSeek V4.1 Flash Uncensored (Venice)",
            provider: .venice,
            supportsVision: true,
            isDefault: true,
            notes: "Fast vision-capable uncensored DeepSeek V4.1 Flash via Venice AI."
        ),
        ModelDescriptor(
            id: "venice-uncensored-1-2",
            displayName: "Venice Uncensored 1.2 (Vision)",
            provider: .venice,
            supportsVision: true,
            isDefault: false,
            notes: "Venice native uncensored vision model."
        ),
        ModelDescriptor(
            id: "abliteration-abliterated-model-large-flash-v2",
            displayName: "Abliterated Large Flash v2 (Venice Vision)",
            provider: .venice,
            supportsVision: true,
            isDefault: false,
            notes: "Fast abliterated vision model via Venice AI."
        ),
        ModelDescriptor(
            id: "glm-5-3-flash-uncensored",
            displayName: "GLM 5.3 Flash Uncensored (Venice Vision)",
            provider: .venice,
            supportsVision: true,
            isDefault: false,
            notes: "GLM 5.3 Flash uncensored vision model via Venice AI."
        ),
        ModelDescriptor(
            id: "obliteratus-kimi-k3-1-pro",
            displayName: "Obliteratus Kimi K3.1 Pro (Venice)",
            provider: .venice,
            supportsVision: true,
            isDefault: false,
            notes: "Abliterated Kimi K3.1 Pro via Venice AI."
        ),

        // OpenRouter
        ModelDescriptor(
            id: "deepseek/deepseek-chat",
            displayName: "DeepSeek Chat via OpenRouter",
            provider: .openrouter,
            supportsVision: false,
            isDefault: false,
            notes: "DeepSeek Chat routed via OpenRouter."
        ),
        ModelDescriptor(
            id: "openrouter/auto",
            displayName: "OpenRouter Auto Router",
            provider: .openrouter,
            supportsVision: true,
            isDefault: true,
            notes: "OpenRouter automatic model routing."
        ),
        ModelDescriptor(
            id: "anthropic/claude-sonnet-5.5",
            displayName: "Claude Sonnet 5.5 via OpenRouter",
            provider: .openrouter,
            supportsVision: true,
            isDefault: false,
            notes: "Anthropic Sonnet 5.5 via OpenRouter."
        ),
        ModelDescriptor(
            id: "openai/gpt-6-luna",
            displayName: "GPT-6 Luna via OpenRouter",
            provider: .openrouter,
            supportsVision: true,
            isDefault: false,
            notes: "OpenAI GPT-6 Luna via OpenRouter."
        ),
        ModelDescriptor(
            id: "moonshotai/kimi-k2.5",
            displayName: "Kimi K2.5 via OpenRouter",
            provider: .openrouter,
            supportsVision: true,
            isDefault: false,
            notes: "Moonshot Kimi K2.5 via OpenRouter."
        ),
        ModelDescriptor(
            id: "anthropic/claude-sonnet-4-6",
            displayName: "Claude Sonnet 4.6 via OpenRouter",
            provider: .openrouter,
            supportsVision: true,
            isDefault: false,
            notes: "Anthropic Sonnet via OpenRouter."
        ),

        // ChatGPT (Codex CLI) & Claude Code CLI (Zero-Key Subscription Runners)
        ModelDescriptor(
            id: "gpt-6-luna",
            displayName: "GPT-6 Luna via Codex CLI (Zero Key)",
            provider: .chatgptCLI,
            supportsVision: true,
            isDefault: true,
            notes: "Uses your local signed-in `codex` subscription (`codex login`)."
        ),
        ModelDescriptor(
            id: "gpt-6.1-terra",
            displayName: "GPT-6.1 Terra via Codex CLI (Zero Key)",
            provider: .chatgptCLI,
            supportsVision: true,
            isDefault: false,
            notes: "Frontier vision reasoning via local Codex CLI."
        ),
        ModelDescriptor(
            id: "gpt-5.4",
            displayName: "GPT-5.4 via Codex CLI (Zero Key)",
            provider: .chatgptCLI,
            supportsVision: true,
            isDefault: false,
            notes: "Uses your local signed-in `codex` CLI."
        ),
        ModelDescriptor(
            id: "sonnet",
            displayName: "Claude Sonnet via Claude Code CLI (Zero Key)",
            provider: .claudeCodeCLI,
            supportsVision: true,
            isDefault: true,
            notes: "Uses your local signed-in `claude` subscription in locked-down no-tool mode."
        ),
        ModelDescriptor(
            id: "haiku",
            displayName: "Claude Haiku via Claude Code CLI (Zero Key)",
            provider: .claudeCodeCLI,
            supportsVision: true,
            isDefault: false,
            notes: "Lowest-latency Claude Code CLI alias."
        ),
        ModelDescriptor(
            id: "opus",
            displayName: "Claude Opus via Claude Code CLI (Zero Key)",
            provider: .claudeCodeCLI,
            supportsVision: true,
            isDefault: false,
            notes: "Flagship reasoning via local Claude Code CLI."
        ),

        // Custom & Demo
        ModelDescriptor(
            id: "gpt-4o",
            displayName: "Custom Vision Model",
            provider: .custom,
            supportsVision: true,
            isDefault: true,
            notes: "Specify any OpenAI-compatible vision model ID."
        ),
        ModelDescriptor(
            id: "demo-scripted",
            displayName: "Demo Scripted (Offline)",
            provider: .demo,
            supportsVision: true,
            isDefault: true,
            notes: "Zero-key scripted model for safe dry-run onboarding and testing."
        ),
    ]

    /// Returns models for `provider`. Non-vision models (such as `deepseek-v4-pro` and
    /// `deepseek-reasoner`) are hidden by default unless `includeNonVision` is true.
    public static func models(
        for provider: ProviderKind,
        includeNonVision: Bool = false,
        discoveredOllamaModels: [OllamaModelInfo] = [],
        discoveredFreeLLMModels: [String] = [],
        discoveredLMStudioModels: [String] = []
    ) -> [ModelDescriptor] {
        var list = allBuiltIn.filter { $0.provider == provider }

        if provider == .lmstudio && !discoveredLMStudioModels.isEmpty {
            let existingIDs = Set(list.map(\.id))
            for modelID in discoveredLMStudioModels where !existingIDs.contains(modelID) {
                list.append(
                    ModelDescriptor(
                        id: modelID,
                        displayName: "\(modelID) (LM Studio Live)",
                        provider: .lmstudio,
                        supportsVision: isLikelyVisionModel(name: modelID) || includeNonVision,
                        isDefault: list.isEmpty,
                        notes: "Auto-discovered from local LM Studio (127.0.0.1:1234)."
                    )
                )
            }
        }

        if provider == .ollama && !discoveredOllamaModels.isEmpty {
            let existingIDs = Set(list.map(\.id))
            for item in discoveredOllamaModels where !existingIDs.contains(item.name) {
                list.append(
                    ModelDescriptor(
                        id: item.name,
                        displayName: "\(item.name) (Installed)",
                        provider: .ollama,
                        supportsVision: item.supportsVision,
                        isDefault: false,
                        notes: "Auto-discovered from local Ollama."
                    )
                )
            }
        }

        if provider == .freellmapi && !discoveredFreeLLMModels.isEmpty {
            let existingIDs = Set(list.map(\.id))
            for modelID in discoveredFreeLLMModels where !existingIDs.contains(modelID) {
                list.append(
                    ModelDescriptor(
                        id: modelID,
                        displayName: "\(modelID) (:31415 Live)",
                        provider: .freellmapi,
                        supportsVision: isLikelyVisionModel(name: modelID) || modelID.hasPrefix("auto:"),
                        isDefault: false,
                        notes: "Auto-discovered from FreeLLMAPI (127.0.0.1:31415)."
                    )
                )
            }
        }

        if includeNonVision {
            return list
        }
        return list.filter(\.supportsVision)
    }

    public static func isLikelyVisionModel(name: String) -> Bool {
        let lower = name.lowercased()
        if lower == "openrouter/auto" { return true }
        let markers = [
            "-vl", "vl:", "vision", "llava", "minicpm-v", "pixtral", "moondream",
            "gemma3", "flash", "gpt-4o", "gpt-5", "gpt-6", "luna", "terra", "astra",
            "claude", "sonnet", "opus", "haiku", "gemini", "kimi", "glm-5", "auto:",
            "uncensored", "abliterat", "heretic", "obliterat", "codex-subscription",
        ]
        if lower.contains("reasoner") || lower.contains("v4-pro") || lower.contains("embed") {
            return false
        }
        return markers.contains { lower.contains($0) }
    }
}

public enum InteractionMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case act
    case guide

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .act: "Act"
        case .guide: "Guide"
        }
    }

    public var summary: String {
        switch self {
        case .act: "Zeus clicks and types for you"
        case .guide: "Zeus only shows you where to click"
        }
    }
}

public enum AnnotationStyle: String, CaseIterable, Codable, Sendable {
    case circle
    case ellipse
    case box
    case highlight
    case arrow
    case line
    case callout
    case label
    case text
    case step
    case card
    case stroke
    case pen
    case marker
}

public struct AnnotationOptions: Codable, Sendable, Equatable {
    public var annotationID: String?
    public var keep: Bool
    public var iconName: String?
    public var lineWidth: Double?
    public var straight: Bool

    public init(
        annotationID: String? = nil,
        keep: Bool = false,
        iconName: String? = nil,
        lineWidth: Double? = nil,
        straight: Bool = false
    ) {
        self.annotationID = annotationID
        self.keep = keep
        self.iconName = iconName
        self.lineWidth = lineWidth
        self.straight = straight
    }
}

public struct ScreenAnnotation: Codable, Sendable, Equatable, Identifiable {
    public static func normalizeID(_ raw: String) -> String {
        let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "@"))
        return raw.trimmingCharacters(in: trimSet)
    }

    public static func normalizeOptionalID(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let normalized = normalizeID(raw)
        return normalized.isEmpty ? nil : normalized
    }

    public let id: String
    public let style: AnnotationStyle
    public let logicalX: Double
    public let logicalY: Double
    public let endLogicalX: Double?
    public let endLogicalY: Double?
    public let points: [[Double]]?
    public let stepNumber: Int?
    public let width: Double
    public let height: Double
    public let label: String
    public let colorHex: String
    public let ttlSeconds: Double
    public let annotationID: String?
    public let keep: Bool
    public let iconName: String?
    public let lineWidth: Double?
    public let straight: Bool

    public init(
        id: String = UUID().uuidString,
        style: AnnotationStyle,
        logicalX: Double,
        logicalY: Double,
        endLogicalX: Double? = nil,
        endLogicalY: Double? = nil,
        points: [[Double]]? = nil,
        stepNumber: Int? = nil,
        width: Double = 140,
        height: Double = 48,
        label: String,
        colorHex: String = "#F5B82E",
        ttlSeconds: Double = 20.0,
        annotationID: String? = nil,
        keep: Bool = false,
        iconName: String? = nil,
        lineWidth: Double? = nil,
        straight: Bool = false
    ) {
        self.id = id
        self.style = style
        self.logicalX = logicalX
        self.logicalY = logicalY
        self.endLogicalX = endLogicalX
        self.endLogicalY = endLogicalY
        self.points = points
        self.stepNumber = stepNumber
        self.width = width
        self.height = height
        self.label = label
        self.colorHex = colorHex
        self.ttlSeconds = ttlSeconds
        self.annotationID = Self.normalizeOptionalID(annotationID)
        self.keep = keep
        self.iconName = iconName
        self.lineWidth = lineWidth
        self.straight = straight
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        style = try c.decode(AnnotationStyle.self, forKey: .style)
        logicalX = try c.decode(Double.self, forKey: .logicalX)
        logicalY = try c.decode(Double.self, forKey: .logicalY)
        endLogicalX = try c.decodeIfPresent(Double.self, forKey: .endLogicalX)
        endLogicalY = try c.decodeIfPresent(Double.self, forKey: .endLogicalY)
        points = try c.decodeIfPresent([[Double]].self, forKey: .points)
        stepNumber = try c.decodeIfPresent(Int.self, forKey: .stepNumber)
        width = try c.decodeIfPresent(Double.self, forKey: .width) ?? 140
        height = try c.decodeIfPresent(Double.self, forKey: .height) ?? 48
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        colorHex = try c.decodeIfPresent(String.self, forKey: .colorHex) ?? "#F5B82E"
        ttlSeconds = try c.decodeIfPresent(Double.self, forKey: .ttlSeconds) ?? 20.0
        annotationID = Self.normalizeOptionalID(try c.decodeIfPresent(String.self, forKey: .annotationID))
        keep = try c.decodeIfPresent(Bool.self, forKey: .keep) ?? false
        iconName = try c.decodeIfPresent(String.self, forKey: .iconName)
        lineWidth = try c.decodeIfPresent(Double.self, forKey: .lineWidth)
        straight = try c.decodeIfPresent(Bool.self, forKey: .straight) ?? false
    }
}

public struct DisplayGeometry: Codable, Sendable, Equatable {
    public let displayID: UInt32
    public let logicalOriginX: Double
    public let logicalOriginY: Double
    public let logicalWidth: Double
    public let logicalHeight: Double
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let backingScaleFactor: Double
    public let imageWidth: Int
    public let imageHeight: Int

    public init(
        displayID: UInt32 = 1,
        logicalOriginX: Double = 0,
        logicalOriginY: Double = 0,
        logicalWidth: Double,
        logicalHeight: Double,
        pixelWidth: Int? = nil,
        pixelHeight: Int? = nil,
        backingScaleFactor: Double = 2.0,
        imageWidth: Int? = nil,
        imageHeight: Int? = nil
    ) {
        self.displayID = displayID
        self.logicalOriginX = logicalOriginX
        self.logicalOriginY = logicalOriginY
        self.logicalWidth = logicalWidth
        self.logicalHeight = logicalHeight
        let resolvedPixelW = pixelWidth ?? Int((logicalWidth * backingScaleFactor).rounded())
        let resolvedPixelH = pixelHeight ?? Int((logicalHeight * backingScaleFactor).rounded())
        self.pixelWidth = resolvedPixelW
        self.pixelHeight = resolvedPixelH
        self.backingScaleFactor = backingScaleFactor
        self.imageWidth = imageWidth ?? resolvedPixelW
        self.imageHeight = imageHeight ?? resolvedPixelH
    }

    public func withImageSize(width: Int, height: Int) -> DisplayGeometry {
        DisplayGeometry(
            displayID: displayID,
            logicalOriginX: logicalOriginX,
            logicalOriginY: logicalOriginY,
            logicalWidth: logicalWidth,
            logicalHeight: logicalHeight,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            backingScaleFactor: backingScaleFactor,
            imageWidth: width,
            imageHeight: height
        )
    }
}

public enum CoordinateUnit: String, Codable, Sendable, Equatable {
    case auto
    case grid1000
    case unit01
    case pixels
}

public struct PointSpec: Codable, Sendable, Equatable {
    public let x: Double
    public let y: Double
    public let unit: CoordinateUnit
    /// What the planner sees there, such as the text of a button.
    public let name: String?

    public init(x: Double, y: Double, unit: CoordinateUnit = .auto, name: String? = nil) {
        self.x = x
        self.y = y
        self.unit = unit
        self.name = name
    }
}

public struct Box2D: Codable, Sendable, Equatable {
    public let ymin: Double
    public let xmin: Double
    public let ymax: Double
    public let xmax: Double
    public let unit: CoordinateUnit

    public init(ymin: Double, xmin: Double, ymax: Double, xmax: Double, unit: CoordinateUnit = .auto) {
        self.ymin = ymin
        self.xmin = xmin
        self.ymax = ymax
        self.xmax = xmax
        self.unit = unit
    }
}

public enum ActionTarget: Codable, Sendable, Equatable {
    case point(PointSpec)
    case box(Box2D)
    case query(String)
    case elementID(Int)

    public var queryText: String? {
        if case let .query(value) = self { return value }
        return nil
    }

    /// The same target with what is there; other kinds of target already say it.
    public func named(_ name: String?) -> ActionTarget {
        guard case let .point(p) = self, let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return self }
        return .point(PointSpec(x: p.x, y: p.y, unit: p.unit, name: String(name.prefix(80))))
    }

    public var displaySummary: String {
        switch self {
        case let .point(p):
            "(\(formatCoord(p.x)), \(formatCoord(p.y)))" + (p.name.map { " \"\($0)\"" } ?? "")
        case let .box(b):
            "box[\(formatCoord(b.xmin)), \(formatCoord(b.ymin)), \(formatCoord(b.xmax)), \(formatCoord(b.ymax))]"
        case let .query(q):
            "\"\(q)\""
        case let .elementID(id):
            "#\(id)"
        }
    }

    private func formatCoord(_ v: Double) -> String {
        if v.rounded() == v {
            return wholeNumberSummary(v)
        }
        return String(format: "%.3f", v)
    }
}

/// Renders a number without its fraction for action summaries. `Int(_:)` traps on NaN, infinity
/// and anything outside `Int`'s range, and building a log line must never end the process.
private func wholeNumberSummary(_ value: Double) -> String {
    guard value.isFinite else { return "\(value)" }
    let truncated = value.rounded(.towardZero)
    if let exact = Int(exactly: truncated) {
        return String(exact)
    }
    return "\(truncated)"
}

public enum MouseButton: String, Codable, Sendable, Equatable {
    case left
    case right
}

public enum DesktopAction: Codable, Sendable, Equatable {
    case click(target: ActionTarget, button: MouseButton, clicks: Int)
    case doubleClick(target: ActionTarget)
    case tripleClick(target: ActionTarget)
    case rightClick(target: ActionTarget)
    case move(target: ActionTarget)
    case holdMouse(button: MouseButton)
    case releaseMouse(button: MouseButton)
    case drag(from: ActionTarget, to: ActionTarget)
    case drawPath(points: [PointSpec])
    case drawArc(center: PointSpec, radius: Double, startDeg: Double, endDeg: Double)
    case typeText(text: String, submit: Bool)
    case hotkey(keys: [String])
    case scroll(target: ActionTarget?, deltaX: Double, deltaY: Double)
    case glideScroll(direction: String, speed: String)
    case openNotificationCenter
    case openApp(name: String)
    /// A command of the front app's menu bar, such as "File > Export".
    case menu(path: String)
    /// A step inside a web page, done by the browser itself.
    case page(PageCommand)
    /// A step that macOS or a file itself carries out, without a window.
    case mac(NativeCommand)
    /// A first-class tool/app orchestration step (shell, T3 Code, MCP, Shortcut, AppleScript).
    case orchestrate(OrchestrateCommand)
    case openURL(url: String)
    case spotlight(query: String)
    case paste(text: String)
    case releaseAll
    case confirmPause(target: ActionTarget?, milliseconds: Int)
    case hangup
    case ink(command: InkCommand)
    case wait(seconds: Double)
    case inspect(reason: String)
    case zoomInspect(box: Box2D, reason: String)
    case say(text: String)
    case annotate(
        target: ActionTarget,
        style: AnnotationStyle,
        label: String,
        durationSeconds: Double?,
        toTarget: ActionTarget?,
        colorHex: String?,
        stepNumber: Int?,
        points: [PointSpec]?,
        options: AnnotationOptions?
    )
    case eraseAnnotation(id: String)
    case clearAnnotations
    case done(summary: String)
    case askUser(question: String)

    public static func annotate(
        target: ActionTarget,
        style: AnnotationStyle,
        label: String,
        durationSeconds: Double?,
        toTarget: ActionTarget? = nil,
        colorHex: String? = nil,
        stepNumber: Int? = nil,
        points: [PointSpec]? = nil
    ) -> DesktopAction {
        .annotate(
            target: target,
            style: style,
            label: label,
            durationSeconds: durationSeconds,
            toTarget: toTarget,
            colorHex: colorHex,
            stepNumber: stepNumber,
            points: points,
            options: nil
        )
    }

    public var isMutating: Bool {
        switch self {
        case .wait, .inspect, .zoomInspect, .say, .annotate, .eraseAnnotation, .clearAnnotations, .done, .askUser:
            false
        case .confirmPause, .hangup, .ink:
            false
        case .click, .doubleClick, .tripleClick, .rightClick, .move, .holdMouse, .releaseMouse, .drag, .drawPath, .drawArc, .typeText, .hotkey, .scroll, .openApp, .menu, .openURL, .spotlight, .paste, .releaseAll, .openNotificationCenter:
            true
        case let .glideScroll(_, speed):
            speed.lowercased() != "stop"
        case let .page(command):
            command.operation != .use
        case let .mac(command):
            command.operation.changesSomething
        case .orchestrate:
            true
        }
    }

    public var toolName: String {
        switch self {
        case .click: "click"
        case .doubleClick: "double_click"
        case .tripleClick: "triple_click"
        case .rightClick: "right_click"
        case .move: "move"
        case .holdMouse: "hold_mouse"
        case .releaseMouse: "release_mouse"
        case .drag: "drag"
        case .drawPath: "draw_path"
        case .drawArc: "draw_arc"
        case .typeText: "type_text"
        case .hotkey: "hotkey"
        case .scroll: "scroll"
        case .glideScroll: "glide_scroll"
        case .openNotificationCenter: "open_notification_center"
        case .openApp: "open_app"
        case .menu: "menu"
        case .page: "page"
        case .mac: "mac"
        case .orchestrate: "orchestrate"
        case .openURL: "open_url"
        case .spotlight: "spotlight"
        case .paste: "paste"
        case .releaseAll: "release"
        case .confirmPause: "confirm"
        case .hangup: "hangup"
        case .ink: "ink"
        case .wait: "wait"
        case .inspect: "inspect"
        case .zoomInspect: "zoom_inspect"
        case .say: "say"
        case .annotate: "annotate"
        case .eraseAnnotation: "erase_annotation"
        case .clearAnnotations: "clear_annotations"
        case .done: "done"
        case .askUser: "ask_user"
        }
    }

    public var primaryTarget: ActionTarget? {
        switch self {
        case let .click(target, _, _),
             let .doubleClick(target),
             let .tripleClick(target),
             let .rightClick(target),
             let .move(target),
             let .annotate(target, _, _, _, _, _, _, _, _):
            target
        case let .drag(from, _):
            from
        case let .drawPath(points):
            points.first.map { .point($0) }
        case let .drawArc(center, _, _, _):
            .point(center)
        case let .scroll(target, _, _):
            target
        case let .confirmPause(target, _):
            target
        default:
            nil
        }
    }

    public var summary: String {
        switch self {
        case let .click(target, button, clicks):
            let prefix = clicks > 1 ? "\(clicks)x \(button.rawValue)-click" : (button == .right ? "right-click" : "click")
            return "\(prefix) \(target.displaySummary)"
        case let .doubleClick(target):
            return "double-click \(target.displaySummary)"
        case let .tripleClick(target):
            return "triple-click \(target.displaySummary)"
        case let .rightClick(target):
            return "right-click \(target.displaySummary)"
        case let .move(target):
            return "move to \(target.displaySummary)"
        case let .holdMouse(button):
            return "hold \(button.rawValue) mouse"
        case let .releaseMouse(button):
            return "release \(button.rawValue) mouse"
        case let .drag(from, to):
            return "drag \(from.displaySummary) → \(to.displaySummary)"
        case let .drawPath(points):
            return "draw path (\(points.count) pts)"
        case let .drawArc(center, radius, startDeg, endDeg):
            let isCircle = abs(endDeg - startDeg) >= 359.5
            let kind = isCircle
                ? "circle"
                : "arc \(wholeNumberSummary(startDeg.rounded()))°..\(wholeNumberSummary(endDeg.rounded()))°"
            return "draw \(kind) @\(ActionTarget.point(center).displaySummary) r=\(wholeNumberSummary(radius.rounded()))"
        case let .typeText(text, submit):
            let clipped = text.count > 160 ? String(text.prefix(160)) + "…" : text
            return "type \"\(clipped)\"\(submit ? " + Enter" : "")"
        case let .hotkey(keys):
            return "hotkey \(keys.joined(separator: "+"))"
        case let .scroll(_, dx, dy):
            return "scroll (dx: \(wholeNumberSummary(dx)), dy: \(wholeNumberSummary(dy)))"
        case let .glideScroll(direction, speed):
            return speed.lowercased() == "stop" ? "stop scrolling" : "glide scroll \(direction) (\(speed))"
        case .openNotificationCenter:
            return "open Notification Center"
        case let .openApp(name):
            return "open app \"\(name)\""
        case let .menu(path):
            return "menu \"\(path)\""
        case let .page(command):
            return command.summary
        case let .mac(command):
            return command.summary
        case let .orchestrate(command):
            return command.summary
        case let .openURL(url):
            return "open URL \"\(url)\""
        case let .spotlight(query):
            return "spotlight \"\(query)\""
        case let .paste(text):
            let clipped = text.count > 160 ? String(text.prefix(160)) + "…" : text
            return "paste \"\(clipped)\""
        case .releaseAll:
            return "release all keys and buttons"
        case let .confirmPause(target, milliseconds):
            let where_ = target.map { " at \($0.displaySummary)" } ?? ""
            return "confirm \(milliseconds)ms\(where_)"
        case .hangup:
            return "hang up voice session"
        case let .ink(command):
            return command.summary
        case let .wait(seconds):
            return String(format: "wait %.1fs", seconds)
        case let .inspect(reason):
            return "inspect (\(reason))"
        case let .zoomInspect(box, reason):
            let corners = [box.xmin, box.ymin, box.xmax, box.ymax].map(wholeNumberSummary)
            return "zoom inspect [\(corners[0]),\(corners[1])→\(corners[2]),\(corners[3])]: \(reason)"
        case let .say(text):
            return "say \"\(text)\""
        case let .annotate(target, style, label, _, toTarget, _, stepNumber, _, options):
            let stepTag = stepNumber.map { "#\($0) " } ?? ""
            let idTag = options?.annotationID.map { "@\($0) " } ?? ""
            let endTag = toTarget.map { " → \($0.displaySummary)" } ?? ""
            return "annotate[\(style.rawValue)] \(idTag)\(stepTag)\(target.displaySummary)\(endTag): \"\(label)\""
        case let .eraseAnnotation(id):
            return "erase annotation @\(id)"
        case .clearAnnotations:
            return "clear annotations"
        case let .done(summary):
            return "done: \(summary)"
        case let .askUser(question):
            return "ask user: \(question)"
        }
    }
}

public enum ReviewMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case safe
    case always
    case never
    case dryRun = "dry-run"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .safe: "Before deleting, closing or sending"
        case .always: "Before every step"
        case .never: "Never"
        case .dryRun: "Only show, never act"
        }
    }
}

public enum RiskLevel: String, Codable, Sendable, Equatable {
    case low
    case elevated
    case destructive
}

public enum SafetyVerdict: Sendable, Equatable {
    case allow
    case confirm(reason: String)
    case dryRunPreview(reason: String)
    case block(reason: String)
}

public struct WindowContextSnapshot: Codable, Sendable, Equatable {
    public let frontmostAppName: String
    public let frontmostBundleID: String
    public let windowTitle: String
    public let focusedRole: String
    public let isSecureTextFieldFocused: Bool
    public let focusedValuePreview: String
    /// Stands for a line break in `focusedValuePreview`.
    public static let previewLineBreak = " ↵ "
    public let focusedElementLabel: String
    public let frontmostPID: Int32
    public let windowNumber: UInt32

    public init(
        frontmostAppName: String = "",
        frontmostBundleID: String = "",
        windowTitle: String = "",
        focusedRole: String = "",
        isSecureTextFieldFocused: Bool = false,
        focusedValuePreview: String = "",
        focusedElementLabel: String = "",
        frontmostPID: Int32 = 0,
        windowNumber: UInt32 = 0
    ) {
        self.frontmostAppName = frontmostAppName
        self.frontmostBundleID = frontmostBundleID
        self.windowTitle = windowTitle
        self.focusedRole = focusedRole
        self.isSecureTextFieldFocused = isSecureTextFieldFocused
        self.focusedValuePreview = focusedValuePreview
        self.focusedElementLabel = focusedElementLabel
        self.frontmostPID = frontmostPID
        self.windowNumber = windowNumber
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        frontmostAppName = try container.decodeIfPresent(String.self, forKey: .frontmostAppName) ?? ""
        frontmostBundleID = try container.decodeIfPresent(String.self, forKey: .frontmostBundleID) ?? ""
        windowTitle = try container.decodeIfPresent(String.self, forKey: .windowTitle) ?? ""
        focusedRole = try container.decodeIfPresent(String.self, forKey: .focusedRole) ?? ""
        isSecureTextFieldFocused = try container.decodeIfPresent(Bool.self, forKey: .isSecureTextFieldFocused) ?? false
        focusedValuePreview = try container.decodeIfPresent(String.self, forKey: .focusedValuePreview) ?? ""
        focusedElementLabel = try container.decodeIfPresent(String.self, forKey: .focusedElementLabel) ?? ""
        frontmostPID = try container.decodeIfPresent(Int32.self, forKey: .frontmostPID) ?? 0
        windowNumber = try container.decodeIfPresent(UInt32.self, forKey: .windowNumber) ?? 0
    }
}

public struct UIElementSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: Int { elementID }
    public let elementID: Int
    public let role: String
    public let title: String
    public let label: String
    public let value: String
    public let frameX: Double
    public let frameY: Double
    public let frameWidth: Double
    public let frameHeight: Double
    public let normalizedCenterX: Double
    public let normalizedCenterY: Double
    /// On the page, but scrolled out of the window.
    public let isOutOfView: Bool?

    public init(
        elementID: Int,
        role: String,
        title: String,
        label: String = "",
        value: String = "",
        frameX: Double,
        frameY: Double,
        frameWidth: Double,
        frameHeight: Double,
        normalizedCenterX: Double,
        normalizedCenterY: Double,
        isOutOfView: Bool? = nil
    ) {
        self.elementID = elementID
        self.role = role
        self.title = title
        self.label = label
        self.value = value
        self.frameX = frameX
        self.frameY = frameY
        self.frameWidth = frameWidth
        self.frameHeight = frameHeight
        self.normalizedCenterX = normalizedCenterX
        self.normalizedCenterY = normalizedCenterY
        self.isOutOfView = isOutOfView
    }

    /// The same control, marked as scrolled away.
    public var outOfView: UIElementSummary {
        UIElementSummary(elementID: elementID, role: role, title: title, label: label, value: value, frameX: frameX, frameY: frameY, frameWidth: frameWidth,
                         frameHeight: frameHeight, normalizedCenterX: normalizedCenterX, normalizedCenterY: normalizedCenterY, isOutOfView: true)
    }

    public var logicalCenterX: Double { frameX + frameWidth / 2.0 }
    public var logicalCenterY: Double { frameY + frameHeight / 2.0 }

    public var bestLabel: String {
        if !title.isEmpty { return title }
        if !label.isEmpty { return label }
        if !value.isEmpty { return value }
        return role
    }
}

public struct OCRTextItem: Codable, Sendable, Equatable {
    public let text: String
    public let confidence: Float
    public let logicalX: Double
    public let logicalY: Double
    public let logicalWidth: Double
    public let logicalHeight: Double
    public let normalizedCenterX: Double
    public let normalizedCenterY: Double

    public init(
        text: String,
        confidence: Float,
        logicalX: Double,
        logicalY: Double,
        logicalWidth: Double,
        logicalHeight: Double,
        normalizedCenterX: Double,
        normalizedCenterY: Double
    ) {
        self.text = text
        self.confidence = confidence
        self.logicalX = logicalX
        self.logicalY = logicalY
        self.logicalWidth = logicalWidth
        self.logicalHeight = logicalHeight
        self.normalizedCenterX = normalizedCenterX
        self.normalizedCenterY = normalizedCenterY
    }

    public var logicalCenterX: Double { logicalX + logicalWidth / 2.0 }
    public var logicalCenterY: Double { logicalY + logicalHeight / 2.0 }
}

public struct SavedWorkflow: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public var name: String
    public var prompt: String
    public var mode: InteractionMode
    public var reviewMode: ReviewMode?

    public init(
        id: String = UUID().uuidString,
        name: String,
        prompt: String,
        mode: InteractionMode = .act,
        reviewMode: ReviewMode? = nil
    ) {
        self.id = id
        self.name = name
        self.prompt = prompt
        self.mode = mode
        self.reviewMode = reviewMode
    }

    public static let defaults: [SavedWorkflow] = [
        SavedWorkflow(
            id: "guide-explain-screen",
            name: "Explain this screen",
            prompt: "Annotate the main interactive sections of the current window and briefly explain what I can do here.",
            mode: .guide,
            reviewMode: .dryRun
        ),
        SavedWorkflow(
            id: "guide-find-settings",
            name: "Point to Settings",
            prompt: "Find the settings or preferences button on screen and highlight it with an annotation.",
            mode: .guide,
            reviewMode: .dryRun
        ),
        SavedWorkflow(
            id: "act-summarize-error",
            name: "Inspect active error",
            prompt: "Inspect the current window for any visible error message and tell me how to fix it.",
            mode: .guide,
            reviewMode: .dryRun
        ),
    ]
}

public enum PermissionCheckState: String, Codable, Sendable, Equatable {
    case granted
    case denied
    case notDetermined
}

public struct PermissionStatus: Codable, Sendable, Equatable {
    public let screenRecording: PermissionCheckState
    public let accessibility: PermissionCheckState
    public let microphone: PermissionCheckState
    /// Skydive ships a Full Disk Access onboarding guide; ZEUS probes it the same way.
    public let fullDiskAccess: PermissionCheckState
    public let macOSVersion: String
    public let isMacOS27OrLater: Bool
    public let accessibilitySettingsLabel: String
    public let screenRecordingSettingsLabel: String
    public let microphoneSettingsLabel: String
    public let fullDiskAccessSettingsLabel: String

    public init(
        screenRecording: PermissionCheckState,
        accessibility: PermissionCheckState,
        microphone: PermissionCheckState,
        fullDiskAccess: PermissionCheckState = .notDetermined,
        macOSVersion: String,
        isMacOS27OrLater: Bool
    ) {
        self.screenRecording = screenRecording
        self.accessibility = accessibility
        self.microphone = microphone
        self.fullDiskAccess = fullDiskAccess
        self.macOSVersion = macOSVersion
        self.isMacOS27OrLater = isMacOS27OrLater
        self.accessibilitySettingsLabel = isMacOS27OrLater
            ? "System Settings → Privacy & Security → System & App Protection Override (Accessibility)"
            : "System Settings → Privacy & Security → Accessibility"
        self.screenRecordingSettingsLabel = "System Settings → Privacy & Security → Screen & System Audio Recording"
        self.microphoneSettingsLabel = "System Settings → Privacy & Security → Microphone"
        self.fullDiskAccessSettingsLabel = "System Settings → Privacy & Security → Full Disk Access"
    }

    private enum CodingKeys: String, CodingKey {
        case screenRecording, accessibility, microphone, fullDiskAccess
        case macOSVersion, isMacOS27OrLater
        case accessibilitySettingsLabel, screenRecordingSettingsLabel, microphoneSettingsLabel
        case fullDiskAccessSettingsLabel
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        screenRecording = try c.decode(PermissionCheckState.self, forKey: .screenRecording)
        accessibility = try c.decode(PermissionCheckState.self, forKey: .accessibility)
        microphone = try c.decode(PermissionCheckState.self, forKey: .microphone)
        fullDiskAccess = try c.decodeIfPresent(PermissionCheckState.self, forKey: .fullDiskAccess) ?? .notDetermined
        macOSVersion = try c.decodeIfPresent(String.self, forKey: .macOSVersion) ?? ""
        isMacOS27OrLater = try c.decodeIfPresent(Bool.self, forKey: .isMacOS27OrLater) ?? false
        accessibilitySettingsLabel = try c.decodeIfPresent(String.self, forKey: .accessibilitySettingsLabel)
            ?? "System Settings → Privacy & Security → Accessibility"
        screenRecordingSettingsLabel = try c.decodeIfPresent(String.self, forKey: .screenRecordingSettingsLabel)
            ?? "System Settings → Privacy & Security → Screen & System Audio Recording"
        microphoneSettingsLabel = try c.decodeIfPresent(String.self, forKey: .microphoneSettingsLabel)
            ?? "System Settings → Privacy & Security → Microphone"
        fullDiskAccessSettingsLabel = try c.decodeIfPresent(String.self, forKey: .fullDiskAccessSettingsLabel)
            ?? "System Settings → Privacy & Security → Full Disk Access"
    }
}

public struct OllamaModelInfo: Codable, Sendable, Equatable, Identifiable {
    public var id: String { name }
    public let name: String
    public let sizeBytes: Int64
    public let supportsVision: Bool

    public init(name: String, sizeBytes: Int64 = 0, supportsVision: Bool) {
        self.name = name
        self.sizeBytes = sizeBytes
        self.supportsVision = supportsVision
    }
}

public struct WhisperStatus: Codable, Sendable, Equatable {
    public let cliPath: String?
    public let modelPaths: [String]
    public let appleSpeechAvailable: Bool
    public let parakeetAvailable: Bool

    public init(
        cliPath: String?,
        modelPaths: [String],
        appleSpeechAvailable: Bool,
        parakeetAvailable: Bool = false
    ) {
        self.cliPath = cliPath
        self.modelPaths = modelPaths
        self.appleSpeechAvailable = appleSpeechAvailable
        self.parakeetAvailable = parakeetAvailable
    }

    private enum CodingKeys: String, CodingKey {
        case cliPath, modelPaths, appleSpeechAvailable, parakeetAvailable
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cliPath = try c.decodeIfPresent(String.self, forKey: .cliPath)
        modelPaths = try c.decodeIfPresent([String].self, forKey: .modelPaths) ?? []
        appleSpeechAvailable = try c.decodeIfPresent(Bool.self, forKey: .appleSpeechAvailable) ?? false
        parakeetAvailable = try c.decodeIfPresent(Bool.self, forKey: .parakeetAvailable) ?? false
    }

    public var isReady: Bool {
        parakeetAvailable || (cliPath != nil && !modelPaths.isEmpty) || appleSpeechAvailable
    }
}

public struct ReadinessReport: Codable, Sendable, Equatable {
    public let version: String
    public let generatedAtISO8601: String
    public let provider: ProviderKind
    public let model: String
    public let credentialPresent: Bool
    public let credentialSource: String
    public let interactionMode: InteractionMode
    public let reviewMode: ReviewMode
    public let privacyBlackoutCount: Int
    public let permissions: PermissionStatus
    public let ollamaReachable: Bool
    public let ollamaModels: [OllamaModelInfo]
    public let whisper: WhisperStatus
    public let problems: [String]
    public let ready: Bool
    public let readyFallbackBackend: String?

    public init(
        version: String = zeusVersion,
        generatedAtISO8601: String,
        provider: ProviderKind,
        model: String,
        credentialPresent: Bool,
        credentialSource: String,
        interactionMode: InteractionMode,
        reviewMode: ReviewMode,
        privacyBlackoutCount: Int,
        permissions: PermissionStatus,
        ollamaReachable: Bool,
        ollamaModels: [OllamaModelInfo],
        whisper: WhisperStatus,
        problems: [String],
        ready: Bool,
        readyFallbackBackend: String? = nil
    ) {
        self.version = version
        self.generatedAtISO8601 = generatedAtISO8601
        self.provider = provider
        self.model = model
        self.credentialPresent = credentialPresent
        self.credentialSource = credentialSource
        self.interactionMode = interactionMode
        self.reviewMode = reviewMode
        self.privacyBlackoutCount = privacyBlackoutCount
        self.permissions = permissions
        self.ollamaReachable = ollamaReachable
        self.ollamaModels = ollamaModels
        self.whisper = whisper
        self.problems = problems
        self.ready = ready
        self.readyFallbackBackend = readyFallbackBackend
    }
}

public enum SpeedProfile: String, CaseIterable, Codable, Sendable, Identifiable {
    case careful
    case balanced
    case fastest

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .careful: "Careful"
        case .balanced: "Balanced"
        case .fastest: "Fast"
        }
    }

    public var stepSettleMilliseconds: Int {
        switch self {
        case .careful: 400
        case .balanced: 160
        case .fastest: 50
        }
    }
}

public enum MouseSpeed: String, CaseIterable, Codable, Sendable, Identifiable {
    case instant
    case fast
    case natural

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .instant: "Instant"
        case .fast: "Fast Glide"
        case .natural: "Natural Glide"
        }
    }
}

public enum HistoryBackendKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case jsonl
    case sqlite

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .jsonl: "Simple (reads the files)"
        case .sqlite: "Fast (search index)"
        }
    }
}

public enum ZeusCursorStyle: String, CaseIterable, Codable, Sendable, Identifiable {
    case blossom
    case agent
    case angled

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .blossom: "Blossom (liquid glass)"
        case .agent: "Agent (arrow with spark)"
        case .angled: "Angled (tilted arrow)"
        }
    }
}

public enum VoiceEngineKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case fishS2Local = "fish_s2_local"
    case kokoroLocal = "kokoro_local"
    case chatterboxLocal = "chatterbox_local"
    case fishRealtimeCloud = "fish_realtime_cloud"
    case fishLive3Agent = "fish_live3_agent"
    case fishStudioCloud = "fish_studio_cloud"
    case systemApple = "system_apple"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .fishS2Local: "Fish Audio S2 Pro (on this Mac, best quality)"
        case .kokoroLocal: "Kokoro (on this Mac, fastest)"
        case .chatterboxLocal: "Chatterbox (on this Mac, expressive)"
        case .fishRealtimeCloud: "Fish Audio Realtime (online, paid)"
        case .fishLive3Agent: "Fish Audio conversation (online, paid)"
        case .fishStudioCloud: "Fish Audio Studio (online, paid)"
        case .systemApple: "Kokoro (backup, on this Mac)"
        }
    }

    public var shortBadgeName: String {
        switch self {
        case .fishS2Local: "Fish S2"
        case .kokoroLocal: "Kokoro"
        case .chatterboxLocal: "Chatterbox"
        case .fishRealtimeCloud: "Realtime1"
        case .fishLive3Agent: "Fish Agent"
        case .fishStudioCloud: "Fish Cloud"
        case .systemApple: "Kokoro Fallback"
        }
    }

    public var hfModelID: String? {
        switch self {
        case .fishS2Local: "mlx-community/fish-audio-s2-pro-8bit"
        case .kokoroLocal: "mlx-community/Kokoro-82M-bf16"
        case .chatterboxLocal: "mlx-community/chatterbox-8bit"
        case .fishRealtimeCloud, .fishLive3Agent, .fishStudioCloud, .systemApple: nil
        }
    }

    public var isLocalMLX: Bool {
        hfModelID != nil
    }
}

public struct NeuralVoicePreset: Sendable, Identifiable, Equatable {
    public let id: String
    public let displayName: String
    public let styleNote: String

    public init(id: String, displayName: String, styleNote: String) {
        self.id = id
        self.displayName = displayName
        self.styleNote = styleNote
    }

    public static let all: [NeuralVoicePreset] = [
        NeuralVoicePreset(id: "af_heart", displayName: "Heart (Warm Studio Female)", styleNote: "Natural conversational US female"),
        NeuralVoicePreset(id: "af_bella", displayName: "Bella (Crisp Assistant Female)", styleNote: "Clear, bright US female"),
        NeuralVoicePreset(id: "af_sky", displayName: "Sky (Airy Female)", styleNote: "Friendly, fast US female"),
        NeuralVoicePreset(id: "af_nova", displayName: "Nova (Rich Editorial Female)", styleNote: "Warm, steady US female"),
        NeuralVoicePreset(id: "am_michael", displayName: "Michael (Warm Studio Male)", styleNote: "Grounded, human US male"),
        NeuralVoicePreset(id: "am_fenrir", displayName: "Fenrir (Energetic Male)", styleNote: "Expressive US male"),
        NeuralVoicePreset(id: "am_echo", displayName: "Echo (Calm Assistant Male)", styleNote: "Balanced US male"),
        NeuralVoicePreset(id: "bf_emma", displayName: "Emma (Studio British Female)", styleNote: "Warm UK female"),
        NeuralVoicePreset(id: "bm_george", displayName: "George (Studio British Male)", styleNote: "Crisp UK male"),
    ]
}

public struct NeuralVoiceStatus: Codable, Sendable, Equatable {
    public let venvPythonPath: String?
    public let workerScriptPath: String?
    public let kokoroCached: Bool
    public let fishS2Cached: Bool
    public let chatterboxCached: Bool
    public let fishCloudKeyPresent: Bool

    public init(
        venvPythonPath: String?,
        workerScriptPath: String?,
        kokoroCached: Bool,
        fishS2Cached: Bool,
        chatterboxCached: Bool,
        fishCloudKeyPresent: Bool
    ) {
        self.venvPythonPath = venvPythonPath
        self.workerScriptPath = workerScriptPath
        self.kokoroCached = kokoroCached
        self.fishS2Cached = fishS2Cached
        self.chatterboxCached = chatterboxCached
        self.fishCloudKeyPresent = fishCloudKeyPresent
    }

    public var isLocalNeuralReady: Bool {
        venvPythonPath != nil && workerScriptPath != nil && (kokoroCached || fishS2Cached || chatterboxCached)
    }
}

public struct ModelFallbackTarget: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var provider: ProviderKind
    public var model: String
    public var enabled: Bool

    public init(
        id: String = UUID().uuidString,
        provider: ProviderKind,
        model: String,
        enabled: Bool = true
    ) {
        self.id = id
        self.provider = provider
        self.model = model
        self.enabled = enabled
    }

    public static let defaults: [ModelFallbackTarget] = [
        ModelFallbackTarget(id: "fallback-sonnet-55", provider: .anthropic, model: "claude-sonnet-5-5", enabled: true),
        ModelFallbackTarget(id: "fallback-gpt6-luna", provider: .openai, model: "gpt-6-luna", enabled: true),
        ModelFallbackTarget(id: "fallback-freellm-kimi-k3", provider: .freellmapi, model: "kimi-subscription-k3-256k", enabled: true),
        ModelFallbackTarget(id: "fallback-kimi-direct", provider: .kimi, model: "kimi-k2.5", enabled: true),
        ModelFallbackTarget(id: "fallback-freellm-free-first", provider: .freellmapi, model: "auto:free-first", enabled: true),
        ModelFallbackTarget(id: "fallback-freellm-free-only", provider: .freellmapi, model: "auto:free-only", enabled: true),
        ModelFallbackTarget(id: "fallback-ollama-vision", provider: .ollama, model: "qwen3-vl:8b-instruct", enabled: true),
    ]

    public static let refusalDefaults: [ModelFallbackTarget] = [
        ModelFallbackTarget(id: "refusal-venice", provider: .venice, model: "deepseek-v4-1-flash-uncensored", enabled: true),
        ModelFallbackTarget(id: "refusal-openuncensored", provider: .openuncensored, model: "deepseek-v4.1-flash-1214-uncensored", enabled: true),
        ModelFallbackTarget(id: "refusal-ollama-vision", provider: .ollama, model: "qwen3-vl:8b-instruct", enabled: true),
    ]
}

public struct ZeusConfig: Codable, Sendable, Equatable {
    public var provider: ProviderKind
    public var model: String
    public var customBaseURL: String
    public var interactionMode: InteractionMode
    public var reviewMode: ReviewMode
    public var allowDestructiveInNeverMode: Bool
    public var voiceHotkey: String
    public var commandHotkey: String
    public var borrowSystemShortcuts: Bool
    public var maxSteps: Int
    /// Saved from 2.8.3 on, so that a limit of 20 is known to be the person's own choice.
    public private(set) var hasChosenStepLimit = true
    public var includeAccessibilityContext: Bool
    public var includeOCRContext: Bool
    public var showSetOfMarksOverlay: Bool
    public var showNonVisionModels: Bool
    /// The model and server address last used with each service, so that switching back restores them.
    public var rememberedModels: [String: String] = [:]
    public var rememberedBaseURLs: [String: String] = [:]
    public var privacyBlackoutBundleIDs: [String]
    public var workflows: [SavedWorkflow]
    public var onboardingCompleted: Bool
    public var selfLearningEnabled: Bool
    public var voiceSpeakBackEnabled: Bool
    public var fastCommandRoutingEnabled: Bool
    public var preferBackgroundAXClicks: Bool
    public var voiceEngine: VoiceEngineKind
    public var voiceName: String
    public var voiceSpeechRate: Double
    public var voiceLiveAutoEndpoint: Bool
    public var voiceCustomReferenceAudioPath: String
    public var voiceCustomReferenceText: String
    public var fishAudioModel: String
    public var fishAudioVoiceID: String
    public var speedProfile: SpeedProfile
    public var deepSeekFastMode: Bool
    public var showVLMCoordinateGrid: Bool
    public var letModelSeeDrawings: Bool
    public var showCompanionPointer: Bool
    public var autoFallbackEnabled: Bool
    public var fallbackChain: [ModelFallbackTarget]
    public var useStreamingCommands: Bool
    public var playSoundCues: Bool
    public var showScreenEdgeGlow: Bool
    public var useLiveOnDeviceSpeech: Bool
    public var dexterServerURL: String
    public var voiceInputDeviceUID: String
    public var useLiveMultimodalSocket: Bool
    public var mouseSpeed: MouseSpeed
    public var enableHardwareAEC: Bool
    public var useOpenAIResponsesAPI: Bool
    public var enableLocalROIGrounder: Bool
    /// Asks the Dexter server at `dexterServerURL` for things nothing else finds. It gets a picture of the screen, so it is off unless chosen.
    public var enableDexterLocator: Bool
    public var localGrounderModel: String
    public var enableVisualActionVerifier: Bool
    public var autoCheckUpdates: Bool
    public var customInstructions: String
    public var historyBackend: HistoryBackendKind
    public var remoteDesktop: RemoteDesktopConfiguration
    public var decisionModelEnabled: Bool
    public var decisionModelThreshold: Double
    public var decisionModelUseOllama: Bool
    public var decisionModelOllamaModel: String
    public var cursorStyle: ZeusCursorStyle
    public var costBudgetUSD: Double
    public var fishAgentID: String
    public var decision2Enabled: Bool
    public var decision2DailyBudgetUSD: Double
    public var decision2ForVoiceIntent: Bool
    public var incognitoShieldEnabled: Bool
    public var autoYieldMicToOtherApps: Bool
    public var adaptiveNoiseFloorVAD: Bool
    public var preferParakeetSTT: Bool
    public var useWarmCLISessions: Bool
    public var preferAXFirstOnDemandVision: Bool
    public var escalateModelOnStuck: Bool
    public var gazeTrackingEnabled: Bool
    public var autoCleanupOpenedWindows: Bool = true
    public var allowConcurrentLanes: Bool
    /// Continue by itself after the person who took over stops using the mouse and keyboard.
    public var resumeAfterTakeover: Bool
    public var executorPolicyMode: Bool
    public var maxAutoSpendUSD: Double
    public var allowVaultAutofill: Bool
    public var autoFailoverOnRefusal: Bool
    public var refusalFallbackChain: [ModelFallbackTarget]
    public var unlimitedMissionLimits: Bool
    public var autoMatchMandates: Bool
    /// Zeus picks the model for each task among those the person allowed. Off: always the one in the settings.
    public var autoChooseModel: Bool
    /// Zeus may use the shell, T3 Code, MCP servers, Shortcuts and AppleScript. The review mode decides whether it asks first.
    public var enableOrchestrator: Bool

    public static let customInstructionsMaxBytes = 32_768

    public init(
        provider: ProviderKind = .deepseek,
        model: String = "deepseek-flash",
        customBaseURL: String = "",
        interactionMode: InteractionMode = .act,
        reviewMode: ReviewMode = .safe,
        allowDestructiveInNeverMode: Bool = false,
        voiceHotkey: String = "ctrl+space",
        commandHotkey: String = "opt+space",
        borrowSystemShortcuts: Bool = false,
        maxSteps: Int = 30,
        includeAccessibilityContext: Bool = true,
        includeOCRContext: Bool = false,
        showSetOfMarksOverlay: Bool = false,
        showNonVisionModels: Bool = false,
        privacyBlackoutBundleIDs: [String] = defaultPrivacyBlackoutBundleIDs,
        workflows: [SavedWorkflow] = SavedWorkflow.defaults,
        onboardingCompleted: Bool = false,
        selfLearningEnabled: Bool = true,
        voiceSpeakBackEnabled: Bool = false,
        fastCommandRoutingEnabled: Bool = true,
        preferBackgroundAXClicks: Bool = false,
        voiceEngine: VoiceEngineKind = .fishS2Local,
        voiceName: String = "af_heart",
        voiceSpeechRate: Double = 1.05,
        voiceLiveAutoEndpoint: Bool = true,
        voiceCustomReferenceAudioPath: String = "",
        voiceCustomReferenceText: String = "",
        fishAudioModel: String = "s2-pro",
        fishAudioVoiceID: String = "",
        speedProfile: SpeedProfile = .balanced,
        deepSeekFastMode: Bool = true,
        showVLMCoordinateGrid: Bool = false,
        letModelSeeDrawings: Bool = true,
        showCompanionPointer: Bool = true,
        autoFallbackEnabled: Bool = true,
        fallbackChain: [ModelFallbackTarget] = ModelFallbackTarget.defaults,
        useStreamingCommands: Bool = true,
        playSoundCues: Bool = true,
        showScreenEdgeGlow: Bool = true,
        useLiveOnDeviceSpeech: Bool = false,
        dexterServerURL: String = "",
        voiceInputDeviceUID: String = "",
        useLiveMultimodalSocket: Bool = true,
        mouseSpeed: MouseSpeed = .instant,
        enableHardwareAEC: Bool = true,
        useOpenAIResponsesAPI: Bool = true,
        enableLocalROIGrounder: Bool = false,
        enableDexterLocator: Bool = false,
        localGrounderModel: String = "qwen3-vl:8b-instruct",
        enableVisualActionVerifier: Bool = true,
        autoCheckUpdates: Bool = true,
        customInstructions: String = "",
        historyBackend: HistoryBackendKind = .jsonl,
        remoteDesktop: RemoteDesktopConfiguration = RemoteDesktopConfiguration(),
        decisionModelEnabled: Bool = false,
        decisionModelThreshold: Double = 0.55,
        decisionModelUseOllama: Bool = false,
        decisionModelOllamaModel: String = "qwen3:4b-instruct",
        cursorStyle: ZeusCursorStyle = .blossom,
        costBudgetUSD: Double = 0,
        fishAgentID: String = "",
        decision2Enabled: Bool = false,
        decision2DailyBudgetUSD: Double = 0.50,
        decision2ForVoiceIntent: Bool = true,
        incognitoShieldEnabled: Bool = true,
        autoYieldMicToOtherApps: Bool = true,
        adaptiveNoiseFloorVAD: Bool = true,
        preferParakeetSTT: Bool = false,
        useWarmCLISessions: Bool = true,
        preferAXFirstOnDemandVision: Bool = false,
        escalateModelOnStuck: Bool = true,
        gazeTrackingEnabled: Bool = false,
        autoCleanupOpenedWindows: Bool = true,
        allowConcurrentLanes: Bool = true,
        resumeAfterTakeover: Bool = true,
        executorPolicyMode: Bool = false,
        maxAutoSpendUSD: Double = 0,
        allowVaultAutofill: Bool = false,
        autoFailoverOnRefusal: Bool = true,
        refusalFallbackChain: [ModelFallbackTarget] = ModelFallbackTarget.refusalDefaults,
        unlimitedMissionLimits: Bool = false,
        autoMatchMandates: Bool = true,
        autoChooseModel: Bool = true,
        enableOrchestrator: Bool = true
    ) {
        self.provider = provider
        self.model = model
        self.customBaseURL = customBaseURL
        self.interactionMode = interactionMode
        self.reviewMode = reviewMode
        self.allowDestructiveInNeverMode = allowDestructiveInNeverMode
        self.voiceHotkey = voiceHotkey
        self.commandHotkey = commandHotkey
        self.borrowSystemShortcuts = borrowSystemShortcuts
        self.maxSteps = maxSteps
        self.includeAccessibilityContext = includeAccessibilityContext
        self.includeOCRContext = includeOCRContext
        self.showSetOfMarksOverlay = showSetOfMarksOverlay
        self.showNonVisionModels = showNonVisionModels
        self.privacyBlackoutBundleIDs = privacyBlackoutBundleIDs
        self.workflows = workflows
        self.onboardingCompleted = onboardingCompleted
        self.selfLearningEnabled = selfLearningEnabled
        self.voiceSpeakBackEnabled = voiceSpeakBackEnabled
        self.fastCommandRoutingEnabled = fastCommandRoutingEnabled
        self.preferBackgroundAXClicks = preferBackgroundAXClicks
        self.voiceEngine = voiceEngine
        self.voiceName = voiceName
        self.voiceSpeechRate = voiceSpeechRate
        self.voiceLiveAutoEndpoint = voiceLiveAutoEndpoint
        self.voiceCustomReferenceAudioPath = voiceCustomReferenceAudioPath
        self.voiceCustomReferenceText = voiceCustomReferenceText
        self.fishAudioModel = fishAudioModel
        self.fishAudioVoiceID = fishAudioVoiceID
        self.speedProfile = speedProfile
        self.deepSeekFastMode = deepSeekFastMode
        self.showVLMCoordinateGrid = showVLMCoordinateGrid
        self.letModelSeeDrawings = letModelSeeDrawings
        self.showCompanionPointer = showCompanionPointer
        self.autoFallbackEnabled = autoFallbackEnabled
        self.fallbackChain = fallbackChain
        self.useStreamingCommands = useStreamingCommands
        self.playSoundCues = playSoundCues
        self.showScreenEdgeGlow = showScreenEdgeGlow
        self.useLiveOnDeviceSpeech = useLiveOnDeviceSpeech
        self.dexterServerURL = dexterServerURL
        self.voiceInputDeviceUID = voiceInputDeviceUID
        self.useLiveMultimodalSocket = useLiveMultimodalSocket
        self.mouseSpeed = mouseSpeed
        self.enableHardwareAEC = enableHardwareAEC
        self.useOpenAIResponsesAPI = useOpenAIResponsesAPI
        self.enableLocalROIGrounder = enableLocalROIGrounder
        self.enableDexterLocator = enableDexterLocator
        self.localGrounderModel = localGrounderModel
        self.enableVisualActionVerifier = enableVisualActionVerifier
        self.autoCheckUpdates = autoCheckUpdates
        self.customInstructions = customInstructions
        self.historyBackend = historyBackend
        self.remoteDesktop = remoteDesktop.effective
        self.decisionModelEnabled = decisionModelEnabled
        self.decisionModelThreshold = min(max(decisionModelThreshold, 0.0), 1.0)
        self.decisionModelUseOllama = decisionModelUseOllama
        self.decisionModelOllamaModel = decisionModelOllamaModel
        self.cursorStyle = cursorStyle
        self.costBudgetUSD = max(0, costBudgetUSD)
        self.fishAgentID = fishAgentID
        self.decision2Enabled = decision2Enabled
        self.decision2DailyBudgetUSD = max(0, decision2DailyBudgetUSD)
        self.decision2ForVoiceIntent = decision2ForVoiceIntent
        self.incognitoShieldEnabled = incognitoShieldEnabled
        self.autoYieldMicToOtherApps = autoYieldMicToOtherApps
        self.adaptiveNoiseFloorVAD = adaptiveNoiseFloorVAD
        self.preferParakeetSTT = preferParakeetSTT
        self.useWarmCLISessions = useWarmCLISessions
        self.preferAXFirstOnDemandVision = preferAXFirstOnDemandVision
        self.escalateModelOnStuck = escalateModelOnStuck
        self.gazeTrackingEnabled = gazeTrackingEnabled
        self.autoCleanupOpenedWindows = autoCleanupOpenedWindows
        self.allowConcurrentLanes = allowConcurrentLanes
        self.resumeAfterTakeover = resumeAfterTakeover
        self.executorPolicyMode = executorPolicyMode
        self.maxAutoSpendUSD = max(0, maxAutoSpendUSD)
        self.allowVaultAutofill = allowVaultAutofill
        self.autoFailoverOnRefusal = autoFailoverOnRefusal
        self.refusalFallbackChain = refusalFallbackChain
        self.unlimitedMissionLimits = unlimitedMissionLimits
        self.autoMatchMandates = autoMatchMandates
        self.autoChooseModel = autoChooseModel
        self.enableOrchestrator = enableOrchestrator
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        provider = try container.decodeIfPresent(ProviderKind.self, forKey: .provider) ?? .deepseek
        model = try container.decodeIfPresent(String.self, forKey: .model) ?? "deepseek-flash"
        customBaseURL = try container.decodeIfPresent(String.self, forKey: .customBaseURL) ?? ""
        interactionMode = try container.decodeIfPresent(InteractionMode.self, forKey: .interactionMode) ?? .act
        reviewMode = try container.decodeIfPresent(ReviewMode.self, forKey: .reviewMode) ?? .safe
        allowDestructiveInNeverMode = try container.decodeIfPresent(Bool.self, forKey: .allowDestructiveInNeverMode) ?? false
        voiceHotkey = try container.decodeIfPresent(String.self, forKey: .voiceHotkey) ?? "ctrl+space"
        commandHotkey = try container.decodeIfPresent(String.self, forKey: .commandHotkey) ?? "opt+space"
        borrowSystemShortcuts = try container.decodeIfPresent(Bool.self, forKey: .borrowSystemShortcuts) ?? false
        maxSteps = try container.decodeIfPresent(Int.self, forKey: .maxSteps) ?? 30
        // 20 was the default up to 2.7.9 and was saved with the settings, so a later default never reached them.
        if maxSteps == 20, try container.decodeIfPresent(Bool.self, forKey: .hasChosenStepLimit) != true { maxSteps = 30 }
        hasChosenStepLimit = true
        includeAccessibilityContext = try container.decodeIfPresent(Bool.self, forKey: .includeAccessibilityContext) ?? true
        includeOCRContext = try container.decodeIfPresent(Bool.self, forKey: .includeOCRContext) ?? false
        showSetOfMarksOverlay = try container.decodeIfPresent(Bool.self, forKey: .showSetOfMarksOverlay) ?? false
        showNonVisionModels = try container.decodeIfPresent(Bool.self, forKey: .showNonVisionModels) ?? false
        rememberedModels = try container.decodeIfPresent([String: String].self, forKey: .rememberedModels) ?? [:]
        rememberedBaseURLs = try container.decodeIfPresent([String: String].self, forKey: .rememberedBaseURLs) ?? [:]
        privacyBlackoutBundleIDs = try container.decodeIfPresent([String].self, forKey: .privacyBlackoutBundleIDs) ?? defaultPrivacyBlackoutBundleIDs
        workflows = try container.decodeIfPresent([SavedWorkflow].self, forKey: .workflows) ?? SavedWorkflow.defaults
        onboardingCompleted = try container.decodeIfPresent(Bool.self, forKey: .onboardingCompleted) ?? false
        selfLearningEnabled = try container.decodeIfPresent(Bool.self, forKey: .selfLearningEnabled) ?? true
        voiceSpeakBackEnabled = try container.decodeIfPresent(Bool.self, forKey: .voiceSpeakBackEnabled) ?? false
        fastCommandRoutingEnabled = try container.decodeIfPresent(Bool.self, forKey: .fastCommandRoutingEnabled) ?? true
        preferBackgroundAXClicks = try container.decodeIfPresent(Bool.self, forKey: .preferBackgroundAXClicks) ?? false
        voiceEngine = try container.decodeIfPresent(VoiceEngineKind.self, forKey: .voiceEngine) ?? .fishS2Local
        voiceName = try container.decodeIfPresent(String.self, forKey: .voiceName) ?? "af_heart"
        voiceSpeechRate = try container.decodeIfPresent(Double.self, forKey: .voiceSpeechRate) ?? 1.05
        voiceLiveAutoEndpoint = try container.decodeIfPresent(Bool.self, forKey: .voiceLiveAutoEndpoint) ?? true
        voiceCustomReferenceAudioPath = try container.decodeIfPresent(String.self, forKey: .voiceCustomReferenceAudioPath) ?? ""
        voiceCustomReferenceText = try container.decodeIfPresent(String.self, forKey: .voiceCustomReferenceText) ?? ""
        fishAudioModel = try container.decodeIfPresent(String.self, forKey: .fishAudioModel) ?? "s2-pro"
        fishAudioVoiceID = try container.decodeIfPresent(String.self, forKey: .fishAudioVoiceID) ?? ""
        speedProfile = try container.decodeIfPresent(SpeedProfile.self, forKey: .speedProfile) ?? .balanced
        deepSeekFastMode = try container.decodeIfPresent(Bool.self, forKey: .deepSeekFastMode) ?? true
        showVLMCoordinateGrid = try container.decodeIfPresent(Bool.self, forKey: .showVLMCoordinateGrid) ?? false
        letModelSeeDrawings = try container.decodeIfPresent(Bool.self, forKey: .letModelSeeDrawings) ?? true
        showCompanionPointer = try container.decodeIfPresent(Bool.self, forKey: .showCompanionPointer) ?? true
        autoFallbackEnabled = try container.decodeIfPresent(Bool.self, forKey: .autoFallbackEnabled) ?? true
        fallbackChain = try container.decodeIfPresent([ModelFallbackTarget].self, forKey: .fallbackChain) ?? ModelFallbackTarget.defaults
        useStreamingCommands = try container.decodeIfPresent(Bool.self, forKey: .useStreamingCommands) ?? true
        playSoundCues = try container.decodeIfPresent(Bool.self, forKey: .playSoundCues) ?? true
        showScreenEdgeGlow = try container.decodeIfPresent(Bool.self, forKey: .showScreenEdgeGlow) ?? true
        useLiveOnDeviceSpeech = try container.decodeIfPresent(Bool.self, forKey: .useLiveOnDeviceSpeech) ?? false
        dexterServerURL = try container.decodeIfPresent(String.self, forKey: .dexterServerURL) ?? ""
        voiceInputDeviceUID = try container.decodeIfPresent(String.self, forKey: .voiceInputDeviceUID) ?? ""
        useLiveMultimodalSocket = try container.decodeIfPresent(Bool.self, forKey: .useLiveMultimodalSocket) ?? true
        mouseSpeed = try container.decodeIfPresent(MouseSpeed.self, forKey: .mouseSpeed) ?? .instant
        enableHardwareAEC = try container.decodeIfPresent(Bool.self, forKey: .enableHardwareAEC) ?? true
        useOpenAIResponsesAPI = try container.decodeIfPresent(Bool.self, forKey: .useOpenAIResponsesAPI) ?? true
        enableLocalROIGrounder = try container.decodeIfPresent(Bool.self, forKey: .enableLocalROIGrounder) ?? false
        enableDexterLocator = try container.decodeIfPresent(Bool.self, forKey: .enableDexterLocator) ?? false
        localGrounderModel = try container.decodeIfPresent(String.self, forKey: .localGrounderModel) ?? "qwen3-vl:8b-instruct"
        enableVisualActionVerifier = try container.decodeIfPresent(Bool.self, forKey: .enableVisualActionVerifier) ?? true
        autoCheckUpdates = try container.decodeIfPresent(Bool.self, forKey: .autoCheckUpdates) ?? true
        customInstructions = try container.decodeIfPresent(String.self, forKey: .customInstructions) ?? ""
        historyBackend = try container.decodeIfPresent(HistoryBackendKind.self, forKey: .historyBackend) ?? .jsonl
        remoteDesktop = try container.decodeIfPresent(RemoteDesktopConfiguration.self, forKey: .remoteDesktop) ?? RemoteDesktopConfiguration()
        decisionModelEnabled = try container.decodeIfPresent(Bool.self, forKey: .decisionModelEnabled) ?? false
        decisionModelThreshold = min(max(try container.decodeIfPresent(Double.self, forKey: .decisionModelThreshold) ?? 0.55, 0.0), 1.0)
        decisionModelUseOllama = try container.decodeIfPresent(Bool.self, forKey: .decisionModelUseOllama) ?? false
        decisionModelOllamaModel = try container.decodeIfPresent(String.self, forKey: .decisionModelOllamaModel) ?? "qwen3:4b-instruct"
        cursorStyle = try container.decodeIfPresent(ZeusCursorStyle.self, forKey: .cursorStyle) ?? .blossom
        costBudgetUSD = max(0, try container.decodeIfPresent(Double.self, forKey: .costBudgetUSD) ?? 0)
        fishAgentID = try container.decodeIfPresent(String.self, forKey: .fishAgentID) ?? ""
        decision2Enabled = try container.decodeIfPresent(Bool.self, forKey: .decision2Enabled) ?? false
        decision2DailyBudgetUSD = max(0, try container.decodeIfPresent(Double.self, forKey: .decision2DailyBudgetUSD) ?? 0.50)
        decision2ForVoiceIntent = try container.decodeIfPresent(Bool.self, forKey: .decision2ForVoiceIntent) ?? true
        incognitoShieldEnabled = try container.decodeIfPresent(Bool.self, forKey: .incognitoShieldEnabled) ?? true
        autoYieldMicToOtherApps = try container.decodeIfPresent(Bool.self, forKey: .autoYieldMicToOtherApps) ?? true
        adaptiveNoiseFloorVAD = try container.decodeIfPresent(Bool.self, forKey: .adaptiveNoiseFloorVAD) ?? true
        preferParakeetSTT = try container.decodeIfPresent(Bool.self, forKey: .preferParakeetSTT) ?? false
        useWarmCLISessions = try container.decodeIfPresent(Bool.self, forKey: .useWarmCLISessions) ?? true
        preferAXFirstOnDemandVision = try container.decodeIfPresent(Bool.self, forKey: .preferAXFirstOnDemandVision) ?? false
        escalateModelOnStuck = try container.decodeIfPresent(Bool.self, forKey: .escalateModelOnStuck) ?? true
        gazeTrackingEnabled = try container.decodeIfPresent(Bool.self, forKey: .gazeTrackingEnabled) ?? false
        autoCleanupOpenedWindows = try container.decodeIfPresent(Bool.self, forKey: .autoCleanupOpenedWindows) ?? true
        allowConcurrentLanes = try container.decodeIfPresent(Bool.self, forKey: .allowConcurrentLanes) ?? true
        resumeAfterTakeover = try container.decodeIfPresent(Bool.self, forKey: .resumeAfterTakeover) ?? true
        executorPolicyMode = try container.decodeIfPresent(Bool.self, forKey: .executorPolicyMode) ?? false
        maxAutoSpendUSD = max(0, try container.decodeIfPresent(Double.self, forKey: .maxAutoSpendUSD) ?? 0)
        allowVaultAutofill = try container.decodeIfPresent(Bool.self, forKey: .allowVaultAutofill) ?? false
        autoFailoverOnRefusal = try container.decodeIfPresent(Bool.self, forKey: .autoFailoverOnRefusal) ?? true
        refusalFallbackChain = try container.decodeIfPresent([ModelFallbackTarget].self, forKey: .refusalFallbackChain) ?? ModelFallbackTarget.refusalDefaults
        unlimitedMissionLimits = try container.decodeIfPresent(Bool.self, forKey: .unlimitedMissionLimits) ?? false
        autoMatchMandates = try container.decodeIfPresent(Bool.self, forKey: .autoMatchMandates) ?? true
        autoChooseModel = try container.decodeIfPresent(Bool.self, forKey: .autoChooseModel) ?? true
        enableOrchestrator = try container.decodeIfPresent(Bool.self, forKey: .enableOrchestrator) ?? true
    }

    /// Custom instructions capped at 32 KiB (Skydive parity) on a UTF-8 boundary.
    public var resolvedCustomInstructions: String {
        let trimmed = customInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        guard trimmed.utf8.count > Self.customInstructionsMaxBytes else { return trimmed }
        var bytes = 0
        var result = ""
        for character in trimmed {
            let size = character.utf8.count
            if bytes + size > Self.customInstructionsMaxBytes { break }
            result.append(character)
            bytes += size
        }
        return result
    }

    /// Switches to another service or model. An address belongs to its service: it must not receive the key of another one.
    public func using(_ provider: ProviderKind, model: String? = nil) -> ZeusConfig {
        var next = self
        next.rememberedModels[self.provider.rawValue] = self.model
        next.rememberedBaseURLs[self.provider.rawValue] = customBaseURL.isEmpty ? nil : customBaseURL
        next.provider = provider
        next.model = model ?? next.rememberedModels[provider.rawValue] ?? provider.defaultModel
        next.customBaseURL = next.rememberedBaseURLs[provider.rawValue] ?? ""
        return next
    }

    /// The address the person entered for this service, if any.
    public func baseURL(enteredFor provider: ProviderKind) -> String? {
        let entered = provider == self.provider ? customBaseURL : rememberedBaseURLs[provider.rawValue] ?? ""
        return entered.isEmpty ? nil : entered
    }

    /// Where this service is reached: the address the person entered for it, or its own.
    public func resolvedBaseURL(for provider: ProviderKind) -> String {
        (provider == self.provider ? self : using(provider)).resolvedBaseURL()
    }

    public func resolvedBaseURL() -> String {
        let trimmed = customBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        }
        return provider.defaultBaseURL
    }
}

public struct ConversationTurn: Codable, Sendable, Equatable, Identifiable {
    public enum Role: String, Codable, Sendable {
        case user
        case assistant
    }

    public let id: String
    public let role: Role
    public let text: String
    public let timestamp: Date
    public let isQuestion: Bool

    public init(
        id: String = UUID().uuidString,
        role: Role,
        text: String,
        timestamp: Date = Date(),
        isQuestion: Bool = false
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.timestamp = timestamp
        self.isQuestion = isQuestion
    }
}
