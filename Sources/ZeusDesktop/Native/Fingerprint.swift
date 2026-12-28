import CryptoKit
import Foundation

/// What a file or a whole folder holds, to tell whether it is still the same. Nil inside when there is nothing.
struct Fingerprint: Sendable, Equatable {
    private let parts: [String: String]?

    init(_ url: URL) {
        let files = FileManager.default
        var isFolder: ObjCBool = false
        guard files.fileExists(atPath: url.path, isDirectory: &isFolder) else { parts = nil; return }
        guard isFolder.boolValue else { parts = ["": Self.hash(url)]; return }
        var found: [String: String] = [:]
        for case let name as String in files.enumerator(atPath: url.path) ?? FileManager.DirectoryEnumerator() {
            let part = url.appendingPathComponent(name)
            var isInner: ObjCBool = false
            found[name] = files.fileExists(atPath: part.path, isDirectory: &isInner) && isInner.boolValue ? "folder" : Self.hash(part)
        }
        parts = found
    }

    private static func hash(_ url: URL) -> String {
        guard let file = try? FileHandle(forReadingFrom: url) else { return "unreadable" }
        defer { try? file.close() }
        var hash = SHA256()
        while let data = try? file.read(upToCount: 1 << 20), !data.isEmpty { hash.update(data: data) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
