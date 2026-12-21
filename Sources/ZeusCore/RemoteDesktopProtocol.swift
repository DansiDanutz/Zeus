import Foundation

/// Guidance for reaching ZEUS Remote Desktop beyond loopback: plain HTTP is
/// fine on trusted LANs, while Tailscale Serve adds HTTPS for phones/remote use.
public enum RemoteDesktopHints {
    public static func tailscaleServeCommand(port: UInt16) -> String {
        "tailscale serve --bg http://127.0.0.1:\(port)"
    }

    public static func tailscaleHTTPSNote(port: UInt16) -> String {
        "Phone / remote with HTTPS: install Tailscale, run `\(tailscaleServeCommand(port: port))`, then open the Tailscale HTTPS URL it prints."
    }

    public static func hintLines(port: UInt16, allowsLAN: Bool) -> [String] {
        var lines: [String] = []
        lines.append("Local player: http://127.0.0.1:\(port)/")
        if allowsLAN {
            lines.append("LAN player: http://<this-mac-lan-ip>:\(port)/ (plain HTTP — use Tailscale/VPN on untrusted Wi-Fi)")
        } else {
            lines.append("LAN access is off; enable --lan or Settings → Remote & Export to listen on all interfaces (pairing stays required).")
        }
        lines.append(tailscaleHTTPSNote(port: port))
        return lines
    }
}

/// Wire codecs supported by ZEUS Remote Desktop (Skydive RemoteScreen parity).
public enum RemoteVideoCodec: String, Codable, Sendable, CaseIterable {
    case jpeg
    case h264
    case hevc

    public var displayName: String {
        switch self {
        case .jpeg: "JPEG (universal fallback)"
        case .h264: "H.264 (AVC)"
        case .hevc: "H.265 (HEVC)"
        }
    }

    public var wireValue: UInt8 {
        switch self {
        case .jpeg: 0
        case .h264: 1
        case .hevc: 2
        }
    }

    public init?(wireValue: UInt8) {
        switch wireValue & 0x7F {
        case 0: self = .jpeg
        case 1: self = .h264
        case 2: self = .hevc
        default: return nil
        }
    }
}

public struct RemoteDesktopConfiguration: Codable, Sendable, Equatable {
    public static let minimumRemoteScale = 64
    public static let maximumRemoteScale = 4096

    public var enabled: Bool
    public var port: UInt16
    public var remoteScale: Int
    public var fps: Int
    public var codec: RemoteVideoCodec
    public var requirePairing: Bool
    public var allowRemoteInput: Bool
    /// When false (default) the server binds strictly to 127.0.0.1.
    /// When true it listens on all interfaces (LAN) and always requires pairing.
    public var allowLAN: Bool

    public init(
        enabled: Bool = false,
        port: UInt16 = 8790,
        remoteScale: Int = 1280,
        fps: Int = 12,
        codec: RemoteVideoCodec = .jpeg,
        requirePairing: Bool = true,
        allowRemoteInput: Bool = true,
        allowLAN: Bool = false
    ) {
        self.enabled = enabled
        self.port = port
        self.remoteScale = Self.clampScale(remoteScale)
        self.fps = min(max(fps, 1), 30)
        self.codec = codec
        self.requirePairing = requirePairing || allowLAN
        self.allowRemoteInput = allowRemoteInput
        self.allowLAN = allowLAN
    }

    public static func clampScale(_ value: Int) -> Int {
        min(max(value, minimumRemoteScale), maximumRemoteScale)
    }

    /// Computes the transmitted frame size for a source capture size, preserving
    /// aspect ratio with the long edge set to the clamped remote scale (>= 64 px).
    /// Dimensions are rounded to even numbers for H.264/H.265 compatibility.
    public static func outputSize(sourceWidth: Int, sourceHeight: Int, remoteScale: Int) -> (width: Int, height: Int) {
        let sourceW = max(1, sourceWidth)
        let sourceH = max(1, sourceHeight)
        let scale = clampScale(remoteScale)
        let longEdge = max(sourceW, sourceH)
        let ratio = Double(scale) / Double(longEdge)
        func even(_ value: Double) -> Int {
            let rounded = max(2, Int(value.rounded()))
            return rounded % 2 == 0 ? rounded : rounded + 1
        }
        let w = even(Double(sourceW) * ratio)
        let h = even(Double(sourceH) * ratio)
        if sourceW >= sourceH {
            return (max(scale % 2 == 0 ? scale : scale + 1, w), h)
        } else {
            return (w, max(scale % 2 == 0 ? scale : scale + 1, h))
        }
    }

