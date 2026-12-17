import Foundation

public let zeusVersion = "0.4.0"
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
    case openai
    case anthropic
    case gemini
    case openrouter
    case custom
    case demo

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .deepseek: "DeepSeek"
        case .ollama: "Ollama (Local)"
        case .openai: "OpenAI"
        case .anthropic: "Anthropic"
        case .gemini: "Gemini"
        case .openrouter: "OpenRouter"
        case .custom: "Custom OpenAI-Compatible"
        case .demo: "Demo (Offline)"
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .deepseek: "https://api.deepseek.com/v1"
        case .ollama: "http://127.0.0.1:11434/v1"
        case .openai: "https://api.openai.com/v1"
        case .anthropic: "https://api.anthropic.com/v1"
        case .gemini: "https://generativelanguage.googleapis.com/v1beta/openai"
        case .openrouter: "https://openrouter.ai/api/v1"
        case .custom: "http://127.0.0.1:8080/v1"
        case .demo: "local://demo"
        }
    }

    public var defaultModel: String {
        switch self {
        case .deepseek: "deepseek-flash"
        case .ollama: "qwen3-vl:8b-instruct"
        case .openai: "gpt-5.4"
        case .anthropic: "claude-sonnet-4-6"
        case .gemini: "gemini-2.5-flash"
        case .openrouter: "deepseek/deepseek-flash"
        case .custom: "gpt-4o"
        case .demo: "demo-scripted"
        }
    }

    public var envVarName: String? {
        switch self {
        case .deepseek: "DEEPSEEK_API_KEY"
        case .ollama: nil
        case .openai: "OPENAI_API_KEY"
        case .anthropic: "ANTHROPIC_API_KEY"
        case .gemini: "GEMINI_API_KEY"
        case .openrouter: "OPENROUTER_API_KEY"
        case .custom: "ZEUS_CUSTOM_API_KEY"
        case .demo: nil
        }
    }

    public var requiresAPIKey: Bool {
        switch self {
        case .ollama, .demo: false
        case .deepseek, .openai, .anthropic, .gemini, .openrouter, .custom: true
        }
    }

    public var isLocalOnly: Bool {
        switch self {
        case .ollama, .demo: true
        default: false
        }
    }

    public var privacyDisclosure: String {
        switch self {
        case .deepseek:
            "Screenshots, prompts, and UI metadata are sent to api.deepseek.com (DeepSeek). Privacy-blackout apps are excluded before capture."
        case .ollama:
            "100% Local on this Mac via Ollama (127.0.0.1:11434). Nothing leaves your computer."
        case .openai:
            "Screenshots, prompts, and UI metadata are sent to api.openai.com. Privacy-blackout apps are excluded before capture."
        case .anthropic:
            "Screenshots, prompts, and UI metadata are sent to api.anthropic.com. Privacy-blackout apps are excluded before capture."
        case .gemini:
            "Screenshots, prompts, and UI metadata are sent to Google Gemini API. Privacy-blackout apps are excluded before capture."
        case .openrouter:
            "Screenshots, prompts, and UI metadata are sent to openrouter.ai. Privacy-blackout apps are excluded before capture."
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
            id: "gpt-5.4",
            displayName: "GPT-5.4 (Vision)",
            provider: .openai,
            supportsVision: true,
            isDefault: true,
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
            id: "claude-sonnet-4-6",
            displayName: "Claude Sonnet 4.6 (Vision)",
            provider: .anthropic,
            supportsVision: true,
            isDefault: true,
            notes: "Anthropic multimodal model."
        ),
        ModelDescriptor(
            id: "claude-opus-4-6",
            displayName: "Claude Opus 4.6 (Vision)",
            provider: .anthropic,
            supportsVision: true,
            isDefault: false,
            notes: "Anthropic flagship model."
        ),

        // Gemini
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

        // OpenRouter
        ModelDescriptor(
            id: "deepseek/deepseek-flash",
            displayName: "DeepSeek Flash via OpenRouter",
            provider: .openrouter,
            supportsVision: true,
            isDefault: true,
            notes: "DeepSeek Flash routed via OpenRouter."
        ),
        ModelDescriptor(
            id: "anthropic/claude-sonnet-4-6",
            displayName: "Claude Sonnet 4.6 via OpenRouter",
            provider: .openrouter,
            supportsVision: true,
            isDefault: false,
            notes: "Anthropic Sonnet via OpenRouter."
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
        discoveredOllamaModels: [OllamaModelInfo] = []
    ) -> [ModelDescriptor] {
        var list = allBuiltIn.filter { $0.provider == provider }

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

        if includeNonVision {
            return list
        }
        return list.filter(\.supportsVision)
    }

    public static func isLikelyVisionModel(name: String) -> Bool {
        let lower = name.lowercased()
        let markers = ["-vl", "vl:", "vision", "llava", "minicpm-v", "pixtral", "moondream", "gemma3", "flash", "gpt-4o", "gpt-5", "claude", "gemini"]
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
        case .act: "Control desktop autonomously (clicks, typing, shortcuts) with safety gates."
        case .guide: "Tutor & annotate directly on screen without clicking or modifying apps."
        }
    }
}

