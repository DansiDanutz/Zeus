import Combine
import CoreGraphics
import Foundation
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop
import ZeusMCP
@testable import ZeusUI

// MARK: - Shared Helpers

private func makeTempDirectory(_ label: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("zeus-\(label)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private actor ParityScriptedPlanner: VisionPlannerClient {
    private(set) var callCount = 0
    private(set) var lastRequest: PlannerRequest?
    private let replies: [PlannerResponse]

    init(replies: [PlannerResponse]) {
        self.replies = replies
    }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        lastRequest = request
        let reply = replies[min(callCount, replies.count - 1)]
        callCount += 1
        return reply
    }

    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .deepseek, model: "mock", latencyMs: 1, message: "OK")
    }
}

private func parityReply(_ name: String, _ argumentsJSON: String) -> PlannerResponse {
    PlannerResponse(
        toolCalls: [ToolCallPayload(name: name, argumentsJSON: argumentsJSON)],
        assistantText: nil,
        modelUsed: "mock",
        latencyMs: 1
    )
}

private func parityDone(_ summary: String = "Done") -> PlannerResponse {
    let escaped = summary.replacingOccurrences(of: "\"", with: "\\\"")
    return parityReply("done", "{\"summary\":\"\(escaped)\"}")
}

private func parityConfig(maxSteps: Int = 6) -> ZeusConfig {
    var config = ZeusConfig()
    config.provider = .deepseek
    config.interactionMode = .act
    config.reviewMode = .never
    config.includeAccessibilityContext = false
    config.selfLearningEnabled = false
    config.speedProfile = .fastest
    config.useStreamingCommands = false
    config.maxSteps = maxSteps
    return config
}

private func gridPoint(_ x: Double, _ y: Double) -> ActionTarget {
    .point(PointSpec(x: x, y: y, unit: .grid1000))
}

// MARK: - Notes VFS

@Suite("NotesStore")
struct NotesStoreTests {
    @Test func normalizesAndRejectsUnsafePaths() {
        #expect(NotesStore.normalize("notes") == "notes.md")
        #expect(NotesStore.normalize("notes.md") == "notes.md")
        #expect(NotesStore.normalize("task1/notes") == "task1/notes.md")
        #expect(NotesStore.normalize("  preferences  ") == "preferences.md")
        #expect(NotesStore.normalize("a/b/c.md") == "a/b/c.md")

        for invalid in ["", "   ", "../notes.md", "/notes.md", "notes.md/", "a/b/c/d.md",
                        "my notes.md", "a\\b.md", "C:notes.md", "..", "a//b.md"] {
            #expect(NotesStore.normalize(invalid) == nil, "Expected \(invalid) to be rejected")
        }
    }

    @Test func writesReadsAppendsListsAndDeletes() throws {
        let root = try makeTempDirectory("notes")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = NotesStore(rootURL: root, maxBytesPerNote: 256)

        #expect(try store.write("notes.md", content: "hello") == "notes.md")
        #expect(store.read("notes.md") == "hello")
        #expect(store.read("missing.md") == nil)

        #expect(try store.write("task1/notes", content: "task") == "task1/notes.md")
        #expect(try store.append("task1/notes.md", text: "more") == "task1/notes.md")
        #expect(store.read("task1/notes.md") == "task\nmore")
        #expect(store.list() == ["notes.md", "task1/notes.md"])

        let prompt = store.renderForPrompt()
        #expect(prompt.contains("[ZEUS NOTES"))
        #expect(prompt.contains("--- notes.md ---"))
        #expect(prompt.contains("hello"))
        #expect(prompt.contains("task"))

        let clipped = store.renderForPrompt(maxNotes: 1, maxCharsPerNote: 3)
        #expect(clipped.contains("hel…"))
        #expect(!clipped.contains("task1/notes.md"))

        #expect(store.url(for: "../evil.md") == nil)
        try store.delete("task1/notes.md")
        #expect(store.list() == ["notes.md"])
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("task1").path))

        try store.delete("notes.md")
        #expect(store.list().isEmpty)
        #expect(store.renderForPrompt().isEmpty)

        #expect(throws: NotesStoreError.notFound("notes.md")) {
            try store.delete("notes.md")
        }
        #expect(throws: NotesStoreError.invalidPath("../x.md")) {
            try store.delete("../x.md")
        }
        #expect(throws: NotesStoreError.invalidPath("../evil.md")) {
            try store.write("../evil.md", content: "x")
        }
    }

    @Test func enforcesPerNoteByteCap() throws {
        let root = try makeTempDirectory("notes-cap")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = NotesStore(rootURL: root, maxBytesPerNote: 256)
        let oversized = String(repeating: "a", count: 300)

        #expect(throws: NotesStoreError.noteTooLarge(path: "notes.md", bytes: 300, limit: 256)) {
            try store.write("notes.md", content: oversized)
        }
        #expect(store.read("notes.md") == nil)
    }
}

