import AppKit
import SwiftUI
import ZeusCore
import ZeusMCP

@MainActor
public final class SettingsUIState: ObservableObject {
    @Published public var apiKeyField: String = ""
    @Published public var newBlackoutBundleID: String = ""
    @Published public var copiedMCP: Bool = false

    public init() {}
}

public struct SettingsView: View {
    @ObservedObject var controller: AppController
    @ObservedObject var uiState: SettingsUIState

    public init(controller: AppController, uiState: SettingsUIState = SettingsUIState()) {
        self.controller = controller
        self.uiState = uiState
    }

    public var body: some View {
        TabView {
            modelsTab
                .tabItem { Label("Models & Keys", systemImage: "cpu") }
            safetyPrivacyTab
                .tabItem { Label("Safety & Shield", systemImage: "shield.lefthalf.filled") }
            voiceWorkflowsTab
                .tabItem { Label("Voice & Workflows", systemImage: "mic") }
            mcpDiagnosticsTab
                .tabItem { Label("MCP & Doctor", systemImage: "terminal") }
        }
        .padding(16)
        .frame(width: 660, height: 520)
        .task {
            await controller.refreshReadiness()
            uiState.apiKeyField = controller.keychainStore.loadKey(for: controller.config.provider) ?? ""
        }
    }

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
                if let msg = controller.lastPingMessage {
                    Text(msg)
                        .font(.system(size: 12))
                        .foregroundStyle(msg.hasPrefix("Error:") ? .red : .green)
                }
            }

            Text(controller.config.provider.privacyDisclosure)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
    }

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
                }
                List {
                    ForEach(controller.config.privacyBlackoutBundleIDs, id: \.self) { bundleID in
                        HStack {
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

    private var voiceWorkflowsTab: some View {
        Form {
            Section("Local Voice Pipeline") {
                LabeledContent("Whisper CLI", value: controller.whisperStatus.cliPath ?? "Not found")
                LabeledContent("Models Found", value: "\(controller.whisperStatus.modelPaths.count)")
                LabeledContent("Apple Speech Fallback", value: controller.whisperStatus.appleSpeechAvailable ? "Available" : "Unavailable")
                LabeledContent("Command Bar Hotkey", value: "⌥Space")
                LabeledContent("Voice Talk Hotkey", value: "⌃Space")
            }

            Section("Saved Workflows") {
                List(controller.config.workflows) { wf in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(wf.name).font(.system(size: 13, weight: .semibold))
                            Spacer()
                            Text(wf.mode.displayName)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Text(wf.prompt)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var mcpDiagnosticsTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Stdio MCP Configuration (Claude Code, Codex, Cursor, OpenCode, T3 Code)")
                .font(.headline)

            let binaryPath = Bundle.main.bundleURL
                .appendingPathComponent("Contents/Helpers/zeus").path
            let mcpJSON = MCPServer.printClientConfigJSON(binaryPath: binaryPath)

            ScrollView {
                Text(mcpJSON)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(height: 140)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.1)))

            HStack {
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
                Text("Doctor Status: \(readiness.ready ? "READY" : "\(readiness.problems.count) problem(s)") — macOS \(readiness.permissions.macOSVersion)")
                    .font(.system(size: 12, weight: .semibold))
                ForEach(readiness.problems, id: \.self) { problem in
                    Text("• \(problem)")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                }
            }
            Spacer()
        }
    }
}
