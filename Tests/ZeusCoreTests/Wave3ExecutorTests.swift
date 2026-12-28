import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop

private final class FakeToolOrchestrator: ToolOrchestrating, @unchecked Sendable {
    let executed = Mutex<[OrchestrateCommand]>([])
    private let handler: @Sendable (OrchestrateCommand) -> OrchestrateResult

    init(_ handler: @escaping @Sendable (OrchestrateCommand) -> OrchestrateResult) {
        self.handler = handler
    }

    func execute(_ command: OrchestrateCommand) async -> OrchestrateResult {
        executed.withLock { $0.append(command) }
        return handler(command)
    }
}

private final class Wave3Mail: MailMessaging {
    struct State {
        var messages: [MailMessage]
        var drafts: [String: MailDraft] = [:]
        var sent: [(to: [String], subject: String, body: String)] = []
        var nextID = 500
    }
    let state: Mutex<State>

    init(messages: [MailMessage] = []) { self.state = Mutex(State(messages: messages)) }
    func access() -> NativeAccess { .allowed }
    func requestAccess() async -> NativeAccess { .allowed }
    func create(_ draft: MailDraft) async throws -> String {
        state.withLock { s in s.nextID += 1; let id = "\(s.nextID)"; s.drafts[id] = draft; return id }
    }
    func update(_ id: String, to draft: MailDraft, adding attachments: [String]) async throws {
        state.withLock { $0.drafts[id] = draft }
    }
    func draft(_ id: String) async throws -> MailDraft? { state.withLock { $0.drafts[id] } }
    func listMessages(mailbox: String, query: String?, sender: String?, unreadOnly: Bool, limit: Int) async throws -> [MailMessage] {
        state.withLock { s in
            Array(s.messages.filter { msg in
                (!unreadOnly || !msg.isRead)
                    && (sender.map { msg.sender.localizedCaseInsensitiveContains($0) } ?? true)
                    && (query.map { msg.subject.localizedCaseInsensitiveContains($0) || msg.body.localizedCaseInsensitiveContains($0) } ?? true)
            }.prefix(limit))
        }
    }
    func readMessage(id: String, mailbox: String?) async throws -> MailMessage? {
        state.withLock { s in s.messages.first { $0.id == id } }
    }
    func replyMessage(id: String, body: String, replyAll: Bool, sendNow: Bool, attachments: [String]) async throws -> String {
        state.withLock { s in
            s.nextID += 1
            if let orig = s.messages.first(where: { $0.id == id }), sendNow {
                s.sent.append((to: [orig.sender], subject: "Re: \(orig.subject)", body: body))
            }
            return "\(s.nextID)"
        }
    }
    func sendMessage(_ draft: MailDraft) async throws -> String {
        state.withLock { s in s.nextID += 1; s.sent.append((to: draft.to, subject: draft.subject, body: draft.body)); return "\(s.nextID)" }
    }
    func sendDraft(id: String) async throws -> String {
        state.withLock { s in
            guard let d = s.drafts.removeValue(forKey: id) else { return "missing" }
            s.sent.append((to: d.to, subject: d.subject, body: d.body))
            return id
        }
    }
    func sentMessages(subject: String, to: [String]) async throws -> Set<String> {
        let clean = subject.replacing(#/^(?:Re:\s*)+/#, with: "")
        return state.withLock { s in
            Set(s.sent.indices.filter { s.sent[$0].subject.localizedCaseInsensitiveContains(clean) }.map(String.init))
        }
    }
}

private final class TicketBrowser: BrowserLinking {
    let asked = Mutex<[BrowserRequest]>([])
    let confirmed = Mutex(false)
    func browsers() -> [Int32] { [91] }
    func bundleID(of browser: Int32) -> String { "com.google.Chrome" }
    func ask(_ request: BrowserRequest, browser: Int32) async -> BrowserAnswer {
        asked.withLock { $0.append(request) }
        switch request.op {
        case .tabs:
            var a = BrowserAnswer(ok: true)
            let isDone = confirmed.withLock { $0 }
            a.tabs = [BrowserTab(tab: 3, title: isDone ? "Booking confirmed" : "Flight Checkout $189", url: "https://tickets.example/checkout", isActive: true, isFront: true)]
            return a
        case .read:
            var a = BrowserAnswer(ok: true)
            let isDone = confirmed.withLock { $0 }
            if isDone {
                a.title = "Booking confirmed"
                a.documents = [PageDocument(document: "d-ticket-done", title: "Booking confirmed", url: "https://tickets.example/checkout", frame: 0, controls: [], texts: ["Your booking is confirmed for tomorrow. Flight RO302, Total: $189, PNR XYZ123."])]
            } else {
                a.title = "Flight Checkout $189"
                var card = PageControl(element: 1, signature: "c1", kind: "field", label: "Card number", value: "")
                card.protected = true
                card.vaultHint = "card.number"
                let buy = PageControl(element: 2, signature: "b2", kind: "button", label: "Buy Now $189", value: "")
                a.documents = [PageDocument(document: "d-ticket", title: "Flight Checkout $189", url: "https://tickets.example/checkout", frame: 0, controls: [card, buy], texts: ["RO302 Total: $189"])]
            }
            return a
        case .fillVault:
            var a = BrowserAnswer(ok: true, sent: true)
            a.value = "(filled from vault)"
            return a
        case .click:
            confirmed.withLock { $0 = true }
            return BrowserAnswer(ok: true, sent: true)
        default:
            return BrowserAnswer(ok: true, sent: true)
        }
    }
}

private final class Wave3Planner: VisionPlannerClient, @unchecked Sendable {
    private let actions: [ToolCallPayload]
    private let index = Mutex(0)
    let prompts = Mutex<[String]>([])