// MARK: - Task Queue

@Suite("TaskQueueStore")
struct TaskQueueStoreTests {
    @Test func enforcesPriorityOrderAndTransitions() throws {
        let dir = try makeTempDirectory("tasks")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("tasks.json")
        let store = TaskQueueStore(fileURL: fileURL)

        #expect(store.load().isEmpty)
        #expect(store.renderForPrompt().isEmpty)
        #expect(throws: TaskQueueError.emptyTitle) {
            try store.add(title: "   ")
        }

        let t1 = try store.add(title: "Write report", priority: 1)
        let t2 = try store.add(title: "Fix bug", priority: 5)
        let t3 = try store.add(title: "Send email", priority: 3)

        #expect(store.list().map(\.title) == ["Fix bug", "Send email", "Write report"])
        #expect(store.find(t2.idPrefix)?.id == t2.id)
        #expect(store.find("nope") == nil)
        #expect(store.next()?.id == t2.id)

        let active = try store.activate(t2.idPrefix)
        #expect(active.status == .active)
        #expect(store.next()?.id == t3.id)

        let completed = try store.complete(t3.idPrefix)
        #expect(completed.status == .done)
        #expect(store.next()?.id == t1.id)

        let reprioritized = try store.setPriority(t1.idPrefix, priority: 10)
        #expect(reprioritized.priority == 10)
        #expect(store.list().first?.id == t1.id)

        let prompt = store.renderForPrompt()
        #expect(prompt.contains("[ZEUS TASK QUEUE"))
        #expect(prompt.contains("Fix bug"))
        #expect(prompt.contains("Write report"))
        #expect(!prompt.contains("Send email"))

        try store.remove(t2.idPrefix)
        #expect(store.load().count == 2)
        #expect(TaskQueueStore(fileURL: fileURL).load().count == 2)

        #expect(throws: TaskQueueError.notFound("deadbeef")) {
            try store.activate("deadbeef")
        }
        #expect(throws: TaskQueueError.notFound("deadbeef")) {
            try store.complete("deadbeef")
        }
        #expect(throws: TaskQueueError.notFound("deadbeef")) {
            try store.remove("deadbeef")
        }

        try store.complete(t1.idPrefix)
        #expect(store.renderForPrompt().isEmpty)
    }
}

// MARK: - History

@Suite("HistoryStore")
struct HistoryStoreTests {
    @Test func queriesRecentAndSearchAcrossTranscripts() throws {
        let dir = try makeTempDirectory("history")
        defer { try? FileManager.default.removeItem(at: dir) }
        let sessions = dir.appendingPathComponent("sessions", isDirectory: true)

        let first = SessionTranscript(
            sessionID: "s1",
            goal: "Edit budget spreadsheet",
            provider: .deepseek,
            model: "mock",
            interactionMode: .act,
            reviewMode: .safe,
            outcome: "completed",
            finalSummary: "Updated Q3 cells",
            steps: [TranscriptStep(step: 1, actionSummary: "click 500 300", risk: "low", verdict: "executed")]
        )
        let firstURL = try first.save(to: sessions)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-120)],
            ofItemAtPath: firstURL.path
        )

        let second = SessionTranscript(
            sessionID: "s2",
            goal: "Open Mail",
            provider: .openai,
            model: "mock",
            interactionMode: .act,
            reviewMode: .safe,
            outcome: "completed",
            finalSummary: "Mail opened",
            steps: [TranscriptStep(step: 1, actionSummary: "type hello", risk: "low", verdict: "executed")]
        )
        try second.save(to: sessions)

        let store = HistoryStore(directory: sessions)
        #expect(store.totalSessions() == 2)
        #expect(store.recent().map(\.id) == ["s2", "s1"])
        #expect(store.recent(limit: 1).map(\.id) == ["s2"])

        #expect(store.search("budget").map(\.id) == ["s1"])
        #expect(store.search("q3").map(\.id) == ["s1"])
        #expect(store.search("click").map(\.id) == ["s1"])
        #expect(store.search("hello").map(\.id) == ["s2"])
        #expect(store.search("nothing-matches").isEmpty)
        #expect(store.search("", limit: 1).map(\.id) == ["s2"])

        let loaded = try store.transcript(sessionID: "s1")
        #expect(loaded.goal == "Edit budget spreadsheet")
        #expect(loaded.steps.count == 1)
        #expect(throws: (any Error).self) {
            _ = try store.transcript(sessionID: "missing")
        }
    }
}

