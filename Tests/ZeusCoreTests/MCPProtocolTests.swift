import Foundation
import Testing
import ZeusCore
import ZeusDesktop
import ZeusMCP

@Suite("MCPProtocol")
struct MCPProtocolTests {
    private func decodeJSON(_ text: String?) -> [String: Any]? {
        guard let text, let data = text.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private func decodeToolPayloadText(_ rpcText: String?) -> [String: Any]? {
        guard let rpc = decodeJSON(rpcText),
              let result = rpc["result"] as? [String: Any],
              let content = result["content"] as? [[String: Any]],
              let firstText = content.first?["text"] as? String else {
            return nil
        }
        return decodeJSON(firstText)
    }

    @Test("Handles initialize, 22 tools, displays, clear_annotations, ink, memory, dry-run click, and destructive blocking")
    @MainActor
    func handlesJSONRPCWorkflow() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-mcp-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ConfigStore(configURL: tempDir.appendingPathComponent("config.json"))
        let audit = AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl"))
        let memory = SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json"))
        let ipcDir = tempDir.appendingPathComponent("overlay-ipc", isDirectory: true)
        let ipcNotification = Notification.Name("dev.danslab.zeus.mcp-test.\(UUID().uuidString)")

        var activeAnnotations = 0
        let receiver = OverlayIPCReceiver(directory: ipcDir, notificationName: ipcNotification) { command in
            switch command.kind {
            case .annotate:
                activeAnnotations += 1
            case .eraseAnnotation:
                activeAnnotations = max(0, activeAnnotations - 1)
            case .clearAnnotations:
                activeAnnotations = 0
            case .ink:
                break
            }
            return activeAnnotations
        }
        receiver.start()
        defer { receiver.stop() }

        let server = MCPServer(
            configStore: store,
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: audit,
            learningStore: memory,
            overlayIPC: OverlayIPCClient(
                directory: ipcDir,
                notificationName: ipcNotification,
                defaultWaitForAckMs: 3000
            ),
            dryRunByDefault: true
        )

        let initResp = await server.handleLine("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{}}")
        #expect(initResp?.contains("\"name\":\"zeus\"") == true)

        let listResp = await server.handleLine("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\",\"params\":{}}")
        let listJSON = decodeJSON(listResp)
        let listResult = listJSON?["result"] as? [String: Any]
        let tools = listResult?["tools"] as? [[String: Any]] ?? []
        let toolNames = Set(tools.compactMap { $0["name"] as? String })
        #expect(MCPServer.toolDefinitions.count == 22)
        #expect(tools.count == 22)
        #expect(toolNames.contains("zeus_status"))
        #expect(toolNames.contains("zeus_annotate"))
        #expect(toolNames.contains("zeus_screenshot"))
        #expect(toolNames.contains("zeus_list_displays"))
        #expect(toolNames.contains("zeus_clear_annotations"))
        #expect(toolNames.contains("zeus_ink"))
        #expect(toolNames.contains("zeus_memory"))

        // Flattened target inside zeus_click (DeskDive PR #103 tolerance over MCP)
        let clickReq = "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"zeus_click\",\"arguments\":{\"x\":500,\"y\":350,\"dry_run\":true}}}"
        let clickResp = await server.handleLine(clickReq)
        let clickPayload = decodeToolPayloadText(clickResp)
        #expect((clickPayload?["dryRun"] as? Bool) == true)
        #expect(clickResp?.contains("\"isError\":true") != true)

        let annotateReq = "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"tools/call\",\"params\":{\"name\":\"zeus_annotate\",\"arguments\":{\"x\":500,\"y\":350,\"style\":\"circle\",\"label\":\"Look here\"}}}"
        let annotateResp = await server.handleLine(annotateReq)
        #expect(annotateResp?.contains("Look here") == true)

        // zeus_clear_annotations returns {"ok": true, "cleared": true}
        let clearReq = "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"tools/call\",\"params\":{\"name\":\"zeus_clear_annotations\",\"arguments\":{}}}"
        let clearResp = await server.handleLine(clearReq)
        #expect(clearResp?.contains("\"isError\":true") != true)
        let clearPayload = decodeToolPayloadText(clearResp)
        #expect((clearPayload?["ok"] as? Bool) == true)
        #expect((clearPayload?["cleared"] as? Bool) == true)

        // zeus_list_displays enumerates active CoreGraphics displays
        let displaysReq = "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"tools/call\",\"params\":{\"name\":\"zeus_list_displays\",\"arguments\":{}}}"
        let displaysResp = await server.handleLine(displaysReq)
        #expect(displaysResp?.contains("\"isError\":true") != true)
        let displaysPayload = decodeToolPayloadText(displaysResp)
        let displays = displaysPayload?["displays"] as? [[String: Any]]
        #expect(displays != nil)
        #expect((displaysPayload?["count"] as? Int) == displays?.count)
        if let firstDisplay = displays?.first {
            #expect(firstDisplay["displayID"] != nil)
            #expect(firstDisplay["logicalOriginX"] != nil)
            #expect(firstDisplay["logicalOriginY"] != nil)
            #expect(firstDisplay["logicalWidth"] != nil)
            #expect(firstDisplay["logicalHeight"] != nil)
            #expect(firstDisplay["pixelWidth"] != nil)
            #expect(firstDisplay["pixelHeight"] != nil)
            #expect(firstDisplay["backingScaleFactor"] != nil)
        }

        // Verify live MCP server blocks destructive shell typing via SafetyGate
        let liveGateServer = MCPServer(
            configStore: store,
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: audit,
            dryRunByDefault: false
        )
        let destructiveReq = "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"tools/call\",\"params\":{\"name\":\"zeus_type\",\"arguments\":{\"text\":\"rm -rf /\"}}}"
        let destructiveResp = await liveGateServer.handleLine(destructiveReq)
        #expect(destructiveResp?.contains("\"isError\":true") == true)
        #expect(destructiveResp?.contains("Confirmation required") == true)

        let auditEntries = await audit.recentEntries(limit: 10)
        #expect(auditEntries.contains { $0.verdict == "blocked" })

        // Verify zeus_memory teach + query + stats
        let teachReq = "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"tools/call\",\"params\":{\"name\":\"zeus_memory\",\"arguments\":{\"action\":\"teach\",\"rule\":\"Always clear Calculator before computing\",\"app_bundle_id\":\"com.apple.calculator\"}}}"
        let teachResp = await server.handleLine(teachReq)
        #expect(teachResp?.contains("Always clear Calculator") == true)

        let queryReq = "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"tools/call\",\"params\":{\"name\":\"zeus_memory\",\"arguments\":{\"action\":\"query\",\"goal\":\"compute in Calculator\",\"app_bundle_id\":\"com.apple.calculator\"}}}"
        let queryResp = await server.handleLine(queryReq)
        let queryPayload = decodeToolPayloadText(queryResp)
        #expect((queryPayload?["lessons"] as? Int ?? 0) >= 1)
    }

