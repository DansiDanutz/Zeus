import Foundation
import Testing
import ZeusCore
@testable import ZeusBrain

struct Stability26Tests {
    @Test func clickIdentityUsesOnlyMatchingHitTests() {
        let action = DesktopAction.click(target: .elementID(1), button: .left, clicks: 1)
        let context = WindowContextSnapshot()
        for label in ["Search", nil] as [String?] {
            #expect(SafetyGate.targetIsStable(action: action, expected: context, current: context,
                                             originalLabel: label, currentLabel: label))
            #expect(!SafetyGate.targetIsStable(action: action, expected: context, current: context,
                                              originalLabel: label, currentLabel: "Remove"))
        }
        #expect(!SafetyGate.targetIsStable(action: action, expected: context, current: context,
                                          originalLabel: "Search", currentLabel: nil))
    }

    @Test func invalidSettingsCannotEnableLiveActions() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("config.json")
        let store = ConfigStore(configURL: url)
        var config = ZeusConfig()
        config.interactionMode = .guide
        config.reviewMode = .dryRun
        config.maxSteps = 13
        try store.save(config)
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect(attrs[.posixPermissions] as? Int == 0o600)
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        json["maxSteps"] = "broken"
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        #expect(store.load().interactionMode == .guide)
        #expect(store.load().reviewMode == .dryRun)
        try Data("{".utf8).write(to: url)
        #expect(store.load().reviewMode == .dryRun)
    }

    @Test(arguments: ["xai-", "github_pat_", "ghs_", "ghu_", "ghr_", "hf_", "AKIA", "ASIA", "xoxb-", "?api_key=", "token="])
    func scrubCredentials(_ prefix: String) {
        let marker = "A1234567890BCDEF"
        #expect(!AuditLogger.redactSecrets(prefix + marker).contains(marker))
    }

    @Test func reviewDangerousControls() {
        let unknown = WindowContextSnapshot()
        for keys in [["cmd","opt","w"], ["cmd","opt","backspace"], ["cmd","backspace"]] {
            #expect(SafetyGate.classifyRisk(action: .hotkey(keys: keys), context: unknown) == .destructive)
        }
        for label in ["Pay", "Buy", "Send", "Discard", "Sign out", "Move to Trash"] {
            #expect(SafetyGate.classifyRisk(action: .hotkey(keys: ["return"]), context: WindowContextSnapshot(windowTitle: label)) == .destructive)
        }
    }

    @Test func decodeClampsRemoteCoordinates() throws {
        let e = try JSONDecoder().decode(RemoteInputEvent.self, from: Data(#"{"kind":"move","x":1.5,"y":-0.25}"#.utf8))
        #expect(e.x == 1 && e.y == 0)
    }

    @Test func approvalCannotFollowFocusOrTargetChanges() {
        let old = WindowContextSnapshot(frontmostBundleID: "notes", focusedRole: "AXTextField")
        let current = WindowContextSnapshot(frontmostBundleID: "notes", focusedRole: "AXSecureTextField")
        #expect(!SafetyGate.targetIsStable(action: .paste(text: "draft"), expected: old, current: current))
        #expect(!SafetyGate.targetIsStable(action: .click(target: .elementID(1), button: .left, clicks: 1),
                                            expected: old, current: old, originalLabel: "Inbox", currentLabel: "Delete"))
    }

    @Test func offlineBenchmarkChecksRealSampleCounts() async throws {
        let run = await SpeedBenchmark.run(args: ["--provider", "demo", "--json", "--trials", "3"], enforceLatency: false)
        let report = try JSONDecoder().decode(SpeedBenchmarkReport.self, from: Data(run.output.utf8))
        #expect(run.exitCode == 0)
        #expect(report.fastPath.trials == 5)
        #expect(report.fastPath.effectiveTrials == report.fastPath.trials)
        #expect(report.speculativeVoice.compatibleReuseHits == 7)
        #expect(report.speculativeVoice.negatedDiscards == 3)
        #expect(report.liveColdTurn == nil)
    }

    @Test func targetLookupTimeoutCannotBeApprovedBlindly() {
        let action = DesktopAction.click(target: .elementID(1), button: .left, clicks: 1)
        for mode in [ReviewMode.safe, .always, .never] {
            guard case .block = SafetyGate.evaluate(action: action, context: WindowContextSnapshot(),
                                                    reviewMode: mode, resolvedTargetLabel: SafetyGate.unavailableControlLabel,
                                                    allowDestructiveInNeverMode: true) else {
                Issue.record("Unresolved target was allowed")
                continue
            }
        }
    }

    @Test func spokenReplyHasCaptions() {
        let payload = Data(#"{"type":"response.output_audio_transcript.delta","delta":"Hi"}"#.utf8)
        #expect(OpenAIRealtimeMultimodalClient.parseServerEvent(data: payload) == [.outputText("Hi")])
    }
}
