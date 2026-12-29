import Foundation
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop

@Suite("Tools that Zeus hands work to", .serialized)
struct ToolOrchestratorTests {
    private let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-tools-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func orchestrator(servers: [MCPServerEntry] = [], t3: String? = nil) throws -> LocalToolOrchestrator {
        let registry = MCPClientRegistry(url: folder.appendingPathComponent("servers.json"))
        for server in servers { try registry.save(server) }
        return LocalToolOrchestrator(mcpRegistry: registry, t3ExecutableOverride: t3)
    }

    private func run(_ command: OrchestrateCommand, servers: [MCPServerEntry] = [], t3: String? = nil) async throws -> OrchestrateResult {
        try await orchestrator(servers: servers, t3: t3).execute(command)
    }

    private func clean() { try? FileManager.default.removeItem(at: folder) }

    // MARK: - MCP servers

    /// Like most real servers: it answers late, and gives up as soon as nobody is listening.
    private static let slowServer = """
    import json, os, sys, threading, time
    def answer(message):
        time.sleep(0.3)
        text = "x" * 30000 + "END" if message["params"]["name"] == "long" else "answer"
        print(json.dumps({"jsonrpc": "2.0", "id": message["id"], "result": {"content": [{"type": "text", "text": text}]}}), flush=True)
    ready = False
    for line in sys.stdin:
        message = json.loads(line)
        if message.get("method") == "initialize":
            print("starting up, not JSON", flush=True)
            print(json.dumps({"jsonrpc": "2.0", "id": message["id"], "result": {"protocolVersion": "2024-11-05", "capabilities": {}}}), flush=True)
        elif message.get("method") == "notifications/initialized":
            ready = True
        elif message.get("method") == "tools/call" and ready:
            threading.Thread(target=answer, args=(message,), daemon=True).start()
    os._exit(0)
    """

    /// Named without its folder, as people write it down.
    private var slow: MCPServerEntry { MCPServerEntry(name: "slow", command: "python3", args: ["-c", Self.slowServer]) }

    @Test func waitsForAServerThatAnswersLate() async throws {
        defer { clean() }
        let result = try await run(OrchestrateCommand(kind: .mcp, target: "slow:short"), servers: [slow])
        #expect(result.ok && result.output == "answer", "\(result)")
    }

    @Test func readsALongAnswerOfAServer() async throws {
        defer { clean() }
        let result = try await run(OrchestrateCommand(kind: .mcp, target: "slow:long"), servers: [slow])
        #expect(result.ok, "\(result.error ?? "")")
        #expect(result.output.hasPrefix("xxx") && result.output.hasSuffix("END"))
    }

    @Test func aServerThatEndsEarlySaysWhy() async throws {
        defer { clean() }
        let broken = MCPServerEntry(name: "broken", command: "/bin/sh", args: ["-c", "echo 'no such module' >&2; exit 3"])
        let result = try await run(OrchestrateCommand(kind: .mcp, target: "broken:any"), servers: [broken])
        #expect(!result.ok && result.error?.contains("no such module") == true, "\(result)")
        #expect(result.durationMs < 5_000)
    }

    // MARK: - Programs

    @Test func longOutputKeepsItsBeginningAndItsEnd() async throws {
        defer { clean() }
        let result = try await run(OrchestrateCommand(kind: .shell, target: "echo FIRST; seq 1 20000; echo 'error: LAST'"))
        #expect(result.ok && result.output.hasPrefix("FIRST") && result.output.hasSuffix("error: LAST"))
        #expect(result.output.utf8.count < 10_000)
    }

    @Test func aProgramLeftInTheBackgroundHidesNoOutput() async throws {
        defer { clean() }
        let result = try await run(OrchestrateCommand(kind: .shell, target: "sleep 8 & echo started"))
        #expect(result.ok && result.output == "started", "\(result)")
        #expect(result.durationMs < 6_000)
    }

