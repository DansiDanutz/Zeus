import Foundation
import ZeusCore

/// Starts the sign-in of the ChatGPT or Claude program. It opens the browser, where the person signs in.
/// Zeus never sees the password or the token.
public enum CLISignIn {
    private static let limit = Duration.seconds(300)

    static func command(for provider: ProviderKind) -> (program: String, arguments: [String])? {
        switch provider {
        case .chatgptCLI: ChatGPTCodexCLIClient.locateBinary().map { ($0, ["login"]) }
        case .claudeCodeCLI: ClaudeCodeCLIClient.locateBinary().map { ($0, ["auth", "login"]) }
        default: nil
        }
    }

    /// Returns when the program has ended, after five minutes at the latest, or when the task is cancelled.
    public static func run(for provider: ProviderKind) async {
        guard let command = command(for: provider) else { return }
        await run(program: command.program, arguments: command.arguments, limit: limit)
    }

    static func run(program: String, arguments: [String], limit: Duration) async {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        process.environment = CLISubscriptionHelpers.sanitizedEnvironment()
        // Kept open, as the program may offer to paste a code and would end without one.
        let input = Pipe()
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? ChildProcesses.shared.run(process)) != nil else { return }
        defer { ChildProcesses.shared.end(process) }
        let deadline = ContinuousClock.now + limit
        while process.isRunning, ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(300))
        }
        try? input.fileHandleForWriting.close()
    }
}
