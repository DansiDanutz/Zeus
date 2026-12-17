import SwiftUI
import ZeusCore
import ZeusDesktop

@MainActor
public final class OnboardingUIState: ObservableObject {
    @Published public var step: Int = 1
    @Published public var apiKeyInput: String = ""
    @Published public var keySavedMessage: String?

    public init() {}
}

public struct OnboardingView: View {
    @ObservedObject var controller: AppController
    @ObservedObject var uiState: OnboardingUIState
    let onFinish: () -> Void

    private let gold = Color(red: 0.96, green: 0.72, blue: 0.18)

    public init(controller: AppController, uiState: OnboardingUIState = OnboardingUIState(), onFinish: @escaping () -> Void) {
        self.controller = controller
        self.uiState = uiState
        self.onFinish = onFinish
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            Divider()
            Group {
                switch uiState.step {
                case 1: step1Provider
                case 2: step2Connect
                case 3: step3Permissions
                default: step4Launch
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            footer
        }
        .padding(24)
        .frame(width: 700, height: 560)
        .task {
            await controller.refreshReadiness()
            if let existing = controller.keychainStore.loadKey(for: controller.config.provider) {
                uiState.apiKeyInput = existing
            }
        }
    }

    private var header: some View {
        HStack {
            Image(systemName: "bolt.fill")
                .font(.system(size: 24))
                .foregroundStyle(gold)
            VStack(alignment: .leading, spacing: 2) {
                Text("Zeus Setup — Step \(uiState.step) of 4")
                    .font(.system(size: 20, weight: .bold))
                Text("Skydive-grade desktop control, DeepSeek-first vision, and local privacy.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private var step1Provider: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Pick your brain")
                .font(.headline)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                ForEach(ProviderKind.allCases) { provider in
                    let isSelected = controller.config.provider == provider
                    Button {
                        controller.selectProvider(provider)
                        uiState.apiKeyInput = controller.keychainStore.loadKey(for: provider) ?? ""
                        uiState.keySavedMessage = nil
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(provider.displayName)
                                    .font(.system(size: 13, weight: .semibold))
                                Spacer()
                                if provider == .deepseek {
                                    Text("Recommended")
                                        .font(.system(size: 9, weight: .bold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(gold.opacity(0.24)))
                                        .foregroundStyle(gold)
                                }
                            }
                            Text(provider.defaultModel)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 10)
                                .fill(isSelected ? gold.opacity(0.14) : Color.secondary.opacity(0.08))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(isSelected ? gold : Color.clear, lineWidth: 1.5)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            if controller.ollamaReachable {
                let visionCount = controller.ollamaModels.filter(\.supportsVision).count
                Label("Detected local Ollama running with \(visionCount) vision model(s).", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.green)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("What leaves your Mac")
                    .font(.system(size: 12, weight: .semibold))
                Text(controller.config.provider.privacyDisclosure)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.08)))
        }
    }

    private var step2Connect: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Connect \(controller.config.provider.displayName)")
                .font(.headline)

            if controller.config.provider.requiresAPIKey {
                VStack(alignment: .leading, spacing: 6) {
                    Text("API Key (saved securely in macOS Keychain)")
                        .font(.system(size: 12, weight: .medium))
                    HStack {
                        SecureField("Paste \(controller.config.provider.displayName) API key", text: $uiState.apiKeyInput)
                            .textFieldStyle(.roundedBorder)
                        Button("Save Key") {
                            do {
                                try controller.keychainStore.saveKey(uiState.apiKeyInput, for: controller.config.provider)
                                uiState.keySavedMessage = "Saved in Keychain."
                            } catch {
                                uiState.keySavedMessage = error.localizedDescription
                            }
                        }
                    }
                    if let keySavedMessage = uiState.keySavedMessage {
                        Text(keySavedMessage)
                            .font(.system(size: 11))
                            .foregroundStyle(.green)
                    }
                }
            }

            let availableModels = ModelCatalog.models(
                for: controller.config.provider,
                includeNonVision: controller.config.showNonVisionModels,
                discoveredOllamaModels: controller.ollamaModels
            )
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Vision Model")
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                    Toggle("Show non-vision models", isOn: $controller.config.showNonVisionModels)
                        .font(.system(size: 11))
                        .onChange(of: controller.config.showNonVisionModels) { _, _ in
                            controller.saveConfig()
                        }
                }