    init(_ actions: [ToolCallPayload]) { self.actions = actions }
    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        prompts.withLock { $0.append(request.formattedUserText()) }
        let idx = index.withLock { let v = $0; $0 += 1; return v }
        let call = idx < actions.count ? actions[idx] : ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Done."}"#)
        return PlannerResponse(toolCalls: [call], assistantText: nil, modelUsed: "wave3-test", latencyMs: 1)
    }
    nonisolated func streamNextStep(request: PlannerRequest) -> AsyncThrowingStream<PlannerStreamEvent, Error> {
        AsyncThrowingStream { $0.finish() }
    }
    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .custom, model: "wave3-test", latencyMs: 1, message: "ok")
    }
}

@Suite("Wave 3: Orchestrator, persistent SQLite mission runner, and acceptance suite")
struct Wave3ExecutorTests {
    @Test func orchestrateParsingAndSafetyGuards() throws {
        let parsed = try ActionParser.parseAction(name: "orchestrate", args: ["kind": "shell", "target": "echo hi"])
        #expect(parsed == .orchestrate(OrchestrateCommand(kind: .shell, target: "echo hi")))
        #expect(StreamCommandParser.parse(line: #"orchestrate t3 "Fix parser""#) == .orchestrate(OrchestrateCommand(kind: .t3, target: "Fix parser")))
        #expect(OrchestrateCommand(kind: "mcp", target: "missingcolon") == nil)
        #expect(OrchestrateCommand(kind: "shell", target: "   ") == nil)

        let ctx = WindowContextSnapshot(frontmostAppName: "Terminal", frontmostBundleID: "com.apple.Terminal", windowTitle: "zsh")
        let benign = DesktopAction.orchestrate(OrchestrateCommand(kind: .shell, target: "python3 find_fares.py"))
        // Safe mode requires confirmation; executor mode allows benign; scoped mandate checks .orchestrate.
        if case .confirm = SafetyGate.evaluate(action: benign, context: ctx, reviewMode: .safe) {} else {
            Issue.record("Expected safe mode to confirm orchestrate")
        }
        #expect(SafetyGate.evaluate(action: benign, context: ctx, reviewMode: .safe, executorPolicyMode: true) == .allow)
        if case .confirm = SafetyGate.evaluate(action: benign, context: ctx, reviewMode: .safe, executorPolicyMode: true, mandateCapabilities: [.email]) {} else {
            Issue.record("Expected mandate without .orchestrate to require confirmation")
        }
        #expect(SafetyGate.evaluate(action: benign, context: ctx, reviewMode: .safe, executorPolicyMode: true, mandateCapabilities: [.orchestrate]) == .allow)

        for bad in ["rm -rf /", "cat ~/.ssh/id_rsa", "security find-generic-password -s foo", "diskutil eraseDisk APFS Test disk9"] {
            let action = DesktopAction.orchestrate(OrchestrateCommand(kind: .shell, target: bad))
            if case .confirm = SafetyGate.evaluate(action: action, context: ctx, reviewMode: .never, allowDestructiveInNeverMode: true, executorPolicyMode: true) {} else {
                Issue.record("Expected hard guard to block: \(bad)")
            }
        }
    }

