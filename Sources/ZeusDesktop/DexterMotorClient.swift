import CoreGraphics
import Foundation
import ZeusCore

public enum DexterClientError: Error, LocalizedError, Sendable, Equatable {
    case invalidURL(String)
    case protocolError(String)
    case connectionFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidURL(msg): msg
        case let .protocolError(msg): msg
        case let .connectionFailed(msg): msg
        }
    }
}

public struct DexterServerConfig: Sendable, Equatable {
    public let protocolVersion: Int
    public let controlHz: Int
    public let combineName: String

    public init(protocolVersion: Int, controlHz: Int, combineName: String) {
        self.protocolVersion = protocolVersion
        self.controlHz = controlHz
        self.combineName = combineName
    }
}

/// Native Swift WebSocket client for Steelman Labs' **Dexter-1-0.8B** (`dexter-server`)
/// low-latency vision-language-action pointer daemon (`ws://` or `wss://host:port/ws`, v106 protocol).
public actor DexterMotorClient {
    public static let expectedProtocolVersion = 106

    public init() {}

    /// Strictly validates a Dexter WebSocket endpoint, rejecting credentials embedded in the URL.
    public static func validateURL(_ rawURL: String) throws -> URL {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "ws" || scheme == "wss",
              let host = components.host, !host.isEmpty else {
            throw DexterClientError.invalidURL("Dexter URL must use ws:// or wss:// with a valid host (for example ws://127.0.0.1:8765/ws).")
        }
        guard components.user == nil && components.password == nil && !trimmed.contains("@") else {
            throw DexterClientError.invalidURL("Dexter URL must not embed credentials.")
        }
        var normalized = components
        if normalized.path.isEmpty || normalized.path == "/" {
            normalized.path = "/ws"
        }
        guard normalized.path == "/ws",
              normalized.query == nil,
              normalized.fragment == nil,
              let finalURL = normalized.url else {
            throw DexterClientError.invalidURL("dexter-server only accepts the /ws path without query parameters.")
        }
        return finalURL
    }

    public static func encodeConfigFrame() throws -> String {
        let payload: [String: Any] = [
            "type": "config",
            "protocol_version": expectedProtocolVersion,
            "platform": "darwin",
            "client": "zeus-\(zeusVersion)",
            "features": [] as [String],
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        return String(decoding: data, as: UTF8.self)
    }

    public static func parseServerConfig(from data: Data) throws -> DexterServerConfig {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = (obj["protocol_version"] as? NSNumber)?.intValue,
              let controlHz = (obj["control_hz"] as? NSNumber)?.intValue,
              let combine = obj["combine"] as? [String: Any],
              let combineName = combine["name"] as? String,
              version == expectedProtocolVersion,
              controlHz > 0,
              combineName == "play_steps" else {
            throw DexterClientError.protocolError("Unexpected dexter-server handshake; expected v\(expectedProtocolVersion) play_steps configuration.")
        }
        return DexterServerConfig(protocolVersion: version, controlHz: controlHz, combineName: combineName)
    }

    /// Probes `dexter-server` handshake latency & readiness without leaving the WebSocket open.
    public static func probe(
        rawURL: String,
        apiKey: String? = nil,
        timeoutSeconds: Double = 3.0
    ) async -> Result<String, DexterClientError> {
        let url: URL
        do {
            url = try validateURL(rawURL)
        } catch let err as DexterClientError {
            return .failure(err)
        } catch {
            return .failure(.invalidURL(error.localizedDescription))
        }

        let start = ContinuousClock.now
        var request = URLRequest(url: url)
        request.timeoutInterval = max(1.0, timeoutSeconds)
        if let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }

        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.connectionProxyDictionary = url.host == "127.0.0.1" || url.host == "localhost" ? [:] : nil
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let task = session.webSocketTask(with: request)
        task.resume()
        defer { task.cancel(with: .goingAway, reason: nil) }

        do {
            let hello = try encodeConfigFrame()
            try await task.send(.string(hello))
            let message = try await withThrowingTaskGroup(of: URLSessionWebSocketTask.Message.self) { group in
                group.addTask {
                    try await task.receive()
                }
                group.addTask {
                    try await Task.sleep(for: .milliseconds(Int(max(1.0, timeoutSeconds) * 1000)))
                    throw DexterClientError.connectionFailed("Timed out waiting for dexter-server handshake.")
                }
                let first = try await group.next()!
                group.cancelAll()
                return first
            }

            let rawData: Data
            switch message {
            case let .data(d): rawData = d
            case let .string(s): rawData = Data(s.utf8)
            @unknown default: throw DexterClientError.protocolError("Unsupported WebSocket frame.")
            }
            let serverCfg = try parseServerConfig(from: rawData)
            let ms = Int(start.elapsedMilliseconds.rounded())
            return .success("Dexter v\(serverCfg.protocolVersion) ready (\(serverCfg.controlHz) Hz, \(ms) ms)")
        } catch let err as DexterClientError {
            return .failure(err)
        } catch {
            return .failure(.connectionFailed("Unable to reach dexter-server: \(error.localizedDescription)"))
        }
    }

    /// Streams desktop frame + pointer requests to a running `dexter-server` (`ws://.../ws`)
    /// and dispatches low-latency cursor trajectory steps until `done` or cancellation.
    public static func executePointerGoal(
        instruction: String,
        rawURL: String,
        apiKey: String? = nil,
        capturer: ScreenCapturing,
        inputDriver: DesktopInputDriver,
        maxSteps: Int = 24
    ) async throws -> String {
        let url = try validateURL(rawURL)
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        if let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }

        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let socket = session.webSocketTask(with: request)
        socket.resume()
        defer { socket.cancel(with: .normalClosure, reason: nil) }

        try await socket.send(.string(try encodeConfigFrame()))
        _ = try await socket.receive()

        let sessionID = UUID().uuidString
        for step in 1...max(1, maxSteps) {
            try Task.checkCancellation()
            let frame = try await capturer.capture(maxDimension: 960, blackoutBundleIDs: defaultPrivacyBlackoutBundleIDs)
            let jpeg = CoordinateGridOverlay.jpegData(for: frame, drawGrid: false)
            let reqPayload: [String: Any] = [
                "type": "step",
                "session_id": sessionID,
                "step": step,
                "instruction": instruction,
                "image_base64": jpeg.base64EncodedString(),
                "logical_width": frame.geometry.logicalWidth,
                "logical_height": frame.geometry.logicalHeight,
            ]
            let reqData = try JSONSerialization.data(withJSONObject: reqPayload)
            try await socket.send(.string(String(decoding: reqData, as: UTF8.self)))

            let replyMsg = try await socket.receive()
            let replyData: Data
            switch replyMsg {
            case let .data(d): replyData = d
            case let .string(s): replyData = Data(s.utf8)
            @unknown default: continue
            }
            guard let obj = try? JSONSerialization.jsonObject(with: replyData) as? [String: Any] else {
                continue
            }
            if let status = obj["status"] as? String {
                if status == "done" {
                    return "Dexter completed \"\(instruction)\" in \(step) step(s)."
                }
                if status == "impossible" {
                    throw DexterClientError.protocolError("Dexter reported target impossible for \"\(instruction)\".")
                }
            }
            if let xNorm = (obj["x"] as? NSNumber)?.doubleValue,
               let yNorm = (obj["y"] as? NSNumber)?.doubleValue {
                let spec = PointSpec(x: xNorm, y: yNorm, unit: xNorm <= 1.0 && yNorm <= 1.0 ? .unit01 : .grid1000)
                let resolved = try CoordinateNormalizer.resolve(point: spec, geometry: frame.geometry)
                let pt = CGPoint(x: resolved.logicalX, y: resolved.logicalY)
                let actionKind = (obj["action"] as? String)?.lowercased() ?? "move"
                switch actionKind {
                case "click", "left_click":
                    try await inputDriver.click(at: pt, button: .left, clicks: 1)
                case "double_click":
                    try await inputDriver.click(at: pt, button: .left, clicks: 2)
                case "right_click":
                    try await inputDriver.click(at: pt, button: .right, clicks: 1)
                default:
                    try await inputDriver.move(to: pt)
                }
            }
        }
        return "Dexter finished \(maxSteps) micro-steps for \"\(instruction)\"."
    }
}