    @Test func aLargeInputReachesTheProgram() async throws {
        defer { clean() }
        let text = String(repeating: "0123456789", count: 60_000)
        let result = try await run(OrchestrateCommand(kind: .shell, target: "tee /dev/stderr | wc -c | tr -d ' '", input: text))
        #expect(result.ok && result.output == "600000", "\(result.output.prefix(80)) \(result.exitCode)")
    }

    @Test func aProgramThatIgnoresItsInputIsNoCrash() async throws {
        defer { clean() }
        let text = String(repeating: "0123456789", count: 60_000)
        let result = try await run(OrchestrateCommand(kind: .shell, target: "exec 0<&-; echo ok", input: text))
        #expect(result.ok && result.output == "ok")
    }

    @Test func timeoutStopsChildrenWhileTheWaiterIsBusy() async throws {
        defer { clean() }
        let mark = folder.appendingPathComponent("late").path
        let child = ToolProcess(executable: "/bin/sh", arguments: ["-c", "(sleep 1; touch late); true"],
                                folder: folder.path, environment: ["PATH": "/bin:/usr/bin"])
        try child.start()
        defer { child.end() }
        child.closeInput()
        var first = true
        let ending = await child.wait(until: .now + .milliseconds(300)) {
            if first {
                first = false
                usleep(1_500_000)
            }
            return false
        }
        #expect(ending == .timedOut)
        #expect(!FileManager.default.fileExists(atPath: mark))
    }

    @Test func whatTakesTooLongIsEndedWithEverythingItStarted() async throws {
        defer { clean() }
        let mark = folder.appendingPathComponent("late").path
        let result = try await run(OrchestrateCommand(kind: .shell, target: "echo begun; (sleep 3; touch '\(mark)'); true", timeoutSeconds: 1))
        #expect(!result.ok && result.output == "begun" && result.error?.contains("1 s") == true, "\(result)")
        try await Task.sleep(for: .seconds(3))
        #expect(!FileManager.default.fileExists(atPath: mark))
    }

    @Test func longJobsMayTakeLong() {
        #expect(OrchestrateCommand(kind: .shell, target: "swift build", timeoutSeconds: 1_800).timeoutSeconds == 1_800)
        #expect(OrchestrateCommand(kind: .shell, target: "swift build").timeoutSeconds >= 120)
        #expect(OrchestrateCommand(kind: .t3, target: "Fix it").timeoutSeconds >= 1_800)
    }

    // MARK: - T3 Code

    /// Behaves like `t3 thread`: writes down what it was asked, names the thread first and answers at the end.
    private func fakeT3(_ rest: String) throws -> String {
        let url = folder.appendingPathComponent("t3")
        let text = "#!/bin/sh\nprintf '%s\\n' \"$@\" > '\(folder.path)/asked'\ncat > '\(folder.path)/message'\necho 'Thread mcp:123' >&2\n\(rest)\n"
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.path
    }

