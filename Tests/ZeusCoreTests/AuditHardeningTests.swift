import CoreGraphics
import Foundation
import Testing
import ZeusCore
import ZeusDesktop
import ZeusMCP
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

    @Test("AuditLogger redacts Bearer tokens and API key prefixes before persisting to disk")
    func auditLoggerRedactsSecrets() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-audit-redact-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let logURL = tempDir.appendingPathComponent("audit.jsonl")
        let logger = AuditLogger(logURL: logURL)
        await logger.append(
            sessionID: "test",
            step: 1,
            action: "type_text(\"Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.secret.sig\")",
            risk: .low,
            verdict: "dry_run",
            durationMs: 1,
            note: "keys: sk-ant-api03-1234567890abcdef and AIzaSyD1234567890abcdefghijk"
        )

        let raw = try String(contentsOf: logURL, encoding: .utf8)
        #expect(!raw.contains("eyJhbGciOiJIUzI1NiJ9"))
        #expect(!raw.contains("sk-ant-api03-1234567890abcdef"))
        #expect(!raw.contains("AIzaSyD1234567890abcdefghijk"))
        #expect(raw.contains("Bearer [REDACTED]"))
        #expect(raw.contains("[REDACTED_KEY]"))
    }

    @Test("LocalMLXVoiceBackend.resolveHFHome selects the cache root containing a valid snapshot with config.json")
    func localMLXVoiceResolvesModelAwareHFHome() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-hf-cache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let emptyHomeCache = tempDir.appendingPathComponent("home-cache", isDirectory: true)
        let incompleteSnapshot = emptyHomeCache
            .appendingPathComponent("hub/models--mlx-community--Kokoro-82M-bf16/snapshots/incomplete", isDirectory: true)
        let externalCache = tempDir.appendingPathComponent("external-cache", isDirectory: true)
        let snapshotDir = externalCache
            .appendingPathComponent("hub/models--mlx-community--Kokoro-82M-bf16/snapshots/abc123", isDirectory: true)
        try FileManager.default.createDirectory(at: incompleteSnapshot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: snapshotDir, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: snapshotDir.appendingPathComponent("config.json"))

        let chosen = LocalMLXVoiceBackend.resolveHFHome(
            for: "mlx-community/Kokoro-82M-bf16",
            environment: [:],
            candidateRoots: [emptyHomeCache.path, externalCache.path]
        )
        #expect(chosen == externalCache.path)

        let resolvedSnapshot = LocalMLXVoiceBackend.resolveLocalSnapshotPath(
            for: "mlx-community/Kokoro-82M-bf16",
            environment: [:],
            candidateRoots: [emptyHomeCache.path, externalCache.path]
        )
        #expect(
            resolvedSnapshot.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
                == snapshotDir.resolvingSymlinksInPath().path
        )
    }

    @Test("MCPServer respects Guide mode and previews mutating desktop actions instead of executing them")
    func mcpServerRespectsGuideMode() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-mcp-guide-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("config.json")
        let store = ConfigStore(configURL: configURL)
        var config = ZeusConfig()
        config.interactionMode = .guide
        config.reviewMode = .safe
        try store.save(config)

        let driver = DryRunInputDriver()
        let server = MCPServer(
            configStore: store,
            inputDriver: driver,
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl")),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json")),
            dryRunByDefault: false
        )

        let req = #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"zeus_click","arguments":{"x":500,"y":500}}}"#
        let resp = await server.handleLine(req)
        #expect(resp != nil)
        #expect(resp?.contains("Guide mode active") == true)
        #expect(await driver.recordedOperations.isEmpty)
    }

    @Test("LocalMLXVoiceBackend.isModelCached honors explicit HF_HOME and requires config.json in snapshots")
    func localMLXVoiceIsModelCachedRespectsExplicitHFHome() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-hf-explicit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let modelID = "mlx-community/Kokoro-82M-bf16"
        #expect(LocalMLXVoiceBackend.isModelCached(modelID, environment: ["HF_HOME": tempDir.path]) == false)

        let snapshotDir = tempDir
            .appendingPathComponent("hub/models--mlx-community--Kokoro-82M-bf16/snapshots/rev1", isDirectory: true)
        try FileManager.default.createDirectory(at: snapshotDir, withIntermediateDirectories: true)
        // Incomplete snapshot directory without config.json must not count as cached.
        #expect(LocalMLXVoiceBackend.isModelCached(modelID, environment: ["HF_HOME": tempDir.path]) == false)

        try Data("{}".utf8).write(to: snapshotDir.appendingPathComponent("config.json"))
        #expect(LocalMLXVoiceBackend.isModelCached(modelID, environment: ["HF_HOME": tempDir.path]) == true)
        let resolved = LocalMLXVoiceBackend.resolveLocalSnapshotPath(for: modelID, environment: ["HF_HOME": tempDir.path])
        #expect(
            resolved.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
                == snapshotDir.resolvingSymlinksInPath().path
        )
    }

    @Test("Privacy blackout strips AX metadata while SafetyGate still guards raw secure password context")
    func blackoutFilteringAndRawSecureSafetyContext() {
        let rawContext = WindowContextSnapshot(
            frontmostAppName: "1Password",
            frontmostBundleID: "com.1password.1password",
            windowTitle: "Vault Unlock",
            focusedRole: "AXSecureTextField",
            isSecureTextFieldFocused: true
        )
        let secretElement = UIElementSummary(
            elementID: 1,
            role: "AXSecureTextField",
            title: "Master Password",
            label: "Enter password",
            frameX: 100,
            frameY: 100,
            frameWidth: 200,
            frameHeight: 32,
            normalizedCenterX: 200,
            normalizedCenterY: 116
        )
        let rawSnap = AccessibilitySnapshot(windowContext: rawContext, elements: [secretElement])
        let filtered = AccessibilityInspector.privacyFilteredSnapshot(
            rawSnap,
            blackoutBundleIDs: ["com.1password.1password"]
        )

        #expect(filtered.windowContext.frontmostBundleID.isEmpty)
        #expect(filtered.windowContext.windowTitle.isEmpty)
        #expect(filtered.elements.isEmpty)

        // Raw context preserves secure-field protection when SafetyGate evaluates typing.
        let risk = SafetyGate.classifyRisk(
            action: .typeText(text: "hello", submit: false),
            context: rawSnap.windowContext
        )
        #expect(risk == .destructive)
    }

    @Test("SafetyGate classifies multi-ordinary-key destructive chords consistently")
    func safetyGateMultiOrdinaryKeyDestructiveChords() {
        let defaultCtx = WindowContextSnapshot()
        let finderCtx = WindowContextSnapshot(frontmostAppName: "Finder", frontmostBundleID: "com.apple.finder")

        #expect(SafetyGate.classifyRisk(action: .hotkey(keys: ["cmd", "ctrl", "a", "q"]), context: defaultCtx) == .destructive)
        #expect(SafetyGate.classifyRisk(action: .hotkey(keys: ["cmd", "x", "backspace"]), context: finderCtx) == .destructive)
        #expect(SafetyGate.classifyRisk(action: .hotkey(keys: ["cmd", "x", "c"]), context: defaultCtx) == .low)
    }

    @Test("CoreGraphicsInputDriver.locateApplicationURL requires explicit ZEUS_EXTRA_APP_DIRS for custom roots")
    func inputDriverLocateApplicationExplicitExtraDirs() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-apps-root-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let customAppName = "ZeusCustomProbeApp-\(UUID().uuidString).app"
        let customAppURL = tempDir.appendingPathComponent(customAppName, isDirectory: true)
        try FileManager.default.createDirectory(at: customAppURL, withIntermediateDirectories: true)

        #expect(CoreGraphicsInputDriver.locateApplicationURL(named: customAppName, environment: [:]) == nil)
        let resolved = CoreGraphicsInputDriver.locateApplicationURL(
            named: customAppName,
            environment: ["ZEUS_EXTRA_APP_DIRS": tempDir.path]
        )
        #expect(resolved?.path == customAppURL.path)
    }
}