    public var effective: RemoteDesktopConfiguration {
        var copy = self
        copy.remoteScale = Self.clampScale(remoteScale)
        copy.fps = min(max(fps, 1), 30)
        if copy.allowLAN { copy.requirePairing = true }
        return copy
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, port, remoteScale, fps, codec, requirePairing, allowRemoteInput, allowLAN
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        port = try c.decodeIfPresent(UInt16.self, forKey: .port) ?? 8790
        remoteScale = Self.clampScale(try c.decodeIfPresent(Int.self, forKey: .remoteScale) ?? 1280)
        fps = min(max(try c.decodeIfPresent(Int.self, forKey: .fps) ?? 12, 1), 30)
        codec = try c.decodeIfPresent(RemoteVideoCodec.self, forKey: .codec) ?? .jpeg
        requirePairing = try c.decodeIfPresent(Bool.self, forKey: .requirePairing) ?? true
        allowRemoteInput = try c.decodeIfPresent(Bool.self, forKey: .allowRemoteInput) ?? true
        allowLAN = try c.decodeIfPresent(Bool.self, forKey: .allowLAN) ?? false
        if allowLAN { requirePairing = true }
    }
}

public struct RemotePairingCode: Codable, Sendable, Equatable {
    public let code: String

    public init(code: String) {
        self.code = Self.normalize(code)
    }

    public static func normalize(_ raw: String) -> String {
        String(raw.unicodeScalars.filter { CharacterSet.decimalDigits.contains($0) })
    }

    public static func generate(digits: Int = 6) -> RemotePairingCode {
        let count = min(max(digits, 4), 10)
        var generator = SystemRandomNumberGenerator()
        var result = ""
        for _ in 0..<count {
            result.append(String(Int.random(in: 0...9, using: &generator)))
        }
        return RemotePairingCode(code: result)
    }

    public var formatted: String {
        guard code.count > 3 else { return code }
        let mid = code.index(code.startIndex, offsetBy: code.count / 2)
        return "\(code[..<mid]) \(code[mid...])"
    }

    /// Length-independent constant-time comparison over normalized digits.
    public func matches(_ candidate: String) -> Bool {
        let lhs = Array(Self.normalize(candidate).utf8)
        let rhs = Array(code.utf8)
        var diff = lhs.count ^ rhs.count
        let count = max(lhs.count, rhs.count)
        for index in 0..<max(1, count) {
            let a = index < lhs.count ? lhs[index] : 0
            let b = index < rhs.count ? rhs[index] : 0
            diff |= Int(a ^ b)
        }
        return diff == 0 && !rhs.isEmpty
    }
}

public struct RemoteInputEvent: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case move
        case click
        case rightClick = "right_click"
        case doubleClick = "double_click"
        case scroll
        case type
        case key
        case down
        case up
    }

    public let kind: Kind
    /// Normalized coordinates in 0...1 within the remote frame's display.
    public let x: Double?
    public let y: Double?
    public let text: String?
    public let key: String?
    public let deltaX: Double?
    public let deltaY: Double?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(kind: c.decode(Kind.self, forKey: .kind),
                      x: c.decodeIfPresent(Double.self, forKey: .x),
                      y: c.decodeIfPresent(Double.self, forKey: .y),
                      text: c.decodeIfPresent(String.self, forKey: .text),
                      key: c.decodeIfPresent(String.self, forKey: .key),
                      deltaX: c.decodeIfPresent(Double.self, forKey: .deltaX),
                      deltaY: c.decodeIfPresent(Double.self, forKey: .deltaY))
    }

    public init(
        kind: Kind,
        x: Double? = nil,
        y: Double? = nil,
        text: String? = nil,
        key: String? = nil,
        deltaX: Double? = nil,
        deltaY: Double? = nil
    ) {
        self.kind = kind
        self.x = x.map { min(max($0, 0.0), 1.0) }
        self.y = y.map { min(max($0, 0.0), 1.0) }
        self.text = text
        self.key = key
        self.deltaX = deltaX
        self.deltaY = deltaY
    }
}

public struct RemoteClientMessage: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case auth
        case input
        case ping
        case requestKeyframe = "request_keyframe"
    }

    public let kind: Kind
    public let code: String?
    public let event: RemoteInputEvent?

    public init(kind: Kind, code: String? = nil, event: RemoteInputEvent? = nil) {
        self.kind = kind
        self.code = code
        self.event = event
    }

    public static func auth(_ code: String) -> RemoteClientMessage {
        RemoteClientMessage(kind: .auth, code: code)
    }

    public static func input(_ event: RemoteInputEvent) -> RemoteClientMessage {
        RemoteClientMessage(kind: .input, event: event)
    }

    private enum CodingKeys: String, CodingKey {
        case kind = "type"
        case code
        case event
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawType = try c.decode(String.self, forKey: .kind)
        guard let parsed = Kind(rawValue: rawType) else {
            throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "Unknown client message type \(rawType)")
        }
        kind = parsed
        code = try c.decodeIfPresent(String.self, forKey: .code)
        event = try c.decodeIfPresent(RemoteInputEvent.self, forKey: .event)
    }
}