    @Test("Handles JSON-RPC parse errors, missing tool names, unknown methods, and notifications")
    func handlesJSONRPCErrorsAndNotifications() async {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-mcp-err-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let server = MCPServer(
            configStore: ConfigStore(configURL: tempDir.appendingPathComponent("config.json")),
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl")),
            dryRunByDefault: true
        )

        // -32700 parse error
        let parseErrResp = await server.handleLine("{not-valid-json")
        let parseErr = decodeJSON(parseErrResp)?["error"] as? [String: Any]
        #expect((parseErr?["code"] as? Int) == -32700)

        // -32602 missing tool name
        let missingNameResp = await server.handleLine("{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"tools/call\",\"params\":{\"arguments\":{}}}")
        let missingNameErr = decodeJSON(missingNameResp)?["error"] as? [String: Any]
        #expect((missingNameErr?["code"] as? Int) == -32602)

        // -32602 empty tool name
        let emptyNameResp = await server.handleLine("{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"tools/call\",\"params\":{\"name\":\"\",\"arguments\":{}}}")
        let emptyNameErr = decodeJSON(emptyNameResp)?["error"] as? [String: Any]
        #expect((emptyNameErr?["code"] as? Int) == -32602)

        // -32601 unknown method
        let unknownResp = await server.handleLine("{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"nonexistent/method\"}")
        let unknownErr = decodeJSON(unknownResp)?["error"] as? [String: Any]
        #expect((unknownErr?["code"] as? Int) == -32601)

        // Notifications must return nil (no response emitted)
        let initializedNotif = await server.handleLine("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\",\"params\":{}}")
        #expect(initializedNotif == nil)

        let genericNotif = await server.handleLine("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\",\"params\":{\"progress\":50}}")
        #expect(genericNotif == nil)
    }

    @Test("MCP zeus_memory supports suggestions and zeus_decide accepts use_decision2 with safe fallback")
    func handlesV21SuggestionsAndDecision2Fallback() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-mcp-v21-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ConfigStore(configURL: tempDir.appendingPathComponent("config.json"))
        let audit = AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl"))
        let memory = SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json"))
        for _ in 0..<2 {
            _ = memory.recordSessionOutcome(
                goal: "Summarize inbox",
                appBundleID: "com.apple.mail",
                appName: "Mail",
                succeeded: true,
                steps: ["open app Mail", "read top message"],
                avgLatencyMs: 600,
                steeringDirectives: [],
                recoveredFromStuckLoop: false
            )
        }

        let server = MCPServer(
            configStore: store,
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: audit,
            learningStore: memory,
            dryRunByDefault: true
        )

        let suggestionsResp = await server.handleLine("{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"tools/call\",\"params\":{\"name\":\"zeus_memory\",\"arguments\":{\"action\":\"suggestions\"}}}")
        let suggestionsPayload = decodeToolPayloadText(suggestionsResp)
        #expect(suggestionsPayload?["ok"] as? Bool == true)
        #expect(suggestionsPayload?["count"] as? Int == 1)
        let rows = suggestionsPayload?["suggestions"] as? [[String: Any]] ?? []
        #expect(rows.first?["goalPattern"] as? String == "Summarize inbox")
        #expect(rows.first?["successCount"] as? Int == 2)

        let decideResp = await server.handleLine("{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"tools/call\",\"params\":{\"name\":\"zeus_decide\",\"arguments\":{\"transcript\":\"open Safari\",\"use_decision2\":true,\"use_ollama\":false}}}")
        let decidePayload = decodeToolPayloadText(decideResp)
        #expect(decidePayload?["ok"] as? Bool == true)
        #expect(decidePayload?["addressed"] as? Bool == true)
    }
}
