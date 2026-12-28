import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop

/// Browser mock with a protected card field for blind vault autofill tests.
private final class VaultTestBrowser: BrowserLinking {
    struct State {
        var asked: [BrowserRequest] = []
        var cardValue: String = ""
        var cardStored: String = "4111222233334444"
    }
    let state = Mutex(State())
    let onClick: (@Sendable (BrowserRequest) -> BrowserAnswer?)?

    init(onClick: (@Sendable (BrowserRequest) -> BrowserAnswer?)? = nil) {
        self.onClick = onClick
    }

    func browsers() -> [Int32] { [88] }
    func bundleID(of browser: Int32) -> String { "com.google.Chrome" }

    func ask(_ request: BrowserRequest, browser: Int32) async -> BrowserAnswer {
        state.withLock { $0.asked.append(request) }
        switch request.op {
        case .tabs:
            var answer = BrowserAnswer(ok: true)
            answer.tabs = [BrowserTab(tab: 9, title: "Checkout", url: "https://shop.example/pay", isActive: true, isFront: true)]
            return answer
        case .read:
            var answer = BrowserAnswer(ok: true)
            answer.title = "Checkout"
            var card = PageControl(element: 1, signature: "card1", kind: "field", label: "Card number", value: state.withLock { $0.cardValue.isEmpty ? "" : "(hidden)" })
            card.protected = true
            card.vaultHint = "card.number"
            let submit = PageControl(element: 2, signature: "btn2", kind: "button", label: "Refresh", value: "")
            answer.documents = [PageDocument(document: "doc-pay", title: "Checkout", url: "https://shop.example/pay", frame: 0, controls: [card, submit], texts: ["Total: $120"])]
            return answer
        case .fillVault:
            state.withLock { $0.cardValue = request.value ?? "" }
            var answer = BrowserAnswer(ok: true, sent: true)
            answer.value = "(filled from vault)"
            return answer
        case .click:
            if let custom = onClick?(request) { return custom }
            return BrowserAnswer(ok: true, sent: true)
        default:
            var answer = BrowserAnswer(ok: true, sent: true)
            answer.value = request.value
            return answer
        }
    }
}

private final class SequencePlanner: VisionPlannerClient, @unchecked Sendable {
    enum Reply: Sendable {
        case actions([ToolCallPayload])
        case refusal(String)
        case finishReason(String)
        case streamError(Error)
    }

    private let replies: [Reply]
    private let lock = Mutex(0)
    let seenPrompts = Mutex<[String]>([])
    let modelName: String

    init(modelName: String, _ replies: [Reply]) {
        self.modelName = modelName
        self.replies = replies
    }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        seenPrompts.withLock { $0.append(request.formattedUserText()) }
        let idx = lock.withLock { let v = $0; $0 += 1; return v }
        let reply = idx < replies.count ? replies[idx] : .actions([ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Done."}"#)])
        switch reply {
        case let .actions(calls):
            return PlannerResponse(toolCalls: calls, assistantText: nil, modelUsed: modelName, latencyMs: 1)
        case let .refusal(reason):
            return PlannerResponse(toolCalls: [], assistantText: nil, modelUsed: modelName, latencyMs: 1, refusal: reason)
        case let .finishReason(reason):
            return PlannerResponse(toolCalls: [], assistantText: nil, modelUsed: modelName, latencyMs: 1, finishReason: reason)
        case let .streamError(error):
            throw error
        }
    }

    nonisolated func streamNextStep(request: PlannerRequest) -> AsyncThrowingStream<PlannerStreamEvent, Error> {
        let idx = lock.withLock { let v = $0; $0 += 1; return v }
        seenPrompts.withLock { $0.append(request.formattedUserText()) }
        let reply = idx < replies.count ? replies[idx] : .actions([ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Done."}"#)])
        return AsyncThrowingStream { continuation in
            switch reply {
            case let .streamError(error):
                continuation.finish(throwing: error)
            case let .refusal(reason):
                continuation.finish(throwing: AgentSessionError.providerRefused(reason))
            case let .finishReason(reason):
                continuation.finish(throwing: AgentSessionError.incompleteResponse(reason))
            case let .actions(calls):
                if let call = calls.first,
                   let parsed = (try? ActionParser.parse(toolCalls: [call], assistantText: nil))?.actions.first {
                    continuation.yield(.action(parsed))
                }
                continuation.yield(.completed(modelUsed: modelName, latencyMs: 1))
                continuation.finish()
            }
        }
    }

    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .custom, model: modelName, latencyMs: 1, message: "ok")
    }
}

@Suite("Zeus 3.0 audit fixes and Wave 1 executor core")
struct ExecutorPivotTests {
    // MARK: - F3: Hardened Runtime Entitlements

