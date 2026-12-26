import CoreGraphics
import Foundation
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop

// MARK: - SSE Mock Transport

private struct SSEScript: Sendable {
    let status: Int
    let chunks: [String]
}

/// Scripts and captured request bodies keyed by a per-test host, so parallel tests never collide.
private final class SSERegistry: @unchecked Sendable {
    static let shared = SSERegistry()
    private let lock = NSLock()
    private var scripts: [String: [SSEScript]] = [:]
    private var bodies: [String: Data] = [:]

    /// The last script answers every further request.
    func register(_ script: SSEScript...) -> String {
        let host = "sse-\(UUID().uuidString.lowercased()).invalid"
        lock.withLock { scripts[host] = script }
        return host
    }

    func script(for host: String) -> SSEScript? {
        lock.withLock {
            guard let next = scripts[host]?.first else { return nil }
            if scripts[host]!.count > 1 { scripts[host]!.removeFirst() }
            return next
        }
    }
    func record(_ body: Data, for host: String) { lock.withLock { bodies[host] = body } }

    func body(for baseURL: String) throws -> [String: Any] {
        let host = try #require(URL(string: baseURL)?.host)
        let data = try #require(lock.withLock { bodies[host] })
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}

private final class SSEProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let host = url.host,
              let script = SSERegistry.shared.script(for: host),
              let response = HTTPURLResponse(url: url, statusCode: script.status, httpVersion: nil,
                                             headerFields: ["Content-Type": "text/event-stream"])
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        SSERegistry.shared.record(Self.readBody(request), for: host)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in script.chunks {
            client?.urlProtocol(self, didLoad: Data(chunk.utf8))
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func readBody(_ request: URLRequest) -> Data {
        guard let stream = request.httpBodyStream else { return request.httpBody ?? Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

private func mockSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [SSEProtocol.self]
    return URLSession(configuration: configuration)
}

private func jsonLine(_ object: [String: Any]) -> String {
    let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    return "data: \(String(decoding: data, as: UTF8.self))\n\n"
}

private func openAIDelta(_ text: String, finish: String? = nil) -> String {
    var choice: [String: Any] = ["delta": ["content": text]]
    if let finish { choice["finish_reason"] = finish }
    return jsonLine(["choices": [choice]])
}

private func openAIClient(
    chunks: [String], later: [String]? = nil, status: Int = 200, provider: ProviderKind = .deepseek, model: String = "flash"
) -> (client: OpenAICompatibleClient, baseURL: String) {
    let baseURL = "https://" + SSERegistry.shared.register(SSEScript(status: status, chunks: chunks), SSEScript(status: status, chunks: later ?? chunks))
    let client = OpenAICompatibleClient(provider: provider, baseURL: baseURL, model: model,
                                        apiKey: "mock", session: mockSession(), maxRetries: 0)
    return (client, baseURL)
}

private func makeRequest() async throws -> PlannerRequest {
    let frame = try await SyntheticScreenCapture().capture()
    return PlannerRequest(goal: "Click", step: 1, maxSteps: 3, interactionMode: .act, frame: frame,
                          windowContext: WindowContextSnapshot(), elements: [], history: [],
                          steeringDirectives: [], correctionFeedback: nil, useStreamingCommands: true)
}

private struct StreamOutcome {
    var actions: [DesktopAction] = []
    var notices: [(from: String, to: String)] = []
    var completed = false
    var error: Error?
}

private func drain(_ stream: AsyncThrowingStream<PlannerStreamEvent, Error>) async -> StreamOutcome {
    var outcome = StreamOutcome()
    do {
        for try await event in stream {
            switch event {
            case let .action(action): outcome.actions.append(action)
            case let .fallbackActivated(from, to, _): outcome.notices.append((from, to))
            case .completed: outcome.completed = true
            }
        }
    } catch {
        outcome.error = error
    }
    return outcome
}

private func click(_ x: Double, _ y: Double) -> DesktopAction {
    .click(target: .point(PointSpec(x: x, y: y, unit: .grid1000)), button: .left, clicks: 1)
}

// MARK: - Session Mocks

/// Streams a different script per step and can hold back the next action until the driver has
/// executed the previous one, which only succeeds when execution is incremental.
private actor ScriptedStreamPlanner: VisionPlannerClient {
    struct Turn: Sendable {
        var actions: [DesktopAction] = []
        var failsAfterActions = false
        var requiresExecutionBetweenActions = false
    }

    private let turns: [Turn]
    private let fallback: [ToolCallPayload]
    private let driver: DryRunInputDriver
    private(set) var streamRequests: [PlannerRequest] = []
    private(set) var planRequests: [PlannerRequest] = []
    private(set) var sawIncrementalExecution = false

    init(driver: DryRunInputDriver = DryRunInputDriver(), turns: [Turn], fallback: [ToolCallPayload] = []) {
        self.driver = driver
        self.turns = turns
        self.fallback = fallback
    }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        planRequests.append(request)
        return PlannerResponse(toolCalls: fallback, assistantText: nil, modelUsed: "scripted", latencyMs: 1)
    }

    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .deepseek, model: "scripted", latencyMs: 1, message: "OK")
    }