// MARK: - Shortcut Conflicts

@Suite("ShortcutConflictChecker")
struct ShortcutConflictTests {
    @Test func normalizesAndMapsKeyCodes() {
        #expect(ShortcutConflictChecker.normalizeShortcut("Shift+Cmd+K") == "cmd+shift+k")
        #expect(ShortcutConflictChecker.normalizeShortcut("alt + command + space") == "cmd+opt+space")
        #expect(ShortcutConflictChecker.normalizeShortcut("control+option+command+shift+x") == "cmd+ctrl+opt+shift+x")
        #expect(ShortcutConflictChecker.normalizeShortcut("esc") == "escape")
        #expect(ShortcutConflictChecker.normalizeKeyName("backspace") == "delete")
        #expect(ShortcutConflictChecker.normalizeShortcut("  ") == "")

        #expect(ShortcutConflictChecker.shortcutString(keyCode: 49, modifierMask: 0) == "space")
        #expect(ShortcutConflictChecker.shortcutString(keyCode: 49, modifierMask: (1 << 20) | (1 << 17)) == "cmd+shift+space")
        #expect(ShortcutConflictChecker.shortcutString(keyCode: 36, modifierMask: 0) == "return")
        #expect(ShortcutConflictChecker.shortcutString(keyCode: 9999, modifierMask: 0) == nil)
    }

    @Test func parsesSymbolicHotkeysAndFindsConflicts() {
        let raw: [String: Any] = [
            "64": ["enabled": 1, "value": ["parameters": [0, 49, (1 << 20)]]],
            "60": ["enabled": 1, "value": ["parameters": [0, 49, (1 << 20) | (1 << 17)]]],
            "32": ["enabled": 0, "value": ["parameters": [0, 49, (1 << 20)]]],
            "999": ["enabled": 1, "value": ["parameters": [0, 9999, (1 << 20)]]],
            "bad": ["enabled": 1],
        ]
        let shortcuts = ShortcutConflictChecker.parseSymbolicHotKeys(raw)
        #expect(shortcuts.count == 2)
        let spotlight = shortcuts.first { $0.symbolID == 64 }
        #expect(spotlight?.name == "Spotlight search")
        #expect(spotlight?.shortcut == "cmd+space")
        let inputSource = shortcuts.first { $0.symbolID == 60 }
        #expect(inputSource?.shortcut == "cmd+shift+space")
        #expect(inputSource?.name == "Select the previous input source")

        let conflicts = ShortcutConflictChecker.conflicts(
            voiceHotkey: "Command+Space",
            commandHotkey: "option+space",
            systemShortcuts: shortcuts
        )
        #expect(conflicts.count == 1)
        #expect(conflicts.first?.zeusAction == "Voice")
        #expect(conflicts.first?.systemOwner == "Spotlight search")
        #expect(conflicts.first?.symbolID == 64)
        #expect(conflicts.first?.shortcut == "cmd+space")
        #expect(conflicts.first?.message.contains("Spotlight search") == true)

        let clear = ShortcutConflictChecker.conflicts(
            voiceHotkey: "cmd+k",
            commandHotkey: "alt+k",
            systemShortcuts: shortcuts
        )
        #expect(clear.isEmpty)
    }
}

// MARK: - Permission Compatibility

