import Foundation
import ZeusCore

/// How one model did at one task. It holds the type of the task and none of its words.
public struct ModelResult: Codable, Sendable, Equatable {
    public let type: TaskType
    public let provider: ProviderKind
    public let model: String
    public let succeeded: Bool
    public let seconds: Double
    public let date: Date
}

/// What the models achieved on this Mac: a line for each result, so that the app, the command line and MCP can add to it side by side.
public final class ModelResultStore: Sendable {
    public static var defaultURL: URL { ZeusPaths.appSupportDirectory.appendingPathComponent("model-results.jsonl") }
    /// About 4,000 results. After that the newer half stays.
    private static let maxBytes = 512 * 1024

    private let url: URL

    public init(url: URL = ModelResultStore.defaultURL) { self.url = url }

    public func all() -> [ModelResult] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return data.split(separator: UInt8(ascii: "\n")).compactMap { try? decoder.decode(ModelResult.self, from: Data($0)) }
    }

    public func add(_ results: [ModelResult]) throws {
        guard !results.isEmpty else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let lines = try results.map { try encoder.encode($0) + Data("\n".utf8) }.reduce(Data(), +)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Appending in one write keeps the lines of several programs whole.
        let file = open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        try handle.write(contentsOf: lines)
        if try handle.seekToEnd() > UInt64(Self.maxBytes) { try shorten() }
    }

    private func shorten() throws {
        let lines = try Data(contentsOf: url).split(separator: UInt8(ascii: "\n"))
        let newer = lines.suffix(lines.count / 2).reduce(into: Data()) { $0 += $1 + Data("\n".utf8) }
        try newer.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
