import Foundation

/// Tells the browsers where Zeus is. Only this user's own folder is written to, and only Zeus's one file in it.
public struct BrowserSetup: Sendable {
    public struct Browser: Sendable, Equatable {
        public let name: String
        public let bundleID: String
        let folder: String
    }

    public static let browsers = [
        Browser(name: "Google Chrome", bundleID: "com.google.Chrome", folder: "Google/Chrome"),
        Browser(name: "Microsoft Edge", bundleID: "com.microsoft.edgemac", folder: "Microsoft Edge"),
        Browser(name: "Brave", bundleID: "com.brave.Browser", folder: "BraveSoftware/Brave-Browser"),
        Browser(name: "Vivaldi", bundleID: "com.vivaldi.Vivaldi", folder: "Vivaldi"),
        Browser(name: "Chromium", bundleID: "org.chromium.Chromium", folder: "Chromium"),
    ]

    public enum Failure: LocalizedError {
        case noProgram(String), notOurs(String)

        public var errorDescription: String? {
            switch self {
            case let .noProgram(path): "Zeus's command line program was not found at \(path)."
            case let .notOurs(path): "\(path) belongs to something else, so it was left alone."
            }
        }
    }

    private struct Manifest: Codable {
        let name, description, path, type: String
        let allowed_origins: [String]
    }

    public enum State: Equatable, Sendable { case notSetUp, setUp(program: String), programGone(String), unreadable }

    private let support: URL

    public init(support: URL? = nil) {
        self.support = support ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
    }

    public func manifest(for browser: Browser) -> URL { Self.manifest(in: support.appendingPathComponent(browser.folder)) }

    static func manifest(in profiles: URL) -> URL { profiles.appendingPathComponent("NativeMessagingHosts/\(BrowserContract.hostName).json") }

    /// Browsers this person has used at least once.
    public func present() -> [Browser] { Self.browsers.filter { FileManager.default.fileExists(atPath: support.appendingPathComponent($0.folder).path) } }

    public func install(for browser: Browser, program: String) throws { try Self.install(in: support.appendingPathComponent(browser.folder), program: program) }

    public static func install(in profiles: URL, program: String) throws {
        guard program.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: program) else { throw Failure.noProgram(program) }
        let file = manifest(in: profiles)
        if state(of: file) == .unreadable { throw Failure.notOurs(file.path) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let manifest = Manifest(name: BrowserContract.hostName, description: "Connects Zeus on this Mac with its browser extension.",
                                path: program, type: "stdio", allowed_origins: [BrowserContract.extensionOrigin])
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(manifest).write(to: file, options: .atomic)
    }

    /// Writes an unpacked extension copy with wildcard `host_permissions` for all-sites mode,
    /// leaving the bundled read-only extension intact.
    public static func prepareAllSitesExtensionCopy(from sourceFolder: URL, destination: URL? = nil) throws -> URL {
        let target = destination ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Zeus/browser-extension-all-sites", isDirectory: true)
        let manager = FileManager.default
        if manager.fileExists(atPath: target.path) { try manager.removeItem(at: target) }
        try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try manager.copyItem(at: sourceFolder, to: target)
        let manifestURL = target.appendingPathComponent("manifest.json")
        var fields = try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any] ?? [:]
        fields["host_permissions"] = ["https://*/*", "http://*/*"]
        let encoded = try JSONSerialization.data(withJSONObject: fields, options: [.prettyPrinted, .sortedKeys])
        try encoded.write(to: manifestURL, options: .atomic)
        return target
    }

    /// Returns false when there was nothing to remove.
    @discardableResult
    public func uninstall(for browser: Browser) throws -> Bool {
        let file = manifest(for: browser)
        guard FileManager.default.fileExists(atPath: file.path) else { return false }
        if Self.state(of: file) == .unreadable { throw Failure.notOurs(file.path) }
        try FileManager.default.removeItem(at: file)
        return true
    }

    public func state(for browser: Browser) -> State { Self.state(of: manifest(for: browser)) }

    static func state(of file: URL) -> State {
        guard FileManager.default.fileExists(atPath: file.path) else { return .notSetUp }
        guard let data = try? Data(contentsOf: file), let manifest = try? JSONDecoder().decode(Manifest.self, from: data), manifest.name == BrowserContract.hostName else { return .unreadable }
        return FileManager.default.isExecutableFile(atPath: manifest.path) ? .setUp(program: manifest.path) : .programGone(manifest.path)
    }
}
