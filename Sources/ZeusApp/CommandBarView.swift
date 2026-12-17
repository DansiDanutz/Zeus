import SwiftUI
import ZeusCore

public struct CommandBarView: View {
    @ObservedObject var controller: AppController
    let onOpenSettings: () -> Void
    let onOpenOnboarding: () -> Void

    private let goldAccent = Color(red: 0.96, green: 0.72, blue: 0.18)

    public init(
        controller: AppController,
        onOpenSettings: @escaping () -> Void,
        onOpenOnboarding: @escaping () -> Void
    ) {
        self.controller = controller
        self.onOpenSettings = onOpenSettings
        self.onOpenOnboarding = onOpenOnboarding
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            topStatusStrip
            inputRow
            if let confirmation = controller.pendingConfirmation {
                confirmationCard(confirmation)
            }
            workflowsRow
            if !controller.stepLogs.isEmpty {
                recentLogsStrip
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(red: 0.08, green: 0.10, blue: 0.15).opacity(0.94))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(goldAccent.opacity(0.32), lineWidth: 1)
                )
        )
        .shadow(color: .black.opacity(0.45), radius: 24, y: 10)
        .padding(8)
    }

    private var topStatusStrip: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "bolt.fill")
                    .foregroundStyle(goldAccent)
                Text("Zeus")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
            }

            Text(controller.statusLabel)
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(statusTint.opacity(0.22)))
                .foregroundStyle(statusTint)

            Picker("", selection: Binding(
                get: { controller.config.interactionMode },
                set: { mode in
                    controller.config.interactionMode = mode
                    controller.saveConfig()
                }
            )) {
                Text("Act").tag(InteractionMode.act)
                Text("Guide").tag(InteractionMode.guide)
            }
            .pickerStyle(.segmented)
            .frame(width: 110)

            Text("\(controller.config.provider.displayName) · \(controller.config.model)")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.75))
                .lineLimit(1)

            Spacer()

            if !controller.config.privacyBlackoutBundleIDs.isEmpty {
                Label("\(controller.config.privacyBlackoutBundleIDs.count)", systemImage: "shield.lefthalf.filled")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.mint)
                    .help("Privacy Blackout Shield active for \(controller.config.privacyBlackoutBundleIDs.count) apps")
            }

            Button {
                controller.config.reviewMode = (controller.config.reviewMode == .dryRun) ? .safe : .dryRun
                controller.saveConfig()
            } label: {
                Text(controller.config.reviewMode == .dryRun ? "Dry Run" : "Live")
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(controller.config.reviewMode == .dryRun ? goldAccent.opacity(0.24) : Color.white.opacity(0.1)))
                    .foregroundStyle(controller.config.reviewMode == .dryRun ? goldAccent : .white.opacity(0.8))
            }
            .buttonStyle(.plain)

            Button {
                controller.config.showSetOfMarksOverlay.toggle()
                controller.saveConfig()
            } label: {
                Text("#")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(controller.config.showSetOfMarksOverlay ? goldAccent.opacity(0.25) : Color.white.opacity(0.08)))
                    .foregroundStyle(controller.config.showSetOfMarksOverlay ? goldAccent : .white.opacity(0.75))
            }
            .buttonStyle(.plain)
            .help("Toggle Set-of-Marks element numbers")

            if !controller.annotations.isEmpty {
                Button("Clear") {
                    controller.clearAnnotations()
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(goldAccent)
                .buttonStyle(.plain)
            }

            Button(action: onOpenOnboarding) {
                Image(systemName: "sparkles")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.75))
            }
            .buttonStyle(.plain)
            .help("Setup & Readiness")

            Button(action: onOpenSettings) {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.8))
            }
            .buttonStyle(.plain)
            .help("Zeus Settings")
        }
    }

    private var inputRow: some View {
        HStack(spacing: 8) {
            Button {
                controller.toggleVoiceRecording()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: controller.isListeningVoice ? "mic.fill" : "mic")
                        .foregroundStyle(controller.isListeningVoice ? .red : goldAccent)
                    if controller.isListeningVoice {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(.red)
                            .frame(width: max(4, CGFloat(controller.micLevel) * 26), height: 6)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.09)))
            }
            .buttonStyle(.plain)
            .help("Hold or toggle voice command (⌃Space)")

            TextField(
                controller.isRunning
                    ? "Steer Zeus live… (Enter to redirect mid-task)"
                    : "Tell Zeus what to do or ask how something works…",
                text: $controller.inputText
            )
            .textFieldStyle(.plain)
            .font(.system(size: 14))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.07)))
            .onSubmit {
                controller.submitOrSteer()
            }

            if controller.isRunning {
                Button {
                    controller.submitOrSteer()
                } label: {
                    Text("Steer")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 10).fill(goldAccent))
                        .foregroundStyle(.black)
                }
                .buttonStyle(.plain)
                .disabled(controller.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button {
                    controller.pauseOrResume()
                } label: {
                    Image(systemName: controller.isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 12))
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.12)))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)

                Button {
                    controller.emergencyStop()
                } label: {
                    Text("Stop")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.red.opacity(0.85)))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .help("Emergency stop (or press Esc twice)")
            } else {
                Button {
                    controller.submitOrSteer()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 24))
                        .foregroundStyle(goldAccent)
                }
                .buttonStyle(.plain)
                .disabled(controller.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func confirmationCard(_ conf: (step: Int, action: DesktopAction, reason: String)) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(goldAccent)
            VStack(alignment: .leading, spacing: 2) {
                Text("Step \(conf.step): \(conf.action.summary)")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                Text(conf.reason)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.75))
            }
            Spacer()
            Button("Allow") { controller.approveConfirmation(sessionWide: false) }
                .buttonStyle(.borderedProminent)
                .tint(goldAccent)
            Button("Deny") { controller.denyConfirmation() }
                .buttonStyle(.bordered)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.orange.opacity(0.14)))
    }

    private var workflowsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(controller.config.workflows.prefix(4)) { wf in
                    Button {
                        controller.runWorkflow(wf)
                    } label: {
                        Text(wf.name)
                            .font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.white.opacity(0.08)))
                            .foregroundStyle(.white.opacity(0.82))
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 4)
                Text("Esc×2 stop · move mouse pauses")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.45))
            }
        }
    }

    private var recentLogsStrip: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(controller.stepLogs.suffix(3).enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
            }
        }
        .padding(.top, 2)
    }

    private var statusTint: Color {
        if controller.pendingConfirmation != nil { return .orange }
        if controller.isListeningVoice { return .red }
        if controller.isPaused { return .yellow }
        if controller.isRunning { return goldAccent }
        return .green
    }
}
