import Foundation

/// The files a task has to write after the person's corrections: "save it as other.txt instead" asks for that file
/// in place of the first one, and only "don't save it" asks for none.
enum WantedFiles {
    static func after(_ corrections: [String], from original: [String]) -> [String] {
        let wanted = corrections.enumerated().reduce(original) { files, correction in
            let text = correction.element, isLast = correction.offset == corrections.count - 1
            // "Stop" counts until the person says something else.
            guard AgentSession.steeringReplacesFiles([text]) else { return files }
            if !AgentSession.steeringCancelsFiles(text), AgentSession.steeringEndsTask(text) { return isLast ? [] : files }
            // Without a name that can be looked for, nothing can be checked.
            return renamed(files, by: text) ?? []
        }
        return wanted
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