    @Test func hardenedRuntimeEntitlementsIncludeCalendarAndContacts() throws {
        let entitlementsURL = IsolatedBrowser.root.appendingPathComponent("packaging/Zeus.entitlements")
        let data = try Data(contentsOf: entitlementsURL)
        let plist = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(plist["com.apple.security.personal-information.calendars"] as? Bool == true)
        #expect(plist["com.apple.security.personal-information.addressbook"] as? Bool == true)
    }

    // MARK: - F2: Uncertain non-order web click cannot report Finished

    @Test func uncertainNonOrderBrowserClickEndsUnverified() async throws {
        let browser = FakeBrowser { request in
            request.op == .click ? BrowserAnswer(ok: false, code: "no_answer", message: "timed out", sent: true) : nil
        }
        let outcome = try await ScriptedRun(
            goal: "Refresh my profile",
            reviewMode: .never,
            maxSteps: 6,
            title: "Profile - Google Chrome",
            browser: browser,
            frontPID: 77
        ).start([
            .page("click", "Refresh"),
            .done("All set."),
        ])
        let taskOutcome = try #require(outcome.outcome)
        #expect(taskOutcome.status == .unverified)
        #expect(taskOutcome.mayHaveBeenSent == true)
    }

    // MARK: - Wave 1: 5-Guard Executor Policy Mode

