import AppKit
import SwiftUI
import ZeusBrain
import ZeusCore
import ZeusMCP

@MainActor
public final class SettingsUIState: ObservableObject {
    @Published public var apiKeyField: String = ""
    @Published public var newBlackoutBundleID: String = ""
    @Published public var copiedMCP: Bool = false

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

    public init(controller: AppController, uiState: SettingsUIState = SettingsUIState()) {
        self.controller = controller
        self.uiState = uiState
    }

    public var body: some View {
        VStack(spacing: 0) {
            settingsHeader
            Divider()
                .overlay(ZeusTheme.obsidianBorder)
            TabView {
                modelsTab
                    .tabItem { Label("Models & Keys", systemImage: "cpu") }
                safetyPrivacyTab
                    .tabItem { Label("Safety & Shield", systemImage: "shield.lefthalf.filled") }
                voiceWorkflowsTab
                    .tabItem { Label("Voice & Workflows", systemImage: "mic") }
                mcpDiagnosticsTab
                    .tabItem { Label("MCP & Diagnostics", systemImage: "terminal") }
            }
            .tint(ZeusTheme.electricGold)
            .padding(14)
        }
        .background(ZeusTheme.obsidianNight)
        .preferredColorScheme(.dark)
        .frame(width: 680, height: 575)
        .task {
            await controller.refreshReadiness()
            uiState.apiKeyField = controller.keychainStore.loadKey(for: controller.config.provider) ?? ""
            await uiState.refreshAuditLog()
            uiState.refreshLearningMemory(using: controller.learningStore)
        }
    }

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
                Text("\(controller.config.provider.displayName) · \(controller.config.model) · \(controller.config.interactionMode.displayName)")
                    .font(.system(size: 11))
                    .foregroundStyle(ZeusTheme.textSecondary)
            }

            Spacer()

            if let readiness = controller.readiness {
                HStack(spacing: 5) {
                    Circle()
                        .fill(readiness.ready ? ZeusTheme.guide : ZeusTheme.dryRun)
                        .frame(width: 7, height: 7)
                    Text(readiness.ready ? "READY" : "\(readiness.problems.count) ISSUE(S)")
                        .font(.system(size: 10, weight: .heavy, design: .monospaced))
                        .foregroundStyle(readiness.ready ? ZeusTheme.guide : ZeusTheme.dryRun)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(ZeusTheme.obsidianSurface))
                .overlay(Capsule().stroke(ZeusTheme.obsidianBorder, lineWidth: 1))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(ZeusTheme.obsidianSurface.opacity(0.72))
    }

    // MARK: - Models & Keys

    private var modelsTab: some View {
        Form {
            Picker("Provider", selection: Binding(
                get: { controller.config.provider },
                set: { prov in
                    controller.selectProvider(prov)
                    uiState.apiKeyField = controller.keychainStore.loadKey(for: prov) ?? ""
                }
            )) {
                ForEach(ProviderKind.allCases) { p in
                    Text(p.displayName).tag(p)
                }
            }

            let available = ModelCatalog.models(
                for: controller.config.provider,
                includeNonVision: controller.config.showNonVisionModels,
                discoveredOllamaModels: controller.ollamaModels
            )
            Picker("Model", selection: $controller.config.model) {
                ForEach(available) { m in
                    Text("\(m.id) — \(m.displayName)").tag(m.id)
                }
            }
            .onChange(of: controller.config.model) { _, _ in controller.saveConfig() }

            Toggle("Show text-only / non-vision models", isOn: $controller.config.showNonVisionModels)
                .onChange(of: controller.config.showNonVisionModels) { _, _ in controller.saveConfig() }

            if controller.config.provider == .custom {
                TextField("Custom Base URL", text: $controller.config.customBaseURL)
                    .onSubmit { controller.saveConfig() }
            }

            if controller.config.provider.requiresAPIKey {
                HStack {
                    SecureField("API Key (Keychain)", text: $uiState.apiKeyField)
                    Button("Save") {
                        try? controller.keychainStore.saveKey(uiState.apiKeyField, for: controller.config.provider)
                    }
                    Button("Clear") {
                        uiState.apiKeyField = ""
                        try? controller.keychainStore.deleteKey(for: controller.config.provider)
                    }
                }
            }

            HStack {
                Button("Test Connection") {
                    Task { await controller.testProviderPing() }
                }
                .buttonStyle(.borderedProminent)
                .tint(ZeusTheme.electricGold)

                if let msg = controller.lastPingMessage {
                    Text(msg)
                        .font(.system(size: 12))
                        .foregroundStyle(msg.hasPrefix("Error:") ? ZeusTheme.warning : ZeusTheme.guide)
                }
            }

            Text(controller.config.provider.privacyDisclosure)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Safety & Privacy Shield

    private var safetyPrivacyTab: some View {
        Form {
            Picker("Interaction Mode", selection: $controller.config.interactionMode) {
                ForEach(InteractionMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .onChange(of: controller.config.interactionMode) { _, _ in controller.saveConfig() }

            Picker("Review Gate", selection: $controller.config.reviewMode) {
                ForEach(ReviewMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .onChange(of: controller.config.reviewMode) { _, _ in controller.saveConfig() }

            Stepper("Max Steps per Task: \(controller.config.maxSteps)", value: $controller.config.maxSteps, in: 1...50)
                .onChange(of: controller.config.maxSteps) { _, _ in controller.saveConfig() }

            Toggle("Include Accessibility Tree Context", isOn: $controller.config.includeAccessibilityContext)
                .onChange(of: controller.config.includeAccessibilityContext) { _, _ in controller.saveConfig() }

            Toggle("Show Set-of-Marks (#1, #2) Overlay", isOn: $controller.config.showSetOfMarksOverlay)
                .onChange(of: controller.config.showSetOfMarksOverlay) { _, _ in controller.saveConfig() }

            Toggle("Enable Self-Learning Memory (Playbooks, UI Anchors, Corrections)", isOn: $controller.config.selfLearningEnabled)
                .onChange(of: controller.config.selfLearningEnabled) { _, _ in controller.saveConfig() }

            Toggle("Fast-Path Local Command Routing (0 ms open/scroll/hotkey)", isOn: $controller.config.fastCommandRoutingEnabled)
                .onChange(of: controller.config.fastCommandRoutingEnabled) { _, _ in controller.saveConfig() }

            Toggle("Background AX Clicks (No Cursor Move When Possible)", isOn: $controller.config.preferBackgroundAXClicks)
                .onChange(of: controller.config.preferBackgroundAXClicks) { _, _ in controller.saveConfig() }

            Section("Self-Learning Memory (\(uiState.learningMemory.playbooks.count) playbooks · \(uiState.learningMemory.uiAnchors.count) anchors · \(uiState.learningMemory.lessons.count) rules)") {
                HStack {
                    TextField("Teach Zeus a rule (e.g. Always press C first in Calculator)", text: $uiState.newLessonRule)
                    TextField("Bundle ID (optional)", text: $uiState.newLessonAppBundleID)
                        .frame(width: 150)
                    Button("Teach") {
                        let rule = uiState.newLessonRule.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !rule.isEmpty else { return }
                        _ = try? controller.learningStore.teachLesson(rule, appBundleID: uiState.newLessonAppBundleID)
                        uiState.newLessonRule = ""
                        uiState.newLessonAppBundleID = ""
                        uiState.refreshLearningMemory(using: controller.learningStore)
                    }
                    .disabled(uiState.newLessonRule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Reset") {
                        try? controller.learningStore.reset()
                        uiState.refreshLearningMemory(using: controller.learningStore)
                    }
                    .disabled(uiState.learningMemory.playbooks.isEmpty && uiState.learningMemory.uiAnchors.isEmpty && uiState.learningMemory.lessons.isEmpty)
                }

                if !uiState.learningMemory.lessons.isEmpty || !uiState.learningMemory.playbooks.isEmpty {
                    List {
                        ForEach(uiState.learningMemory.lessons.prefix(6)) { lesson in
                            HStack {
                                Text("[\(lesson.appBundleID ?? "global")] \(lesson.rule)")
                                    .font(.system(size: 11))
                                    .lineLimit(1)
                                Spacer()
                                Button("Remove") {
                                    try? controller.learningStore.deleteLesson(id: lesson.id)
                                    uiState.refreshLearningMemory(using: controller.learningStore)
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                        ForEach(uiState.learningMemory.playbooks.prefix(6)) { pb in
                            HStack {
                                Text("[\(pb.appName) · \(pb.successCount)x] \(pb.goalPattern)")
                                    .font(.system(size: 11))
                                    .lineLimit(1)
                                Spacer()
                                Button("Remove") {
                                    try? controller.learningStore.deletePlaybook(id: pb.id)
                                    uiState.refreshLearningMemory(using: controller.learningStore)
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                    .frame(height: 110)
                }
            }

            Section("Privacy Blackout Shield (Excluded at ScreenCaptureKit Compositor)") {
                HStack {
                    TextField("Add bundle ID (e.g. com.apple.Notes)", text: $uiState.newBlackoutBundleID)
                    Button("Add") {
                        let trimmed = uiState.newBlackoutBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty && !controller.config.privacyBlackoutBundleIDs.contains(trimmed) {
                            controller.config.privacyBlackoutBundleIDs.append(trimmed)
                            controller.saveConfig()
                            uiState.newBlackoutBundleID = ""
                        }
                    }
                    Button("Restore Defaults") {
                        controller.restoreDefaultPrivacyBlackoutBundleIDs()
                    }
                    .disabled(controller.config.privacyBlackoutBundleIDs == defaultPrivacyBlackoutBundleIDs)
                }

                List {
                    ForEach(controller.config.privacyBlackoutBundleIDs, id: \.self) { bundleID in
                        HStack {
                            Image(systemName: "shield.lefthalf.filled")
                                .font(.system(size: 11))
                                .foregroundStyle(ZeusTheme.shield)
                            Text(bundleID)
                                .font(.system(size: 12, design: .monospaced))
                            Spacer()
                            Button("Remove") {
                                controller.config.privacyBlackoutBundleIDs.removeAll { $0 == bundleID }
                                controller.saveConfig()
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
                .frame(height: 150)
            }
        }
    }

    // MARK: - Voice & Workflows CRUD

    private var voiceWorkflowsTab: some View {
        Form {
            Section("Local Voice Pipeline") {
                LabeledContent("Whisper CLI", value: controller.whisperStatus.cliPath ?? "Not found")
                LabeledContent("Models Found", value: "\(controller.whisperStatus.modelPaths.count)")
                LabeledContent("Apple Speech Fallback", value: controller.whisperStatus.appleSpeechAvailable ? "Available" : "Unavailable")
                LabeledContent("Command Bar Hotkey", value: "⌥Space")
                LabeledContent("Voice Talk Hotkey", value: "⌃Space")
                Toggle("Voice Speak-Back (TTS Status & Answers)", isOn: $controller.config.voiceSpeakBackEnabled)
                    .onChange(of: controller.config.voiceSpeakBackEnabled) { _, _ in controller.saveConfig() }
            }

            Section("Saved Workflows") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        TextField("Workflow name", text: $uiState.newWorkflowName)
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
                        .disabled(controller.config.workflows == SavedWorkflow.defaults)
                    }

                    HStack(spacing: 8) {
                        TextField("Prompt for Zeus when triggered…", text: $uiState.newWorkflowPrompt)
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

                List {
                    ForEach(controller.config.workflows) { wf in
                        HStack(alignment: .top, spacing: 8) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(wf.name)
                                        .font(.system(size: 13, weight: .semibold))
                                    Text(wf.mode.displayName)
                                        .font(.system(size: 10, weight: .bold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill((wf.mode == .guide ? ZeusTheme.guide : ZeusTheme.act).opacity(0.18)))
                                        .foregroundStyle(wf.mode == .guide ? ZeusTheme.guide : ZeusTheme.act)
                                    if wf.reviewMode == .dryRun {
                                        Text("Dry Run")
                                            .font(.system(size: 10, weight: .bold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Capsule().fill(ZeusTheme.dryRun.opacity(0.18)))
                                            .foregroundStyle(ZeusTheme.dryRun)
                                    }
                                }
                                Text(wf.prompt)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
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
                        .padding(.vertical, 2)
                    }
                }
                .frame(height: 150)
            }
        }
    }

    // MARK: - MCP & Diagnostics + Audit Log

    private var mcpDiagnosticsTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Stdio MCP Configuration (Claude Code, Codex, Cursor, OpenCode, T3 Code)")
                    .font(.headline)

                let binaryPath = Bundle.main.bundleURL
                    .appendingPathComponent("Contents/Helpers/zeus").path
                let mcpJSON = MCPServer.printClientConfigJSON(binaryPath: binaryPath)

                ScrollView {
                    Text(mcpJSON)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(ZeusTheme.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(height: 108)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(ZeusTheme.obsidianSurface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(ZeusTheme.obsidianBorder, lineWidth: 1)
                        )
                )

                HStack(spacing: 8) {
                    Button(uiState.copiedMCP ? "Copied!" : "Copy MCP JSON") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(mcpJSON, forType: .string)
                        uiState.copiedMCP = true
                    }
                    Button("Refresh Doctor") {
                        Task { await controller.refreshReadiness() }
                    }
                }

                if let readiness = controller.readiness {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(readiness.ready ? ZeusTheme.guide : ZeusTheme.dryRun)
                            .frame(width: 8, height: 8)
                        Text("Doctor Status: \(readiness.ready ? "READY" : "\(readiness.problems.count) problem(s)") — macOS \(readiness.permissions.macOSVersion)")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    ForEach(readiness.problems, id: \.self) { problem in
                        Text("• \(problem)")
                            .font(.system(size: 11))
                            .foregroundStyle(ZeusTheme.dryRun)
                    }
                }

                Divider()

                HStack {
                    Text("Recent Sessions (Last 8)")
                        .font(.headline)
                    Spacer()
                    Button("Refresh") {
                        Task { await uiState.refreshAuditLog() }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    if uiState.recentSessions.isEmpty {
                        Text("No persisted session transcripts yet.")
                            .font(.system(size: 12))
                            .foregroundStyle(ZeusTheme.textMuted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                    } else {
                        ForEach(uiState.recentSessions, id: \.sessionID) { session in
                            sessionRow(session)
                        }
                    }
                }
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(ZeusTheme.obsidianSurface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(ZeusTheme.obsidianBorder, lineWidth: 1)
                        )
                )

                Divider()

                HStack {
                    Text("Live Sanitized Audit Log (Recent 20)")
                        .font(.headline)
                    Spacer()
                    if uiState.isLoadingAudit {
                        ProgressView().controlSize(.small)
                    }
                    Button("Refresh") {
                        Task { await uiState.refreshAuditLog() }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    if uiState.auditEntries.isEmpty {
                        Text("No sanitized audit entries recorded yet.")
                            .font(.system(size: 12))
                            .foregroundStyle(ZeusTheme.textMuted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                    } else {
                        ForEach(Array(uiState.auditEntries.enumerated()), id: \.offset) { _, entry in
                            auditEntryRow(entry)
                        }
                    }
                }
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(ZeusTheme.obsidianSurface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(ZeusTheme.obsidianBorder, lineWidth: 1)
                        )
                )
            }
            .padding(.trailing, 4)
        }
        .onAppear {
            Task { await uiState.refreshAuditLog() }
        }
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
        .padding(7)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(ZeusTheme.obsidianNight.opacity(0.70))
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
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(ZeusTheme.textPrimary)
                .lineLimit(1)
        }
        .padding(7)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(ZeusTheme.obsidianNight.opacity(0.70))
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
