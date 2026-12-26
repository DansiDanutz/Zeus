import Foundation

/// The person's own folders that Zeus may open in Finder by name. Every other file link stays refused.
public enum StandardFolder: String, CaseIterable, Sendable {
    case desktop = "Desktop"
    case documents = "Documents"
    case downloads = "Downloads"
    case movies = "Movies"
    case music = "Music"
    case pictures = "Pictures"

    public var url: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: rawValue, directoryHint: .isDirectory)
    }

    /// The folder this link opens, if it is exactly one of these and nothing inside or beside it.
    public init?(link: String) {
        guard let folder = Self.allCases.first(where: { $0.url.absoluteString == link }) else { return nil }
        self = folder
    }

    /// "downloads", "my pictures folder", "the documents folder"; "videos" is another name for Movies.
    public init?(spokenName: String) {
        var words = spokenName.lowercased().split(separator: " ").map(String.init)
        if let first = words.first, ["my", "the"].contains(first) { words.removeFirst() }
        if words.last == "folder" { words.removeLast() }
        guard words.count == 1 else { return nil }
        let name = words[0] == "videos" ? "movies" : words[0]
        guard let folder = Self.allCases.first(where: { $0.rawValue.lowercased() == name }) else { return nil }
        self = folder
    }
}
