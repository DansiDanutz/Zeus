import Foundation

/// Minimal MessagePack implementation for the Fish Audio Duplex API.
/// The API uses binary WebSocket frames with a top-level map per frame.
public indirect enum FishDuplexWireValue: Sendable, Equatable {
    case nilValue
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case binary(Data)
    case array([FishDuplexWireValue])
    case map([String: FishDuplexWireValue])

    public subscript(key: String) -> FishDuplexWireValue? {
        guard case let .map(values) = self else { return nil }
        return values[key]
    }

    public var stringValue: String? {
        guard case let .string(value) = self else { return nil }
        return value
    }

    public var intValue: Int? {
        guard case let .int(value) = self else { return nil }
        return Int(exactly: value)
    }

    public var boolValue: Bool? {
        guard case let .bool(value) = self else { return nil }
        return value
    }

    public var binaryValue: Data? {
        guard case let .binary(value) = self else { return nil }
        return value
    }
}

public enum FishDuplexWireError: Error, LocalizedError, Sendable {
    case invalidMessagePack(String)
    case unsupportedType(UInt8)

    public var errorDescription: String? {
        switch self {
        case let .invalidMessagePack(reason): "Invalid Fish Duplex MessagePack: \(reason)"
        case let .unsupportedType(type): "Unsupported MessagePack type 0x\(String(type, radix: 16))."
        }
    }
}

public enum FishDuplexWire {
    public static let maxNestingDepth = 32
    public static let maxContainerElements = 65_536

    public static func encode(_ value: FishDuplexWireValue) -> Data {
        var data = Data()
        append(value, to: &data)
        return data
    }

    private static func append(_ value: FishDuplexWireValue, to data: inout Data) {
        switch value {
        case .nilValue:
            data.append(0xc0)
        case let .bool(value):
            data.append(value ? 0xc3 : 0xc2)
        case let .int(value):
            if value >= 0 && value <= 0x7f {
                data.append(UInt8(value))
            } else if value >= -32 && value < 0 {
                data.append(UInt8(bitPattern: Int8(value)))
            } else if value >= Int64(Int8.min) && value <= Int64(Int8.max) {
                data.append(0xd0)
                data.append(UInt8(bitPattern: Int8(value)))
            } else if value >= Int64(Int16.min) && value <= Int64(Int16.max) {
                data.append(0xd1)
                appendUInt16(UInt16(bitPattern: Int16(value)), to: &data)
            } else if value >= Int64(Int32.min) && value <= Int64(Int32.max) {
                data.append(0xd2)
                appendUInt32(UInt32(bitPattern: Int32(value)), to: &data)
            } else {
                data.append(0xd3)
                appendUInt64(UInt64(bitPattern: value), to: &data)
            }
        case let .double(value):
            data.append(0xcb)
            appendUInt64(value.bitPattern, to: &data)
        case let .string(value):
            let utf8 = Data(value.utf8)
            if utf8.count <= 31 {
                data.append(0xa0 | UInt8(utf8.count))
            } else if utf8.count <= Int(UInt8.max) {
                data.append(0xd9)
                data.append(UInt8(utf8.count))
            } else if utf8.count <= Int(UInt16.max) {
                data.append(0xda)
                appendUInt16(UInt16(utf8.count), to: &data)
            } else {
                data.append(0xdb)
                appendUInt32(UInt32(utf8.count), to: &data)
            }
            data.append(utf8)
        case let .binary(value):
            if value.count <= Int(UInt8.max) {
                data.append(0xc4)
                data.append(UInt8(value.count))
            } else if value.count <= Int(UInt16.max) {
                data.append(0xc5)
                appendUInt16(UInt16(value.count), to: &data)
            } else {
                data.append(0xc6)
                appendUInt32(UInt32(value.count), to: &data)
            }
            data.append(value)
        case let .array(values):
            appendArrayHeader(values.count, to: &data)
            for item in values { append(item, to: &data) }
        case let .map(values):
            appendMapHeader(values.count, to: &data)
            for key in values.keys.sorted() {
                append(.string(key), to: &data)
                if let item = values[key] { append(item, to: &data) }
            }
        }
    }

