import Foundation
import Testing
import ZeusCore
import ZeusDesktop
import ZeusMCP

@Suite("MCPProtocol")
struct MCPProtocolTests {
    @Test("Handles initialize, tools/list, tools/call (status, click dry-run, annotate), and unknown method errors")
    func handlesJSONRPCWorkflow() async throws {
        let server = MCPServer(
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            dryRunByDefault: true
        )

        let initResp = await server.handleLine("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{}}")
        #expect(initResp?.contains("\"name\":\"zeus\"") == true)

        let listResp = await server.handleLine("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\",\"params\":{}}")
        #expect(listResp?.contains("zeus_status") == true)
        #expect(listResp?.contains("zeus_annotate") == true)
        #expect(listResp?.contains("zeus_screenshot") == true)
        #expect(MCPServer.toolDefinitions.count == 12)

        // Flattened target inside zeus_click (DeskDive PR #103 tolerance over MCP)
        let clickReq = "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"zeus_click\",\"arguments\":{\"x\":500,\"y\":350,\"dry_run\":true}}}"
        let clickResp = await server.handleLine(clickReq)
        #expect(clickResp?.contains("dryRun") == true)
        #expect(clickResp?.contains("\"isError\":true") != true)

        let annotateReq = "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"tools/call\",\"params\":{\"name\":\"zeus_annotate\",\"arguments\":{\"x\":500,\"y\":350,\"style\":\"circle\",\"label\":\"Look here\"}}}"
        let annotateResp = await server.handleLine(annotateReq)
        #expect(annotateResp?.contains("Look here") == true)

        let unknownResp = await server.handleLine("{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"nonexistent/method\"}")
        #expect(unknownResp?.contains("-32601") == true)

        // Verify live MCP server blocks destructive shell typing via SafetyGate
        let tempConfigDir = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-mcp-test-\(UUID().uuidString)")
        let store = ConfigStore(configURL: tempConfigDir.appendingPathComponent("config.json"))
        let liveGateServer = MCPServer(
            configStore: store,
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            dryRunByDefault: false
        )
        let destructiveReq = "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"tools/call\",\"params\":{\"name\":\"zeus_type\",\"arguments\":{\"text\":\"rm -rf /\"}}}"
        let destructiveResp = await liveGateServer.handleLine(destructiveReq)
        #expect(destructiveResp?.contains("\"isError\":true") == true)
        #expect(destructiveResp?.contains("Confirmation required") == true)
    }
}
