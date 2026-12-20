import AppKit
import CoreGraphics
import Foundation
import Testing
import ZeusCore
import ZeusUI

@Suite("ZeusUI", .serialized)
struct ZeusUITests {
    @Test("ZeusTheme parses #RRGGBB, #RRGGBBAA, and falls back on malformed hex")
    func hexColorParsing() throws {
        let solid = ZeusTheme.nsColor(fromHex: "#336699")
        let srgbSolid = try #require(solid.usingColorSpace(.sRGB))
        #expect(abs(srgbSolid.redComponent - (0x33 / 255.0)) < 0.01)
        #expect(abs(srgbSolid.greenComponent - (0x66 / 255.0)) < 0.01)
        #expect(abs(srgbSolid.blueComponent - (0x99 / 255.0)) < 0.01)
        #expect(abs(srgbSolid.alphaComponent - 1.0) < 0.01)

        let alphaHex = ZeusTheme.nsColor(fromHex: "FF008040")
        let srgbAlpha = try #require(alphaHex.usingColorSpace(.sRGB))
        #expect(abs(srgbAlpha.redComponent - 1.0) < 0.01)
        #expect(abs(srgbAlpha.greenComponent - 0.0) < 0.01)
        #expect(abs(srgbAlpha.alphaComponent - (0x40 / 255.0)) < 0.01)

        let fallback = NSColor.systemTeal
        let invalid = ZeusTheme.nsColor(fromHex: "not-a-color", fallback: fallback)
        #expect(invalid == fallback)
        _ = ZeusTheme.color(fromHex: "#00FFAA")
    }

    @Test("ZeusFlight computes upward Bezier arc, clamped tilt, trail dots, and ZeusBuddyModel states")
    @MainActor
    func flightAndBuddyLifecycle() {
        let flight = ZeusFlight(
            from: CGPoint(x: 100, y: 400),
            to: CGPoint(x: 900, y: 400),
            startTime: 10.0,
            duration: 0.4,
            reduceMotion: false
        )
        #expect(flight.control.y < 400)

        let startSample = flight.sample(at: 10.0)
        #expect(abs(startSample.point.x - 100) < 0.01)
        #expect(abs(startSample.point.y - 400) < 0.01)
        #expect(startSample.isFinished == false)

        let midSample = flight.sample(at: 10.2)
        #expect(midSample.point.y < 400)
        #expect(abs(midSample.tiltDegrees) <= ZeusFlight.maxBankTiltDegrees)
        #expect(!midSample.trail.isEmpty && midSample.trail.count <= ZeusFlight.trailDotCount)

        let endSample = flight.sample(at: 10.4)
        #expect(abs(endSample.point.x - 900) < 0.01)
        #expect(endSample.isFinished == true)
        #expect(endSample.trail.isEmpty)

        let buddy = ZeusBuddyModel(reduceMotionProvider: { false })
        #expect(buddy.state == .hidden)
        #expect(buddy.isTimerRunning == false)

        buddy.setThinking(verb: "Checking…")
        #expect(buddy.state == .thinking)
        #expect(buddy.isVisible == true)
        #expect(buddy.isTimerRunning == true)

        buddy.setWaiting(verb: "Waiting")
        #expect(buddy.state == .waiting)

        buddy.setDone(ok: true, verb: "Done")
        #expect(buddy.state == .done)
        #expect(buddy.isTimerRunning == false)

        buddy.hide()
        #expect(buddy.state == .hidden)
        #expect(buddy.isVisible == false)
    }

    @Test("AppController manages pill width, takeover warning, fallbacks, workflows, and UI state")
    @MainActor
    func appControllerAndSettingsUIState() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-ui-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cfgStore = ConfigStore(configURL: tempDir.appendingPathComponent("config.json"))
        let learnStore = SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json"))
        let controller = AppController(configStore: cfgStore, learningStore: learnStore)

        // Pill sizing across states
        #expect(controller.preferredPillWidth == 276)
        controller.isPillHovered = true
        #expect(controller.preferredPillWidth == 410)
        controller.isPillHovered = false
        controller.isLiveVoiceMode = true
        #expect(controller.preferredPillWidth == 404)
        controller.isLiveVoiceMode = false
        controller.isRunning = true
        #expect(controller.preferredPillWidth == 384)
        controller.isRunning = false
        controller.isHistoryDrawerOpen = true
        #expect(controller.preferredPillWidth == 410)
        controller.isHistoryDrawerOpen = false

        // Degraded TakeoverGuard warning updates status & logs cleanly
        controller.handleTakeoverGuardDegraded("Accessibility needed")
        #expect(controller.statusLabel == "Permission Needed")
        #expect(controller.stepLogs.last?.contains("Accessibility needed") == true)

        // Fallback chain CRUD
        let initialFallbackCount = controller.config.fallbackChain.count
        controller.addFallback(provider: .openai, model: "gpt-test-p11")
        #expect(controller.config.fallbackChain.count == initialFallbackCount + 1)
        if let added = controller.config.fallbackChain.last {
            controller.toggleFallback(id: added.id)
            #expect(controller.config.fallbackChain.last?.enabled == false)
            if controller.config.fallbackChain.count >= 2 {
                let lastIdx = controller.config.fallbackChain.count - 1
                controller.moveFallback(from: lastIdx, to: 0)
                #expect(controller.config.fallbackChain.first?.id == added.id)
            }
            controller.removeFallback(id: added.id)
        }
        #expect(controller.config.fallbackChain.count == initialFallbackCount)
        controller.restoreDefaultFallbacks()
        #expect(controller.config.fallbackChain.count == ModelFallbackTarget.defaults.count)

        // Workflow CRUD + privacy blackout restore
        let initialWFCount = controller.config.workflows.count
        controller.addWorkflow(name: "Audit Check", prompt: "Inspect UI", mode: .guide, reviewMode: .dryRun)
        #expect(controller.config.workflows.count == initialWFCount + 1)
        if let wf = controller.config.workflows.last {
            controller.updateWorkflow(id: wf.id, name: "Audit Check v2", prompt: "Inspect chart", mode: .act, reviewMode: .safe)
            #expect(controller.config.workflows.last?.name == "Audit Check v2")
            controller.deleteWorkflow(id: wf.id)
        }
        #expect(controller.config.workflows.count == initialWFCount)

        controller.config.privacyBlackoutBundleIDs = []
        controller.restoreDefaultPrivacyBlackoutBundleIDs()
        #expect(!controller.config.privacyBlackoutBundleIDs.isEmpty)

        // SettingsUIState & OnboardingUIState helpers
        let uiState = SettingsUIState()
        #expect(uiState.selectedPane == .general)
        let redacted = SettingsUIState.sanitizeAuditText("Bearer secret-token-123456789")
        #expect(redacted.contains("[REDACTED]"))
        let onboardingState = OnboardingUIState()
        #expect(onboardingState.step == 1)
    }
}
