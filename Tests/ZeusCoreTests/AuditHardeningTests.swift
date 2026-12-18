import CoreGraphics
import Foundation
import Testing
import ZeusCore
import ZeusDesktop
import ZeusVoice

@Suite("AuditHardening")
struct AuditHardeningTests {
    private final class WeakGuardBox {
        weak var value: TakeoverGuard?
        init(_ value: TakeoverGuard) { self.value = value }
    }

    @Test("TakeoverGuard cleans up resources on deinit without explicit stop and tracks monitoring modes")
    @MainActor
    func takeoverGuardDeinitLifecycle() async throws {
        var guardObj: TakeoverGuard? = TakeoverGuard()
        let weakBox = WeakGuardBox(guardObj!)

        let mode = guardObj!.start()
        #expect(mode == .eventTap || mode == .fallbackGlobalMonitor)
        #expect(guardObj!.monitoringMode == mode)

        guardObj!.setAgentActive(true)
        #expect(guardObj!.isAgentActive == true)

        // Release without calling stop() — deinit must tear down tap/monitors cleanly.
        guardObj = nil
        #expect(weakBox.value == nil)
        try await Task.sleep(for: .milliseconds(30))

        // Verify explicit stop transitions to .stopped cleanly too.
        let explicitGuard = TakeoverGuard()
        _ = explicitGuard.start()
        explicitGuard.stop()
        #expect(explicitGuard.monitoringMode == .stopped)
    }

    @Test("TakeoverGuard filters reserved shortcuts and synthetic events")
    @MainActor
    func takeoverGuardEventFiltering() {
        #expect(TakeoverGuard.shouldIgnoreSyntheticEvent(userData: zeusEventMagic) == true)
        #expect(TakeoverGuard.shouldIgnoreSyntheticEvent(userData: 0) == false)

        #expect(TakeoverGuard.isReservedShortcut(keyCode: 49, flags: .maskControl) == true)
        #expect(TakeoverGuard.isReservedShortcut(keyCode: 49, flags: .maskAlternate) == true)
        #expect(TakeoverGuard.isReservedShortcut(keyCode: 49, flags: .maskCommand) == false)
        #expect(TakeoverGuard.isReservedShortcut(keyCode: 53, flags: .maskControl) == false)
    }

    @Test("SafetyGate classifies Lock, Log Out, Force Quit, Empty Trash, and Power chords as destructive")
    func safetyGateExpandedDestructiveChordsAndDryRun() {
        let ctx = WindowContextSnapshot()
        let destructiveChords: [[String]] = [
            ["ctrl", "cmd", "q"],
            ["q", "command", "control"],
            ["shift", "cmd", "q"],
            ["opt", "shift", "cmd", "q"],
            ["opt", "shift", "cmd", "esc"],
            ["option", "shift", "command", "delete"],
            ["ctrl", "cmd", "power"],
            ["opt", "cmd", "power"],
            ["ctrl", "opt", "cmd", "eject"],
        ]

        for chord in destructiveChords {
            let risk = SafetyGate.classifyRisk(action: .hotkey(keys: chord), context: ctx)
            #expect(risk == .destructive)
        }

        // Dry-run returns preview for mutating actions and allow for non-mutating inspection
        let mutatingVerdict = SafetyGate.evaluate(
            action: .click(target: .point(PointSpec(x: 500, y: 500, unit: .grid1000)), button: .left, clicks: 1),
            context: ctx,
            reviewMode: .dryRun
        )
        let isPreview: Bool
        if case .dryRunPreview = mutatingVerdict { isPreview = true } else { isPreview = false }
        #expect(isPreview == true)

        let inspectVerdict = SafetyGate.evaluate(
            action: .wait(seconds: 0.05),
            context: ctx,
            reviewMode: .dryRun
        )
        #expect(inspectVerdict == .allow)
    }

    @Test("LocalMLXVoiceBackend.locatePythonExecutable prioritizes ZEUS_VOICE_PYTHON env override")
    func localMLXVoiceEnvOverride() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-mlx-env-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fakePython = tempDir.appendingPathComponent("python3")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: fakePython)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakePython.path)

        let resolved = LocalMLXVoiceBackend.locatePythonExecutable(
            environment: ["ZEUS_VOICE_PYTHON": fakePython.path]
        )
        #expect(resolved == fakePython.path)
    }
}
