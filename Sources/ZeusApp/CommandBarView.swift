import SwiftUI
import ZeusCore

public struct CommandBarView: View {
    @ObservedObject var controller: AppController
    let onOpenSettings: () -> Void
    let onOpenOnboarding: () -> Void
    let onHideCommandBar: () -> Void

    public init(
        controller: AppController,
        onOpenSettings: @escaping () -> Void,
        onOpenOnboarding: @escaping () -> Void,
        onHideCommandBar: @escaping () -> Void = {}
    ) {
        self.controller = controller
        self.onOpenSettings = onOpenSettings
        self.onOpenOnboarding = onOpenOnboarding
        self.onHideCommandBar = onHideCommandBar
    }

    public var body: some View {
        let borderColor: Color = {
            if controller.isLiveVoiceMode || controller.isListeningVoice {
                return ZeusTheme.liveVoice.opacity(0.75)
            }
            if controller.isSpeakingVoice {
                return ZeusTheme.speakingCyan.opacity(0.70)
            }
            if controller.config.reviewMode == .dryRun {
                return ZeusTheme.dryRun.opacity(0.55)
            }
            return ZeusTheme.goldBorder
        }()

        VStack(alignment: .leading, spacing: 7) {
            dragGripStrip
            topStatusStrip
            inputRow
            if shouldShowSpeechOrFallbackBanner {
                speechAndFallbackBanner
            }
            if let confirmation = controller.pendingConfirmation {
                confirmationCard(confirmation)
            }
            workflowsRow
            if !controller.stepLogs.isEmpty {
                activityTraceSection
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 5)
        .padding(.bottom, 12)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(ZeusTheme.obsidianGlass)
                WindowDragArea(showsOpenHandCursor: false)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(borderColor, lineWidth: 1.25)
            )
        )
        .shadow(color: .black.opacity(0.52), radius: 24, y: 10)
        .padding(6)
    }

    private var dragGripStrip: some View {
        ZStack {
            WindowDragArea(showsOpenHandCursor: true)
            Capsule()
                .fill(Color.white.opacity(0.30))
                .frame(width: 44, height: 4)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 12)
        .help("Drag to move Zeus anywhere")
    }

    // MARK: - Top Status Strip

    private var topStatusStrip: some View {
        HStack(spacing: 7) {
            HStack(spacing: 5) {
                if let appIcon = NSApp.applicationIconImage {
                    Image(nsImage: appIcon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 19, height: 19)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                } else {
                    Image(systemName: "bolt.fill")
                        .foregroundStyle(ZeusTheme.electricGold)
                }
                Text("Zeus")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(ZeusTheme.textPrimary)
            }

            Text(controller.statusLabel)
                .font(.system(size: 10.5, weight: .semibold))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(statusTint.opacity(0.22)))
                .foregroundStyle(statusTint)
                .lineLimit(1)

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
            .frame(width: 104)

            // Clickable Voice Engine chip -> opens Settings
            Button(action: onOpenSettings) {
                HStack(spacing: 4) {
                    Image(systemName: "waveform")
                        .font(.system(size: 9.5, weight: .bold))
                    Text(controller.config.voiceEngine.shortBadgeName)
                        .font(.system(size: 10.5, weight: .semibold))
                        .lineLimit(1)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(ZeusTheme.badgePillFill))
                .overlay(Capsule().stroke(ZeusTheme.badgePillBorder, lineWidth: 0.8))
                .foregroundStyle(ZeusTheme.textSecondary)
            }
            .buttonStyle(.plain)
            .help("Voice Engine: \(controller.config.voiceEngine.displayName) (Click to configure)")

            // Clickable cyan Speaking… pill for instant barge-in
            if controller.isSpeakingVoice {
                Button {
                    controller.interruptSpeaking()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "waveform.circle.fill")
                            .font(.system(size: 11, weight: .bold))
                        Text("Speaking…")
                            .font(.system(size: 10.5, weight: .bold))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(ZeusTheme.speakingCyan.opacity(0.22)))
                    .overlay(Capsule().stroke(ZeusTheme.speakingCyan.opacity(0.65), lineWidth: 1))
                    .foregroundStyle(ZeusTheme.speakingCyan)
                }
                .buttonStyle(.plain)
                .help("Tap to interrupt Zeus speech (barge-in)")
            } else {
                Text("\(controller.config.provider.displayName) · \(controller.config.model)")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(ZeusTheme.textMuted)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 4)

            if !controller.config.privacyBlackoutBundleIDs.isEmpty {
                Label("\(controller.config.privacyBlackoutBundleIDs.count)", systemImage: "shield.lefthalf.filled")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(ZeusTheme.shield)
                    .help("Privacy Blackout Shield active for \(controller.config.privacyBlackoutBundleIDs.count) apps")
            }

            Button {
                controller.config.reviewMode = (controller.config.reviewMode == .dryRun) ? .safe : .dryRun
                controller.saveConfig()
            } label: {
                let isDry = controller.config.reviewMode == .dryRun
                Text(isDry ? "Dry Run" : "Live")
                    .font(.system(size: 10.5, weight: .semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(isDry ? ZeusTheme.dryRun.opacity(0.24) : Color.white.opacity(0.10)))
                    .foregroundStyle(isDry ? ZeusTheme.dryRun : ZeusTheme.textSecondary)
            }
            .buttonStyle(.plain)

            Button {
                controller.config.showSetOfMarksOverlay.toggle()
                controller.saveConfig()
            } label: {
                let enabled = controller.config.showSetOfMarksOverlay
                Text("#")
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(enabled ? ZeusTheme.electricGold.opacity(0.25) : Color.white.opacity(0.08)))
                    .foregroundStyle(enabled ? ZeusTheme.electricGold : ZeusTheme.textSecondary)
            }
            .buttonStyle(.plain)
            .help("Toggle Set-of-Marks element numbers")

            Button {
                controller.config.voiceSpeakBackEnabled.toggle()
                controller.saveConfig()
            } label: {
                let speakEnabled = controller.config.voiceSpeakBackEnabled
                Image(systemName: speakEnabled ? "speaker.wave.2.fill" : "speaker.slash")
                    .font(.system(size: 10.5, weight: .semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(speakEnabled ? ZeusTheme.guide.opacity(0.22) : Color.white.opacity(0.08)))
                    .foregroundStyle(speakEnabled ? ZeusTheme.guide : ZeusTheme.textSecondary)
            }
            .buttonStyle(.plain)
            .help("Toggle Voice Speak-Back (TTS)")

            if !controller.annotations.isEmpty {
                Button {
                    controller.clearAnnotations()
                } label: {
                    Text("Clear")
                        .font(.system(size: 10.5, weight: .bold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(ZeusTheme.guide.opacity(0.20)))
                        .foregroundStyle(ZeusTheme.guide)
                }
                .buttonStyle(.plain)
                .help("Clear all on-screen drawings (Esc)")
            }

            Button(action: onOpenOnboarding) {
                Image(systemName: "sparkles")
                    .font(.system(size: 11.5))
                    .foregroundStyle(ZeusTheme.textSecondary)
            }
            .buttonStyle(.plain)
            .help("Setup & Readiness")

            Button(action: onOpenSettings) {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(ZeusTheme.textSecondary)
            }
            .buttonStyle(.plain)
            .help("Zeus Control Center")

            Button(action: onHideCommandBar) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(ZeusTheme.textMuted)
                    .padding(4)
            }
            .buttonStyle(.plain)
            .help("Hide Command Bar (⌥Space to reopen)")
        }
        .background(WindowDragArea(showsOpenHandCursor: true))
    }

    // MARK: - Input Row + High-Contrast "Talk" / "LIVE" Pill

    private var inputRow: some View {
        HStack(spacing: 8) {
            Button {
                controller.toggleVoiceRecording()
            } label: {
                talkToActPillContent
            }
            .buttonStyle(.plain)
            .help(
                controller.isLiveVoiceMode
                    ? "Live Voice Active — click or press ⌃Space to mute"
                    : "Talk to Zeus to act hands-free (⌃Space)"
            )

            TextField(
                controller.isRunning
                    ? "Steer Zeus live… (Enter to redirect mid-task)"
                    : (controller.isLiveVoiceMode
                        ? "Live Voice active — speak anytime, or type here…"
                        : "Tell Zeus what to do or ask how something works…"),
                text: $controller.inputText
            )
            .textFieldStyle(.plain)
            .font(.system(size: 13.5))
            .foregroundStyle(ZeusTheme.textPrimary)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.07)))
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
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ZeusTheme.electricGold))
                        .foregroundStyle(ZeusTheme.obsidianNight)
                }
                .buttonStyle(.plain)
                .disabled(controller.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button {
                    controller.pauseOrResume()
                } label: {
                    Image(systemName: controller.isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 12))
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.12)))
                        .foregroundStyle(ZeusTheme.textPrimary)
                }
                .buttonStyle(.plain)

                Button {
                    controller.emergencyStop()
                } label: {
                    Text("Stop")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ZeusTheme.warning.opacity(0.90)))
                        .foregroundStyle(ZeusTheme.textPrimary)
                }
                .buttonStyle(.plain)
                .help("Emergency stop (or press Esc twice)")
            } else {
                Button {
                    controller.submitOrSteer()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 24))
                        .foregroundStyle(ZeusTheme.electricGold)
                }
                .buttonStyle(.plain)
                .disabled(controller.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    @ViewBuilder
    private var talkToActPillContent: some View {
        if controller.isLiveVoiceMode {
            HStack(spacing: 6) {
                Circle()
                    .fill(ZeusTheme.liveVoice)
                    .frame(width: 7, height: 7)
                    .shadow(color: ZeusTheme.liveVoice.opacity(0.9), radius: 4)
                Image(systemName: "mic.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(ZeusTheme.liveVoice)
                Text("LIVE")
                    .font(.system(size: 11, weight: .black, design: .rounded))
                    .foregroundStyle(ZeusTheme.textPrimary)
                voiceLevelMeter(level: controller.micLevel)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(ZeusTheme.liveVoice.opacity(0.22))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(ZeusTheme.liveVoice.opacity(0.80), lineWidth: 1.2)
            )
        } else if controller.isListeningVoice {
            HStack(spacing: 6) {
                Image(systemName: "mic.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(ZeusTheme.warning)
                voiceLevelMeter(level: controller.micLevel)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(ZeusTheme.warning.opacity(0.20))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(ZeusTheme.warning.opacity(0.65), lineWidth: 1.1)
            )
        } else {
            HStack(spacing: 5) {
                Image(systemName: "mic.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(ZeusTheme.obsidianNight)
                Text("Talk")
                    .font(.system(size: 12, weight: .heavy, design: .rounded))
                    .foregroundStyle(ZeusTheme.obsidianNight)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [ZeusTheme.electricGold, ZeusTheme.goldBright],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            )
            .shadow(color: ZeusTheme.electricGold.opacity(0.32), radius: 8, y: 2)
        }
    }

    @ViewBuilder
    private func voiceLevelMeter(level: Float) -> some View {
        let clamped = min(1.0, max(0.0, CGFloat(level)))
        let weights: [CGFloat] = [0.44, 0.76, 1.0, 0.84, 0.50]
        HStack(alignment: .center, spacing: 2.5) {
            ForEach(Array(weights.enumerated()), id: \.offset) { idx, weight in
                let barHeight = 4.0 + (12.0 * clamped * weight)
                let isHot = clamped * weight > 0.65
                Capsule()
                    .fill(isHot ? ZeusTheme.liveVoice : ZeusTheme.electricGold)
                    .frame(width: 3, height: barHeight)
                    .animation(ZeusTheme.animation(.easeOut(duration: 0.08)), value: clamped)
                    .accessibilityHidden(idx > 0)
            }
        }
        .frame(height: 16)
    }

    // MARK: - Zeus Speech / Fallback Banner

    private var shouldShowSpeechOrFallbackBanner: Bool {
        !controller.lastSpokenText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || controller.activeFallbackNotice != nil
    }

    private var speechAndFallbackBanner: some View {
        HStack(spacing: 8) {
            if let fallback = controller.activeFallbackNotice {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(ZeusTheme.dryRun)
                    Text("Fallback: \(fallback)")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(ZeusTheme.dryRun)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(ZeusTheme.dryRun.opacity(0.14))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(ZeusTheme.dryRun.opacity(0.40), lineWidth: 0.9)
                )
            }

            if !controller.lastSpokenText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                HStack(spacing: 6) {
                    Text("🔊")
                        .font(.system(size: 11))
                    Text(controller.lastSpokenText)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(controller.isSpeakingVoice ? ZeusTheme.speakingCyan : ZeusTheme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    if controller.isSpeakingVoice {
                        Button("Mute") {
                            controller.interruptSpeaking()
                        }
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(ZeusTheme.speakingCyan)
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(ZeusTheme.obsidianNight.opacity(0.70))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(
                            controller.isSpeakingVoice ? ZeusTheme.speakingCyan.opacity(0.50) : ZeusTheme.obsidianBorder,
                            lineWidth: 0.9
                        )
                )
            }
        }
    }

    // MARK: - Confirmation Card

    private func confirmationCard(_ conf: (step: Int, action: DesktopAction, reason: String)) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 16))
                .foregroundStyle(ZeusTheme.dryRun)

            VStack(alignment: .leading, spacing: 2) {
                Text("Step \(conf.step): \(conf.action.summary)")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ZeusTheme.textPrimary)
                    .lineLimit(1)
                Text("\(conf.reason) (or say Yes / Allow All / No)")
                    .font(.system(size: 11))
                    .foregroundStyle(ZeusTheme.textSecondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                Button("Allow Once") {
                    controller.approveConfirmation(sessionWide: false)
                }
                .buttonStyle(.borderedProminent)
                .tint(ZeusTheme.electricGold)
                .controlSize(.small)

                Button("Allow Session") {
                    controller.approveConfirmation(sessionWide: true)
                }
                .buttonStyle(.bordered)
                .tint(ZeusTheme.actCyan)
                .controlSize(.small)

                Button("Deny") {
                    controller.denyConfirmation()
                }
                .buttonStyle(.bordered)
                .tint(ZeusTheme.warning)
                .controlSize(.small)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(ZeusTheme.dryRun.opacity(0.14))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(ZeusTheme.dryRun.opacity(0.45), lineWidth: 1)
                )
        )
    }

    // MARK: - Workflows Row

    private var workflowsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(controller.config.workflows) { wf in
                    Button {
                        controller.runWorkflow(wf)
                    } label: {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(wf.mode == .guide ? ZeusTheme.guide : ZeusTheme.act)
                                .frame(width: 5, height: 5)
                            Text(wf.name)
                                .font(.system(size: 11, weight: .medium))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.white.opacity(0.08)))
                        .foregroundStyle(ZeusTheme.textSecondary)
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 4)
                Text("⌃Space talk · Esc×2 stop · move mouse pauses")
                    .font(.system(size: 10))
                    .foregroundStyle(ZeusTheme.textMuted)
            }
        }
    }

    // MARK: - Expandable Step Activity Trace

    private var activityTraceSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Button {
                    if let anim = ZeusTheme.animation(.easeInOut(duration: 0.16)) {
                        withAnimation(anim) {
                            controller.isActivityExpanded.toggle()
                        }
                    } else {
                        controller.isActivityExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: controller.isActivityExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(ZeusTheme.electricGold)

                        Text("Activity")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(ZeusTheme.textSecondary)

                        Text("\(controller.stepLogs.count)")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.white.opacity(0.10)))
                            .foregroundStyle(ZeusTheme.electricGold)

                        if !controller.isActivityExpanded, let latest = controller.stepLogs.last {
                            Text(latest)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(logColor(for: latest))
                                .lineLimit(1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()

                if controller.isActivityExpanded {
                    Button("Clear Trace") {
                        controller.clearStepLogs()
                    }
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(ZeusTheme.textMuted)
                    .buttonStyle(.plain)
                }
            }

            if controller.isActivityExpanded {
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(controller.stepLogs.enumerated()), id: \.offset) { index, line in
                            HStack(alignment: .top, spacing: 6) {
                                Text(String(format: "%02d", index + 1))
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(ZeusTheme.textMuted)
                                Text(line)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(logColor(for: line))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .padding(7)
                }
                .frame(maxHeight: controller.pendingConfirmation == nil ? 72 : 52)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(ZeusTheme.obsidianNight.opacity(0.75))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(ZeusTheme.obsidianBorder, lineWidth: 1)
                        )
                )
            }
        }
        .padding(.top, 2)
    }

    private func logColor(for line: String) -> Color {
        if line.hasPrefix("✗") || line.localizedCaseInsensitiveContains("error") {
            return ZeusTheme.warning
        }
        if line.hasPrefix("✓") || line.hasPrefix("Highlight:") {
            return ZeusTheme.guide
        }
        if line.hasPrefix("Dry Run:") || line.hasPrefix("Paused:") || line.hasPrefix("↻") {
            return ZeusTheme.dryRun
        }
        if line.hasPrefix("Steered:") || line.hasPrefix("🔊") || line.hasPrefix("🗣") {
            return ZeusTheme.actCyan
        }
        return ZeusTheme.textSecondary
    }

    private var statusTint: Color {
        if controller.pendingConfirmation != nil { return ZeusTheme.dryRun }
        if controller.isLiveVoiceMode || controller.isListeningVoice { return ZeusTheme.liveVoice }
        if controller.isSpeakingVoice { return ZeusTheme.speakingCyan }
        if controller.isPaused { return ZeusTheme.dryRun }
        if controller.isRunning {
            return controller.config.interactionMode == .guide ? ZeusTheme.guide : ZeusTheme.act
        }
        return ZeusTheme.guide
    }
}
