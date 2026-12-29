import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop

/// Full in-memory Mail backend implementing `MailMessaging` for Wave 2 tests.
private final class FakeFullMail: MailMessaging {
    struct State {
        var messages: [MailMessage]
        var drafts: [String: MailDraft] = [:]
        var sent: [(to: [String], subject: String, body: String)] = []
        var nextID = 100
    }

    let state: Mutex<State>

    init(messages: [MailMessage] = []) {
        self.state = Mutex(State(messages: messages))
    }

    func access() -> NativeAccess { .allowed }
    func requestAccess() async -> NativeAccess { .allowed }

    func create(_ draft: MailDraft) async throws -> String {
        state.withLock { s in
            s.nextID += 1
            let id = "\(s.nextID)"
            s.drafts[id] = draft
            return id
        }
    }

    func update(_ id: String, to draft: MailDraft, adding attachments: [String]) async throws {
        state.withLock { $0.drafts[id] = draft }
    }

    func draft(_ id: String) async throws -> MailDraft? {
        state.withLock { $0.drafts[id] }
    }

    func listMessages(mailbox: String, query: String?, sender: String?, unreadOnly: Bool, limit: Int) async throws -> [MailMessage] {
        state.withLock { s in
            let filtered = s.messages.filter { msg in
                msg.mailbox.caseInsensitiveCompare(mailbox) == .orderedSame
                    && (!unreadOnly || !msg.isRead)
                    && (sender.map { msg.sender.localizedCaseInsensitiveContains($0) } ?? true)
                    && (query.map { msg.subject.localizedCaseInsensitiveContains($0) || msg.body.localizedCaseInsensitiveContains($0) } ?? true)
            }
            return Array(filtered.prefix(limit))
        }
    }

    func readMessage(id: String, mailbox: String?) async throws -> MailMessage? {
        state.withLock { s in s.messages.first { $0.id == id } }
    }

    func replyMessage(id: String, body: String, replyAll: Bool, sendNow: Bool, attachments: [String]) async throws -> String {
        state.withLock { s in
            guard let orig = s.messages.first(where: { $0.id == id }) else { return "missing" }
            s.nextID += 1
            let replyID = "\(s.nextID)"
            if sendNow {
                s.sent.append((to: [orig.sender], subject: "Re: \(orig.subject)", body: body))
            } else {
                s.drafts[replyID] = MailDraft(to: [orig.sender], subject: "Re: \(orig.subject)", body: body)
            }
            return replyID
        }
    }

    func sendMessage(_ draft: MailDraft) async throws -> String {
        state.withLock { s in
            s.nextID += 1
            let id = "\(s.nextID)"
            s.sent.append((to: draft.to, subject: draft.subject, body: draft.body))
            return id
        }
    }

    func sendDraft(id: String) async throws -> String {
        state.withLock { s in
            guard let draft = s.drafts.removeValue(forKey: id) else { return "missing" }
            s.sent.append((to: draft.to, subject: draft.subject, body: draft.body))
            return id
        }
    }

    func sentMessages(subject: String, to: [String]) async throws -> Set<String> {
        let plain = subject.replacing(#/^(?:Re:\s*)+/#, with: "")
        return state.withLock { s in
            Set(s.sent.indices.filter { s.sent[$0].subject.localizedCaseInsensitiveContains(plain) && (to.isEmpty || s.sent[$0].to.first == to.first) }.map(String.init))
        }
    }
}

private final class Wave2Planner: VisionPlannerClient, @unchecked Sendable {
    private let actions: [ToolCallPayload]
    private let index = Mutex(0)
    let prompts = Mutex<[String]>([])

    init(_ actions: [ToolCallPayload]) {
        self.actions = actions
    }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        prompts.withLock { $0.append(request.formattedUserText()) }
        let idx = index.withLock { let v = $0; $0 += 1; return v }
        let call = idx < actions.count ? actions[idx] : ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Done."}"#)
        return PlannerResponse(toolCalls: [call], assistantText: nil, modelUsed: "wave2-test", latencyMs: 1)
    }

