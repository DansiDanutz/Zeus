import AppKit
import Foundation
import SwiftUI
import Testing
import ZeusBrain
import ZeusCore
@testable import ZeusUI

@Suite("Text steering in the acting pill", .serialized)
@MainActor
struct TextSteerActingPillTests {
    private func fixtureController() throws -> (AppController, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-text-steer-\(UUID().uuidString)", isDirectory: true)
        var config = ZeusConfig()
        config.provider = .demo
        config.reviewMode = .dryRun
        config.showCompanionPointer = false
        config.voiceSpeakBackEnabled = false
        config.playSoundCues = false
        config.selfLearningEnabled = false
        config.remoteDesktop.enabled = false
        let store = ConfigStore(configURL: directory.appendingPathComponent("config.json"))
        try store.save(config)
        return (AppController(
            configStore: store,
            learningStore: SelfLearningStore(memoryURL: directory.appendingPathComponent("memory.json")),
            historyStore: HistoryStore(directory: directory.appendingPathComponent("history", isDirectory: true))
        ), directory)
    }

    private func textFields(in view: NSView) -> [NSTextField] {
        let own = (view as? NSTextField).map { [$0] } ?? []
        return own + view.subviews.flatMap { textFields(in: $0) }
    }

    @Test("Acting pill shows the steer field without hover, inside the collapsed HUD height")
    func actingPillShowsSteerField() throws {
        let (controller, directory) = try fixtureController()
        defer { try? FileManager.default.removeItem(at: directory) }
        controller.isRunning = true
        controller.liveActionVerb = "Inspecting fixture"

        let host = NSHostingView(rootView: CommandBarView(
            controller: controller, onOpenSettings: {}, onOpenOnboarding: {}
        ))
        host.frame = NSRect(x: 0, y: 0, width: 410, height: 52)
        host.layoutSubtreeIfNeeded()

        let placeholders = textFields(in: host).compactMap(\.placeholderString)
        #expect(placeholders.contains("Steer running task…"))
        // The panel stays 52pt tall without a sheet, so a taller pill would be clipped.
        #expect(host.fittingSize.height <= 52)
    }

    @Test("Submitting text while running steers the active session instead of starting another")
    func submitWhileRunningSteers() throws {
        let (controller, directory) = try fixtureController()
        defer { try? FileManager.default.removeItem(at: directory) }
        // No suspension points below: the lane task is cancelled before it can run,
        // so no transcript or history database is ever written.
        defer { controller.emergencyStop() }
        controller.startSession(goal: "Demo step", useFakeDemo: true)
        let turnCount = controller.conversationTurns.count
        #expect(controller.isRunning)

        controller.inputText = "  use the other window  "
        controller.submitOrSteer()

        #expect(controller.inputText.isEmpty)
        #expect(controller.activeLaneCount == 1)
        #expect(controller.conversationTurns.count == turnCount)
    }
}