    private static func appendArrayHeader(_ count: Int, to data: inout Data) {
        if count <= 15 {
            data.append(0x90 | UInt8(count))
        } else if count <= Int(UInt16.max) {
            data.append(0xdc)
            appendUInt16(UInt16(count), to: &data)
        } else {
            data.append(0xdd)
            appendUInt32(UInt32(count), to: &data)
        }
    }

    private static func appendMapHeader(_ count: Int, to data: inout Data) {
        if count <= 15 {
            data.append(0x80 | UInt8(count))
        } else if count <= Int(UInt16.max) {
            data.append(0xde)
            appendUInt16(UInt16(count), to: &data)
        } else {
            data.append(0xdf)
            appendUInt32(UInt32(count), to: &data)
        }
    }

    private static func appendUInt16(_ value: UInt16, to data: inout Data) {
        data.append(UInt8(value >> 8))
        data.append(UInt8(value & 0xff))
    }

    private static func appendUInt32(_ value: UInt32, to data: inout Data) {
        data.append(UInt8((value >> 24) & 0xff))
        data.append(UInt8((value >> 16) & 0xff))
        data.append(UInt8((value >> 8) & 0xff))
        data.append(UInt8(value & 0xff))
    }

    private static func appendUInt64(_ value: UInt64, to data: inout Data) {
        for shift in stride(from: 56, through: 0, by: -8) {
            data.append(UInt8((value >> UInt64(shift)) & 0xff))
        }
    }

    public static func decode(_ data: Data) throws -> FishDuplexWireValue {
        var reader = Reader(bytes: [UInt8](data))
        let value = try reader.read(depth: 0)
        guard reader.isAtEnd else {
            throw FishDuplexWireError.invalidMessagePack("trailing bytes")
        }
        return value
    }

    private struct Reader {
        let bytes: [UInt8]
        var index = 0

        var isAtEnd: Bool { index >= bytes.count }
        var remaining: Int { max(0, bytes.count - index) }

        mutating func read(depth: Int) throws -> FishDuplexWireValue {
            guard depth <= FishDuplexWire.maxNestingDepth else {
                throw FishDuplexWireError.invalidMessagePack("nesting depth exceeded")
            }
            let type = try readByte()
            switch type {
            case 0x00...0x7f:
                return .int(Int64(type))
            case 0x80...0x8f:
                return try readMap(Int(type & 0x0f), depth: depth + 1)
            case 0x90...0x9f:
                return try readArray(Int(type & 0x0f), depth: depth + 1)
            case 0xa0...0xbf:
                return .string(try readString(Int(type & 0x1f)))
            case 0xc0:
                return .nilValue
            case 0xc2:
                return .bool(false)
            case 0xc3:
                return .bool(true)
            case 0xc4, 0xc5, 0xc6:
                let length: Int
                switch type {
                case 0xc4: length = Int(try readByte())
                case 0xc5: length = Int(try readUInt16())
                default:
                    let raw = try readUInt32()
                    guard let converted = Int(exactly: raw) else {
                        throw FishDuplexWireError.invalidMessagePack("binary length overflow")
                    }
                    length = converted
                }
                return .binary(try readBytes(length))
            case 0xca:
                let bits = try readUInt32()
                return .double(Double(Float(bitPattern: bits)))
            case 0xcb:
                let bits = try readUInt64()
                return .double(Double(bitPattern: bits))
            case 0xcc:
                return .int(Int64(try readByte()))
            case 0xcd:
                return .int(Int64(try readUInt16()))
            case 0xce:
                return .int(Int64(try readUInt32()))
            case 0xcf:
                let raw = try readUInt64()
                guard raw <= UInt64(Int64.max) else {
                    throw FishDuplexWireError.invalidMessagePack("uint64 overflow")
                }
                return .int(Int64(raw))
            case 0xd0:
                return .int(Int64(Int8(bitPattern: try readByte())))
            case 0xd1:
                return .int(Int64(Int16(bitPattern: try readUInt16())))
            case 0xd2:
                return .int(Int64(Int32(bitPattern: try readUInt32())))
            case 0xd3:
                return .int(Int64(bitPattern: try readUInt64()))
            case 0xd9, 0xda, 0xdb:
                let length: Int
                switch type {
                case 0xd9: length = Int(try readByte())
                case 0xda: length = Int(try readUInt16())
                default:
                    let raw = try readUInt32()
                    guard let converted = Int(exactly: raw) else {
                        throw FishDuplexWireError.invalidMessagePack("string length overflow")
                    }
                    length = converted
                }
                return .string(try readString(length))
            case 0xdc, 0xdd:
                let raw = type == 0xdc ? UInt32(try readUInt16()) : try readUInt32()
                guard let count = Int(exactly: raw) else {
                    throw FishDuplexWireError.invalidMessagePack("invalid array length")
                }
                return try readArray(count, depth: depth + 1)
            case 0xde, 0xdf:
                let raw = type == 0xde ? UInt32(try readUInt16()) : try readUInt32()
                guard let count = Int(exactly: raw) else {
                    throw FishDuplexWireError.invalidMessagePack("invalid map length")
                }
                return try readMap(count, depth: depth + 1)
            case 0xe0...0xff:
                return .int(Int64(Int8(bitPattern: type)))
            default:
                throw FishDuplexWireError.unsupportedType(type)
            }
        }