    nonisolated func streamNextStep(request: PlannerRequest) -> AsyncThrowingStream<PlannerStreamEvent, Error> {
        AsyncThrowingStream { $0.finish() }
    }

    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .custom, model: "wave2-test", latencyMs: 1, message: "ok")
    }
}

@Suite("Wave 2: Full Mail, MissionMandate engine, and unlimited mission limits")
struct Wave2ExecutorTests {
    // MARK: - Full MailCapability

    @Test func mailReadsListsRepliesAndSendsVerifiedInSent() async throws {
        let mail = FakeFullMail(messages: [
            MailMessage(id: "42", mailbox: "INBOX", sender: "seller@cars.example", to: ["david@example.com"], subject: "VW Passat 2016", date: "2026-12-28", isRead: false, body: "Price is 4800 EUR, 182k km."),
            MailMessage(id: "43", mailbox: "INBOX", sender: "newsletter@example.com", to: ["david@example.com"], subject: "Weekly news", date: "2026-12-27", isRead: true, body: "Hello"),
        ])
        let cap = MailCapability(mail: mail)

        let unread = try await cap.read(NativeCommand(operation: "list_messages", fields: ["unread": "yes", "query": "Passat"]))
        #expect(unread.lines.count == 1 && unread.lines[0].contains("id: 42") && unread.lines[0].contains("[unread]"))

        let read = try await cap.read(NativeCommand(operation: "read_message", fields: ["id": "42"]))
        #expect(read.lines.contains("From: seller@cars.example") && read.lines.contains("Price is 4800 EUR, 182k km."))
        await #expect(throws: NativeFailure.self) {
            try await cap.read(NativeCommand(operation: "read_message", fields: ["id": "999"]))
        }

        // Draft reply -> .ordinary; send reply -> .tellsOthers and verified in Sent.
        let draftReply = try await cap.propose(NativeCommand(operation: "reply_message", fields: ["id": "42", "body": "Hold it please", "send": "no"]))
        #expect(draftReply.command.effect == .ordinary)
        let sentReply = try await cap.propose(NativeCommand(operation: "reply_message", fields: ["id": "42", "body": "I will take it for 4600 EUR."]))
        #expect(sentReply.command.effect == .tellsOthers)
        let replyCheck = try await sentReply.check(try await sentReply.apply())
        #expect(replyCheck.missing.isEmpty && replyCheck.observed.contains("reply sent"))

        // Create draft and send draft by id, plus direct send_message.
        let created = try await cap.propose(NativeCommand(operation: "create_draft", fields: ["to": "dealer@example.com", "subject": "Inspection", "body": "Available tomorrow?"]))
        let draftID = try await created.apply()
        let sendDraft = try await cap.propose(NativeCommand(operation: "send_message", fields: ["id": draftID]))
        #expect(sendDraft.command.effect == .tellsOthers)
        #expect(try await sendDraft.check(try await sendDraft.apply()).missing.isEmpty)

