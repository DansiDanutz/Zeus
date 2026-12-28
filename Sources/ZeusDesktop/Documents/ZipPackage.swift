import Compression
import Foundation

/// The zip file that every Word, Excel and PowerPoint document is. Parts that are not changed are kept byte for byte,
/// still packed, so that nothing Zeus does not understand can be lost.
struct ZipPackage: Sendable {
    struct Part: Sendable, Equatable {
        let name: String
        fileprivate let versionMade, versionNeeded, flags, method, time, day, internalAttributes: UInt16
        fileprivate let externalAttributes: UInt32
        fileprivate let crc: UInt32
        fileprivate let size: Int
        fileprivate let packed: Data
        fileprivate let extra: Data
        fileprivate let comment: Data
    }

    static let largestFile = 100 << 20
    private static let largestPart = 200 << 20
    private(set) var parts: [Part]
    private let comment: Data

    var names: [String] { parts.map(\.name) }

    // MARK: - Reading

    init(_ data: Data) throws {
        let data = Data(data)
        func damaged(_ what: String) -> NativeFailure { .refused("The document cannot be read: \(what).") }
        guard data.count >= 22, data.count <= Self.largestFile else { throw damaged(data.count > Self.largestFile ? "it is larger than 100 MB" : "it is empty or cut off") }
        if data.starts(with: [0xD0, 0xCF, 0x11, 0xE0]) { throw NativeFailure.refused("The document is protected with a password, or is in the old format from before 2007. Zeus cannot change it.") }
        guard let end = stride(from: data.count - 22, through: max(0, data.count - 22 - 65_535), by: -1).first(where: { data.u32($0) == 0x0605_4B50 && $0 + 22 + Int(data.u16($0 + 20)) == data.count }) else { throw damaged("it is no Office document") }
        let count = Int(data.u16(end + 10)), start = Int(data.u32(end + 16))
        guard data.u16(end + 4) == 0, count != 0xFFFF, start != 0xFFFF_FFFF else { throw damaged("its zip format is not supported") }
        var found: [Part] = [], at = start
        for _ in 0..<count {
            guard at + 46 <= end, data.u32(at) == 0x0201_4B50 else { throw damaged("its list of parts is broken") }
            let nameLength = Int(data.u16(at + 28)), extraLength = Int(data.u16(at + 30)), commentLength = Int(data.u16(at + 32))
            let packedSize = Int(data.u32(at + 20)), size = Int(data.u32(at + 24)), local = Int(data.u32(at + 42)), flags = data.u16(at + 8), method = data.u16(at + 10)
            guard at + 46 + nameLength + extraLength + commentLength <= end, let name = String(data: data.subdata(in: at + 46..<at + 46 + nameLength), encoding: .utf8) else { throw damaged("its list of parts is broken") }
            guard flags & 1 == 0 else { throw NativeFailure.refused("The document is encrypted. Zeus cannot change it.") }
            guard method == 0 || method == 8, size <= Self.largestPart, local + 30 <= start, data.u32(local) == 0x0403_4B50 else { throw damaged("\(name) is not supported") }
            let from = local + 30 + Int(data.u16(local + 26)) + Int(data.u16(local + 28))
            guard from + packedSize <= start else { throw damaged("\(name) is cut off") }
            let extraStart = at + 46 + nameLength
            found.append(Part(name: name, versionMade: data.u16(at + 4), versionNeeded: data.u16(at + 6), flags: flags & ~8, method: method, time: data.u16(at + 12), day: data.u16(at + 14),
                              internalAttributes: data.u16(at + 36), externalAttributes: data.u32(at + 38), crc: data.u32(at + 16), size: size, packed: data.subdata(in: from..<from + packedSize),
                              extra: data.subdata(in: extraStart..<extraStart + extraLength), comment: data.subdata(in: extraStart + extraLength..<extraStart + extraLength + commentLength)))
            at += 46 + nameLength + extraLength + commentLength
        }
        guard Set(found.map(\.name)).count == found.count else { throw damaged("it holds two parts with one name") }
        parts = found
        comment = data.subdata(in: end + 22..<data.count)
    }