    nonisolated func streamNextStep(request: PlannerRequest) -> AsyncThrowingStream<PlannerStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task { await self.play(request, into: continuation) }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func play(
        _ request: PlannerRequest,
        into continuation: AsyncThrowingStream<PlannerStreamEvent, Error>.Continuation
    ) async {
        streamRequests.append(request)
        let turn = request.step <= turns.count ? turns[request.step - 1] : Turn()
        for (index, action) in turn.actions.enumerated() {
            if turn.requiresExecutionBetweenActions && index == 1 {
                let execDeadline = ContinuousClock.now + .seconds(30)
                while await driver.recordedOperations.isEmpty && ContinuousClock.now < execDeadline {
                    try? await Task.sleep(for: .milliseconds(10))
                }
                sawIncrementalExecution = await !driver.recordedOperations.isEmpty
            }
            continuation.yield(.action(action))
        }
        if turn.failsAfterActions {
            continuation.finish(throwing: URLError(.networkConnectionLost))
        } else {
            continuation.yield(.completed(modelUsed: "scripted", latencyMs: 1))
            continuation.finish()
        }
    }
}

private struct SessionOutcome {
    let summary: String
    let events: [SessionEvent]
    let operations: [String]
}

private func runSession(
    goal: String = "Do the thing",
    planner: VisionPlannerClient,
    driver: DryRunInputDriver = DryRunInputDriver(),
    configure: (inout ZeusConfig) -> Void = { _ in },
    context: @escaping @Sendable () -> AccessibilitySnapshot = {
        AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: [])
    }
) async throws -> SessionOutcome {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-stream-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    var config = ZeusConfig()
    config.provider = .deepseek
    config.interactionMode = .act
    config.reviewMode = .safe
    config.speedProfile = .fastest
    config.maxSteps = 4
    configure(&config)

    let session = AgentSession(
        goal: goal, config: config, planner: planner, capturer: SyntheticScreenCapture(), inputDriver: driver,
        auditLogger: AuditLogger(logURL: dir.appendingPathComponent("audit.jsonl")),
        contextProvider: { _ in context() },
        sessionsDirectory: dir.appendingPathComponent("sessions"),
        learningStore: SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json")),
        appExistsProvider: { _ in true }
    )
    let summary = try await session.run(autoDenyConfirmations: true).get()
    var events: [SessionEvent] = []
    for await event in session.events { events.append(event) }
    return SessionOutcome(summary: summary, events: events, operations: await driver.recordedOperations)
}

private func element(_ id: Int, _ title: String, role: String = "AXButton") -> UIElementSummary {
    UIElementSummary(elementID: id, role: role, title: title, frameX: 100, frameY: 100 * Double(id),
                     frameWidth: 80, frameHeight: 40, normalizedCenterX: 100, normalizedCenterY: 100)
}

