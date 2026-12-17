import Foundation
import Testing
import ZeusCore
import ZeusMCP
import ZeusVoice

@Suite("CLIAndVoice")
struct CLIAndVoiceTests {
    @Test("AuditLogger writes and reads entries in temp directory with limit enforcement")
    func auditLoggerRoundTrip() async {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-audit-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let logURL = tempDir.appendingPathComponent("audit.jsonl")
        let logger = AuditLogger(logURL: logURL)

        await logger.append(
            sessionID: "sess-1",
            step: 1,
            action: "click (500, 350)",
            risk: .low,
            verdict: "executed",
            durationMs: 42,
            note: "first step"
        )
        await logger.append(
            sessionID: "sess-1",
            step: 2,
            action: "type \"hello\"",
            risk: .elevated,
            verdict: "dry_run",
            durationMs: 17,
            note: "preview"
        )
        await logger.append(
            sessionID: "sess-2",
            step: 1,
            action: "hotkey cmd+q",
            risk: .destructive,
            verdict: "blocked",
            durationMs: 5,
            note: "SafetyGate blocked"
        )

        let allEntries = await logger.recentEntries(limit: 10)
        #expect(allEntries.count == 3)
        #expect(allEntries[0].sessionID == "sess-1")
        #expect(allEntries[0].step == 1)
        #expect(allEntries[0].action == "click (500, 350)")
        #expect(allEntries[0].risk == "low")
        #expect(allEntries[0].verdict == "executed")
        #expect(allEntries[0].durationMs == 42)
        #expect(allEntries[0].note == "first step")
        #expect(allEntries[2].verdict == "blocked")

        let limited = await logger.recentEntries(limit: 2)
        #expect(limited.count == 2)
        #expect(limited[0].step == 2)
        #expect(limited[1].sessionID == "sess-2")
    }

    @Test("ConfigStore persists and reloads ZeusConfig cleanly")
    func configStoreRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-config-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("config.json")
        let store = ConfigStore(configURL: configURL)

        // Non-existent config falls back to default values
        let initial = store.load()
        #expect(initial == ZeusConfig())

        var custom = ZeusConfig()
        custom.provider = .ollama
        custom.model = "qwen3-vl:8b-instruct"
        custom.customBaseURL = "http://127.0.0.1:11434/v1/"
        custom.interactionMode = .guide
        custom.reviewMode = .always
        custom.allowDestructiveInNeverMode = true
        custom.maxSteps = 35
        custom.includeOCRContext = true
        custom.showSetOfMarksOverlay = true
        custom.privacyBlackoutBundleIDs = ["com.apple.Passwords", "com.1password.1password"]
        custom.workflows = [
            SavedWorkflow(
                id: "wf-custom",
                name: "Custom Guide",
                prompt: "Highlight primary action",
                mode: .guide,
                reviewMode: .dryRun
            ),
        ]
        custom.onboardingCompleted = true

        try store.save(custom)
        let reloaded = store.load()
        #expect(reloaded == custom)
        #expect(reloaded.resolvedBaseURL() == "http://127.0.0.1:11434/v1")
    }

    @Test("KeychainStore.resolveCredential handles Ollama, env-var fallback, and missing keys")
    func keychainStoreCredentialResolution() {
        let isolatedStore = KeychainStore(service: "dev.danslab.zeus.tests.\(UUID().uuidString)")

        // Ollama requires no API key and resolves locally
        let ollamaCred = isolatedStore.resolveCredential(for: .ollama, environment: [:])
        #expect(ollamaCred.isPresent)
        #expect(ollamaCred.apiKey == "ollama")
        #expect(ollamaCred.source == "local-ollama")

        // Demo requires no API key
        let demoCred = isolatedStore.resolveCredential(for: .demo, environment: [:])
        #expect(!demoCred.isPresent)
        #expect(demoCred.source == "offline-demo")

        // Env-var fallback for DeepSeek
        let deepseekEnv = isolatedStore.resolveCredential(
            for: .deepseek,
            environment: ["DEEPSEEK_API_KEY": "  sk-test-deepseek-123  "]
        )
        #expect(deepseekEnv.isPresent)
        #expect(deepseekEnv.apiKey == "sk-test-deepseek-123")
        #expect(deepseekEnv.source == "env:DEEPSEEK_API_KEY")

        // Missing credential when neither keychain nor env var is set
        let missingCred = isolatedStore.resolveCredential(for: .openai, environment: [:])
        #expect(!missingCred.isPresent)
        #expect(missingCred.apiKey == nil)
        #expect(missingCred.source == "missing")
    }

    @Test("VoiceTranscriber.inspectStatus and MCPServer.printClientConfigJSON return valid structures")
    func voiceStatusAndMCPConfigJSON() throws {
        let status = VoiceTranscriber.inspectStatus()
        let expectedReady = (status.cliPath != nil && !status.modelPaths.isEmpty) || status.appleSpeechAvailable
        #expect(status.isReady == expectedReady)
        if let cliPath = status.cliPath {
            #expect(FileManager.default.isExecutableFile(atPath: cliPath))
        }

        let binaryPath = "/Volumes/XS1000/Applications/Zeus.app/Contents/Helpers/zeus"
        let jsonText = MCPServer.printClientConfigJSON(binaryPath: binaryPath)
        #expect(jsonText.contains(binaryPath))
        let data = try #require(jsonText.data(using: .utf8))
        let decoded = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let servers = try #require(decoded["mcpServers"] as? [String: Any])
        let zeus = try #require(servers["zeus"] as? [String: Any])
        #expect((zeus["command"] as? String) == binaryPath)
        #expect((zeus["args"] as? [String]) == ["mcp"])
    }
}
