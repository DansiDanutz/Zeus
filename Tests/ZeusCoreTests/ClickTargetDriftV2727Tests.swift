import Foundation
import Synchronization
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop

private final class DriftCapture: ScreenCapturing {
    let invalidations = Mutex(0)

    func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame {
        try await SyntheticScreenCapture().capture(maxDimension: 128)
    }

    func invalidateCachedFrame() async {
        invalidations.withLock { $0 += 1 }
    }
}

private actor DriftPlanner: VisionPlannerClient {
    let first: ToolCallPayload
    let retry: Bool
    private(set) var steps: [Int] = []

    init(first: ToolCallPayload, retry: Bool) {
        self.first = first
        self.retry = retry
    }

    func ping() async throws -> PingResult { throw CancellationError() }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        steps.append(request.step)
        let calls: [ToolCallPayload]
        if steps.count == 1 {
            calls = retry ? [first, ToolCallPayload(name: "type_text", argumentsJSON: #"{"text":"stale"}"#)] : [first]
        } else if steps.count == 2 && retry {
            calls = [first]
        } else {
            calls = [ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Finished"}"#)]
        }
        return PlannerResponse(toolCalls: calls, assistantText: nil, modelUsed: "test", latencyMs: 1)
    }
}

struct ClickTargetDriftV2727Tests {
    private struct Outcome {
        let result: Result<String, Error>
        let operations: [String]
        let steps: [Int]
        let skipped: [TranscriptStep]
        let audit: String
    }

    private func run(
        name: String = "click", arguments: String = #"{"element_id":1}"#,
        labels: [String?] = ["To", "Recipients"], retry: Bool = false,
        bundle: String = "com.apple.mail", liveBundle: String? = nil,
        livePID: Int32 = 23, liveWindow: UInt32 = 7, secure: Bool = false,
        review: ReviewMode = .safe, approve: Bool = true, role: String? = "AXTextField", subrole: String? = nil,
        timedOut: Bool = false, pid: Int32? = 23, title: String? = "New Message",
        hash: Int? = 91, originalRole: String = "AXTextField", liveFocus: String = "AXTextField"
    ) async -> Outcome {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let audit = directory.appendingPathComponent("audit.jsonl")
        let capture = DriftCapture()
        let driver = DryRunInputDriver()
        let planner = DriftPlanner(first: ToolCallPayload(name: name, argumentsJSON: arguments), retry: retry)
        let reads = Mutex(0)
        var config = ZeusConfig()
        config.interactionMode = .act
        config.reviewMode = review
        config.provider = .demo
        config.fastCommandRoutingEnabled = false
        config.selfLearningEnabled = false
        config.useStreamingCommands = false
        config.decision2Enabled = false
        config.enableVisualActionVerifier = false
        config.preferBackgroundAXClicks = false
        config.maxSteps = 4
        config.speedProfile = .fastest
        let session = AgentSession(
            goal: "Select a field", config: config, planner: planner, capturer: capture, inputDriver: driver,
            auditLogger: AuditLogger(logURL: audit),
            contextProvider: { _ in
                let live = reads.withLock { $0 >= 2 }
                let x: Double = capture.invalidations.withLock { $0 > 0 } ? 300 : 100
                return AccessibilitySnapshot(windowContext: WindowContextSnapshot(
                    frontmostAppName: "Mail", frontmostBundleID: live ? liveBundle ?? bundle : bundle,
                    windowTitle: "New Message", focusedRole: live ? liveFocus : "AXTextField",
                    isSecureTextFieldFocused: live && secure, frontmostPID: live ? livePID : 23,
                    windowNumber: live ? liveWindow : 7
                ), elements: [UIElementSummary(elementID: 1, role: originalRole, title: "To",
                    frameX: x, frameY: 100, frameWidth: 80, frameHeight: 30,
                    normalizedCenterX: 140, normalizedCenterY: 115)])
            },
            ocrProvider: { _, _ in [] }, sessionsDirectory: directory,
            closeButtonInspector: { _ in
                reads.withLock { index in
                    defer { index += 1 }
                    return labels[min(index, labels.count - 1)]
                }
            },
            clickTargetIdentityInspector: { _ in
                let index = reads.withLock { min($0 - 1, labels.count - 1) }
                return AXClickTargetIdentity(label: labels[index], role: role, subrole: subrole, pid: pid,
                                             windowTitle: title, timedOut: timedOut, elementIdentityHash: hash)
            },
            confirmationHandler: { _ in approve }, screenLockChecker: { false }
        )
        let result = await session.run()
        return Outcome(result: result, operations: await driver.recordedOperations, steps: await planner.steps,
                       skipped: await session.lastTranscript?.steps.filter { $0.verdict == "skipped" } ?? [],
                       audit: (try? String(contentsOf: audit, encoding: .utf8)) ?? "")
    }

    @Test func stableRecipientClicksOnce() async throws {
        let outcome = await run(labels: ["To"])
        _ = try outcome.result.get()
        #expect(outcome.operations == ["click(140, 115, left, x1)"])
        #expect(outcome.skipped.isEmpty)
    }

    @Test func driftDiscardsBatchAndResolvesMovedField() async throws {
        let outcome = await run(labels: ["To", "private@example.test", "To", "To"], retry: true)
        _ = try outcome.result.get()
        #expect(outcome.operations == ["click(340, 115, left, x1)"])
        #expect(outcome.steps == [1, 2, 3])
        #expect(outcome.skipped.count == 1)
        #expect(!outcome.audit.contains("private@example.test"))
        #expect(outcome.audit.contains("AXTextField"))
    }

    @Test func emptyRecipientAndTokenFieldCanReobserve() async throws {
        for (role, subrole) in [("AXTextField", nil), ("AXGroup", "AXTokenField")] as [(String, String?)] {
            let outcome = await run(labels: ["To", nil, "To", "To"], retry: true, role: role, subrole: subrole)
            _ = try outcome.result.get()
            #expect(outcome.skipped.count == 1)
            #expect(outcome.operations == ["click(340, 115, left, x1)"])
        }
    }

    @Test func freshObservationRequiresNewSafetyDecision() async {
        let outcome = await run(labels: ["To", "Recipients", "Send", "Send"], retry: true, approve: false)
        #expect(outcome.skipped.count == 1)
        #expect(outcome.steps == [1, 2])
        #expect(outcome.operations.isEmpty)
        #expect(outcome.audit.contains("denied"))
    }

    private func expectBlocked(_ outcome: Outcome, deferrals: Int = 0) {
        guard case let .failure(error) = outcome.result,
              case let AgentSessionError.blocked(reason) = error else {
            Issue.record("Expected blocked click, got \(outcome.result)")
            return
        }
        #expect(reason == "Click target changed before input.")
        #expect(outcome.operations.isEmpty)
        #expect(outcome.skipped.count == deferrals)
        #expect(outcome.steps.count == deferrals + 1)
    }

    @Test(arguments: ["Send", "Delete", "AXCloseButton", SafetyGate.unavailableControlLabel])
    func dangerousOrMissingLabelBlocks(label: String) async {
        expectBlocked(await run(labels: ["To", label]))
    }

    @Test func uncertainIdentityBlocks() async {
        expectBlocked(await run(role: nil))
        expectBlocked(await run(role: "AXButton"))
        expectBlocked(await run(role: "AXGroup"))
        expectBlocked(await run(role: "AXGroup", originalRole: "AXButton"))
        expectBlocked(await run(subrole: "AXSecureTextField"))
        expectBlocked(await run(subrole: "AXCloseButton"))
        expectBlocked(await run(timedOut: true))
        expectBlocked(await run(pid: 24))
        expectBlocked(await run(title: "Another Message"))
        expectBlocked(await run(hash: nil))
    }

    @Test func changedContextOrConfirmationBlocks() async {
        expectBlocked(await run(liveBundle: "com.apple.TextEdit"))
        expectBlocked(await run(livePID: 24))
        expectBlocked(await run(liveWindow: 8))
        expectBlocked(await run(secure: true))
        expectBlocked(await run(liveFocus: "AXTextArea"))
        expectBlocked(await run(review: .always))
        expectBlocked(await run(labels: ["Send", "To"]))
    }

    @Test func repeatedDriftStopsAfterOneDeferral() async {
        expectBlocked(await run(labels: ["To", "Recipients", "To", "Recipients"], retry: true), deferrals: 1)
    }

    @Test func ineligibleClicksBlockImmediately() async {
        for name in ["right_click", "double_click", "triple_click"] {
            expectBlocked(await run(name: name))
        }
        expectBlocked(await run(arguments: #"{"element_id":1,"button":"right"}"#))
        expectBlocked(await run(arguments: #"{"element_id":1,"clicks":2}"#))
        expectBlocked(await run(arguments: #"{"x":200,"y":150}"#))
        expectBlocked(await run(bundle: "com.apple.TextEdit"))
    }
}
