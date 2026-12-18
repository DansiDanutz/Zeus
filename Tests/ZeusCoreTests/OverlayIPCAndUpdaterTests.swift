import CoreGraphics
import Foundation
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop
import ZeusMCP
import ZeusUI

@Suite("OverlayIPCAndUpdater")
struct OverlayIPCAndUpdaterTests {
    private final class MockUpdateURLProtocol: URLProtocol {
        private static let lock = NSLock()
        nonisolated(unsafe) private static var handlers: [String: (statusCode: Int, body: Data)] = [:]

        static func register(url: URL, statusCode: Int, jsonObject: Any) throws {
            let data = try JSONSerialization.data(withJSONObject: jsonObject)
            lock.withLock {
                handlers[url.absoluteString] = (statusCode, data)
            }
        }

        static func unregister(url: URL) {
            _ = lock.withLock {
                handlers.removeValue(forKey: url.absoluteString)
            }
        }

        override class func canInit(with request: URLRequest) -> Bool {
            true
        }

        override class func canonicalRequest(for request: URLRequest) -> URLRequest {
            request
        }

        override func startLoading() {
            guard let url = request.url else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            let entry = Self.lock.withLock { Self.handlers[url.absoluteString] }
            guard let entry else {
                client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
                return
            }
            let response = HTTPURLResponse(
                url: url,
                statusCode: entry.statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: entry.body)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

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

    private func makeMockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockUpdateURLProtocol.self]
        return URLSession(configuration: config)
    }

    @Test("MCP zeus_annotate and zeus_clear_annotations deliver live to AppController via Overlay IPC")
    @MainActor
    func mcpOverlayIPCRoundTrip() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-overlay-ipc-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let ipcDir = tempDir.appendingPathComponent("overlay-ipc", isDirectory: true)
        let notifName = Notification.Name("dev.danslab.zeus.test.overlay.\(UUID().uuidString)")

        let store = ConfigStore(configURL: tempDir.appendingPathComponent("config.json"))
        let controller = AppController(
            configStore: store,
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json"))
        )
        controller.startOverlayIPC(directory: ipcDir, notificationName: notifName)
        defer { controller.stopOverlayIPC() }