@Suite("PermissionStatusCompatibility")
struct PermissionStatusCompatibilityTests {
    @Test func decodesLegacyPayloadsAndRoundTripsFullDiskAccess() throws {
        let legacy = #"{"screenRecording":"granted","accessibility":"denied","microphone":"notDetermined","macOSVersion":"15.4","isMacOS27OrLater":false}"#
        let decoded = try JSONDecoder().decode(PermissionStatus.self, from: Data(legacy.utf8))
        #expect(decoded.screenRecording == .granted)
        #expect(decoded.accessibility == .denied)
        #expect(decoded.fullDiskAccess == .notDetermined)
        #expect(decoded.fullDiskAccessSettingsLabel == "System Settings → Privacy & Security → Full Disk Access")
        #expect(decoded.accessibilitySettingsLabel == "System Settings → Privacy & Security → Accessibility")

        let modern = PermissionStatus(
            screenRecording: .granted,
            accessibility: .granted,
            microphone: .denied,
            fullDiskAccess: .granted,
            macOSVersion: "27.0",
            isMacOS27OrLater: true
        )
        let roundTripped = try JSONDecoder().decode(PermissionStatus.self, from: try JSONEncoder().encode(modern))
        #expect(roundTripped == modern)
        #expect(roundTripped.fullDiskAccess == .granted)
        #expect(roundTripped.accessibilitySettingsLabel.contains("System & App Protection Override"))
    }
}

// MARK: - Streaming Parser Parity Verbs

@Suite("StreamCommandParserParityVerbs")
struct StreamCommandParserParityVerbTests {
    static let accepted: [(String, DesktopAction)] = [
        ("move 100 200 fast", .move(target: gridPoint(100, 200))),
        ("move 100 200 1200", .move(target: gridPoint(100, 200))),
        ("move 100 200 deliberate", .move(target: gridPoint(100, 200))),
        ("confirm 1500", .confirmPause(target: nil, milliseconds: 1500)),
        ("confirm 1500 500 300", .confirmPause(target: gridPoint(500, 300), milliseconds: 1500)),
        ("spotlight \"calculator\"", .spotlight(query: "calculator")),
        ("spotlight calculator mode", .spotlight(query: "calculator mode")),
        ("paste \"hello\"", .paste(text: "hello")),
        ("paste hello world", .paste(text: "hello world")),
        ("space_left", .hotkey(keys: ["ctrl", "left"])),
        ("space_right", .hotkey(keys: ["ctrl", "right"])),
        ("screenshot", .inspect(reason: "screenshot")),
        ("hangup", .hangup),
        ("release", .releaseAll),
        ("release keys", .releaseAll),
        ("release mouse right", .releaseMouse(button: .right)),
        ("sleep 250", .wait(seconds: 0.25)),
        ("scroll -240", .scroll(target: nil, deltaX: 0, deltaY: -240)),
        ("launch \"Safari\"", .openApp(name: "Safari")),
        ("hotkey cmd+shift+k", .hotkey(keys: ["cmd", "shift", "k"])),
    ]

    @Test(arguments: accepted)
    func parses(line: String, expected: DesktopAction) {
        #expect(StreamCommandParser.parse(line: line) == expected)
    }

    @Test(arguments: [
        "move 100", "move 100 200 warp", "move 100 200 0", "move 100 200 -5",
        "confirm 50", "confirm 1500 500", "confirm 40000", "spotlight", "spotlight \"a\" extra",
        "paste", "space_left now", "space_right now", "screenshot extra", "hangup now",
    ])
    func rejects(line: String) {
        #expect(StreamCommandParser.parse(line: line) == nil)
        #expect(StreamCommandParser.isMalformedCommand(line: line))
    }

    @Test func plainProseIsNotMalformed() {
        #expect(!StreamCommandParser.isMalformedCommand(line: "I will hang up soon."))
    }
}

// MARK: - Fast Routing Parity Phrases

@Suite("FastCommandRouterParity")
struct FastCommandRouterParityTests {
    private func match(_ goal: String, mode: InteractionMode = .act) -> DesktopAction? {
        FastCommandRouter.match(goal: goal, interactionMode: mode, appExists: { _ in false })
    }

    @Test func routesSpotlightQueries() {
        #expect(match("spotlight calculator") == .spotlight(query: "calculator"))
        #expect(match("Spotlight \"terminal\"") == .spotlight(query: "terminal"))
        #expect(match("search spotlight for Weather") == .spotlight(query: "Weather"))
        #expect(match("spotlight calculator", mode: .guide) == nil)
    }

