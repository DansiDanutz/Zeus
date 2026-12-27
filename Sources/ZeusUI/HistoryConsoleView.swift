import SwiftUI
import ZeusBrain
import ZeusCore

/// iCode Dive-style session history & step replay console backed by persisted SessionTranscripts.
public struct HistoryConsoleView: View {
    @ObservedObject var controller: AppController
    @Environment(\.dismiss) private var dismiss
    private let onClose: (() -> Void)?

    public init(controller: AppController, onClose: (() -> Void)? = nil) {
        self.controller = controller
        self.onClose = onClose
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(ZeusTheme.obsidianBorder)
            HStack(spacing: 0) {
                sessionList
                    .frame(width: 262)
                Divider().overlay(ZeusTheme.obsidianBorder)
                detailPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 700, idealWidth: 860, maxWidth: .infinity, minHeight: 440, idealHeight: 580, maxHeight: .infinity)
        .background(ZeusTheme.obsidianNight)
        .preferredColorScheme(.dark)
        .onAppear { controller.refreshHistoryConsole() }
        .onDisappear { controller.closeHistoryConsole() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "play.rectangle.on.rectangle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(ZeusTheme.electricGold)
            VStack(alignment: .leading, spacing: 1) {
                Text("History")
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundStyle(ZeusTheme.textPrimary)
                Text("\(controller.historyConsoleSessions.count) tasks · click a step to see it again")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(ZeusTheme.textMuted)
            }
            Spacer()
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(ZeusTheme.textMuted)
                TextField("Search goals, actions, summaries…", text: $controller.historyConsoleQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(ZeusTheme.textPrimary)
                    .frame(width: 240)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.white.opacity(0.07))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .stroke(ZeusTheme.obsidianBorder, lineWidth: 0.9)
                    )
            )
            Button {
                controller.closeHistoryConsole()
                onClose?()
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(ZeusTheme.textSecondary)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Color.white.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .help("Close History Console")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var sessionList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                if controller.historyConsoleSessions.isEmpty {
                    Text(controller.historyConsoleQuery.isEmpty ? "No session history yet." : "No sessions match that search.")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(ZeusTheme.textMuted)
                        .padding(12)
                } else {
                    ForEach(controller.historyConsoleSessions) { session in
                        sessionRow(session)
                    }
                }
            }
            .padding(9)
        }
        .background(ZeusTheme.sidebarSurface)
    }

    private func sessionRow(_ session: HistorySessionSummary) -> some View {
        let selected = controller.historyConsoleSelectedID == session.id
        return Button {
            controller.selectHistorySession(session.id)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: 6) {
                    Circle()
                        .fill(outcomeColor(session.outcome))
                        .frame(width: 6, height: 6)
                        .padding(.top, 4)
                    Text(session.goal)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(ZeusTheme.textPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 2)
                }
                HStack(spacing: 6) {
                    Text(outcomeLabel(session.outcome))
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(outcomeColor(session.outcome))
                    Text("· \(session.stepCount) steps")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(ZeusTheme.textMuted)
                    Spacer()
                    Text(session.modifiedAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(ZeusTheme.textMuted)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(selected ? ZeusTheme.electricGold.opacity(0.14) : Color.white.opacity(0.045))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .stroke(selected ? ZeusTheme.electricGold.opacity(0.5) : Color.clear, lineWidth: 1)
                    )
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var detailPane: some View {
        if let transcript = controller.historyConsoleTranscript {
            let steps = HistoryConsoleModel.replaySteps(for: transcript)
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(transcript.goal)
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundStyle(ZeusTheme.textPrimary)
                        .lineLimit(2)
                    HStack(spacing: 8) {
                        badge(outcomeLabel(transcript.outcome), color: outcomeColor(transcript.outcome))
                        badge("\(transcript.provider.rawValue) · \(transcript.model)", color: ZeusTheme.auraCyan)
                        badge("\(steps.count) steps", color: ZeusTheme.textSecondary)
                    }
                    if let summary = transcript.finalSummary, !summary.isEmpty {
                        Text(summary)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(ZeusTheme.textSecondary)
                            .lineLimit(2)
                    }
                }
                .padding(.top, 12)
                .padding(.horizontal, 14)

                replayCanvas(steps: steps)
                    .padding(.horizontal, 14)

                replayControls(steps: steps)
                    .padding(.horizontal, 14)

                Divider().overlay(ZeusTheme.obsidianBorder)

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(steps) { step in
                            stepRow(step)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                }
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(ZeusTheme.textMuted)
                Text("Select a session to replay its recorded steps.")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ZeusTheme.textMuted)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func replayCanvas(steps: [HistoryReplayStep]) -> some View {
        let current: HistoryReplayStep? = {
            guard let index = controller.historyConsoleReplayIndex, steps.indices.contains(index) else { return nil }
            return steps[index]
        }()
        let normalized = HistoryConsoleModel.normalizedReplayPoint(
            x: current?.logicalX,
            y: current?.logicalY
        )
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(LinearGradient(
                    colors: [ZeusTheme.obsidianSurface, ZeusTheme.obsidianElevated.opacity(0.7)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ))
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    // 4-edge ruler grid
                    Path { path in
                        for i in 1..<4 {
                            let x = geo.size.width * CGFloat(i) / 4.0
                            path.move(to: CGPoint(x: x, y: 0))
                            path.addLine(to: CGPoint(x: x, y: geo.size.height))
                            let y = geo.size.height * CGFloat(i) / 4.0
                            path.move(to: CGPoint(x: 0, y: y))
                            path.addLine(to: CGPoint(x: geo.size.width, y: y))
                        }
                    }
                    .stroke(Color.white.opacity(0.06), lineWidth: 1)

                    if let normalized {
                        Ellipse()
                            .stroke(ZeusTheme.electricGold, lineWidth: 2)
                            .background(Ellipse().fill(ZeusTheme.electricGold.opacity(0.18)))
                            .frame(width: 34, height: 34)
                            .position(
                                x: min(max(CGFloat(normalized.x) * geo.size.width, 18), geo.size.width - 18),
                                y: min(max(CGFloat(normalized.y) * geo.size.height, 18), geo.size.height - 18)
                            )
                            .shadow(color: ZeusTheme.electricGold.opacity(0.6), radius: 8)
                    }

                    if let current {
                        Text(replayHeadline(current, hasPoint: normalized != nil))
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(ZeusTheme.textPrimary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(ZeusTheme.obsidianNight.opacity(0.82)))
                            .padding(8)
                    }
                }
            }
        }
        .frame(height: 156)
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(ZeusTheme.obsidianBorder, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func replayHeadline(_ step: HistoryReplayStep, hasPoint: Bool) -> String {
        let coords: String
        if let x = step.logicalX, let y = step.logicalY {
            coords = String(format: " (%.0f, %.0f)", x, y)
        } else {
            coords = hasPoint ? "" : " · no pointer target"
        }
        return "#\(step.index + 1) [\(step.verdict)] \(step.actionSummary)\(coords)"
    }

    private func replayControls(steps: [HistoryReplayStep]) -> some View {
        HStack(spacing: 8) {
            Button {
                controller.historyReplayPrevious()
            } label: {
                Label("Previous", systemImage: "chevron.left")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(controller.historyConsoleReplayIndex ?? 0 > 0 ? ZeusTheme.textPrimary : ZeusTheme.textMuted)
            .disabled(steps.isEmpty)

            Button {
                controller.historyReplayNext()
            } label: {
                Label("Next", systemImage: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(ZeusTheme.textPrimary)
            .disabled(steps.isEmpty)

            Button {
                controller.setHistoryReplayIndex(nil)
            } label: {
                Text("Exit Replay")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(ZeusTheme.textSecondary)
            }
            .buttonStyle(.plain)
            .disabled(controller.historyConsoleReplayIndex == nil)

            Spacer()

            if !steps.isEmpty, let index = controller.historyConsoleReplayIndex {
                Text("Step \(index + 1) of \(steps.count)")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(ZeusTheme.electricGold)
            } else if !steps.isEmpty {
                Text("Replay idle")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(ZeusTheme.textMuted)
            }
        }
    }

    private func stepRow(_ step: HistoryReplayStep) -> some View {
        let selected = controller.historyConsoleReplayIndex == step.index
        return Button {
            controller.setHistoryReplayIndex(step.index)
        } label: {
            HStack(alignment: .top, spacing: 7) {
                Text(String(format: "%02d", step.index + 1))
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(ZeusTheme.textMuted)
                Text(step.actionSummary)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(ZeusTheme.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .multilineTextAlignment(.leading)
                Text(step.verdict)
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(step.succeeded ? ZeusTheme.doneEmerald : ZeusTheme.textSecondary)
                Text("\(step.latencyMs)ms")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(ZeusTheme.textMuted)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(selected ? ZeusTheme.electricGold.opacity(0.14) : Color.white.opacity(0.035))
            )
        }
        .buttonStyle(.plain)
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .bold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.16)))
            .foregroundStyle(color)
            .lineLimit(1)
    }

    private func outcomeLabel(_ outcome: String) -> String {
        outcome.replacingOccurrences(of: "_", with: " ")
    }

    private func outcomeColor(_ outcome: String) -> Color {
        switch outcome.lowercased() {
        case "completed": ZeusTheme.doneEmerald
        case "running": ZeusTheme.auraCyan
        case "stopped", "asked_user", "unverified", "incomplete": ZeusTheme.dryRun
        case "failed", "blocked": ZeusTheme.warning
        default: ZeusTheme.textSecondary
        }
    }
}