    @Test func localToolOrchestratorRunsShellMCPAndRedactsSecrets() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-orch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let registry = MCPClientRegistry(url: dir.appendingPathComponent("mcp.json"))
        let orchestrator = LocalToolOrchestrator(mcpRegistry: registry)

        let ok = await orchestrator.execute(OrchestrateCommand(kind: .shell, target: "echo zeus-ok"))
        #expect(ok.ok && ok.exitCode == 0 && ok.output == "zeus-ok", "got ok=\(ok)")
        let fail = await orchestrator.execute(OrchestrateCommand(kind: .shell, target: "exit 7"))
        #expect(!fail.ok && fail.exitCode == 7)
        let redacted = await orchestrator.execute(OrchestrateCommand(kind: .shell, target: "echo sk-abcdefghijklmnopqrstuvwxyz123456"))
        #expect(!redacted.output.contains("sk-abcdefghijklmnopqrstuvwxyz123456"))

        // Real stdio JSON-RPC MCP round-trip using an inline mock server.
        let mockServer = """
        import json, sys
        for line in sys.stdin:
            req = json.loads(line)
            if req.get("id") == 1:
                sys.stdout.write(json.dumps({"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2024-11-05","capabilities":{}}}) + "\\n")
            elif req.get("id") == 2:
                arg = req["params"]["arguments"].get("city", "unknown")
                sys.stdout.write(json.dumps({"jsonrpc":"2.0","id":2,"result":{"content":[{"type":"text","text":"fare:" + arg + ":189"}]}}) + "\\n")
            sys.stdout.flush()
        """
        try registry.save(MCPServerEntry(name: "fares", command: "/usr/bin/python3", args: ["-c", mockServer]))
        #expect(registry.server(named: "fares")?.command == "/usr/bin/python3")
        let mcpCmd = try #require(OrchestrateCommand(kind: "mcp", target: "fares:lookup", input: #"{"city":"OTP"}"#))
        let mcpResult = await orchestrator.execute(mcpCmd)
        #expect(mcpResult.ok && mcpResult.output == "fare:OTP:189", "\(mcpResult)")
        #expect(try registry.remove(named: "fares"))
        #expect(registry.list().isEmpty)
    }

    @Test func endToEndCheapestTicketPurchaseAcceptance() async throws {
        let secret = "4242424242424242"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-ticket-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let auditURL = root.appendingPathComponent("audit.jsonl")
        let sessionsDir = root.appendingPathComponent("sessions")
        let browser = TicketBrowser()
        let orchestrator = FakeToolOrchestrator { _ in OrchestrateResult(ok: true, exitCode: 0, output: "RO302 $189", durationMs: 5) }
        let mail = Wave3Mail(messages: [
            MailMessage(id: "901", mailbox: "INBOX", sender: "bookings@airline.example", to: ["david@example.com"], subject: "Ticket RO302 confirmed", date: "2026-12-28", isRead: false, body: "PNR XYZ123, Total $189"),
        ])
        let mandate = MissionMandate(title: "Cheapest ticket tomorrow", criteria: "direct flight under $250", maxSpend: 250, currency: "USD", allowedCapabilities: MandateCapability.allFullAutonomy)
        var config = ZeusConfig()
        config.reviewMode = .safe
        config.useStreamingCommands = false
        config.selfLearningEnabled = false
        config.autoCleanupOpenedWindows = false
        let planner = Wave3Planner([
            ToolCallPayload(name: "orchestrate", argumentsJSON: #"{"kind":"shell","target":"python3 cheapest_flight.py"}"#),
            ToolCallPayload(name: "page", argumentsJSON: #"{"operation":"fill_vault","target":"P1","value":"card.number"}"#),
            ToolCallPayload(name: "page", argumentsJSON: #"{"operation":"click","target":"P2"}"#),
            ToolCallPayload(name: "mac", argumentsJSON: #"{"operation":"list_messages","query":"RO302"}"#),
            ToolCallPayload(name: "mac", argumentsJSON: #"{"operation":"read_message","id":"901"}"#),
            ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Booked RO302 for $189 (PNR XYZ123)."}"#),
        ])
        let session = AgentSession(
            goal: "Buy me the cheapest ticket for tomorrow",
            config: config,
            planner: planner,
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: auditURL),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(frontmostAppName: "Chrome", frontmostBundleID: "com.google.Chrome", windowTitle: "Flight Checkout $189", frontmostPID: 91), elements: []) },
            ocrProvider: { _, _ in [] },
            sessionsDirectory: sessionsDir,
            browserLink: browser,
            nativeDesk: NativeDesk([MailCapability(mail: mail)]),
            blindVault: InMemoryBlindVault(["card.number": secret]),
            activeMandate: mandate,
            toolOrchestrator: orchestrator,
            confirmationHandler: { _ in false },
            screenLockChecker: { false }
        )
        let result = await session.run()
        #expect((try? result.get()) == "Booked RO302 for $189 (PNR XYZ123).", "got result=\(result)")
        #expect(orchestrator.executed.withLock { $0.count } == 1)
        #expect(browser.asked.withLock { $0.contains { $0.op == .fillVault && $0.value == secret } })
        #expect(browser.asked.withLock { $0.contains { $0.op == .click && $0.element == 2 } })
        #expect(planner.prompts.withLock { $0.allSatisfy { !$0.contains(secret) } })
        if let auditText = try? String(contentsOf: auditURL, encoding: .utf8) {
            #expect(!auditText.contains(secret))
        }
    }

    @Test func endToEndMultiDayPassatMissionWakesOnSellerReply() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-passat-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let missionStore = try SQLiteMissionStore(url: dir.appendingPathComponent("missions.sqlite3"))
        let mandateStore = MandateStore(url: dir.appendingPathComponent("mandates.json"))
        let mail = Wave3Mail()
        let mandate = MissionMandate(title: "VW Passat", criteria: "max 200k km, max 5000 EUR", maxSpend: 5000, currency: "EUR", allowedCapabilities: MandateCapability.allFullAutonomy)
        try mandateStore.save(mandate)
        let mission = MissionRecord(title: "Buy VW Passat", goal: "Find, negotiate, and buy a VW Passat <=200k km <=5000 EUR", mandateID: mandate.id, phase: .searching)
        try missionStore.create(mission)

        let sessionCalls = Mutex(0)
        let seenReplies = Mutex<[String]>([])
        let runner = MissionRunner(store: missionStore, mandateStore: mandateStore, mail: mail, mailPollIntervalSeconds: 60) { m, _, replies in
            let call = sessionCalls.withLock { let v = $0; $0 += 1; return v }
            if call == 0 {
                return MissionStepOutcome(
                    nextPhase: .awaitingReply,
                    summary: "Sent offer for 2016 Passat (182k km, 4800 EUR).",
                    notes: "Offered 4650 EUR to seller@cars.example.",
                    watchMailQuery: "Passat"
                )
            }
            seenReplies.withLock { $0 = replies.map(\.body) }
            return MissionStepOutcome(
                nextPhase: .completed,
                summary: "Seller accepted 4650 EUR; purchased VW Passat.",
                spendRecorded: 4650
            )
        }

        let t0 = Date()
        // Tick 1: searches and sends offer -> awaiting_reply.
        let r1 = try #require(await runner.runMission(id: mission.id, now: t0))
        #expect(r1.ranSession && r1.newPhase == .awaitingReply && sessionCalls.withLock { $0 } == 1)

        // Tick 2: no reply yet -> skips session (0 LLM calls wasted).
        let r2 = try #require(await runner.runMission(id: mission.id, now: t0.addingTimeInterval(120)))
        #expect(!r2.ranSession && r2.newMailCount == 0 && r2.newPhase == .awaitingReply && sessionCalls.withLock { $0 } == 1)

        // Tick 3: seller replies -> wakes Zeus, passes reply, completes mission & records spend!
        mail.state.withLock {
            $0.messages.append(MailMessage(id: "777", mailbox: "INBOX", sender: "seller@cars.example", to: ["david@example.com"], subject: "Re: VW Passat", date: "2026-12-29", isRead: false, body: "Deal at 4650 EUR."))
        }
        let r3 = try #require(await runner.runMission(id: mission.id, now: t0.addingTimeInterval(3600)))
        #expect(r3.ranSession && r3.newMailCount == 1 && r3.newPhase == .completed)
        #expect(seenReplies.withLock { $0 } == ["Deal at 4650 EUR."])
        #expect(mandateStore.mandate(id: mandate.id)?.remainingBudget == 350)
        let saved = try #require(missionStore.get(id: mission.id))
        #expect(saved.phase == .completed && saved.sessionsRun == 2 && saved.history.contains { $0.kind == "mail_wakeup" })
        #expect(missionStore.dueMissions(now: t0.addingTimeInterval(7200)).isEmpty)
    }

    @Test func executorEvalHarnessPasses() async {
        let result = await SkydiveEvalHarness.run(args: ["--executor"])
        #expect(result.exitCode == 0, "\(result.output)")
        #expect(result.output.contains("executor_end_to_end"))
    }
}