        let direct = try await cap.propose(NativeCommand(operation: "send_message", fields: ["to": "booking@airline.example", "subject": "Confirm RO302", "body": "Confirmed."]))
        #expect(direct.command.effect == .tellsOthers)
        #expect(try await direct.check(try await direct.apply()).missing.isEmpty)
        await #expect(throws: NativeFailure.self) {
            try await cap.propose(NativeCommand(operation: "send_message", fields: ["id": "99999"]))
        }
        #expect(mail.state.withLock { $0.sent.count } == 3)
    }

    @Test func agentSessionReadsAndRepliesToEmailAutomaticallyUnderMandate() async throws {
        let mail = FakeFullMail(messages: [
            MailMessage(id: "7", mailbox: "INBOX", sender: "seller@cars.example", to: ["david@example.com"], subject: "VW Passat offer", date: "2026-12-28", isRead: false, body: "180k km, 4700 EUR."),
        ])
        let mandate = MissionMandate(title: "VW Passat", criteria: "max 200k km, max 5000 EUR", maxSpend: 5000, currency: "EUR", allowedCapabilities: [.email, .negotiate])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-w2-mail-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        var config = ZeusConfig()
        config.reviewMode = .safe
        config.useStreamingCommands = false
        config.selfLearningEnabled = false
        config.autoCleanupOpenedWindows = false
        let planner = Wave2Planner([
            ToolCallPayload(name: "mac", argumentsJSON: #"{"operation":"list_messages","unread":"yes"}"#),
            ToolCallPayload(name: "mac", argumentsJSON: #"{"operation":"read_message","id":"7"}"#),
            ToolCallPayload(name: "mac", argumentsJSON: #"{"operation":"reply_message","id":"7","body":"Deal at 4700 EUR."}"#),
            ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Replied to seller."}"#),
        ])
        let session = AgentSession(
            goal: "Check email and reply to the VW Passat seller",
            config: config,
            planner: planner,
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: root.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(frontmostAppName: "Mail", frontmostBundleID: "com.apple.mail", windowTitle: "Inbox"), elements: []) },
            ocrProvider: { _, _ in [] },
            sessionsDirectory: root.appendingPathComponent("sessions"),
            nativeDesk: NativeDesk([MailCapability(mail: mail)]),
            activeMandate: mandate,
            confirmationHandler: { _ in false },
            screenLockChecker: { false }
        )
        let result = await session.run()
        #expect((try? result.get()) == "Replied to seller.")
        #expect(mail.state.withLock { $0.sent.count } == 1)
        #expect(planner.prompts.withLock { $0.contains { $0.contains("[ACTIVE MANDATE") && $0.contains("VW Passat") } })
    }

    // MARK: - MissionMandate & MandateStore

    @Test func mandateStorePersistsMatchesAndTracksRemainingBudget() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-mandate-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = MandateStore(url: dir.appendingPathComponent("mandates.json"))
        let passat = MissionMandate(title: "VW Passat", criteria: "max 200k km diesel sedan", maxSpend: 5000, currency: "EUR", allowedCapabilities: [.browse, .email, .negotiate, .checkout])
        let expired = MissionMandate(title: "Old flight", criteria: "tomorrow ticket", maxSpend: 300, expiresAt: Date().addingTimeInterval(-60))
        try store.save(passat)
        try store.save(expired)
        #expect(store.activeMandates().count == 1)
        #expect(store.match(goal: "Find and buy a VW Passat diesel under 5000")?.id == passat.id)
        #expect(store.match(goal: "Book a dentist appointment") == nil)
        let updated = try #require(try store.recordSpend(id: passat.id, amount: 1200))
        #expect(updated.remainingBudget == 3800)
        #expect(try store.setActive(id: passat.id, active: false))
        #expect(store.match(goal: "Buy a VW Passat") == nil)
        #expect(try store.remove(id: passat.id))
        #expect(store.list().count == 1)
    }

    @Test func scopedMandateEnforcesCapabilitiesBudgetAndHardGuards() throws {
        let ctx = WindowContextSnapshot(frontmostAppName: "Chrome", frontmostBundleID: "com.google.Chrome", windowTitle: "Checkout")
        let sendCmd = DesktopAction.mac(try NativeCommand(operation: "send_message", fields: ["to": "a@b.com", "subject": "Hi", "body": "Yo"]).described(as: "Send Mail", effect: .tellsOthers))
        let buyOk = DesktopAction.click(target: .query("Buy Now €4800"), button: .left, clicks: 1)
        let buyTooHigh = DesktopAction.click(target: .query("Buy Now €5500"), button: .left, clicks: 1)
        let wipe = DesktopAction.click(target: .query("Empty Trash"), button: .left, clicks: 1)

        // Email-only mandate allows sending email but confirms checkout.
        #expect(SafetyGate.evaluate(action: sendCmd, context: ctx, reviewMode: .safe, executorPolicyMode: true, mandateCapabilities: [.email]) == .allow)
        if case .confirm = SafetyGate.evaluate(action: buyOk, context: ctx, reviewMode: .safe, resolvedTargetLabel: "Buy Now €4800", executorPolicyMode: true, spendLimit: SpendLimit(5000, "EUR"), mandateCapabilities: [.email]) {} else {
            Issue.record("Expected email-only mandate to require confirmation for checkout")
        }

        // Checkout mandate allows within cap, confirms above cap, and always blocks hard wipes.
        #expect(SafetyGate.evaluate(action: buyOk, context: ctx, reviewMode: .safe, resolvedTargetLabel: "Buy Now €4800", executorPolicyMode: true, spendLimit: SpendLimit(5000, "EUR"), mandateCapabilities: [.checkout, .vaultFill]) == .allow)
        if case .confirm = SafetyGate.evaluate(action: buyTooHigh, context: ctx, reviewMode: .safe, resolvedTargetLabel: "Buy Now €5500", executorPolicyMode: true, spendLimit: SpendLimit(5000, "EUR"), mandateCapabilities: [.checkout]) {} else {
            Issue.record("Expected checkout above mandate cap to require confirmation")
        }
        if case .confirm = SafetyGate.evaluate(action: wipe, context: ctx, reviewMode: .never, resolvedTargetLabel: "Empty Trash", allowDestructiveInNeverMode: true, executorPolicyMode: true, mandateCapabilities: MandateCapability.allFullAutonomy) {} else {
            Issue.record("Expected hard wipe guard to fire under mandate")
        }
    }

    // MARK: - Unlimited Mission Limits

    @Test func unlimitedSessionBudgetAndPromptRenderCleanly() {
        let budget = SessionBudget(maxSteps: 0, maxCostUSD: 1.0)
        let okSnap = budget.snapshot(step: 500, inputTokens: 1000, cachedTokens: 0, outputTokens: 100, provider: .deepseek)
        #expect(okSnap.level == .ok && okSnap.stepFraction == 0.0)
        let costSnap = budget.snapshot(step: 500, inputTokens: 5_000_000, cachedTokens: 0, outputTokens: 100_000, provider: .deepseek)
        #expect(costSnap.level == .exhausted)

        let geom = DisplayGeometry(displayID: 1, logicalOriginX: 0, logicalOriginY: 0, logicalWidth: 1000, logicalHeight: 800, pixelWidth: 1000, pixelHeight: 800, backingScaleFactor: 1, imageWidth: 1000, imageHeight: 800)
        let prompt = PlannerPrompt.frameUserMessage(goal: "Long search", step: 60, maxSteps: 0, geometry: geom, windowContext: WindowContextSnapshot(), elements: [], excludedBlackoutApps: 0, recentHistory: [], steeringDirectives: [], correctionFeedback: nil)
        #expect(prompt.contains("STEP: 60 (unlimited)"))
    }

    @Test func agentSessionRunsPastStandardMaxStepsWhenUnlimited() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-w2-unlimited-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        var config = ZeusConfig()
        config.reviewMode = .never
        config.maxSteps = 5
        config.unlimitedMissionLimits = true
        config.useStreamingCommands = false
        config.selfLearningEnabled = false
        config.autoCleanupOpenedWindows = false
        var calls = (0..<55).map { _ in ToolCallPayload(name: "wait", argumentsJSON: #"{"seconds":0.0}"#) }
        calls.append(ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Completed after 56 steps."}"#))
        let session = AgentSession(
            goal: "Run a long mission",
            config: config,
            planner: Wave2Planner(calls),
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: root.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(frontmostAppName: "Notes", frontmostBundleID: "com.apple.Notes", windowTitle: "Log"), elements: []) },
            ocrProvider: { _, _ in [] },
            sessionsDirectory: root.appendingPathComponent("sessions"),
            screenLockChecker: { false }
        )
        let result = await session.run()
        #expect((try? result.get()) == "Completed after 56 steps.")
    }

    @Test func zeusConfigDecodesOldConfigWithWave2Defaults() throws {
        let json = #"{"provider":"deepseek","model":"deepseek-flash"}"#
        let decoded = try JSONDecoder().decode(ZeusConfig.self, from: Data(json.utf8))
        #expect(decoded.unlimitedMissionLimits == false)
        #expect(decoded.autoMatchMandates == true)
    }

    /// AppleScript only works on the main thread. Elsewhere it also disturbs scripts that run at the same time.
    @MainActor @Test func appleMailScriptCompilesCleanly() {
        var errorInfo: NSDictionary?
        let script = NSAppleScript(source: AppleMail.source)
        #expect(script != nil)
        #expect(script?.compileAndReturnError(&errorInfo) == true, "AppleScript compile error: \(String(describing: errorInfo))")
    }
}
