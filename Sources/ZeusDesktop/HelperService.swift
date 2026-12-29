import Foundation
import ServiceManagement
import Synchronization
import ZeusCore

/// What macOS lets Zeus do with its helper.
public enum HelperServiceAction: String, Sendable {
    case state, register, unregister, relaunch
}

public struct HelperServiceReply: Codable, Sendable, Equatable {
    public var state: HelperServiceState
    public var error: String?

    public init(state: HelperServiceState, error: String? = nil) {
        (self.state, self.error) = (state, error)
    }
}

/// Registers the helper with macOS. Only the main program of the app that contains the helper may do that.
/// The `zeus` command is a program inside the app, for which macOS answers "Invalid argument", so it asks the app's main program.
public enum HelperService {
    /// `Zeus --helper-service <action>` does one thing, prints the reply and ends, also while Zeus is open.
    public static let argument = "--helper-service"

    private static let appAnswerLimit: TimeInterval = 20
    private static let unregisterLimit: TimeInterval = 5
    private static let kickstartLimit: TimeInterval = 2

    static func perform(_ action: HelperServiceAction) -> HelperServiceReply {
        guard HelperAgentManager.embeddedPlistURL() != nil, let app = HelperAgentManager.hostAppBundleURL() else { return HelperServiceReply(state: .notFound) }
        if Bundle.main.bundleURL.pathExtension == "app" { return performHere(action) }
        return ask(app.appendingPathComponent("Contents/MacOS/Zeus"), to: action, limit: appAnswerLimit)
    }

    /// The reply to `arguments`, or nil when they ask for something else.
    public static func reply(to arguments: [String]) -> String? {
        guard arguments.first == argument else { return nil }
        guard arguments.count == 2, let action = HelperServiceAction(rawValue: arguments[1]) else { return encoded(HelperServiceReply(state: .unavailable, error: "Unknown action")) }
        // Never asks another program again.
        guard Bundle.main.bundleURL.pathExtension == "app", HelperAgentManager.embeddedPlistURL() != nil else { return encoded(HelperServiceReply(state: .notFound)) }
        return encoded(performHere(action))
    }

    static func ask(_ program: URL, to action: HelperServiceAction, limit: TimeInterval) -> HelperServiceReply {
        let process = Process(), output = Pipe(), ended = DispatchSemaphore(value: 0)
        process.executableURL = program
        process.arguments = [argument, action.rawValue]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in ended.signal() }
        do { try process.run() } catch { return HelperServiceReply(state: .unavailable, error: error.localizedDescription) }
        guard ended.wait(timeout: .now() + limit) == .success else {
            process.terminate()
            return HelperServiceReply(state: .unavailable, error: "Zeus did not answer in time")
        }
        // One short line, which always fits in the pipe.
        let data = output.fileHandleForReading.readDataToEndOfFile()
        return (try? JSONDecoder().decode(HelperServiceReply.self, from: data)) ?? HelperServiceReply(state: .unavailable, error: "Zeus gave no answer about its helper")
    }

    private static func encoded(_ reply: HelperServiceReply) -> String {
        (try? JSONEncoder().encode(reply)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    private static func performHere(_ action: HelperServiceAction) -> HelperServiceReply {
        let service = SMAppService.agent(plistName: ZeusHelperConstants.launchAgentPlistName)
        var problem: String?
        switch action {
        case .state: break
        case .register: problem = register(service)
        case .unregister: problem = unregister(service)
        case .relaunch: problem = relaunch(service)
        }
        return HelperServiceReply(state: state(service), error: problem)
    }

    private static func state(_ service: SMAppService) -> HelperServiceState {
        switch service.status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        // SMAppService reports `.notFound` until an embedded agent is registered
        // for the first time, so both states mean "needs registration" here.
        case .notFound, .notRegistered: return .notRegistered
        @unknown default: return .unavailable
        }
    }

    private static func register(_ service: SMAppService) -> String? {
        do { try service.register() } catch { return error.localizedDescription }
        return nil
    }

    /// Returns when macOS has ended the helper. Registering it again before that can leave it enabled but not running.
    private static func unregister(_ service: SMAppService) -> String? {
        let ended = DispatchSemaphore(value: 0), problem = Mutex<String?>(nil)
        service.unregister { error in
            problem.withLock { $0 = error?.localizedDescription }
            ended.signal()
        }
        guard ended.wait(timeout: .now() + unregisterLimit) == .success else { return "macOS did not confirm that the helper ended" }
        return problem.withLock { $0 }
    }

    private static func relaunch(_ service: SMAppService) -> String? {
        var hasEnded = true
        if service.status == .enabled || service.status == .requiresApproval { hasEnded = unregister(service) == nil }
        let problem = register(service)
        // One that is still running is the old one.
        kickstart(replacing: !hasEnded)
        return problem
    }

    /// Best effort. Registering normally starts the helper by itself.
    private static func kickstart(replacing: Bool) {
        let process = Process(), ended = DispatchSemaphore(value: 0)
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["kickstart"] + (replacing ? ["-k"] : []) + ["gui/\(geteuid())/\(ZeusHelperConstants.machServiceName)"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in ended.signal() }
        guard (try? process.run()) != nil else { return }
        if ended.wait(timeout: .now() + kickstartLimit) != .success { process.terminate() }
    }
}

/// Gets an answer from a helper that does not give one. macOS can list it as enabled without running it, and then it never starts by itself.
struct HelperRecovery {
    /// Zeus does this by itself once per launch, so that a helper that cannot run is not started over and over.
    static let once = HelperRecoveryChance()

    let state: () -> HelperServiceState
    let register: () -> String?
    let relaunch: () -> String?
    /// Asks the helper until it answers or the time is over.
    let ask: (TimeInterval) -> HelperResponse?

    func run(chance: HelperRecoveryChance?) -> (answer: HelperResponse?, error: String?) {
        var error = state() == .notRegistered ? register() : nil
        if let answer = ask(2) { return (answer, nil) }
        // Without the person's approval nothing changes, and one that was refused just now would be again.
        guard error == nil, state() == .enabled, let chance, chance.take() else { return (nil, error) }
        error = relaunch()
        return (ask(5), error)
    }
}

final class HelperRecoveryChance: Sendable {
    private let isLeft = Mutex(true)

    func take() -> Bool {
        isLeft.withLock { left in
            defer { left = false }
            return left
        }
    }
}
