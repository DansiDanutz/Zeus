import AppKit
import SwiftUI
import ZeusBrain
import ZeusCore
import ZeusMCP
import ZeusVoice

public enum SettingsPane: String, CaseIterable, Identifiable, Hashable {
    case general
    case voice
    case models
    case safety
    case memory
    case mcp
    case history
    case remote

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .general: "General & Speed"
        case .voice: "Voice & Audio"
        case .models: "Models & Fallbacks"
        case .safety: "Safety & Shield"
        case .memory: "Memory & Workflows"
        case .mcp: "MCP & Diagnostics"
        case .history: "History & Audit"
        case .remote: "Remote & Export"
        }
    }

    public var icon: String {
        switch self {
        case .general: "gearshape.fill"
        case .voice: "mic.fill"
        case .models: "cpu"
        case .safety: "shield.lefthalf.filled"
        case .memory: "brain.head.profile"
        case .mcp: "terminal"
        case .history: "clock.arrow.circlepath"
        case .remote: "wifi.router"
        }
    }
}

@MainActor
public final class SettingsUIState: ObservableObject {
    @Published public var selectedPane: SettingsPane = .general

    @Published public var apiKeyField: String = ""
    @Published public var keyStatusMessage: String? = nil
    @Published public var fishAPIKeyField: String = ""
    @Published public var fishKeyStatusMessage: String? = nil
    @Published public var geminiAPIKeyField: String = ""
    @Published public var geminiKeyStatusMessage: String? = nil

    @Published public var newFallbackProvider: ProviderKind = .freellmapi
    @Published public var newFallbackModel: String = "auto:free-first"

    @Published public var newBlackoutBundleID: String = ""
    @Published public var copiedMCP: Bool = false
    @Published public var copiedMCPClient: String? = nil
    @Published public var smokeSummaryOutput: String? = nil
    @Published public var isRunningSmoke: Bool = false

    @Published public var editingWorkflowID: String? = nil
    @Published public var newWorkflowName: String = ""
    @Published public var newWorkflowPrompt: String = ""
    @Published public var newWorkflowMode: InteractionMode = .act
    @Published public var newWorkflowDryRun: Bool = false

    @Published public var auditEntries: [AuditEntry] = []
    @Published public var isLoadingAudit: Bool = false
    @Published public var recentSessions: [SessionTranscript] = []

    @Published public var learningMemory: SelfLearningMemory = SelfLearningMemory()
    @Published public var newLessonRule: String = ""
    @Published public var newLessonAppBundleID: String = ""
    @Published public var confirmFullAutonomy: Bool = false

    public init() {}

    public func beginEditingWorkflow(_ wf: SavedWorkflow) {
        editingWorkflowID = wf.id
        newWorkflowName = wf.name
        newWorkflowPrompt = wf.prompt
        newWorkflowMode = wf.mode
        newWorkflowDryRun = (wf.reviewMode == .dryRun)
    }

    public func resetWorkflowDraft() {
        editingWorkflowID = nil
        newWorkflowName = ""
        newWorkflowPrompt = ""
        newWorkflowMode = .act
        newWorkflowDryRun = false
    }

    public func refreshAuditLog() async {
        isLoadingAudit = true
        defer { isLoadingAudit = false }
        let entries = await AuditLogger().recentEntries(limit: 20)
        auditEntries = entries.reversed()
        let urls = SessionTranscript.listTranscriptURLs().prefix(8)
        var loaded: [SessionTranscript] = []
        let decoder = JSONDecoder()
        for url in urls {
            if let data = try? Data(contentsOf: url),
               let transcript = try? decoder.decode(SessionTranscript.self, from: data) {
                loaded.append(transcript)
            }
        }
        recentSessions = loaded
    }

    public func refreshLearningMemory(using store: SelfLearningStore) {
        learningMemory = store.load()
    }

    public static func sanitizeAuditText(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        let patterns = [
            "sk-[A-Za-z0-9_-]{8,}",
            "xai-[A-Za-z0-9_-]{8,}",
            "AIza[A-Za-z0-9_-]{10,}",
            "Bearer\\s+[A-Za-z0-9._-]+",
            "(api[_-]?key|token|secret|password)\\s*[:=]\\s*[^\\s,;]+",
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(text.startIndex..., in: text)
                text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "[REDACTED]")
            }
        }
        if text.count > 180 {
            text = String(text.prefix(177)) + "…"
        }
        return text
    }
}

public struct SettingsView: View {
    @ObservedObject var controller: AppController
    @ObservedObject var uiState: SettingsUIState

    private static let fishCloudModels: [(id: String, label: String)] = [
        ("s2-pro", "Fish S2 Pro (Flagship Expressive)"),
        ("s3-pro", "Fish S3 Pro (Next-Gen Studio)"),
        ("s1", "Fish S1 (Fast Conversational)"),
    ]

    public init(controller: AppController, uiState: SettingsUIState = SettingsUIState()) {
        self.controller = controller
        self.uiState = uiState
    }

