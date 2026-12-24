import CoreGraphics
import Foundation
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop
import ZeusMCP
import ZeusUI

// Live receivers run on the main actor alongside other parallel Swift tests.
// Only positive deliveries get this budget. Missing receivers still time out quickly.
let liveOverlayAckTimeoutMs = 20_000

@Suite("OverlayIPCAndUpdater")
struct OverlayIPCAndUpdaterTests {
    private final class MockUpdateURLProtocol: URLProtocol {
        private enum Entry {
            case response(statusCode: Int, body: Data)
            case redirect(statusCode: Int, location: URL)
        }

        private static let lock = NSLock()
        nonisolated(unsafe) private static var handlers: [String: Entry] = [:]
        nonisolated(unsafe) private static var counts: [String: Int] = [:]

        static func register(url: URL, statusCode: Int, jsonObject: Any) throws {
            let data = try JSONSerialization.data(withJSONObject: jsonObject)
            lock.withLock {
                handlers[url.absoluteString] = .response(statusCode: statusCode, body: data)
            }
        }

        static func registerRedirect(from url: URL, to location: URL, statusCode: Int = 302) {
            lock.withLock {
                handlers[url.absoluteString] = .redirect(statusCode: statusCode, location: location)
            }
        }

        static func requestCount(for url: URL) -> Int {
            lock.withLock { counts[url.absoluteString] ?? 0 }
        }

