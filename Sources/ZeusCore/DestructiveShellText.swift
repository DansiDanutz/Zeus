import Foundation

/// Recognises destructive shell commands in text Zeus is about to type or paste.
///
/// The check reads commands and their flags instead of fixed strings, so extra spaces, split
/// flags (`rm -r -f`), quoting (`"r"m`, `\rm`), line breaks, shell keywords (`do rm …`),
/// `VAR=value` prefixes and wrappers such as `sudo`, `timeout` or `sh -c '…'` do not slip a
/// destructive command past `SafetyGate`. It errs towards asking: a false positive costs the
/// user one confirmation, a false negative can cost their files.
///
/// This is a conservative classifier, not a shell parser. The safety gate separately
/// checks terminal submission, since earlier input may include part of a command.
enum DestructiveShellText {
    static func isDestructive(_ text: String, inTerminal: Bool = false) -> Bool {
        // Shell output operators may be glued to a word. Avoid treating prose
        // comparisons in a document as writes to files.
        if text.contains(">") {
            let first = text.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
            if inTerminal || first.hasPrefix(">") || redirectCommands.contains(commandName(first)) { return true }
        }
        let expanded = text
            .replacingOccurrences(of: "${IFS}", with: " ")
            .replacingOccurrences(of: "$IFS", with: " ")
        let collapsed = collapseWhitespace(expanded.lowercased())
        if legacyPatterns.contains(where: { collapsed.contains($0) }) { return true }
        if matchesAny(of: textPatterns, in: collapsed) { return true }
        return commandSegments(in: expanded).contains { isDestructiveSegment($0, depth: 0, inTerminal: inTerminal) }
    }

    // MARK: - Fixed patterns

    /// Phrases that are destructive wherever they appear, matched after whitespace is collapsed.
    private static let legacyPatterns: [String] = [
        "rm -rf", "rm -fr", "sudo ", "mkfs", "dd if=", "git push --force", "git push -f",
        "drop table", "drop database", "delete from", "truncate table", "shutdown", "reboot",
        "diskutil erase", "csrutil ",
    ]

    private static let fileRemovers: Set<String> = ["rm", "srm", "shred", "unlink"]
    /// Outside a terminal, avoid mistaking sentences like “Unlink your account from Google” for commands.
    private static let wordLikeRemovers: Set<String> = ["shred", "unlink"]
    private static let ownershipChangers: Set<String> = ["chmod", "chown", "chgrp"]
    private static let redirectCommands: Set<String> = [":", "echo", "printf", "cat", "dd", "curl", "wget", "sed", "awk", "tee"]
    private static let scriptRunners: Set<String> = ["perl", "ruby", "node", "nodejs", "php", "osascript", "lua", "deno", "bun", "swift"]
    private static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh", "fish"]
    private static let findExecFlags: Set<String> = ["-exec", "-execdir", "-ok", "-okdir"]
    /// Words that can stand in front of a command without being one.
    private static let shellKeywords: Set<String> = ["do", "then", "else", "elif", "if", "while", "until", "{", "}", "!"]
    /// Commands that only run another command; the check looks through them.
    private static let wrappers: Set<String> = [
        "sudo", "doas", "env", "command", "exec", "nohup", "time", "nice", "xargs", "builtin", "caffeinate",
        "eval", "timeout", "gtimeout", "arch", "stdbuf", "setsid", "watch", "ssh",
    ]
    private static let destructiveDiskutilVerbs = [
        "erase", "secureerase", "zerodisk", "randomdisk", "partitiondisk", "reformat",
    ]
    /// Characters that end one shell command and start the next.
    private static let commandSeparators: Set<Character> = ["\n", "\r", ";", "&", "|", "(", ")", "`"]
    /// Quoting characters the shell removes before it runs a word: `"r"m` and `\rm` are `rm`.
    private static let quotingCharacters: Set<Character> = ["\"", "'", "\\"]
    private static let maxWrapperDepth = 3
    /// A wrapper's own options come first, so the wrapped command starts within a few words.
    private static let maxWrapperOptionTokens = 12