private final class ContextSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private let value: @Sendable (Int) -> WindowContextSnapshot

    init(_ value: @escaping @Sendable (Int) -> WindowContextSnapshot) { self.value = value }

    func next() -> AccessibilitySnapshot {
        let call = lock.withLock { calls += 1; return calls }
        return AccessibilitySnapshot(windowContext: value(call), elements: [])
    }
}

// MARK: - Parser

@Suite("StreamCommandParser")
struct StreamCommandParserTests {
    private static func point(_ x: Double, _ y: Double) -> ActionTarget {
        .point(PointSpec(x: x, y: y, unit: .grid1000))
    }

    private static func note(
        _ target: ActionTarget, _ style: AnnotationStyle, _ label: String,
        to end: ActionTarget? = nil, step: Int? = nil
    ) -> DesktopAction {
        .annotate(target: target, style: style, label: label, durationSeconds: nil,
                  toTarget: end, colorHex: nil, stepNumber: step, points: nil)
    }

    static let accepted: [(String, DesktopAction)] = [
        ("click 500 300", .click(target: point(500, 300), button: .left, clicks: 1)),
        ("click 500, 300 right x2", .click(target: point(500, 300), button: .right, clicks: 2)),
        ("click #12 x3", .click(target: .elementID(12), button: .left, clicks: 3)),
        ("click \"Sign in\"", .click(target: .query("Sign in"), button: .left, clicks: 1)),
        ("double 10 20", .doubleClick(target: point(10, 20))),
        ("double #3", .doubleClick(target: .elementID(3))),
        ("right 10 20", .rightClick(target: point(10, 20))),
        ("right #4", .rightClick(target: .elementID(4))),
        ("move 1 2", .move(target: point(1, 2))),
        ("drag 1 2 3 4", .drag(from: point(1, 2), to: point(3, 4))),
        ("hold mouse", .holdMouse(button: .left)),
        ("release mouse right", .releaseMouse(button: .right)),
        ("scroll 0 -360", .scroll(target: nil, deltaX: 0, deltaY: -360)),
        ("scroll 500 500 0 240", .scroll(target: point(500, 500), deltaX: 0, deltaY: 240)),
        ("type \"hello, \\\"Dan\\\"\"", .typeText(text: "hello, \"Dan\"", submit: false)),
        ("type \"say \"hi\" now\" +enter", .typeText(text: "say \"hi\" now", submit: true)),
        ("press Enter", .hotkey(keys: ["enter"])),
        ("press shift+command+w", .hotkey(keys: ["cmd", "shift", "w"])),
        ("open \"https://example.com/a?b=1&c=2\"", .openURL(url: "https://example.com/a?b=1&c=2")),
        ("open URL \"https://example.com/a?b=1&c=2\"", .openURL(url: "https://example.com/a?b=1&c=2")),
        ("open \"Google Chrome\"", .openApp(name: "Google Chrome")),
        ("open app \"Calculator\"", .openApp(name: "Calculator")),
        ("launch app \"TextEdit\"", .openApp(name: "TextEdit")),
        ("type \"hello\" + Enter", .typeText(text: "hello", submit: true)),
        ("type \"hello\" + return", .typeText(text: "hello", submit: true)),
        ("double-click #3", .doubleClick(target: .elementID(3))),
        ("right-click #4", .rightClick(target: .elementID(4))),
        ("wait 500", .wait(seconds: 0.5)),
        ("wait 1.5s", .wait(seconds: 1.5)),
        ("wait 250ms", .wait(seconds: 0.25)),
        ("zoom 100 200 300 400 \"tiny icons\"",
         .zoomInspect(box: Box2D(ymin: 200, xmin: 100, ymax: 400, xmax: 300, unit: .grid1000), reason: "tiny icons")),
        ("circle 5 6 \"here\"", note(point(5, 6), .circle, "here")),
        ("box 100 200 50 60 \"panel\"",
         note(.box(Box2D(ymin: 200, xmin: 100, ymax: 260, xmax: 150, unit: .grid1000)), .box, "panel")),
        ("arrow 1 2 3 4 \"up\"", note(point(1, 2), .arrow, "up", to: point(3, 4))),
        ("arrow 7 8 \"peak\"", note(point(7, 8), .arrow, "peak")),
        ("line 1 2 3 4 \"support\"", note(point(1, 2), .line, "support", to: point(3, 4))),
        ("step 2 30 40 \"then this\"", note(point(30, 40), .step, "then this", step: 2)),
        ("card 30 40 \"note\"", note(point(30, 40), .card, "note")),
        ("answer \"42\"", note(.point(StreamCommandParser.answerCardPoint), .card, "42")),
        ("clear", .clearAnnotations),
        ("say \"on it\"", .say(text: "on it")),
        ("ask \"Which file?\"", .askUser(question: "Which file?")),
        ("done \"Sent.\"", .done(summary: "Sent.")),
    ]