    public var body: some View {
        VStack(spacing: 0) {
            settingsHeader
            if let saveError = controller.configSaveError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text(saveError).lineLimit(2)
                    Spacer()
                    Button("Dismiss") { controller.configSaveError = nil }
                        .accessibilityLabel("Dismiss settings save error")
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.red)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.red.opacity(0.10))
            }
            Divider()
                .overlay(ZeusTheme.obsidianBorder)

            NavigationSplitView {
                sidebarView
                    .navigationSplitViewColumnWidth(min: 192, ideal: 208, max: 232)
            } detail: {
                detailPaneContainer
            }
            .navigationSplitViewStyle(.balanced)
        }
        .background(ZeusTheme.obsidianNight)
        .preferredColorScheme(.dark)
        .tint(ZeusTheme.electricGold)
        .frame(minWidth: 740, idealWidth: 780, minHeight: 540, idealHeight: 580)
        .task {
            await controller.refreshReadiness()
            uiState.apiKeyField = controller.keychainStore.loadKey(for: controller.config.provider, allowInteractiveUI: false) ?? ""
            uiState.fishAPIKeyField = controller.keychainStore.loadSecret(account: "fish_audio", allowInteractiveUI: false) ?? ""
            uiState.geminiAPIKeyField = controller.keychainStore.loadKey(for: .gemini, allowInteractiveUI: false) ?? ""
            await uiState.refreshAuditLog()
            uiState.refreshLearningMemory(using: controller.learningStore)
            controller.refreshWorkflowSuggestions()
        }
    }

    // MARK: - Top Control Center Header

    private var settingsHeader: some View {
        HStack(spacing: 12) {
            if let appIcon = NSApp.applicationIconImage {
                Image(nsImage: appIcon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(ZeusTheme.electricGold)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Zeus Control Center")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(ZeusTheme.textPrimary)
                    Text("v\(zeusVersion)")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(ZeusTheme.electricGold.opacity(0.18)))
                        .foregroundStyle(ZeusTheme.electricGold)
                }
                Text("\(controller.config.provider.displayName) · \(controller.config.model) · \(controller.config.voiceSpeakBackEnabled ? controller.config.voiceEngine.shortBadgeName : "Silent Act") · \(controller.config.interactionMode.displayName)")
                    .font(.system(size: 11))
                    .foregroundStyle(ZeusTheme.textSecondary)
                    .lineLimit(1)
            }

            Spacer()

            if let readiness = controller.readiness {
                if !readiness.ready, let suggestion = controller.readyFallbackSuggestion {
                    Button("Use \(suggestion.displayLabel)") {
                        controller.switchToReadyFallbackBackend()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ZeusTheme.electricGold)
                    .controlSize(.small)
                }
                HStack(spacing: 5) {
                    Circle()
                        .fill(readiness.ready ? ZeusTheme.guide : ZeusTheme.dryRun)
                        .frame(width: 7, height: 7)
                    Text(readiness.ready ? "READY" : "\(readiness.problems.count) ISSUE(S)")
                        .font(.system(size: 10, weight: .heavy, design: .monospaced))
                        .foregroundStyle(readiness.ready ? ZeusTheme.guide : ZeusTheme.dryRun)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Capsule().fill(ZeusTheme.obsidianSurface))
                .overlay(Capsule().stroke(ZeusTheme.cardGlassBorder, lineWidth: 1))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(ZeusTheme.obsidianSurface.opacity(0.85))
    }

    // MARK: - Sidebar

    private var sidebarView: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(SettingsPane.allCases) { pane in
                let isSelected = uiState.selectedPane == pane
                Button {
                    uiState.selectedPane = pane
                    if pane == .history {
                        Task { await uiState.refreshAuditLog() }
                    } else if pane == .memory {
                        uiState.refreshLearningMemory(using: controller.learningStore)
                    }
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: pane.icon)
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 18)
                            .foregroundStyle(isSelected ? ZeusTheme.electricGold : ZeusTheme.textSecondary)

                        Text(pane.title)
                            .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? ZeusTheme.textPrimary : ZeusTheme.textSecondary)

                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(isSelected ? ZeusTheme.sidebarHighlight : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .stroke(isSelected ? ZeusTheme.sidebarHighlightBorder : Color.clear, lineWidth: 1)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Spacer()

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(controller.neuralVoiceStatus.isLocalNeuralReady ? ZeusTheme.guide : ZeusTheme.dryRun)
                        .frame(width: 6, height: 6)
                    Text(controller.neuralVoiceStatus.isLocalNeuralReady ? "Neural Voice Ready" : "System Voice Mode")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(ZeusTheme.textSecondary)
                }
                HStack(spacing: 6) {
                    Circle()
                        .fill(controller.freeLLMReachable ? ZeusTheme.guide : ZeusTheme.textMuted)
                        .frame(width: 6, height: 6)
                    Text(controller.freeLLMReachable ? "FreeLLMAPI :31415 Live" : "FreeLLMAPI Offline")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(ZeusTheme.textSecondary)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(ZeusTheme.obsidianNight.opacity(0.75))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(ZeusTheme.obsidianBorder, lineWidth: 1)
                    )
            )
        }
        .padding(10)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(ZeusTheme.sidebarSurface)
    }

    // MARK: - Detail Pane Dispatcher

    private var detailPaneContainer: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label(uiState.selectedPane.title, systemImage: uiState.selectedPane.icon)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(ZeusTheme.textPrimary)
                    Spacer()
                }

                switch uiState.selectedPane {
                case .general: generalSpeedPane
                case .voice: voiceAudioPane
                case .models: modelsFallbacksPane
                case .safety: safetyShieldPane
                case .memory: memoryWorkflowsPane
                case .mcp: mcpDiagnosticsPane
                case .history: historyAuditPane
                case .remote: remoteExportPane
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(ZeusTheme.obsidianNight)
    }

    // MARK: - 1. General & Speed

    private var generalSpeedPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            settingsCard(title: "Cursor Style & Custom Instructions", subtitle: "Choose the companion cursor material and add persistent instructions for every task (capped at 32 KB).") {
                Picker("Companion Cursor", selection: $controller.config.cursorStyle) {
                    ForEach(ZeusCursorStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .onChange(of: controller.config.cursorStyle) { _, _ in controller.saveConfig() }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Custom Instructions")
                            .font(.system(size: 12.5, weight: .medium))
                        Spacer()
                        Text("\(controller.config.resolvedCustomInstructions.utf8.count)/\(ZeusConfig.customInstructionsMaxBytes) bytes")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                    TextEditor(text: $controller.config.customInstructions)
                        .font(.system(size: 11.5))
                        .frame(minHeight: 84, maxHeight: 120)
                        .background(ZeusTheme.obsidianNight)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(ZeusTheme.obsidianBorder, lineWidth: 1)
                        )
                    HStack {
                        Text("Injected into every planner prompt (e.g. “Always answer in Romanian”, “Prefer keyboard shortcuts”).")
                            .font(.system(size: 10.5))
                            .foregroundStyle(ZeusTheme.textSecondary)
                        Spacer()
                        Button("Save Instructions") { controller.saveConfig() }
                            .controlSize(.small)
                    }
                }
            }

            settingsCard(title: "Execution & Pace", subtitle: "Control how Zeus interacts with macOS and how fast each step settles.") {
                Picker("Interaction Mode", selection: $controller.config.interactionMode) {
                    ForEach(InteractionMode.allCases) { mode in
                        Text("\(mode.displayName) — \(mode.summary)").tag(mode)
                    }
                }
                .onChange(of: controller.config.interactionMode) { _, _ in controller.saveConfig() }

                Picker("Speed Profile", selection: $controller.config.speedProfile) {
                    ForEach(SpeedProfile.allCases) { profile in
                        Text(profile.displayName).tag(profile)
                    }
                }
                .onChange(of: controller.config.speedProfile) { _, _ in controller.saveConfig() }

                Picker("Pointer Speed", selection: $controller.config.mouseSpeed) {
                    ForEach(MouseSpeed.allCases) { speed in
                        Text(speed.displayName).tag(speed)
                    }
                }
                .onChange(of: controller.config.mouseSpeed) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.deepSeekFastMode) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("DeepSeek Fast Mode (`thinking: disabled`)")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Skips long hidden chain-of-thought for sub-second interactive clicks and guidance.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.deepSeekFastMode) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.useStreamingCommands) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Streaming SSE Fast Actions")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Streams model tool calls over SSE and dispatches actions immediately for Skydive-grade responsiveness.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.useStreamingCommands) { _, _ in controller.saveConfig() }
            }

            settingsCard(title: "Skydive Visual Canvas & Grounding", subtitle: "Tune visual overlays, companion pointer, and VLM spatial grounding.") {
                Toggle(isOn: $controller.config.showScreenEdgeGlow) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Living Screen-Edge Glow")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Displays a subtle emerald/cyan aura along screen edges while listening and electric gold shimmer while acting.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.showScreenEdgeGlow) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.showCompanionPointer) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Show Zeus Companion Pointer")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Displays an animated golden lightning cursor tracking Zeus's resolved target.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.showCompanionPointer) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.letModelSeeDrawings) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Let Model See Its Own Drawings")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Shares the transparent drawing canvas with ScreenCaptureKit so Zeus can refine sketches & callouts (HUD remains always hidden).")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.letModelSeeDrawings) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.showVLMCoordinateGrid) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Inject VLM Calibration Coordinate Grid")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Composites a lightweight 0–1000 calibration grid onto screenshots sent to the model for pinpoint accuracy.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.showVLMCoordinateGrid) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.preferAXFirstOnDemandVision) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("AX-First On-Demand Vision (Names First, Pictures on Demand)")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Starts with Accessibility element names only and captures screenshots when the model asks or gets stuck (charts still send grids immediately).")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.preferAXFirstOnDemandVision) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.allowConcurrentLanes) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Concurrent Multi-Task Lanes (Up to 3)")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Plans up to 3 requests in parallel while safely serializing mouse/keyboard actions and busy apps.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.allowConcurrentLanes) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.resumeAfterTakeover) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Continue After I Pause")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Zeus steps aside when you click or type, and continues once you have stopped for 5 seconds. Moving the mouse does not stop it. When off, moving the mouse also pauses Zeus until you resume it.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.resumeAfterTakeover) { _, _ in controller.saveConfig() }

                Toggle(isOn: Binding(
                    get: { controller.config.gazeTrackingEnabled },
                    set: { controller.setGazeTrackingEnabled($0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Webcam Eye-Tracking Gaze Hint (Opt-In Camera)")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Rough in-memory fixation hints for \"click that\" / \"here\" via Apple Vision. Frames are never saved or sent.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }

                HStack(spacing: 8) {
                    Text(controller.gazeCalibrationSummary)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(ZeusTheme.textSecondary)
                    Spacer()
                    Button("Calibrate (9-Dot)") {
                        controller.openGazeCalibration()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ZeusTheme.electricGold)
                    .controlSize(.small)
                    Button("Reset") {
                        controller.resetGazeCalibration()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            settingsCard(
                title: "Global Hotkeys & XPC Helper",
                subtitle: "Registered globally by the com.danslab.zeus.agent helper when available, with an in-process fallback so shortcuts never stop working."
            ) {
                HStack(spacing: 8) {
                    Text("Voice")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(ZeusTheme.textSecondary)
                        .frame(width: 62, alignment: .leading)
                    TextField("ctrl+space", text: $controller.config.voiceHotkey)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, design: .monospaced))
                    Text("Command")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(ZeusTheme.textSecondary)
                        .frame(width: 64, alignment: .leading)
                    TextField("opt+space", text: $controller.config.commandHotkey)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, design: .monospaced))
                    Button("Apply & Sync") {
                        controller.saveConfig()
                        controller.syncHelperAgent()
                    }
                    .controlSize(.small)
                }
                .onSubmit {
                    controller.saveConfig()
                    controller.syncHelperAgent()
                }

                Toggle(isOn: $controller.config.borrowSystemShortcuts) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Borrow Conflicting macOS Shortcuts")
                            .font(.system(size: 12, weight: .medium))
                        Text("Temporarily disables Spotlight / previous-input-source shortcuts that collide with Zeus's hotkeys, and remembers the originals.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.borrowSystemShortcuts) { _, _ in
                    controller.saveConfig()
                    controller.syncHelperAgent()
                }

                HStack(spacing: 8) {
                    Circle()
                        .fill(controller.helperAgentStatus.reachable ? ZeusTheme.doneEmerald : ZeusTheme.textMuted)
                        .frame(width: 7, height: 7)
                    Text(controller.helperAgentStatus.summaryText)
                        .font(.system(size: 11))
                        .foregroundStyle(ZeusTheme.textSecondary)
                        .lineLimit(2)
                    Spacer()
                    if controller.helperAgentStatus.isVersionStale {
                        Button("Upgrade Helper") {
                            controller.restartHelperAgent()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(ZeusTheme.electricGold)
                        .controlSize(.small)
                    }
                    Button("Refresh") {
                        controller.refreshHelperAgentStatus()
                    }
                    .controlSize(.small)
                    Button("Return Borrowed Shortcuts") {
                        controller.restoreBorrowedShortcuts()
                    }
                    .controlSize(.small)
                    .disabled(!controller.config.borrowSystemShortcuts && controller.helperAgentStatus.borrowedShortcuts.isEmpty)
                }

                let borrowedIDs = Set(controller.helperAgentStatus.borrowedShortcuts.map(\.symbolID))
                let activeConflicts = controller.helperAgentStatus.conflicts.filter { !borrowedIDs.contains($0.symbolID) }

                if !controller.helperAgentStatus.borrowedShortcuts.isEmpty {
                    Text("Borrowed cleanly (zero conflict): " + controller.helperAgentStatus.borrowedShortcuts.map { "\($0.name) (#\($0.symbolID), \($0.shortcut))" }.joined(separator: ", "))
                        .font(.system(size: 10.5))
                        .foregroundStyle(ZeusTheme.doneEmerald)
                        .lineLimit(2)
                }

                ForEach(Array(activeConflicts.enumerated()), id: \.offset) { _, conflict in
                    Text(conflict.message)
                        .font(.system(size: 10.5))
                        .foregroundStyle(ZeusTheme.dryRun)
                        .lineLimit(2)
                }

                if !activeConflicts.isEmpty && !controller.config.borrowSystemShortcuts {
                    HStack {
                        Button("Borrow Conflicting Shortcuts") {
                            controller.config.borrowSystemShortcuts = true
                            controller.saveConfig()
                            controller.syncHelperAgent()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(ZeusTheme.electricGold)
                        .controlSize(.small)
                        Spacer()
                    }
                }

                Divider().overlay(Color.white.opacity(0.08))

                hotkeyRow(
                    keys: ShortcutSpec(shortcut: controller.config.commandHotkey)?.displaySymbol ?? "⌥Space",
                    title: "Toggle Zeus Command Bar",
                    detail: "Show or hide the floating HUD anywhere"
                )
                hotkeyRow(
                    keys: ShortcutSpec(shortcut: controller.config.voiceHotkey)?.displaySymbol ?? "⌃Space",
                    title: "Talk to Zeus (Live Voice / Mic)",
                    detail: "Toggle hands-free VAD voice conversation or push-to-talk"
                )
                hotkeyRow(keys: "Esc × 2", title: "Instant Emergency Stop", detail: "Immediately halts active automation and releases control")
                hotkeyRow(keys: "Esc", title: "Clear On-Screen Drawings", detail: "Clears active Skydive annotations when idle")
            }
            .onAppear {
                controller.refreshHelperAgentStatus()
            }

            settingsCard(title: "Start", subtitle: "Zeus can be ready as soon as you log in.") {
                LoginItemToggle()
            }

            settingsCard(title: "Software Updates", subtitle: "Downloads signed, SHA-256 checksummed, and Apple-notarized releases from GitHub.") {
                Toggle(isOn: $controller.config.autoCheckUpdates) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Automatically Check for Updates on Launch")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Verifies Developer ID TeamIdentifier (\(ZeusUpdater.defaultExpectedTeamIdentifier)) and Gatekeeper before installing.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.autoCheckUpdates) { _, _ in controller.saveConfig() }

                HStack(spacing: 10) {
                    Text(controller.updateStatus.summaryText)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(ZeusTheme.textSecondary)
                        .lineLimit(2)

                    Spacer()

                    Button("Check Now") {
                        Task { await controller.checkForUpdates(userInitiated: true) }
                    }
                    .controlSize(.small)
                    .disabled(controller.updateStatus.blocksUpdateCheck)

                    if case let .updateAvailable(info) = controller.updateStatus {
                        Button("Install v\(info.version)") {
                            Task { await controller.installAvailableUpdate() }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    } else if case let .installedReadyToRelaunch(_, bundlePath) = controller.updateStatus {
                        Button("Relaunch Zeus") {
                            controller.relaunchApp(bundlePath: bundlePath)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }

                if let updateError = controller.lastUpdateErrorMessage {
                    Text(updateError)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(ZeusTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: - 2. Voice & Audio

    private var voiceAudioPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            settingsCard(title: "Speech Decision Model (Cheap Tier)", subtitle: "Fast local classifier answering: is this speech for me, is the user done, and is the instruction risky — before a planner runs.") {
                Toggle(isOn: $controller.config.decisionModelEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Enable Decision Model Filtering")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Ignores background chatter in live voice mode, steers active tasks to finish when you say “that’s all”, and logs risky instructions.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.decisionModelEnabled) { _, _ in controller.saveConfig() }

                HStack(spacing: 10) {
                    Text("Addressed threshold")
                        .font(.system(size: 12))
                    Slider(value: $controller.config.decisionModelThreshold, in: 0.3...0.9, step: 0.05)
                    Text(String(format: "%.2f", controller.config.decisionModelThreshold))
                        .font(.system(size: 11.5, design: .monospaced))
                        .frame(width: 36, alignment: .trailing)
                }
                .onChange(of: controller.config.decisionModelThreshold) { _, _ in controller.saveConfig() }

                Toggle("Use local Ollama first-token logprob confidence when rules are uncertain", isOn: $controller.config.decisionModelUseOllama)
                    .onChange(of: controller.config.decisionModelUseOllama) { _, _ in controller.saveConfig() }
                TextField("Ollama decision model", text: $controller.config.decisionModelOllamaModel)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11.5, design: .monospaced))
                    .onSubmit { controller.saveConfig() }
            }

            settingsCard(title: "Skydive Neural Voice Engine", subtitle: "Choose local MLX synthesis on Apple Silicon, Fish Audio Cloud, or Apple System Voice.") {
                Picker("Voice Engine", selection: $controller.config.voiceEngine) {
                    ForEach(VoiceEngineKind.allCases) { engine in
                        Text(engine.displayName).tag(engine)
                    }
                }
                .onChange(of: controller.config.voiceEngine) { _, _ in controller.saveConfig() }

                Picker("Voice Preset", selection: $controller.config.voiceName) {
                    ForEach(NeuralVoicePreset.all) { preset in
                        Text("\(preset.displayName) — \(preset.styleNote)").tag(preset.id)
                    }
                }
                .onChange(of: controller.config.voiceName) { _, _ in controller.saveConfig() }

                HStack(spacing: 8) {
                    Picker("Microphone Input", selection: $controller.config.voiceInputDeviceUID) {
                        Text("System Default Microphone").tag("")
                        ForEach(controller.availableAudioInputs) { device in
                            Text(device.name).tag(device.uid)
                        }
                    }
                    .onChange(of: controller.config.voiceInputDeviceUID) { _, _ in controller.saveConfig() }

                    Button {
                        controller.refreshAudioInputs()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .controlSize(.small)
                    .help("Refresh CoreAudio input devices")
                }

                Toggle(isOn: $controller.config.enableHardwareAEC) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Hardware Echo Cancellation (Apple VPIO)")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Suppresses speaker playback and background media via AVAudioInputNode voice processing while listening.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.enableHardwareAEC) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.useLiveMultimodalSocket) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Live Duplex Audio+Video Socket (Gemini Live / OpenAI Realtime)")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("When a Gemini or OpenAI key is stored, streams 1 fps screen video + live PCM audio directly over WebSocket with instant barge-in.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.useLiveMultimodalSocket) { _, _ in controller.saveConfig() }

                HStack(spacing: 12) {
                    Text("Speech Speed")
                        .font(.system(size: 12.5, weight: .medium))
                    Slider(value: $controller.config.voiceSpeechRate, in: 0.80...1.35, step: 0.05)
                        .onChange(of: controller.config.voiceSpeechRate) { _, _ in controller.saveConfig() }
                    Text(String(format: "%.2f×", controller.config.voiceSpeechRate))
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundStyle(ZeusTheme.electricGold)
                        .frame(width: 48, alignment: .trailing)
                }

                Toggle(isOn: Binding(
                    get: { !controller.config.voiceSpeakBackEnabled },
                    set: { silent in
                        controller.config.voiceSpeakBackEnabled = !silent
                        controller.saveConfig()
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Silent Act Mode (I Talk, Zeus Acts — Speak Back Off by default)")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Zeus listens and executes silently without launching local TTS. Turn off to have Zeus speak answers aloud.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }

                Toggle(isOn: $controller.config.useLiveOnDeviceSpeech) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Live On-Device Streaming Speech")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Streams partial words directly into the top pill in real time as you speak using on-device recognition.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.useLiveOnDeviceSpeech) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.playSoundCues) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Skydive Sound Cues")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Plays subtle non-verbal audio ticks when listening starts, actions click, approvals pause, or tasks finish.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.playSoundCues) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.voiceLiveAutoEndpoint) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Live Auto-Endpoint VAD & Instant Barge-In")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Keep mic open hands-free: speak naturally to steer, approve, or interrupt Zeus mid-sentence.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.voiceLiveAutoEndpoint) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.autoYieldMicToOtherApps) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Auto-Yield Mic to Calls & Dictation Apps")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Automatically pauses hands-free listening when FaceTime, Zoom, Voice Memos, or dictation apps use the microphone.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.autoYieldMicToOtherApps) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.adaptiveNoiseFloorVAD) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Adaptive Room Noise-Floor VAD")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Tracks a rolling 3-second quietest floor so fans or videos never lock hands-free listening open.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.adaptiveNoiseFloorVAD) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.preferParakeetSTT) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Prefer NVIDIA Parakeet MLX STT (8-bit)")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Uses warm local parakeet-tdt-0.6b-v2 on Apple Silicon when installed, falling back seamlessly to Whisper.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.preferParakeetSTT) { _, _ in controller.saveConfig() }

                if controller.config.provider == .chatgptCLI || controller.config.provider == .claudeCodeCLI {
                    let isCodex = controller.config.provider == .chatgptCLI
                    let installed = isCodex
                        ? (ChatGPTCodexCLIClient.locateBinary() != nil)
                        : (ClaudeCodeCLIClient.locateBinary() != nil)
                    HStack(spacing: 8) {
                        statusPill(
                            label: isCodex
                                ? (installed ? "Codex CLI detected (uses `codex login`)" : "Codex CLI not found in PATH")
                                : (installed ? "Claude CLI detected (uses `claude` login)" : "Claude CLI not found in PATH"),
                            ok: installed
                        )
                        Spacer()
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        Task { await controller.testCurrentVoice() }
                    } label: {
                        HStack(spacing: 6) {
                            if controller.isTestingVoice {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "play.fill")
                            }
                            Text("Test Voice")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ZeusTheme.electricGold)
                    .disabled(controller.isTestingVoice)

                    if controller.isSpeakingVoice {
                        Button("Stop") {
                            controller.interruptSpeaking()
                        }
                        .buttonStyle(.bordered)
                        .tint(ZeusTheme.speakingCyan)
                    }

                    if let msg = controller.lastVoiceTestMessage {
                        Text(msg)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(msg.hasPrefix("Error") ? ZeusTheme.warning : ZeusTheme.guide)
                            .lineLimit(2)
                    }
                }
            }

            settingsCard(title: "Custom Voice Cloning Reference (Optional)", subtitle: "Supply a short 5–15s reference WAV and its exact transcript for local Fish S2 / Chatterbox cloning.") {
                TextField("Reference WAV path (e.g. ~/Voices/ref.wav)", text: $controller.config.voiceCustomReferenceAudioPath)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { controller.saveConfig() }
                    .onChange(of: controller.config.voiceCustomReferenceAudioPath) { _, _ in controller.saveConfig() }

                TextField("Reference audio transcript text…", text: $controller.config.voiceCustomReferenceText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { controller.saveConfig() }
                    .onChange(of: controller.config.voiceCustomReferenceText) { _, _ in controller.saveConfig() }
            }

            settingsCard(title: "Fish Audio Live 3 Private Agent & Cloud", subtitle: "Private Live 3 agent setup & verification (zero-recording, client-tools only) with live audio over Fish Realtime WebSocket. Key stored in Keychain under `fish_audio`.") {
                HStack(spacing: 8) {
                    SecureField("Fish Audio API Key (Keychain)", text: $uiState.fishAPIKeyField)
                        .textFieldStyle(.roundedBorder)
                    Button("Save") {
                        do {
                            try controller.keychainStore.saveSecret(uiState.fishAPIKeyField, account: "fish_audio")
                            uiState.fishKeyStatusMessage = "Saved in Keychain."
                            controller.refreshNeuralVoiceStatus()
                        } catch {
                            uiState.fishKeyStatusMessage = error.localizedDescription
                        }
                    }
                    .disabled(uiState.fishAPIKeyField.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button("Clear") {
                        uiState.fishAPIKeyField = ""
                        try? controller.keychainStore.deleteSecret(account: "fish_audio")
                        uiState.fishKeyStatusMessage = "Cleared."
                        controller.refreshNeuralVoiceStatus()
                    }
                }

                if let msg = uiState.fishKeyStatusMessage {
                    Text(msg)
                        .font(.system(size: 11))
                        .foregroundStyle(ZeusTheme.guide)
                }

                HStack(spacing: 12) {
                    Picker("Cloud Model", selection: $controller.config.fishAudioModel) {
                        ForEach(Self.fishCloudModels, id: \.id) { item in
                            Text(item.label).tag(item.id)
                        }
                    }
                    .onChange(of: controller.config.fishAudioModel) { _, _ in controller.saveConfig() }

                    TextField("Reference Voice ID (optional)", text: $controller.config.fishAudioVoiceID)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: controller.config.fishAudioVoiceID) { _, _ in controller.saveConfig() }
                }

                TextField("Private Live 3 Agent ID (auto-filled by Setup)", text: $controller.config.fishAgentID)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11.5, design: .monospaced))
                    .onSubmit { controller.saveConfig() }
                    .onChange(of: controller.config.fishAgentID) { _, _ in controller.saveConfig() }

                HStack(spacing: 10) {
                    Button {
                        Task { await controller.setupFishLive3Agent() }
                    } label: {
                        if controller.isSettingUpFishAgent {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Setup Private Agent")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ZeusTheme.electricGold)
                    .controlSize(.small)
                    .disabled(controller.isSettingUpFishAgent)

                    Button {
                        Task { await controller.refreshFishVoiceLibrary() }
                    } label: {
                        if controller.isLoadingFishVoices {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Load Voices")
                        }
                    }
                    .controlSize(.small)
                    .disabled(controller.isLoadingFishVoices)

                    if let agentMsg = controller.fishAgentStatusMessage {
                        Text(agentMsg)
                            .font(.system(size: 11))
                            .foregroundStyle(agentMsg.hasPrefix("Error:") ? ZeusTheme.warning : ZeusTheme.guide)
                            .lineLimit(2)
                    }
                }

                if let lib = controller.fishVoiceLibrary {
                    Picker("Fish Voice Catalog", selection: $controller.config.fishAudioVoiceID) {
                        Text("Account Default").tag("")
                        ForEach(lib.mine) { voice in
                            Text("[Clone] \(voice.name)").tag(voice.id)
                        }
                        ForEach(lib.stock) { voice in
                            Text("[Official] \(voice.name)").tag(voice.id)
                        }
                    }
                    .onChange(of: controller.config.fishAudioVoiceID) { _, _ in controller.saveConfig() }
                }
            }

            settingsCard(title: "SSD Neural Voice & Whisper Readiness", subtitle: "Live inspection of local MLX runtime, cached Hugging Face weights on XS1000, and speech recognition.") {
                let status = controller.neuralVoiceStatus
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 8)], spacing: 8) {
                    statusPill(label: "MLX Python", ok: status.venvPythonPath != nil)
                    statusPill(label: "TTS Worker", ok: status.workerScriptPath != nil)
                    statusPill(label: "Fish S2 8-bit", ok: status.fishS2Cached)
                    statusPill(label: "Kokoro 82M", ok: status.kokoroCached)
                    statusPill(label: "Chatterbox 8-bit", ok: status.chatterboxCached)
                    statusPill(label: "Fish Cloud Key", ok: status.fishCloudKeyPresent)
                    statusPill(label: "Fish Private Agent", ok: !controller.config.fishAgentID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    statusPill(label: "Whisper CLI", ok: controller.whisperStatus.cliPath != nil)
                    statusPill(label: "Whisper Models (\(controller.whisperStatus.modelPaths.count))", ok: !controller.whisperStatus.modelPaths.isEmpty)
                    statusPill(label: "Apple Speech", ok: controller.whisperStatus.appleSpeechAvailable)
                    statusPill(label: "Parakeet MLX", ok: controller.whisperStatus.parakeetAvailable)
                }

                HStack {
                    Button("Refresh Voice Status") {
                        Task { await controller.refreshReadiness() }
                    }
                    .controlSize(.small)
                    Spacer()
                }
            }
        }
    }

    // MARK: - 3. Models & Fallbacks

    private var modelsFallbacksPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            settingsCard(title: "Primary Vision Model", subtitle: "Select your primary multimodal planner and store credentials in macOS Keychain.") {
                Picker("Primary Provider", selection: Binding(
                    get: { controller.config.provider },
                    set: { prov in
                        controller.selectProvider(prov)
                        uiState.apiKeyField = controller.keychainStore.loadKey(for: prov, allowInteractiveUI: false) ?? ""
                        uiState.keyStatusMessage = nil
                    }
                )) {
                    ForEach(ProviderKind.allCases) { p in
                        Text(p.displayName).tag(p)
                    }
                }

                let available = ModelCatalog.models(
                    for: controller.config.provider,
                    includeNonVision: controller.config.showNonVisionModels,
                    discoveredOllamaModels: controller.ollamaModels,
                    discoveredFreeLLMModels: controller.freeLLMModels,
                    discoveredLMStudioModels: controller.lmStudioModels
                )
                Picker("Primary Model", selection: $controller.config.model) {
                    ForEach(available) { m in
                        Text("\(m.id) — \(m.displayName)").tag(m.id)
                    }
                    if !available.contains(where: { $0.id == controller.config.model }) {
                        Text(controller.config.model).tag(controller.config.model)
                    }
                }
                .onChange(of: controller.config.model) { _, _ in controller.saveConfig() }

                Toggle("Show text-only / non-vision models", isOn: $controller.config.showNonVisionModels)
                    .onChange(of: controller.config.showNonVisionModels) { _, _ in controller.saveConfig() }

                if controller.config.provider == .custom {
                    TextField("Custom Base URL", text: $controller.config.customBaseURL)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { controller.saveConfig() }
                        .onChange(of: controller.config.customBaseURL) { _, _ in controller.saveConfig() }
                }

                if controller.readiness?.ready == false, let suggestion = controller.readyFallbackSuggestion {
                    HStack(spacing: 8) {
                        Image(systemName: "bolt.circle.fill")
                            .foregroundStyle(ZeusTheme.electricGold)
                        Text("No \(controller.config.provider.displayName) key yet — \(suggestion.displayLabel) is ready now.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(ZeusTheme.textPrimary)
                        Spacer()
                        Button("Switch to \(suggestion.displayLabel)") {
                            controller.switchToReadyFallbackBackend()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(ZeusTheme.electricGold)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(ZeusTheme.electricGold.opacity(0.10))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(ZeusTheme.electricGold.opacity(0.30), lineWidth: 1)
                            )
                    )
                }

                if controller.config.provider.requiresAPIKey {
                    HStack(spacing: 8) {
                        SecureField("API Key (Keychain)", text: $uiState.apiKeyField)
                            .textFieldStyle(.roundedBorder)
                        Button("Save") {
                            guard !uiState.apiKeyField.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                                uiState.keyStatusMessage = "API key cannot be empty."
                                return
                            }
                            if let mismatch = APIKeyOwner.mismatch(key: uiState.apiKeyField, provider: controller.config.provider) {
                                uiState.keyStatusMessage = mismatch
                                return
                            }
                            do {
                                try controller.keychainStore.saveKey(uiState.apiKeyField, for: controller.config.provider)
                                uiState.keyStatusMessage = "Saved in Keychain."
                            } catch {
                                uiState.keyStatusMessage = error.localizedDescription
                            }
                        }
                        Button("Clear") {
                            do {
                                try controller.keychainStore.deleteKey(for: controller.config.provider)
                                uiState.apiKeyField = ""
                                uiState.keyStatusMessage = "Cleared."
                            } catch {
                                uiState.keyStatusMessage = "Could not clear key: \(error.localizedDescription)"
                            }
                        }
                        .accessibilityLabel("Clear primary provider API key")
                    }
                    if let keyMsg = uiState.keyStatusMessage {
                        Text(keyMsg)
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.guide)
                    }
                }

                if controller.config.provider == .chatgptCLI || controller.config.provider == .claudeCodeCLI {
                    let isCodex = controller.config.provider == .chatgptCLI
                    let installed = isCodex
                        ? (ChatGPTCodexCLIClient.locateBinary() != nil)
                        : (ClaudeCodeCLIClient.locateBinary() != nil)
                    HStack(spacing: 8) {
                        statusPill(
                            label: isCodex
                                ? (installed ? "Codex CLI detected (uses `codex login`)" : "Codex CLI not found in PATH")
                                : (installed ? "Claude CLI detected (uses `claude` login)" : "Claude CLI not found in PATH"),
                            ok: installed
                        )
                        Spacer()
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        Task { await controller.testProviderPing() }
                    } label: {
                        if controller.isPinging {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Test Connection")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ZeusTheme.electricGold)
                    .disabled(controller.isPinging)

                    if let msg = controller.lastPingMessage {
                        Text(msg)
                            .font(.system(size: 11.5))
                            .foregroundStyle(msg.hasPrefix("Error:") ? ZeusTheme.warning : ZeusTheme.guide)
                            .lineLimit(2)
                    }
                }

                HStack(spacing: 8) {
                    statusPill(
                        label: "Ollama (\(controller.ollamaModels.filter(\.supportsVision).count) VL)",
                        ok: controller.ollamaReachable
                    )
                    statusPill(
                        label: "FreeLLMAPI :31415 (\(controller.freeLLMModels.count))",
                        ok: controller.freeLLMReachable
                    )
                    statusPill(
                        label: "LM Studio :1234 (\(controller.lmStudioModels.count))",
                        ok: controller.lmStudioReachable
                    )
                    Spacer()
                    Button("Rediscover") {
                        Task { await controller.refreshReadiness() }
                    }
                    .controlSize(.small)
                }

                Text(controller.config.provider.privacyDisclosure(baseURL: controller.config.resolvedBaseURL()))
                    .font(.system(size: 11.5))
                    .foregroundStyle(ZeusTheme.textSecondary)
            }

            settingsCard(title: "Dexter-1-0.8B Local Motor Daemon (Optional)", subtitle: "Connect an external Steelman Labs `dexter-server` (`ws://127.0.0.1:8765/ws`) for local high-rate pointer trajectories.") {
                HStack(spacing: 8) {
                    TextField("ws://127.0.0.1:8765/ws", text: $controller.config.dexterServerURL)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { controller.saveConfig() }
                        .onChange(of: controller.config.dexterServerURL) { _, _ in controller.saveConfig() }

                    Button {
                        Task { await controller.probeDexterServer() }
                    } label: {
                        if controller.isTestingDexter {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Test Dexter")
                        }
                    }
                    .controlSize(.small)
                    .disabled(controller.isTestingDexter || controller.config.dexterServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if let dexterMsg = controller.dexterStatusMessage {
                    Text(dexterMsg)
                        .font(.system(size: 11.5))
                        .foregroundStyle(dexterMsg.hasPrefix("Error:") ? ZeusTheme.warning : ZeusTheme.guide)
                }
            }

            settingsCard(title: "Local Grounding, OpenAI Responses & Verifier", subtitle: "DeskDive-inspired acceleration and safety checks running locally on Apple Silicon.") {
                Toggle(isOn: $controller.config.useOpenAIResponsesAPI) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("OpenAI Stateful Responses API (/v1/responses)")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Chains previous_response_id across OpenAI steps to cut multi-turn payload size.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.useOpenAIResponsesAPI) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.enableLocalROIGrounder) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Apple Silicon Local ROI Grounder (Ollama)")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Routes unresolved visual queries to local \(controller.config.localGrounderModel) on Ollama before failing.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.enableLocalROIGrounder) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.enableVisualActionVerifier) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Conditional Before/After Action Verifier")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Flags unchanged UI steps in 0 ms and escalates ambiguous clicks when local grounding is enabled.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.enableVisualActionVerifier) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.useWarmCLISessions) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Warm Persistent CLI Sessions (Claude / Codex)")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Keeps locked-down `claude stream-json` processes warm across turns to skip cold-start latency.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.useWarmCLISessions) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.escalateModelOnStuck) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Auto-Escalate to Stronger Model When Stuck")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Automatically promotes to Opus / GPT-6.1 Terra / next fallback after repeated unchanged steps.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.escalateModelOnStuck) { _, _ in controller.saveConfig() }
            }

            settingsCard(title: "Google Gemini Decision 2 (Fast Judge & Daily Budget)", subtitle: "Zero-output-token safety, click, injection, and voice-intent classifier backed by a shared persistent UTC daily cap.") {
                Toggle("Enable Gemini Decision 2 Fast Judge", isOn: $controller.config.decision2Enabled)
                    .onChange(of: controller.config.decision2Enabled) { _, _ in controller.saveConfig() }

                Toggle("Use Decision 2 for Ambiguous Voice Intent", isOn: $controller.config.decision2ForVoiceIntent)
                    .onChange(of: controller.config.decision2ForVoiceIntent) { _, _ in controller.saveConfig() }

                HStack(spacing: 10) {
                    Text("Daily cap")
                        .font(.system(size: 12))
                    Slider(value: $controller.config.decision2DailyBudgetUSD, in: 0.05...5.00, step: 0.05)
                    Text(String(format: "$%.2f/day", controller.config.decision2DailyBudgetUSD))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(ZeusTheme.electricGold)
                        .frame(width: 72, alignment: .trailing)
                }
                .onChange(of: controller.config.decision2DailyBudgetUSD) { _, _ in controller.saveConfig() }

                HStack(spacing: 8) {
                    Text(String(format: "Spent today (UTC): $%.4f / $%.2f", controller.decision2SpentTodayUSD, controller.config.decision2DailyBudgetUSD))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(ZeusTheme.textSecondary)
                    Spacer()
                    statusPill(label: "Google AI Key", ok: controller.decision2KeyPresent)
                    Button("Refresh") {
                        Task { await controller.refreshDecision2Status() }
                    }
                    .controlSize(.small)
                }

                HStack(spacing: 8) {
                    SecureField("GOOGLE_API_KEY / GEMINI_API_KEY (Keychain)", text: $uiState.geminiAPIKeyField)
                        .textFieldStyle(.roundedBorder)
                    Button("Save") {
                        do {
                            try controller.keychainStore.saveKey(uiState.geminiAPIKeyField, for: .gemini)
                            uiState.geminiKeyStatusMessage = "Saved in Keychain."
                            Task { await controller.refreshDecision2Status() }
                        } catch {
                            uiState.geminiKeyStatusMessage = error.localizedDescription
                        }
                    }
                    .disabled(uiState.geminiAPIKeyField.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button("Clear") {
                        uiState.geminiAPIKeyField = ""
                        try? controller.keychainStore.deleteKey(for: .gemini)
                        uiState.geminiKeyStatusMessage = "Cleared."
                        Task { await controller.refreshDecision2Status() }
                    }
                }

                if let gMsg = uiState.geminiKeyStatusMessage {
                    Text(gMsg)
                        .font(.system(size: 11))
                        .foregroundStyle(ZeusTheme.guide)
                }
            }

            settingsCard(title: "Automatic Model Fallback Chain", subtitle: "Automatically cascades to the next enabled model on HTTP 429/5xx, timeout, or outage.") {
                HStack {
                    Toggle("Enable Auto-Fallback", isOn: $controller.config.autoFallbackEnabled)
                        .onChange(of: controller.config.autoFallbackEnabled) { _, _ in controller.saveConfig() }
                    Spacer()
                    Button("Restore Defaults") {
                        controller.restoreDefaultFallbacks()
                    }
                    .controlSize(.small)
                    .disabled(controller.config.fallbackChain == ModelFallbackTarget.defaults)
                }

                VStack(spacing: 6) {
                    ForEach(Array(controller.config.fallbackChain.enumerated()), id: \.element.id) { index, target in
                        HStack(spacing: 8) {
                            Text("#\(index + 1)")
                                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(target.enabled ? ZeusTheme.electricGold : ZeusTheme.textMuted)
                                .frame(width: 24, alignment: .leading)

                            Toggle("", isOn: Binding(
                                get: { target.enabled },
                                set: { _ in controller.toggleFallback(id: target.id) }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.mini)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(target.provider.displayName)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(target.enabled ? ZeusTheme.textPrimary : ZeusTheme.textMuted)
                                Text(target.model)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(ZeusTheme.textSecondary)
                                    .lineLimit(1)
                            }

                            Spacer()

                            Button {
                                controller.moveFallback(from: index, to: index - 1)
                            } label: {
                                Image(systemName: "chevron.up")
                                    .font(.system(size: 10, weight: .bold))
                            }
                            .buttonStyle(.borderless)
                            .disabled(index == 0)

                            Button {
                                controller.moveFallback(from: index, to: index + 1)
                            } label: {
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 10, weight: .bold))
                            }
                            .buttonStyle(.borderless)
                            .disabled(index == controller.config.fallbackChain.count - 1)

                            Button(role: .destructive) {
                                controller.removeFallback(id: target.id)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 11))
                                    .foregroundStyle(ZeusTheme.warning)
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(ZeusTheme.obsidianNight.opacity(0.75))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(ZeusTheme.obsidianBorder, lineWidth: 0.9)
                                )
                        )
                    }
                }

                Divider()
                    .overlay(ZeusTheme.obsidianBorder)

                HStack(spacing: 8) {
                    Picker("Provider", selection: Binding(
                        get: { uiState.newFallbackProvider },
                        set: { prov in
                            uiState.newFallbackProvider = prov
                            uiState.newFallbackModel = prov.defaultModel
                        }
                    )) {
                        ForEach(ProviderKind.allCases.filter { $0 != .demo }) { p in
                            Text(p.displayName).tag(p)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 170)

                    let quickModels = ModelCatalog.models(
                        for: uiState.newFallbackProvider,
                        includeNonVision: false,
                        discoveredOllamaModels: controller.ollamaModels,
                        discoveredFreeLLMModels: controller.freeLLMModels,
                        discoveredLMStudioModels: controller.lmStudioModels
                    )
                    if !quickModels.isEmpty {
                        Picker("Model", selection: $uiState.newFallbackModel) {
                            ForEach(quickModels) { m in
                                Text(m.id).tag(m.id)
                            }
                            if !quickModels.contains(where: { $0.id == uiState.newFallbackModel }) {
                                Text(uiState.newFallbackModel).tag(uiState.newFallbackModel)
                            }
                        }
                        .labelsHidden()
                    } else {
                        TextField("Model ID", text: $uiState.newFallbackModel)
                            .textFieldStyle(.roundedBorder)
                    }

                    Button("Add") {
                        controller.addFallback(provider: uiState.newFallbackProvider, model: uiState.newFallbackModel)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ZeusTheme.electricGold)
                    .disabled(uiState.newFallbackModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    // MARK: - 4. Safety & Shield

    private var safetyShieldPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            settingsCard(title: "Safety Gate & Automation Guardrails", subtitle: "Configure confirmation gates, step budgets, and perception channels.") {
                Picker("Review Gate", selection: $controller.config.reviewMode) {
                    ForEach(ReviewMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .onChange(of: controller.config.reviewMode) { _, _ in controller.saveConfig() }

                if controller.config.reviewMode == .never {
                    Toggle(isOn: Binding(
                        get: { controller.config.allowDestructiveInNeverMode },
                        set: { enabled in
                            if enabled {
                                uiState.confirmFullAutonomy = true
                            } else {
                                controller.config.allowDestructiveInNeverMode = false
                                controller.saveConfig()
                            }
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Full Autonomous Control (Skip All Approval Prompts)")
                                .font(.system(size: 12, weight: .semibold))
                            Text("Execute destructive/close/send actions without asking for confirmation. Esc×2 emergency stop and Privacy Blackout apps stay active.")
                                .font(.system(size: 10.5))
                                .foregroundStyle(ZeusTheme.textSecondary)
                        }
                    }
                    .accessibilityLabel("Allow destructive actions without approval")
                    .confirmationDialog(
                        "Allow destructive actions without approval?",
                        isPresented: $uiState.confirmFullAutonomy,
                        titleVisibility: .visible
                    ) {
                        Button("Enable Full Autonomous Control", role: .destructive) {
                            controller.config.allowDestructiveInNeverMode = true
                            controller.saveConfig()
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Zeus may close, delete, or send without asking. Esc×2 and Privacy Blackout remain active.")
                    }
                }

                Stepper("Max Steps per Task: \(controller.config.maxSteps)", value: $controller.config.maxSteps, in: 1...50)
                    .onChange(of: controller.config.maxSteps) { _, _ in controller.saveConfig() }

                Toggle("Include Accessibility Tree Context", isOn: $controller.config.includeAccessibilityContext)
                    .onChange(of: controller.config.includeAccessibilityContext) { _, _ in controller.saveConfig() }

                Toggle("Show Set-of-Marks (#1, #2) Overlay", isOn: $controller.config.showSetOfMarksOverlay)
                    .onChange(of: controller.config.showSetOfMarksOverlay) { _, _ in controller.saveConfig() }

                Toggle("Background AX Clicks & Typing (No Cursor Move When Possible)", isOn: $controller.config.preferBackgroundAXClicks)
                    .onChange(of: controller.config.preferBackgroundAXClicks) { _, _ in controller.saveConfig() }

                Toggle("Fast-Path 0ms Command Routing (Open / Scroll / Hotkey)", isOn: $controller.config.fastCommandRoutingEnabled)
                    .onChange(of: controller.config.fastCommandRoutingEnabled) { _, _ in controller.saveConfig() }
            }

            settingsCard(title: "Privacy Blackout Shield", subtitle: "Excluded at the ScreenCaptureKit compositor level so sensitive apps never appear in captures.") {
                Toggle(isOn: $controller.config.incognitoShieldEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Live Incognito & Private Browser Shield")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Password vaults are always excluded unconditionally. When enabled, private/incognito browser windows dynamically update SCStream.updateContentFilter mid-stream. Local prompt-injection detection (SafetyGate.detectPromptInjection) stays active automatically.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.incognitoShieldEnabled) { _, _ in controller.saveConfig() }

                Divider().overlay(Color.white.opacity(0.08))

                HStack(spacing: 8) {
                    TextField("Add bundle ID (e.g. com.apple.Notes)", text: $uiState.newBlackoutBundleID)
                        .textFieldStyle(.roundedBorder)
                    Button("Add") {
                        let trimmed = uiState.newBlackoutBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty && !controller.config.privacyBlackoutBundleIDs.contains(trimmed) {
                            controller.config.privacyBlackoutBundleIDs.append(trimmed)
                            controller.saveConfig()
                            uiState.newBlackoutBundleID = ""
                        }
                    }
                    .disabled(uiState.newBlackoutBundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button("Restore Defaults") {
                        controller.restoreDefaultPrivacyBlackoutBundleIDs()
                    }
                    .disabled(controller.config.privacyBlackoutBundleIDs == defaultPrivacyBlackoutBundleIDs)
                }

                VStack(spacing: 5) {
                    ForEach(controller.config.privacyBlackoutBundleIDs, id: \.self) { bundleID in
                        HStack {
                            Image(systemName: "shield.lefthalf.filled")
                                .font(.system(size: 11))
                                .foregroundStyle(ZeusTheme.shield)
                            Text(bundleID)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(ZeusTheme.textPrimary)
                            Spacer()
                            Button("Remove") {
                                controller.config.privacyBlackoutBundleIDs.removeAll { $0 == bundleID }
                                controller.saveConfig()
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(ZeusTheme.warning)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(ZeusTheme.obsidianNight.opacity(0.75))
                        )
                    }
                }
            }
        }
    }

    // MARK: - 5. Memory & Workflows

    private var memoryWorkflowsPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            settingsCard(
                title: "Self-Learning Memory",
                subtitle: "\(uiState.learningMemory.playbooks.count) playbooks · \(uiState.learningMemory.uiAnchors.count) UI anchors · \(uiState.learningMemory.lessons.count) taught rules"
            ) {
                Toggle("Enable Self-Learning Memory (Playbooks, UI Anchors, Corrections)", isOn: $controller.config.selfLearningEnabled)
                    .onChange(of: controller.config.selfLearningEnabled) { _, _ in controller.saveConfig() }

                HStack(spacing: 8) {
                    TextField("Teach Zeus a rule (e.g. Always press C first in Calculator)", text: $uiState.newLessonRule)
                        .textFieldStyle(.roundedBorder)
                    TextField("Bundle ID (opt)", text: $uiState.newLessonAppBundleID)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 135)
                    Button("Teach") {
                        let rule = uiState.newLessonRule.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !rule.isEmpty else { return }
                        _ = try? controller.learningStore.teachLesson(rule, appBundleID: uiState.newLessonAppBundleID)
                        uiState.newLessonRule = ""
                        uiState.newLessonAppBundleID = ""
                        uiState.refreshLearningMemory(using: controller.learningStore)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ZeusTheme.electricGold)
                    .disabled(uiState.newLessonRule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button("Reset") {
                        try? controller.learningStore.reset()
                        controller.refreshWorkflowSuggestions()
                        uiState.refreshLearningMemory(using: controller.learningStore)
                    }
                    .disabled(uiState.learningMemory.playbooks.isEmpty && uiState.learningMemory.uiAnchors.isEmpty && uiState.learningMemory.lessons.isEmpty)
                }

                if uiState.learningMemory.lessons.isEmpty && uiState.learningMemory.playbooks.isEmpty {
                    Text("No learned playbooks or rules yet. Teach a rule above or complete tasks to build memory.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(ZeusTheme.textMuted)
                } else {
                    VStack(spacing: 5) {
                        ForEach(uiState.learningMemory.lessons.prefix(8)) { lesson in
                            HStack {
                                Text("RULE")
                                    .font(.system(size: 9, weight: .heavy, design: .rounded))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(ZeusTheme.electricGold.opacity(0.20)))
                                    .foregroundStyle(ZeusTheme.electricGold)
                                Text("[\(lesson.appBundleID ?? "global")] \(lesson.rule)")
                                    .font(.system(size: 11.5))
                                    .lineLimit(2)
                                Spacer()
                                Button("Remove") {
                                    try? controller.learningStore.deleteLesson(id: lesson.id)
                                    controller.refreshWorkflowSuggestions()
                                    uiState.refreshLearningMemory(using: controller.learningStore)
                                }
                                .buttonStyle(.borderless)
                                .foregroundStyle(ZeusTheme.warning)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(ZeusTheme.obsidianNight.opacity(0.72)))
                        }

                        ForEach(uiState.learningMemory.playbooks.prefix(8)) { pb in
                            HStack {
                                Text("PLAYBOOK")
                                    .font(.system(size: 9, weight: .heavy, design: .rounded))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(ZeusTheme.guide.opacity(0.20)))
                                    .foregroundStyle(ZeusTheme.guide)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(pb.goalPattern).font(.system(size: 11.5)).lineLimit(2)
                                    Text("\(pb.appName) · \(pb.successCount)× · \(Int((pb.successRate * 100).rounded()))% success · \(pb.steps.count) steps")
                                    Text("Last used: \(pb.lastUsedISO8601.prefix(16)) UTC")
                                    if let sid = pb.sourceSessionID {
                                        Text("Session: \(sid.prefix(8))")
                                    }
                                    Text("Steps: \(pb.steps.prefix(5).joined(separator: " → "))").lineLimit(3)
                                }
                                .font(.caption)
                                Spacer()
                                Button("Remove") {
                                    try? controller.learningStore.deletePlaybook(id: pb.id)
                                    controller.refreshWorkflowSuggestions()
                                    uiState.refreshLearningMemory(using: controller.learningStore)
                                }
                                .buttonStyle(.borderless)
                                .foregroundStyle(ZeusTheme.warning)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(ZeusTheme.obsidianNight.opacity(0.72)))
                        }
                    }
                }
            }

            settingsCard(title: "Suggested Workflows (2×+ Repeated Successes)", subtitle: "Error-free playbooks Zeus has completed at least twice, ready to promote to one-click Saved Workflows.") {
                HStack {
                    Spacer()
                    Button("Refresh") {
                        controller.refreshWorkflowSuggestions()
                    }
                    .controlSize(.small)
                }

                if controller.pendingWorkflowSuggestions.isEmpty {
                    Text("Complete a task twice without errors and Zeus will suggest promoting it here.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(ZeusTheme.textMuted)
                } else {
                    VStack(spacing: 6) {
                        ForEach(controller.pendingWorkflowSuggestions.prefix(6)) { suggestion in
                            HStack(spacing: 8) {
                                Text("\(suggestion.successCount)×")
                                    .font(.system(size: 10, weight: .heavy, design: .monospaced))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(ZeusTheme.guide.opacity(0.20)))
                                    .foregroundStyle(ZeusTheme.guide)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(suggestion.name)
                                        .font(.system(size: 12, weight: .semibold))
                                        .lineLimit(1)
                                    Text("\(suggestion.appName) · \(suggestion.steps.count) steps · \(Int((suggestion.successRate * 100).rounded()))% success")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(ZeusTheme.textSecondary)
                                }
                                Spacer()
                                Button("Promote") {
                                    controller.promoteWorkflowSuggestion(suggestion)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(ZeusTheme.electricGold)
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(ZeusTheme.obsidianNight.opacity(0.72)))
                        }
                    }
                }
            }

            settingsCard(title: "Saved Workflows", subtitle: "One-click workflows shown directly on the Zeus Command Bar and Menu Bar.") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        TextField("Workflow name", text: $uiState.newWorkflowName)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 170)
                        Picker("Mode", selection: $uiState.newWorkflowMode) {
                            ForEach(InteractionMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 90)
                        Toggle("Dry Run", isOn: $uiState.newWorkflowDryRun)
                            .toggleStyle(.checkbox)
                        Spacer()
                        Button("Restore Defaults") {
                            uiState.resetWorkflowDraft()
                            controller.restoreDefaultWorkflows()
                        }
                        .controlSize(.small)
                        .disabled(controller.config.workflows == SavedWorkflow.defaults)
                    }

                    HStack(spacing: 8) {
                        TextField("Prompt for Zeus when triggered…", text: $uiState.newWorkflowPrompt)
                            .textFieldStyle(.roundedBorder)
                        if uiState.editingWorkflowID != nil {
                            Button("Cancel") {
                                uiState.resetWorkflowDraft()
                            }
                        }
                        Button(uiState.editingWorkflowID == nil ? "Add Workflow" : "Save") {
                            let review: ReviewMode? = uiState.newWorkflowDryRun ? .dryRun : nil
                            if let editID = uiState.editingWorkflowID {
                                controller.updateWorkflow(
                                    id: editID,
                                    name: uiState.newWorkflowName,
                                    prompt: uiState.newWorkflowPrompt,
                                    mode: uiState.newWorkflowMode,
                                    reviewMode: review
                                )
                            } else {
                                controller.addWorkflow(
                                    name: uiState.newWorkflowName,
                                    prompt: uiState.newWorkflowPrompt,
                                    mode: uiState.newWorkflowMode,
                                    reviewMode: review
                                )
                            }
                            uiState.resetWorkflowDraft()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(ZeusTheme.electricGold)
                        .disabled(
                            uiState.newWorkflowName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                            uiState.newWorkflowPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        )
                    }
                }

                VStack(spacing: 6) {
                    ForEach(controller.config.workflows) { wf in
                        HStack(alignment: .top, spacing: 8) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(wf.name)
                                        .font(.system(size: 12.5, weight: .semibold))
                                    Text(wf.mode.displayName)
                                        .font(.system(size: 9.5, weight: .bold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill((wf.mode == .guide ? ZeusTheme.guide : ZeusTheme.act).opacity(0.18)))
                                        .foregroundStyle(wf.mode == .guide ? ZeusTheme.guide : ZeusTheme.act)
                                    if wf.reviewMode == .dryRun {
                                        Text("Dry Run")
                                            .font(.system(size: 9.5, weight: .bold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Capsule().fill(ZeusTheme.dryRun.opacity(0.18)))
                                            .foregroundStyle(ZeusTheme.dryRun)
                                    }
                                }
                                Text(wf.prompt)
                                    .font(.system(size: 11))
                                    .foregroundStyle(ZeusTheme.textSecondary)
                                    .lineLimit(2)
                            }
                            Spacer()
                            Button {
                                uiState.beginEditingWorkflow(wf)
                            } label: {
                                Image(systemName: "pencil")
                                    .foregroundStyle(ZeusTheme.electricGold)
                            }
                            .buttonStyle(.borderless)
                            .help("Edit workflow")

                            Button(role: .destructive) {
                                if uiState.editingWorkflowID == wf.id {
                                    uiState.resetWorkflowDraft()
                                }
                                controller.deleteWorkflow(id: wf.id)
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(ZeusTheme.warning)
                            }
                            .buttonStyle(.borderless)
                            .help("Delete workflow")
                        }
                        .padding(9)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(ZeusTheme.obsidianNight.opacity(0.72)))
                    }
                }
            }
        }
    }

    // MARK: - 6. MCP & Diagnostics

    private var mcpDiagnosticsPane: some View {
        let binaryPath = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/zeus").path
        let genericJSON = MCPServer.printClientConfigJSON(binaryPath: binaryPath)

        return VStack(alignment: .leading, spacing: 14) {
            settingsCard(title: "Stdio MCP Server Configuration", subtitle: "Copy ready-to-paste client configs for Claude Code, Codex, Cursor, OpenCode, or generic MCP hosts.") {
                ScrollView {
                    Text(genericJSON)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(ZeusTheme.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(height: 108)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(ZeusTheme.obsidianNight.opacity(0.85))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(ZeusTheme.obsidianBorder, lineWidth: 1)
                        )
                )

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 115), spacing: 8)], spacing: 8) {
                    mcpCopyButton(title: "Copy Claude", payload: genericJSON)
                    mcpCopyButton(
                        title: "Copy Codex",
                        payload: """
                        [mcp_servers.zeus]
                        command = "\(binaryPath)"
                        args = ["mcp"]
                        """
                    )
                    mcpCopyButton(title: "Copy Cursor", payload: genericJSON)
                    mcpCopyButton(
                        title: "Copy OpenCode",
                        payload: """
                        {
                          "mcp": {
                            "zeus": {
                              "type": "local",
                              "command": ["\(binaryPath)", "mcp"],
                              "enabled": true
                            }
                          }
                        }
                        """
                    )
                    mcpCopyButton(title: "Generic JSON", payload: genericJSON)
                }

                if let copied = uiState.copiedMCPClient {
                    Text("✓ Copied \(copied) config to clipboard.")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(ZeusTheme.guide)
                }
            }

            settingsCard(title: "Doctor & Smoke Readiness Checklist", subtitle: "Inspect macOS permissions, local neural voice readiness, and full JSON diagnostics.") {
                HStack(spacing: 8) {
                    Button("Refresh Doctor") {
                        Task { await controller.refreshReadiness() }
                    }
                    Button {
                        Task {
                            uiState.isRunningSmoke = true
                            uiState.smokeSummaryOutput = await controller.smokeSummaryJSON()
                            uiState.isRunningSmoke = false
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if uiState.isRunningSmoke {
                                ProgressView().controlSize(.small)
                            }
                            Text("Test Smoke Readiness")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ZeusTheme.electricGold)
                    .disabled(uiState.isRunningSmoke)
                }

                if let readiness = controller.readiness {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 8)], spacing: 8) {
                        statusPill(label: "Screen Recording", ok: readiness.permissions.screenRecording == .granted)
                        statusPill(label: "Accessibility", ok: readiness.permissions.accessibility == .granted)
                        statusPill(label: "Microphone", ok: readiness.permissions.microphone == .granted)
                        statusPill(label: "Provider Key", ok: readiness.credentialPresent || !readiness.provider.requiresAPIKey)
                        statusPill(label: "Whisper STT", ok: readiness.whisper.isReady)
                        statusPill(label: "Local Neural TTS", ok: controller.neuralVoiceStatus.isLocalNeuralReady)
                    }

                    Text("macOS \(readiness.permissions.macOSVersion) · \(readiness.ready ? "All checks passed" : "\(readiness.problems.count) item(s) need attention")")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(readiness.ready ? ZeusTheme.guide : ZeusTheme.dryRun)

                    ForEach(readiness.problems, id: \.self) { problem in
                        Text("• \(problem)")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.dryRun)
                    }
                }

                if let smoke = uiState.smokeSummaryOutput {
                    ScrollView {
                        Text(smoke)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(ZeusTheme.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    }
                    .frame(height: 120)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(ZeusTheme.obsidianNight.opacity(0.85))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(ZeusTheme.obsidianBorder, lineWidth: 1)
                            )
                    )
                }
            }
        }
    }

    // MARK: - 7. History & Audit

    private var historyAuditPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            settingsCard(title: "History Backend & Movie Export", subtitle: "JSONL transcripts stay portable; the optional SQLite index makes search fast across thousands of sessions.") {
                Picker("History Backend", selection: $controller.config.historyBackend) {
                    ForEach(HistoryBackendKind.allCases) { backend in
                        Text(backend.displayName).tag(backend)
                    }
                }
                .onChange(of: controller.config.historyBackend) { _, newValue in
                    controller.saveConfig()
                    if newValue == .sqlite {
                        _ = controller.reindexSQLiteHistory()
                    }
                }
                HStack {
                    Button("Reindex SQLite Now") {
                        _ = controller.reindexSQLiteHistory()
                    }
                    .controlSize(.small)
                    Button("Export Latest Session as Movie") {
                        Task { await controller.exportLatestSessionMovie() }
                    }
                    .controlSize(.small)
                    Spacer()
                }
                if let message = controller.movieExportMessage {
                    Text(message)
                        .font(.system(size: 11))
                        .foregroundStyle(ZeusTheme.textSecondary)
                        .textSelection(.enabled)
                }
            }

            settingsCard(title: "Recent Sessions (Last 8)", subtitle: "Persisted Zeus session transcripts with mode, model, and outcome.") {
                HStack {
                    Button("Open History Console") {
                        controller.requestHistoryConsole()
                    }
                    .controlSize(.small)
                    Spacer()
                    if uiState.isLoadingAudit {
                        ProgressView().controlSize(.small)
                    }
                    Button("Refresh") {
                        Task { await uiState.refreshAuditLog() }
                    }
                    .controlSize(.small)
                }

                if uiState.recentSessions.isEmpty {
                    Text("No persisted session transcripts yet.")
                        .font(.system(size: 12))
                        .foregroundStyle(ZeusTheme.textMuted)
                } else {
                    VStack(spacing: 6) {
                        ForEach(uiState.recentSessions, id: \.sessionID) { session in
                            sessionRow(session)
                        }
                    }
                }
            }

            settingsCard(title: "Redacted Audit Log (Recent 20)", subtitle: "API keys, bearer tokens, and secrets are automatically redacted before display.") {
                if uiState.auditEntries.isEmpty {
                    Text("No sanitized audit entries recorded yet.")
                        .font(.system(size: 12))
                        .foregroundStyle(ZeusTheme.textMuted)
                } else {
                    VStack(spacing: 6) {
                        ForEach(Array(uiState.auditEntries.enumerated()), id: \.offset) { _, entry in
                            auditEntryRow(entry)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 8. Remote Desktop & Export

    private var remoteExportPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            settingsCard(
                title: "Remote Desktop (Skydive RemoteScreen Parity)",
                subtitle: "Pair a phone or tablet browser with a 6-digit code; stream JPEG/H.264/H.265 frames at ≥64 px remote scale and send pointer/keyboard input back."
            ) {
                Toggle(isOn: Binding(
                    get: { controller.config.remoteDesktop.enabled },
                    set: { controller.config.remoteDesktop.enabled = $0 }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Enable Remote Desktop Server")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Runs inside Zeus on the port below, respects Privacy Blackout, and stops when you quit Zeus.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.remoteDesktop.enabled) { _, _ in controller.saveConfig() }

                Picker("Codec", selection: $controller.config.remoteDesktop.codec) {
                    ForEach(RemoteVideoCodec.allCases, id: \.self) { codec in
                        Text(codec.displayName).tag(codec)
                    }
                }
                .onChange(of: controller.config.remoteDesktop.codec) { _, _ in controller.saveConfig() }

                HStack(spacing: 8) {
                    Text("Port")
                        .font(.system(size: 11.5))
                        .foregroundStyle(ZeusTheme.textSecondary)
                        .frame(width: 42, alignment: .leading)
                    TextField("8790", value: $controller.config.remoteDesktop.port, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 76)
                    Text("Scale")
                        .font(.system(size: 11.5))
                        .foregroundStyle(ZeusTheme.textSecondary)
                        .frame(width: 42, alignment: .leading)
                    TextField("1280", value: $controller.config.remoteDesktop.remoteScale, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 76)
                    Text("FPS")
                        .font(.system(size: 11.5))
                        .foregroundStyle(ZeusTheme.textSecondary)
                        .frame(width: 34, alignment: .leading)
                    TextField("12", value: $controller.config.remoteDesktop.fps, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 54)
                    Button("Apply") { controller.saveConfig() }
                        .controlSize(.small)
                }

                Toggle("Require pairing code", isOn: $controller.config.remoteDesktop.requirePairing)
                    .onChange(of: controller.config.remoteDesktop.requirePairing) { _, _ in controller.saveConfig() }
                Toggle("Allow LAN access (all interfaces; pairing always required)", isOn: $controller.config.remoteDesktop.allowLAN)
                    .onChange(of: controller.config.remoteDesktop.allowLAN) { _, _ in controller.saveConfig() }
                Text("LAN/phone access is plain HTTP. For HTTPS, run `\(RemoteDesktopHints.tailscaleServeCommand(port: controller.config.remoteDesktop.port))` with Tailscale and open the Tailscale HTTPS URL.")
                    .font(.system(size: 11))
                    .foregroundStyle(ZeusTheme.textSecondary)
                Toggle("Allow remote pointer & keyboard input", isOn: $controller.config.remoteDesktop.allowRemoteInput)
                    .onChange(of: controller.config.remoteDesktop.allowRemoteInput) { _, _ in controller.saveConfig() }

                if let info = controller.remoteDesktopInfo {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Live at \(info.playerURLString)")
                            .font(.system(size: 11.5, design: .monospaced))
                            .textSelection(.enabled)
                        HStack(spacing: 8) {
                            Text("Pairing code:")
                                .font(.system(size: 11.5))
                                .foregroundStyle(ZeusTheme.textSecondary)
                            Text(info.pairingCode)
                                .font(.system(size: 16, weight: .heavy, design: .monospaced))
                                .foregroundStyle(ZeusTheme.electricGold)
                                .textSelection(.enabled)
                            Button("Copy URL") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(info.playerURLString, forType: .string)
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 9).fill(ZeusTheme.obsidianNight.opacity(0.7)))
                } else if let error = controller.remoteDesktopError {
                    Text(error)
                        .font(.system(size: 11.5))
                        .foregroundStyle(ZeusTheme.warning)
                } else {
                    Text("Enable the server to receive a 6-digit pairing code and open the player URL from any phone or tablet on your network.")
                        .font(.system(size: 11))
                        .foregroundStyle(ZeusTheme.textSecondary)
                }
            }

            settingsCard(title: "Session Movie Export", subtitle: "Render the latest session as a QuickTime .mov with replay cards, optional narration audio, and embedded instructions.") {
                HStack(spacing: 8) {
                    Button("Export Latest Session…") {
                        Task { await controller.exportLatestSessionMovie() }
                    }
                    Spacer()
                }
                if let message = controller.movieExportMessage {
                    Text(message)
                        .font(.system(size: 11))
                        .foregroundStyle(ZeusTheme.textSecondary)
                        .textSelection(.enabled)
                } else {
                    Text("Movies are written to ~/Movies/Zeus. Use `zeus movie --audio <file>` from the CLI to attach a narration track.")
                        .font(.system(size: 11))
                        .foregroundStyle(ZeusTheme.textSecondary)
                }
            }
        }
    }

    // MARK: - Shared UI Components

    private func settingsCard<Content: View>(
        title: String,
        subtitle: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(ZeusTheme.textPrimary)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(ZeusTheme.textSecondary)
            }

            Divider()
                .overlay(ZeusTheme.obsidianBorder)

            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(ZeusTheme.cardGlassFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(ZeusTheme.cardGlassBorder, lineWidth: 1)
        )
    }

    private func hotkeyRow(keys: String, title: String, detail: String) -> some View {
        HStack(spacing: 12) {
            Text(keys)
                .font(.system(size: 11, weight: .heavy, design: .monospaced))
                .foregroundStyle(ZeusTheme.electricGold)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .frame(width: 78)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(ZeusTheme.obsidianNight)
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(ZeusTheme.goldBorder, lineWidth: 1)
                        )
                )

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ZeusTheme.textPrimary)
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(ZeusTheme.textSecondary)
            }
            Spacer()
        }
    }

    private func statusPill(label: String, ok: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle.dashed")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(ok ? ZeusTheme.guide : ZeusTheme.textMuted)
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(ok ? ZeusTheme.textPrimary : ZeusTheme.textSecondary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(ok ? ZeusTheme.guide.opacity(0.11) : ZeusTheme.obsidianNight.opacity(0.72))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(ok ? ZeusTheme.guide.opacity(0.35) : ZeusTheme.obsidianBorder, lineWidth: 0.9)
        )
    }

    private func mcpCopyButton(title: String, payload: String) -> some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(payload, forType: .string)
            uiState.copiedMCP = true
            uiState.copiedMCPClient = title
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 10.5))
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
        }
        .buttonStyle(.bordered)
    }

    private func auditEntryRow(_ entry: AuditEntry) -> some View {
        let verdictTint = auditVerdictColor(entry.verdict)
        let riskTint = auditRiskColor(entry.risk)
        let cleanAction = SettingsUIState.sanitizeAuditText(entry.action)
        let cleanNote = SettingsUIState.sanitizeAuditText(entry.note)

        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("#\(entry.step)")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(ZeusTheme.electricGold)

                Text(entry.verdict.uppercased())
                    .font(.system(size: 9, weight: .heavy))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(verdictTint.opacity(0.20)))
                    .foregroundStyle(verdictTint)

                Text(entry.risk)
                    .font(.system(size: 9, weight: .semibold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(riskTint.opacity(0.18)))
                    .foregroundStyle(riskTint)

                Text("\(entry.durationMs)ms")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(ZeusTheme.textMuted)

                Spacer()

                Text(entry.timestampISO8601)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(ZeusTheme.textMuted)
            }

            Text(cleanAction)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(ZeusTheme.textPrimary)
                .lineLimit(2)

            if !cleanNote.isEmpty {
                Text(cleanNote)
                    .font(.system(size: 10))
                    .foregroundStyle(ZeusTheme.textSecondary)
                    .lineLimit(2)
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(ZeusTheme.obsidianNight.opacity(0.75))
        )
    }

    private func sessionRow(_ session: SessionTranscript) -> some View {
        let outcomeTint = session.outcome == "completed" ? ZeusTheme.guide : ZeusTheme.dryRun
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(session.interactionMode.displayName.uppercased())
                    .font(.system(size: 9, weight: .heavy))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Capsule().fill((session.interactionMode == .guide ? ZeusTheme.guide : ZeusTheme.act).opacity(0.18)))
                    .foregroundStyle(session.interactionMode == .guide ? ZeusTheme.guide : ZeusTheme.act)

                Text(session.outcome.uppercased())
                    .font(.system(size: 9, weight: .heavy))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(outcomeTint.opacity(0.20)))
                    .foregroundStyle(outcomeTint)

                Text("\(session.steps.count) step(s)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(ZeusTheme.textSecondary)

                Spacer()

                Text("\(session.provider.displayName) · \(session.model)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(ZeusTheme.textMuted)
            }

            Text(SettingsUIState.sanitizeAuditText(session.goal))
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(ZeusTheme.textPrimary)
                .lineLimit(1)
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(ZeusTheme.obsidianNight.opacity(0.75))
        )
    }

    private func auditVerdictColor(_ verdict: String) -> Color {
        switch verdict.lowercased() {
        case "executed", "done": ZeusTheme.guide
        case "dry_run": ZeusTheme.dryRun
        case "blocked", "denied": ZeusTheme.warning
        default: ZeusTheme.actCyan
        }
    }

    private func auditRiskColor(_ risk: String) -> Color {
        switch risk.lowercased() {
        case "destructive": ZeusTheme.warning
        case "elevated": ZeusTheme.dryRun
        default: ZeusTheme.shield
        }
    }
}
