import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Network
import Testing
import UniformTypeIdentifiers
@testable import ZeusBrain
import ZeusCore
@testable import ZeusDesktop
import ZeusMCP

// MARK: - Helpers

private func auditTempDirectory(_ label: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("zeus-audit-\(label)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private final class AuditClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date) {
        self.current = start
    }

    func now() -> Date {
        lock.withLock { current }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }
}

private final class AuditStringBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    func append(_ value: String) {
        lock.withLock { storage.append(value) }
    }

    var values: [String] {
        lock.withLock { storage }
    }
}

private func auditSolidJPEG(
    width: Int = 160,
    height: Int = 90,
    red: CGFloat = 0.1,
    green: CGFloat = 0.8,
    blue: CGFloat = 0.2
) -> Data {
    let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = ctx.makeImage()!
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
    CGImageDestinationFinalize(destination)
    return data as Data
}

private func auditJSON(_ message: URLSessionWebSocketTask.Message) -> [String: Any]? {
    switch message {
    case let .string(text):
        return try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
    case let .data(data):
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    @unknown default:
        return nil
    }
}

private func auditReceive(
    _ ws: URLSessionWebSocketTask,
    timeout: Double = 6
) async throws -> URLSessionWebSocketTask.Message {
    try await withThrowingTaskGroup(of: URLSessionWebSocketTask.Message.self) { group in
        group.addTask { try await ws.receive() }
        group.addTask {
            try await Task.sleep(for: .seconds(timeout))
            throw CancellationError()
        }
        let first = try await group.next()!
        group.cancelAll()
        return first
    }
}

private struct AuditRPCResult {
    let text: String
    let isError: Bool
    let payload: [String: Any]?
}

private func auditCallMCP(
    _ server: MCPServer,
    tool: String,
    arguments: [String: Any]
) async throws -> AuditRPCResult {
    let call: [String: Any] = [
        "jsonrpc": "2.0",
        "id": 1,
        "method": "tools/call",
        "params": ["name": tool, "arguments": arguments],
    ]
    let line = String(data: try JSONSerialization.data(withJSONObject: call), encoding: .utf8)!
    let response = try #require(await server.handleLine(line))
    let rpc = try #require(JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any])
    let result = try #require(rpc["result"] as? [String: Any])
    let content = try #require(result["content"] as? [[String: Any]])
    let text = try #require(content.first?["text"] as? String)
    var payload: [String: Any]?
    if let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] {
        payload = obj
    }
    return AuditRPCResult(text: text, isError: (result["isError"] as? Bool) ?? false, payload: payload)
}

private func auditSampleTranscript(sessionID: String = "audit-movie-session") -> SessionTranscript {
    SessionTranscript(
        sessionID: sessionID,
        goal: "Export the audit report",
        provider: .deepseek,
        model: "deepseek-flash",
        interactionMode: .act,
        reviewMode: .safe,
        startedAt: "2026-12-19T10:00:00Z",
        endedAt: "2026-12-19T10:01:00Z",
        outcome: "completed",
        finalSummary: "Report exported",
        steps: [
            TranscriptStep(
                step: 1,
                timestamp: "2026-12-19T10:00:05Z",
                actionSummary: "click Export",
                risk: "low",
                verdict: "executed",
                logicalX: 420,
                logicalY: 240,
                frameChanged: true,
                latencyMs: 310
            ),
        ]
    )
}

// MARK: - Remote Desktop Auth / Network Hardening

@Suite("RemoteDesktopAuditHardening")
struct RemoteDesktopAuditHardeningTests {
    @Test("Remote desktop defaults to loopback and LAN mode always requires pairing")
    func loopbackDefaultAndLANForcesPairing() throws {
        let config = RemoteDesktopConfiguration()
        #expect(!config.allowLAN)
        #expect(config.effective.requirePairing)

        let lan = RemoteDesktopConfiguration(requirePairing: false, allowLAN: true)
        #expect(lan.requirePairing)
        #expect(lan.effective.requirePairing)

        let legacy = #"{"enabled":true,"port":8790,"remoteScale":1280,"fps":12,"codec":"jpeg","requirePairing":true,"allowRemoteInput":true}"#
        let decodedLegacy = try JSONDecoder().decode(RemoteDesktopConfiguration.self, from: Data(legacy.utf8))
        #expect(!decodedLegacy.allowLAN)

        let lanJSON = #"{"allowLAN":true,"requirePairing":false}"#
        let decodedLAN = try JSONDecoder().decode(RemoteDesktopConfiguration.self, from: Data(lanJSON.utf8))
        #expect(decodedLAN.allowLAN)
        #expect(decodedLAN.requirePairing)
    }

