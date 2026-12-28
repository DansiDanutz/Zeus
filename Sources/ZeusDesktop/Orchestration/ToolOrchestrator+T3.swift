import Darwin
import Foundation
import ZeusCore

/// Gives work to an agent in T3 Code with its `t3 thread` command, and brings the reply back.
extension LocalToolOrchestrator {
    private struct Options: Decodable {
        var thread: String?
        var project: String?
        var provider: String?
        var model: String?
        var title: String?
        var worktree: String?
        var branch: String?
    }

    func executeT3(_ command: OrchestrateCommand) async -> OrchestrateResult {
        guard let t3 = t3ExecutableOverride ?? locate("t3") else {
            return Self.failure("The t3 command is not installed. Open T3 Code once, or run the task in the shell with codex or claude.", exitCode: 127)
        }
        let options = command.input.flatMap { try? JSONDecoder().decode(Options.self, from: Data($0.utf8)) } ?? Options()
        let homes = t3ExecutableOverride == nil ? runningT3Homes() : [nil]
        guard !homes.isEmpty else { return Self.failure("T3 Code is not running. Open it first.", exitCode: 1) }

        if let thread = options.thread {
            let isLook = command.target.lowercased() == "show"
            let arguments = isLook ? ["show", "--messages", "3", thread] : ["send", "--wait", thread, "-"]
            return await firstThatKnows(homes, arguments, t3: t3, command, message: isLook ? nil : command.target)
        }
        let project = ((command.cwd ?? options.project ?? "~") as NSString).expandingTildeInPath
        let named = [("provider", options.provider), ("model", options.model), ("title", options.title), ("worktree", options.worktree), ("branch", options.branch)]
        let arguments = ["start", "--wait"] + named.flatMap { name, value in value.map { ["--\(name)", $0] } ?? [] } + [project, "-"]
        let result = await firstThatKnows(homes, arguments, t3: t3, command, message: command.target)
        guard Self.isUnknown(result), FileManager.default.fileExists(atPath: project) else { return result }
        // Nothing was started yet, as T3 Code does not know the folder.
        let added = await runProgram(t3, ["project", "add"] + Self.base(homes[0]) + [project], input: nil, folder: nil, timeoutSeconds: 60)
        guard added.ok else { return report(added, command) }
        return await firstThatKnows([homes[0]], arguments, t3: t3, command, message: command.target)
    }

    private func firstThatKnows(_ homes: [String?], _ arguments: [String], t3: String, _ command: OrchestrateCommand, message: String?) async -> OrchestrateResult {
        var result = Self.failure("T3 Code is not running. Open it first.")
        for home in homes {
            let all = ["thread", arguments[0]] + Self.base(home) + arguments.dropFirst()
            result = report(await runProgram(t3, all, input: message, folder: nil, timeoutSeconds: command.timeoutSeconds), command)
            guard Self.isUnknown(result) else { break }
        }
        return result
    }

    private static func base(_ home: String?) -> [String] { home.map { ["--base-dir", $0] } ?? [] }

    private static func isUnknown(_ result: OrchestrateResult) -> Bool {
        !result.ok && result.error?.range(of: #"no t3 code project matches|thread\b.*\b(?:not found|does not exist|unknown)"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private func report(_ result: OrchestrateResult, _ command: OrchestrateCommand) -> OrchestrateResult {
        let lines = (result.error ?? "").components(separatedBy: "\n").filter { !$0.contains(":ERROR:electron") }
        let thread = lines.firstNonNil { $0.wholeMatch(of: /Thread (\S+)/).map { String($0.1) } }
        let said = lines.filter { $0.wholeMatch(of: /Thread \S+/) == nil }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let error: String? = if result.ok { nil }
            else if result.exitCode == -1, let thread {
                "T3 thread \(thread) is still working after \(command.timeoutSeconds) s. Do not start it again. "
                    + "Look at it later: kind t3, target \"show\", input {\"thread\":\"\(thread)\"}."
            } else { said.isEmpty ? "T3 Code failed with code \(result.exitCode)." : said }
        let output = thread.map { result.ok ? "\(result.output)\n[T3 thread \($0)]" : result.output } ?? result.output
        return OrchestrateResult(ok: result.ok, exitCode: result.exitCode, output: Self.forModel(output), error: error.map(Self.forModel), durationMs: result.durationMs)
    }

    /// The data folders of the T3 Code servers that run on this Mac.
    private func runningT3Homes() -> [String?] {
        struct Runtime: Decodable { let pid: Int32 }
        let home = environment["HOME"] ?? NSHomeDirectory()
        let folders = [environment["T3CODE_HOME"], "\(home)/.t3-desktop", "\(home)/.t3"].compactMap { $0 }
        return folders.enumerated().filter { index, folder in
            guard folders.firstIndex(of: folder) == index,
                  let data = FileManager.default.contents(atPath: "\(folder)/userdata/server-runtime.json"),
                  let runtime = try? JSONDecoder().decode(Runtime.self, from: data) else { return false }
            return runtime.pid > 0 && kill(runtime.pid, 0) == 0
        }.map(\.element)
    }
}

private extension Sequence {
    func firstNonNil<T>(_ transform: (Element) -> T?) -> T? {
        for element in self { if let found = transform(element) { return found } }
        return nil
    }
}