    @Test(arguments: accepted)
    func parses(line: String, expected: DesktopAction) {
        #expect(StreamCommandParser.parse(line: line) == expected)
    }

    @Test(arguments: [
        "", "I'll click the button now.", "click", "click 500", "click 500 1200", "click -1 5",
        "click 500 300 sideways", "click #0", "type hello", "type \"unterminated", "type \"ends\\\"",
        "press the button", "press cmd+", "press hyper+k", "open Safari", "open \"file:///etc/passwd\"",
        "open app \"file:///etc/passwd\"", "open app \"https://example.com\"", "open URL \"Calculator\"",
        "open \"javascript:alert(1)\"", "scroll down", "wait for it", "wait -1s", "wait s", "hold mouse middle",
        "zoom 300 300 100 100", "done all of it", "{\"action\":\"click\"}",
    ])
    func rejects(line: String) {
        #expect(StreamCommandParser.parse(line: line) == nil)
    }

    @Test func distinguishesBrokenInputFromProse() {
        #expect(StreamCommandParser.isMalformedCommand(line: "click 50O 300"))
        #expect(StreamCommandParser.isMalformedCommand(line: "type hello"))
        #expect(!StreamCommandParser.isMalformedCommand(line: "I'll do that."))
        #expect(!StreamCommandParser.isMalformedCommand(line: "circle somewhere"))
        #expect(!StreamCommandParser.isMalformedCommand(line: "click 1 2"))
    }

    @Test func accumulatorYieldsOnNewlineAcrossDeltas() {
        var lines = LineStreamAccumulator()
        #expect(lines.ingest("```\r\ncli").isEmpty)
        #expect(lines.ingest("ck 1 2\r") == [])
        #expect(lines.ingest("\n  `press tab`  \n\ndone") == ["click 1 2", "press tab"])
        #expect(lines.finish() == ["done"])
        #expect(lines.finish().isEmpty)
    }

    @Test func accumulatorDropsReasoningBlocks() {
        var lines = LineStreamAccumulator()
        #expect(lines.ingest("<think>\nclick 1 1\n").isEmpty)
        #expect(lines.ingest("</think>click 2 2\n<think>x</think>\n") == ["click 2 2"])
    }

    @Test func decoderHaltsAtBrokenOrTerminalCommand() {
        var broken = StreamCommandDecoder()
        #expect(broken.ingest("Sure.\nclick 1 2\nclick 9999 1\ntype \"secret\"\n") == [click(1, 2)])
        #expect(broken.isHalted)
        #expect(broken.ingest("press enter\n").isEmpty)
        #expect(broken.finish().isEmpty)

        var finished = StreamCommandDecoder()
        #expect(finished.ingest("done \"ok\"\nclick 1 2\n") == [.done(summary: "ok")])
    }

    @Test func streamingPromptIsCompactAndModeAware() {
        let act = PlannerPrompt.streamingSystemPrompt(interactionMode: .act)
        #expect(act.count < 2_000)
        #expect(act.contains("hold mouse") && act.contains("answer \"text\""))
        #expect(PlannerPrompt.streamingSystemPrompt(interactionMode: .guide).contains("MODE GUIDE"))
    }
}

// MARK: - Fast Router

@Suite("SkydiveFastRouting")
struct SkydiveFastRoutingTests {
    private func match(_ goal: String) -> DesktopAction? {
        FastCommandRouter.match(goal: goal, interactionMode: .act, appExists: { _ in true })
    }