    @Test(arguments: [
        ("next desktop", ["ctrl", "right"]),
        ("next space", ["ctrl", "right"]),
        ("space right", ["ctrl", "right"]),
        ("previous desktop", ["ctrl", "left"]),
        ("prev desktop", ["ctrl", "left"]),
        ("previous space", ["ctrl", "left"]),
        ("space left", ["ctrl", "left"]),
    ])
    func switchesSpacesInstantly(goal: String, keys: [String]) {
        #expect(match(goal) == .hotkey(keys: keys))
    }

    @Test func routesScreenshotHangupAndRelease() {
        #expect(match("screenshot") == .inspect(reason: "screenshot"))
        #expect(match("take a screenshot") == .inspect(reason: "screenshot"))
        #expect(match("hang up") == .hangup)
        #expect(match("Hang up.") == .hangup)
        #expect(match("end voice") == .hangup)
        #expect(match("release all") == .releaseAll)
        #expect(match("release keys") == .releaseAll)
    }
}

// MARK: - ActionParser Parity Verbs

@Suite("ActionParserParityVerbs")
struct ActionParserParityVerbTests {
    private func parse(_ name: String, _ json: String) throws -> [DesktopAction] {
        try ActionParser.parse(
            toolCalls: [ToolCallPayload(name: name, argumentsJSON: json)],
            assistantText: nil
        ).actions
    }

    @Test func parsesSpotlightPasteAndOpenURL() throws {
        #expect(try parse("spotlight", #"{"query":"calculator"}"#) == [.spotlight(query: "calculator")])
        #expect(try parse("spotlight_search", #"{"text":"  weather  "}"#) == [.spotlight(query: "weather")])
        #expect(try parse("paste", #"{"text":"hello world"}"#) == [.paste(text: "hello world")])
        #expect(try parse("paste_text", #"{"text":"abc"}"#) == [.paste(text: "abc")])
        #expect(try parse("open_url", #"{"url":"https://example.com/a"}"#) == [.openURL(url: "https://example.com/a")])
        #expect(try parse("navigate", #"{"value":"http://localhost:8080"}"#) == [.openURL(url: "http://localhost:8080")])

        #expect(throws: (any Error).self) { _ = try parse("spotlight", "{}") }
        #expect(throws: (any Error).self) { _ = try parse("paste", "{}") }
        #expect(throws: (any Error).self) { _ = try parse("open_url", #"{"url":"file:///etc/passwd"}"#) }
    }

    @Test func parsesDesktopReleaseScreenshotAndHangup() throws {
        #expect(try parse("space_left", "{}") == [.hotkey(keys: ["ctrl", "left"])])
        #expect(try parse("previous_desktop", "{}") == [.hotkey(keys: ["ctrl", "left"])])
        #expect(try parse("space_right", "{}") == [.hotkey(keys: ["ctrl", "right"])])
        #expect(try parse("next_desktop", "{}") == [.hotkey(keys: ["ctrl", "right"])])
        #expect(try parse("release", "{}") == [.releaseAll])
        #expect(try parse("release_all", "{}") == [.releaseAll])
        #expect(try parse("screenshot", "{}") == [.inspect(reason: "screenshot")])
        #expect(try parse("hangup", "{}") == [.hangup])
        #expect(try parse("hang_up", "{}") == [.hangup])
    }

    @Test func parsesConfirmWithBoundsAndTarget() throws {
        #expect(try parse("confirm", #"{"milliseconds":500,"target":{"x":500,"y":300}}"#)
            == [.confirmPause(target: .point(PointSpec(x: 500, y: 300)), milliseconds: 500)])
        #expect(try parse("confirm", "{}") == [.confirmPause(target: nil, milliseconds: 1_000)])
        #expect(try parse("confirm_pause", #"{"ms":50}"#) == [.confirmPause(target: nil, milliseconds: 100)])
        #expect(try parse("review", #"{"duration_ms":99999}"#) == [.confirmPause(target: nil, milliseconds: 30_000)])
    }
}

// MARK: - Agent Session Parity