        private mutating func readArray(_ count: Int, depth: Int) throws -> FishDuplexWireValue {
            guard depth <= FishDuplexWire.maxNestingDepth else {
                throw FishDuplexWireError.invalidMessagePack("nesting depth exceeded")
            }
            guard count >= 0, count <= FishDuplexWire.maxContainerElements, remaining >= count else {
                throw FishDuplexWireError.invalidMessagePack("invalid array length")
            }
            var values: [FishDuplexWireValue] = []
            values.reserveCapacity(min(count, 64))
            for _ in 0..<count { values.append(try read(depth: depth)) }
            return .array(values)
        }

        private mutating func readMap(_ count: Int, depth: Int) throws -> FishDuplexWireValue {
            guard depth <= FishDuplexWire.maxNestingDepth else {
                throw FishDuplexWireError.invalidMessagePack("nesting depth exceeded")
            }
            guard count >= 0, count <= FishDuplexWire.maxContainerElements, remaining >= count * 2 else {
                throw FishDuplexWireError.invalidMessagePack("invalid map length")
            }
            var values: [String: FishDuplexWireValue] = [:]
            for _ in 0..<count {
                let key = try read(depth: depth)
                guard case let .string(name) = key else {
                    throw FishDuplexWireError.invalidMessagePack("non-string map key")
                }
                values[name] = try read(depth: depth)
            }
            return .map(values)
        }

        private mutating func readString(_ length: Int) throws -> String {
            let data = try readBytes(length)
            guard let text = String(data: data, encoding: .utf8) else {
                throw FishDuplexWireError.invalidMessagePack("invalid UTF-8")
            }
            return text
        }

        private mutating func readByte() throws -> UInt8 {
            guard index < bytes.count else {
                throw FishDuplexWireError.invalidMessagePack("unexpected end")
            }
            defer { index += 1 }
            return bytes[index]
        }

        private mutating func readBytes(_ length: Int) throws -> Data {
            guard length >= 0, length <= remaining else {
                throw FishDuplexWireError.invalidMessagePack("unexpected end")
            }
            defer { index += length }
            return Data(bytes[index..<(index + length)])
        }

        private mutating func readUInt16() throws -> UInt16 {
            let high = UInt16(try readByte())
            let low = UInt16(try readByte())
            return (high << 8) | low
        }

        private mutating func readUInt32() throws -> UInt32 {
            let a = UInt32(try readByte())
            let b = UInt32(try readByte())
            let c = UInt32(try readByte())
            let d = UInt32(try readByte())
            return (a << 24) | (b << 16) | (c << 8) | d
        }

        private mutating func readUInt64() throws -> UInt64 {
            var value: UInt64 = 0
            for _ in 0..<8 { value = (value << 8) | UInt64(try readByte()) }
            return value
        }
    }
}