    @Test("Origin validation blocks cross-site WebSocket hijacking")
    func originValidation() {
        #expect(RemoteDesktopServer.originMatches(origin: "http://127.0.0.1:8790", hostHeader: "127.0.0.1:8790", boundPort: 8790))
        #expect(RemoteDesktopServer.originMatches(origin: "http://localhost:8790", hostHeader: "localhost:8790", boundPort: 8790))
        #expect(!RemoteDesktopServer.originMatches(origin: "http://evil.example", hostHeader: "127.0.0.1:8790", boundPort: 8790))
        #expect(!RemoteDesktopServer.originMatches(origin: "http://127.0.0.1:9999", hostHeader: "127.0.0.1:8790", boundPort: 8790))
        #expect(!RemoteDesktopServer.originMatches(origin: "http://localhost:8790", hostHeader: "127.0.0.1:8790", boundPort: 8790))
        #expect(!RemoteDesktopServer.originMatches(origin: "null", hostHeader: "127.0.0.1:8790", boundPort: 8790))
        #expect(!RemoteDesktopServer.originMatches(origin: "file:///tmp/player.html", hostHeader: "127.0.0.1:8790", boundPort: 8790))
        #expect(RemoteDesktopServer.originMatches(origin: "http://127.0.0.1:8790", hostHeader: nil, boundPort: 8790))
        #expect(!RemoteDesktopServer.originMatches(origin: "http://192.168.1.44:8790", hostHeader: nil, boundPort: 8790))
        #expect(RemoteDesktopServer.originMatches(origin: "http://[::1]:8790", hostHeader: "[::1]:8790", boundPort: 8790))
    }

    @Test("WebSocket parser rejects oversized frames and HTTP headers are capped")
    func frameParserAndHeaderCap() {
        #expect(RemoteDesktopServer.maximumHTTPHeaderBytes == 16 * 1024)

        var oversizedHeader = Data([0x82, 127])
        let oversized = UInt64(RemoteDesktopServer.maximumWebSocketPayloadBytes) + 1
        for shift in stride(from: 56, through: 0, by: -8) {
            oversizedHeader.append(UInt8((oversized >> UInt64(shift)) & 0xFF))
        }
        var oversizedBuffer = oversizedHeader
        switch RemoteDesktopServer.parseWebSocketFrame(from: &oversizedBuffer) {
        case .invalid:
            break
        default:
            Issue.record("Expected oversized WebSocket frame to be invalid")
        }

        var small = Data([0x81, 2, 0x68, 0x69])
        switch RemoteDesktopServer.parseWebSocketFrame(from: &small) {
        case let .frame(frame):
            #expect(frame.opcode == 0x1)
            #expect(String(decoding: frame.payload, as: UTF8.self) == "hi")
        default:
            Issue.record("Expected valid text frame")
        }
    }

