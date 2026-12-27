import CoreGraphics
import Foundation
import SQLite3
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop
@testable import ZeusMCP
@testable import ZeusVoice

/// Faults found while checking the 2.7.32 audit's own changes.
@Suite("Audit follow-up")
struct AuditFollowUpTests {
    @Test("A slow viewer gets no partial video frames until the next full one")
    func videoGapWaitsForKeyframe() {
        var flow = RemoteVideoFlow()
        #expect(flow.admit(isKeyframe: true) == .send)
        #expect(flow.admit(isKeyframe: false) == .send)
        #expect(flow.admit(isKeyframe: false) == .drop(requestKeyframe: false))
        flow.finish()
        flow.finish()
        // Caught up: ask once, and keep leaving out frames that build on the missing one.
        #expect(flow.admit(isKeyframe: false) == .drop(requestKeyframe: true))
        #expect(flow.admit(isKeyframe: false) == .drop(requestKeyframe: false))
        #expect(flow.admit(isKeyframe: true) == .send)
        #expect(flow.admit(isKeyframe: false) == .send)
    }

    @Test("A stalled viewer does not pile up full frames")
    func videoKeyframesAreLimited() {
        var flow = RemoteVideoFlow()
        for _ in 0..<3 { #expect(flow.admit(isKeyframe: true) == .send) }
        #expect(flow.admit(isKeyframe: true) == .drop(requestKeyframe: false))
        flow.finish()
        #expect(flow.admit(isKeyframe: true) == .send)
    }

    @Test("Every shortcut Settings accepts is recognised, and one that cannot be read counts as the default")
    func reservedShortcuts() {
        let custom = TakeoverGuard.reservedShortcuts(voice: "f5", command: "cmd+shift+1")
        #expect(TakeoverGuard.isReservedShortcut(keyCode: 96, flags: [], shortcuts: custom))
        #expect(TakeoverGuard.isReservedShortcut(keyCode: 18, flags: [.maskCommand, .maskShift], shortcuts: custom))
        #expect(!TakeoverGuard.isReservedShortcut(keyCode: 49, flags: .maskControl, shortcuts: custom))
        let broken = TakeoverGuard.reservedShortcuts(voice: "nonsense", command: "cmd+k")
        #expect(TakeoverGuard.isReservedShortcut(keyCode: 49, flags: .maskControl, shortcuts: broken))
    }

    @MainActor
    @Test("A shortcut changed in Settings stops counting as a takeover at once")
    func changedShortcutCounts() {
        let takeover = TakeoverGuard()
        var takeovers = 0
        var shortcuts = TakeoverGuard.defaultReservedShortcuts
        takeover.reservedShortcuts = { shortcuts }
        takeover.onHumanTakeover = { takeovers += 1 }
        takeover.setAgentActive(true)
        takeover.handlePhysicalEvent(type: .keyDown, keyCode: 96, location: .zero, flags: [])
        #expect(takeovers == 1)
        shortcuts = TakeoverGuard.reservedShortcuts(voice: "f5", command: "")
        takeover.handlePhysicalEvent(type: .keyDown, keyCode: 96, location: .zero, flags: [])
        #expect(takeovers == 1)
    }

    @Test("Over MCP, a destructive name decides even when the control under the pointer reads differently")
    func mcpUsesRiskierLabel() {
        let click = DesktopAction.click(target: .point(PointSpec(x: 10, y: 10)), button: .left, clicks: 1)
        let context = WindowContextSnapshot(frontmostAppName: "Notes", frontmostBundleID: "com.example.notes")
        func label(_ hit: String?, _ resolved: String?) -> String? {
            MCPServer.riskierLabel(hit: hit, resolved: resolved, action: click, context: context)
        }
        #expect(label("Image", "Delete") == "Delete")
        #expect(label("Delete", "Image") == "Delete")
        #expect(label("Image", "Photo") == "Image")
        #expect(label(nil, "Photo") == "Photo")
    }

    @Test("Cancelling speech recognition returns even if the recogniser stays silent", .timeLimit(.minutes(1)))
    func speechCancelReturns() async {
        let gate = VoiceTranscriber.SpeechGate()
        let stopped = Mutexed(0)
        let waiting = Task {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    gate.begin(continuation)
                    gate.setStopWork { stopped.add() }
                }
            } onCancel: { gate.finish(.failure(CancellationError())) }
        }
        try? await Task.sleep(for: .milliseconds(30))
        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
        gate.finish(.success("late"))
        #expect(stopped.value == 1)
        gate.setStopWork { stopped.add() }
        #expect(stopped.value == 2)
    }

    @Test("Saved sessions are read again once, so their pictures appear after the update")
    func oldSessionsGetTheirPictures() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-follow-up-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("history.sqlite")
        func run(_ sql: String) -> Int {
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            guard sqlite3_open(url.path, &db) == SQLITE_OK else { return -1 }
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return -1 }
            return sqlite3_step(statement) == SQLITE_ROW ? Int(sqlite3_column_int(statement, 0)) : 0
        }
        try SQLiteHistoryStore(url: url).close()
        #expect(run("ALTER TABLE entries DROP COLUMN frame_file") == 0)
        #expect(run("INSERT INTO files VALUES ('a.json', 's1', 1)") == 0)
        try SQLiteHistoryStore(url: url).close()
        #expect(run("SELECT COUNT(frame_file) FROM entries") == 0)
        #expect(run("PRAGMA user_version") == 0)
        // What is missing is read again when the history is opened, and only once.
        let store = try SQLiteHistoryStore(url: url)
        try store.updateIndex(from: dir)
        store.close()
        #expect(run("PRAGMA user_version") == 1)
    }

    @Test("A protected app the person opens during a task pauses it; one Zeus opened stays blocked")
    func whoOpenedTheProtectedApp() {
        #expect(!AgentSession.personOpenedProtectedApp(after: nil))
        #expect(!AgentSession.personOpenedProtectedApp(after: .openApp(name: "1Password")))
        #expect(!AgentSession.personOpenedProtectedApp(after: .hotkey(keys: ["cmd", "tab"])))
        #expect(AgentSession.personOpenedProtectedApp(after: .typeText(text: "hello", submit: false)))
    }
}

private final class Mutexed: @unchecked Sendable {
    private let lock = NSLock()
    private var count: Int
    init(_ count: Int) { self.count = count }
    func add() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}