    private static let pathPrefix = #"(?:/\S*/)?"#
    private static let privilegePrefix = #"(?:(?:sudo|doas|env|command|exec)\s+(?:-\S+\s+)*)*"#
    private static let shellPattern = #"(?:ba|z|da|k|fi)?sh"#
    private static let interpreterPattern = #"(?:(?:ba|z|da|k|fi)?sh|python[0-9.]*|perl|ruby|node|php|osascript)"#
    private static let textPatterns: [NSRegularExpression] = [
        // Anything piped into a shell runs as commands: `cat f | sh`, `… | base64 -d | sudo bash`.
        #"\|\s*"# + privilegePrefix + pathPrefix + shellPattern + #"(?=$|[\s;&|)])"#,
        // `curl … | python3`, with optional `sudo`/`env` and a path in front of the interpreter.
        #"\b(?:curl|wget)\b[^|]*\|\s*"# + privilegePrefix + pathPrefix + interpreterPattern + #"\b"#,
        // `bash -c "$(curl …)"`, `sh <(curl …)`, `` eval `curl …` ``.
        #"\b(?:"# + interpreterPattern + #"|eval|source)\b.*(?:\$\(|<\(|`)\s*(?:curl|wget)\b"#,
        // A command produced by `$(…)` cannot be read here, so it is treated as unknown.
        #"(?:^|[;&|({]\s*)\$\("#,
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    // MARK: - Parsing

    private static func collapseWhitespace(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func matchesAny(of patterns: [NSRegularExpression], in text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return patterns.contains { $0.firstMatch(in: text, range: range) != nil }
    }

    /// Splits text into shell commands, each a list of words with their quoting removed.
    private static func commandSegments(in text: String) -> [[String]] {
        text.split(whereSeparator: { commandSeparators.contains($0) }).compactMap { segment in
            let tokens = segment.split(whereSeparator: \.isWhitespace)
                .map { String($0.filter { !quotingCharacters.contains($0) }) }
                .filter { !$0.isEmpty }
            return tokens.isEmpty ? nil : tokens
        }
    }

    /// `/bin/rm` and `RM` are both `rm`.
    private static func commandName(_ token: String) -> String {
        (token.split(separator: "/").last.map(String.init) ?? token).lowercased()
    }

    private static func isShortFlag(_ token: String) -> Bool {
        token.hasPrefix("-") && !token.hasPrefix("--") && token.count > 1
    }

    /// `FOO=1`, the prefix form that sets a variable for one command.
    private static func isAssignment(_ token: String) -> Bool {
        guard let equals = token.firstIndex(of: "="), equals != token.startIndex,
              let first = token.first, first.isLetter || first == "_" else { return false }
        return token[..<equals].allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    /// `$cmd`, `${cmd}` or `{rm,-rf,~}` in command position: the shell decides what runs.
    private static func isUnreadableCommand(_ token: String) -> Bool {
        if token.hasPrefix("{") { return token.contains(",") }
        guard token.hasPrefix("$"), let next = token.dropFirst().first else { return false }
        return next.isLetter || next == "_" || next == "{"
    }

    private static func looksLikeFileArgument(_ token: String) -> Bool {
        token.hasPrefix("-") || token.contains { "/.~*".contains($0) }
    }

    // MARK: - Command rules

    /// A segment as typed: keywords and `VAR=value` prefixes may come before the command.
    private static func isDestructiveSegment(_ tokens: [String], depth: Int, inTerminal: Bool) -> Bool {
        let command = Array(tokens.drop { shellKeywords.contains($0.lowercased()) || isAssignment($0) })
        guard let first = command.first, depth <= maxWrapperDepth else { return false }
        return isUnreadableCommand(first) || isDestructiveCommand(command, depth: depth, inTerminal: inTerminal)
    }

    private static func isDestructiveCommand(_ tokens: [String], depth: Int, inTerminal: Bool) -> Bool {
        guard let first = tokens.first else { return false }
        let name = commandName(first)
        let arguments = Array(tokens.dropFirst())
        let lowered = arguments.map { $0.lowercased() }

        if wrappers.contains(name) {
            // xargs supplies the file names on stdin, so `xargs rm` has no visible argument.
            if name == "xargs", arguments.contains(where: { fileRemovers.contains(commandName($0)) }) {
                return true
            }
            // The wrapper's options and their values come first (`nice -n 10 rm x`,
            // `timeout 5 rm x`), so try each of the next few words as the wrapped command.
            return arguments.indices.prefix(maxWrapperOptionTokens).contains { start in
                isDestructiveSegment(Array(arguments[start...]), depth: depth + 1, inTerminal: inTerminal)
            }
        }
        if shells.contains(name), arguments.contains(where: { isShortFlag($0) && $0.contains("c") }) {
            // Inline shell programs can construct commands dynamically.
            return true
        }
        if name.hasPrefix("python") || scriptRunners.contains(name) {
            if lowered.contains(where: {
                $0 == "eval" || $0 == "--eval" || $0.hasPrefix("--eval=")
                    || (isShortFlag($0) && ($0.contains("e") || $0.contains("c") || $0.hasPrefix("-r")))
            }) { return true }
        }
        if ["kill", "killall", "pkill", "launchctl", "format", "uninstall"].contains(name) {
            return isDestructiveSpecialCommand(name: name, arguments: arguments, lowered: lowered, inTerminal: inTerminal)
        }
        if (inTerminal && name.hasPrefix("!"))
            || (["brew", "npm", "pnpm", "pip", "pip3", "yarn", "gem", "cargo"].contains(name)
                && lowered.contains(where: { ["remove", "uninstall", "rm"].contains($0) })) { return true }
        if fileRemovers.contains(name) {
            guard let target = arguments.first else { return false }
            return inTerminal || !wordLikeRemovers.contains(name) || arguments.count == 1 || looksLikeFileArgument(target)
        }
        if name.hasPrefix("mkfs") || name.hasPrefix("newfs") {
            return true
        }

        switch name {
        case "find":
            if lowered.contains("-delete") { return true }
            return lowered.indices.contains { index in
                findExecFlags.contains(lowered[index])
                    && index + 1 < arguments.count
                    && fileRemovers.contains(commandName(arguments[index + 1]))
            }
        case "git":
            return isDestructiveGit(arguments: arguments, lowered: lowered)
        case "sed":
            return arguments.contains { token in
                token == "--in-place" || token.hasPrefix("--in-place=")
                    || (isShortFlag(token) && token.contains("i"))
            }
        case "mv":
            return arguments.count >= 2
                || lowered.contains("-f") || lowered.contains("--force")
        case "truncate":
            return !arguments.isEmpty && (
                inTerminal
                    || lowered.contains { $0.hasPrefix("-") }
                    || arguments.contains { looksLikeFileArgument($0) }
            )
        case "rsync":
            return lowered.contains {
                $0 == "--delete" || $0.hasPrefix("--delete-") || $0 == "--remove-source-files"
            }
        case "tee":
            return !arguments.isEmpty && (
                inTerminal
                    || lowered.contains { $0 == "-a" || $0 == "--append" }
                    || arguments.contains { $0.contains("/") || $0.contains("~") || $0.contains(".") }
            )
        case "cp":
            if lowered.contains("/dev/null") || lowered.contains("/dev/zero") {
                return true
            }
            return arguments.count >= 2
                && lowered.contains { $0 == "--force" || (isShortFlag($0) && $0.contains("f")) }
        case "dd":
            return lowered.contains { $0.hasPrefix("of=") }
        case "diskutil":
            if lowered.contains(where: { verb in destructiveDiskutilVerbs.contains { verb.hasPrefix($0) } }) {
                return true
            }
            return lowered.contains("apfs") && lowered.contains { $0.hasPrefix("delete") }
        default:
            // chmod/chown/chgrp are case-sensitive: `-R` recurses, `-r` is a permission.
            return ownershipChangers.contains(name)
                && arguments.contains { $0 == "--recursive" || (isShortFlag($0) && $0.contains("R")) }
        }
    }

    private static let launchctlMutatingSubcommands: Set<String> = [
        "bootout", "unload", "remove", "disable", "kill", "kickstart",
        "bootstrap", "load", "enable", "setenv", "unsetenv", "reboot",
        "submit", "stop",
    ]

    private static let proseDeterminers: Set<String> = [
        "the", "a", "an", "my", "this", "that", "our", "your", "all", "any", "every",
    ]

    private static func isDestructiveSpecialCommand(
        name: String,
        arguments: [String],
        lowered: [String],
        inTerminal: Bool
    ) -> Bool {
        guard !arguments.isEmpty else { return false }
        switch name {
        case "launchctl":
            return lowered.first.map { launchctlMutatingSubcommands.contains($0) } ?? false
        case "kill":
            return lowered.contains { arg in
                if arg == "-l" || arg == "-L" { return false }
                if arg.hasPrefix("%"), arg.count > 1 { return true }
                if arg.hasPrefix("-"), arg.count > 1 { return true }
                return arg.allSatisfy(\.isNumber)
            }
        case "killall", "pkill":
            if lowered.contains(where: { $0.hasPrefix("-") }) || inTerminal {
                return true
            }
            guard let firstArg = lowered.first else { return false }
            return !proseDeterminers.contains(firstArg)
        case "format":
            return lowered.contains { arg in
                if arg.hasPrefix("-"), arg.count > 1 { return true }
                if arg.hasPrefix("/dev/") { return true }
                if arg.hasPrefix("disk"), arg.dropFirst(4).allSatisfy(\.isNumber), arg.count > 4 { return true }
                if arg.count == 2, arg.first?.isLetter == true, arg.last == ":" { return true }
                return false
            }
        case "uninstall":
            guard inTerminal else { return false }
            return arguments.count == 1
                || arguments.contains { looksLikeFileArgument($0) }
        default:
            return false
        }
    }

    private static func isDestructiveGit(arguments: [String], lowered: [String]) -> Bool {
        var idx = 0
        while idx < lowered.count {
            let tok = lowered[idx]
            if tok == "-c" || tok == "--git-dir" || tok == "--work-tree" || tok == "--namespace" || tok == "--exec-path" {
                idx += 2
                continue
            }
            if tok.hasPrefix("-") {
                idx += 1
                continue
            }
            if tok == "rm" { return true }
            break
        }
        let forceFlag = lowered.contains { $0.hasPrefix("--force") || (isShortFlag($0) && $0.contains("f")) }
        if lowered.contains("reset") && lowered.contains("--hard") { return true }
        if lowered.contains("clean") && forceFlag { return true }
        if lowered.contains("push") {
            // `+main` forces one branch and `:main` deletes it, without any flag.
            let rewritingRefspec = arguments.contains { $0.count > 1 && ($0.hasPrefix("+") || $0.hasPrefix(":")) }
            return forceFlag || rewritingRefspec || lowered.contains("--mirror") || lowered.contains("--delete")
        }
        // Throwing away local work: every change, a stash, or an unmerged branch.
        if lowered.contains("checkout") && lowered.contains(".") { return true }
        if lowered.contains("restore") && lowered.contains(".") && !lowered.contains("--staged") { return true }
        if lowered.contains("stash") && (lowered.contains("drop") || lowered.contains("clear")) { return true }
        return lowered.contains("branch") && arguments.contains("-D")
    }
}