    func part(_ name: String) -> Part? { parts.first { $0.name == name } }

    func contents(_ name: String) throws -> Data? {
        guard let part = part(name) else { return nil }
        let data = part.method == 0 ? part.packed : try Self.unpacked(part.packed, size: part.size, name: name)
        guard data.count == part.size, CRC32.of(data) == part.crc else { throw NativeFailure.refused("The document is damaged: \(name) does not fit its check sum.") }
        return data
    }

    private static func unpacked(_ data: Data, size: Int, name: String) throws -> Data {
        guard size > 0 else { return Data() }
        var result = Data(count: size)
        let written = result.withUnsafeMutableBytes { target in
            data.withUnsafeBytes { source in
                compression_decode_buffer(target.bindMemory(to: UInt8.self).baseAddress!, size, source.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { throw NativeFailure.refused("The document is damaged: \(name) cannot be unpacked.") }
        return result
    }

    // MARK: - Writing

    /// The same document with one part changed.
    func replacing(_ name: String, with data: Data) -> ZipPackage {
        var package = self
        package.parts = parts.map { part in
            guard part.name == name else { return part }
            let packed = Self.packed(data)
            return Part(name: name, versionMade: part.versionMade, versionNeeded: max(part.versionNeeded, 20), flags: part.flags, method: packed == nil ? 0 : 8, time: part.time, day: part.day,
                        internalAttributes: part.internalAttributes, externalAttributes: part.externalAttributes, crc: CRC32.of(data), size: data.count, packed: packed ?? data, extra: part.extra, comment: part.comment)
        }
        return package
    }

    /// Nil when packing does not make it smaller.
    private static func packed(_ data: Data) -> Data? {
        guard data.count > 32 else { return nil }
        var result = Data(count: data.count)
        let written = result.withUnsafeMutableBytes { target in
            data.withUnsafeBytes { source in
                compression_encode_buffer(target.bindMemory(to: UInt8.self).baseAddress!, data.count, source.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        return written > 0 ? result.prefix(written) : nil
    }

    var data: Data {
        var body = Data(), list = Data()
        for part in parts {
            let name = Data(part.name.utf8), at = body.count
            body.add(0x0403_4B50 as UInt32, part.versionNeeded, part.flags, part.method, part.time, part.day)
            body.add(part.crc, UInt32(part.packed.count), UInt32(part.size), UInt16(name.count), 0 as UInt16)
            body += name + part.packed
            list.add(0x0201_4B50 as UInt32, part.versionMade, part.versionNeeded, part.flags, part.method, part.time, part.day)
            list.add(part.crc, UInt32(part.packed.count), UInt32(part.size), UInt16(name.count), UInt16(part.extra.count), UInt16(part.comment.count))
            list.add(0 as UInt16, part.internalAttributes, part.externalAttributes, UInt32(at))
            list += name + part.extra + part.comment
        }
        var end = Data()
        end.add(0x0605_4B50 as UInt32, 0 as UInt16, 0 as UInt16, UInt16(parts.count), UInt16(parts.count), UInt32(list.count), UInt32(body.count), UInt16(comment.count))
        return body + list + end + comment
    }
}

enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { start in (0..<8).reduce(UInt32(start)) { value, _ in value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 } }

    static func of(_ data: Data) -> UInt32 {
        ~data.reduce(0xFFFF_FFFF as UInt32) { table[Int(($0 ^ UInt32($1)) & 0xFF)] ^ ($0 >> 8) }
    }
}

private extension Data {
    func u16(_ at: Int) -> UInt16 { UInt16(self[startIndex + at]) | UInt16(self[startIndex + at + 1]) << 8 }
    func u32(_ at: Int) -> UInt32 { UInt32(u16(at)) | UInt32(u16(at + 2)) << 16 }

    mutating func add(_ numbers: any FixedWidthInteger...) {
        for number in numbers {
            var rest = UInt64(truncatingIfNeeded: number)
            for _ in 0..<number.bitWidth / 8 { append(UInt8(rest & 0xFF)); rest >>= 8 }
        }
    }
}
