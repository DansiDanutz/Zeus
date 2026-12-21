import AppKit
import Foundation
import SwiftUI
import Testing
import ZeusBrain
import ZeusCore
@testable import ZeusUI

@Suite("UI rendering 2.6", .serialized)
@MainActor
struct UIRendering26Tests {
    private func fixtureController() throws -> (AppController, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-ui-render-\(UUID().uuidString)", isDirectory: true)
        var config = ZeusConfig()
        config.provider = .demo
        config.remoteDesktop.enabled = false
        let store = ConfigStore(configURL: directory.appendingPathComponent("config.json"))
        try store.save(config)
        return (AppController(
            configStore: store,
            learningStore: SelfLearningStore(memoryURL: directory.appendingPathComponent("memory.json")),
            historyStore: HistoryStore(directory: directory.appendingPathComponent("history", isDirectory: true))
        ), directory)
    }

    private func render(_ view: some View, width: CGFloat, height: CGFloat) async {
        // Let pending UI callbacks run between expensive SwiftUI layouts.
        await Task.yield()
        let host = NSHostingView(rootView: AnyView(view))
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.width > 0)
        #expect(host.fittingSize.height > 0)
    }

    @Test("All onboarding pages render from fixture configuration")
    func onboardingPages() async throws {
        let (controller, directory) = try fixtureController()
        defer { try? FileManager.default.removeItem(at: directory) }
        for step in 1...4 {
            let state = OnboardingUIState()
            state.step = step
            state.apiKeyInput = step == 2 ? "fixture-key-not-saved" : ""
            state.keySavedMessage = step == 2 ? "Fixture status" : nil
            await render(OnboardingView(controller: controller, uiState: state, onFinish: {}), width: 700, height: 690)
        }
    }

    @Test("Command bar renders idle, expanded, listening, acting, paused, done, and sheet states")
    func commandBarStates() async throws {
        let (controller, directory) = try fixtureController()
        defer { try? FileManager.default.removeItem(at: directory) }
        func draw() async {
            await render(CommandBarView(controller: controller, onOpenSettings: {}, onOpenOnboarding: {}), width: 430, height: 560)
        }

        await draw()
        controller.isPillHovered = true
        controller.inputText = "Open the fixture document"
        controller.lastAnswerCardText = "Fixture answer"
        await draw()
        controller.isPillHovered = false
        controller.inputText = ""
        controller.isListeningVoice = true
        controller.micLevel = 0.72
        controller.micLevelSamples = [0, 0.2, 0.8, 0.4, 1, 0.1]
        await draw()
        controller.isListeningVoice = false
        controller.isRunning = true
        controller.liveActionVerb = "Inspecting fixture"
        await draw()
        controller.isPaused = true
        await draw()
        controller.isRunning = false
        controller.isPaused = false
        controller.isShowingDonePill = true
        controller.donePillMessage = "Fixture complete"
        await draw()
        controller.isShowingDonePill = false
        controller.pendingQuestion = "Which fixture should I use?"
        await draw()
        controller.pendingQuestion = nil
        controller.liveReplyText = "A deterministic caption rendered without speech."
        await draw()
        controller.liveReplyText = ""
        controller.pendingConfirmation = (
            step: 4,
            action: .click(target: .query("Fixture Delete"), button: .left, clicks: 1),
            reason: "Fixture destructive action"
        )
        controller.isConfirmationAllowArmed = true
        await draw()
        controller.pendingConfirmation = nil
        controller.pendingReview = (step: 5, milliseconds: 900, deadline: Date().addingTimeInterval(1))
        await draw()
        controller.pendingReview = nil
        controller.isHistoryDrawerOpen = true
        controller.stepLogs = ["Captured fixture", "Rendered state", "Verified layout"]
        await draw()
    }

    @Test("History console renders empty, filtered-empty, and populated summary states")
    func historyConsoleStates() async throws {
        let (controller, directory) = try fixtureController()
        defer { try? FileManager.default.removeItem(at: directory) }
        await render(HistoryConsoleView(controller: controller), width: 860, height: 580)
        controller.historyConsoleQuery = "no-match-fixture"
        await render(HistoryConsoleView(controller: controller), width: 860, height: 580)
        controller.historyConsoleSessions = [
            HistorySessionSummary(
                id: "fixture-session", goal: "Render a fixture", provider: "demo", model: "demo",
                startedAt: "2026-12-20T00:00:00Z", endedAt: "2026-12-20T00:00:01Z",
                outcome: "completed", finalSummary: "Rendered safely", stepCount: 3,
                modifiedAt: Date(timeIntervalSince1970: 1_800_000_000)
            ),
            HistorySessionSummary(
                id: "fixture-failed", goal: "Exercise error color", provider: "demo", model: "demo",
                startedAt: "2026-12-20T00:00:00Z", endedAt: nil,
                outcome: "failed", finalSummary: nil, stepCount: 1,
                modifiedAt: Date(timeIntervalSince1970: 1_800_000_001)
            ),
        ]
        controller.historyConsoleQuery = ""
        controller.historyConsoleSelectedID = "fixture-session"
        await render(HistoryConsoleView(controller: controller), width: 860, height: 580)
    }

    @Test("Reticle overlay renders aura, reticles, annotation styles, and companion states")
    func reticleOverlayStates() async throws {
        let (controller, directory) = try fixtureController()
        defer { try? FileManager.default.removeItem(at: directory) }
        controller.config.showScreenEdgeGlow = true
        controller.isListeningVoice = true
        controller.micLevel = 0.8
        controller.reticleHighlight = ReticleHighlight(
            logicalX: 500, logicalY: 400, label: "Fixture target", isDryRun: false
        )
        controller.annotations = AnnotationStyle.allCases.enumerated().map { index, style in
            ScreenAnnotation(
                id: "fixture-\(style.rawValue)", style: style,
                logicalX: Double(80 + (index % 5) * 180), logicalY: Double(80 + (index / 5) * 220),
                endLogicalX: Double(160 + (index % 5) * 180), endLogicalY: Double(150 + (index / 5) * 220),
                points: style == .stroke || style == .pen ? [[100, 100], [150, 140], [210, 110]] : nil,
                stepNumber: style == .step ? index + 1 : nil,
                label: "Fixture \(style.rawValue)", iconName: style == .callout ? "star.fill" : nil
            )
        }
        await render(ReticleOverlayView(controller: controller), width: 1_000, height: 800)

        controller.annotations = []
        controller.reticleHighlight = ReticleHighlight(
            logicalX: 350, logicalY: 260, label: "DRY RUN · Fixture", isDryRun: true, mode: .guide
        )
        await render(ReticleOverlayView(controller: controller), width: 1_000, height: 800)

        controller.isListeningVoice = false
        controller.isRunning = true
        controller.isPaused = true
        controller.config.showCompanionPointer = true
        controller.buddy.setThinking(verb: "Fixture thinking")
        await render(ReticleOverlayView(controller: controller), width: 1_000, height: 800)
        controller.buddy.setWaiting(verb: "Fixture waiting")
        await render(ReticleOverlayView(controller: controller), width: 1_000, height: 800)
        controller.buddy.setDone(ok: true, verb: "Fixture done")
        await render(ReticleOverlayView(controller: controller), width: 1_000, height: 800)
        controller.buddy.hide()
    }

    @Test("Voice ridge renders silence, clamped samples, and active audio")
    func voiceRidgeStates() async {
        await render(VoiceRidgeWaveView(level: 0), width: 380, height: 72)
        await render(VoiceRidgeWaveView(level: 0.65, samples: [-1, 0, 0.2, 0.9, 2]), width: 380, height: 72)
        await render(VoiceRidgeWaveView(level: 1, samples: Array(repeating: 0.75, count: 32)), width: 520, height: 96)
    }
}