        static func unregister(url: URL) {
            lock.withLock {
                handlers.removeValue(forKey: url.absoluteString)
                counts.removeValue(forKey: url.absoluteString)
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
            let entry = Self.lock.withLock { () -> Entry? in
                Self.counts[url.absoluteString, default: 0] += 1
                return Self.handlers[url.absoluteString]
            }
            guard let entry else {
                client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
                return
            }
            switch entry {
            case let .response(statusCode, body):
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: statusCode,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                )!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: body)
                client?.urlProtocolDidFinishLoading(self)
            case let .redirect(statusCode, location):
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: statusCode,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Location": location.absoluteString]
                )!
                client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: location), redirectResponse: response)
                client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
            }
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

        let ipcClient = OverlayIPCClient(directory: ipcDir, notificationName: notifName, defaultWaitForAckMs: liveOverlayAckTimeoutMs)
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

        // 5) Accept mixed-case -macOS-arm64.zip when paired with exact .sha256 sidecar
        let mixedCaseURL = URL(string: "https://api.github.com/repos/DansiDanutz/ZeusMixedCase-\(UUID().uuidString)/releases/latest")!
        try MockUpdateURLProtocol.register(url: mixedCaseURL, statusCode: 200, jsonObject: [
            "tag_name": "v2.1.1",
            "html_url": "https://github.com/DansiDanutz/Zeus/releases/tag/v2.1.1",
            "assets": [
                [
                    "name": "Zeus-2.1.1-macOS-arm64.zip",
                    "browser_download_url": "https://github.com/DansiDanutz/Zeus/releases/download/v2.1.1/Zeus-2.1.1-macOS-arm64.zip",
                ],
                [
                    "name": "Zeus-2.1.1-macOS-arm64.zip.sha256",
                    "browser_download_url": "https://github.com/DansiDanutz/Zeus/releases/download/v2.1.1/Zeus-2.1.1-macOS-arm64.zip.sha256",
                ],
            ],
        ])
        defer { MockUpdateURLProtocol.unregister(url: mixedCaseURL) }
        let mixedUpdater = ZeusUpdater(apiURL: mixedCaseURL, session: session)
        let mixedResult = try await mixedUpdater.checkForUpdate(currentVersion: "2.1.0")
        guard case let .updateAvailable(mixedInfo) = mixedResult else {
            Issue.record("Expected updateAvailable for mixed-case zip, got \(mixedResult)")
            return
        }
        #expect(mixedInfo.version == "2.1.1")
        #expect(mixedInfo.checksumURL.lastPathComponent == "Zeus-2.1.1-macOS-arm64.zip.sha256")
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

    private func createFakeBundle(at bundleURL: URL, version: String, marker: String) throws {
        let contentsDir = bundleURL.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contentsDir, withIntermediateDirectories: true)
        let plistData = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleShortVersionString": version],
            format: .xml,
            options: 0
        )
        try plistData.write(to: contentsDir.appendingPathComponent("Info.plist"))
        try Data(marker.utf8).write(to: contentsDir.appendingPathComponent("marker.txt"))
    }

    @Test("ZeusUpdater rejects untrusted redirects before contacting redirect destination")
    func updaterRejectsUntrustedRedirectBeforeConnecting() async throws {
        let session = makeMockSession()
        let startURL = URL(string: "https://api.github.com/repos/DansiDanutz/ZeusRedir-\(UUID().uuidString)/releases/latest")!
        let evilDestURL = URL(string: "https://evil.example.com/payload-\(UUID().uuidString).json")!

        MockUpdateURLProtocol.registerRedirect(from: startURL, to: evilDestURL)
        try MockUpdateURLProtocol.register(url: evilDestURL, statusCode: 200, jsonObject: ["tag_name": "v9.9.9"])
        defer {
            MockUpdateURLProtocol.unregister(url: startURL)
            MockUpdateURLProtocol.unregister(url: evilDestURL)
        }

        let updater = ZeusUpdater(apiURL: startURL, session: session)
        await #expect(throws: ZeusUpdaterError.untrustedHost("evil.example.com")) {
            _ = try await updater.checkForUpdate(currentVersion: "2.0.2")
        }
        #expect(MockUpdateURLProtocol.requestCount(for: evilDestURL) == 0)
    }

    @Test("ZeusUpdater verifies bundle Info.plist version and atomically replaces without downgrading")
    func updaterBundleVersionAndAtomicInstall() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-updater-install-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let installedApp = tempDir.appendingPathComponent("Zeus.app", isDirectory: true)
        let stagedNewApp = tempDir.appendingPathComponent("StagedNew.app", isDirectory: true)
        let mismatchedApp = tempDir.appendingPathComponent("Mismatched.app", isDirectory: true)

        try createFakeBundle(at: installedApp, version: "2.0.1", marker: "old")
        try createFakeBundle(at: stagedNewApp, version: "2.0.2", marker: "new")
        try createFakeBundle(at: mismatchedApp, version: "2.0.1", marker: "mismatch")

        // Reject mismatched CFBundleShortVersionString vs advertised release version
        #expect(throws: ZeusUpdaterError.self) {
            _ = try ZeusUpdater.verifyBundleVersion(at: mismatchedApp, expectedVersion: "2.0.2")
        }
        let verified = try ZeusUpdater.verifyBundleVersion(at: stagedNewApp, expectedVersion: "2.0.2")
        #expect(verified == SemanticVersion(major: 2, minor: 0, patch: 2))

        // Refuse same-version or downgrade overwrite under install lock
        #expect(throws: ZeusUpdaterError.self) {
            _ = try ZeusUpdater.installStagedBundle(
                from: stagedNewApp,
                to: installedApp,
                expectedVersion: SemanticVersion(major: 2, minor: 0, patch: 1)
            )
        }

        // Atomic replace 2.0.1 -> 2.0.2 cleans backup and swaps contents cleanly
        let finalURL = try ZeusUpdater.installStagedBundle(
            from: stagedNewApp,
            to: installedApp,
            expectedVersion: verified
        )
        #expect(finalURL == installedApp.resolvingSymlinksInPath())
        #expect(ZeusUpdater.readBundleShortVersion(at: installedApp) == "2.0.2")
        let markerData = try Data(contentsOf: installedApp.appendingPathComponent("Contents/marker.txt"))
        #expect(String(data: markerData, encoding: .utf8) == "new")

        let entries = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
        #expect(!entries.contains { $0.contains(".update-backup.") })
    }

    @Test("OverlayIPCBridge correlates per-attempt acks, cancels cleanly, rejects invalid payloads, and invalidates stopped receiver wakeups")
    @MainActor
    func overlayIPCHardening() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-ipc-hardening-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let ipcDir = tempDir.appendingPathComponent("overlay-ipc", isDirectory: true)
        let notifName = Notification.Name("dev.danslab.zeus.test.hardening.\(UUID().uuidString)")
        // Use distinct notification names so the first send must wake the
        // directory watcher, even if it races dispatch source registration.
        let client = OverlayIPCClient(
            directory: ipcDir,
            notificationName: Notification.Name(notifName.rawValue + ".sender"),
            defaultWaitForAckMs: liveOverlayAckTimeoutMs
        )

        var handledIDs: [String] = []
        let receiver = OverlayIPCReceiver(directory: ipcDir, notificationName: notifName) { cmd in
            handledIDs.append(cmd.id)
            return handledIDs.count
        }
        // 1) Stale legacy ack file named after command.id must not satisfy a fresh send attempt
        let reusedID = "reused-command-id"
        try FileManager.default.createDirectory(at: ipcDir, withIntermediateDirectories: true)
        let staleAck = OverlayIPCAck(commandID: reusedID, attemptID: "stale-attempt", ok: true, activeAnnotationCount: 99, pid: 1)
        let encoder = JSONEncoder()
        try encoder.encode(staleAck).write(to: ipcDir.appendingPathComponent("\(reusedID).ack.json"))

        let cmd = OverlayIPCCommand(id: reusedID, kind: .clearAnnotations)
        receiver.start()
        defer { receiver.stop() }
        let delivery = await client.send(cmd)
        #expect(delivery.delivered == true, "\(delivery.note ?? "Missing acknowledgement")")
        #expect(delivery.ack?.commandID == reusedID)
        #expect(delivery.ack?.attemptID != nil)
        #expect(delivery.ack?.attemptID != "stale-attempt")
        #expect(delivery.ack?.activeAnnotationCount == 1)

        // 2) Invalid command missing annotation payload receives negative ack and does not call onCommand
        let invalidAttempt = "invalid-attempt-\(UUID().uuidString)"
        let invalidCmd = OverlayIPCCommand(id: "bad-annotate", attemptID: invalidAttempt, kind: .annotate, annotation: nil)
        try encoder.encode(invalidCmd).write(to: ipcDir.appendingPathComponent("\(invalidAttempt).cmd.json"))
        receiver.drainPendingCommands()
        #expect(handledIDs.count == 1)
        let negAckData = try Data(contentsOf: ipcDir.appendingPathComponent("\(invalidAttempt).ack.json"))
        let negAck = try JSONDecoder().decode(OverlayIPCAck.self, from: negAckData)
        #expect(negAck.ok == false)
        #expect(negAck.error?.isEmpty == false)

        // 3) Stopping receiver invalidates queued wakeups & prevents applying new commands
        receiver.stop()
        let postStopAttempt = "post-stop-\(UUID().uuidString)"
        let postStopCmd = OverlayIPCCommand(id: "after-stop", attemptID: postStopAttempt, kind: .clearAnnotations)
        try encoder.encode(postStopCmd).write(to: ipcDir.appendingPathComponent("\(postStopAttempt).cmd.json"))
        DistributedNotificationCenter.default().postNotificationName(notifName, object: nil, userInfo: nil, deliverImmediately: true)
        try await Task.sleep(for: .milliseconds(60))
        #expect(handledIDs.count == 1)
        #expect(!FileManager.default.fileExists(atPath: ipcDir.appendingPathComponent("\(postStopAttempt).ack.json").path))
        try? FileManager.default.removeItem(at: ipcDir.appendingPathComponent("\(postStopAttempt).cmd.json"))

        // 4) Cancelling send task aborts promptly and cleans up its command file
        let sendTask = Task {
            await client.send(OverlayIPCCommand(id: "cancelled-send", kind: .clearAnnotations), waitForAckMs: 2000)
        }
        try await Task.sleep(for: .milliseconds(25))
        sendTask.cancel()
        let cancelResult = await sendTask.value
        #expect(cancelResult.delivered == false)
        #expect(cancelResult.note?.contains("cancelled") == true)
        let leftoverCmds = (try? FileManager.default.contentsOfDirectory(atPath: ipcDir.path))?.filter { $0.hasSuffix(".cmd.json") } ?? []
        #expect(leftoverCmds.isEmpty)
    }

    @Test("MCPServer normalizes @id, rejects empty erase selectors, refreshes card copy, and reports undelivered ok=false")
    @MainActor
    func mcpOverlayIDNormalizationAndErrorHandling() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-mcp-norm-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let ipcDir = tempDir.appendingPathComponent("overlay-ipc", isDirectory: true)
        let notifName = Notification.Name("dev.danslab.zeus.test.mcpnorm.\(UUID().uuidString)")
        let store = ConfigStore(configURL: tempDir.appendingPathComponent("config.json"))
        let controller = AppController(
            configStore: store,
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json"))
        )
        controller.startOverlayIPC(directory: ipcDir, notificationName: notifName)
        defer { controller.stopOverlayIPC() }

        let server = MCPServer(
            configStore: store,
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl")),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json")),
            overlayIPC: OverlayIPCClient(directory: ipcDir, notificationName: notifName, defaultWaitForAckMs: liveOverlayAckTimeoutMs),
            dryRunByDefault: true
        )

        // Annotate Card A with leading '@' ID
        let cardAReq = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"zeus_annotate","arguments":{"x":200,"y":200,"style":"card","label":"Answer A","id":"@card-a"}}}"#
        let cardAPayload = decodeToolPayload(await server.handleLine(cardAReq))
        #expect((cardAPayload?["ok"] as? Bool) == true)
        #expect((cardAPayload?["annotationID"] as? String) == "card-a")
        #expect(controller.annotations.first?.annotationID == "card-a")
        #expect(controller.lastAnswerCardText == "Answer A")

        // Annotate Card B
        let cardBReq = #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"zeus_annotate","arguments":{"x":400,"y":250,"style":"card","label":"Answer B","id":"card-b"}}}"#
        _ = await server.handleLine(cardBReq)
        #expect(controller.lastAnswerCardText == "Answer B")

        // Reject empty '@' id on annotate
        let badAnnotateReq = #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"zeus_annotate","arguments":{"x":100,"y":100,"style":"circle","label":"Bad","id":"@"}}}"#
        let badAnnotateResp = await server.handleLine(badAnnotateReq)
        #expect(badAnnotateResp?.contains("\"isError\":true") == true)
        #expect(controller.annotations.count == 2)

        // Reject empty '@' or whitespace erase selector instead of clearing all annotations
        let badEraseReq = #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"zeus_clear_annotations","arguments":{"id":"@"}}}"#
        let badEraseResp = await server.handleLine(badEraseReq)
        #expect(badEraseResp?.contains("\"isError\":true") == true)
        #expect(controller.annotations.count == 2)

        // Erase Card B -> lastAnswerCardText falls back to Answer A
        let eraseBReq = #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"zeus_clear_annotations","arguments":{"id":"@card-b"}}}"#
        let eraseBPayload = decodeToolPayload(await server.handleLine(eraseBReq))
        #expect((eraseBPayload?["ok"] as? Bool) == true)
        #expect((eraseBPayload?["cleared"] as? Bool) == true)
        #expect((eraseBPayload?["erasedID"] as? String) == "card-b")
        #expect(controller.lastAnswerCardText == "Answer A")

        // Erase Card A using canonical form -> cleared completely
        let eraseAReq = #"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"zeus_clear_annotations","arguments":{"id":"card-a"}}}"#
        _ = await server.handleLine(eraseAReq)
        #expect(controller.annotations.isEmpty)
        #expect(controller.lastAnswerCardText == nil)

        // When overlay receiver is stopped, MCP tools must report ok=false and cleared=false
        controller.stopOverlayIPC()
        let disconnectedServer = MCPServer(
            configStore: store,
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl")),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json")),
            overlayIPC: OverlayIPCClient(directory: tempDir.appendingPathComponent("empty-ipc"), notificationName: notifName, defaultWaitForAckMs: 80),
            dryRunByDefault: true
        )
        let missedAnnotate = decodeToolPayload(await disconnectedServer.handleLine(cardAReq))
        #expect((missedAnnotate?["ok"] as? Bool) == false)
        #expect((missedAnnotate?["deliveredToOverlay"] as? Bool) == false)

        let missedClear = decodeToolPayload(await disconnectedServer.handleLine(#"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"zeus_clear_annotations","arguments":{}}}"#))
        #expect((missedClear?["ok"] as? Bool) == false)
        #expect((missedClear?["cleared"] as? Bool) == false)
        #expect((missedClear?["deliveredToOverlay"] as? Bool) == false)
    }

    @Test("AppController protects update install/relaunch state and cleans up standalone MCP buddy")
    @MainActor
    func appControllerUpdateStateAndBuddyCleanup() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-controller-state-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let session = makeMockSession()
        let apiURL = URL(string: "https://api.github.com/repos/DansiDanutz/ZeusOwn-\(UUID().uuidString)/releases/latest")!
        try MockUpdateURLProtocol.register(url: apiURL, statusCode: 200, jsonObject: [
            "tag_name": "v9.9.9",
            "html_url": "https://github.com/DansiDanutz/Zeus/releases/tag/v9.9.9",
            "assets": [
                ["name": "Zeus-9.9.9-macos-arm64.zip", "browser_download_url": "https://github.com/DansiDanutz/Zeus/releases/download/v9.9.9/Zeus-9.9.9-macos-arm64.zip"],
                ["name": "Zeus-9.9.9-macos-arm64.zip.sha256", "browser_download_url": "https://github.com/DansiDanutz/Zeus/releases/download/v9.9.9/Zeus-9.9.9-macos-arm64.zip.sha256"],
            ],
        ])
        defer { MockUpdateURLProtocol.unregister(url: apiURL) }

        let controller = AppController(
            configStore: ConfigStore(configURL: tempDir.appendingPathComponent("config.json")),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json")),
            updater: ZeusUpdater(apiURL: apiURL, session: session)
        )

        // Installed ready-to-relaunch status must survive checkForUpdates()
        controller.updateStatus = .installedReadyToRelaunch(version: "9.9.9", bundlePath: "/Applications/Zeus.app")
        await controller.checkForUpdates(userInitiated: true)
        #expect(controller.updateStatus == .installedReadyToRelaunch(version: "9.9.9", bundlePath: "/Applications/Zeus.app"))

        // Active download/install status must survive checkForUpdates()
        controller.updateStatus = .downloading(version: "9.9.9")
        await controller.checkForUpdates(userInitiated: true)
        #expect(controller.updateStatus == .downloading(version: "9.9.9"))

        // Standalone MCP annotation starts companion and hides it cleanly once clear delay elapses
        controller.config.showCompanionPointer = true
        let annotation = ScreenAnnotation(style: .circle, logicalX: 300, logicalY: 300, label: "Pulse")
        _ = controller.applyExternalAnnotation(annotation, companionClearDelayMs: 30)
        #expect(controller.companionPoint != nil)
        #expect(controller.buddy.isVisible == true)
        let clock = ContinuousClock()
        let clearDeadline = clock.now + .seconds(15)
        while clock.now < clearDeadline && (controller.companionPoint != nil || controller.buddy.isVisible) {
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(controller.companionPoint == nil)
        #expect(controller.buddy.isVisible == false)
    }
}