public enum AnnotationStyle: String, CaseIterable, Codable, Sendable {
    case circle
    case box
    case arrow
    case callout
}

public struct ScreenAnnotation: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let style: AnnotationStyle
    public let logicalX: Double
    public let logicalY: Double
    public let width: Double
    public let height: Double
    public let label: String
    public let colorHex: String
    public let ttlSeconds: Double

    public init(
        id: String = UUID().uuidString,
        style: AnnotationStyle,
        logicalX: Double,
        logicalY: Double,
        width: Double = 140,
        height: Double = 48,
        label: String,
        colorHex: String = "#F5B82E",
        ttlSeconds: Double = 12.0
    ) {
        self.id = id
        self.style = style
        self.logicalX = logicalX
        self.logicalY = logicalY
        self.width = width
        self.height = height
        self.label = label
        self.colorHex = colorHex
        self.ttlSeconds = ttlSeconds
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

    public init(x: Double, y: Double, unit: CoordinateUnit = .auto) {
        self.x = x
        self.y = y
        self.unit = unit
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

    public var displaySummary: String {
        switch self {
        case let .point(p):
            "(\(formatCoord(p.x)), \(formatCoord(p.y)))"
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
            return String(Int(v))
        }
        return String(format: "%.3f", v)
    }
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
    case drag(from: ActionTarget, to: ActionTarget)
    case typeText(text: String, submit: Bool)
    case hotkey(keys: [String])
    case scroll(target: ActionTarget?, deltaX: Double, deltaY: Double)
    case openApp(name: String)
    case wait(seconds: Double)
    case inspect(reason: String)
    case annotate(target: ActionTarget, style: AnnotationStyle, label: String, durationSeconds: Double?)
    case clearAnnotations
    case done(summary: String)
    case askUser(question: String)

    public var isMutating: Bool {
        switch self {
        case .wait, .inspect, .annotate, .clearAnnotations, .done, .askUser:
            false
        case .click, .doubleClick, .tripleClick, .rightClick, .move, .drag, .typeText, .hotkey, .scroll, .openApp:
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
        case .drag: "drag"
        case .typeText: "type_text"
        case .hotkey: "hotkey"
        case .scroll: "scroll"
        case .openApp: "open_app"
        case .wait: "wait"
        case .inspect: "inspect"
        case .annotate: "annotate"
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
             let .annotate(target, _, _, _):
            target
        case let .drag(from, _):
            from
        case let .scroll(target, _, _):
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
        case let .drag(from, to):
            return "drag \(from.displaySummary) → \(to.displaySummary)"
        case let .typeText(text, submit):
            let clipped = text.count > 40 ? String(text.prefix(40)) + "…" : text
            return "type \"\(clipped)\"\(submit ? " + Enter" : "")"
        case let .hotkey(keys):
            return "hotkey \(keys.joined(separator: "+"))"
        case let .scroll(_, dx, dy):
            return "scroll (dx: \(Int(dx)), dy: \(Int(dy)))"
        case let .openApp(name):
            return "open app \"\(name)\""
        case let .wait(seconds):
            return String(format: "wait %.1fs", seconds)
        case let .inspect(reason):
            return "inspect (\(reason))"
        case let .annotate(target, style, label, _):
            return "annotate[\(style.rawValue)] \(target.displaySummary): \"\(label)\""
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
        case .safe: "Safe (Confirm Destructive)"
        case .always: "Always Confirm"
        case .never: "Never Confirm"
        case .dryRun: "Dry Run (Preview Only)"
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

    public init(
        frontmostAppName: String = "",
        frontmostBundleID: String = "",
        windowTitle: String = "",
        focusedRole: String = "",
        isSecureTextFieldFocused: Bool = false
    ) {
        self.frontmostAppName = frontmostAppName
        self.frontmostBundleID = frontmostBundleID
        self.windowTitle = windowTitle
        self.focusedRole = focusedRole
        self.isSecureTextFieldFocused = isSecureTextFieldFocused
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
        normalizedCenterY: Double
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
    public let macOSVersion: String
    public let isMacOS27OrLater: Bool
    public let accessibilitySettingsLabel: String
    public let screenRecordingSettingsLabel: String
    public let microphoneSettingsLabel: String

    public init(
        screenRecording: PermissionCheckState,
        accessibility: PermissionCheckState,
        microphone: PermissionCheckState,
        macOSVersion: String,
        isMacOS27OrLater: Bool
    ) {
        self.screenRecording = screenRecording
        self.accessibility = accessibility
        self.microphone = microphone
        self.macOSVersion = macOSVersion
        self.isMacOS27OrLater = isMacOS27OrLater
        self.accessibilitySettingsLabel = isMacOS27OrLater
            ? "System Settings → Privacy & Security → System & App Protection Override (Accessibility)"
            : "System Settings → Privacy & Security → Accessibility"
        self.screenRecordingSettingsLabel = "System Settings → Privacy & Security → Screen & System Audio Recording"
        self.microphoneSettingsLabel = "System Settings → Privacy & Security → Microphone"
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

    public init(cliPath: String?, modelPaths: [String], appleSpeechAvailable: Bool) {
        self.cliPath = cliPath
        self.modelPaths = modelPaths
        self.appleSpeechAvailable = appleSpeechAvailable
    }

    public var isReady: Bool {
        (cliPath != nil && !modelPaths.isEmpty) || appleSpeechAvailable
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
        ready: Bool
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
    }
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
    public var maxSteps: Int
    public var includeAccessibilityContext: Bool
    public var includeOCRContext: Bool
    public var showSetOfMarksOverlay: Bool
    public var showNonVisionModels: Bool
    public var privacyBlackoutBundleIDs: [String]
    public var workflows: [SavedWorkflow]
    public var onboardingCompleted: Bool
    public var selfLearningEnabled: Bool
    public var voiceSpeakBackEnabled: Bool
    public var fastCommandRoutingEnabled: Bool
    public var preferBackgroundAXClicks: Bool

    public init(
        provider: ProviderKind = .deepseek,
        model: String = "deepseek-flash",
        customBaseURL: String = "",
        interactionMode: InteractionMode = .act,
        reviewMode: ReviewMode = .safe,
        allowDestructiveInNeverMode: Bool = false,
        voiceHotkey: String = "ctrl+space",
        commandHotkey: String = "opt+space",
        maxSteps: Int = 20,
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
        preferBackgroundAXClicks: Bool = false
    ) {
        self.provider = provider
        self.model = model
        self.customBaseURL = customBaseURL
        self.interactionMode = interactionMode
        self.reviewMode = reviewMode
        self.allowDestructiveInNeverMode = allowDestructiveInNeverMode
        self.voiceHotkey = voiceHotkey
        self.commandHotkey = commandHotkey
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
        maxSteps = try container.decodeIfPresent(Int.self, forKey: .maxSteps) ?? 20
        includeAccessibilityContext = try container.decodeIfPresent(Bool.self, forKey: .includeAccessibilityContext) ?? true
        includeOCRContext = try container.decodeIfPresent(Bool.self, forKey: .includeOCRContext) ?? false
        showSetOfMarksOverlay = try container.decodeIfPresent(Bool.self, forKey: .showSetOfMarksOverlay) ?? false
        showNonVisionModels = try container.decodeIfPresent(Bool.self, forKey: .showNonVisionModels) ?? false
        privacyBlackoutBundleIDs = try container.decodeIfPresent([String].self, forKey: .privacyBlackoutBundleIDs) ?? defaultPrivacyBlackoutBundleIDs
        workflows = try container.decodeIfPresent([SavedWorkflow].self, forKey: .workflows) ?? SavedWorkflow.defaults
        onboardingCompleted = try container.decodeIfPresent(Bool.self, forKey: .onboardingCompleted) ?? false
        selfLearningEnabled = try container.decodeIfPresent(Bool.self, forKey: .selfLearningEnabled) ?? true
        voiceSpeakBackEnabled = try container.decodeIfPresent(Bool.self, forKey: .voiceSpeakBackEnabled) ?? false
        fastCommandRoutingEnabled = try container.decodeIfPresent(Bool.self, forKey: .fastCommandRoutingEnabled) ?? true
        preferBackgroundAXClicks = try container.decodeIfPresent(Bool.self, forKey: .preferBackgroundAXClicks) ?? false
    }

    public func resolvedBaseURL() -> String {
        let trimmed = customBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        }
        return provider.defaultBaseURL
    }
}
