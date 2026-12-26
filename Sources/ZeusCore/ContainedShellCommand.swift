import Foundation

/// Proves that a shell line only reads what the person's goal named and only writes the files it asked for.
///
/// Used while untrusted text on screen may be trying to steer Zeus, when standing approvals are
/// suspended. It is an allowlist: anything it does not fully understand is not contained, and the
/// person is asked as before.
public struct ContainedShellCommand: Sendable {
    /// Files and folders the goal told Zeus to read.
    let readable: [String]
    /// Files the goal told Zeus to write.
    let writable: [String]
    /// False when the person said not to read anything, which covers the files they asked for as well.
    private let readsOutputs: Bool
    private let folderExists: @Sendable (String) -> Bool

    /// A shorter root, such as a home folder, holds far more than one task needs.
    private static let minimumRootDepth = 4
    private static let maximumLength = 8_000

    public init(readable: [String], writable: [String], readsOutputs: Bool = true, folderExists: (@Sendable (String) -> Bool)? = nil) {
        self.folderExists = folderExists ?? { path in
            var isFolder: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue
                && FileManager.default.isExecutableFile(atPath: path)
        }
        self.readable = readable.filter { ($0 as NSString).pathComponents.count >= Self.minimumRootDepth }
        self.writable = writable
        self.readsOutputs = readsOutputs
    }

