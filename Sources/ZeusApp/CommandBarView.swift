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
            if controller.pendingQuestion != nil {
                return ZeusTheme.electricGold.opacity(0.85)
            }
            if controller.isLiveVoiceMode || controller.isListeningVoice {
                return ZeusTheme.liveVoice.opacity(0.75)
            }
            if controller.isSpeakingVoice {
                return ZeusTheme.speakingCyan.opacity(0.72)
            }
            if controller.config.reviewMode == .dryRun {
                return ZeusTheme.dryRun.opacity(0.55)
            }
            return ZeusTheme.goldBorder
        }()

        VStack(alignment: .leading, spacing: 8) {
            dragGripStrip
            topBar
            heroInputRow
            if !controller.bufferedVoicePreview.isEmpty {
                bufferedVoiceBanner
            }
            if let question = controller.pendingQuestion {
                questionBanner(question)
            }
            if let confirmation = controller.pendingConfirmation {
                confirmationCard(confirmation)
            }
            if let fallback = controller.activeFallbackNotice {
                fallbackPill(fallback)
            }
            if !controller.conversationTurns.isEmpty {
                conversationDrawer
            } else if !controller.isRunning {
                workflowsRow
            }
            if !controller.stepLogs.isEmpty {
                activityFooterAndTrace
            }
        }
        .padding(.horizontal, 13)
        .padding(.top, 5)
        .padding(.bottom, 11)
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
                .fill(Color.white.opacity(0.28))
                .frame(width: 44, height: 3.5)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 10)
        .help("Drag to move Zeus anywhere")
    }

    // MARK: - Clean Skydive Top Bar (6 uncluttered controls)

    private var topBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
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
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(ZeusTheme.textPrimary)
            }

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
                Text(controller.statusLabel)
                    .font(.system(size: 10.5, weight: .semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(statusTint.opacity(0.20)))
                    .foregroundStyle(statusTint)
                    .lineLimit(1)
            }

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
            .frame(width: 102)

            if controller.config.reviewMode == .dryRun {
                Button {
                    controller.config.reviewMode = .safe
                    controller.saveConfig()
                } label: {
                    Text("Dry Run")
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(ZeusTheme.dryRun.opacity(0.24)))
                        .foregroundStyle(ZeusTheme.dryRun)
                }
                .buttonStyle(.plain)
                .help("Dry Run is active — click to switch back to Live execution")
            }

            Spacer(minLength: 4)

            // Model & Voice quick status pill (opens Control Center)
            Button(action: onOpenSettings) {
                HStack(spacing: 4) {
                    Image(systemName: "waveform")
                        .font(.system(size: 9.5, weight: .bold))
                    Text("\(controller.config.voiceEngine.shortBadgeName) · \(controller.config.model)")
                        .font(.system(size: 10.5, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(ZeusTheme.badgePillFill))
                .overlay(Capsule().stroke(ZeusTheme.badgePillBorder, lineWidth: 0.8))
                .foregroundStyle(ZeusTheme.textSecondary)
            }
            .buttonStyle(.plain)
            .help("Configure model, voice, and fallbacks in Zeus Control Center")

            Button {
                controller.config.voiceSpeakBackEnabled.toggle()
                controller.saveConfig()
            } label: {
                Image(systemName: controller.config.voiceSpeakBackEnabled ? "speaker.wave.2.fill" : "speaker.slash")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(controller.config.voiceSpeakBackEnabled ? ZeusTheme.guide : ZeusTheme.textMuted)
                    .padding(4)
            }
            .buttonStyle(.plain)
            .help("Toggle Voice Speak-Back (TTS)")

            Button(action: onOpenSettings) {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(ZeusTheme.textSecondary)
                    .padding(3)
            }
            .buttonStyle(.plain)
            .help("Open Zeus Control Center")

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

    // MARK: - Hero Input & Voice Row

    private var heroInputRow: some View {
        let placeholder: String = {
            if controller.isRunning {
                return "Steer Zeus live… (Enter to redirect)"
            }
            if controller.pendingQuestion != nil {
                return "Reply to Zeus by voice or type here…"
            }
            if controller.isLiveVoiceMode {
                return "Live Voice active — speak naturally, or type…"
            }
            return "Ask Zeus anything or tell it what to do…"
        }()

        return HStack(spacing: 8) {
            Button {
                controller.toggleVoiceRecording()
            } label: {
                talkToActPillContent
            }
            .buttonStyle(.plain)
            .help(
                controller.isLiveVoiceMode
                    ? "Live Voice Active — click or press ⌃Space to mute"
                    : "Talk to Zeus hands-free (⌃Space)"
            )

            TextField(placeholder, text: $controller.inputText)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .foregroundStyle(ZeusTheme.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.08)))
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

    // MARK: - Buffered Voice Clause Card

    private var bufferedVoiceBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "ellipsis.bubble.fill")
                .font(.system(size: 11.5, weight: .bold))
                .foregroundStyle(ZeusTheme.liveVoice)
            Text("Finishing thought: \"\(controller.bufferedVoicePreview)\"")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(ZeusTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            Button("Send Now") {
                controller.flushBufferedVoiceCommand()
            }
            .font(.system(size: 10.5, weight: .bold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(ZeusTheme.electricGold.opacity(0.24)))
            .foregroundStyle(ZeusTheme.electricGold)
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(ZeusTheme.liveVoice.opacity(0.14))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(ZeusTheme.liveVoice.opacity(0.45), lineWidth: 1)
                )
        )
    }

    // MARK: - Clarifying Question Card

    private func questionBanner(_ question: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "questionmark.bubble.fill")
                .font(.system(size: 13.5))
                .foregroundStyle(ZeusTheme.electricGold)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                Text("Zeus asks — speak or type your reply:")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(ZeusTheme.electricGold)
                Text(question)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(ZeusTheme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(ZeusTheme.electricGold.opacity(0.12))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(ZeusTheme.electricGold.opacity(0.50), lineWidth: 1)
                )
        )
    }

    // MARK: - Fallback Banner

    private func fallbackPill(_ fallback: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(ZeusTheme.dryRun)
            Text("Fallback: \(fallback)")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(ZeusTheme.dryRun)
                .lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(ZeusTheme.dryRun.opacity(0.14))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(ZeusTheme.dryRun.opacity(0.40), lineWidth: 0.9)
                )
        )
    }

    // MARK: - Live Skydive Conversation Thread

    private var conversationDrawer: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(controller.conversationTurns) { turn in
                    HStack(alignment: .top, spacing: 7) {
                        Text(turn.role == .user ? "You" : (turn.isQuestion ? "Zeus?" : "Zeus"))
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule().fill(
                                    turn.role == .user
                                        ? Color.white.opacity(0.14)
                                        : (turn.isQuestion ? ZeusTheme.electricGold.opacity(0.24) : ZeusTheme.actCyan.opacity(0.20))
                                )
                            )
                            .foregroundStyle(
                                turn.role == .user
                                    ? ZeusTheme.textSecondary
                                    : (turn.isQuestion ? ZeusTheme.electricGold : ZeusTheme.speakingCyan)
                            )
                            .frame(minWidth: 38, alignment: .center)

                        Text(turn.text)
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(ZeusTheme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(turn.role == .user ? Color.white.opacity(0.04) : ZeusTheme.obsidianNight.opacity(0.75))
                    )
                }
            }
            .padding(6)
        }
        .frame(maxHeight: 156)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(ZeusTheme.obsidianNight.opacity(0.65))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(ZeusTheme.obsidianBorder, lineWidth: 1)
                )
        )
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
                    .fixedSize(horizontal: false, vertical: true)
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

    // MARK: - Workflows Row (Clean Initial State)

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
                Text("⌃Space talk · Esc×2 stop")
                    .font(.system(size: 10))
                    .foregroundStyle(ZeusTheme.textMuted)
            }
        }
    }

    // MARK: - Footer Controls & Collapsible Step Trace

    private var activityFooterAndTrace: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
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
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(ZeusTheme.electricGold)
                        Text("Steps")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(ZeusTheme.textSecondary)
                        Text("\(controller.stepLogs.count)")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.white.opacity(0.10)))
                            .foregroundStyle(ZeusTheme.electricGold)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if !controller.annotations.isEmpty {
                    Button {
                        controller.clearAnnotations()
                    } label: {
                        Text("Clear Drawings")
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(ZeusTheme.guide.opacity(0.20)))
                            .foregroundStyle(ZeusTheme.guide)
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                if !controller.conversationTurns.isEmpty && !controller.isRunning {
                    Button {
                        controller.clearConversation()
                        controller.clearStepLogs()
                    } label: {
                        Label("New Chat", systemImage: "arrow.counterclockwise")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(ZeusTheme.textSecondary)
                    }
                    .buttonStyle(.plain)
                }

                if controller.isActivityExpanded {
                    Button("Clear Steps") {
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
                .frame(maxHeight: 74)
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
        .padding(.top, 1)
    }

    private func logColor(for line: String) -> Color {
        if line.hasPrefix("✗") || line.localizedCaseInsensitiveContains("error") {
            return ZeusTheme.warning
        }
        if line.hasPrefix("✓") || line.hasPrefix("Highlight:") {
            return ZeusTheme.guide
        }
        if line.hasPrefix("Dry Run:") || line.hasPrefix("Paused:") || line.hasPrefix("↻") || line.hasPrefix("?") {
            return ZeusTheme.dryRun
        }
        if line.hasPrefix("Steered:") || line.hasPrefix("🔊") || line.hasPrefix("🗣") {
            return ZeusTheme.actCyan
        }
        return ZeusTheme.textSecondary
    }

    private var statusTint: Color {
        if controller.pendingConfirmation != nil { return ZeusTheme.dryRun }
        if controller.pendingQuestion != nil { return ZeusTheme.electricGold }
        if controller.isLiveVoiceMode || controller.isListeningVoice { return ZeusTheme.liveVoice }
        if controller.isSpeakingVoice { return ZeusTheme.speakingCyan }
        if controller.isPaused { return ZeusTheme.dryRun }
        if controller.isRunning {
            return controller.config.interactionMode == .guide ? ZeusTheme.guide : ZeusTheme.act
        }
        return ZeusTheme.guide
    }
}
