import Foundation

/// Which files Zeus may touch without a window: the person's own documents, never settings, keys or programs.
enum FilePolicy {
    static let packages: Set<String> = ["app", "bundle", "framework", "photoslibrary", "musiclibrary", "tvlibrary", "imovielibrary", "fcpbundle", "logicx", "band", "xcodeproj", "pkg", "kext", "plugin"]
    private static let cloud = ["Library", "Mobile Documents"]

    static func url(_ path: String) throws -> URL {
        let path = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard path.hasPrefix("/") || path.hasPrefix("~/") || path == "~" else { throw NativeFailure.refused("\"\(path)\" is not a whole path. Start with / or ~/.") }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        // A link leads somewhere else, and that place counts.
        let real = url.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(url.lastPathComponent)
        try check(url)
        try check(real)
        try check(url.resolvingSymlinksInPath())
        return real
    }

    static func existing(_ path: String) throws -> URL {
        let url = try url(path)
        guard FileManager.default.fileExists(atPath: url.path) else { throw NativeFailure.notFound("There is nothing at \(url.path).") }
        return url
    }

    static func folder(_ path: String) throws -> URL {
        let url = try existing(path).resolvingSymlinksInPath()
        guard isFolder(url) else { throw NativeFailure.refused("\(url.path) is not a folder.") }
        return url
    }

    static func isFolder(_ url: URL) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) && isFolder.boolValue && !packages.contains(url.pathExtension.lowercased())
    }

    static func isPackage(_ url: URL) -> Bool {
        packages.contains(url.pathExtension.lowercased())
    }

    private static func check(_ url: URL) throws {
        let parts = url.pathComponents.filter { $0 != "/" }
        func refuse(_ reason: String) -> NativeFailure { .refused("Zeus leaves \(url.path) alone: \(reason).") }
        let home = FileManager.default.homeDirectoryForCurrentUser.pathComponents.filter { $0 != "/" }
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().pathComponents.filter { $0 != "/" }
        let isTemporary = parts.starts(with: temporary) || parts.starts(with: ["private"] + temporary) || ["private"] + parts == temporary || (["private"] + parts).starts(with: temporary)
        let rest = parts.starts(with: home) ? Array(parts.dropFirst(home.count)) : parts
        if rest.contains(where: { $0.hasPrefix(".") }) { throw refuse("it is hidden") }
        if parts.contains(where: { packages.contains(($0 as NSString).pathExtension.lowercased()) }) {
            throw refuse(packages.contains(url.pathExtension.lowercased()) ? "it is a program or a library" : "it is inside a program or a library")
        }
        if isTemporary { return }
        if parts.starts(with: home) {
            if rest.first == "Library", !rest.starts(with: cloud) { throw refuse("it belongs to macOS and to apps") }
        } else if parts.first != "Volumes" || parts.count < 2 {
            throw refuse("it is not one of the person's own folders")
        }
    }

    /// "report 2.pdf" when "report.pdf" is taken.
    static func freeName(for url: URL) -> String {
        let name = url.deletingPathExtension().lastPathComponent, ending = url.pathExtension.isEmpty ? "" : ".\(url.pathExtension)"
        for number in 2..<1_000 where !FileManager.default.fileExists(atPath: url.deletingLastPathComponent().appendingPathComponent("\(name) \(number)\(ending)").path) { return "\(name) \(number)\(ending)" }
        return "\(name) \(UUID().uuidString)\(ending)"
    }
}