    @Test(arguments: [
        ("open browser", "Safari"), ("open files", "Finder"), ("open settings", "System Settings"),
        ("launch chrome", "Google Chrome"), ("open VS Code", "Visual Studio Code"),
        ("open vscode", "Visual Studio Code"), ("switch to t3", "T3 Code"), ("open t3 code", "T3 Code"),
        ("open notes", "Notes"), ("open terminal", "Terminal"), ("open notepad", "TextEdit"),
    ])
    func resolvesAliases(goal: String, app: String) {
        #expect(match(goal) == .openApp(name: app))
    }

    @Test func aliasFallsBackToTheSpokenNameWhenTheTargetIsMissing() {
        let action = FastCommandRouter.match(goal: "open terminal", interactionMode: .act) { $0 == "terminal" }
        #expect(action == .openApp(name: "terminal"))
        #expect(FastCommandRouter.match(goal: "open browser", interactionMode: .act) { _ in false } == nil)
    }

    @Test(arguments: [
        ("back", "cmd+["), ("go forward", "cmd+]"), ("refresh", "cmd+r"), ("open a new tab", "cmd+t"),
        ("next tab", "ctrl+tab"), ("previous tab", "ctrl+shift+tab"), ("reopen tab", "cmd+shift+t"),
        ("find", "cmd+f"), ("address bar", "cmd+l"), ("zoom in", "cmd+="), ("zoom out", "cmd+-"),
        ("reset zoom", "cmd+0"), ("Save.", "cmd+s"), ("new window", "cmd+n"), ("cut", "cmd+x"),
        ("scroll to top", "cmd+up"), ("scroll to bottom", "cmd+down"),
    ])
    func runsNavigationInstantly(goal: String, chord: String) {
        #expect(match(goal) == .hotkey(keys: chord.split(separator: "+").map(String.init)))
    }

    @Test(arguments: ["clear", "clear screen", "clear drawings"])
    func clearsDrawings(goal: String) {
        #expect(match(goal) == .clearAnnotations)
    }

    @Test func opensURLs() {
        #expect(match("open github.com") == .openURL(url: "https://github.com"))
        #expect(match("Open https://example.com/s?a=1&b=2,3") == .openURL(url: "https://example.com/s?a=1&b=2,3"))
        #expect(match("go to www.example.museum.") == .openURL(url: "https://www.example.museum"))
        #expect(FastCommandRouter.match(goal: "open github.com", interactionMode: .guide) == nil)
    }

    @Test(arguments: [
        "open report.pdf", "open main.swift", "open ftp://example.com", "open https://bank.com@evil.io",
        "open github.com and star it",
    ])
    func refusesAmbiguousTargets(goal: String) {
        let action = FastCommandRouter.match(goal: goal, interactionMode: .act, appExists: { _ in false })
        #expect(action == nil)
    }

    private let field = WindowContextSnapshot(frontmostAppName: "Notes", focusedRole: "AXTextArea")

    private func contextual(
        _ goal: String, mode: InteractionMode = .act, window: WindowContextSnapshot? = nil,
        elements: [UIElementSummary] = []
    ) -> DesktopAction? {
        FastCommandRouter.matchContextual(goal: goal, interactionMode: mode,
                                          windowContext: window ?? field, elements: elements,
                                          appExists: { _ in false })
    }

    @Test func typesIntoTheFocusedField() {
        #expect(contextual("type Hello, World!") == .typeText(text: "Hello, World!", submit: false))
        #expect(contextual("write \"a note to self\"") == .typeText(text: "a note to self", submit: false))
        #expect(contextual("type hello", mode: .guide) == nil)
        #expect(contextual("type hello", window: WindowContextSnapshot()) == nil)
        let secure = WindowContextSnapshot(focusedRole: "AXTextField", isSecureTextFieldFocused: true)
        #expect(contextual("type hunter2", window: secure) == nil)
    }