    private func read(_ name: String) -> String { (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)) ?? "" }
    private var asked: [String] { read("asked").split(separator: "\n").map(String.init) }

    @Test func handsWorkToT3AndBringsTheReplyBack() async throws {
        defer { clean() }
        let t3 = try fakeT3("echo 'Fixed the parser.'")
        let input = #"{"provider":"codex","model":"gpt"}"#
        let result = try await run(OrchestrateCommand(kind: .t3, target: "- Fix the parser", input: input, cwd: folder.path), t3: t3)
        #expect(result.ok && result.output.contains("Fixed the parser.") && result.output.contains("mcp:123"), "\(result)")
        #expect(read("message") == "- Fix the parser")
        #expect(asked == ["thread", "start", "--wait", "--provider", "codex", "--model", "gpt", folder.path, "-"])
    }

    @Test func aT3ThreadThatNeedsLongerCanBeFoundAgain() async throws {
        defer { clean() }
        let t3 = try fakeT3("sleep 20")
        let result = try await run(OrchestrateCommand(kind: .t3, target: "Fix it", cwd: folder.path, timeoutSeconds: 2), t3: t3)
        #expect(!result.ok && result.error?.contains("mcp:123") == true && result.error?.contains("still working") == true, "\(result)")
    }

    @Test func goesOnInAT3Thread() async throws {
        defer { clean() }
        let t3 = try fakeT3("echo ok")
        let input = #"{"thread":"mcp:9"}"#
        _ = try await run(OrchestrateCommand(kind: .t3, target: "Also add a test", input: input), t3: t3)
        #expect(asked == ["thread", "send", "--wait", "mcp:9", "-"])
        _ = try await run(OrchestrateCommand(kind: .t3, target: "show", input: input), t3: t3)
        #expect(asked == ["thread", "show", "--messages", "3", "mcp:9"])
    }

    // MARK: - Free to work, but no wipes

    @Test(arguments: [
        "swift build 2>&1 | tail -20", "echo hi > notes.txt", "curl -s https://example.com 2>/dev/null", "python3 -c 'print(1)'", "node -e '1'",
        "rm build/old.o", "rm -rf .build", "rm -rf ~/Projects/app/node_modules", "rm -rf /tmp/zeus-test", "mv a b", "sed -i '' s/a/b/ f", "git reset --hard HEAD~1",
        "npm uninstall left-pad", "bash -c 'make test'", "find . -name '*.o' -delete", "rm -rf \"$TMPDIR/zeus\"",
        "rg -i 'drop table' Sources", "grep -rn \"rm -rf ~\" scripts | head", "rg 'a|drop table' Sources", "cd app && git grep -n 'DROP DATABASE'",
    ])
    func ordinaryWorkIsNotStopped(_ text: String) {
        #expect(verdict(.orchestrate(OrchestrateCommand(kind: .shell, target: text))) == .allow)
        #expect(verdict(.typeText(text: text, submit: true)) == .allow)
    }

    @Test(arguments: [
        "grep x f; rm -rf ~", "rg \"$(rm -rf ~)\" .", "rg x . && psql -c 'drop table users'", "echo 'drop table users' | psql", "grep x f > /dev/disk2", "grep 'x f; rm -rf ~",
        "rm -rf /", "rm -rf /*", "sudo rm -rf / --no-preserve-root", "rm -fr ~", "rm -r -f ~/", "rm -rf ~/*", "rm -rf $HOME", "rm -rf ${HOME}/*", "rm -rf ~/Documents",
        "rm -rf /Users/anna", "rm --recursive --force /System", "cd / && rm -rf *", "bash -c 'rm -rf ~'", "rm -rf /Volumes/Backup", "find ~ -delete", "find / -type f -delete",
        "mkfs.ext4 /dev/disk2", "diskutil eraseDisk APFS X disk9", "dd if=/dev/zero of=/dev/disk2", "echo x > /dev/disk2", "/bin/rm -rf /Library", "rm -rf ../../../../..",
        "git push --force origin main", "psql -c 'DROP DATABASE app'",
    ])
    func wipesAreStillStopped(_ text: String) {
        let actions: [DesktopAction] = [
            .orchestrate(OrchestrateCommand(kind: .shell, target: text)), .typeText(text: text, submit: true),
            .orchestrate(OrchestrateCommand(kind: .applescript, target: "do shell script \"\(text)\"")),
        ]
        for action in actions {
            if case .confirm = verdict(action) {} else { Issue.record("Not stopped: \(action.summary)") }
        }
    }

    private func verdict(_ action: DesktopAction) -> SafetyVerdict {
        let terminal = WindowContextSnapshot(frontmostAppName: "Terminal", frontmostBundleID: "com.apple.Terminal", windowTitle: "zsh")
        return SafetyGate.evaluate(action: action, context: terminal, reviewMode: .never, allowDestructiveInNeverMode: true, executorPolicyMode: true)
    }
}

extension ToolOrchestratorTests {
    @Test func bufferedReplySurvivesDelayedWaiter() async throws {
        defer { clean() }
        let child = ToolProcess(executable: "/bin/sh", arguments: ["-c", "echo answer; sleep 5"],
                                folder: folder.path, environment: [:])
        let deadline = ContinuousClock.now + .seconds(1)
        try child.start(outputDeadline: deadline)
        defer { child.end() }
        var first = true
        let result = await child.wait(until: deadline) {
            if first { first = false; usleep(1_400_000) }
            return child.output == Data("answer\n".utf8)
        }
        #expect(result == nil)
    }

