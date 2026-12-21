import AppKit
import Foundation
import SwiftUI
import Testing
import ZeusCore
@testable import ZeusUI
@testable import ZeusVoice

@Suite("UI stability 2.6", .serialized)
@MainActor
struct UIStability26Tests {
    @Test("Local-only providers never send reply text to cloud voice engines")
    func localOnlyVoicePrivacy() {
        for provider in [ProviderKind.ollama, .lmstudio] {
            #expect(!AppController.voiceEngineAllowed(for: provider, engine: .fishRealtimeCloud))
            #expect(!AppController.voiceEngineAllowed(for: provider, engine: .fishLive3Agent))
            #expect(!AppController.voiceEngineAllowed(for: provider, engine: .fishStudioCloud))
            #expect(AppController.voiceEngineAllowed(for: provider, engine: .fishS2Local))
            #expect(AppController.voiceEngineAllowed(for: provider, engine: .kokoroLocal))
        }
        #expect(AppController.voiceEngineAllowed(for: .openai, engine: .fishStudioCloud))
    }

    @Test("Glide scrolling has a finite two-minute safety bound")
    func glideScrollBound() {
        #expect(AppController.glideScrollMaximumDuration == .seconds(120))
    }

    @Test("Voice self-test resolves injected WAV fixtures without system speech")
    func speechFixtures() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-ui-fixtures-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let mode = directory.appendingPathComponent("mode.wav")
        let cmd = directory.appendingPathComponent("cmd.wav")
        #expect(FileManager.default.createFile(atPath: mode.path, contents: Data("RIFF-mode".utf8)))
        #expect(FileManager.default.createFile(atPath: cmd.path, contents: Data("RIFF-cmd".utf8)))

        let environment = ["ZEUS_SPEECH_FIXTURE": directory.path]
        #expect(AppController.speechFixtureURL(name: "mode", environment: environment) == mode)
        #expect(AppController.speechFixtureURL(name: "cmd", environment: environment) == cmd)
        #expect(AppController.speechFixtureURL(name: "missing", environment: environment) == nil)
        #expect(AppController.speechFixtureURL(name: "mode", environment: [:]) == nil)
    }

    @Test("Settings save failures are visible and successful retry clears the error")
    func configSaveFailureIsVisible() throws {
        let invalidStore = ConfigStore(configURL: URL(fileURLWithPath: "/dev/null/config.json"))
        let controller = AppController(configStore: invalidStore)
        controller.saveConfig()
        #expect(controller.configSaveError?.contains("Settings could not be saved") == true)

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-config-save-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let valid = AppController(configStore: ConfigStore(configURL: directory.appendingPathComponent("config.json")))
        valid.saveConfig()
        #expect(valid.configSaveError == nil)
    }

    @Test("Destructive-control confirmation state defaults safe")
    func destructiveConfirmationDefaultsSafe() {
        let state = SettingsUIState()
        #expect(state.confirmFullAutonomy == false)
    }

    @Test("Audio configuration recovery is generation scoped and reports current failures")
    func audioRecoveryGenerationGuard() {
        var current = false
        var restartCount = 0
        var errors: [String] = []
        AudioRecorder.runGenerationScopedRecovery(
            isCurrent: { current },
            restart: { restartCount += 1 },
            reportError: { errors.append($0) }
        )
        #expect(restartCount == 0)
        #expect(errors.isEmpty)

        current = true
        AudioRecorder.runGenerationScopedRecovery(
            isCurrent: { current },
            restart: {
                restartCount += 1
                throw AudioRecorderError.engineStartFailed("fixture failure")
            },
            reportError: { errors.append($0) }
        )
        #expect(restartCount == 1)
        #expect(errors.last?.contains("fixture failure") == true)

        errors.removeAll()
        AudioRecorder.runGenerationScopedRecovery(
            isCurrent: { current },
            restart: {
                restartCount += 1
                current = false // stop overtook the in-flight restart
                throw AudioRecorderError.engineStartFailed("stale failure")
            },
            reportError: { errors.append($0) }
        )
        #expect(restartCount == 2)
        #expect(errors.isEmpty)
    }

    @Test("Takeover guard arms only for active execution, glide scrolling, or live act tools")
    func takeoverGuardCoversLiveTools() {
        #expect(!AppController.shouldActivateTakeoverGuard(
            isRunning: false, isPaused: false, isLiveVoiceMode: true,
            hasLiveCoordinator: true, isLiveCoordinatorActing: false,
            interactionMode: .act, reviewMode: .safe
        ))
        #expect(AppController.shouldActivateTakeoverGuard(
            isRunning: false, isPaused: false, isLiveVoiceMode: true,
            hasLiveCoordinator: true, isLiveCoordinatorActing: true,
            interactionMode: .act, reviewMode: .safe
        ))
        #expect(AppController.shouldActivateTakeoverGuard(
            isRunning: false, isPaused: false, isLiveVoiceMode: true,
            hasLiveCoordinator: true, isLiveCoordinatorActing: true,
            interactionMode: .act, reviewMode: .never
        ))
        #expect(!AppController.shouldActivateTakeoverGuard(
            isRunning: false, isPaused: false, isLiveVoiceMode: true,
            hasLiveCoordinator: true, isLiveCoordinatorActing: true,
            interactionMode: .guide, reviewMode: .safe
        ))
        #expect(!AppController.shouldActivateTakeoverGuard(
            isRunning: false, isPaused: false, isLiveVoiceMode: true,
            hasLiveCoordinator: true, isLiveCoordinatorActing: true,
            interactionMode: .act, reviewMode: .dryRun
        ))
        #expect(AppController.shouldActivateTakeoverGuard(
            isRunning: false, isPaused: false, isLiveVoiceMode: false,
            hasLiveCoordinator: false, isLiveCoordinatorActing: false,
            isGlideScrolling: true, interactionMode: .act, reviewMode: .safe
        ))
    }

    @Test("Every settings pane renders from isolated fixture state")
    func settingsPaneRendering() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-settings-render-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var fixture = ZeusConfig()
        fixture.provider = .demo
        fixture.remoteDesktop.enabled = false
        let store = ConfigStore(configURL: directory.appendingPathComponent("config.json"))
        try store.save(fixture)
        let controller = AppController(configStore: store)
        controller.configSaveError = "Fixture save warning"

        for pane in SettingsPane.allCases {
            await Task.yield()
            let state = SettingsUIState()
            state.selectedPane = pane
            if pane == .safety {
                controller.config.reviewMode = .never
                state.confirmFullAutonomy = true
            }
            let host = NSHostingView(rootView: SettingsView(controller: controller, uiState: state))
            host.frame = NSRect(x: 0, y: 0, width: 900, height: 720)
            host.layoutSubtreeIfNeeded()
            #expect(host.fittingSize.width > 0, "Failed to render \(pane.rawValue)")
            #expect(host.fittingSize.height > 0, "Failed to render \(pane.rawValue)")
        }
    }
}