@Suite("AgentSessionParityFeatures")
struct AgentSessionParityFeatureTests {
    private func makeSession(
        tempDir: URL,
        replies: [PlannerResponse],
        driver: DryRunInputDriver,
        notesStore: NotesStore? = nil,
        taskQueueStore: TaskQueueStore? = nil,
        config: ZeusConfig = parityConfig()
    ) -> (AgentSession, ParityScriptedPlanner) {
        let planner = ParityScriptedPlanner(replies: replies)
        let session = AgentSession(
            goal: "Parity feature test",
            config: config,
            planner: planner,
            capturer: SyntheticScreenCapture(),
            inputDriver: driver,
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl")),
            // Not the real desktop: apps opened by the dry-run driver never appear there.
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            sessionsDirectory: tempDir.appendingPathComponent("sessions"),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json")),
            notesStore: notesStore,
            taskQueueStore: taskQueueStore,
            screenLockChecker: { false }
        )
        return (session, planner)
    }

    @Test("confirm MILLISECONDS X,Y auto-continues after the timeout and reports the review target")
    func confirmTimeoutContinues() async throws {
        let tempDir = try makeTempDirectory("confirm-timeout")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let driver = DryRunInputDriver()
        let replies = [
            parityReply("confirm", #"{"milliseconds":100,"target":{"x":500,"y":300}}"#),
            parityDone("Reviewed and continued"),
        ]
        let (session, planner) = makeSession(tempDir: tempDir, replies: replies, driver: driver)

        let runTask = Task { await session.run() }
        var events: [SessionEvent] = []
        for await event in session.events { events.append(event) }
        let result = await runTask.value

        guard case let .success(summary) = result else {
            Issue.record("Expected confirm timeout to continue, got \(result)")
            return
        }
        #expect(summary == "Reviewed and continued")
        #expect(await planner.callCount == 2)

        let review = events.compactMap { event -> (step: Int, x: Double?, y: Double?, ms: Int)? in
            if case let .confirmReview(step, x, y, ms) = event { return (step, x, y, ms) }
            return nil
        }.first
        #expect(review?.step == 1)
        #expect(review?.ms == 100)
        #expect(review?.x != nil)
        #expect(review?.y != nil)
    }

    @Test("deny during a confirm pause cancels the turn before the next planner step")
    func confirmDenyCancelsTurn() async throws {
        let tempDir = try makeTempDirectory("confirm-deny")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let driver = DryRunInputDriver()
        let replies = [
            parityReply("confirm", #"{"milliseconds":5000}"#),
            parityDone("Should not run"),
        ]
        let (session, planner) = makeSession(tempDir: tempDir, replies: replies, driver: driver)

        let runTask = Task { await session.run() }
        for await event in session.events {
            if case .confirmReview = event {
                await session.resolveConfirmation(.deny)
            }
        }
        let result = await runTask.value

        guard case let .failure(error) = result else {
            Issue.record("Expected denial to stop the turn, got \(result)")
            return
        }
        #expect(error.localizedDescription.contains("Review cancelled by user"))
        #expect(await planner.callCount == 1)
        #expect(await driver.recordedOperations.isEmpty)
    }

    @Test("spotlight, paste, and hangup verbs dispatch to the driver and emit hangupRequested")
    func spotlightPasteHangupDispatch() async throws {
        let tempDir = try makeTempDirectory("dispatch")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let driver = DryRunInputDriver()
        let replies = [
            parityReply("spotlight", #"{"query":"calculator"}"#),
            parityReply("paste", #"{"text":"hello world"}"#),
            parityReply("hangup", "{}"),
            parityDone("All dispatched"),
        ]
        let (session, planner) = makeSession(tempDir: tempDir, replies: replies, driver: driver)

        let runTask = Task { await session.run() }
        var events: [SessionEvent] = []
        for await event in session.events { events.append(event) }
        let result = await runTask.value

        guard case let .success(summary) = result else {
            Issue.record("Expected dispatch session to succeed, got \(result)")
            return
        }
        #expect(summary == "All dispatched")
        #expect(await planner.callCount == 4)
        let operations = await driver.recordedOperations
        #expect(operations.contains("spotlight(calculator)"))
        #expect(operations.contains("paste(hello world)"))
        #expect(events.contains { if case .hangupRequested = $0 { return true }; return false })
    }

    @Test("notes and priority tasks are injected into the planner memory section")
    func notesAndTasksInjectedIntoPlanner() async throws {
        let tempDir = try makeTempDirectory("prompt-memory")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let notes = NotesStore(rootURL: tempDir.appendingPathComponent("notes", isDirectory: true))
        try notes.write("notes.md", content: "Remember the milk")
        let tasks = TaskQueueStore(fileURL: tempDir.appendingPathComponent("tasks.json"))
        let task = try tasks.add(title: "Book flight", priority: 7)

        let driver = DryRunInputDriver()
        let (session, planner) = makeSession(
            tempDir: tempDir,
            replies: [parityDone("Memory seen")],
            driver: driver,
            notesStore: notes,
            taskQueueStore: tasks
        )
        _ = await session.run()

        let memory = await planner.lastRequest?.learnedMemorySection ?? ""
        #expect(memory.contains("[ZEUS NOTES"))
        #expect(memory.contains("Remember the milk"))
        #expect(memory.contains("[ZEUS TASK QUEUE"))
        #expect(memory.contains("Book flight"))
        #expect(memory.contains(task.idPrefix))
    }
}

// MARK: - AppController Review Lifecycle

@Suite("AppControllerReviewLifecycle")
struct AppControllerReviewLifecycleTests {
    @Test @MainActor func pauseBeforeTheFirstEventStaysVisible() throws {
        let tempDir = try makeTempDirectory("controller-early-pause")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let controller = AppController(
            configStore: ConfigStore(configURL: tempDir.appendingPathComponent("config.json")),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json"))
        )
        controller.handle(event: .paused(reason: "Paused — manual mouse/keyboard takeover"))
        controller.handle(event: .started(sessionID: "s", goal: "g", mode: .act))
        #expect(controller.liveActionVerb == "Paused")
        #expect(controller.statusLabel == "Paused")

        controller.handle(event: .resumed)
        #expect(controller.liveActionVerb == "Resuming…")
    }

    @Test(.timeLimit(.minutes(1))) @MainActor func reviewClearsOnTimeoutApprovalAndFailure() async throws {
        let tempDir = try makeTempDirectory("controller-review")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let controller = AppController(
            configStore: ConfigStore(configURL: tempDir.appendingPathComponent("config.json")),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json"))
        )

        controller.handle(event: .confirmReview(step: 1, logicalX: 720, logicalY: 270, milliseconds: 80))
        #expect(controller.pendingReview?.step == 1)
        #expect(controller.statusLabel == "Review")
        // Observe the controller's actual timeout, including its grace period.
        for await review in controller.$pendingReview.values {
            if review == nil { break }
        }
        #expect(controller.pendingReview == nil)

        controller.handle(event: .confirmReview(step: 2, logicalX: nil, logicalY: nil, milliseconds: 5000))
        controller.approveConfirmation(sessionWide: false, fromUserClick: false)
        #expect(controller.pendingReview == nil)

        controller.handle(event: .confirmReview(step: 3, logicalX: nil, logicalY: nil, milliseconds: 5000))
        controller.denyConfirmation()
        #expect(controller.pendingReview == nil)

        controller.handle(event: .confirmReview(step: 4, logicalX: nil, logicalY: nil, milliseconds: 5000))
        controller.handle(event: .failed(error: "boom"))
        #expect(controller.pendingReview == nil)
        #expect(controller.statusLabel == "Error")
    }
}

// MARK: - MCP Notes / Tasks / History Tools

@Suite("MCPParityTools")
struct MCPParityToolTests {
    private func decodeJSON(_ text: String?) -> [String: Any]? {
        guard let text, let data = text.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private func decodeToolPayload(_ rpcText: String?) -> [String: Any]? {
        guard let rpc = decodeJSON(rpcText),
              let result = rpc["result"] as? [String: Any],
              let content = result["content"] as? [[String: Any]],
              let firstText = content.first?["text"] as? String else {
            return nil
        }
        return decodeJSON(firstText)
    }

    private func call(
        _ server: MCPServer,
        id: Int,
        tool: String,
        arguments: [String: Any]
    ) async -> [String: Any]? {
        let request: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "method": "tools/call",
            "params": ["name": tool, "arguments": arguments],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: request) else { return nil }
        let response = await server.handleLine(String(decoding: data, as: UTF8.self))
        return decodeToolPayload(response)
    }

    @Test func notesTasksAndHistoryToolsOperateOnInjectedStores() async throws {
        let tempDir = try makeTempDirectory("mcp-parity")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let notes = NotesStore(rootURL: tempDir.appendingPathComponent("notes", isDirectory: true))
        let tasks = TaskQueueStore(fileURL: tempDir.appendingPathComponent("tasks.json"))
        let sessions = tempDir.appendingPathComponent("sessions", isDirectory: true)
        let transcript = SessionTranscript(
            sessionID: "mcp-sess-1",
            goal: "Check MCP history",
            provider: .deepseek,
            model: "mock",
            interactionMode: .act,
            reviewMode: .safe,
            outcome: "completed",
            finalSummary: "History visible",
            steps: [TranscriptStep(step: 1, actionSummary: "click 500 300", risk: "low", verdict: "executed")]
        )
        try transcript.save(to: sessions)

        let server = MCPServer(
            configStore: ConfigStore(configURL: tempDir.appendingPathComponent("config.json")),
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl")),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json")),
            dryRunByDefault: true,
            notesStore: notes,
            taskQueueStore: tasks,
            historyStore: HistoryStore(directory: sessions)
        )
        _ = await server.handleLine(#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{}}"#)

        // Notes CRUD
        let emptyList = await call(server, id: 1, tool: "zeus_notes", arguments: ["action": "list"])
        #expect((emptyList?["notes"] as? [String])?.isEmpty == true)

        let written = await call(server, id: 2, tool: "zeus_notes", arguments: [
            "action": "write", "path": "notes.md", "content": "hello",
        ])
        #expect(written?["ok"] as? Bool == true)
        #expect(written?["path"] as? String == "notes.md")

        let appended = await call(server, id: 3, tool: "zeus_notes", arguments: [
            "action": "append", "path": "notes.md", "content": "world",
        ])
        #expect(appended?["ok"] as? Bool == true)

        let read = await call(server, id: 4, tool: "zeus_notes", arguments: ["action": "read", "path": "notes.md"])
        #expect(read?["content"] as? String == "hello\nworld")

        let listed = await call(server, id: 5, tool: "zeus_notes", arguments: ["action": "list"])
        #expect(listed?["notes"] as? [String] == ["notes.md"])

        let deleted = await call(server, id: 6, tool: "zeus_notes", arguments: ["action": "delete", "path": "notes.md"])
        #expect(deleted?["ok"] as? Bool == true)

        // Tasks CRUD
        let added = await call(server, id: 7, tool: "zeus_tasks", arguments: [
            "action": "add", "title": "Ship release", "priority": 5,
        ])
        let addedTask = added?["task"] as? [String: Any]
        let addedID = addedTask?["id"] as? String ?? ""
        #expect(addedTask?["status"] as? String == "queued")
        #expect(addedTask?["priority"] as? Int == 5)

        let next = await call(server, id: 8, tool: "zeus_tasks", arguments: ["action": "next"])
        #expect((next?["task"] as? [String: Any])?["title"] as? String == "Ship release")

        let completed = await call(server, id: 9, tool: "zeus_tasks", arguments: [
            "action": "complete", "id": addedID,
        ])
        #expect((completed?["task"] as? [String: Any])?["status"] as? String == "done")

        let emptyNext = await call(server, id: 10, tool: "zeus_tasks", arguments: ["action": "next"])
        #expect(emptyNext?["task"] is NSNull)

        let taskList = await call(server, id: 11, tool: "zeus_tasks", arguments: ["action": "list"])
        #expect((taskList?["tasks"] as? [[String: Any]])?.count == 1)

        // History recent + search
        let recent = await call(server, id: 12, tool: "zeus_history", arguments: ["action": "recent"])
        let recentSessions = recent?["sessions"] as? [[String: Any]] ?? []
        #expect(recentSessions.count == 1)
        #expect(recentSessions.first?["goal"] as? String == "Check MCP history")
        #expect(recentSessions.first?["steps"] as? Int == 1)

        let search = await call(server, id: 13, tool: "zeus_history", arguments: [
            "action": "search", "query": "click",
        ])
        #expect((search?["sessions"] as? [[String: Any]])?.count == 1)

        let miss = await call(server, id: 14, tool: "zeus_history", arguments: [
            "action": "search", "query": "nothing-matches",
        ])
        #expect((miss?["sessions"] as? [[String: Any]])?.isEmpty == true)
    }
}
