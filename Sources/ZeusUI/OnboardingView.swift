import SwiftUI
import ZeusBrain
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

    private static let stepTitles: [(step: Int, title: String)] = [
        (1, "Brain"),
        (2, "Connect"),
        (3, "Permissions"),
        (4, "Launch"),
    ]

    public init(
        controller: AppController,
        uiState: OnboardingUIState = OnboardingUIState(),
        onFinish: @escaping () -> Void
    ) {
        self.controller = controller
        self.uiState = uiState
        self.onFinish = onFinish
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            stepProgressPills
            Divider()
                .overlay(ZeusTheme.obsidianBorder)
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
                .overlay(ZeusTheme.obsidianBorder)
            footer
        }
        .padding(24)
        .frame(width: 700, height: 560)
        .background(ZeusTheme.obsidianNight)
        .preferredColorScheme(.dark)
        .tint(ZeusTheme.electricGold)
        .task {
            await controller.refreshReadiness()
            if let existing = controller.keychainStore.loadKey(for: controller.config.provider) {
                uiState.apiKeyInput = existing
            }
        }
    }

    // MARK: - Header & 4-Step Pill Progress Bar

    private var header: some View {
        HStack(spacing: 12) {
            if let appIcon = NSApp.applicationIconImage {
                Image(nsImage: appIcon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            } else {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(ZeusTheme.electricGold)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Zeus Setup — Step \(uiState.step) of 4")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(ZeusTheme.textPrimary)
                Text("Skydive-grade desktop control, DeepSeek-first vision, and local privacy.")
                    .font(.system(size: 13))
                    .foregroundStyle(ZeusTheme.textSecondary)
            }
            Spacer()
        }
    }

    private var stepProgressPills: some View {
        HStack(spacing: 8) {
            ForEach(Self.stepTitles, id: \.step) { item in
                let isCurrent = uiState.step == item.step
                let isCompleted = uiState.step > item.step
                let accent = isCompleted ? ZeusTheme.guide : ZeusTheme.electricGold

                Button {
                    uiState.step = item.step
                } label: {
                    HStack(spacing: 6) {
                        if isCompleted {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(ZeusTheme.guide)
                        } else {
                            Text("\(item.step)")
                                .font(.system(size: 10, weight: .heavy, design: .monospaced))
                                .frame(width: 17, height: 17)
                                .background(
                                    Circle().fill(isCurrent ? ZeusTheme.obsidianNight.opacity(0.85) : Color.white.opacity(0.10))
                                )
                                .foregroundStyle(isCurrent ? ZeusTheme.electricGold : ZeusTheme.textSecondary)
                        }

                        Text(item.title)
                            .font(.system(size: 12, weight: isCurrent ? .bold : .semibold))
                            .foregroundStyle(
                                isCurrent ? ZeusTheme.obsidianNight :
                                    (isCompleted ? ZeusTheme.guide : ZeusTheme.textSecondary)
                            )
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .padding(.horizontal, 10)
                    .background(
                        Capsule().fill(
                            isCurrent ? ZeusTheme.electricGold :
                                (isCompleted ? ZeusTheme.guide.opacity(0.14) : ZeusTheme.obsidianElevated)
                        )
                    )
                    .overlay(
                        Capsule().stroke(
                            isCurrent ? ZeusTheme.goldBright :
                                (isCompleted ? accent.opacity(0.45) : ZeusTheme.obsidianBorder),
                            lineWidth: 1
                        )
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Step 1: Provider

    private var step1Provider: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Pick your brain")
                .font(.headline)
                .foregroundStyle(ZeusTheme.textPrimary)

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
                                    .foregroundStyle(ZeusTheme.textPrimary)
                                Spacer()
                                if provider == .deepseek {
                                    Text("Recommended")
                                        .font(.system(size: 9, weight: .bold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(ZeusTheme.electricGold.opacity(0.24)))
                                        .foregroundStyle(ZeusTheme.electricGold)
                                }
                            }
                            Text(provider.defaultModel)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(ZeusTheme.textSecondary)
                                .lineLimit(1)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(isSelected ? ZeusTheme.electricGold.opacity(0.14) : ZeusTheme.obsidianSurface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(isSelected ? ZeusTheme.electricGold : ZeusTheme.obsidianBorder, lineWidth: isSelected ? 1.5 : 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            if controller.ollamaReachable {
                let visionCount = controller.ollamaModels.filter(\.supportsVision).count
                Label("Detected local Ollama running with \(visionCount) vision model(s).", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(ZeusTheme.guide)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("What leaves your Mac")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ZeusTheme.textPrimary)
                Text(controller.config.provider.privacyDisclosure)
                    .font(.system(size: 12))
                    .foregroundStyle(ZeusTheme.textSecondary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(ZeusTheme.obsidianSurface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(ZeusTheme.obsidianBorder, lineWidth: 1)
                    )
            )
        }
    }

    // MARK: - Step 2: Connect

    private var step2Connect: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Connect \(controller.config.provider.displayName)")
                .font(.headline)
                .foregroundStyle(ZeusTheme.textPrimary)

            if controller.config.provider.requiresAPIKey {
                VStack(alignment: .leading, spacing: 6) {
                    Text("API Key (saved securely in macOS Keychain)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(ZeusTheme.textSecondary)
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
                            .foregroundStyle(ZeusTheme.guide)
                    }
                }
            } else if controller.config.provider == .chatgptCLI || controller.config.provider == .claudeCodeCLI {
                let cliInstalled = controller.config.provider == .chatgptCLI
                    ? ChatGPTCodexCLIClient.locateBinary() != nil
                    : ClaudeCodeCLIClient.locateBinary() != nil
                let cliName = controller.config.provider == .chatgptCLI ? "codex" : "claude"
                VStack(alignment: .leading, spacing: 6) {
                    Label(
                        cliInstalled
                            ? "Detected signed-in `\(cliName)` CLI — no API key needed."
                            : "`\(cliName)` CLI not found yet (install & sign in once in Terminal).",
                        systemImage: cliInstalled ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                    )
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(cliInstalled ? ZeusTheme.guide : ZeusTheme.warning)
                    Text("Runs inside a locked-down read-only sandbox using your existing subscription session.")
                        .font(.system(size: 11))
                        .foregroundStyle(ZeusTheme.textSecondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(ZeusTheme.obsidianSurface)
                )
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
                        .foregroundStyle(ZeusTheme.textSecondary)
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
                .tint(ZeusTheme.electricGold)

                if let msg = controller.lastPingMessage {
                    Text(msg)
                        .font(.system(size: 12))
                        .foregroundStyle(msg.hasPrefix("Error:") ? ZeusTheme.warning : ZeusTheme.guide)
                }
            }
        }
    }

    // MARK: - Step 3: Permissions

    private var step3Permissions: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("macOS Permissions (macOS \(controller.permissions.macOSVersion))")
                    .font(.headline)
                    .foregroundStyle(ZeusTheme.textPrimary)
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

    // MARK: - Step 4: Launch & Dual Previews

    private var step4Launch: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Ready for Safe Dry-Run & Skydive Overlays")
                .font(.headline)
                .foregroundStyle(ZeusTheme.textPrimary)

            Text("Test both overlay modes below without clicking or modifying anything on your Mac. Guide annotations expire automatically after their TTL.")
                .font(.system(size: 13))
                .foregroundStyle(ZeusTheme.textSecondary)

            HStack(spacing: 12) {
                Button {
                    controller.runGuideAnnotationPreview()
                } label: {
                    Label("Preview Guide Annotation", systemImage: "scope")
                }
                .buttonStyle(.borderedProminent)
                .tint(ZeusTheme.guide)

                Button {
                    controller.runActDryRunPreview()
                } label: {
                    Label("Preview Act Dry-Run", systemImage: "cursorarrow.click.2")
                }
                .buttonStyle(.borderedProminent)
                .tint(ZeusTheme.dryRun)

                Text(controller.statusLabel)
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(ZeusTheme.obsidianElevated))
                    .foregroundStyle(ZeusTheme.electricGold)
            }

            VStack(alignment: .leading, spacing: 8) {
                Label("Press Escape twice anytime to stop Zeus instantaneously.", systemImage: "escape")
                Label("Move your mouse or type to take over control immediately.", systemImage: "computermouse.fill")
                Label("Privacy Shield hides \(controller.config.privacyBlackoutBundleIDs.count) sensitive apps from every capture.", systemImage: "shield.lefthalf.filled")
                    .foregroundStyle(ZeusTheme.shield)
            }
            .font(.system(size: 12))
            .foregroundStyle(ZeusTheme.textSecondary)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(ZeusTheme.obsidianSurface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(ZeusTheme.obsidianBorder, lineWidth: 1)
                    )
            )
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            if uiState.step > 1 {
                Button("Back") { uiState.step -= 1 }
            }
            Spacer()
            if uiState.step < 4 {
                Button("Continue") { uiState.step += 1 }
                    .buttonStyle(.borderedProminent)
                    .tint(ZeusTheme.electricGold)
            } else {
                Button("Launch Zeus") {
                    controller.config.onboardingCompleted = true
                    controller.saveConfig()
                    onFinish()
                }
                .buttonStyle(.borderedProminent)
                .tint(ZeusTheme.electricGold)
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
                .foregroundStyle(state == .granted ? ZeusTheme.guide : ZeusTheme.dryRun)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(ZeusTheme.textPrimary)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(ZeusTheme.textSecondary)
            }
            Spacer()
            Button(actionTitle, action: action)
                .buttonStyle(.bordered)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(ZeusTheme.obsidianSurface)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(ZeusTheme.obsidianBorder, lineWidth: 1)
                )
        )
    }
}