    @Test("Failed pairing attempts rotate the code, lock out and disconnect the client")
    func authLockoutRotatesCode() async throws {
        let clock = AuditClock(Date(timeIntervalSince1970: 1_700_000_000))
        let server = RemoteDesktopServer(
            configuration: RemoteDesktopConfiguration(
                enabled: true,
                port: 0,
                remoteScale: 64,
                fps: 5,
                codec: .jpeg,
                requirePairing: true,
                allowRemoteInput: false
            ),
            pairingCode: RemotePairingCode(code: "111111"),
            pairingCodeTTL: 3600,
            maxFailedAuthAttempts: 3,
            lockoutBaseSeconds: 5,
            now: { clock.now() }
        )
        let endpoint = try await server.start()
        defer { server.stop() }
        let session = URLSession(configuration: .ephemeral)
        let ws = session.webSocketTask(with: URL(string: endpoint.streamURLString)!)
        ws.resume()
        defer { ws.cancel(with: .normalClosure, reason: nil) }

        let hello = auditJSON(try await auditReceive(ws))
        #expect(hello?["type"] as? String == "auth_required")

        for attempt in 1...3 {
            try await ws.send(.string(#"{"type":"auth","code":"000000"}"#))
            let message = auditJSON(try await auditReceive(ws))
            #expect(message?["type"] as? String == "auth_failed")
            let error = (message?["error"] as? String) ?? ""
            if attempt < 3 {
                #expect(error.contains("Wrong pairing code"))
            } else {
                #expect(error.contains("rotated"))
            }
        }

        var disconnected = false
        for _ in 0..<60 {
            if server.status().connectedClients == 0 {
                disconnected = true
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(disconnected)

        let rotated = server.status().pairingCode
        #expect(rotated != "111111")
        #expect(rotated.count == 6)

        let ws2 = session.webSocketTask(with: URL(string: endpoint.streamURLString)!)
        ws2.resume()
        defer { ws2.cancel(with: .normalClosure, reason: nil) }
        _ = try await auditReceive(ws2)
        try await ws2.send(.string("{\"type\":\"auth\",\"code\":\"\(rotated)\"}"))
        let locked = auditJSON(try await auditReceive(ws2))
        #expect(locked?["type"] as? String == "auth_failed")
        let lockedError = (locked?["error"] as? String) ?? ""
        #expect(lockedError.contains("Too many attempts"))

        clock.advance(by: 6)
        try await ws2.send(.string("{\"type\":\"auth\",\"code\":\"\(rotated)\"}"))
        let paired = auditJSON(try await auditReceive(ws2))
        #expect(paired?["type"] as? String == "paired")
    }

    @Test("Pairing code rotates after its TTL and rejected old codes stop working")
    func pairingCodeTTL() async throws {
        let clock = AuditClock(Date(timeIntervalSince1970: 1_700_000_000))
        let changes = AuditStringBox()
        let server = RemoteDesktopServer(
            configuration: RemoteDesktopConfiguration(
                enabled: true,
                port: 0,
                remoteScale: 64,
                fps: 5,
                codec: .jpeg,
                requirePairing: true,
                allowRemoteInput: false
            ),
            pairingCode: RemotePairingCode(code: "222222"),
            pairingCodeTTL: 60,
            now: { clock.now() }
        )
        server.onPairingCodeChanged = { changes.append($0) }
        let endpoint = try await server.start()
        defer { server.stop() }
        #expect(server.status().pairingCode == "222222")

        clock.advance(by: 61)
        let rotated = server.status().pairingCode
        #expect(rotated != "222222")
        #expect(rotated.count == 6)
        #expect(changes.values.last == rotated)

        let session = URLSession(configuration: .ephemeral)
        let ws = session.webSocketTask(with: URL(string: endpoint.streamURLString)!)
        ws.resume()
        defer { ws.cancel(with: .normalClosure, reason: nil) }
        _ = try await auditReceive(ws)
        try await ws.send(.string(#"{"type":"auth","code":"222222"}"#))
        let rejected = auditJSON(try await auditReceive(ws))
        #expect(rejected?["type"] as? String == "auth_failed")

        try await ws.send(.string("{\"type\":\"auth\",\"code\":\"\(rotated)\"}"))
        let paired = auditJSON(try await auditReceive(ws))
        #expect(paired?["type"] as? String == "paired")
    }

    @Test("Remote input events execute in arrival order even when handlers vary in latency")
    func remoteInputOrdering() async throws {
        let server = RemoteDesktopServer(
            configuration: RemoteDesktopConfiguration(
                enabled: true,
                port: 0,
                remoteScale: 64,
                fps: 5,
                codec: .jpeg,
                requirePairing: true,
                allowRemoteInput: true
            ),
            pairingCode: RemotePairingCode(code: "333333"),
            pairingCodeTTL: 3600,
            now: { Date(timeIntervalSince1970: 1_700_000_000) }
        )
        let order = AuditStringBox()
        server.onInput = { event in
            switch event.kind {
            case .click:
                try? await Task.sleep(for: .milliseconds(250))
                order.append("click")
            case .type:
                order.append("type")
            default:
                order.append(event.kind.rawValue)
            }
            return true
        }
        let endpoint = try await server.start()
        defer { server.stop() }
        let session = URLSession(configuration: .ephemeral)
        let ws = session.webSocketTask(with: URL(string: endpoint.streamURLString)!)
        ws.resume()
        defer { ws.cancel(with: .normalClosure, reason: nil) }
        let hello = auditJSON(try await auditReceive(ws))
        #expect(hello?["type"] as? String == "auth_required")
        try await ws.send(.string(#"{"type":"auth","code":"333333"}"#))
        let paired = auditJSON(try await auditReceive(ws))
        #expect(paired?["type"] as? String == "paired")

        try await ws.send(.string(#"{"type":"input","event":{"kind":"click","x":0.2,"y":0.2}}"#))
        try await ws.send(.string(#"{"type":"input","event":{"kind":"type","text":"abc"}}"#))

        var acks = 0
        while acks < 2 {
            let message = auditJSON(try await auditReceive(ws, timeout: 4))
            if message?["type"] as? String == "input_ack" { acks += 1 }
        }
        #expect(acks == 2)
        #expect(order.values == ["click", "type"])
    }

    @Test("Remote Desktop hints expose Tailscale HTTPS guidance")
    func remoteHints() {
        #expect(RemoteDesktopHints.tailscaleServeCommand(port: 8790) == "tailscale serve --bg http://127.0.0.1:8790")
        let lanHints = RemoteDesktopHints.hintLines(port: 8790, allowsLAN: true)
        #expect(lanHints.contains { $0.contains("plain HTTP") })
        #expect(lanHints.contains { $0.contains("tailscale serve --bg http://127.0.0.1:8790") })
        #expect(lanHints.contains { $0.contains("http://127.0.0.1:8790/") })
        let loopbackHints = RemoteDesktopHints.hintLines(port: 8790, allowsLAN: false)
        #expect(!loopbackHints.contains { $0.contains("plain HTTP") })
        #expect(loopbackHints.contains { $0.contains("--lan") })
    }
}

// MARK: - Remote Input Safety Gate + Audit

@Suite("RemoteInputSafety")
struct RemoteInputSafetyTests {
    @Test("SafetyGate blocks destructive remote input and honours Guide and review modes")
    func safetyGateForRemoteInput() {
        let point = CGPoint(x: 100, y: 100)
        let context = WindowContextSnapshot()

        let click = RemoteDesktopInputDriver.evaluateSafety(
            event: RemoteInputEvent(kind: .click, x: 0.5, y: 0.5),
            point: point,
            context: context,
            interactionMode: .act,
            reviewMode: .safe,
            allowDestructiveInNeverMode: false
        )
        #expect(click.shouldExecute)
        #expect(click.risk == .low)

        let quit = RemoteDesktopInputDriver.evaluateSafety(
            event: RemoteInputEvent(kind: .key, key: "cmd+q"),
            point: point,
            context: context,
            interactionMode: .act,
            reviewMode: .safe,
            allowDestructiveInNeverMode: false
        )
        #expect(quit.risk == .destructive)
        #expect(!quit.shouldExecute)
        if case .confirm = quit.verdict {} else {
            Issue.record("Expected cmd+q to require confirmation in safe mode")
        }

        let secure = WindowContextSnapshot(focusedRole: "AXSecureTextField", isSecureTextFieldFocused: true)
        let passwordKey = RemoteDesktopInputDriver.evaluateSafety(
            event: RemoteInputEvent(kind: .key, key: "a"),
            point: nil,
            context: secure,
            interactionMode: .act,
            reviewMode: .safe,
            allowDestructiveInNeverMode: false
        )
        #expect(passwordKey.risk == .destructive)
        #expect(!passwordKey.shouldExecute)

        let guide = RemoteDesktopInputDriver.evaluateSafety(
            event: RemoteInputEvent(kind: .click, x: 0.5, y: 0.5),
            point: point,
            context: context,
            interactionMode: .guide,
            reviewMode: .safe,
            allowDestructiveInNeverMode: false
        )
        #expect(!guide.shouldExecute)
        if case .dryRunPreview = guide.verdict {} else {
            Issue.record("Expected Guide mode to dry-run remote input")
        }

        let moveAlways = RemoteDesktopInputDriver.evaluateSafety(
            event: RemoteInputEvent(kind: .move, x: 0.5, y: 0.5),
            point: point,
            context: context,
            interactionMode: .act,
            reviewMode: .always,
            allowDestructiveInNeverMode: false
        )
        #expect(moveAlways.shouldExecute)

        let neverBlocked = RemoteDesktopInputDriver.evaluateSafety(
            event: RemoteInputEvent(kind: .type, text: "rm -rf /tmp/x"),
            point: nil,
            context: context,
            interactionMode: .act,
            reviewMode: .never,
            allowDestructiveInNeverMode: false
        )
        #expect(neverBlocked.risk == .destructive)
        #expect(!neverBlocked.shouldExecute)

        let neverAllowed = RemoteDesktopInputDriver.evaluateSafety(
            event: RemoteInputEvent(kind: .type, text: "rm -rf /tmp/x"),
            point: nil,
            context: context,
            interactionMode: .act,
            reviewMode: .never,
            allowDestructiveInNeverMode: true
        )
        #expect(neverAllowed.shouldExecute)
    }

    @Test("Remote input driver writes blocked and executed events to the audit log")
    func auditTrail() async throws {
        let directory = try auditTempDirectory("remote-audit")
        defer { try? FileManager.default.removeItem(at: directory) }
        let logURL = directory.appendingPathComponent("audit.jsonl")
        let audit = AuditLogger(logURL: logURL)
        let geometry = DisplayGeometry(logicalWidth: 1920, logicalHeight: 1080)
        let driver = RemoteDesktopInputDriver(
            geometryProvider: { geometry },
            contextProvider: { WindowContextSnapshot() },
            interactionMode: .act,
            reviewMode: .safe,
            allowDestructiveInNeverMode: false,
            auditLogger: audit,
            sessionID: "remote-audit-test"
        )

        let executed = await driver.handle(RemoteInputEvent(kind: .click, x: 0.5, y: 0.5))
        let blocked = await driver.handle(RemoteInputEvent(kind: .key, key: "cmd+q"))
        #expect(!blocked)

        let logText = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        let entries: [[String: Any]] = logText
            .split(separator: "\n")
            .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        #expect(entries.count >= 2)
        #expect(entries.contains { ($0["sessionID"] as? String) == "remote-audit-test" && ($0["verdict"] as? String) == "blocked" })
        #expect(entries.contains { ($0["sessionID"] as? String) == "remote-audit-test" && (($0["action"] as? String) ?? "").lowercased().contains("cmd+q") })
        _ = executed
    }
}

// MARK: - MCP Remote / Movie Confinement + Exporter Destination

@Suite("MCPAndMovieHardening")
struct MCPAndMovieHardeningTests {
    @Test("MCP remote refuses to start in dry-run or Guide mode")
    func remoteRefusesDryRunAndGuide() async throws {
        let directory = try auditTempDirectory("mcp-remote-modes")
        defer { try? FileManager.default.removeItem(at: directory) }
        let configURL = directory.appendingPathComponent("config.json")

        let dryStore = ConfigStore(configURL: configURL)
        var dry = ZeusConfig()
        dry.reviewMode = .dryRun
        try dryStore.save(dry)
        let dryServer = MCPServer(configStore: dryStore, capturer: SyntheticScreenCapture(), historyStore: HistoryStore(directory: directory))
        let dryResult = try await auditCallMCP(dryServer, tool: "zeus_remote", arguments: ["action": "start"])
        #expect(dryResult.isError)
        #expect(dryResult.text.contains("dry-run or Guide mode"))

        let guideStore = ConfigStore(configURL: configURL)
        var guide = ZeusConfig()
        guide.interactionMode = .guide
        try guideStore.save(guide)
        let guideServer = MCPServer(configStore: guideStore, capturer: SyntheticScreenCapture(), historyStore: HistoryStore(directory: directory))
        let guideResult = try await auditCallMCP(guideServer, tool: "zeus_remote", arguments: ["action": "start"])
        #expect(guideResult.isError)
        #expect(guideResult.text.contains("dry-run or Guide mode"))
    }

    @Test("MCP remote always requires pairing even when require_pairing is false")
    func remoteIgnoresRequirePairingFalse() async throws {
        let directory = try auditTempDirectory("mcp-remote-pairing")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigStore(configURL: directory.appendingPathComponent("config.json"))
        let server = MCPServer(configStore: store, capturer: SyntheticScreenCapture(), historyStore: HistoryStore(directory: directory))
        let start = try await auditCallMCP(server, tool: "zeus_remote", arguments: [
            "action": "start",
            "port": 0,
            "require_pairing": false,
            "allow_remote_input": false,
            "allow_lan": true,
        ])
        defer {
            Task { _ = try? await auditCallMCP(server, tool: "zeus_remote", arguments: ["action": "stop"]) }
        }
        #expect(!start.isError)
        let payload = try #require(start.payload)
        #expect(payload["ok"] as? Bool == true)
        #expect(payload["pairingRequired"] as? Bool == true)
        #expect(payload["allowLAN"] as? Bool == false)
        #expect(((payload["pairingCode"] as? String) ?? "").count == 6)
        #expect(((payload["port"] as? Int) ?? 0) > 0)
        let stop = try await auditCallMCP(server, tool: "zeus_remote", arguments: ["action": "stop"])
        #expect(!stop.isError)
    }

    @Test("MCP movie confines output to ~/Movies/Zeus and validates audio paths")
    func moviePathConfinement() async throws {
        let root = try auditTempDirectory("mcp-movie-paths")
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home", isDirectory: true)
        let movies = home.appendingPathComponent("Movies/Zeus", isDirectory: true)
        try FileManager.default.createDirectory(at: movies, withIntermediateDirectories: true)
        let transcripts = root.appendingPathComponent("transcripts", isDirectory: true)
        try auditSampleTranscript().save(to: transcripts)

        let server = MCPServer(
            configStore: ConfigStore(configURL: root.appendingPathComponent("config.json")),
            historyStore: HistoryStore(directory: transcripts),
            homeDirectory: home,
            moviesDirectory: movies
        )

        let outside = try await auditCallMCP(server, tool: "zeus_movie", arguments: ["output": "/tmp/zeus-escape.mov"])
        #expect(outside.isError)
        #expect(outside.text.contains("inside ~/Movies/Zeus"))

        let traversal = try await auditCallMCP(server, tool: "zeus_movie", arguments: ["output": "../escape.mov"])
        #expect(traversal.isError)
        #expect(traversal.text.contains("`..`"))

        let wrongExtension = try await auditCallMCP(server, tool: "zeus_movie", arguments: ["output": "clip.txt"])
        #expect(wrongExtension.isError)
        #expect(wrongExtension.text.contains(".mov"))

        let target = home.appendingPathComponent("target.mov")
        FileManager.default.createFile(atPath: target.path, contents: Data())
        let link = movies.appendingPathComponent("link.mov")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let symlink = try await auditCallMCP(server, tool: "zeus_movie", arguments: ["output": "link.mov"])
        #expect(symlink.isError)
        #expect(symlink.text.lowercased().contains("symlink"))

        let outsideAudio = root.appendingPathComponent("outside.wav")
        FileManager.default.createFile(atPath: outsideAudio.path, contents: Data())
        let audioOutside = try await auditCallMCP(server, tool: "zeus_movie", arguments: [
            "output": movies.appendingPathComponent("audio-out.mov").path,
            "audio_path": outsideAudio.path,
            "seconds_per_step": 0.4,
        ])
        #expect(audioOutside.isError)
        #expect(audioOutside.text.contains("inside your home directory"))

        let audioTraversal = try await auditCallMCP(server, tool: "zeus_movie", arguments: [
            "output": movies.appendingPathComponent("audio-out.mov").path,
            "audio_path": "../outside.wav",
            "seconds_per_step": 0.4,
        ])
        #expect(audioTraversal.isError)
        #expect(audioTraversal.text.contains("`..`"))

        let ok = try await auditCallMCP(server, tool: "zeus_movie", arguments: [
            "output": movies.appendingPathComponent("ok.mov").path,
            "seconds_per_step": 0.4,
        ])
        #expect(!ok.isError)
        let payload = try #require(ok.payload)
        #expect(payload["ok"] as? Bool == true)
        let outputPath = try #require(payload["output"] as? String)
        #expect(FileManager.default.fileExists(atPath: outputPath))
    }

    @Test("Movie exporter refuses a directory destination instead of deleting it")
    func exporterRefusesDirectoryDestination() async throws {
        let directory = try auditTempDirectory("movie-dir-destination")
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("out.mov", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        do {
            _ = try await SessionMovieExporter.export(MovieExportRequest(
                transcript: auditSampleTranscript(),
                outputURL: destination,
                secondsPerStep: 0.4,
                titleDurationSeconds: 0.4,
                fps: 10,
                width: 160,
                height: 90
            ))
            Issue.record("Expected destinationNotAFile")
        } catch let error as MovieExportError {
            if case .destinationNotAFile = error {} else {
                Issue.record("Unexpected error: \(error)")
            }
        }
        #expect(FileManager.default.fileExists(atPath: destination.path))
    }

    @Test("Movie exporter rejects a symlink destination without deleting the target")
    func exporterRejectsSymlinkDestination() async throws {
        let directory = try auditTempDirectory("movie-symlink-destination")
        defer { try? FileManager.default.removeItem(at: directory) }
        let target = directory.appendingPathComponent("target.txt")
        FileManager.default.createFile(atPath: target.path, contents: Data("keep".utf8))
        let link = directory.appendingPathComponent("out.mov")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        do {
            _ = try await SessionMovieExporter.export(MovieExportRequest(
                transcript: auditSampleTranscript(),
                outputURL: link,
                secondsPerStep: 0.4,
                titleDurationSeconds: 0.4,
                fps: 10,
                width: 160,
                height: 90
            ))
            Issue.record("Expected destinationNotAFile")
        } catch let error as MovieExportError {
            if case .destinationNotAFile = error {} else {
                Issue.record("Unexpected error: \(error)")
            }
        }
        #expect(FileManager.default.fileExists(atPath: target.path))
        #expect((try? String(contentsOf: target, encoding: .utf8)) == "keep")
    }

    @Test("Recorded step screenshots persist with owner-only permissions and replay in movie export")
    func sessionFramesReplayInMovie() async throws {
        let root = try auditTempDirectory("session-frame-movie")
        defer { try? FileManager.default.removeItem(at: root) }
        var transcript = SessionTranscript(
            sessionID: "frame-session",
            goal: "Frame replay",
            provider: .demo,
            model: "demo",
            interactionMode: .act,
            reviewMode: .never,
            outcome: "completed",
            steps: [
                TranscriptStep(step: 1, actionSummary: "click 500 300", risk: "low", verdict: "executed"),
                TranscriptStep(step: 2, actionSummary: "done", risk: "low", verdict: "executed"),
            ]
        )
        let attached = try transcript.attachFrames([1: auditSolidJPEG()], in: root)
        #expect(attached == 1)
        #expect(transcript.steps[0].frameFile == "step-1.jpg")
        #expect(transcript.steps[1].frameFile == nil)
        try transcript.save(to: root)

        let loaded = try SessionTranscript.load(sessionID: "frame-session", from: root)
        #expect(loaded.steps[0].frameFile == "step-1.jpg")
        let framesDir = SessionTranscript.framesDirectory(for: "frame-session", in: root)
        let frameURL = framesDir.appendingPathComponent("step-1.jpg")
        let fileMode = ((try FileManager.default.attributesOfItem(atPath: frameURL.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o777
        let dirMode = ((try FileManager.default.attributesOfItem(atPath: framesDir.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o777
        #expect(fileMode == 0o600)
        #expect(dirMode == 0o700)

        let output = root.appendingPathComponent("frames.mov")
        let result = try await SessionMovieExporter.export(MovieExportRequest(
            transcript: loaded,
            outputURL: output,
            sessionsDirectory: root,
            secondsPerStep: 0.4,
            titleDurationSeconds: 0.4,
            fps: 10,
            width: 160,
            height: 90
        ))
        #expect(result.liveFrameCount == 1)
        #expect(FileManager.default.fileExists(atPath: output.path))
    }

    @Test("Session frame paths reject traversal and prune with their transcript")
    func sessionFramesTraversalAndPrune() async throws {
        let root = try auditTempDirectory("session-frame-prune")
        defer { try? FileManager.default.removeItem(at: root) }
        let framesDir = SessionTranscript.framesDirectory(for: "prune-session", in: root)
        try FileManager.default.createDirectory(at: framesDir, withIntermediateDirectories: true)
        try auditSolidJPEG().write(to: root.appendingPathComponent("escape.jpg"))
        try auditSolidJPEG().write(to: framesDir.appendingPathComponent("step-1.jpg"))

        let transcript = SessionTranscript(
            sessionID: "prune-session",
            goal: "Traversal",
            provider: .demo,
            model: "demo",
            interactionMode: .act,
            reviewMode: .never,
            steps: [TranscriptStep(step: 1, actionSummary: "click", risk: "low", verdict: "executed", frameFile: "../escape.jpg")]
        )
        try transcript.save(to: root)
        let output = root.appendingPathComponent("traversal.mov")
        let result = try await SessionMovieExporter.export(MovieExportRequest(
            transcript: transcript,
            outputURL: output,
            sessionsDirectory: root,
            secondsPerStep: 0.4,
            titleDurationSeconds: 0.4,
            fps: 10,
            width: 160,
            height: 90
        ))
        #expect(result.liveFrameCount == 0)
        #expect(FileManager.default.fileExists(atPath: framesDir.appendingPathComponent("step-1.jpg").path))

        let transcriptURL = SessionTranscript.fileURL(for: transcript.sessionID, in: root)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: transcriptURL.path)
        let newer = SessionTranscript(
            sessionID: "prune-newer",
            goal: "Newer",
            provider: .demo,
            model: "demo",
            interactionMode: .act,
            reviewMode: .never
        )
        try newer.save(to: root, maxRetainedFiles: 1)
        #expect(!FileManager.default.fileExists(atPath: transcriptURL.path))
        #expect(!FileManager.default.fileExists(atPath: framesDir.path))
    }
}

// MARK: - SQLite Permissions

@Suite("SQLiteHistoryPermissions")
struct SQLiteHistoryPermissionsTests {
    @Test("SQLite history database and directory are owner-only")
    func ownerOnlyPermissions() throws {
        let root = try auditTempDirectory("sqlite-perms")
        defer { try? FileManager.default.removeItem(at: root) }
        let privateDir = root.appendingPathComponent("private", isDirectory: true)
        let dbURL = privateDir.appendingPathComponent("history.sqlite3")
        let store = try SQLiteHistoryStore(url: dbURL)
        defer { store.close() }

        let attrs = try FileManager.default.attributesOfItem(atPath: dbURL.path)
        let dirAttrs = try FileManager.default.attributesOfItem(atPath: privateDir.path)
        let fileMode = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        let dirMode = (dirAttrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        #expect(fileMode & 0o777 == 0o600)
        #expect(dirMode & 0o777 == 0o700)
    }
}

// MARK: - PR #5 Codex P2 Regression Tests

@Suite("PR5CodexP2Hardening")
struct PR5CodexP2HardeningTests {
    @Test("RemoteDesktopServer ignores non-terminal listener states and handles terminal states")
    func listenerStartupTransitionIgnoresWaiting() {
        #expect(RemoteDesktopServer.startupAction(for: .setup) == .ignore)
        #expect(RemoteDesktopServer.startupAction(for: .waiting(.posix(.EADDRINUSE))) == .ignore)
        #expect(RemoteDesktopServer.startupAction(for: .ready) == .ready)
        #expect(RemoteDesktopServer.startupAction(for: .cancelled) == .cancelled)
        if case .failed = RemoteDesktopServer.startupAction(for: .failed(.posix(.EACCES))) {
            // expected
        } else {
            Issue.record("Expected .failed transition for NWListener.State.failed")
        }
    }

    @Test("RemoteDesktopServer browser player preserves shifted printable characters and shortcut modifiers")
    func playerKeyboardPreservesPrintableAndShift() {
        let html = RemoteDesktopServer.playerHTML
        #expect(html.contains("if (['Shift', 'Control', 'Alt', 'Meta', 'CapsLock', 'Dead'].includes(event.key)) return;"))
        #expect(html.contains("if (!event.metaKey && !event.ctrlKey && !event.altKey && event.key.length === 1)"))
        #expect(html.contains("sendInput({ kind: 'type', text: event.key });"))
        #expect(html.contains("if (event.shiftKey) parts.push('shift');"))
    }

    @Test("RemoteDesktopInputDriver rejects oversized and non-finite scroll deltas and logs blocked audit entry")
    func scrollDeltaValidationRejectsOverflowAndNonFinite() async throws {
        #expect(RemoteDesktopInputDriver.validatedScrollDeltas(deltaX: 2_147_483_648, deltaY: 0) == nil)
        #expect(RemoteDesktopInputDriver.validatedScrollDeltas(deltaX: 0, deltaY: -2_147_483_649) == nil)
        #expect(RemoteDesktopInputDriver.validatedScrollDeltas(deltaX: .nan, deltaY: 10) == nil)
        #expect(RemoteDesktopInputDriver.validatedScrollDeltas(deltaX: 10, deltaY: .infinity) == nil)
        let valid = RemoteDesktopInputDriver.validatedScrollDeltas(deltaX: -5_000, deltaY: 5_000)
        #expect(valid?.deltaX == -5_000)
        #expect(valid?.deltaY == 5_000)

        let root = try auditTempDirectory("scroll-block")
        defer { try? FileManager.default.removeItem(at: root) }
        let auditURL = root.appendingPathComponent("audit.jsonl")
        let audit = AuditLogger(logURL: auditURL)
        let driver = RemoteDesktopInputDriver(
            geometryProvider: { DisplayGeometry(logicalOriginX: 0, logicalOriginY: 0, logicalWidth: 1440, logicalHeight: 900, pixelWidth: 1440, pixelHeight: 900, backingScaleFactor: 1) },
            contextProvider: { WindowContextSnapshot() },
            interactionMode: .act,
            reviewMode: .safe,
            auditLogger: audit,
            sessionID: "remote-scroll-test"
        )
        let ok = await driver.handle(RemoteInputEvent(kind: .scroll, deltaX: 0, deltaY: 2_147_483_648))
        #expect(ok == false)
        let logText = (try? String(contentsOf: auditURL, encoding: .utf8)) ?? ""
        let entries: [[String: Any]] = logText
            .split(separator: "\n")
            .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        #expect(entries.contains { ($0["sessionID"] as? String) == "remote-scroll-test" && ($0["verdict"] as? String) == "blocked" })
    }

    @Test("SessionMovieExporter aborts readiness waits on failed or cancelled writer states")
    func movieExporterAbortsOnFailedOrCancelledWriter() {
        #expect(SessionMovieExporter.shouldAbortReadinessWait(status: .failed) == true)
        #expect(SessionMovieExporter.shouldAbortReadinessWait(status: .cancelled) == true)
        #expect(SessionMovieExporter.shouldAbortReadinessWait(status: .writing) == false)
        #expect(SessionMovieExporter.shouldAbortReadinessWait(status: .completed) == false)
        #expect(SessionMovieExporter.shouldAbortReadinessWait(status: .unknown) == false)
    }
}
