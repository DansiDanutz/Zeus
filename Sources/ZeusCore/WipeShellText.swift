import Foundation

/// Shell commands after which a disk, a home folder, the system, a database or published work is gone.
/// Everything else is ordinary work, such as writing a file or deleting a build folder.
enum WipeShellText {
    private static let home = "/Users/me"
    private static let personalFolders: Set<String> = [
        "applications", "desktop", "documents", "downloads", "library", "movies", "music", "pictures", "projects", "public", ".ssh",
    ]
    private static let systemFolders: Set<String> = ["system", "bin", "sbin", "dev", "etc"]
    private static let temporaryFolders: Set<String> = ["tmp"]
    private static let endings: Set<String> = ["shutdown", "reboot", "halt", "csrutil"]
    private static let phrases = ["drop table", "drop database", "empty trash", "empty the trash"]
    private static let diskVerbs = ["erase", "secureerase", "zerodisk", "randomdisk", "partitiondisk", "reformat"]
    /// A search that leaves most files alone.
    private static let narrowing: Set<String> = ["-name", "-iname", "-path", "-ipath", "-regex", "-empty", "-size", "-mtime", "-mmin", "-atime", "-newer"]
    private static let searches: Set<String> = ["rg", "grep", "egrep", "fgrep", "zgrep", "ugrep", "ag", "ack"]
    private static let separators: Set<Character> = ["\n", "\r", ";", "&", "|", "(", ")", "`"]

    /// `folder` is where the command runs.
    static func isWipe(_ whole: String, in folder: String = "~") -> Bool {
        if whole.lowercased().range(of: #">\s*/dev/r?disk"#, options: .regularExpression) != nil { return true }
        let text = withoutSearches(whole)
        let lowered = text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if phrases.contains(where: lowered.contains) { return true }
        var folder = resolve(folder, in: home) ?? home
        for segment in text.split(whereSeparator: separators.contains) {
            let words = segment.split(whereSeparator: \.isWhitespace).map { $0.filter { !"\"'\\".contains($0) } }.filter { !$0.isEmpty }
            if words.indices.contains(where: { isWipe(name(words[$0]), Array(words[($0 + 1)...]), in: folder) }) { return true }
            if words.first == "cd" { folder = words.dropFirst().first.map { resolve($0, in: folder) ?? "/Users/me/unknown/folder" } ?? home }
        }
        return false
    }

    /// What a search looks for is not carried out: `rg "drop table" Sources`.
    private static func withoutSearches(_ text: String) -> String {
        guard let commands = commands(in: text) else { return text }
        return commands.filter { !isSearch($0) }.joined(separator: "\n")
    }

    private static func isSearch(_ command: String) -> Bool {
        // A command within the command is carried out, also between quotes. `--pre` runs a program on each file.
        guard !command.contains("`"), !command.contains("$("), !command.contains("--pre") else { return false }
        let words = command.split(whereSeparator: \.isWhitespace).map(String.init).drop { $0.contains("=") }
        guard let program = words.first.map(name) else { return false }
        return searches.contains(program) || (program == "git" && words.dropFirst().first == "grep")
    }

    /// Split where the shell does, so not within quotes. Nil when a quote is left open.
    private static func commands(in text: String) -> [String]? {
        var commands = [""], quote: Character?, isEscaped = false
        for character in text {
            if isEscaped { isEscaped = false } else if character == "\\", quote != "'" { isEscaped = true }
            else if let open = quote { if character == open { quote = nil } }
            else if character == "'" || character == "\"" { quote = character }
            else if separators.contains(character), character != "`" { commands.append(""); continue }
            commands[commands.count - 1].append(character)
        }
        return quote == nil ? commands : nil
    }

    private static func name(_ word: String) -> String { (word.split(separator: "/").last.map(String.init) ?? word).lowercased() }

    private static func isWipe(_ name: String, _ arguments: [String], in folder: String) -> Bool {
        let lowered = arguments.map { $0.lowercased() }
        switch name {
        case "rm", "srm":
            let isRecursive = lowered.contains { $0 == "--recursive" || ($0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("r")) }
            return arguments.contains { !$0.hasPrefix("-") && (isRecursive || $0.hasSuffix("*")) && isVital($0, in: folder) }
        case "find":
            guard lowered.contains("-delete") || lowered.contains("rm"), narrowing.isDisjoint(with: lowered) else { return false }
            return arguments.prefix { !$0.hasPrefix("-") }.contains { isVital($0, in: folder) }
        case "dd": return lowered.contains { $0.hasPrefix("of=/dev/") && $0 != "of=/dev/null" }
        case "diskutil":
            return lowered.contains { word in diskVerbs.contains(where: word.hasPrefix) } || (lowered.contains("apfs") && lowered.contains { $0.hasPrefix("delete") })
        case "git": return lowered.contains("push") && DestructiveShellText.isDestructiveGit(arguments: arguments, lowered: lowered)
        default: return name.hasPrefix("mkfs") || name.hasPrefix("newfs") || (endings.contains(name) && !arguments.isEmpty)
        }
    }

    private static func isVital(_ word: String, in folder: String) -> Bool {
        guard let path = resolve(word, in: folder) else { return false }
        let parts = path.split(separator: "/").map { $0.lowercased() }
        guard let first = parts.first else { return true }
        if systemFolders.contains(first) { return true }
        switch (first, parts.count) {
        case ("private", 1...2): return !(parts.count == 2 && temporaryFolders.contains(parts[1]))
        case ("users", 1...2), ("volumes", 1...2), ("usr", 1...2), ("var", 1...2): return true
        case ("users", 3): return personalFolders.contains(parts[2])
        default: return parts.count == 1 && !temporaryFolders.contains(first)
        }
    }

    /// The whole path without its last star. Nil when a variable decides.
    private static func resolve(_ word: String, in folder: String) -> String? {
        var path = word
        while path.hasSuffix("*") { path.removeLast() }
        for variable in ["${HOME}", "$HOME"] where path.hasPrefix(variable) { path = "~" + path.dropFirst(variable.count) }
        guard !path.contains("$") else { return nil }
        if path == "~" || path.hasPrefix("~/") { path = home + path.dropFirst() } else if path.hasPrefix("~") { path = "/Users/" + path.dropFirst() }
        if !path.hasPrefix("/") { path = folder + "/" + path }
        // A name that only begins like this, as in `~/Doc*`, is not the folder itself.
        let isPart = word.hasSuffix("*") && !path.hasSuffix("/")
        var parts: [Substring] = []
        for part in path.split(separator: "/") where part != "." {
            if part == ".." { _ = parts.popLast() } else { parts.append(part) }
        }
        return "/" + parts.joined(separator: "/") + (isPart ? "…" : "")
    }
}

public extension String {
    /// Keeps the beginning and the end, as the end says how it went.
    func shortenedInTheMiddle(to most: Int) -> String {
        guard count > most else { return self }
        let kept = max(0, most - 40)
        return prefix(kept / 3) + "\n… [\(count - kept) characters left out] …\n" + suffix(kept - kept / 3)
    }
}