extension UIRendering26Tests {
    @Test func historyReplayKeepsSelectionsInBounds() async throws {
        let (controller, directory) = try fixtureController()
        defer { try? FileManager.default.removeItem(at: directory) }
        controller.setHistoryReplayIndex(4)
        #expect(controller.historyConsoleReplayIndex == nil)
        let steps = [
            TranscriptStep(step: 1, actionSummary: "Click Inbox", risk: "low", verdict: "executed",
                           logicalX: 410, logicalY: 215, frameChanged: true, latencyMs: 42),
            TranscriptStep(step: 2, actionSummary: "Send", risk: "destructive", verdict: "denied"),
        ]
        controller.historyConsoleTranscript = SessionTranscript(
            sessionID: "preview", goal: "Review an action", provider: .demo, model: "fixture",
            interactionMode: .act, reviewMode: .safe, outcome: "failed", finalSummary: "Action denied", steps: steps
        )
        controller.setHistoryReplayIndex(-8)
        #expect(controller.historyConsoleReplayIndex == 0)
        await render(HistoryConsoleView(controller: controller), width: 900, height: 600)
        controller.historyReplayNext()
        #expect(controller.historyConsoleReplayIndex == 1)
        await render(HistoryConsoleView(controller: controller), width: 900, height: 600)
        controller.setHistoryReplayIndex(Int.max)
        #expect(controller.historyConsoleReplayIndex == 1)
        controller.historyReplayPrevious()
        #expect(controller.historyConsoleReplayIndex == 0)
        controller.setHistoryReplayIndex(nil)
        #expect(controller.historyConsoleReplayIndex == nil)
    }

    @Test func calibrationCompletesAndResetsWithoutCameraAccess() {
        let model = GazeCalibrationModel()
        for dot in GazeCalibrationModel.dotPositions {
            #expect(model.currentDot == dot)
            for _ in 0..<GazeCalibrationModel.samplesPerDot {
                model.recordSample([dot.x, dot.y])
            }
        }
        #expect(model.isComplete && model.progressFraction == 1)
        #expect(model.recordSample([]))
        #expect(model.currentDot == GazeCalibrationModel.dotPositions.last)
        model.reset()
        #expect(!model.isComplete && model.progressFraction == 0)
    }
}