                Picker("Model", selection: $controller.config.model) {
                    ForEach(availableModels) { m in
                        Text("\(m.id) — \(m.displayName)").tag(m.id)
                    }
                }
                .onChange(of: controller.config.model) { _, _ in
                    controller.saveConfig()
                }
            }

            HStack(spacing: 12) {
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
                .tint(gold)

                if let msg = controller.lastPingMessage {
                    Text(msg)
                        .font(.system(size: 12))
                        .foregroundStyle(msg.hasPrefix("Error:") ? .red : .green)
                }
            }
        }
    }

    private var step3Permissions: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("macOS Permissions (macOS \(controller.permissions.macOSVersion))")
                    .font(.headline)
                Spacer()
                Button("Refresh") {
                    Task { await controller.refreshReadiness() }
                }
            }

            permissionRow(
                title: "Screen & System Audio Recording",
                subtitle: controller.permissions.screenRecordingSettingsLabel,
                state: controller.permissions.screenRecording,
                actionTitle: "Open Settings"
            ) {
                PermissionInspector.requestScreenRecordingPrompt()
                PermissionInspector.openScreenRecordingSettings()
            }

            permissionRow(
                title: controller.permissions.isMacOS27OrLater ? "System & App Protection Override" : "Accessibility",
                subtitle: controller.permissions.accessibilitySettingsLabel,
                state: controller.permissions.accessibility,
                actionTitle: "Open Settings"
            ) {
                PermissionInspector.requestAccessibilityPrompt()
                PermissionInspector.openAccessibilitySettings()
            }

            permissionRow(
                title: "Microphone (Optional for Voice)",
                subtitle: controller.permissions.microphoneSettingsLabel,
                state: controller.permissions.microphone,
                actionTitle: "Request / Open"
            ) {
                Task {
                    _ = await PermissionInspector.requestMicrophonePermission()
                    await controller.refreshReadiness()
                    if controller.permissions.microphone != .granted {
                        PermissionInspector.openMicrophoneSettings()
                    }
                }
            }
        }
    }

    private var step4Launch: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Ready for Safe Dry-Run")
                .font(.headline)
            Text("Click Preview Dry-Run below to watch Zeus render its non-intrusive Skydive gold callout without clicking anything on your Mac.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Button("Run Safe Dry-Run Preview") {
                    controller.runSafeDemoPreview()
                }
                .buttonStyle(.borderedProminent)
                .tint(gold)

                Text(controller.statusLabel)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                Label("Press Escape twice anytime to stop Zeus instantaneously.", systemImage: "escape")
                Label("Move your mouse or type to take over control immediately.", systemImage: "computermouse.fill")
                Label("Privacy Shield hides \(controller.config.privacyBlackoutBundleIDs.count) sensitive apps from every capture.", systemImage: "shield.lefthalf.filled")
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
    }

    private var footer: some View {
        HStack {
            if uiState.step > 1 {
                Button("Back") { uiState.step -= 1 }
            }
            Spacer()
            if uiState.step < 4 {
                Button("Continue") { uiState.step += 1 }
                    .buttonStyle(.borderedProminent)
                    .tint(gold)
            } else {
                Button("Launch Zeus") {
                    controller.config.onboardingCompleted = true
                    controller.saveConfig()
                    onFinish()
                }
                .buttonStyle(.borderedProminent)
                .tint(gold)
            }
        }
    }

    private func permissionRow(
        title: String,
        subtitle: String,
        state: PermissionCheckState,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack {
            Image(systemName: state == .granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(state == .granted ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(actionTitle, action: action)
                .buttonStyle(.bordered)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.08)))
    }
}