    @Test(arguments: [
        "write a poem", "write me an email", "type hello in Slack", "type hello then press enter",
        "type hello, press enter", "write something", "write to Alex",
    ])
    func leavesComposingToTheModel(goal: String) {
        #expect(contextual(goal) == nil)
    }

    @Test func clicksAndHighlightsOnlyUniqueElements() {
        let elements = [element(1, "Send"), element(2, "Cancel"), element(3, "Reply"), element(4, "Reply")]
        let send = DesktopAction.click(target: .elementID(1), button: .left, clicks: 1)
        #expect(contextual("click Send", elements: elements) == send)
        #expect(contextual("press the Send button", elements: elements) == send)
        #expect(contextual("tap \"send\"", elements: elements) == send)
        #expect(contextual("click Reply", elements: elements) == nil)
        #expect(contextual("click Archive", elements: elements) == nil)
        #expect(contextual("click Send", mode: .guide, elements: elements) == nil)
        #expect(contextual("press tab", elements: [element(1, "Tab")]) == nil)

        let highlight = DesktopAction.annotate(target: .elementID(2), style: .circle, label: "Cancel",
                                               durationSeconds: nil)
        for goal in ["point to Cancel", "Where is the Cancel button?", "highlight cancel"] {
            #expect(contextual(goal, mode: .guide, elements: elements) == highlight)
        }
    }
}

// MARK: - SSE Streaming

@Suite("SkydiveSSE")
struct SkydiveSSETests {
    @Test func openAIStreamsSplitLinesAndSendsFastPayload() async throws {
        let mock = openAIClient(chunks: [
            openAIDelta("click 1"), openAIDelta("0 20\ntype \"hi\""),
            jsonLine(["choices": [["delta": ["reasoning_content": "click 9 9\n"]]]]),
            openAIDelta("\ndone \"ok\"", finish: "stop"), "data: [DONE]\n\n",
        ])
        let outcome = await drain(mock.client.streamNextStep(request: try await makeRequest()))
        #expect(outcome.error == nil && outcome.completed)
        #expect(outcome.actions == [click(10, 20), .typeText(text: "hi", submit: false), .done(summary: "ok")])

        let body = try SSERegistry.shared.body(for: mock.baseURL)
        #expect(body["stream"] as? Bool == true)
        #expect((body["thinking"] as? [String: String])?["type"] == "disabled")
        #expect(body["tools"] == nil)
        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect((messages.first?["content"] as? String)?.contains("commands only") == true)
    }

    @Test func ollamaStreamingDisablesThinking() async throws {
        let mock = openAIClient(chunks: [openAIDelta("clear\n", finish: "stop")],
                                provider: .ollama, model: "qwen3-vl:8b")
        let outcome = await drain(mock.client.streamNextStep(request: try await makeRequest()))
        #expect(outcome.actions == [.clearAnnotations])
        let body = try SSERegistry.shared.body(for: mock.baseURL)
        #expect(body["think"] as? Bool == false)
        #expect(body["reasoning_effort"] as? String == "none")
    }

    @Test func truncatedReplyDropsThePartialLastLine() async throws {
        let mock = openAIClient(chunks: [openAIDelta("click 1 2\nclick 500 3", finish: "length"),
                                         "data: [DONE]\n\n"])
        let outcome = await drain(mock.client.streamNextStep(request: try await makeRequest()))
        #expect(outcome.actions == [click(1, 2)])
        #expect(outcome.error == nil)
    }

    @Test func droppedConnectionThrowsAfterTheCompleteLines() async throws {
        let mock = openAIClient(chunks: [openAIDelta("click 1 2\nclick 500 3")])
        let outcome = await drain(mock.client.streamNextStep(request: try await makeRequest()))
        #expect(outcome.actions == [click(1, 2)])
        #expect(outcome.error != nil && !outcome.completed)
    }

