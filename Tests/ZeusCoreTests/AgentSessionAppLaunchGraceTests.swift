import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
import ZeusCore
import ZeusDesktop

@Suite
struct AgentSessionAppLaunchGraceTests {
    @Test func launchCommands() {
        #expect(AgentSession.launchedAppName(fromTypedCommand: #"open -a Mail "/tmp/x.csv""#) == "Mail")
        #expect(AgentSession.launchedAppName(fromTypedCommand: #"cmd && open -a "TextEdit" x"#) == "TextEdit")
        #expect(AgentSession.launchedAppName(fromTypedCommand: "; open -a 'Safari'") == "Safari")
        for text in ["ls -la", "cat open.txt", "echo open -a Mail", "echo '; open -a Mail example'"] {
            #expect(AgentSession.launchedAppName(fromTypedCommand: text) == nil)
        }
    }

    private final class Planner: VisionPlannerClient {
        let switched = Mutex(false)

        func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
            let call: ToolCallPayload
            switch request.step {
            case 1:
                call = .init(name: "type_text", argumentsJSON: #"{"text":"open -a Mail \"/tmp/x.csv\"","submit":true}"#)
            case 2:
                switched.withLock { $0 = true }
                call = .init(name: "click", argumentsJSON: #"{"target":{"x":200,"y":300}}"#)
            default:
                call = .init(name: "done", argumentsJSON: #"{"summary":"Finished"}"#)
            }
            return PlannerResponse(toolCalls: [call], assistantText: nil, modelUsed: "mock", latencyMs: 1)
        }

        func ping() async throws -> PingResult {
            PingResult(ok: true, provider: .deepseek, model: "mock", latencyMs: 1, message: "OK")
        }
    }

    @Test(arguments: [("Terminal", "Mail"), ("Terminal", "Finder"), ("Terminal", "MailMate"), ("Chat", "Mail")])
    func launchReobservesWithoutExecutingStaleClick(source: String, destination: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let planner = Planner()
        var config = ZeusConfig()
        config.interactionMode = .act
        config.reviewMode = .never
        config.historyBackend = .sqlite
        config.selfLearningEnabled = false
        let session = AgentSession(
            sessionID: root.lastPathComponent, goal: "Show the reconciliation report",
            config: config, planner: planner, capturer: SyntheticScreenCapture(), inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: root.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in
                let name = planner.switched.withLock { $0 ? destination : source }
                return AccessibilitySnapshot(windowContext: WindowContextSnapshot(
                    frontmostAppName: name, frontmostBundleID: "com.apple.\(name)", focusedValuePreview: name == "Terminal" ? "me@mac ~ %" : ""), elements: [])
            }, ocrProvider: { _, _ in [] }, sessionsDirectory: root.appendingPathComponent("sessions"),
            backgroundPressProvider: { _, _ in false }, backgroundTypeProvider: { _, _, _ in false },
            confirmationHandler: { _ in true }, screenLockChecker: { false }
        )
        async let result = session.run()
        var pauses = [String]()
        var executed = [Int]()
        for await event in session.events {
            switch event {
            case let .paused(reason):
                pauses.append(reason)
                await session.resume()
            case let .executing(step, _): executed.append(step)
            default: break
            }
        }
        _ = try await result.get()
        #expect(executed == [1])
        #expect(pauses.count == (source == "Terminal" && destination == "Mail" ? 0 : 1))
        if let reason = pauses.first { #expect(reason.contains("before acting")) }
        let database = root.appendingPathComponent("history.sqlite3")
        try #require(FileManager.default.fileExists(atPath: database.path))
        let store = try SQLiteHistoryStore(url: database)
        #expect(try store.transcript(sessionID: root.lastPathComponent).sessionID == root.lastPathComponent)
    }
}
