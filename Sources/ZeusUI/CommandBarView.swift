import AppKit
import SwiftUI
import ZeusCore

/// Sleek Official-Skydive top-center compact liquid-glass pill + downward-expanding frosted sheet.
/// All UI state is driven by `@ObservedObject AppController` for CommandLineTools compatibility.
public struct CommandBarView: View {
    @ObservedObject var controller: AppController
    let onOpenSettings: () -> Void
    let onOpenModels: () -> Void
    let onOpenOnboarding: () -> Void
    let onHideCommandBar: () -> Void
    let onSnapToCenter: () -> Void
    let onOpenHistoryConsole: () -> Void
    let onMeasuredContentHeight: ((CGFloat) -> Void)?

    private enum PillVisualMode {
        case listening
        case acting
        case done
        case idle
    }

    public init(
        controller: AppController,
        onOpenSettings: @escaping () -> Void,
        onOpenModels: @escaping () -> Void = {},
        onOpenOnboarding: @escaping () -> Void,
        onHideCommandBar: @escaping () -> Void = {},
        onSnapToCenter: @escaping () -> Void = {},
        onOpenHistoryConsole: @escaping () -> Void = {},
        onMeasuredContentHeight: ((CGFloat) -> Void)? = nil
    ) {
        self.controller = controller
        self.onOpenSettings = onOpenSettings
        self.onOpenModels = onOpenModels
        self.onOpenOnboarding = onOpenOnboarding
        self.onHideCommandBar = onHideCommandBar
        self.onSnapToCenter = onSnapToCenter
        self.onOpenHistoryConsole = onOpenHistoryConsole
        self.onMeasuredContentHeight = onMeasuredContentHeight
    }

    public static let normalReplyFontSize: CGFloat = 12.5
    public static let questionAnswerFontSize: CGFloat = 40
    public static let questionAnswerHeaderFontSize: CGFloat = 18
    public static let questionAnswerCardWidth: CGFloat = 760
    public static let questionAnswerMaxScrollHeight: CGFloat = 460
    /// Pill row, sheet padding and the answer card's own chrome.
    private static let questionAnswerChromeHeight: CGFloat = 184
    /// Drawer header, tallest conversation list, footer and their gaps.
    private static let historyDrawerReservedHeight: CGFloat = 190
    private static let historyDrawerSpacing: CGFloat = 7

    static func activityLogHeight(stepCount: Int) -> CGFloat {
        min(88.0, max(28.0, CGFloat(stepCount) * 18.0 + 14.0))
    }

    /// Scroll height left for the answer. `expandedStepCount` is 0 when the activity log is collapsed.
    static func questionAnswerBodyLimit(
        hudHeight: CGFloat, isDrawerOpen: Bool, expandedStepCount: Int
    ) -> CGFloat {
        let activity = expandedStepCount > 0
            ? activityLogHeight(stepCount: expandedStepCount) + historyDrawerSpacing : 0
        let drawer = isDrawerOpen ? historyDrawerReservedHeight + activity : 0
        return min(questionAnswerMaxScrollHeight, max(48, hudHeight - questionAnswerChromeHeight - drawer))
    }