        let ipcClient = OverlayIPCClient(directory: ipcDir, notificationName: notifName)
        let server = MCPServer(
            configStore: store,
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl")),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json")),
            overlayIPC: ipcClient,
            dryRunByDefault: true
        )

        // 1) Annotate arrow with custom id, step, and hex color
        let arrowReq = ##"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"zeus_annotate","arguments":{"x":250,"y":300,"to":{"x":750,"y":600},"style":"arrow","label":"Click Buy","color_hex":"#34D399","step_number":1,"id":"step-one"}}}"##
        let arrowResp = await server.handleLine(arrowReq)
        let arrowPayload = decodeToolPayload(arrowResp)
        #expect((arrowPayload?["ok"] as? Bool) == true)
        #expect((arrowPayload?["deliveredToOverlay"] as? Bool) == true)
        #expect((arrowPayload?["activeAnnotations"] as? Int) == 1)
        #expect((arrowPayload?["annotationID"] as? String) == "step-one")
        #expect(controller.annotations.count == 1)
        #expect(controller.annotations.first?.style == .arrow)
        #expect(controller.annotations.first?.label == "Click Buy")
        #expect(controller.annotations.first?.annotationID == "step-one")
        #expect(controller.annotations.first?.stepNumber == 1)
        #expect(controller.annotations.first?.colorHex == "#34D399")

        // 2) Add a second annotation (box)
        let boxReq = #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"zeus_annotate","arguments":{"x":600,"y":400,"style":"box","label":"Total Box","id":"step-two"}}}"#
        let boxResp = await server.handleLine(boxReq)
        let boxPayload = decodeToolPayload(boxResp)
        #expect((boxPayload?["deliveredToOverlay"] as? Bool) == true)
        #expect((boxPayload?["activeAnnotations"] as? Int) == 2)
        #expect(controller.annotations.count == 2)

        // 3) Selective erase by @id
        let eraseReq = #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"zeus_clear_annotations","arguments":{"id":"@step-one"}}}"#
        let eraseResp = await server.handleLine(eraseReq)
        let erasePayload = decodeToolPayload(eraseResp)
        #expect((erasePayload?["deliveredToOverlay"] as? Bool) == true)
        #expect((erasePayload?["erasedID"] as? String) == "step-one")
        #expect((erasePayload?["activeAnnotations"] as? Int) == 1)
        #expect(controller.annotations.count == 1)
        #expect(controller.annotations.first?.annotationID == "step-two")

        // 4) Clear all remaining annotations
        let clearAllReq = #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"zeus_clear_annotations","arguments":{}}}"#
        let clearAllResp = await server.handleLine(clearAllReq)
        let clearAllPayload = decodeToolPayload(clearAllResp)
        #expect((clearAllPayload?["deliveredToOverlay"] as? Bool) == true)
        #expect((clearAllPayload?["activeAnnotations"] as? Int) == 0)
        #expect(controller.annotations.isEmpty)
    }

    @Test("OverlayIPCClient times out cleanly when no receiver is listening and removes unconsumed command file")
    func overlayIPCTimeoutCleansStaleCommand() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-overlay-timeout-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let ipcDir = tempDir.appendingPathComponent("overlay-ipc", isDirectory: true)
        let client = OverlayIPCClient(
            directory: ipcDir,
            notificationName: Notification.Name("dev.danslab.zeus.test.timeout.\(UUID().uuidString)")
        )
        let result = await client.send(.clearAnnotations(), waitForAckMs: 60)
        #expect(result.delivered == false)
        #expect(result.ack == nil)
        #expect(result.note?.contains("did not acknowledge") == true)

        let traversalCmd = OverlayIPCCommand(id: "../escape", kind: .clearAnnotations)
        let traversalRes = await client.send(traversalCmd, waitForAckMs: 40)
        #expect(traversalRes.delivered == false)
        #expect(traversalRes.note?.contains("Invalid overlay IPC") == true)

        let remaining = try FileManager.default.contentsOfDirectory(atPath: ipcDir.path)
        #expect(remaining.isEmpty)
    }

    @Test("SemanticVersion comparison, URL allowlist, SHA-256 verification, and codesign TeamID parsing")
    func updaterSecurityPrimitives() throws {
        #expect(SemanticVersion("v2.0.1")! < SemanticVersion("2.0.2")!)
        #expect(SemanticVersion("2.0.2")! < SemanticVersion("2.1.0")!)
        #expect(SemanticVersion("v2.0.2") == SemanticVersion("2.0.2"))
        #expect(SemanticVersion("bad-version") == nil)

        #expect(ZeusUpdater.isTrustedHTTPSURL(URL(string: "https://api.github.com/repos/DansiDanutz/Zeus/releases/latest")!) == true)
        #expect(ZeusUpdater.isTrustedHTTPSURL(URL(string: "https://github.com/DansiDanutz/Zeus/releases/download/v2.0.2/Zeus.zip")!) == true)
        #expect(ZeusUpdater.isTrustedHTTPSURL(URL(string: "https://objects.githubusercontent.com/abc/Zeus.zip")!) == true)
        #expect(ZeusUpdater.isTrustedHTTPSURL(URL(string: "http://github.com/DansiDanutz/Zeus/releases")!) == false)
        #expect(ZeusUpdater.isTrustedHTTPSURL(URL(string: "file:///tmp/Zeus.zip")!) == false)
        #expect(ZeusUpdater.isTrustedHTTPSURL(URL(string: "https://evil.example.com/Zeus.zip")!) == false)

        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-sha-probe-\(UUID().uuidString).bin")
        try Data("zeus-notarized-release-probe".utf8).write(to: tempFile)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let digest = try ZeusUpdater.sha256Hex(of: tempFile)
        #expect(digest.count == 64)
        #expect(ZeusUpdater.parseExpectedSHA256(from: "\(digest)  Zeus-2.0.2-macos-arm64.zip\n") == digest)
        #expect(ZeusUpdater.parseExpectedSHA256(from: "not-a-sha") == nil)

        let validCodesign = """
        Executable=/Applications/Zeus.app/Contents/MacOS/Zeus
        Identifier=dev.danslab.zeus
        TeamIdentifier=3RUJZ24Y76
        """
        #expect(ZeusUpdater.parseTeamIdentifier(from: validCodesign) == "3RUJZ24Y76")
        #expect(ZeusUpdater.parseTeamIdentifier(from: "TeamIdentifier=not set\n") == nil)
    }

    @Test("ZeusUpdater.checkForUpdate handles available update, up-to-date, missing checksum, and untrusted hosts")
    func updaterCheckForUpdateScenarios() async throws {
        let session = makeMockSession()

        // 1) Update available
        let updateURL = URL(string: "https://api.github.com/repos/DansiDanutz/ZeusTest-\(UUID().uuidString)/releases/latest")!
        try MockUpdateURLProtocol.register(url: updateURL, statusCode: 200, jsonObject: [
            "tag_name": "v2.9.0",
            "html_url": "https://github.com/DansiDanutz/Zeus/releases/tag/v2.9.0",
            "body": "Release notes",
            "draft": false,
            "prerelease": false,
            "assets": [
                [
                    "name": "Zeus-2.9.0-macos-arm64.zip",
                    "browser_download_url": "https://github.com/DansiDanutz/Zeus/releases/download/v2.9.0/Zeus-2.9.0-macos-arm64.zip",
                ],
                [
                    "name": "Zeus-2.9.0-macos-arm64.zip.sha256",
                    "browser_download_url": "https://github.com/DansiDanutz/Zeus/releases/download/v2.9.0/Zeus-2.9.0-macos-arm64.zip.sha256",
                ],
            ],
        ])
        defer { MockUpdateURLProtocol.unregister(url: updateURL) }

        let updater = ZeusUpdater(apiURL: updateURL, session: session)
        let available = try await updater.checkForUpdate(currentVersion: "2.0.2")
        guard case let .updateAvailable(info) = available else {
            Issue.record("Expected updateAvailable, got \(available)")
            return
        }
        #expect(info.version == "2.9.0")

        // 2) Already up-to-date
        let upToDate = try await updater.checkForUpdate(currentVersion: "2.9.0")
        #expect(upToDate == .upToDate(current: "2.9.0", latest: "2.9.0"))

        // 3) Reject untrusted download host
        let evilURL = URL(string: "https://api.github.com/repos/DansiDanutz/ZeusEvil-\(UUID().uuidString)/releases/latest")!
        try MockUpdateURLProtocol.register(url: evilURL, statusCode: 200, jsonObject: [
            "tag_name": "v3.0.0",
            "html_url": "https://github.com/DansiDanutz/Zeus/releases/tag/v3.0.0",
            "assets": [
                [
                    "name": "Zeus-3.0.0-macos-arm64.zip",
                    "browser_download_url": "https://evil.example.com/Zeus-3.0.0-macos-arm64.zip",
                ],
                [
                    "name": "Zeus-3.0.0-macos-arm64.zip.sha256",
                    "browser_download_url": "https://github.com/DansiDanutz/Zeus/releases/download/v3.0.0/Zeus-3.0.0-macos-arm64.zip.sha256",
                ],
            ],
        ])
        defer { MockUpdateURLProtocol.unregister(url: evilURL) }
        let evilUpdater = ZeusUpdater(apiURL: evilURL, session: session)
        await #expect(throws: ZeusUpdaterError.untrustedHost("evil.example.com")) {
            _ = try await evilUpdater.checkForUpdate(currentVersion: "2.0.2")
        }

        // 4) Reject release missing .sha256 asset
        let missingShaURL = URL(string: "https://api.github.com/repos/DansiDanutz/ZeusNoSha-\(UUID().uuidString)/releases/latest")!
        try MockUpdateURLProtocol.register(url: missingShaURL, statusCode: 200, jsonObject: [
            "tag_name": "v3.0.0",
            "html_url": "https://github.com/DansiDanutz/Zeus/releases/tag/v3.0.0",
            "assets": [
                [
                    "name": "Zeus-3.0.0-macos-arm64.zip",
                    "browser_download_url": "https://github.com/DansiDanutz/Zeus/releases/download/v3.0.0/Zeus-3.0.0-macos-arm64.zip",
                ],
            ],
        ])
        defer { MockUpdateURLProtocol.unregister(url: missingShaURL) }
        let noShaUpdater = ZeusUpdater(apiURL: missingShaURL, session: session)
        await #expect(throws: ZeusUpdaterError.missingReleaseAssets) {
            _ = try await noShaUpdater.checkForUpdate(currentVersion: "2.0.2")
        }
    }

    @Test("ZeusConfig preserves autoCheckUpdates=true default when decoding legacy JSON")
    func configLegacyAutoCheckUpdatesDefault() throws {
        let legacyJSON = #"{"provider":"deepseek","model":"deepseek-flash"}"#
        let decoded = try JSONDecoder().decode(ZeusConfig.self, from: Data(legacyJSON.utf8))
        #expect(decoded.autoCheckUpdates == true)
    }

    @Test("TakeoverGuard ignores stale pre-transition events across activation epochs while preserving Esc kill switch")
    @MainActor
    func takeoverGuardActivationEpochRace() {
        let guardObj = TakeoverGuard()
        var takeoverCount = 0
        var stopCount = 0
        guardObj.onHumanTakeover = { takeoverCount += 1 }
        guardObj.onEmergencyStop = { stopCount += 1 }

        guardObj.setAgentActive(true)
        let firstEpoch = guardObj.currentActivationEpoch

        // Transition to inactive and back to a new active epoch
        guardObj.setAgentActive(false)
        guardObj.setAgentActive(true)
        let secondEpoch = guardObj.currentActivationEpoch
        #expect(secondEpoch != firstEpoch)

        // Stale event queued from firstEpoch must not pause the new session
        guardObj.handlePhysicalEvent(
            type: .leftMouseDown,
            keyCode: -1,
            location: .zero,
            flags: [],
            expectedEpoch: firstEpoch
        )
        #expect(takeoverCount == 0)

        // Current epoch physical event triggers takeover immediately
        guardObj.handlePhysicalEvent(
            type: .leftMouseDown,
            keyCode: -1,
            location: .zero,
            flags: [],
            expectedEpoch: secondEpoch
        )
        #expect(takeoverCount == 1)

        // Double-Escape emergency stop fires unconditionally even if expectedEpoch is stale
        guardObj.handlePhysicalEvent(type: .keyDown, keyCode: 53, location: .zero, flags: [], expectedEpoch: firstEpoch)
        guardObj.handlePhysicalEvent(type: .keyDown, keyCode: 53, location: .zero, flags: [], expectedEpoch: firstEpoch)
        #expect(stopCount == 1)
    }
}