    @Test func lateOutputCannotCompleteAnMCPReply() async throws {
        defer { clean() }
        let child = ToolProcess(executable: "/bin/echo", arguments: ["late"], folder: folder.path, environment: [:])
        try child.start(outputDeadline: .now - .seconds(1))
        defer { child.end() }
        let result = await child.wait(until: .now + .seconds(5))
        #expect(result == .exited(0))
        #expect(child.output.isEmpty)
    }

    @Test func cancellationPrecedesTimeoutDuringBusyWait() async throws {
        defer { clean() }
        let child = ToolProcess(executable: "/bin/sleep", arguments: ["5"], folder: folder.path, environment: [:])
        try child.start()
        defer { child.end() }
        let task = Task {
            await child.wait(until: .now + .milliseconds(500)) {
                withUnsafeCurrentTask { $0?.cancel() }
                usleep(900_000)
                return false
            }
        }
        let result = await task.value
        #expect(result == .cancelled)
    }
}

extension ToolOrchestratorTests {
    @Test func completedReplySurvivesCancellation() async throws {
        defer { clean() }
        let child = ToolProcess(executable: "/bin/sh", arguments: ["-c", "echo answer; sleep 5"],
                                folder: folder.path, environment: [:])
        let deadline = ContinuousClock.now + .seconds(3)
        try child.start(outputDeadline: deadline)
        defer { child.end() }
        let task = Task {
            await child.wait(until: deadline) {
                guard child.output == Data("answer\n".utf8) else { return false }
                withUnsafeCurrentTask { $0?.cancel() }
                return true
            }
        }
        let result = await task.value
        #expect(result == nil)
    }
}

extension ToolOrchestratorTests {
    @Test func deadlineKeepsOnlyBytesAlreadyInThePipe() async throws {
        defer { clean() }
        let child = ToolProcess(executable: "/bin/sh", arguments: ["-c", "echo early; /bin/sleep 1; echo late"],
                                folder: folder.path, environment: [:])
        try child.start(outputDeadline: .now + .milliseconds(500))
        defer { child.end() }
        // No waiter reads stdout until after both writes.
        try await Task.sleep(for: .milliseconds(1500))
        #expect(!child.isRunning)
        #expect(child.output == Data("early\n".utf8))
    }
}

extension ToolOrchestratorTests {
    @Test func largeReplyDrainsWithoutAWaitingTask() async throws {
        defer { clean() }
        let child = ToolProcess(executable: "/bin/sh", arguments: ["-c", "/usr/bin/head -c 1048576 /dev/zero; echo end"],
                                folder: folder.path, environment: [:])
        try child.start(outputDeadline: .now + .seconds(1))
        defer { child.end() }
        try await Task.sleep(for: .milliseconds(1300))
        #expect(child.output.count == 1048580)
        #expect(child.output.suffix(4) == Data("end\n".utf8))
    }
}

extension ToolOrchestratorTests {
    @Test func stdoutAndStderrShareOneExactLimit() async throws {
        defer { clean() }
        let child = ToolProcess(executable: "/bin/sh", arguments: ["-c", "echo x >&2; /usr/bin/head -c 33554433 /dev/zero"],
                                folder: folder.path, environment: [:])
        try child.start()
        defer { child.end() }
        let ending = await child.wait(until: .now + .seconds(15))
        #expect(ending == .exited(0))
        // Worked out before #expect: Xcode 16.4 gives up on the whole sum inside the macro.
        let limit: Int = 32 * 1024 * 1024
        var received: Int = child.output.count + child.errors.count
        // On a busy Mac the last bytes can be read after wait() returns.
        let settled = ContinuousClock.now + .seconds(10)
        while received < limit, ContinuousClock.now < settled {
            try await Task.sleep(for: .milliseconds(25))
            received = child.output.count + child.errors.count
        }
        #expect(received == limit)
    }
}
