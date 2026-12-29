import AppKit
import SwiftUI
import ZeusBrain
import ZeusCore
import ZeusMCP
import ZeusVoice

public enum SettingsPane: String, CaseIterable, Identifiable, Hashable {
    case general
    case models
    case voice
    case safety
    case memory
    case mcp
    case history
    case remote

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .general: "General"
        case .voice: "Voice"
        case .models: "AI Models"
        case .safety: "Safety"
        case .memory: "Memory & Workflows"
        case .mcp: "Connections & Help"
        case .history: "History"
        case .remote: "Remote Control"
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

    @Published public var modelSearch = ""
    @Published public var editingKeyFor: ProviderKind?
    @Published public var newKey = ""
    @Published public var newAddress = ""
    @Published public var showsAdvancedModels = false
    @Published public var showsAdvancedGeneral = false
    @Published public var showsAdvancedVoice = false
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
        .frame(minWidth: 640, idealWidth: 860, minHeight: 440, idealHeight: 660)
        .task {
            await controller.refreshReadiness()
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
                    Text("Zeus Settings")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(ZeusTheme.textPrimary)
                    Text("v\(zeusVersion)")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(ZeusTheme.electricGold.opacity(0.18)))
                        .foregroundStyle(ZeusTheme.electricGold)
                }
                Text("\(controller.modelSwitcher.name(of: controller.config.model, from: controller.config.provider)) · \(controller.config.provider.shortName)")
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
                    Text(readiness.ready ? "Ready" : readiness.problems.count == 1 ? "1 thing to fix" : "\(readiness.problems.count) things to fix")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(readiness.ready ? ZeusTheme.guide : ZeusTheme.dryRun)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Capsule().fill(ZeusTheme.obsidianSurface))
                .overlay(Capsule().stroke(ZeusTheme.cardGlassBorder, lineWidth: 1))
                .help(readiness.problems.joined(separator: "\n"))
            }
            Button("Quit Zeus") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q")
                .controlSize(.small)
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
                    Text(controller.neuralVoiceStatus.isLocalNeuralReady ? "Voice ready" : "Using the macOS voice")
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
            settingsCard(title: "Your instructions and cursor", subtitle: "Zeus follows these instructions in every task.") {
                Picker("Zeus cursor", selection: $controller.config.cursorStyle) {
                    ForEach(ZeusCursorStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .onChange(of: controller.config.cursorStyle) { _, _ in controller.saveConfig() }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Instructions")
                            .font(.system(size: 12.5, weight: .medium))
                        Spacer()
                        Text("\(controller.config.resolvedCustomInstructions.utf8.count * 100 / ZeusConfig.customInstructionsMaxBytes)% full")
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
                        Text("For example: “Always answer in Romanian” or “Prefer keyboard shortcuts”.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(ZeusTheme.textSecondary)
                        Spacer()
                        Button("Save") { controller.saveConfig() }
                            .controlSize(.small)
                    }
                }
            }

            settingsCard(title: "How Zeus works", subtitle: "What Zeus may do on this Mac, and how fast.") {
                Picker("Mode", selection: $controller.config.interactionMode) {
                    ForEach(InteractionMode.allCases) { mode in
                        Text("\(mode.displayName) — \(mode.summary)").tag(mode)
                    }
                }
                .onChange(of: controller.config.interactionMode) { _, _ in controller.saveConfig() }

                Picker("Speed", selection: $controller.config.speedProfile) {
                    ForEach(SpeedProfile.allCases) { profile in
                        Text(profile.displayName).tag(profile)
                    }
                }
                .onChange(of: controller.config.speedProfile) { _, _ in controller.saveConfig() }

                Picker("Pointer movement", selection: $controller.config.mouseSpeed) {
                    ForEach(MouseSpeed.allCases) { speed in
                        Text(speed.displayName).tag(speed)
                    }
                }
                .onChange(of: controller.config.mouseSpeed) { _, _ in controller.saveConfig() }

            }

            settingsCard(title: "On the screen", subtitle: "What you see while Zeus works.") {
                Toggle(isOn: $controller.config.showScreenEdgeGlow) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Glow at the screen edges")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Green while Zeus listens, gold while it works.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.showScreenEdgeGlow) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.showCompanionPointer) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Show Zeus’s own pointer")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Shows where Zeus is about to click.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.showCompanionPointer) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.allowConcurrentLanes) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Work on up to 3 tasks at once")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Zeus plans them together and takes turns with the mouse and keyboard.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.allowConcurrentLanes) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.resumeAfterTakeover) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Continue after I pause")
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
                        Text("Use the camera to see where I look")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Helps with “click that” and “here”. Camera pictures are never saved or sent.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }

                HStack(spacing: 8) {
                    Text(controller.gazeCalibrationSummary)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(ZeusTheme.textSecondary)
                    Spacer()
                    Button("Calibrate…") {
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
                title: "Keyboard shortcuts",
                subtitle: "They work in every app."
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
                    Button("Apply") {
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
                        Text("Take over shortcuts that macOS already uses")
                            .font(.system(size: 12, weight: .medium))
                        Text("Switches off the Spotlight or keyboard-language shortcut that clashes with Zeus, and remembers it so you can give it back.")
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
                        .lineLimit(4)
                    Spacer()
                    if controller.helperAgentStatus.isVersionStale {
                        Button("Update helper") {
                            controller.restartHelperAgent()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(ZeusTheme.electricGold)
                        .controlSize(.small)
                    }
                    if controller.helperAgentStatus.canRestart {
                        Button("Restart helper") {
                            controller.restartHelperAgent()
                        }
                        .controlSize(.small)
                    }
                    Button("Refresh") {
                        controller.refreshHelperAgentStatus()
                    }
                    .controlSize(.small)
                    Button("Give them back") {
                        controller.restoreBorrowedShortcuts()
                    }
                    .controlSize(.small)
                    .disabled(!controller.config.borrowSystemShortcuts && !controller.helperAgentStatus.canRestoreShortcuts)
                }

                let borrowedIDs = Set(controller.helperAgentStatus.borrowedShortcuts.map(\.symbolID))
                let activeConflicts = controller.helperAgentStatus.conflicts.filter { !borrowedIDs.contains($0.symbolID) }

                if !controller.helperAgentStatus.borrowedShortcuts.isEmpty {
                    Text("Taken over from macOS: " + controller.helperAgentStatus.borrowedShortcuts.map { "\($0.name) (\($0.shortcut))" }.joined(separator: ", "))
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
                        Button("Take over these shortcuts") {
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
                    title: "Show or hide Zeus",
                    detail: "Opens the Zeus bar from any app"
                )
                hotkeyRow(
                    keys: ShortcutSpec(shortcut: controller.config.voiceHotkey)?.displaySymbol ?? "⌃Space",
                    title: "Talk to Zeus",
                    detail: "Starts and stops listening"
                )
                hotkeyRow(keys: "Esc × 2", title: "Stop at once", detail: "Stops the task and gives you back the Mac")
                hotkeyRow(keys: "Esc", title: "Clear drawings", detail: "Removes what Zeus drew on the screen")
            }
            .onAppear {
                controller.refreshHelperAgentStatus()
            }

            settingsCard(title: "Start with the Mac", subtitle: "Zeus can be ready as soon as you log in.") {
                LoginItemToggle()
            }

            settingsCard(title: "Updates", subtitle: "Zeus checks that an update is genuine before it installs it.") {
                Toggle(isOn: $controller.config.autoCheckUpdates) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Check for updates when Zeus starts")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Zeus asks before it installs anything.")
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

            advancedSection(isExpanded: $uiState.showsAdvancedGeneral) { advancedGeneralSettings }
        }
    }

    @ViewBuilder private var advancedGeneralSettings: some View {
            settingsCard(title: "How Zeus sees and thinks", subtitle: "The usual choices work well. Change them only to try something out.") {
                Toggle(isOn: $controller.config.deepSeekFastMode) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Faster answers from DeepSeek")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("DeepSeek answers without its long thinking step.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.deepSeekFastMode) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.useStreamingCommands) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Start before the full answer arrives")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Zeus begins the first action while the AI is still writing.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.useStreamingCommands) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.preferAXFirstOnDemandVision) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Read the window before taking a screenshot")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Faster and more private. Zeus takes a screenshot when the AI asks for one, when it is stuck, or for a chart.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.preferAXFirstOnDemandVision) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.showVLMCoordinateGrid) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Add a position grid to screenshots")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Helps some models click in the right place. Only the AI sees the grid.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.showVLMCoordinateGrid) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.letModelSeeDrawings) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Let the AI see what it draws")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Zeus can then correct its own drawings. The Zeus bar itself is never shown to the AI.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.letModelSeeDrawings) { _, _ in controller.saveConfig() }

                Toggle("Read buttons and text from the window", isOn: $controller.config.includeAccessibilityContext)
                    .onChange(of: controller.config.includeAccessibilityContext) { _, _ in controller.saveConfig() }

                Toggle("Show the numbers of buttons on the screen", isOn: $controller.config.showSetOfMarksOverlay)
                    .onChange(of: controller.config.showSetOfMarksOverlay) { _, _ in controller.saveConfig() }

                Toggle("Do simple commands at once, without the AI", isOn: $controller.config.fastCommandRoutingEnabled)
                    .onChange(of: controller.config.fastCommandRoutingEnabled) { _, _ in controller.saveConfig() }
            }
    }

    // MARK: - 2. Voice & Audio

    private var voiceAudioPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            settingsCard(title: "Voice and microphone", subtitle: "How Zeus sounds and which microphone it uses.") {
                Picker("Voice made by", selection: $controller.config.voiceEngine) {
                    ForEach(VoiceEngineKind.allCases) { engine in
                        Text(engine.displayName).tag(engine)
                    }
                }
                .onChange(of: controller.config.voiceEngine) { _, _ in controller.saveConfig() }

                Picker("Voice", selection: $controller.config.voiceName) {
                    ForEach(NeuralVoicePreset.all) { preset in
                        Text("\(preset.displayName) — \(preset.styleNote)").tag(preset.id)
                    }
                }
                .onChange(of: controller.config.voiceName) { _, _ in controller.saveConfig() }

                HStack(spacing: 8) {
                    Picker("Microphone", selection: $controller.config.voiceInputDeviceUID) {
                        Text("The one chosen in macOS").tag("")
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

                HStack(spacing: 12) {
                    Text("Speaking speed")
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
                        Text("Work silently")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Zeus listens and acts without speaking. Turn this off to hear its answers.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }

                Toggle(isOn: $controller.config.useLiveOnDeviceSpeech) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Show my words while I speak")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Your words appear in the Zeus bar as you say them. This happens on this Mac.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.useLiveOnDeviceSpeech) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.playSoundCues) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sounds")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Short sounds when Zeus starts listening, clicks, needs your answer or finishes.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.playSoundCues) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.voiceLiveAutoEndpoint) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Hands-free")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("The microphone stays on, so you can correct, approve or interrupt Zeus at any time.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.voiceLiveAutoEndpoint) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.autoYieldMicToOtherApps) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Stop listening during calls")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Pauses while FaceTime, Zoom, Voice Memos or a dictation app uses the microphone.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.autoYieldMicToOtherApps) { _, _ in controller.saveConfig() }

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
                            Text("Hear the voice")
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

            settingsCard(title: "Use your own voice", subtitle: "Add a recording of 5 to 15 seconds and the exact words in it. Works with the Fish Audio S2 and Chatterbox voices on this Mac.") {
                TextField("Recording, for example ~/Voices/me.wav", text: $controller.config.voiceCustomReferenceAudioPath)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { controller.saveConfig() }
                    .onChange(of: controller.config.voiceCustomReferenceAudioPath) { _, _ in controller.saveConfig() }

                TextField("The words in the recording", text: $controller.config.voiceCustomReferenceText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { controller.saveConfig() }
                    .onChange(of: controller.config.voiceCustomReferenceText) { _, _ in controller.saveConfig() }
            }

            settingsCard(title: "Fish Audio (online voices and conversation)", subtitle: "Needed for Talk mode. This is a paid service. Your key is kept in the macOS Keychain.") {
                HStack(spacing: 8) {
                    SecureField("Fish Audio key", text: $uiState.fishAPIKeyField)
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
                    Picker("Online voice model", selection: $controller.config.fishAudioModel) {
                        ForEach(Self.fishCloudModels, id: \.id) { item in
                            Text(item.label).tag(item.id)
                        }
                    }
                    .onChange(of: controller.config.fishAudioModel) { _, _ in controller.saveConfig() }

                    TextField("Voice ID (optional)", text: $controller.config.fishAudioVoiceID)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: controller.config.fishAudioVoiceID) { _, _ in controller.saveConfig() }
                }

                HStack(spacing: 10) {
                    Button {
                        Task { await controller.refreshFishVoiceLibrary() }
                    } label: {
                        if controller.isLoadingFishVoices {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Load voices")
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
                    Picker("Online voice", selection: $controller.config.fishAudioVoiceID) {
                        Text("Account default").tag("")
                        ForEach(lib.mine) { voice in
                            Text("\(voice.name) (yours)").tag(voice.id)
                        }
                        ForEach(lib.stock) { voice in
                            Text("\(voice.name)").tag(voice.id)
                        }
                    }
                    .onChange(of: controller.config.fishAudioVoiceID) { _, _ in controller.saveConfig() }
                }
            }

            advancedSection(isExpanded: $uiState.showsAdvancedVoice) { advancedVoiceSettings }
        }
    }

    @ViewBuilder private var advancedVoiceSettings: some View {
            settingsCard(title: "Listening", subtitle: "How Zeus hears you.") {
                Toggle(isOn: $controller.config.enableHardwareAEC) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Remove echo")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Zeus does not hear its own voice or your music while it listens.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.enableHardwareAEC) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.adaptiveNoiseFloorVAD) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Adapt to noise in the room")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("A fan or a video does not keep Zeus listening.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.adaptiveNoiseFloorVAD) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.preferParakeetSTT) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Faster speech recognition (Parakeet)")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Runs on this Mac if it is installed. Otherwise Zeus uses Whisper.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.preferParakeetSTT) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.useLiveMultimodalSocket) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Live conversation with Gemini or OpenAI")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Needs a Gemini or OpenAI key. Your voice and one picture of the screen per second are sent to that service while you talk.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.useLiveMultimodalSocket) { _, _ in controller.saveConfig() }
            }

            settingsCard(title: "Is this meant for Zeus?", subtitle: "A quick check of what it heard, before Zeus acts on it.") {
                Toggle(isOn: $controller.config.decisionModelEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Ignore talk that is not meant for Zeus")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Also ends the task when you say “that’s all”, and notes risky requests.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.decisionModelEnabled) { _, _ in controller.saveConfig() }

                HStack(spacing: 10) {
                    Text("How sure Zeus must be")
                        .font(.system(size: 12))
                    Slider(value: $controller.config.decisionModelThreshold, in: 0.3...0.9, step: 0.05)
                    Text(String(format: "%.2f", controller.config.decisionModelThreshold))
                        .font(.system(size: 11.5, design: .monospaced))
                        .frame(width: 36, alignment: .trailing)
                }
                .onChange(of: controller.config.decisionModelThreshold) { _, _ in controller.saveConfig() }

                Toggle("Ask a small model on this Mac when in doubt (needs Ollama)", isOn: $controller.config.decisionModelUseOllama)
                    .onChange(of: controller.config.decisionModelUseOllama) { _, _ in controller.saveConfig() }
                TextField("Ollama decision model", text: $controller.config.decisionModelOllamaModel)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11.5, design: .monospaced))
                    .onSubmit { controller.saveConfig() }
            }

            settingsCard(title: "Voices installed on this Mac", subtitle: "What is ready to use without the internet.") {
                let status = controller.neuralVoiceStatus
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 8)], spacing: 8) {
                    statusPill(label: "MLX Python", ok: status.venvPythonPath != nil)
                    statusPill(label: "TTS Worker", ok: status.workerScriptPath != nil)
                    statusPill(label: "Fish S2 8-bit", ok: status.fishS2Cached)
                    statusPill(label: "Kokoro 82M", ok: status.kokoroCached)
                    statusPill(label: "Chatterbox 8-bit", ok: status.chatterboxCached)
                    statusPill(label: "Fish Cloud Key", ok: status.fishCloudKeyPresent)
                    statusPill(label: "Whisper CLI", ok: controller.whisperStatus.cliPath != nil)
                    statusPill(label: "Whisper Models (\(controller.whisperStatus.modelPaths.count))", ok: !controller.whisperStatus.modelPaths.isEmpty)
                    statusPill(label: "Apple Speech", ok: controller.whisperStatus.appleSpeechAvailable)
                    statusPill(label: "Parakeet MLX", ok: controller.whisperStatus.parakeetAvailable)
                }

                HStack {
                    Button("Look again") {
                        Task { await controller.refreshReadiness() }
                    }
                    .controlSize(.small)
                    Spacer()
                }
            }
    }

    // MARK: - 3. Models & Fallbacks

    private var modelsFallbacksPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            ModelConnectionsView(switcher: controller.modelSwitcher, controller: controller, uiState: uiState)

            settingsCard(title: "Automatic Model Fallback Chain", subtitle: "Automatically cascades to the next enabled model on HTTP 429/5xx, timeout, or outage.") {
                HStack {
                    Toggle("Enable Auto-Fallback", isOn: $controller.config.autoFallbackEnabled)
                        .onChange(of: controller.config.autoFallbackEnabled) { _, _ in controller.saveConfig() }
                    Spacer()
                    Button("Restore the original list") {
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

            advancedSection(isExpanded: $uiState.showsAdvancedModels) { advancedModelSettings }
        }
    }

    @ViewBuilder private var advancedModelSettings: some View {
            settingsCard(title: "Text-only models", subtitle: "They cannot see the screen, so Zeus works less reliably with them.") {
                Toggle("Offer models that cannot see the screen", isOn: $controller.config.showNonVisionModels)
                    .onChange(of: controller.config.showNonVisionModels) { _, _ in controller.saveConfig() }
            }

            settingsCard(title: "Speed and checking", subtitle: "How Zeus saves time and checks its own steps.") {
                Toggle(isOn: $controller.config.useOpenAIResponsesAPI) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Send less to OpenAI")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("OpenAI remembers the earlier steps of a task, so Zeus does not send them again.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.useOpenAIResponsesAPI) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.enableLocalROIGrounder) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Find things on the screen with a model on this Mac")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("When Zeus cannot find something, it asks \(controller.config.localGrounderModel) in Ollama.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.enableLocalROIGrounder) { _, _ in controller.saveConfig() }

                DexterSettingsView(isOn: $controller.config.enableDexterLocator, address: $controller.config.dexterServerURL) { controller.saveConfig() }

                Toggle(isOn: $controller.config.enableVisualActionVerifier) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Check that each step worked")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Zeus compares the screen before and after a step and notices when nothing changed.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.enableVisualActionVerifier) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.useWarmCLISessions) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Keep Claude and ChatGPT ready")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Avoids a new start for every step.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.useWarmCLISessions) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.autoChooseModel) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Let Zeus choose the model for each task")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("By the type of task and by what worked before, among your model and your backups. It never starts with a paid service you did not choose.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.autoChooseModel) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.escalateModelOnStuck) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Use a stronger model when stuck")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("After several steps without progress, Zeus switches to a stronger model or to your next backup.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.escalateModelOnStuck) { _, _ in controller.saveConfig() }
            }

            settingsCard(title: "Second opinion from Gemini", subtitle: "A quick check of risky steps, clicks and voice requests, with a daily limit. Needs a Gemini key.") {
                Toggle("Ask Gemini for a second opinion", isOn: $controller.config.decision2Enabled)
                    .onChange(of: controller.config.decision2Enabled) { _, _ in controller.saveConfig() }

                Toggle("Also when a voice request is unclear", isOn: $controller.config.decision2ForVoiceIntent)
                    .onChange(of: controller.config.decision2ForVoiceIntent) { _, _ in controller.saveConfig() }

                HStack(spacing: 10) {
                    Text("Daily limit")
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
    }

    // MARK: - 4. Safety & Shield

    private var safetyShieldPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            settingsCard(title: "When Zeus asks first", subtitle: "Decide which actions need your approval.") {
                Picker("Ask me", selection: $controller.config.reviewMode) {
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
                            Text("Never ask, even before deleting or sending")
                                .font(.system(size: 12, weight: .semibold))
                            Text("Zeus closes, deletes and sends without your approval. Pressing Esc twice still stops it, and private apps stay hidden.")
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
                        Button("Never ask", role: .destructive) {
                            controller.config.allowDestructiveInNeverMode = true
                            controller.saveConfig()
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Zeus may close, delete, or send without asking. Pressing Esc twice still stops it, and private apps stay hidden.")
                    }
                }

                Toggle(isOn: $controller.config.executorPolicyMode) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Executor mode (5 hard guards only)")
                            .font(.system(size: 12, weight: .semibold))
                        Text("Auto-approves purchases, checkout, mail and form actions within your spend cap. Only wipe/system destruction, spend cap, vault isolation and Esc kill-switch remain.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.executorPolicyMode) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.allowVaultAutofill) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Allow blind vault autofill")
                            .font(.system(size: 12, weight: .medium))
                        Text("Lets Zeus inject Keychain card or OTP slots directly into protected web fields without exposing secrets to the model.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.allowVaultAutofill) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.autoFailoverOnRefusal) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Auto-failover on model refusal")
                            .font(.system(size: 12, weight: .medium))
                        Text("Switches automatically to the next configured fallback model when the primary planner refuses or hits a content filter.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.autoFailoverOnRefusal) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.unlimitedMissionLimits) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Unlimited steps & mission duration")
                            .font(.system(size: 12, weight: .medium))
                        Text("Removes the 50-step and 45-minute ceiling so long negotiations and multi-site missions run until done or stopped.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.unlimitedMissionLimits) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.autoMatchMandates) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Auto-apply matching mandates")
                            .font(.system(size: 12, weight: .medium))
                        Text("Automatically attaches active standing rules from zeus mandate when your request matches them.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.autoMatchMandates) { _, _ in controller.saveConfig() }

                Toggle(isOn: $controller.config.enableOrchestrator) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Enable tool & app orchestrator (T3 Code, CLI, MCP, Shortcuts)")
                            .font(.system(size: 12, weight: .medium))
                        Text("Allows Zeus to run shell commands, T3 Code tasks, registered MCP tools, Shortcuts, and AppleScript directly.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.enableOrchestrator) { _, _ in controller.saveConfig() }

                Stepper(
                    "Most steps in one task: \(controller.config.maxSteps)",
                    value: $controller.config.maxSteps,
                    in: 1...(controller.config.executorPolicyMode ? TaskLimits.executorMostSteps : TaskLimits.mostSteps)
                )
                    .onChange(of: controller.config.maxSteps) { _, _ in controller.saveConfig() }

                Toggle("Click and type without moving your pointer when possible", isOn: $controller.config.preferBackgroundAXClicks)
                    .onChange(of: controller.config.preferBackgroundAXClicks) { _, _ in controller.saveConfig() }

            }

            settingsCard(title: "Private apps", subtitle: "Zeus never takes pictures of these apps.") {
                Toggle(isOn: $controller.config.incognitoShieldEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Hide private browser windows too")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Password apps are always hidden, whatever you choose here.")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                }
                .onChange(of: controller.config.incognitoShieldEnabled) { _, _ in controller.saveConfig() }

                Divider().overlay(Color.white.opacity(0.08))

                HStack(spacing: 8) {
                    TextField("App ID, for example com.apple.Notes", text: $uiState.newBlackoutBundleID)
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

                    Button("Restore the original list") {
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
                            Text(appName(bundleID))
                                .font(.system(size: 12))
                                .foregroundStyle(ZeusTheme.textPrimary)
                                .help(bundleID)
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
                title: "What Zeus has learned",
                subtitle: "\(uiState.learningMemory.playbooks.count) tasks · \(uiState.learningMemory.uiAnchors.count) places on the screen · \(uiState.learningMemory.lessons.count) rules"
            ) {
                Toggle("Learn from my tasks and corrections", isOn: $controller.config.selfLearningEnabled)
                    .onChange(of: controller.config.selfLearningEnabled) { _, _ in controller.saveConfig() }

                HStack(spacing: 8) {
                    TextField("Teach Zeus a rule (e.g. Always press C first in Calculator)", text: $uiState.newLessonRule)
                        .textFieldStyle(.roundedBorder)
                    TextField("App ID (optional)", text: $uiState.newLessonAppBundleID)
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
                    Text("Nothing yet. Teach Zeus a rule above, or let it finish a task.")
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
                                Text("\(lesson.appBundleID.map(appName) ?? "Every app"): \(lesson.rule)")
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
                                Text("TASK")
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

            settingsCard(title: "Suggested workflows", subtitle: "Tasks that worked at least twice. Save one to start it with a click.") {
                HStack {
                    Spacer()
                    Button("Refresh") {
                        controller.refreshWorkflowSuggestions()
                    }
                    .controlSize(.small)
                }

                if controller.pendingWorkflowSuggestions.isEmpty {
                    Text("When a task has worked twice, it appears here.")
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

            settingsCard(title: "Saved workflows", subtitle: "Start them with one click from the Zeus bar or the menu bar.") {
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
                        Toggle("Only show", isOn: $uiState.newWorkflowDryRun)
                            .toggleStyle(.checkbox)
                        Spacer()
                        Button("Restore the original list") {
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
                                        Text("Only show")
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
            BrowserConnectionsView()
            NativeCapabilitiesView()
            settingsCard(title: "Use Zeus from other AI apps", subtitle: "Copy these settings into Claude Code, Codex, Cursor, OpenCode or another app that supports MCP.") {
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
                    mcpCopyButton(title: "Claude Code", payload: genericJSON)
                    mcpCopyButton(
                        title: "Codex",
                        payload: """
                        [mcp_servers.zeus]
                        command = "\(binaryPath)"
                        args = ["mcp"]
                        """
                    )
                    mcpCopyButton(title: "Cursor", payload: genericJSON)
                    mcpCopyButton(
                        title: "OpenCode",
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
                    mcpCopyButton(title: "Other apps", payload: genericJSON)
                }

                if let copied = uiState.copiedMCPClient {
                    Text("✓ Copied \(copied) config to clipboard.")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(ZeusTheme.guide)
                }
            }

            settingsCard(title: "Is everything working?", subtitle: "macOS permissions, the AI service and the voice.") {
                HStack(spacing: 8) {
                    Button("Check again") {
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
                            Text("Full report")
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
                        statusPill(label: "AI service", ok: readiness.credentialPresent || !readiness.provider.requiresAPIKey)
                        statusPill(label: "Speech recognition", ok: readiness.whisper.isReady)
                        statusPill(label: "Voice on this Mac", ok: controller.neuralVoiceStatus.isLocalNeuralReady)
                    }

                    Text("macOS \(readiness.permissions.macOSVersion) · \(readiness.ready ? "Everything works" : "\(readiness.problems.count) to fix")")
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
            settingsCard(title: "Search and video", subtitle: "How Zeus searches your past tasks, and a video of the last one.") {
                Picker("Search", selection: $controller.config.historyBackend) {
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
                    Button("Rebuild the search index") {
                        _ = controller.reindexSQLiteHistory()
                    }
                    .controlSize(.small)
                    Button("Save the last task as a video") {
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

            settingsCard(title: "Last 8 tasks", subtitle: "What you asked, which model worked on it, and how it ended.") {
                HStack {
                    Button("Open full history") {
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
                    Text("No tasks yet.")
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

            settingsCard(title: "Last 20 actions", subtitle: "Keys and passwords that Zeus recognises are hidden.") {
                if uiState.auditEntries.isEmpty {
                    Text("No actions yet.")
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
                title: "Control this Mac from your phone",
                subtitle: "See this Mac in the browser of your phone or tablet, and control it from there."
            ) {
                Toggle(isOn: Binding(
                    get: { controller.config.remoteDesktop.enabled },
                    set: { controller.config.remoteDesktop.enabled = $0 }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Allow remote control")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Private apps stay hidden. It stops when you quit Zeus.")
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

                Toggle("Ask for a 6-digit code", isOn: $controller.config.remoteDesktop.requirePairing)
                    .onChange(of: controller.config.remoteDesktop.requirePairing) { _, _ in controller.saveConfig() }
                Toggle("Allow devices on my network (always asks for the code)", isOn: $controller.config.remoteDesktop.allowLAN)
                    .onChange(of: controller.config.remoteDesktop.allowLAN) { _, _ in controller.saveConfig() }
                Text("This connection is not encrypted, so use it only on a network you trust. For an encrypted one, run `\(RemoteDesktopHints.tailscaleServeCommand(port: controller.config.remoteDesktop.port))` with Tailscale and open the address it gives you.")
                    .font(.system(size: 11))
                    .foregroundStyle(ZeusTheme.textSecondary)
                Toggle("Let the other device click and type", isOn: $controller.config.remoteDesktop.allowRemoteInput)
                    .onChange(of: controller.config.remoteDesktop.allowRemoteInput) { _, _ in controller.saveConfig() }

                if let info = controller.remoteDesktopInfo {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Live at \(info.playerURLString)")
                            .font(.system(size: 11.5, design: .monospaced))
                            .textSelection(.enabled)
                        HStack(spacing: 8) {
                            Text("Code:")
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
                    Text("Turn this on to get a 6-digit code and an address to open on your phone or tablet.")
                        .font(.system(size: 11))
                        .foregroundStyle(ZeusTheme.textSecondary)
                }
            }

            settingsCard(title: "Video of the last task", subtitle: "Saves what Zeus did as a film.") {
                HStack(spacing: 8) {
                    Button("Save as a video…") {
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
                    Text("You find it in the Movies folder, under Zeus.")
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
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        SettingsCard(title: title, subtitle: subtitle, content: content)
    }

    private func advancedSection<Content: View>(isExpanded: Binding<Bool>, @ViewBuilder content: () -> Content) -> some View {
        let settings = content()
        return DisclosureGroup(isExpanded: isExpanded) {
            VStack(alignment: .leading, spacing: 14) { settings }.padding(.top, 10)
        } label: {
            Text("Advanced").font(.system(size: 13, weight: .semibold)).foregroundStyle(ZeusTheme.textPrimary)
        }
    }

    /// The name people know, for example "Passwords" for com.apple.Passwords.
    private func appName(_ bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: url.path)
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
