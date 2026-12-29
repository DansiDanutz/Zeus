import Foundation
import Synchronization
import Testing
import ZeusCore
@testable import ZeusDesktop

/// A helper as macOS sees it. It answers only while it runs.
private final class FakeHelper: Sendable {
    struct State {
        var service: HelperServiceState, isRunning: Bool
        var registers = 0, relaunches = 0
    }

    let state: Mutex<State>
    private let startsAgain: Bool, error: String?

    init(_ service: HelperServiceState, isRunning: Bool = false, startsAgain: Bool = true, error: String? = nil) {
        state = Mutex(State(service: service, isRunning: isRunning))
        (self.startsAgain, self.error) = (startsAgain, error)
    }

    var recovery: HelperRecovery {
        HelperRecovery(
            state: { self.state.withLock { $0.service } },
            register: { self.start { $0.registers += 1 } },
            relaunch: { self.start { $0.relaunches += 1 } },
            ask: { _ in self.state.withLock { $0.isRunning } ? HelperResponse(ok: true) : nil }
        )
    }

    private func start(_ count: (inout State) -> Void) -> String? {
        state.withLock { state in
            count(&state)
            guard error == nil else { return error }
            state.service = .enabled
            state.isRunning = startsAgain
            return nil
        }
    }

    var relaunches: Int { state.withLock { $0.relaunches } }
    var registers: Int { state.withLock { $0.registers } }
}

@Suite("Registering the shortcut helper")
struct HelperServiceTests {
    // MARK: - Starting a silent helper again

    @Test func aHelperThatIsEnabledButSilentIsStartedAgain() {
        let helper = FakeHelper(.enabled)
        let result = helper.recovery.run(chance: HelperRecoveryChance())
        #expect(result.answer?.ok == true)
        #expect(helper.relaunches == 1)
    }

    @Test func itIsTriedOncePerLaunch() {
        let helper = FakeHelper(.enabled, startsAgain: false), chance = HelperRecoveryChance()
        for _ in 0..<3 {
            let result = helper.recovery.run(chance: chance)
            #expect(result.answer == nil)
        }
        #expect(helper.relaunches == 1)
    }

    @Test func aHelperThatAnswersIsLeftAlone() {
        let helper = FakeHelper(.enabled, isRunning: true), chance = HelperRecoveryChance()
        #expect(helper.recovery.run(chance: chance).answer?.ok == true)
        #expect(helper.relaunches == 0)
        #expect(chance.take(), "It is still there for when it is needed")
    }

    @Test func aNewHelperIsOnlyRegistered() {
        let helper = FakeHelper(.notRegistered)
        #expect(helper.recovery.run(chance: HelperRecoveryChance()).answer?.ok == true)
        #expect(helper.registers == 1)
        #expect(helper.relaunches == 0)
    }

    @Test(arguments: [HelperServiceState.requiresApproval, .notFound, .unavailable])
    func aHelperThatThePersonSwitchedOffStaysOff(state: HelperServiceState) {
        let helper = FakeHelper(state)
        #expect(helper.recovery.run(chance: HelperRecoveryChance()).answer == nil)
        #expect(helper.registers == 0)
        #expect(helper.relaunches == 0)
    }

    @Test func aRefusalIsReportedAndNotRepeated() {
        let helper = FakeHelper(.notRegistered, error: "refused")
        #expect(helper.recovery.run(chance: HelperRecoveryChance()).error == "refused")
        #expect(helper.relaunches == 0)
    }

    @Test func theButtonIsThereWhenStartingAgainMayHelp() {
        let silent: [HelperServiceState] = [.enabled, .notRegistered, .unavailable]
        for state in silent { #expect(HelperAgentStatus(serviceState: state, reachable: false).canRestart) }
        #expect(!HelperAgentStatus(serviceState: .enabled, reachable: true).canRestart)
        #expect(!HelperAgentStatus(serviceState: .requiresApproval, reachable: false).canRestart)
        #expect(!HelperAgentStatus(serviceState: .notFound, reachable: false).canRestart)
    }

    // MARK: - The command inside the app

    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("zeus-helper-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test func theAppIsFoundThroughALink() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = folder.appendingPathComponent("Zeus.app"), helpers = app.appendingPathComponent("Contents/Helpers"), program = helpers.appendingPathComponent("zeus")
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        try Data().write(to: program)
        let link = folder.appendingPathComponent("zeus")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: program)
        #expect(HelperAgentManager.hostApp(bundle: folder, program: link)?.path == app.path)
        #expect(HelperAgentManager.hostApp(bundle: helpers, program: program)?.path == app.path)
        #expect(HelperAgentManager.hostApp(bundle: app, program: nil) == app)
        #expect(HelperAgentManager.hostApp(bundle: folder, program: folder.appendingPathComponent("other")) == nil)
        #expect(HelperAgentManager.hostApp(bundle: folder, program: nil) == nil)
    }

    private func answer(of script: String, limit: TimeInterval = 10) throws -> HelperServiceReply {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let program = folder.appendingPathComponent("Zeus")
        try Data("#!/bin/sh\n\(script)\n".utf8).write(to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        return HelperService.ask(program, to: .unregister, limit: limit)
    }

    @Test func theCommandAsksTheAppsMainProgram() throws {
        let reply = try answer(of: #"[ "$*" = "--helper-service unregister" ] && echo '{"state":"notRegistered"}'"#)
        #expect(reply == HelperServiceReply(state: .notRegistered))
        let refused = try answer(of: #"echo '{"state":"enabled","error":"refused"}'"#)
        #expect(refused == HelperServiceReply(state: .enabled, error: "refused"))
    }

    @Test func noAnswerFromTheAppIsAnError() throws {
        let silent = try answer(of: "exit 0"), late = try answer(of: "exec sleep 20", limit: 0.2)
        let missing = HelperService.ask(URL(fileURLWithPath: "/nowhere/Zeus"), to: .state, limit: 1)
        for reply in [silent, late, missing] {
            #expect(reply.state == .unavailable)
            #expect(reply.error != nil)
        }
    }

    @Test func onlyItsOwnArgumentIsAnswered() throws {
        #expect(HelperService.reply(to: []) == nil)
        #expect(HelperService.reply(to: ["--smoke-test"]) == nil)
        #expect(HelperService.reply(to: ["--smoke-test", HelperService.argument]) == nil)
        let unknown = try #require(HelperService.reply(to: [HelperService.argument, "erase"]))
        #expect(unknown.contains("Unknown action"))
        let outside = try #require(HelperService.reply(to: [HelperService.argument, "unregister"]))
        #expect(outside.contains("notFound"), "A build without a helper changes nothing")
    }
}