    @Test func httpAndInStreamErrorsSurface() async throws {
        let denied = openAIClient(chunks: [#"{"error":{"message":"bad key"}}"#], status: 401)
        let request = try await makeRequest()
        let first = await drain(denied.client.streamNextStep(request: request))
        #expect(first.error?.localizedDescription.contains("HTTP 401") == true)

        let broken = openAIClient(chunks: [jsonLine(["error": ["message": "overloaded"]])])
        let second = await drain(broken.client.streamNextStep(request: request))
        #expect(second.error?.localizedDescription.contains("overloaded") == true)
    }

    @Test func anthropicStreamsTextDeltas() async throws {
        func delta(_ text: String) -> String {
            jsonLine(["type": "content_block_delta", "delta": ["type": "text_delta", "text": text]])
        }
        let chunks = [
            jsonLine(["type": "message_start", "message": ["model": "claude-test"]]),
            "event: content_block_delta\n" + delta("press cmd"),
            delta("+l\nwait 100"),
            jsonLine(["type": "message_delta", "delta": ["stop_reason": "end_turn"]]),
            jsonLine(["type": "message_stop"]),
        ]
        let baseURL = "https://" + SSERegistry.shared.register(SSEScript(status: 200, chunks: chunks))
        let client = AnthropicClient(baseURL: baseURL, model: "claude", apiKey: "mock",
                                     session: mockSession(), maxRetries: 0)
        let outcome = await drain(client.streamNextStep(request: try await makeRequest()))
        #expect(outcome.error == nil && outcome.completed)
        #expect(outcome.actions == [.hotkey(keys: ["cmd", "l"]), .wait(seconds: 0.1)])
        let body = try SSERegistry.shared.body(for: baseURL)
        #expect(body["stream"] as? Bool == true && body["tools"] == nil)
    }

    @Test func failsOverBeforeAnyActionAndAnnouncesIt() async throws {
        let primary = openAIClient(chunks: ["{}"], status: 500)
        let spare = openAIClient(chunks: [openAIDelta("clear\n", finish: "stop")])
        let client = FallbackVisionPlannerClient(primaryName: "primary", primary: primary.client,
                                                 fallbacks: [(.openai, "spare", spare.client)])
        let outcome = await drain(client.streamNextStep(request: try await makeRequest()))
        #expect(outcome.actions == [.clearAnnotations])
        #expect(outcome.notices.map(\.from) == ["primary"] && outcome.notices.map(\.to) == ["spare"])
        #expect(outcome.error == nil)
    }

    @Test func neverReplaysATurnThatAlreadyProducedActions() async throws {
        let primary = openAIClient(chunks: [openAIDelta("click 1 2\n")])
        let spare = openAIClient(chunks: [openAIDelta("click 1 2\n", finish: "stop")])
        let client = FallbackVisionPlannerClient(primaryName: "primary", primary: primary.client,
                                                 fallbacks: [(.openai, "spare", spare.client)])
        let outcome = await drain(client.streamNextStep(request: try await makeRequest()))
        #expect(outcome.actions == [click(1, 2)])
        #expect(outcome.notices.isEmpty && outcome.error != nil)
    }
}

// MARK: - Incremental Session

@Suite("SkydiveStreamingSession")
struct SkydiveStreamingSessionTests {
    @Test func executesEachActionBeforeTheStreamEnds() async throws {
        let driver = DryRunInputDriver()
        let planner = ScriptedStreamPlanner(driver: driver, turns: [
            .init(actions: [click(500, 500), .done(summary: "Streamed")], requiresExecutionBetweenActions: true),
            .init(actions: [.done(summary: "Streamed")]),
        ])
        let outcome = try await runSession(planner: planner, driver: driver)
        #expect(outcome.summary == "Streamed")
        #expect(await planner.sawIncrementalExecution)
        #expect(outcome.operations.count == 1)
        #expect(await planner.streamRequests.first?.useStreamingCommands == true)
        #expect(await planner.planRequests.isEmpty)
    }

    @Test func safetyGateStillStopsDestructiveStreamedInput() async throws {
        let driver = DryRunInputDriver()
        let planner = ScriptedStreamPlanner(driver: driver, turns: [
            .init(actions: [.hotkey(keys: ["cmd", "q"]), .done(summary: "no")]),
        ])
        await #expect(throws: AgentSessionError.self) { try await runSession(planner: planner, driver: driver) }
        #expect(await driver.recordedOperations.isEmpty)
    }

    @Test func emptyStreamFallsBackToToolCalls() async throws {
        let planner = ScriptedStreamPlanner(
            turns: [.init()],
            fallback: [ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Via tools"}"#)]
        )
        let outcome = try await runSession(planner: planner)
        #expect(outcome.summary == "Via tools")
        #expect(await planner.planRequests.map(\.useStreamingCommands) == [false])
    }

    @Test func disabledStreamingUsesToolCallsOnly() async throws {
        let planner = ScriptedStreamPlanner(
            turns: [],
            fallback: [ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Classic"}"#)]
        )
        let outcome = try await runSession(planner: planner) { $0.useStreamingCommands = false }
        #expect(outcome.summary == "Classic")
        #expect(await planner.streamRequests.isEmpty)
    }

    @Test func interruptedStreamReobservesWithoutReplaying() async throws {
        let driver = DryRunInputDriver()
        let planner = ScriptedStreamPlanner(driver: driver, turns: [
            .init(actions: [click(500, 500)], failsAfterActions: true),
            .init(actions: [.done(summary: "Recovered")]),
        ])
        let outcome = try await runSession(planner: planner, driver: driver)
        #expect(outcome.summary == "Recovered")
        #expect(outcome.operations.count == 1)
        #expect(await planner.planRequests.isEmpty)
        #expect(await planner.streamRequests.last?.history.contains { $0.contains("interrupted") } == true)
    }

    @Test func inputAfterOpeningAnAppWaitsForAFreshFrame() async throws {
        let driver = DryRunInputDriver()
        let planner = ScriptedStreamPlanner(driver: driver, turns: [
            .init(actions: [.openApp(name: "Safari"), .typeText(text: "too early", submit: false)]),
            .init(actions: [.done(summary: "Opened")]),
        ])
        let outcome = try await runSession(planner: planner, driver: driver)
        #expect(outcome.operations == ["openApp(Safari)"])
        #expect(await planner.streamRequests.last?.history.contains { $0.contains("Deferred type_text") } == true)
    }

    @Test func typingIntoAPasswordFieldReachedMidTurnNeedsConfirmation() async throws {
        let driver = DryRunInputDriver()
        let planner = ScriptedStreamPlanner(driver: driver, turns: [
            .init(actions: [click(500, 500), .typeText(text: "hunter2", submit: false)]),
        ])
        // Calls 1 and 2 are the step snapshot and the click pre-flight; focus is secure afterwards.
        let sequence = ContextSequence { call in
            call <= 2 ? WindowContextSnapshot() : WindowContextSnapshot(
                focusedRole: "AXSecureTextField", isSecureTextFieldFocused: true)
        }
        await #expect(throws: AgentSessionError.self) {
            try await runSession(planner: planner, driver: driver, context: { sequence.next() })
        }
        let operations = await driver.recordedOperations
        #expect(operations.count == 1 && operations.allSatisfy { $0.hasPrefix("click") })
    }

    @Test func nativeSSEDrivesTheSession() async throws {
        let mock = openAIClient(chunks: [openAIDelta("press cmd+l\ndone \"Focused\"\n", finish: "stop")],
                                later: [openAIDelta("done \"Focused\"\n", finish: "stop")])
        let outcome = try await runSession(planner: mock.client)
        #expect(outcome.summary == "Focused")
        #expect(outcome.operations == ["hotkey(cmd+l)"])
    }

    @Test func contextualFastPathNeedsNoModelCall() async throws {
        let planner = ScriptedStreamPlanner(turns: [])
        let elements = [element(1, "Inbox")]
        let outcome = try await runSession(goal: "click Inbox", planner: planner, context: {
            AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: elements)
        })
        #expect(outcome.summary.hasPrefix("Fast-path: click #1"))
        #expect(outcome.operations.count == 1)
        #expect(await planner.streamRequests.isEmpty)
        #expect(await planner.planRequests.isEmpty)
        #expect(outcome.events.contains { if case .completed = $0 { return true }; return false })
    }
}
