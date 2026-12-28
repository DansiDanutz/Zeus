import CoreGraphics
import Foundation
import ZeusCore

public extension DexterMotorClient {
    /// Asks a Dexter server where something is in one picture. It only answers with a place: whether and how Zeus clicks
    /// there is decided, checked and confirmed like every other click. Nil when the server does not find it.
    static func locate(_ query: String, in frame: CapturedFrame, rawURL: String, timeoutSeconds: Double = 8) async throws -> CGPoint? {
        do {
            return try await ask(for: query, in: frame, url: validateURL(rawURL), timeoutSeconds: timeoutSeconds)
        } catch let error as DexterClientError {
            throw error
        } catch {
            try Task.checkCancellation()
            throw DexterClientError.connectionFailed("The Dexter server could not be reached: \(error.localizedDescription)")
        }
    }

    private static func ask(for query: String, in frame: CapturedFrame, url: URL, timeoutSeconds: Double) async throws -> CGPoint? {
        var request = URLRequest(url: url)
        request.timeoutInterval = max(1, timeoutSeconds)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let socket = session.webSocketTask(with: request)
        socket.resume()
        defer { socket.cancel(with: .normalClosure, reason: nil) }

        try await socket.send(.string(try encodeConfigFrame()))
        _ = try parseServerConfig(from: data(of: await receiveWithTimeout(on: socket, timeoutSeconds: timeoutSeconds)))
        let question: [String: Any] = [
            "type": "step", "session_id": "locate-\(UUID().uuidString.prefix(8))", "step": 1, "instruction": "Move to \(query)",
            "image_base64": CoordinateGridOverlay.jpegData(for: frame, drawGrid: false).base64EncodedString(),
            "logical_width": frame.geometry.logicalWidth, "logical_height": frame.geometry.logicalHeight,
        ]
        try await socket.send(.string(String(decoding: JSONSerialization.data(withJSONObject: question), as: UTF8.self)))
        let answer = try data(of: await receiveWithTimeout(on: socket, timeoutSeconds: timeoutSeconds))
        try Task.checkCancellation()
        return try place(in: answer, geometry: frame.geometry)
    }

    /// The place in the server's answer, or nil when it has none. Places beside the picture are refused.
    static func place(in answer: Data, geometry: DisplayGeometry) throws -> CGPoint? {
        guard let object = try? JSONSerialization.jsonObject(with: answer) as? [String: Any] else {
            throw DexterClientError.protocolError("Dexter sent an answer that cannot be read.")
        }
        if object["status"] as? String == "impossible" { return nil }
        guard let x = (object["x"] as? NSNumber)?.doubleValue, let y = (object["y"] as? NSNumber)?.doubleValue else { return nil }
        let unit = x <= 1 && y <= 1 ? 1.0 : 1000.0
        guard x.isFinite, y.isFinite, (0...unit).contains(x), (0...unit).contains(y) else {
            throw DexterClientError.protocolError("Dexter named a place that is not on the screen.")
        }
        let place = try CoordinateNormalizer.resolve(point: PointSpec(x: x, y: y, unit: unit == 1 ? .unit01 : .grid1000), geometry: geometry)
        return CGPoint(x: place.logicalX, y: place.logicalY)
    }

    private static func data(of message: URLSessionWebSocketTask.Message) throws -> Data {
        switch message {
        case let .data(data): data
        case let .string(text): Data(text.utf8)
        @unknown default: throw DexterClientError.protocolError("Unsupported WebSocket frame.")
        }
    }
}

/// The picture goes to the address that was entered, and to no other.
private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }
}