    public static func measuredReplyTextHeight(
        _ text: String, width: CGFloat = 366, fontSize: CGFloat = normalReplyFontSize,
        weight: NSFont.Weight = .medium, lineSpacing: CGFloat = 0
    ) -> CGFloat {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 20.0 }
        let font = NSFont.systemFont(ofSize: fontSize, weight: weight)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        let rect = (trimmed as NSString).boundingRect(
            with: NSSize(width: max(120.0, width), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font, .paragraphStyle: paragraph]
        )
        return max(20.0, ceil(rect.height) + 6.0)
    }

    private var pillMode: PillVisualMode {
        if controller.isRunning {
            return .acting
        }
        if controller.isListeningVoice || controller.isLiveVoiceMode {
            return .listening
        }
        if controller.isShowingDonePill {
            return .done
        }
        return .idle
    }

    private var hasSheet: Bool {
        controller.hasExpandedSheet
    }

    private var hasInputText: Bool {
        !controller.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var blossomState: BlossomVisualState {
        switch pillMode {
        case .listening: return .listening
        case .acting: return controller.isPaused ? .idle : .acting
        case .done: return .done
        case .idle: return .idle
        }
    }

    public var body: some View {
        let cornerRadius: CGFloat = hasSheet ? 22.0 : 26.0

        VStack(alignment: .leading, spacing: 0) {
            pillTopRow
                .frame(height: 44)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)

            if hasSheet {
                Divider()
                    .overlay(Color.white.opacity(0.12))
                    .padding(.horizontal, 12)

                frostedSheetContent
                    .padding(.horizontal, 12)
                    .padding(.top, 9)
                    .padding(.bottom, 11)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear {
                        onMeasuredContentHeight?(proxy.size.height)
                    }
                    .onChange(of: proxy.size.height) { _, newHeight in
                        onMeasuredContentHeight?(newHeight)
                    }
            }
        )
        // The height the person pulled the open bar to, also when its content needs less.
        .frame(minHeight: hasSheet ? controller.barScale.openHeight : nil, alignment: .top)
        .background(pillSurfaceBackground(cornerRadius: cornerRadius))
        .overlay(pillEdgeBorder(cornerRadius: cornerRadius))
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .frame(width: controller.isShowingQuestionAnswerCard ? controller.questionHUDSize.width : controller.preferredPillWidth, alignment: .top)
        .scaleEffect(controller.barScale.zoom, anchor: .top)
        .frame(maxHeight: .infinity, alignment: .top)
        .onHover { hovering in
            controller.setPillHovered(hovering)
        }
    }

    // MARK: - Translucent Glass Surface & Shimmer Edge

    @ViewBuilder
    private func pillSurfaceBackground(cornerRadius: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(hasSheet ? ZeusTheme.pillSheetFill : ZeusTheme.pillGlassFill)

            // Subtle ambient state wash inside glass pill.
            switch pillMode {
            case .listening:
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                ZeusTheme.auraEmerald.opacity(0.16),
                                ZeusTheme.auraCyan.opacity(0.10),
                                Color.clear,
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
            case .acting:
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                ZeusTheme.electricGold.opacity(0.12),
                                ZeusTheme.auraCyan.opacity(0.09),
                                Color.clear,
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            case .done:
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(ZeusTheme.doneEmerald.opacity(0.14))
            case .idle:
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.07), Color.clear],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            }

            // Skydive Blossom Metal liquid-glass material over the top pill row.
            BlossomMetalSurface(
                state: blossomState,
                micLevel: (pillMode == .acting && controller.isPaused) ? 0.0 : controller.micLevel,
                reduceMotion: ZeusTheme.shouldReduceMotion
            )
            .frame(height: 52)
            .frame(maxHeight: .infinity, alignment: .top)
            .allowsHitTesting(false)

            // Background drag area: drag pill anywhere, double-click snaps back to top-center.
            WindowDragArea(showsOpenHandCursor: false, onDoubleClick: onSnapToCenter)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
    }

    @ViewBuilder
    private func pillEdgeBorder(cornerRadius: CGFloat) -> some View {
        let reduceMotion = ZeusTheme.shouldReduceMotion
        switch pillMode {
        case .listening:
            let boost = Double(min(1.0, max(0.0, controller.micLevel)))
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(
                    ZeusTheme.listeningAuraGradient(opacity: 0.72 + 0.28 * boost),
                    lineWidth: 1.45 + CGFloat(boost) * 0.6
                )
                .shadow(color: ZeusTheme.auraEmerald.opacity(0.45), radius: 8)

        case .acting:
            let colors: [NSColor] = controller.isPaused
                ? [
                    NSColor(ZeusTheme.dryRun.opacity(0.65)),
                    NSColor(ZeusTheme.auraGold.opacity(0.45)),
                    NSColor(ZeusTheme.dryRun.opacity(0.65)),
                ]
                : [
                    NSColor(ZeusTheme.electricGold.opacity(0.95)),
                    NSColor(ZeusTheme.auraCyan.opacity(0.92)),
                    NSColor(ZeusTheme.auraGold.opacity(0.55)),
                    NSColor(Color.white.opacity(0.32)),
                    NSColor(ZeusTheme.electricGold.opacity(0.95)),
                ]
            ConicBorderGlowView(
                colors: colors,
                cornerRadius: cornerRadius,
                lineWidth: 1.5,
                haloWidth: 0,
                rotationPeriod: 2.8,
                animated: !controller.isPaused && !reduceMotion
            )
            .shadow(
                color: (controller.isPaused ? ZeusTheme.dryRun : ZeusTheme.auraCyan).opacity(0.30),
                radius: 7
            )
            .allowsHitTesting(false)

        case .done:
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(ZeusTheme.doneEmerald.opacity(0.88), lineWidth: 1.4)
                .shadow(color: ZeusTheme.doneEmerald.opacity(0.35), radius: 6)

        case .idle:
            let accent: Color? = {
                if controller.pendingQuestion != nil { return ZeusTheme.electricGold }
                if controller.pendingConfirmation != nil { return ZeusTheme.dryRun }
                if controller.config.reviewMode == .dryRun { return ZeusTheme.dryRun }
                return nil
            }()
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(ZeusTheme.pillGlassStroke(accent: accent, opacity: 0.78), lineWidth: 1.1)
        }
    }

    // MARK: - Top 44pt Compact Skydive Pill Row

    @ViewBuilder
    private var pillTopRow: some View {
        switch pillMode {
        case .listening:
            listeningPillRow
        case .acting:
            actingPillRow
        case .done:
            donePillRow
        case .idle:
            idlePillRow
        }
    }

    // 1. IDLE PILL (276x44 compact -> 410x44 on hover/focus)
    private var idlePillRow: some View {
        HStack(spacing: 7) {
            zeusEmblemGrip

            let hint = controller.pendingQuestion != nil ? "Reply to Zeus…" : "Talk or type…"
            TextField(
                "",
                text: $controller.inputText,
                onEditingChanged: { editing in
                    controller.setPillFocused(editing)
                }
            )
            .textFieldStyle(.plain)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(ZeusTheme.textPrimary)
            .accessibilityLabel(hint)
            .frame(maxWidth: .infinity, alignment: .leading)
            // The system's own hint is too dark on this glass.
            .background(alignment: .leading) {
                if controller.inputText.isEmpty {
                    Text(hint)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(ZeusTheme.textSecondary)
                        .lineLimit(1)
                        .accessibilityHidden(true)
                }
            }
            .onSubmit {
                controller.submitOrSteer()
            }

            if controller.isPillExpandedIdle {
                expandedIdleAccessoryControls
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }

            primaryRightActionButton
        }
    }

    private var expandedIdleAccessoryControls: some View {
        HStack(spacing: 5) {
            // Compact Mode cycle pill: Drive (Act+cursor) / BG (AX Background) / Guide
            Button {
                if controller.config.interactionMode == .guide {
                    controller.config.interactionMode = .act
                    controller.config.preferBackgroundAXClicks = false
                } else if !controller.config.preferBackgroundAXClicks {
                    controller.config.preferBackgroundAXClicks = true
                } else {
                    controller.config.interactionMode = .guide
                    controller.config.preferBackgroundAXClicks = false
                }
                controller.saveConfig()
            } label: {
                let isGuide = controller.config.interactionMode == .guide
                let isBG = !isGuide && controller.config.preferBackgroundAXClicks
                let tint = isGuide ? ZeusTheme.guide : (isBG ? ZeusTheme.speakingCyan : ZeusTheme.electricGold)
                let title = isGuide ? "Guide" : (isBG ? "Quiet" : "Act")
                HStack(spacing: 3) {
                    Circle()
                        .fill(tint)
                        .frame(width: 5, height: 5)
                    Text(title)
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(tint)
                        .fixedSize()
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(Capsule().fill(tint.opacity(0.14)))
                .overlay(Capsule().stroke(tint.opacity(0.35), lineWidth: 0.8))
            }
            .buttonStyle(.plain)
            .help("Act uses your pointer. Quiet works without it when possible. Guide only shows you. Click to change.")

            if controller.lastAnswerCardText != nil {
                Button {
                    controller.copyLastAnswer()
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(ZeusTheme.electricGold)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(ZeusTheme.electricGold.opacity(0.16)))
                }
                .buttonStyle(.plain)
                .help("Copy last answer")
            }

            // History / Steps drawer toggle
            Button {
                controller.toggleHistoryDrawer()
            } label: {
                let active = controller.isHistoryDrawerOpen
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(active ? ZeusTheme.electricGold : ZeusTheme.textSecondary)
                    .frame(width: 24, height: 24)
                    .background(
                        Circle().fill(active ? ZeusTheme.electricGold.opacity(0.18) : ZeusTheme.pillControlFill)
                    )
            }
            .buttonStyle(.plain)
            .help("Toggle history & steps drawer")

            roundMenu(icon: "cpu", help: "AI model: \(controller.modelSwitcher.name(of: controller.config.model, from: controller.config.provider)) · \(controller.config.provider.shortName)") {
                ModelMenuItems(switcher: controller.modelSwitcher, onManage: onOpenModels)
            }

            // Settings gear
            Button(action: onOpenSettings) {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(ZeusTheme.textSecondary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(ZeusTheme.pillControlFill))
            }
            .buttonStyle(.plain)
            .help("Settings")

            roundMenu(icon: "xmark", help: "Hide or quit Zeus, or change its size") {
                Button("Hide (⌥Space brings it back)", action: onHideCommandBar)
                Button("Quit Zeus") { NSApplication.shared.terminate(nil) }
                Divider()
                Button("Larger") { controller.setBarScale(controller.barScale.larger) }
                Button("Smaller") { controller.setBarScale(controller.barScale.smaller) }
                Button("Usual size") { controller.setBarScale(.normal) }
            }
        }
    }

    private func roundMenu<Items: View>(icon: String, help: String, @ViewBuilder items: () -> Items) -> some View {
        Menu(content: items) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(ZeusTheme.textSecondary)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .frame(width: 24, height: 24)
        .background(Circle().fill(ZeusTheme.pillControlFill))
        .help(help)
        .accessibilityLabel(help)
    }

    public static func listeningPlaceholderLabel(statusLabel: String) -> String {
        if statusLabel == "Live Socket…" {
            return "Connecting…"
        }
        if statusLabel.hasPrefix("Live ") {
            return "Listening · Live…"
        }
        return "Listening…"
    }

    // 2. LISTENING PILL (Emerald/Cyan + Live Streaming Words + VoiceRidgeWaveView + Circular Stop)
    private var listeningPillRow: some View {
        let liveWords: String = {
            if !controller.livePartialTranscript.isEmpty {
                return controller.livePartialTranscript
            }
            if !controller.bufferedVoicePreview.isEmpty {
                return controller.bufferedVoicePreview
            }
            return Self.listeningPlaceholderLabel(statusLabel: controller.statusLabel)
        }()
        let hasWords = !controller.livePartialTranscript.isEmpty || !controller.bufferedVoicePreview.isEmpty

        return HStack(spacing: 8) {
            zeusEmblemGrip

            Text(liveWords)
                .font(.system(size: 12.5, weight: hasWords ? .semibold : .medium))
                .foregroundStyle(hasWords ? ZeusTheme.textPrimary : ZeusTheme.auraEmerald.opacity(0.88))
                .lineLimit(1)
                .truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)

            VoiceRidgeWaveView(
                level: controller.micLevel,
                samples: controller.micLevelSamples,
                accentPrimary: ZeusTheme.auraEmerald,
                accentSecondary: ZeusTheme.auraCyan
            )
            .frame(width: 82, height: 22)

            circularStopButton(help: "Stop listening (⌃Space)") {
                controller.toggleVoiceRecording()
            }
        }
    }

    // 3. WORKING / ACTING PILL (Gold/Cyan Shimmer Edge + Live Verb + Circular Stop)
    private var actingPillRow: some View {
        let verb = controller.liveActionVerb.isEmpty ? controller.statusLabel : controller.liveActionVerb

        return HStack(spacing: 8) {
            zeusEmblemGrip

            HStack(spacing: 6) {
                Circle()
                    .fill(controller.isPaused ? ZeusTheme.dryRun : ZeusTheme.electricGold)
                    .frame(width: 6, height: 6)
                    .shadow(color: (controller.isPaused ? ZeusTheme.dryRun : ZeusTheme.electricGold).opacity(0.9), radius: 4)

                Text(verb)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(ZeusTheme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if controller.activeLaneCount > 1 {
                    Text("(\(controller.activeLaneCount) lanes)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(ZeusTheme.auraCyan)
                        .fixedSize()
                }
            }
            .frame(maxWidth: 96, alignment: .leading)

            steerInput

            if controller.canStartParallelTask {
                Button {
                    controller.showingParallelPrompt = true
                } label: {
                    Image(systemName: "plus.circle")
                        .foregroundStyle(ZeusTheme.auraCyan)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Start parallel task")
                .help("Start a separate task alongside the current one")
                .popover(isPresented: $controller.showingParallelPrompt) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("New parallel task").font(.headline)
                        TextField("What should Zeus do?", text: $controller.parallelPrompt)
                            .onSubmit { controller.submitParallelTask() }
                        HStack {
                            Spacer()
                            Button("Cancel") { controller.showingParallelPrompt = false }
                            Button(controller.isPaused ? "Resume All & Start" : "Start") { controller.submitParallelTask() }
                                .disabled(controller.parallelPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    .padding()
                    .frame(width: 300)
                }
            }

            if controller.isPillHovered || controller.isPaused {
                Button {
                    controller.pauseOrResume()
                } label: {
                    Image(systemName: controller.isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(ZeusTheme.textPrimary)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(ZeusTheme.pillControlFill))
                }
                .buttonStyle(.plain)
                .help(controller.isPaused ? "Resume Zeus" : "Pause Zeus")

                Button {
                    controller.toggleHistoryDrawer()
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(controller.isHistoryDrawerOpen ? ZeusTheme.electricGold : ZeusTheme.textSecondary)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(ZeusTheme.pillControlFill))
                }
                .buttonStyle(.plain)
                .help("Toggle steps drawer")
            }

            circularStopButton(help: "Emergency stop (Esc×2)") {
                controller.emergencyStop()
            }
        }
    }

    // Inline with the acting row: the HUD panel stays 52pt without a sheet, so a second row would be clipped.
    private var steerInput: some View {
        HStack(spacing: 4) {
            TextField(
                "Steer running task…",
                text: $controller.inputText,
                onEditingChanged: { editing in
                    controller.setPillFocused(editing)
                }
            )
            .textFieldStyle(.plain)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(ZeusTheme.textPrimary)
            .frame(minWidth: 72, maxWidth: .infinity)
            .accessibilityLabel("Steer running task")
            .onSubmit {
                controller.submitOrSteer()
            }

            Button {
                controller.submitOrSteer()
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(hasInputText ? ZeusTheme.electricGold : ZeusTheme.textSecondary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .disabled(!hasInputText)
            .accessibilityLabel("Send steering correction")
            .help("Send a mid-run correction to Zeus")
        }
        .padding(.leading, 8)
        .padding(.trailing, 3)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(ZeusTheme.pillFieldFill))
    }

    // 4. DONE PILL (Crisp Green Checkmark Pill Collapsing Back to Idle after 2.2s)
    private var donePillRow: some View {
        HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(ZeusTheme.doneEmerald.opacity(0.22))
                    .frame(width: 26, height: 26)
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(ZeusTheme.doneEmerald)
            }
            .overlay(WindowDragArea(showsOpenHandCursor: true, onDoubleClick: onSnapToCenter))

            Text(controller.donePillMessage)
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(ZeusTheme.textPrimary)
                .lineLimit(1)

            Spacer(minLength: 4)

            Button {
                controller.toggleHistoryDrawer()
            } label: {
                Text("Steps")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(ZeusTheme.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(ZeusTheme.pillControlFill))
            }
            .buttonStyle(.plain)

            primaryRightActionButton
        }
    }

    // MARK: - Left 24px Zeus Emblem & Right 30px Mic/Stop Slot

    private var zeusEmblemGrip: some View {
        ZStack {
            if let appIcon = NSApp.applicationIconImage {
                Image(nsImage: appIcon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 24, height: 24)
                    .clipShape(Circle())
                    .overlay(
                        Circle().stroke(
                            pillMode == .listening
                                ? ZeusTheme.auraEmerald.opacity(0.85)
                                : (pillMode == .acting ? ZeusTheme.electricGold.opacity(0.85) : Color.white.opacity(0.22)),
                            lineWidth: 1.0
                        )
                    )
            } else {
                ZStack {
                    Circle()
                        .fill(ZeusTheme.obsidianNight)
                        .frame(width: 24, height: 24)
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 12, weight: .black))
                        .foregroundStyle(ZeusTheme.electricGold)
                }
            }
            WindowDragArea(showsOpenHandCursor: true, onDoubleClick: onSnapToCenter)
                .frame(width: 24, height: 24)
        }
        .frame(width: 24, height: 24)
        .help("Drag to move Zeus · Double-click to snap top-center")
    }

    @ViewBuilder
    private var primaryRightActionButton: some View {
        if hasInputText {
            Button {
                controller.submitOrSteer()
            } label: {
                ZStack {
                    Circle()
                        .fill(ZeusTheme.micButtonGradient)
                        .frame(width: 30, height: 30)
                        .shadow(color: ZeusTheme.electricGold.opacity(0.38), radius: 6, y: 1)
                    Image(systemName: "arrow.up")
                        .font(.system(size: 13, weight: .black))
                        .foregroundStyle(ZeusTheme.obsidianNight)
                }
            }
            .buttonStyle(.plain)
            .help("Send command (Enter)")
        } else {
            Button {
                controller.toggleVoiceRecording()
            } label: {
                ZStack {
                    Circle()
                        .fill(ZeusTheme.micButtonGradient)
                        .frame(width: 30, height: 30)
                        .shadow(color: ZeusTheme.electricGold.opacity(0.42), radius: 7, y: 1)
                    Image(systemName: "mic.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(ZeusTheme.obsidianNight)
                }
            }
            .buttonStyle(.plain)
            .help("Talk to Zeus (⌃Space)")
        }
    }

    private func circularStopButton(help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(ZeusTheme.stopButtonGradient)
                    .frame(width: 30, height: 30)
                    .shadow(color: ZeusTheme.warning.opacity(0.45), radius: 7, y: 1)
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(Color.white)
                    .frame(width: 10, height: 10)
            }
        }
        .buttonStyle(.plain)
        .help(help)
    }

    // MARK: - Downward Expanding Frosted Sheet

    private var frostedSheetContent: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let question = controller.pendingQuestion {
                questionCard(question)
            }

            if let confirmation = controller.pendingConfirmation {
                confirmationCard(confirmation)
            }

            if !controller.liveReplyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                liveReplyCard(controller.liveReplyText)
            }

            if controller.isHistoryDrawerOpen {
                historyDrawerSection
            }
        }
    }

    private func questionCard(_ question: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "questionmark.bubble.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(ZeusTheme.electricGold)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Zeus asks — speak or type your reply:")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(ZeusTheme.electricGold)
                    Text(question)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(ZeusTheme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
            }

            if pillMode != .idle {
                HStack(spacing: 6) {
                    TextField("Type reply…", text: $controller.inputText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(ZeusTheme.textPrimary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(ZeusTheme.pillFieldFill))
                        .onSubmit {
                            controller.submitOrSteer()
                        }
                    Button("Send") {
                        controller.submitOrSteer()
                    }
                    .font(.system(size: 11, weight: .bold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(ZeusTheme.electricGold))
                    .foregroundStyle(ZeusTheme.obsidianNight)
                    .buttonStyle(.plain)
                    .disabled(!hasInputText)
                }
            }
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(ZeusTheme.electricGold.opacity(0.11))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(ZeusTheme.electricGold.opacity(0.45), lineWidth: 1)
                )
        )
    }

    private func confirmationCard(_ conf: (step: Int, action: DesktopAction, reason: String)) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(ZeusTheme.dryRun)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Step \(conf.step): \(conf.action.summary)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(ZeusTheme.textPrimary)
                        .lineLimit(2)
                    Text("\(conf.reason) · Say Yes, Allow All, or No")
                        .font(.system(size: 10.5))
                        .foregroundStyle(ZeusTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
            }

            HStack(spacing: 6) {
                Button("Allow Once") {
                    controller.approveConfirmation(sessionWide: false)
                }
                .buttonStyle(.borderedProminent)
                .tint(ZeusTheme.electricGold)
                .controlSize(.small)
                .disabled(!controller.isConfirmationAllowArmed)

                Button("Allow Session") {
                    controller.approveConfirmation(sessionWide: true)
                }
                .buttonStyle(.bordered)
                .tint(ZeusTheme.actCyan)
                .controlSize(.small)
                .disabled(!controller.isConfirmationAllowArmed)

                Spacer()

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
                        .stroke(ZeusTheme.dryRun.opacity(0.48), lineWidth: 1)
                )
        )
    }

    @ViewBuilder
    private func liveReplyCard(_ text: String) -> some View {
        if controller.isShowingQuestionAnswerCard {
            questionAnswerCard(text)
        } else {
            normalReplyCard(text)
        }
    }

    private func questionAnswerCard(_ text: String) -> some View {
        let size = controller.questionHUDSize
        return QuestionAnswerCard(
            answer: AttributedString(text), accent: ZeusTheme.auraCyan,
            width: size.width - 24,
            bodyLimit: Self.questionAnswerBodyLimit(
                hudHeight: size.height,
                isDrawerOpen: controller.isHistoryDrawerOpen,
                expandedStepCount: controller.isActivityExpanded ? controller.stepLogs.count : 0
            ),
            workflowName: controller.liveReplyWorkflowName,
            dismiss: controller.dismissLiveReply
        )
    }

    private func normalReplyCard(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(ZeusTheme.auraCyan)
                Text("Zeus")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(ZeusTheme.auraCyan)
                if let workflowName = controller.liveReplyWorkflowName, !workflowName.isEmpty {
                    Text("· \(workflowName)")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(ZeusTheme.electricGold)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .accessibilityLabel("Saved workflow: \(workflowName)")
                }
                Spacer(minLength: 4)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(ZeusTheme.textSecondary)
                }
                .buttonStyle(.plain)
                .help("Copy reply")
                Button {
                    controller.dismissLiveReply()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(ZeusTheme.textMuted)
                }
                .buttonStyle(.plain)
                .help("Dismiss reply")
            }

            let textHeight = Self.measuredReplyTextHeight(text)
            if textHeight <= 150.0 {
                Text(text)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(ZeusTheme.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    Text(text)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(ZeusTheme.textPrimary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(height: 150.0)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(ZeusTheme.auraCyan.opacity(0.09))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(ZeusTheme.auraCyan.opacity(0.36), lineWidth: 1)
                )
        )
    }

    private var historyDrawerSection: some View {
        VStack(alignment: .leading, spacing: Self.historyDrawerSpacing) {
            // Drawer control header (New Chat / Steps / Clear Drawings / Hide)
            HStack(spacing: 7) {
                Button {
                    controller.isActivityExpanded.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: controller.isActivityExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(ZeusTheme.electricGold)
                        Text("Steps")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(ZeusTheme.textPrimary)
                        Text("\(controller.stepLogs.count)")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.white.opacity(0.10)))
                            .foregroundStyle(ZeusTheme.electricGold)
                    }
                }
                .buttonStyle(.plain)

                if !controller.annotations.isEmpty || !controller.inkCanvas.items.isEmpty {
                    Button {
                        controller.clearAnnotations()
                    } label: {
                        Text("Clear Ink")
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(ZeusTheme.guide.opacity(0.20)))
                            .foregroundStyle(ZeusTheme.guide)
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                if !controller.conversationTurns.isEmpty || !controller.stepLogs.isEmpty {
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

                Button(action: onOpenHistoryConsole) {
                    Label("Replay", systemImage: "play.rectangle.on.rectangle")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(controller.isHistoryConsoleOpen ? ZeusTheme.electricGold : ZeusTheme.textSecondary)
                }
                .buttonStyle(.plain)
                .help("Look at earlier tasks step by step")

                Button(action: onHideCommandBar) {
                    Image(systemName: "eye.slash")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(ZeusTheme.textMuted)
                }
                .buttonStyle(.plain)
                .help("Hide Pill (⌥Space to reopen)")

                Button {
                    controller.isHistoryDrawerOpen = false
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(ZeusTheme.textMuted)
                        .padding(3)
                }
                .buttonStyle(.plain)
                .help("Collapse drawer")
            }

            if let fallback = controller.activeFallbackNotice {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(ZeusTheme.dryRun)
                    Text("Fallback: \(fallback)")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(ZeusTheme.dryRun)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(ZeusTheme.dryRun.opacity(0.14)))
            }

            if !controller.conversationTurns.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(controller.conversationTurns.suffix(8)) { turn in
                            HStack(alignment: .top, spacing: 6) {
                                Text(turn.role == .user ? "You" : (turn.isQuestion ? "Zeus?" : "Zeus"))
                                    .font(.system(size: 9.5, weight: .bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(
                                        Capsule().fill(
                                            turn.role == .user
                                                ? Color.white.opacity(0.12)
                                                : (turn.isQuestion ? ZeusTheme.electricGold.opacity(0.22) : ZeusTheme.auraCyan.opacity(0.20))
                                        )
                                    )
                                    .foregroundStyle(
                                        turn.role == .user
                                            ? ZeusTheme.textSecondary
                                            : (turn.isQuestion ? ZeusTheme.electricGold : ZeusTheme.auraCyan)
                                    )
                                    .frame(minWidth: 34, alignment: .center)

                                Text(turn.text)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(ZeusTheme.textPrimary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(turn.role == .user ? Color.white.opacity(0.04) : ZeusTheme.obsidianNight.opacity(0.65))
                            )
                        }
                    }
                    .padding(5)
                }
                .frame(height: min(132.0, max(44.0, CGFloat(min(controller.conversationTurns.count, 8)) * 38.0)))
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(ZeusTheme.obsidianNight.opacity(0.55))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(ZeusTheme.obsidianBorder, lineWidth: 0.9)
                        )
                )
            } else if !controller.config.workflows.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(controller.config.workflows) { wf in
                            Button {
                                controller.isHistoryDrawerOpen = false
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
                    }
                }
            }

            if controller.isActivityExpanded && !controller.stepLogs.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(controller.stepLogs.enumerated()), id: \.offset) { index, line in
                            HStack(alignment: .top, spacing: 5) {
                                Text(String(format: "%02d", index + 1))
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundStyle(ZeusTheme.textMuted)
                                Text(line)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(logColor(for: line))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .padding(6)
                }
                .frame(height: Self.activityLogHeight(stepCount: controller.stepLogs.count))
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(ZeusTheme.obsidianNight.opacity(0.72))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(ZeusTheme.obsidianBorder, lineWidth: 0.9)
                        )
                )
            }

            HStack(spacing: 6) {
                Text("\(controller.config.provider.shortName) · \(controller.modelSwitcher.name(of: controller.config.model, from: controller.config.provider))")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(ZeusTheme.textMuted)
                    .lineLimit(1)
                Spacer()
                Text("⌃Space talk · Esc×2 stop")
                    .font(.system(size: 9.5))
                    .foregroundStyle(ZeusTheme.textMuted)
            }
        }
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
}


