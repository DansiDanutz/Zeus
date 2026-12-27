import CryptoKit
import Foundation
import Network
import os
import ZeusCore

public enum RemoteDesktopServerError: Error, LocalizedError, Sendable {
    case listenerFailed(String)
    case invalidPort(UInt16)

    public var errorDescription: String? {
        switch self {
        case let .listenerFailed(message): "Remote desktop listener failed: \(message)"
        case let .invalidPort(port): "Remote desktop port is invalid: \(port)"
        }
    }
}

/// Lightweight HTTP + WebSocket server powering ZEUS Remote Desktop
/// (Skydive RemoteScreen parity): serves the browser player at `/`, upgrades
/// `/stream` to WebSocket, authenticates via a pairing code, streams binary
/// video frames and accepts normalized remote input events.
public final class RemoteDesktopServer: @unchecked Sendable {
    public struct Endpoint: Sendable, Equatable {
        public let port: UInt16
        public let pairingCode: String
        public let playerURLString: String
        public let streamURLString: String
        public let allowsLAN: Bool

        public init(port: UInt16, pairingCode: String, allowsLAN: Bool = false) {
            self.port = port
            self.pairingCode = pairingCode
            self.playerURLString = "http://127.0.0.1:\(port)/"
            self.streamURLString = "ws://127.0.0.1:\(port)/stream"
            self.allowsLAN = allowsLAN
        }
    }

    public struct Status: Sendable, Equatable {
        public let isRunning: Bool
        public let port: UInt16
        public let connectedClients: Int
        public let pairedClients: Int
        public let pairingCode: String
        public let lastError: String?
        public let allowsLAN: Bool
    }

    public let configuration: RemoteDesktopConfiguration
    public let sessionName: String
    public let endpoint: Endpoint
    public let pairingCodeTTL: TimeInterval
    public let maxFailedAuthAttempts: Int
    public let lockoutBaseSeconds: TimeInterval

    /// Current pairing code; rotates after `pairingCodeTTL` or after too many failed attempts.
    public var pairingCode: RemotePairingCode {
        stateLock.withLock { currentPairingCode }
    }

    public var onInput: (@Sendable (RemoteInputEvent) async -> Bool)?
    public var onKeyframeRequest: (@Sendable () -> Void)?
    public var onClientPaired: (@Sendable () -> Void)?
    public var onPairingCodeChanged: (@Sendable (String) -> Void)?

    public static let maximumClients = 8
    public static let maximumQueuedInputsPerClient = 64
    private static let maximumAuthRateLimitEntries = 256
    private static let authRateLimitRetentionSeconds: TimeInterval = 3600

    private struct AuthRateLimitState {
        var consecutiveFailures = 0
        var lockoutUntil: Date?
        var lockoutStep = 0
        var lastActivityAt: Date
    }

    private let queue = DispatchQueue(label: "com.danslab.zeus.remote.server")
    private let clientsLock = NSLock()
    private let stateLock = NSLock()
    private let now: @Sendable () -> Date
    private var clients: [UUID: RemoteClient] = [:]
    private var listener: NWListener?
    /// Not ready yet. Kept so that `stop()` can end the start, which would otherwise wait for ever.
    private var startingListener: NWListener?
    private var startingGate: StartGate?
    private var boundPort: UInt16 = 0
    private var running = false
    private var lastError: String?
    private var latestVideoConfig: RemoteServerMessage?
    private var lastKeyframePacket: RemoteVideoFramePacket?
    private var currentPairingCode: RemotePairingCode
    private var codeIssuedAt: Date
    private var authRateLimits: [String: AuthRateLimitState] = [:]

    static let maximumHTTPHeaderBytes = 16 * 1024

    private let log = Logger(subsystem: "com.danslab.zeus", category: "remote-desktop")

    public init(
        configuration: RemoteDesktopConfiguration,
        pairingCode: RemotePairingCode = .generate(),
        sessionName: String = "Zeus on this Mac",
        pairingCodeTTL: TimeInterval = 300,
        maxFailedAuthAttempts: Int = 5,
        lockoutBaseSeconds: TimeInterval = 5,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        let effective = configuration.effective
        self.configuration = effective
        self.sessionName = sessionName
        self.pairingCodeTTL = max(1, pairingCodeTTL)
        self.maxFailedAuthAttempts = max(1, maxFailedAuthAttempts)
        self.lockoutBaseSeconds = max(1, lockoutBaseSeconds)
        self.now = now
        self.currentPairingCode = pairingCode
        self.codeIssuedAt = now()
        self.endpoint = Endpoint(port: effective.port, pairingCode: pairingCode.code, allowsLAN: effective.allowLAN)
    }

    public func status() -> Status {
        rotatePairingCodeIfExpired()
        let clientSnapshot = clientsLock.withLock { Array(clients.values) }
        return stateLock.withLock {
            Status(
                isRunning: running,
                port: boundPort,
                connectedClients: clientSnapshot.count,
                pairedClients: clientSnapshot.filter { $0.isAuthenticated }.count,
                pairingCode: currentPairingCode.code,
                lastError: lastError,
                allowsLAN: configuration.allowLAN
            )
        }
    }

    enum StartupTransition: Sendable, Equatable {
        case ready
        case failed(String)
        case cancelled
        case ignore
    }

    static func startupAction(for state: NWListener.State) -> StartupTransition {
        switch state {
        case .ready:
            return .ready
        case let .failed(error):
            return .failed(error.localizedDescription)
        case .cancelled:
            return .cancelled
        case .setup, .waiting:
            return .ignore
        @unknown default:
            return .ignore
        }
    }