    @Test func executorModeAllowsNormalPurchasesAndMailWhileKeepingHardGuards() {
        let webCtx = WindowContextSnapshot(frontmostAppName: "Chrome", frontmostBundleID: "com.google.Chrome", windowTitle: "Flight Checkout $240")
        let buy = DesktopAction.click(target: .query("Buy Now $240"), button: .left, clicks: 1)
        let sendMail = DesktopAction.click(target: .query("Send Email"), button: .left, clicks: 1)
        let wipe = DesktopAction.click(target: .query("Empty Trash"), button: .left, clicks: 1)
        let format = DesktopAction.click(target: .query("Format Disk"), button: .left, clicks: 1)
        let rmrf = DesktopAction.typeText(text: "rm -rf /", submit: true)
        let emptyTrashChord = DesktopAction.hotkey(keys: ["cmd", "shift", "backspace"])
        let termCtx = WindowContextSnapshot(frontmostAppName: "Terminal", frontmostBundleID: "com.apple.Terminal", windowTitle: "zsh")

        // Default mode stays protective.
        if case .confirm = SafetyGate.evaluate(action: buy, context: webCtx, reviewMode: .safe, resolvedTargetLabel: "Buy Now $240") {} else {
            Issue.record("Expected standard safe mode to require confirmation for Buy Now")
        }

        // Executor mode auto-allows purchase within cap and mail sending.
        #expect(SafetyGate.evaluate(
            action: buy, context: webCtx, reviewMode: .safe,
            resolvedTargetLabel: "Buy Now $240", executorPolicyMode: true, maxAutoSpendUSD: 300
        ) == .allow)
        #expect(SafetyGate.evaluate(
            action: sendMail, context: webCtx, reviewMode: .safe,
            resolvedTargetLabel: "Send Email", executorPolicyMode: true, maxAutoSpendUSD: 300
        ) == .allow)
        // Spend exceeding cap still pauses for confirmation.
        if case .confirm = SafetyGate.evaluate(
            action: buy, context: webCtx, reviewMode: .safe,
            resolvedTargetLabel: "Buy Now $650", executorPolicyMode: true, maxAutoSpendUSD: 300
        ) {} else {
            Issue.record("Expected spend above cap to require confirmation")
        }
        // Hard wipe guards still fire in executor mode.
        for (action, ctx, label) in [
            (wipe, webCtx, "Empty Trash"),
            (format, webCtx, "Format Disk"),
            (rmrf, termCtx, nil),
            (emptyTrashChord, webCtx, nil),
        ] as [(DesktopAction, WindowContextSnapshot, String?)] {
            if case .confirm = SafetyGate.evaluate(
                action: action, context: ctx, reviewMode: .never,
                resolvedTargetLabel: label, allowDestructiveInNeverMode: true, executorPolicyMode: true
            ) {} else {
                Issue.record("Expected hard guard to trigger for \(action.summary)")
            }
        }
        // Executor mode unlocks higher step limit while standard mode stays capped at 50.
        #expect(TaskLimits.steps(200) == 50)
        #expect(TaskLimits.steps(200, executorMode: true) == 200)
    }

    @Test func zeusConfigDecodesOldConfigWithExecutorDefaults() throws {
        let json = #"{"provider":"deepseek","model":"deepseek-flash"}"#
        let decoded = try JSONDecoder().decode(ZeusConfig.self, from: Data(json.utf8))
        #expect(decoded.executorPolicyMode == false)
        #expect(decoded.maxAutoSpendUSD == 0)
        #expect(decoded.allowVaultAutofill == false)
        #expect(decoded.autoFailoverOnRefusal == true)
        #expect(!decoded.refusalFallbackChain.isEmpty)
    }

    // MARK: - Wave 1: Blind Vault Card & Secret Fill

    @Test func pageCommandParsesFillVaultAndRejectsInvalidSlots() throws {
        let parsed = PageCommand(operation: "fill_vault", target: "p1", value: "card.number")
        #expect(parsed == PageCommand(operation: .fillVault, target: "P1", value: "card.number"))
        #expect(parsed?.summary.contains("card.number") == true)
        #expect(PageCommand(operation: "fill_vault", target: "P1", value: "") == nil)
        #expect(PageCommand(operation: "fill_vault", target: "P1", value: "4111 2222 3333 4444") == nil)
        #expect(StreamCommandParser.parse(line: "page fill_vault P12 card.cvv") == .page(PageCommand(operation: .fillVault, target: "P12", value: "card.cvv")))
        #expect(try ActionParser.parseAction(name: "page", args: ["operation": "fill_vault", "target": "P12", "value": "card.exp"]) == .page(PageCommand(operation: .fillVault, target: "P12", value: "card.exp")))
    }

    @Test func blindVaultInjectsSecretToBrowserWithoutLeakingToPlannerOrLogs() async throws {
        let secret = "4111222233334444"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-vault-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let auditURL = root.appendingPathComponent("audit.jsonl")
        let sessionsDir = root.appendingPathComponent("sessions")
        let browser = VaultTestBrowser()
        let planner = SequencePlanner(modelName: "test-model", [
            .actions([ToolCallPayload(name: "page", argumentsJSON: #"{"operation":"fill_vault","target":"P1","value":"card.number"}"#)]),
            .actions([ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Filled card."}"#)]),
        ])
        var config = ZeusConfig()
        config.reviewMode = .never
        config.executorPolicyMode = true
        config.allowVaultAutofill = true
        config.useStreamingCommands = false
        config.selfLearningEnabled = false
        config.autoCleanupOpenedWindows = false

        let session = AgentSession(
            goal: "Fill my card on checkout",
            config: config,
            planner: planner,
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: auditURL),
            contextProvider: { _ in
                AccessibilitySnapshot(
                    windowContext: WindowContextSnapshot(frontmostAppName: "Chrome", frontmostBundleID: "com.google.Chrome", windowTitle: "Checkout - Google Chrome", frontmostPID: 88),
                    elements: []
                )
            },
            ocrProvider: { _, _ in [] },
            sessionsDirectory: sessionsDir,
            browserLink: browser,
            blindVault: InMemoryBlindVault(["card.number": secret]),
            screenLockChecker: { false }
        )
        let result = await session.run()
        #expect((try? result.get()) != nil)
        let requests = browser.state.withLock { $0.asked }
        #expect(requests.contains { $0.op == .fillVault && $0.value == secret })
        #expect(planner.seenPrompts.withLock { $0.allSatisfy { !$0.contains(secret) } })
        #expect(planner.seenPrompts.withLock { $0.contains { $0.contains("page fill_vault P1 <slot>") && $0.contains("card.number") } })
        if let auditText = try? String(contentsOf: auditURL, encoding: .utf8) {
            #expect(!auditText.contains(secret))
        }
        let sessionFiles = (try? FileManager.default.contentsOfDirectory(atPath: sessionsDir.path)) ?? []
        for name in sessionFiles {
            let text = (try? String(contentsOf: sessionsDir.appendingPathComponent(name), encoding: .utf8)) ?? ""
            #expect(!text.contains(secret))
        }
    }

    // MARK: - Wave 1: Automatic Model-Refusal Failover

    private func runRefusalTest(
        primary: SequencePlanner,
        fallbacks: [(label: String, client: VisionPlannerClient)],
        useStreaming: Bool = false
    ) async -> (result: Result<String, Error>, events: [SessionEvent]) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-refusal-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        var config = ZeusConfig()
        config.model = primary.modelName
        config.reviewMode = .never
        config.maxSteps = 4
        config.useStreamingCommands = useStreaming
        config.autoFailoverOnRefusal = true
        config.selfLearningEnabled = false
        config.autoCleanupOpenedWindows = false
        let session = AgentSession(
            goal: "Complete the task",
            config: config,
            planner: primary,
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: root.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in
                AccessibilitySnapshot(
                    windowContext: WindowContextSnapshot(frontmostAppName: "Notes", frontmostBundleID: "com.apple.Notes", windowTitle: "Doc"),
                    elements: []
                )
            },
            ocrProvider: { _, _ in [] },
            sessionsDirectory: root.appendingPathComponent("sessions"),
            screenLockChecker: { false },
            refusalFallbackProvider: { fallbacks }
        )
        let eventTask = Task { () -> [SessionEvent] in
            var collected: [SessionEvent] = []
            for await event in session.events { collected.append(event) }
            return collected
        }
        let result = await session.run()
        return (result, await eventTask.value)
    }

    @Test func refusalFailoverSwitchesOnRefusalAndContentFilter() async {
        for reply in [SequencePlanner.Reply.refusal("over-cautious refusal"), .finishReason("content_filter")] {
            let primary = SequencePlanner(modelName: "primary", [reply])
            let fallback = SequencePlanner(modelName: "venice-fallback", [
                .actions([ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Completed via fallback."}"#)]),
            ])
            let run = await runRefusalTest(primary: primary, fallbacks: [("Venice · fallback", fallback)])
            #expect((try? run.result.get()) == "Completed via fallback.")
            #expect(run.events.contains { event in
                if case let .fallbackActivated(from, to, _) = event {
                    return from == "primary" && to == "Venice · fallback"
                }
                return false
            })
        }
    }

    @Test func refusalFailoverSwitchesOnStreamingRefusalAndFailsClosedWhenExhausted() async {
        let streamPrimary = SequencePlanner(modelName: "stream-primary", [.refusal("stream policy")])
        let fallback = SequencePlanner(modelName: "ollama-fallback", [
            .actions([ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Stream recovered."}"#)]),
        ])
        let recovered = await runRefusalTest(primary: streamPrimary, fallbacks: [("Ollama · fallback", fallback)], useStreaming: true)
        #expect((try? recovered.result.get()) == "Stream recovered.")

        let exhaustPrimary = SequencePlanner(modelName: "primary", [.refusal("refuse 1")])
        let exhaustFallback = SequencePlanner(modelName: "fb", [.refusal("refuse 2")])
        let failed = await runRefusalTest(primary: exhaustPrimary, fallbacks: [("FB", exhaustFallback)])
        switch failed.result {
        case .success:
            Issue.record("Expected failure when all refusal fallbacks refuse")
        case let .failure(error):
            guard case .providerRefused = error as? AgentSessionError else {
                Issue.record("Expected providerRefused, got \(error)")
                return
            }
        }
    }
}