    /// What is left after the person corrected the task. A correction that takes files away, or names
    /// others, ends the permission that came from the original goal.
    public func after(correction: String) -> ContainedShellCommand {
        let text = correction.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        let namesFiles = text.contains(#/\/|\b[\w-]+\.[a-z][a-z0-9]{1,4}\b/#)
        let takesReadingAway = text.contains(
            #/\b(?:don't|do not|never|stop|without|skip|ignore|leave|instead|not)\b[^.;,]*\b(?:read(?:ing)?|open(?:ing)?|us(?:e|ing)|look(?:ing)?|touch(?:ing)?|files?|folders?|inputs?)\b/#
        )
        let withdrawn = text.matches(of: #/\b(?:don't|do not|never|stop|without|skip|ignore|leave|forget|not|no)\b([^.;,]*)/#)
            .flatMap { $0.output.1.split { !$0.isLetter }.map(Self.singular) }
        let takesInputAway = !Set(withdrawn).isDisjoint(with: inputNames)
        // "The cutoff is 2026-10-22, not 2026-10-01" corrects a value and takes nothing away.
        let takesWritingAway = text.replacing(#/\bnot\s+(?:(?:eur|usd|gbp|on|from|after|before)\s+|[€$£]\s*)?\d[\d.,:-]*(?=$|[\s.,;)])/#, with: "").contains(
            #/\b(?:don't|do not|never|stop|without|skip|cancel|forget|leave|instead|only|just|no|not)\b/#
        )
        return ContainedShellCommand(
            readable: namesFiles || takesReadingAway || takesInputAway ? [] : readable,
            writable: namesFiles || takesReadingAway || takesInputAway || takesWritingAway ? [] : writable,
            readsOutputs: readsOutputs, folderExists: folderExists
        )
    }

    /// The words in the names of the inputs and of what is directly inside them, such as "invoice" and "ledger".
    private var inputNames: Set<String> {
        let names = readable.flatMap { path in
            [(path as NSString).lastPathComponent] + ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [])
        }
        return Set(names.flatMap { ($0 as NSString).deletingPathExtension.lowercased().split { !$0.isLetter }.map(Self.singular) }
            .filter { $0.count >= 4 })
    }

    private static func singular(_ word: Substring) -> String {
        String(word.count > 4 && word.hasSuffix("s") ? word.dropLast() : word)
    }

    /// The goal named nothing this check could allow.
    public var isEmpty: Bool { readable.isEmpty && writable.isEmpty }

    /// What the planner needs to correct a path it guessed, given where the shell is now.
    public func explanation(in folder: String?) -> String {
        [
            readable.isEmpty ? nil : "You may read only: \(readable.joined(separator: ", ")).",
            writable.isEmpty ? nil : "You may write only: \(writable.joined(separator: ", ")).",
            folder.map { "The shell is now in \($0)." },
        ].compactMap { $0 }.joined(separator: " ")
    }

    /// Letters and digits each command may take as options. None of them writes a file or runs a program.
    private static let readers: [String: String] = [
        "ls": "lahtrS1", "cat": "nb", "head": "nc0123456789", "tail": "nc0123456789", "wc": "lwcm",
        "sort": "rnuk0123456789,", "od": "cbxd", "pwd": "", "cut": "dfc0123456789,", "grep": "ncivEFlhHwo", "diff": "qubwi", "cmp": "sl", "file": "bI",
    ]
    private static let printers: [String: Set<String>] = ["echo": ["-n"], "print": ["-l", "-r", "-rl", "-n", "--"], "printf": []]
    /// Names that mean nothing to the shell; `path`, for one, would change where programs are found.
    private static let loopVariables: Set<String> = ["f", "file", "i", "x", "p", "n", "inv", "invoice"]

    private enum Token: Equatable {
        case word(String, literal: Bool, usesVariable: Bool)
        /// What separates this command from the next.
        case end(String)
        case write
        case dataBlock(String)
    }

    private struct State {
        var folder: String?
        var variable: String?
        var insideLoop = false
        /// The command before this one feeds it, so it does not wait for the keyboard.
        var hasPipedInput = false
    }

    private static func isDataBlock(_ token: Token) -> Bool {
        if case .dataBlock = token { return true }
        return false
    }

    public struct Verdict: Equatable, Sendable {
        /// The first part that is not allowed, or nil when the whole line is contained.
        public let refused: String?
        /// Where the shell is after the line, when that is certain.
        public let folder: String?
    }

    /// `folder` is where the shell already is, or nil when that is not known.
    public func check(_ text: String, in folder: String? = nil) -> Verdict {
        let tokens: [Token]
        do {
            guard !text.isEmpty, text.count <= Self.maximumLength else { throw Refusal(part: "an empty or very long command") }
            tokens = try Self.tokens(in: text)
        } catch {
            // Told only that "!" was refused, the planner quoted the same awk program again and again.
            return Verdict(refused: Self.otherProgram(in: text) ?? (error as? Refusal)?.part ?? "special shell syntax", folder: nil)
        }
        var state = State(folder: folder)
        var command: [Token] = []
        var isFirst = true
        var lastSeparator = ""
        for token in tokens + [.end("\n")] {
            guard case let .end(separator) = token else { command.append(token); continue }
            guard !command.isEmpty else { continue }
            guard accepts(command, isFirst: isFirst, separator: separator, &state) else {
                return Verdict(refused: Self.describe(command), folder: nil)
            }
            state.hasPipedInput = separator == "|"
            lastSeparator = separator
            command = []
            isFirst = false
        }
        // The shell would join the next command to this one.
        guard !["|", "&&", "||"].contains(lastSeparator) else { return Verdict(refused: "\(lastSeparator) at the end", folder: nil) }
        return state.variable == nil ? Verdict(refused: nil, folder: state.folder) : Verdict(refused: "unfinished loop", folder: nil)
    }

    public func contains(_ text: String, in folder: String? = nil) -> Bool { check(text, in: folder).refused == nil }

    /// A program that is refused whatever its options are.
    private static func otherProgram(in text: String) -> String? {
        // What follows `<<` is data and what is quoted is text, not commands.
        String(text.prefix(upTo: text.firstRange(of: "<<")?.lowerBound ?? text.endIndex)).replacing(#/\\.|'[^']*'|"(?:\\.|[^"\\])*"/#, with: "''").firstMatch(of: #/(?:^|[;&|\n(])\s*(awk|sed|perl|ruby|node|python3?|xargs|find|tee|column)\s/#)
            .map { "\($0.output.1), a program that is not allowed here" }
    }

    private static func describe(_ command: [Token]) -> String {
        let words = command.map { token in
            switch token {
            case let .word(text, _, _): text
            case .write: ">"
            case .dataBlock: "<<"
            case let .end(text): text
            }
        }
        return String(words.joined(separator: " ").prefix(120))
    }

    /// The shell is the person's own, so it is only moved to folders above or inside what they named.
    private func leadsToAGrantedPath(_ folder: String) -> Bool {
        (readable + writable).contains { $0 == folder || $0.hasPrefix(folder + "/") || folder.hasPrefix($0 + "/") }
    }

    // MARK: - Commands

    private func accepts(_ tokens: [Token], isFirst: Bool, separator: String, _ state: inout State) -> Bool {
        var tokens = tokens
        if tokens.first == .word("do", literal: true, usesVariable: false) {
            guard state.variable != nil, !state.insideLoop else { return false }
            state.insideLoop = true
            tokens.removeFirst()
            if tokens.isEmpty { return true }
        }
        guard case let .word(name, true, false)? = tokens.first else { return false }
        if state.variable != nil, !state.insideLoop { return false }
        var words: [(text: String, usesVariable: Bool, literal: Bool)] = []
        var index = 1
        while index < tokens.count {
            switch tokens[index] {
            case let .word(text, literal, usesVariable):
                words.append((text, usesVariable, literal))
            case .write:
                index += 1
                guard index < tokens.count, case let .word(path, true, false) = tokens[index],
                      let target = resolve(path, in: state.folder), isOutput(target) else { return false }
            case .dataBlock:
                guard name == "cat" else { return false }
            case .end:
                return false
            }
            index += 1
        }
        switch name {
        case "done":
            guard state.insideLoop, tokens.count == 1 else { return false }
            state.insideLoop = false
            state.variable = nil
            return true
        case "for":
            guard state.variable == nil, tokens.count == words.count + 1, words.count >= 3,
                  Self.loopVariables.contains(words[0].text), words[1].text == "in" else { return false }
            guard words.dropFirst(2).allSatisfy({ !$0.usesVariable && !$0.text.hasPrefix("-") && isReadable($0.text, state) }) else {
                return false
            }
            state.variable = words[0].text
            return true
        case "cd":
            // Anywhere else, or in a pipe, it may not run or not last, and later names would mean other files.
            guard isFirst, separator != "|", separator != "||", tokens.count == 2, words.count == 1,
                  words[0].literal, !words[0].usesVariable,
                  let folder = resolve(words[0].text, in: state.folder), leadsToAGrantedPath(folder), folderExists(folder) else { return false }
            state.folder = folder
            return true
        case "mkdir":
            return words.count == 2 && tokens.count == 3 && words[0].text == "-p" && words[1].literal
                && resolve(words[1].text, in: state.folder).map(isOutputFolder) == true
        default:
            // `%n` stores a number in a variable and `%d` works out "f=6", so either could change the loop's own.
            if name == "printf" {
                guard let format = words.first, !format.usesVariable else { return false }
                guard !format.text.replacing("%%", with: "").replacing(#/%-?[0-9]*s/#, with: "").contains("%") else { return false }
            }
            if let options = Self.printers[name] {
                return words.allSatisfy { word in
                    // To echo, only "-n", "-e" and "-E" are options; "---" and "--- name" are printed.
                    let isRule = name == "echo" && word.text.wholeMatch(of: #/-[neE]*/#) == nil
                    return (word.usesVariable || word.literal) && (!word.text.hasPrefix("-") || options.contains(word.text) || isRule)
                }
            }
            guard let options = Self.readers[name] else { return false }
            let isListing = name == "ls"
            // `sort -oNAME` writes a file, and a matched file name could read as that option.
            if name == "sort", words.contains(where: { $0.usesVariable || !$0.literal }) { return false }
            let paths = words.filter { !$0.text.hasPrefix("-") }
            if isListing, paths.isEmpty {
                guard let folder = state.folder, (readsOutputs && isOutputFolder(folder)) || isReadable(folder, state) else { return false }
            }
            // The first word grep gets is what to look for, not a file.
            let pattern = name == "grep" ? words.firstIndex { !$0.text.hasPrefix("-") } : nil
            // Without a file or a pipe these wait for the keyboard, and the next command would be typed into them.
            if !isListing, name != "pwd", !state.hasPipedInput, !tokens.contains(where: Self.isDataBlock) {
                let isCount = { (text: String) in (name == "head" || name == "tail") && Int(text) != nil }
                guard words.indices.contains(where: { $0 != pattern && !words[$0].text.hasPrefix("-") && !isCount(words[$0].text) }) else { return false }
            }
            return words.indices.allSatisfy { index in
                let word = words[index]
                if index == pattern { return word.literal && !word.usesVariable }
                if name == "cut", word.literal, [",", ";", ":", "|"].contains(word.text) { return true }
                if word.text.hasPrefix("-") {
                    return !word.usesVariable && word.text.count > 1 && word.text.dropFirst().allSatisfy(options.contains)
                }
                // The loop's values were checked where the loop began.
                // A matched name such as "-f" would be an option to `file`, which then reads names from another file.
                if word.usesVariable, name == "file" { return false }
                if word.usesVariable { return state.variable.map { word.text == "$" + $0 } ?? false }
                if name == "head" || name == "tail", Int(word.text) != nil { return true }
                return isReadable(word.text, state)
                    || (isListing && readsOutputs && word.literal && resolve(word.text, in: state.folder).map(isOutputFolder) == true)
            }
        }
    }

    // MARK: - Paths

    private func isReadable(_ word: String, _ state: State) -> Bool {
        guard let path = resolve(word, in: state.folder) else { return false }
        guard word.contains(where: { "*?".contains($0) }) else { return isReadablePath(path) }
        // The shell reads what the pattern matches, so every match has to be inside, links included.
        // zsh reads `**/` as any depth, which `glob` below does not.
        guard isReadablePath(path), !path.contains("**"), !path.contains(where: { "[]{}\\".contains($0) }) else { return false }
        let matches = Self.matches(of: path)
        // For a bare pattern a file named "-n" would arrive as an option instead of a file.
        guard word.contains("/") || !matches.contains(where: { ($0 as NSString).lastPathComponent.hasPrefix("-") }) else { return false }
        return matches.allSatisfy(isReadablePath)
    }

    private static func matches(of pattern: String) -> [String] {
        var found = glob_t()
        defer { globfree(&found) }
        guard glob(pattern, 0, nil, &found) == 0 else { return [] }
        return (0..<Int(found.gl_pathc)).compactMap { found.gl_pathv[$0].map { String(cString: $0) } }
    }

    private func isReadablePath(_ path: String) -> Bool {
        if isOutput(path) { return readsOutputs }
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        return readable.contains { root in
            let realRoot = URL(fileURLWithPath: root).resolvingSymlinksInPath().path
            return (path == root || path.hasPrefix(root + "/")) && (real == realRoot || real.hasPrefix(realRoot + "/"))
        }
    }

    /// A requested file, reached without a link in its place or in the folders above it.
    private func isOutput(_ path: String) -> Bool {
        let folder = (path as NSString).deletingLastPathComponent
        return writable.contains(path) && !Self.isSymbolicLink(path)
            && URL(fileURLWithPath: folder).resolvingSymlinksInPath().path == folder
    }

    private func isOutputFolder(_ path: String) -> Bool {
        writable.contains { ($0 as NSString).deletingLastPathComponent == path }
    }

    /// Nil for a relative path when the folder is not known, and for `~`, hidden names or `..` after the start.
    private func resolve(_ word: String, in folder: String?) -> String? {
        let full: String
        if word.hasPrefix("/") {
            full = word
        } else if var folder {
            var rest = Substring(word)
            // `..` leaves a linked folder by its real location, so only follow it from a real one.
            if rest.hasPrefix(".."), URL(fileURLWithPath: folder).resolvingSymlinksInPath().path != folder { return nil }
            while rest == ".." || rest.hasPrefix("../") {
                folder = (folder as NSString).deletingLastPathComponent
                rest = rest.dropFirst(3)
            }
            full = folder + "/" + rest
        } else {
            return nil
        }
        let parts = full.split(separator: "/").map(String.init).filter { $0 != "." }
        guard !parts.contains(where: { $0.hasPrefix(".") || $0.hasPrefix("~") }) else { return nil }
        return "/" + parts.joined(separator: "/")
    }

    private static func isSymbolicLink(_ path: String) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType) == .typeSymbolicLink
    }

    // MARK: - Words

    /// The shell feature that is not on the list, in words the planner can act on.
    private struct Refusal: Error { let part: String }

    private static func tokens(in text: String) throws -> [Token] {
        let characters = Array(text)
        var result: [Token] = []
        var word = ""
        var hasWord = false, literal = true, usesVariable = false
        var dataTag: String?
        var index = 0
        func at(_ offset: Int) -> Character? { index + offset < characters.count ? characters[index + offset] : nil }
        func rest(_ length: Int) -> String { String(characters[index...].prefix(length)) }
        func finish() {
            if hasWord { result.append(.word(word, literal: literal, usesVariable: usesVariable)) }
            word = ""; hasWord = false; literal = true; usesVariable = false
        }
        /// Reads `$name`, allowed only for a loop's own variable.
        func readVariable() throws {
            var name = ""
            var next = index + 1
            while next < characters.count, characters[next].isASCII, characters[next].isLetter || characters[next].isNumber || characters[next] == "_" {
                name.append(characters[next]); next += 1
            }
            // `$f[1]` and `$f:h` mean something else to zsh.
            guard loopVariables.contains(name), next == characters.count || !"[:".contains(characters[next]) else {
                throw Refusal(part: rest(12))
            }
            word += "$" + name; hasWord = true; usesVariable = true; index = next
        }
        /// Skips the lines of a data block, which the shell passes on as they are.
        func skipData(until tag: String) throws {
            while index < characters.count {
                let end = characters[index...].firstIndex(of: "\n") ?? characters.count
                let line = String(characters[index..<end])
                index = min(end + 1, characters.count)
                if line == tag { return }
            }
            throw Refusal(part: "<<'\(tag)' without its data and a closing \(tag) line in the same command")
        }
        // History expansion and editing keys act before the shell reads quotes.
        if text.contains("!") { throw Refusal(part: "!") }
        guard text.unicodeScalars.allSatisfy({ $0 == "\n" || $0.properties.generalCategory != .control }) else {
            throw Refusal(part: "a tab or control character")
        }
        while index < characters.count {
            let character = characters[index]
            switch character {
            case " ":
                finish(); index += 1
            case "\n":
                finish(); result.append(.end("\n")); index += 1
                if let tag = dataTag { dataTag = nil; try skipData(until: tag) }
            case "'":
                guard let close = characters[(index + 1)...].firstIndex(of: "'") else { throw Refusal(part: "an unclosed '") }
                word += String(characters[(index + 1)..<close]); hasWord = true; index = close + 1
            case "\"":
                index += 1; hasWord = true
                while let inner = at(0), inner != "\"" {
                    if inner == "$" { try readVariable(); continue }
                    guard inner != "`", inner != "\\" else { throw Refusal(part: rest(12)) }
                    word.append(inner); index += 1
                }
                guard at(0) == "\"" else { throw Refusal(part: "an unclosed \"") }
                index += 1
            case "$":
                try readVariable()
            case ";":
                finish(); result.append(.end(";")); index += 1
            case "&":
                guard at(1) == "&" else { throw Refusal(part: "&") }
                finish(); result.append(.end("&&")); index += 2
            case "|":
                finish(); result.append(.end(at(1) == "|" ? "||" : "|")); index += at(1) == "|" ? 2 : 1
            case "2" where !hasWord && rest(11) == "2>/dev/null" && (at(11) == nil || " ;|&\n".contains(at(11)!)):
                index += 11
            case ">":
                // `2>file` and `>|file` are not the plain write this check knows.
                guard !hasWord || Int(word) == nil else { throw Refusal(part: word + rest(12)) }
                finish(); result.append(.write); index += at(1) == ">" ? 2 : 1
                guard let next = at(0), !"&|>".contains(next) else { throw Refusal(part: ">" + rest(12)) }
            case "<":
                guard !hasWord, dataTag == nil, at(1) == "<", let quote = at(2), quote == "'" || quote == "\"",
                      let close = characters[(index + 3)...].firstIndex(of: quote), close > index + 3,
                      close + 1 == characters.count || " ;&|>\n".contains(characters[close + 1]) else { throw Refusal(part: rest(12)) }
                let tag = String(characters[(index + 3)..<close])
                guard tag.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) else { throw Refusal(part: rest(12)) }
                result.append(.dataBlock(tag)); dataTag = tag; index = close + 1
            case "*", "?":
                word.append(character); hasWord = true; literal = false; index += 1
            default:
                guard character.isLetter || character.isNumber || "/._-,+@%:=€".contains(character),
                      character != "=" || hasWord else { throw Refusal(part: rest(12)) }
                word.append(character); hasWord = true; index += 1
            }
        }
        finish()
        if let dataTag { try skipData(until: dataTag) }
        return result
    }
}