/// Shared typography and chrome for the interactive HUD and the click-through annotation.
struct QuestionAnswerCard: View {
    let answer: AttributedString
    let accent: Color
    let width: CGFloat
    let bodyLimit: CGFloat
    var icon = "bolt.fill"
    var step: Int?
    var workflowName: String? = nil
    var dismiss: (() -> Void)?

    private var text: String { String(answer.characters) }
    private var padding: CGFloat { dismiss == nil ? 24 : 20 }
    private var measuredHeight: CGFloat {
        CommandBarView.measuredReplyTextHeight(
            text, width: max(240, width - 48), fontSize: CommandBarView.questionAnswerFontSize,
            weight: .semibold, lineSpacing: 6
        )
    }

    // Two 12pt gaps, a 34pt badge and the divider.
    var estimatedHeight: CGFloat { min(measuredHeight, bodyLimit) + 2 * padding + 60 }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: dismiss == nil ? 22 : 20, style: .continuous)
        let content = Text(answer)
            .font(.system(size: CommandBarView.questionAnswerFontSize, weight: .semibold))
            .foregroundStyle(ZeusTheme.textPrimary)
            .lineSpacing(6)
            .multilineTextAlignment(.leading)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)

        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(ZeusTheme.obsidianNight)
                    .frame(width: 34, height: 34)
                    .background(accent, in: Circle())
                Text("ANSWER")
                    .font(.system(size: CommandBarView.questionAnswerHeaderFontSize, weight: .heavy, design: .rounded))
                    .tracking(1.4)
                    .foregroundStyle(accent)
                if let workflowName, !workflowName.isEmpty {
                    Text("· \(workflowName)")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(ZeusTheme.electricGold)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .accessibilityLabel("Saved workflow: \(workflowName)")
                }
                Spacer()
                if let step {
                    Text("#\(step)").bold().padding(6)
                        .background(accent.opacity(0.18), in: Capsule())
                        .foregroundStyle(accent)
                }
                if let dismiss {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    } label: { Image(systemName: "doc.on.doc").frame(width: 30, height: 30) }
                    .accessibilityLabel("Copy answer").help("Copy answer")
                    Button(action: dismiss) { Image(systemName: "xmark").frame(width: 30, height: 30) }
                        .accessibilityLabel("Dismiss answer").help("Dismiss answer")
                }
            }
            .font(.system(size: 15, weight: .bold))
            .buttonStyle(.plain)
            .foregroundStyle(ZeusTheme.textPrimary)
            Divider().overlay(accent.opacity(0.55))
            if measuredHeight > bodyLimit {
                if dismiss != nil {
                    ScrollView { content }.frame(height: bodyLimit)
                } else {
                    content
                        .frame(maxHeight: max(48, bodyLimit - 28), alignment: .top)
                        .clipped()
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.and.down.text.horizontal")
                        Text("Full answer in Zeus bar — scroll or copy")
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(accent)
                }
            } else {
                content
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, padding)
        .frame(width: width, alignment: .leading)
        .background(ZeusTheme.obsidianGlass, in: shape)
        .background(ZeusTheme.obsidianNight.opacity(0.92), in: shape)
        .overlay(shape.strokeBorder(
            LinearGradient(colors: [accent, ZeusTheme.electricGold], startPoint: .topLeading, endPoint: .bottomTrailing),
            lineWidth: 2
        ))
        .shadow(color: .black.opacity(dismiss == nil ? 0.65 : 0.35), radius: 16, y: 7)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Answer")
        .accessibilityValue(text)
    }
}
