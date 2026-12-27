import Foundation

/// The files a task has to write after the person's corrections: "save it as other.txt instead" asks for that file
/// in place of the first one, and only "don't save it" asks for none.
enum WantedFiles {
    static func after(_ corrections: [String], from original: [String]) -> [String] { wanted(after: corrections, from: original).files }

    /// `unclear`: a file is still wanted, but "save it in the project folder" does not say where. It holds where it may be.
    static func wanted(after corrections: [String], from original: [String]) -> (files: [String], unclear: [String]) {
        corrections.enumerated().reduce((files: original, unclear: [])) { state, correction in
            let text = correction.element, isLast = correction.offset == corrections.count - 1
            // "Stop" counts until the person says something else.
            guard AgentSession.steeringReplacesFiles([text]) else { return state }
            if AgentSession.steeringCancelsFiles(text) { return ([], []) }
            if AgentSession.steeringEndsTask(text) { return isLast ? ([], []) : state }
            let before = state.files.isEmpty ? state.unclear : state.files
            if let files = renamed(before, by: text) { return (files, []) }
            let folders = Set(before.map { ($0 as NSString).deletingLastPathComponent })
            let names = text.matches(of: /[^\s"'\/,;:()]+\.[A-Za-z0-9]{2,5}\b/).map { String($0.output) }
            return ([], before + folders.sorted().flatMap { folder in names.map { (folder as NSString).appendingPathComponent($0) } })
        }
    }

    /// The files a text names with their whole path.
    static func named(in text: String) -> [String] {
        let pattern = /"([~\/][^"\n]+)"|“([~\/][^”\n]+)”|`([~\/][^`\n]+)`|(?:^|[\s(])([~\/][^\s"'`]+)/
        return AgentSession.withWholePaths(text).matches(of: pattern).compactMap { match in
            (match.1 ?? match.2 ?? match.3 ?? match.4).map { NSString(string: $0.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?)"))).expandingTildeInPath }
        }
    }

    /// A file with something in it that was written, moved or copied there since then.
    static func isWritten(_ path: String, since start: Date) -> Bool {
        var info = stat()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else { return false }
        return Double(info.st_ctimespec.tv_sec) + Double(info.st_ctimespec.tv_nsec) / 1e9 >= start.timeIntervalSince1970
    }

    /// Nil when the new name or place is not clear.
    private static func renamed(_ files: [String], by correction: String) -> [String]? {
        guard !AgentSession.steeringCancelsFiles(correction) else { return nil }
        let text = AgentSession.withWholePaths(correction)
        let current = files.firstIndex { file in
            let name = (file as NSString).lastPathComponent
            return files.count > 1 && text.localizedCaseInsensitiveContains(name)
        } ?? (files.count == 1 ? 0 : nil)
        guard let target = target(in: text, replacing: current.map { files[$0] }) else { return nil }
        guard let current else { return files.isEmpty ? [target] : nil }
        if text.lowercased().contains(/\b(?:also|too|as\s+well|additionally)\b/) { return files + [target] }
        return files.enumerated().map { $0.offset == current ? target : $0.element }
    }

    private static func target(in text: String, replacing old: String?) -> String? {
        let named = /(?i)\b(?:(?:as|to|in|into|it|the|file|named|called|at)\s+)+(?:"([^"\n]+)"|“([^”\n]+)”|'([^'\n]+)'|`([^`\n]+)`|([^\s"',;]+))/
        let folder = old.map { ($0 as NSString).deletingLastPathComponent }
        for match in text.matches(of: named) {
            guard let raw = match.1 ?? match.2 ?? match.3 ?? match.4 ?? match.5 else { continue }
            let word = raw.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?)"))
            let hasName = word.contains(/[^\/.\s][^\/]*\.[A-Za-z0-9]{2,5}$/)
            if word.hasPrefix("/") {
                // The person named it, so it is wanted even if its folder has yet to be made.
                if hasName { return word }
                if let old, isFolder(word) { return (word as NSString).appendingPathComponent((old as NSString).lastPathComponent) }
            } else if hasName, !word.contains("/"), let folder {
                return (folder as NSString).appendingPathComponent(word)
            }
        }
        if let old, let place = text.firstMatch(of: /(?i)\b(?:to|in|into|on)\s+(?:my\s+|the\s+)?(desktop|documents|downloads)\b/) {
            return "\(NSHomeDirectory())/\(place.1.capitalized)/\((old as NSString).lastPathComponent)"
        }
        return nil
    }

    private static func isFolder(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
    }
}