    /// Starts listening. Port 0 binds an ephemeral port; the bound port is returned.
    /// Unless `allowLAN` is set, the listener binds strictly to 127.0.0.1.
    public func start() async throws -> Endpoint {
        let previousListener = stateLock.withLock { () -> NWListener? in
            let current = listener
            listener = nil
            running = false
            return current
        }
        previousListener?.cancel()

        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let nwPort: NWEndpoint.Port
        if configuration.port == 0 {
            nwPort = .any
        } else {
            guard let candidate = NWEndpoint.Port(rawValue: configuration.port) else {
                throw RemoteDesktopServerError.invalidPort(configuration.port)
            }
            nwPort = candidate
        }
        let newListener: NWListener
        do {
            if configuration.allowLAN {
                newListener = try NWListener(using: parameters, on: nwPort)
            } else {
                parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host("127.0.0.1"), port: nwPort)
                newListener = try NWListener(using: parameters)
            }
        } catch {
            throw RemoteDesktopServerError.listenerFailed(error.localizedDescription)
        }
        newListener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }

        let gate = StartGate()
        // A listener that is cancelled before it was started never reports back, so the gate answers in its place.
        let replaced = stateLock.withLock { () -> StartGate? in
            defer { (startingListener, startingGate) = (newListener, gate) }
            return startingGate
        }
        replaced?.cancel()
        defer { stateLock.withLock { if startingListener === newListener { (startingListener, startingGate) = (nil, nil) } } }
        return try await withTaskCancellationHandler {
            try await waitUntilListening(newListener, gate: gate)
        } onCancel: {
            gate.cancel()
            newListener.cancel()
        }
    }

    private func waitUntilListening(_ newListener: NWListener, gate: StartGate) async throws -> Endpoint {
        try await withCheckedThrowingContinuation { continuation in
            guard gate.begin(continuation) else { return newListener.cancel() }
            newListener.stateUpdateHandler = { [weak self] state in
                switch Self.startupAction(for: state) {
                case .ready:
                    guard let continuation = gate.claim() else { return newListener.cancel() }
                    guard let self else { return continuation.resume(throwing: CancellationError()) }
                    let actualPort = newListener.port?.rawValue ?? self.configuration.port
                    let isWanted = self.stateLock.withLock { () -> Bool in
                        guard self.startingListener === newListener else { return false }
                        self.listener = newListener
                        self.boundPort = actualPort
                        self.running = true
                        self.lastError = nil
                        self.codeIssuedAt = self.now()
                        return true
                    }
                    guard isWanted else {
                        newListener.cancel()
                        continuation.resume(throwing: RemoteDesktopServerError.listenerFailed("Stopped before it was ready"))
                        return
                    }
                    let resolved = Endpoint(
                        port: actualPort,
                        pairingCode: self.pairingCode.code,
                        allowsLAN: self.configuration.allowLAN
                    )
                    continuation.resume(returning: resolved)
                case let .failed(message):
                    guard let continuation = gate.claim() else { return }
                    if let self {
                        self.stateLock.withLock {
                            self.running = false
                            self.lastError = message
                        }
                    }
                    continuation.resume(throwing: RemoteDesktopServerError.listenerFailed(message))
                case .cancelled:
                    guard let continuation = gate.claim() else { return }
                    if let self {
                        self.stateLock.withLock {
                            self.running = false
                        }
                    }
                    continuation.resume(throwing: RemoteDesktopServerError.listenerFailed("Listener cancelled before becoming ready"))
                case .ignore:
                    break
                }
            }
            newListener.start(queue: self.queue)
            // Cancelled before it was started, which reports nothing.
            if Task.isCancelled || self.stateLock.withLock({ self.startingListener !== newListener }) { newListener.cancel() }
        }
    }

    public func stop() {
        let activeClients: [RemoteClient]
        let activeListeners = stateLock.withLock {
            running = false
            startingGate?.cancel()
            startingGate = nil
            defer { (listener, startingListener) = (nil, nil) }
            return [listener, startingListener].compactMap { $0 }
        }
        activeClients = clientsLock.withLock {
            let values = Array(clients.values)
            clients.removeAll()
            return values
        }
        activeListeners.forEach { $0.cancel() }
        for client in activeClients {
            client.close()
        }
        stateLock.withLock {
            latestVideoConfig = nil
            lastKeyframePacket = nil
        }
    }

    public func updateVideoConfig(_ message: RemoteServerMessage) {
        stateLock.withLock { latestVideoConfig = message }
        for client in snapshotClients() where client.isAuthenticated {
            send(message: message, to: client)
        }
    }

    public func broadcast(frame packet: RemoteVideoFramePacket) {
        let encoded = packet.encoded()
        if packet.isKeyframe {
            stateLock.withLock { lastKeyframePacket = packet }
        }
        for client in snapshotClients() where client.isAuthenticated {
            sendVideoFrame(encoded, opcode: 0x2, isKeyframe: packet.isKeyframe, to: client)
        }
    }

    public func broadcast(type: RemoteServerMessage.Kind, text: String) {
        let message = RemoteServerMessage(kind: type, text: text)
        for client in snapshotClients() where client.isAuthenticated {
            send(message: message, to: client)
        }
    }

    // MARK: - Connection Plumbing

    private func snapshotClients() -> [RemoteClient] {
        clientsLock.withLock { Array(clients.values) }
    }

    static func extractRemoteHost(from endpoint: NWEndpoint) -> (host: String, isLoopback: Bool) {
        switch endpoint {
        case let .hostPort(host, _):
            switch host {
            case let .ipv4(address):
                let bytes = Array(address.rawValue)
                let isLoopback = bytes.count == 4 && bytes[0] == 127
                let text = address.debugDescription.split(separator: "%").first.map(String.init) ?? address.debugDescription
                return (text, isLoopback)
            case let .ipv6(address):
                let text = address.debugDescription.split(separator: "%").first.map(String.init)?.lowercased() ?? ""
                let bytes = Array(address.rawValue)
                let isV6Loopback = address == .loopback || text == "::1"
                let isMappedV4Loopback = bytes.count == 16
                    && bytes[0..<10].allSatisfy({ $0 == 0 })
                    && bytes[10] == 0xFF && bytes[11] == 0xFF
                    && bytes[12] == 127
                let normalized = isMappedV4Loopback ? "127.\(bytes[13]).\(bytes[14]).\(bytes[15])" : (text.isEmpty ? "::1" : text)
                return (normalized, isV6Loopback || isMappedV4Loopback)
            case let .name(name, _):
                let lowered = name.lowercased()
                let isLoopback = lowered == "localhost" || lowered == "127.0.0.1" || lowered == "::1" || lowered == "[::1]"
                return (lowered, isLoopback)
            @unknown default:
                return ("unknown", false)
            }
        default:
            return ("unknown", false)
        }
    }

    private func accept(_ connection: NWConnection) {
        let peer = Self.extractRemoteHost(from: connection.endpoint)
        let client = RemoteClient(connection: connection, remoteHost: peer.host, isLoopbackPeer: peer.isLoopback)
        let accepted = clientsLock.withLock { () -> Bool in
            guard clients.count < Self.maximumClients else { return false }
            clients[client.id] = client
            return true
        }
        guard accepted else {
            connection.cancel()
            return
        }
        client.start()
        client.queue.async { [weak self] in
            self?.receive(on: client)
        }
    }

    private func receive(on client: RemoteClient) {
        client.connection.receive(minimumIncompleteLength: 1, maximumLength: 128 * 1024) { [weak self, weak client] data, _, isComplete, error in
            guard let self, let client else { return }
            if let data, !data.isEmpty {
                client.buffer.append(data)
                self.processBuffer(for: client)
            }
            if isComplete || error != nil {
                self.close(client)
            } else {
                self.receive(on: client)
            }
        }
    }

    private func processBuffer(for client: RemoteClient) {
        if !client.upgraded {
            let terminator = Data("\r\n\r\n".utf8)
            guard let headerRange = client.buffer.range(of: terminator) else {
                if client.buffer.count > Self.maximumHTTPHeaderBytes {
                    sendHTTP(
                        status: "431 Request Header Fields Too Large",
                        contentType: "text/plain",
                        body: Data("Headers too large".utf8),
                        to: client,
                        closeAfter: true
                    )
                }
                return
            }
            guard headerRange.upperBound <= Self.maximumHTTPHeaderBytes else {
                sendHTTP(
                    status: "431 Request Header Fields Too Large",
                    contentType: "text/plain",
                    body: Data("Headers too large".utf8),
                    to: client,
                    closeAfter: true
                )
                return
            }
            let headerData = client.buffer.subdata(in: client.buffer.startIndex..<headerRange.lowerBound)
            client.buffer = Data(client.buffer[headerRange.upperBound...])
            handleHTTPRequest(String(decoding: headerData, as: UTF8.self), client: client)
        }
        guard client.upgraded, !client.isClosed else { return }
        while !client.isClosed {
            switch Self.parseWebSocketFrame(from: &client.buffer) {
            case let .frame(frame):
                handleWebSocketFrame(frame, client: client)
            case .needMoreData:
                return
            case .invalid:
                close(client)
                return
            }
        }
    }

    private func handleHTTPRequest(_ rawHeader: String, client: RemoteClient) {
        let lines = rawHeader.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            close(client)
            return
        }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            close(client)
            return
        }
        let target = String(parts[1])
        let path = String(target.split(separator: "?").first ?? "/")
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }

        let forbiddenDest: Set<String> = ["iframe", "frame", "embed", "object"]
        if path == "/" || path == "/index.html" || path == "/stream" {
            if let fetchDest = headers["sec-fetch-dest"]?.lowercased(), forbiddenDest.contains(fetchDest) {
                sendHTTP(status: "403 Forbidden", contentType: "text/plain", body: Data("Framing not allowed".utf8), to: client, closeAfter: true)
                return
            }
            if headers["sec-fetch-site"]?.lowercased() == "cross-site" {
                sendHTTP(status: "403 Forbidden", contentType: "text/plain", body: Data("Cross-site request not allowed".utf8), to: client, closeAfter: true)
                return
            }
        }

        switch path {
        case "/stream":
            guard headers["upgrade"]?.lowercased() == "websocket", let key = headers["sec-websocket-key"] else {
                sendHTTP(status: "400 Bad Request", contentType: "text/plain", body: Data("Expected WebSocket upgrade".utf8), to: client, closeAfter: true)
                return
            }
            let currentPort = stateLock.withLock { boundPort == 0 ? configuration.port : boundPort }
            if let origin = headers["origin"],
               !Self.originMatches(origin: origin, hostHeader: headers["host"], boundPort: currentPort) {
                sendHTTP(status: "403 Forbidden", contentType: "text/plain", body: Data("Origin not allowed".utf8), to: client, closeAfter: true)
                return
            }
            let accept = Self.webSocketAccept(for: key)
            let response = """
            HTTP/1.1 101 Switching Protocols\r
            Upgrade: websocket\r
            Connection: Upgrade\r
            Sec-WebSocket-Accept: \(accept)\r
            \r

            """
            client.upgraded = true
            let mustPair = !client.isLoopbackPeer || Self.pairingRequired(
                configuredRequirePairing: configuration.requirePairing,
                headers: headers
            )
            client.sendRaw(Data(response.utf8)) { [weak self, weak client] in
                guard let self, let client else { return }
                if !mustPair {
                    client.isAuthenticated = true
                    self.send(message: RemoteServerMessage(kind: .paired, sessionName: self.sessionName), to: client)
                    self.sendCurrentState(to: client)
                } else {
                    self.send(message: RemoteServerMessage(kind: .authRequired), to: client)
                }
            }
        case "/", "/index.html":
            sendHTTP(status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(Self.playerHTML.utf8), to: client, closeAfter: true)
        case "/status":
            guard client.isLoopbackPeer,
                  !Self.pairingRequired(configuredRequirePairing: false, headers: headers) else {
                sendHTTP(status: "403 Forbidden", contentType: "text/plain", body: Data(), to: client, closeAfter: true)
                return
            }
            let status = status()
            let payload: [String: Any] = [
                "ok": true,
                "running": status.isRunning,
                "port": Int(status.port),
                "clients": status.connectedClients,
                "paired": status.pairedClients,
                "codec": configuration.codec.rawValue,
                "remoteScale": configuration.remoteScale,
                "allowLAN": configuration.allowLAN,
                "requirePairing": configuration.requirePairing,
                "tailscaleHint": RemoteDesktopHints.tailscaleServeCommand(port: status.port),
            ]
            let body = (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data("{}".utf8)
            sendHTTP(status: "200 OK", contentType: "application/json", body: body, to: client)
        case "/favicon.ico":
            sendHTTP(status: "204 No Content", contentType: "image/x-icon", body: Data(), to: client, closeAfter: true)
        default:
            sendHTTP(status: "404 Not Found", contentType: "text/plain", body: Data("Not found".utf8), to: client, closeAfter: true)
        }
    }

    private func handleWebSocketFrame(_ frame: (fin: Bool, opcode: UInt8, payload: Data), client: RemoteClient) {
        switch frame.opcode {
        case 0x1, 0x2:
            guard let message = try? JSONDecoder().decode(RemoteClientMessage.self, from: frame.payload) else {
                send(message: RemoteServerMessage(kind: .status, text: "Malformed client message"), to: client)
                return
            }
            handleClientMessage(message, client: client)
        case 0x8:
            client.sendWS(opcode: 0x8, payload: Data(), on: client.queue) { [weak self, weak client] in
                if let client { self?.close(client) }
            }
        case 0x9:
            client.sendWS(opcode: 0xA, payload: frame.payload, on: client.queue)
        default:
            break
        }
    }

    private func handleClientMessage(_ message: RemoteClientMessage, client: RemoteClient) {
        switch message.kind {
        case .auth:
            handleAuth(message, client: client)
        case .input:
            guard client.isAuthenticated, let event = message.event else {
                send(message: RemoteServerMessage(kind: .inputAck, ok: false, error: "Not paired"), to: client)
                return
            }
            guard configuration.allowRemoteInput, let handler = onInput else {
                send(message: RemoteServerMessage(kind: .inputAck, ok: false, error: "Remote input disabled"), to: client)
                return
            }
            let accepted = client.enqueueInput(maxQueued: Self.maximumQueuedInputsPerClient) { [weak self, weak client] in
                let ok = await handler(event)
                guard let self, let client else { return }
                self.send(message: RemoteServerMessage(kind: .inputAck, ok: ok), to: client)
            }
            if !accepted {
                send(message: RemoteServerMessage(kind: .inputAck, ok: false, error: "Input queue full"), to: client)
            }
        case .ping:
            send(message: RemoteServerMessage(kind: .pong), to: client)
        case .requestKeyframe:
            guard client.isAuthenticated else {
                send(message: RemoteServerMessage(kind: .authRequired), to: client)
                return
            }
            onKeyframeRequest?()
        }
    }

    // MARK: - Pairing Auth (TTL, lockout, rotation)

    private func rotatePairingCodeIfExpired() {
        let rotated: String? = stateLock.withLock {
            guard now().timeIntervalSince(codeIssuedAt) >= pairingCodeTTL else { return nil }
            currentPairingCode = .generate()
            codeIssuedAt = now()
            return currentPairingCode.code
        }
        if let rotated {
            onPairingCodeChanged?(rotated)
        }
    }

    private func handleAuth(_ message: RemoteClientMessage, client: RemoteClient) {
        rotatePairingCodeIfExpired()
        let currentDate = now()
        let peerKey = client.remoteHost
        let snapshot = stateLock.withLock { () -> (code: RemotePairingCode, lockedUntil: Date?) in
            pruneExpiredAuthLimitsLocked(now: currentDate)
            return (currentPairingCode, authRateLimits[peerKey]?.lockoutUntil)
        }
        if let lockedUntil = snapshot.lockedUntil, currentDate < lockedUntil {
            let remaining = max(1, Int(ceil(lockedUntil.timeIntervalSince(currentDate))))
            send(
                message: RemoteServerMessage(kind: .authFailed, ok: false, error: "Too many attempts — try again in \(remaining)s"),
                to: client
            )
            return
        }
        if snapshot.code.matches(message.code ?? "") {
            client.isAuthenticated = true
            client.failedAuthAttempts = 0
            _ = stateLock.withLock {
                authRateLimits.removeValue(forKey: peerKey)
            }
            send(message: RemoteServerMessage(kind: .paired, sessionName: sessionName), to: client)
            sendCurrentState(to: client)
            onClientPaired?()
            return
        }

        client.failedAuthAttempts += 1
        let attempts = client.failedAuthAttempts
        var rotatedCode: String?
        var shouldDisconnect = false
        var errorText = "Wrong pairing code"
        stateLock.withLock {
            var limit = authRateLimits[peerKey] ?? AuthRateLimitState(lastActivityAt: currentDate)
            limit.consecutiveFailures += 1
            limit.lastActivityAt = currentDate
            let totalFailures = limit.consecutiveFailures
            if attempts >= maxFailedAuthAttempts || totalFailures >= maxFailedAuthAttempts {
                currentPairingCode = .generate()
                codeIssuedAt = currentDate
                limit.lockoutStep += 1
                let backoff = min(60.0, lockoutBaseSeconds * pow(2.0, Double(max(0, limit.lockoutStep - 1))))
                limit.lockoutUntil = currentDate.addingTimeInterval(backoff)
                limit.consecutiveFailures = 0
                rotatedCode = currentPairingCode.code
                shouldDisconnect = true
                errorText = "Too many attempts — pairing code rotated, locked for \(Int(backoff))s"
            }
            if authRateLimits.count >= Self.maximumAuthRateLimitEntries, authRateLimits[peerKey] == nil {
                pruneExpiredAuthLimitsLocked(now: currentDate)
                if authRateLimits.count >= Self.maximumAuthRateLimitEntries {
                    let evict = authRateLimits
                        .filter { $0.value.lockoutUntil.map { currentDate >= $0 } ?? true }
                        .min(by: { $0.value.lastActivityAt < $1.value.lastActivityAt })?.key
                        ?? authRateLimits.min(by: { $0.value.lastActivityAt < $1.value.lastActivityAt })?.key
                    if let evict {
                        authRateLimits.removeValue(forKey: evict)
                    }
                }
            }
            authRateLimits[peerKey] = limit
        }
        var disconnectAfterSend: (@Sendable () -> Void)?
        if shouldDisconnect {
            disconnectAfterSend = { [weak self, weak client] in
                guard let self, let client else { return }
                self.close(client)
            }
        }
        send(
            message: RemoteServerMessage(kind: .authFailed, ok: false, error: errorText),
            to: client,
            completion: disconnectAfterSend
        )
        if let rotatedCode {
            onPairingCodeChanged?(rotatedCode)
        }
    }

    private func pruneExpiredAuthLimitsLocked(now currentDate: Date) {
        authRateLimits = authRateLimits.filter { _, state in
            if let until = state.lockoutUntil, currentDate < until {
                return true
            }
            return currentDate.timeIntervalSince(state.lastActivityAt) < Self.authRateLimitRetentionSeconds
        }
    }

    private func sendCurrentState(to client: RemoteClient) {
        let configMessage = stateLock.withLock { latestVideoConfig }
        if let configMessage {
            send(message: configMessage, to: client)
        }
        let keyframe = stateLock.withLock { lastKeyframePacket }
        if let keyframe {
            sendRaw(keyframe.encoded(), opcode: 0x2, to: client)
        }
    }

    private func send(message: RemoteServerMessage, to client: RemoteClient, completion: (@Sendable () -> Void)? = nil) {
        guard let data = try? JSONEncoder().encode(message) else { return }
        sendRaw(data, opcode: 0x1, to: client, completion: completion)
    }

    private func sendRaw(_ payload: Data, opcode: UInt8, to client: RemoteClient, completion: (@Sendable () -> Void)? = nil) {
        let frame = Self.webSocketFrame(opcode: opcode, payload: payload)
        client.sendRaw(frame, completion: completion)
    }

    private func sendVideoFrame(_ payload: Data, opcode: UInt8, isKeyframe: Bool, to client: RemoteClient) {
        let frame = Self.webSocketFrame(opcode: opcode, payload: payload)
        if client.sendVideoFrame(frame, isKeyframe: isKeyframe) { onKeyframeRequest?() }
    }

    private func sendHTTP(status: String, contentType: String, body: Data, to client: RemoteClient, closeAfter: Bool = false) {
        let response = Self.httpResponse(status: status, contentType: contentType, body: body, closeAfter: closeAfter)
        client.sendRaw(response) { [weak self, weak client] in
            if closeAfter, let client { self?.close(client) }
        }
    }

    private func close(_ client: RemoteClient) {
        guard !client.isClosed else { return }
        client.isClosed = true
        clientsLock.withLock { _ = clients.removeValue(forKey: client.id) }
        client.close()
    }

    // MARK: - Wire Helpers

    enum WebSocketFrameParse {
        case frame((fin: Bool, opcode: UInt8, payload: Data))
        case needMoreData
        case invalid
    }

    static let maximumWebSocketPayloadBytes = 4 * 1024 * 1024

    static func parseWebSocketFrame(from buffer: inout Data) -> WebSocketFrameParse {
        guard buffer.count >= 2 else { return .needMoreData }
        let header = [UInt8](buffer.prefix(min(14, buffer.count)))
        let b0 = header[0]
        let b1 = header[1]
        let opcode = b0 & 0x0F
        let masked = (b1 & 0x80) != 0
        var length = Int(b1 & 0x7F)
        var offset = 2
        if length == 126 {
            guard header.count >= 4 else { return .needMoreData }
            length = (Int(header[2]) << 8) | Int(header[3])
            offset = 4
        } else if length == 127 {
            guard header.count >= 10 else { return .needMoreData }
            var value: UInt64 = 0
            for index in 2..<10 { value = (value << 8) | UInt64(header[index]) }
            guard value <= UInt64(maximumWebSocketPayloadBytes) else { return .invalid }
            length = Int(value)
            offset = 10
        }
        guard length >= 0, length <= maximumWebSocketPayloadBytes else { return .invalid }
        var maskKey: [UInt8] = []
        if masked {
            guard header.count >= offset + 4 else { return .needMoreData }
            maskKey = Array(header[offset..<(offset + 4)])
            offset += 4
        }
        let total = offset + length
        guard buffer.count >= total else { return .needMoreData }
        var payload = [UInt8](buffer[offset..<total])
        if masked {
            for index in 0..<payload.count {
                payload[index] ^= maskKey[index % 4]
            }
        }
        buffer = Data(buffer[total...])
        return .frame((b0 & 0x80 != 0, opcode, Data(payload)))
    }

    static func webSocketFrame(opcode: UInt8, payload: Data) -> Data {
        var frame = Data(capacity: payload.count + 10)
        frame.append(0x80 | (opcode & 0x0F))
        let count = payload.count
        if count < 126 {
            frame.append(UInt8(count))
        } else if count <= 0xFFFF {
            frame.append(126)
            frame.append(UInt8((count >> 8) & 0xFF))
            frame.append(UInt8(count & 0xFF))
        } else {
            frame.append(127)
            let wide = UInt64(count)
            for shift in stride(from: 56, through: 0, by: -8) {
                frame.append(UInt8((wide >> UInt64(shift)) & 0xFF))
            }
        }
        frame.append(payload)
        return frame
    }

    static func httpResponse(status: String, contentType: String, body: Data, closeAfter: Bool) -> Data {
        var head = "HTTP/1.1 \(status)\r\n"
        head += "Content-Type: \(contentType)\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "X-Frame-Options: DENY\r\n"
        head += "Content-Security-Policy: default-src 'self'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self' ws: wss:; img-src 'self' blob:; frame-ancestors 'none'\r\n"
        head += "X-Content-Type-Options: nosniff\r\n"
        head += "Referrer-Policy: no-referrer\r\n"
        head += closeAfter ? "Connection: close\r\n" : "Connection: keep-alive\r\n"
        head += "\r\n"
        return Data(head.utf8) + body
    }

    static func webSocketAccept(for key: String) -> String {
        let magic = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        let digest = Insecure.SHA1.hash(data: Data((key + magic).utf8))
        return Data(digest).base64EncodedString()
    }

    /// Cross-Site WebSocket Hijacking guard: when a browser sends an `Origin`
    /// it must match the `Host` the request was sent to (same host and port).
    /// Requests without `Origin` (native clients) are allowed.
    static func originMatches(origin: String, hostHeader: String?, boundPort: UInt16) -> Bool {
        let trimmed = origin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let originHost = url.host?.lowercased(),
              !originHost.isEmpty else {
            return false
        }
        let originPort = url.port ?? (scheme == "https" ? 443 : 80)
        if let hostHeader, let parsed = parseHostHeader(hostHeader) {
            return originHost == parsed.host && originPort == parsed.port
        }
        let loopback = originHost == "127.0.0.1" || originHost == "localhost" || originHost == "::1"
        return loopback && originPort == Int(boundPort)
    }

    /// Host names under which this Mac reaches its own listener.
    private static let loopbackHosts: Set<String> = ["127.0.0.1", "localhost", "::1"]

    /// Whether a new connection must enter the pairing code before it may see or control the Mac.
    ///
    /// "Pairing off" means "trust clients on this Mac", and the only evidence of that in the
    /// request is a loopback `Host` that no proxy has touched. A page that points its own domain
    /// at 127.0.0.1 (DNS rebinding) passes the same-origin check in `originMatches`, but its
    /// `Host` header still carries that domain, so it is sent to the pairing prompt like any
    /// remote client. So is a request relayed by a tunnel or reverse proxy on this Mac, which
    /// can rewrite `Host` to loopback but announces itself in its forwarding headers.
    /// - Parameter headers: request headers with lower-cased names.
    static func pairingRequired(configuredRequirePairing: Bool, headers: [String: String]) -> Bool {
        if configuredRequirePairing { return true }
        if headers.keys.contains(where: isProxyHeader) { return true }
        guard let host = headers["host"], let parsed = parseHostHeader(host) else { return true }
        return !loopbackHosts.contains(parsed.host)
    }

    private static let proxyHeaders: Set<String> = ["forwarded", "via", "x-real-ip"]

    private static func isProxyHeader(_ name: String) -> Bool {
        proxyHeaders.contains(name) || name.hasPrefix("x-forwarded-") || name.hasPrefix("tailscale-")
    }

    static func parseHostHeader(_ raw: String) -> (host: String, port: Int)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("[") {
            guard let close = trimmed.firstIndex(of: "]") else { return nil }
            let host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close])
            let rest = trimmed[trimmed.index(after: close)...]
            if rest.hasPrefix(":") {
                guard let port = Int(rest.dropFirst()) else { return nil }
                return (host, port)
            }
            return (host, 80)
        }
        if let colon = trimmed.lastIndex(of: ":") {
            let portText = trimmed[trimmed.index(after: colon)...]
            if !portText.isEmpty, portText.allSatisfy(\.isNumber), let port = Int(portText) {
                return (String(trimmed[..<colon]), port)
            }
        }
        return (trimmed, 80)
    }

    // MARK: - Embedded Browser Player

    static let playerHTML = #"""
    <!doctype html>
    <html lang="en">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
    <title>Zeus Remote Desktop</title>
    <style>
      :root { color-scheme: dark; --bg:#07090f; --panel:#101624; --gold:#f5b82e; --cyan:#38e0ff; --text:#eef2ff; }
      * { box-sizing: border-box; }
      body { margin:0; font-family:-apple-system,BlinkMacSystemFont,system-ui,sans-serif; background:var(--bg); color:var(--text); height:100dvh; display:flex; flex-direction:column; overflow:hidden; }
      header { display:flex; align-items:center; gap:10px; padding:10px 14px; background:linear-gradient(90deg,#0d1322,#131c31); border-bottom:1px solid #22314f; }
      header .dot { width:9px; height:9px; border-radius:50%; background:#ff5f57; }
      header h1 { font-size:15px; margin:0; letter-spacing:.02em; }
      header .spacer { flex:1; }
      #status { font-size:12px; color:#9fb0d0; }
      main { position:relative; flex:1; display:flex; align-items:center; justify-content:center; background:#05070c; }
      canvas { max-width:100%; max-height:100%; width:auto; height:auto; display:block; touch-action:none; outline:none; background:#000; }
      .overlay { position:absolute; inset:0; display:flex; align-items:center; justify-content:center; background:rgba(5,7,12,.86); padding:20px; text-align:center; }
      .overlay.hidden { display:none; }
      .card { background:var(--panel); border:1px solid #27385a; border-radius:16px; padding:22px 24px; max-width:360px; width:100%; box-shadow:0 20px 60px rgba(0,0,0,.5); }
      .card h2 { margin:0 0 8px; font-size:18px; }
      .card p { margin:0 0 14px; font-size:13px; color:#a9b8d6; line-height:1.45; }
      input { width:100%; font-size:24px; letter-spacing:.22em; text-align:center; padding:12px; border-radius:10px; border:1px solid #33486f; background:#0a0f1a; color:var(--gold); outline:none; }
      button { margin-top:12px; width:100%; font-size:15px; font-weight:700; padding:12px; border-radius:10px; border:0; background:linear-gradient(90deg,var(--gold),#ffd66b); color:#161005; cursor:pointer; }
      #err { color:#ff8a80; font-size:12px; min-height:16px; margin-top:8px; }
      footer { padding:6px 14px; font-size:11px; color:#7f90ae; display:flex; gap:12px; border-top:1px solid #172238; }
      #keyboardBtn { display:none; }
    </style>
    </head>
    <body>
    <header>
      <span class="dot"></span>
      <h1>Zeus Remote Desktop</h1>
      <span class="spacer"></span>
      <span id="status">Connecting…</span>
    </header>
    <main>
      <canvas id="screen" width="1280" height="720" tabindex="0"></canvas>
      <div id="overlay" class="overlay hidden">
        <div class="card">
          <h2>Pair with your Mac</h2>
          <p>Enter the 6-digit pairing code shown in Zeus on your Mac (Settings → Remote Desktop, or <code>zeus remote status</code>).</p>
          <input id="code" inputmode="numeric" autocomplete="one-time-code" maxlength="10" placeholder="000000">
          <button id="pairBtn">Connect</button>
          <div id="err"></div>
        </div>
      </div>
    </main>
    <footer>
      <span id="meta">Waiting for frames…</span>
      <span class="spacer" style="flex:1"></span>
      <span>Tap to click · Long-press / right-click for menu</span>
    </footer>
    <script>
    const canvas = document.getElementById('screen');
    const ctx = canvas.getContext('2d', { alpha: false });
    const overlay = document.getElementById('overlay');
    const codeInput = document.getElementById('code');
    const errEl = document.getElementById('err');
    const statusEl = document.getElementById('status');
    const metaEl = document.getElementById('meta');
    let ws = null;
    let videoCodec = 'jpeg';
    let decoder = null;
    let codecConfigured = false;
    let codecString = '';
    let descriptionBytes = null;
    let frameCount = 0;
    let lastFrameAt = 0;

    function setStatus(t) { statusEl.textContent = t; }
    function showPair(message) {
      overlay.classList.remove('hidden');
      errEl.textContent = message || '';
      codeInput.focus();
    }
    function hidePair() { overlay.classList.add('hidden'); errEl.textContent = ''; }

    function connect() {
      const proto = location.protocol === 'https:' ? 'wss' : 'ws';
      ws = new WebSocket(proto + '://' + location.host + '/stream');
      ws.binaryType = 'arraybuffer';
      ws.onopen = () => { setStatus('Connected'); ws.send(JSON.stringify({ type: 'ping' })); };
      ws.onclose = () => { setStatus('Disconnected — retrying…'); setTimeout(connect, 1200); };
      ws.onerror = () => setStatus('Connection error');
      ws.onmessage = (event) => {
        if (typeof event.data === 'string') {
          try { handleJson(JSON.parse(event.data)); } catch (e) {}
          return;
        }
        handleBinary(event.data);
      };
    }

    function handleJson(msg) {
      switch (msg.type) {
        case 'auth_required': setStatus('Pairing required'); showPair(); break;
        case 'auth_failed': setStatus('Pairing failed'); showPair(msg.error || 'Wrong code'); break;
        case 'paired':
          setStatus('Paired'); hidePair();
          if (!window._zeusKeyboardBound) { bindKeyboard(); window._zeusKeyboardBound = true; }
          break;
        case 'video_config': configureVideo(msg); break;
        case 'input_ack': if (msg.ok === false && msg.error) setStatus('Input blocked: ' + msg.error); break;
        case 'status': if (msg.text) setStatus(msg.text); break;
        case 'pong': break;
        default: break;
      }
    }

    function b64ToBytes(b64) {
      const bin = atob(b64 || '');
      const out = new Uint8Array(bin.length);
      for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
      return out;
    }

    function configureVideo(msg) {
      videoCodec = msg.codec || 'jpeg';
      canvas.width = msg.width || canvas.width;
      canvas.height = msg.height || canvas.height;
      descriptionBytes = msg.description ? b64ToBytes(msg.description) : null;
      codecString = msg.codecString || '';
      codecConfigured = false;
      metaEl.textContent = videoCodec.toUpperCase() + ' · ' + canvas.width + '×' + canvas.height + ' (remote scale ' + Math.max(canvas.width, canvas.height) + ' px)';
      if (videoCodec === 'jpeg') { if (decoder) { try { decoder.close(); } catch (e) {} decoder = null; } return; }
      if (typeof VideoDecoder === 'undefined') {
        setStatus('Browser lacks WebCodecs; use JPEG codec');
        return;
      }
      if (!codecString) {
        if (videoCodec === 'h264' && descriptionBytes && descriptionBytes.length >= 4) {
          const hex = (n) => n.toString(16).padStart(2, '0');
          codecString = 'avc1.' + hex(descriptionBytes[1]) + hex(descriptionBytes[2]) + hex(descriptionBytes[3]);
        } else if (videoCodec === 'hevc' && descriptionBytes && descriptionBytes.length >= 13) {
          const level = descriptionBytes[12];
          const tier = (descriptionBytes[1] & 0x20) ? 'H' : 'L';
          codecString = 'hev1.1.6.' + tier + level + '.B0';
        }
      }
      if (!codecString) { setStatus('Missing codec description'); return; }
      try {
        decoder = new VideoDecoder({
          output: (frame) => { drawFrame(frame, frame.displayWidth, frame.displayHeight); frame.close(); },
          error: (e) => { setStatus('Decoder error: ' + e.message); },
        });
        const config = { codec: codecString, optimizeForLatency: true };
        if (descriptionBytes) config.description = descriptionBytes;
        decoder.configure(config);
        codecConfigured = true;
      } catch (e) {
        setStatus('Decoder init failed: ' + e.message);
      }
    }

    function drawFrame(source, width, height) {
      if (canvas.width !== width || canvas.height !== height) { canvas.width = width; canvas.height = height; }
      ctx.drawImage(source, 0, 0, width, height);
      frameCount += 1;
      lastFrameAt = performance.now();
    }

    function handleBinary(buffer) {
      if (buffer.byteLength < 18) return;
      const view = new DataView(buffer);
      if (view.getUint8(0) !== 0x5A) return;
      const codecByte = view.getUint8(1);
      const codec = codecByte & 0x7F;
      const isKeyframe = (codecByte & 0x80) !== 0;
      const width = view.getUint32(2);
      const height = view.getUint32(6);
      const timestamp = view.getUint32(10);
      const length = view.getUint32(14);
      const payload = new Uint8Array(buffer, 18, Math.min(length, buffer.byteLength - 18));
      if (codec === 0) {
        const blob = new Blob([payload], { type: 'image/jpeg' });
        createImageBitmap(blob).then((bitmap) => { drawFrame(bitmap, width, height); bitmap.close(); }).catch(() => {});
        return;
      }
      if (!decoder || !codecConfigured) { return; }
      try {
        decoder.decode(new EncodedVideoChunk({
          type: isKeyframe ? 'key' : 'delta',
          timestamp: timestamp * 1000,
          data: payload,
        }));
      } catch (e) {
        setStatus('Decode failed: ' + e.message);
      }
    }

    function sendInput(event) {
      if (!ws || ws.readyState !== WebSocket.OPEN) return;
      ws.send(JSON.stringify({ type: 'input', event: event }));
    }

    function normalized(event) {
      const rect = canvas.getBoundingClientRect();
      const x = Math.min(1, Math.max(0, (event.clientX - rect.left) / rect.width));
      const y = Math.min(1, Math.max(0, (event.clientY - rect.top) / rect.height));
      return { x: Math.round(x * 10000) / 10000, y: Math.round(y * 10000) / 10000 };
    }

    let movePending = null;
    let lastMoveSent = 0;
    canvas.addEventListener('pointermove', (event) => {
      const now = performance.now();
      if (now - lastMoveSent < 33) return;
      lastMoveSent = now;
      const pt = normalized(event);
      sendInput({ kind: 'move', x: pt.x, y: pt.y });
    });
    canvas.addEventListener('pointerdown', (event) => {
      canvas.focus();
      const pt = normalized(event);
      const kind = event.button === 2 ? 'right_click' : (event.detail >= 2 ? 'double_click' : 'click');
      sendInput({ kind: kind, x: pt.x, y: pt.y });
      event.preventDefault();
    });
    canvas.addEventListener('contextmenu', (event) => event.preventDefault());
    canvas.addEventListener('wheel', (event) => {
      event.preventDefault();
      sendInput({ kind: 'scroll', deltaX: Math.round(event.deltaX), deltaY: Math.round(event.deltaY) });
    }, { passive: false });

    function keyNameFromEvent(event) {
      const key = event.key;
      if (key === ' ') return 'space';
      if (key === 'ArrowLeft') return 'left';
      if (key === 'ArrowRight') return 'right';
      if (key === 'ArrowUp') return 'up';
      if (key === 'ArrowDown') return 'down';
      if (key.length === 1) return key.toLowerCase();
      return key.toLowerCase();
    }

    function bindKeyboard() {
      window.addEventListener('keydown', (event) => {
        if (document.activeElement === codeInput) return;
        if (['Shift', 'Control', 'Alt', 'Meta', 'CapsLock', 'Dead'].includes(event.key)) return;
        if (!event.metaKey && !event.ctrlKey && !event.altKey && event.key.length === 1) {
          sendInput({ kind: 'type', text: event.key });
          if (event.key === ' ') event.preventDefault();
          return;
        }
        const parts = [];
        if (event.metaKey) parts.push('cmd');
        if (event.ctrlKey) parts.push('ctrl');
        if (event.altKey) parts.push('opt');
        if (event.shiftKey) parts.push('shift');
        parts.push(keyNameFromEvent(event));
        sendInput({ kind: 'key', key: parts.join('+') });
        if (event.metaKey || event.ctrlKey || ['Backspace','Tab','Enter',' '].includes(event.key)) event.preventDefault();
      }, { passive: false });
      window.addEventListener('keyup', (event) => {});
    }

    document.getElementById('pairBtn').addEventListener('click', () => {
      if (!ws || ws.readyState !== WebSocket.OPEN) return;
      ws.send(JSON.stringify({ type: 'auth', code: codeInput.value }));
    });
    codeInput.addEventListener('keydown', (event) => {
      if (event.key === 'Enter') document.getElementById('pairBtn').click();
    });

    setInterval(() => {
      if (frameCount > 0 && performance.now() - lastFrameAt > 4000) {
        metaEl.textContent = 'Stalled — requesting keyframe';
        ws && ws.readyState === WebSocket.OPEN && ws.send(JSON.stringify({ type: 'request_keyframe' }));
      }
    }, 2500);

    connect();
    </script>
    </body>
    </html>
    """#
}

/// Leaves out video frames for a slow client. A frame that only holds changes is useless
/// once an earlier one is missing, so after a gap nothing is sent until the next full frame.
struct RemoteVideoFlow {
    enum Decision: Equatable { case send, drop(requestKeyframe: Bool) }

    private static let maxChangesInFlight = 2
    private static let maxKeyframesInFlight = 3
    private var inFlight = 0
    private var needsKeyframe = false
    private var askedForKeyframe = false

    mutating func admit(isKeyframe: Bool) -> Decision {
        if isKeyframe {
            askedForKeyframe = false
            needsKeyframe = inFlight >= Self.maxKeyframesInFlight
            guard !needsKeyframe else { return .drop(requestKeyframe: false) }
        } else {
            guard inFlight < Self.maxChangesInFlight else {
                needsKeyframe = true
                return .drop(requestKeyframe: false)
            }
            // The client has caught up, so ask once.
            guard !needsKeyframe else {
                defer { askedForKeyframe = true }
                return .drop(requestKeyframe: !askedForKeyframe)
            }
        }
        inFlight += 1
        return .send
    }

    mutating func finish() { inFlight = max(0, inFlight - 1) }
}

final class RemoteClient: @unchecked Sendable {
    let id = UUID()
    let connection: NWConnection
    let remoteHost: String
    let isLoopbackPeer: Bool
    let queue: DispatchQueue
    var buffer = Data()
    var upgraded = false

    private let stateLock = NSLock()
    private let inputLock = NSLock()
    private var inputTail: Task<Void, Never>?
    private var queuedInputCount = 0
    private var _authenticated = false
    private var _closed = false
    private var _dropsInput = false
    private var _failedAuthAttempts = 0
    private var _videoFlow = RemoteVideoFlow()

    var isAuthenticated: Bool {
        get { stateLock.withLock { _authenticated } }
        set { stateLock.withLock { _authenticated = newValue } }
    }

    var isClosed: Bool {
        get { stateLock.withLock { _closed } }
        set { stateLock.withLock { _closed = newValue } }
    }

    var failedAuthAttempts: Int {
        get { stateLock.withLock { _failedAuthAttempts } }
        set { stateLock.withLock { _failedAuthAttempts = newValue } }
    }

    init(connection: NWConnection, remoteHost: String = "unknown", isLoopbackPeer: Bool = false) {
        self.connection = connection
        self.remoteHost = remoteHost
        self.isLoopbackPeer = isLoopbackPeer
        self.queue = DispatchQueue(label: "com.danslab.zeus.remote.client.\(UUID().uuidString.prefix(8))")
    }

    func start() {
        connection.start(queue: queue)
    }

    func sendRaw(_ data: Data, completion: (@Sendable () -> Void)? = nil) {
        queue.async { [weak self] in
            guard let self, !self.isClosed else { return }
            self.connection.send(content: data, completion: .contentProcessed { _ in completion?() })
        }
    }

    /// Returns true when the frame was left out and a new keyframe is needed.
    func sendVideoFrame(_ data: Data, isKeyframe: Bool) -> Bool {
        let decision = stateLock.withLock { _closed ? .drop(requestKeyframe: false) : _videoFlow.admit(isKeyframe: isKeyframe) }
        if case let .drop(requestKeyframe) = decision { return requestKeyframe }
        queue.async { [weak self] in
            guard let self else { return }
            guard !self.isClosed else { return self.finishVideoFrame() }
            self.connection.send(content: data, completion: .contentProcessed { [weak self] _ in self?.finishVideoFrame() })
        }
        return false
    }

    private func finishVideoFrame() {
        stateLock.withLock { _videoFlow.finish() }
    }

    func sendWS(opcode: UInt8, payload: Data, on queue: DispatchQueue, completion: (@Sendable () -> Void)? = nil) {
        let frame = RemoteDesktopServer.webSocketFrame(opcode: opcode, payload: payload)
        queue.async { [weak self] in
            guard let self, !self.isClosed else { return }
            self.connection.send(content: frame, completion: .contentProcessed { _ in completion?() })
        }
    }

    func close() {
        stateLock.withLock { _dropsInput = true }
        connection.cancel()
    }

    /// Clicks and keys that still wait must not reach this Mac once the connection is over.
    private var takesInput: Bool { stateLock.withLock { !_dropsInput && !_closed } }

    /// Runs remote input events strictly in arrival order with a bounded queue cap.
    @discardableResult
    func enqueueInput(maxQueued: Int, _ work: @escaping @Sendable () async -> Void) -> Bool {
        inputLock.withLock {
            guard queuedInputCount < maxQueued else { return false }
            queuedInputCount += 1
            let previous = inputTail
            inputTail = Task { [weak self] in
                _ = await previous?.value
                defer {
                    self?.inputLock.withLock {
                        if let self, self.queuedInputCount > 0 { self.queuedInputCount -= 1 }
                    }
                }
                guard self?.takesInput == true else { return }
                await work()
            }
            return true
        }
    }
}

/// Answers whoever waits for a start exactly once, also when it is cancelled before the listener could report anything.
private final class StartGate: Sendable {
    private struct State {
        var isOver = false
        var continuation: CheckedContinuation<RemoteDesktopServer.Endpoint, Error>?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    /// False when the start was cancelled already; the waiting one has been told then.
    func begin(_ continuation: CheckedContinuation<RemoteDesktopServer.Endpoint, Error>) -> Bool {
        let isOver = state.withLock { state -> Bool in
            if !state.isOver { state.continuation = continuation }
            return state.isOver
        }
        if isOver { continuation.resume(throwing: CancellationError()) }
        return !isOver
    }

    func claim() -> CheckedContinuation<RemoteDesktopServer.Endpoint, Error>? {
        state.withLock { state in
            state.isOver = true
            defer { state.continuation = nil }
            return state.continuation
        }
    }

    func cancel() { claim()?.resume(throwing: CancellationError()) }
}