public struct RemoteServerMessage: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case authRequired = "auth_required"
        case authFailed = "auth_failed"
        case paired
        case videoConfig = "video_config"
        case inputAck = "input_ack"
        case pong
        case status
    }

    public let kind: Kind
    public let sessionName: String?
    public let codec: RemoteVideoCodec?
    public let width: Int?
    public let height: Int?
    public let descriptionBase64: String?
    public let codecString: String?
    public let ok: Bool?
    public let error: String?
    public let text: String?

    public init(
        kind: Kind,
        sessionName: String? = nil,
        codec: RemoteVideoCodec? = nil,
        width: Int? = nil,
        height: Int? = nil,
        descriptionBase64: String? = nil,
        codecString: String? = nil,
        ok: Bool? = nil,
        error: String? = nil,
        text: String? = nil
    ) {
        self.kind = kind
        self.sessionName = sessionName
        self.codec = codec
        self.width = width
        self.height = height
        self.descriptionBase64 = descriptionBase64
        self.codecString = codecString
        self.ok = ok
        self.error = error
        self.text = text
    }

    private enum CodingKeys: String, CodingKey {
        case kind = "type"
        case sessionName
        case codec
        case width
        case height
        case descriptionBase64 = "description"
        case codecString
        case ok
        case error
        case text
    }
}

/// Binary WebSocket payload: 18-byte header + payload bytes.
/// Layout: [0] magic 0x5A, [1] codec | keyframe bit 0x80, [2..5] width BE,
/// [6..9] height BE, [10..13] timestamp ms BE, [14..17] payload length BE.
public struct RemoteVideoFramePacket: Sendable, Equatable {
    public static let magic: UInt8 = 0x5A
    public static let headerSize = 18
    public static let maximumPayloadBytes = 32 * 1024 * 1024

    public let codec: RemoteVideoCodec
    public let width: Int
    public let height: Int
    public let timestampMs: UInt32
    public let isKeyframe: Bool
    public let payload: Data

    public init(
        codec: RemoteVideoCodec,
        width: Int,
        height: Int,
        timestampMs: UInt32,
        isKeyframe: Bool,
        payload: Data
    ) {
        self.codec = codec
        self.width = width
        self.height = height
        self.timestampMs = timestampMs
        self.isKeyframe = isKeyframe
        self.payload = payload
    }

    public func encoded() -> Data {
        var data = Data(capacity: Self.headerSize + payload.count)
        data.append(Self.magic)
        let codecByte = codec.wireValue | (isKeyframe ? 0x80 : 0x00)
        data.append(codecByte)
        appendUInt32BE(UInt32(max(0, width)), to: &data)
        appendUInt32BE(UInt32(max(0, height)), to: &data)
        appendUInt32BE(timestampMs, to: &data)
        appendUInt32BE(UInt32(payload.count), to: &data)
        data.append(payload)
        return data
    }

    public static func decode(_ data: Data) -> RemoteVideoFramePacket? {
        guard data.count >= headerSize else { return nil }
        let bytes = [UInt8](data.prefix(headerSize))
        guard bytes[0] == magic else { return nil }
        guard let codec = RemoteVideoCodec(wireValue: bytes[1]) else { return nil }
        let isKeyframe = (bytes[1] & 0x80) != 0
        let width = Int(readUInt32BE(bytes, offset: 2))
        let height = Int(readUInt32BE(bytes, offset: 6))
        let timestamp = readUInt32BE(bytes, offset: 10)
        let payloadLength = Int(readUInt32BE(bytes, offset: 14))
        guard payloadLength <= maximumPayloadBytes,
              data.count >= headerSize + payloadLength else { return nil }
        let payload = data.subdata(in: headerSize..<(headerSize + payloadLength))
        return RemoteVideoFramePacket(
            codec: codec,
            width: width,
            height: height,
            timestampMs: timestamp,
            isKeyframe: isKeyframe,
            payload: payload
        )
    }

    private func appendUInt32BE(_ value: UInt32, to data: inout Data) {
        data.append(UInt8((value >> 24) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }

    private static func readUInt32BE(_ bytes: [UInt8], offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }
}
