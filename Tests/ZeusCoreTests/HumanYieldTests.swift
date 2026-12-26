import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop
@testable import ZeusUI

@Suite("Sharing the computer with a person")
@MainActor
struct HumanYieldTests {
    /// A person whose activity the test controls. Time only passes through the waiting loop's sleeps.
    private final class Person {
        var idle = 0.0
        var isActive = true
        var isUnavailable = false
        private(set) var elapsed = 0.0

        func pass(_ seconds: Double) {
            elapsed += seconds
            idle = isActive ? 0 : idle + seconds
        }
    }

    private func makeController(_ person: Person, _ session: AgentSession, dir: URL) -> AppController {
        let controller = AppController(
            configStore: ConfigStore(configURL: dir.appendingPathComponent("config.json")),
            learningStore: SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json"))
        )
        controller.humanYield.environment = .init(
            idleSeconds: { person.idle },
            isUnavailable: { person.isUnavailable },
            sleep: { seconds in
                try Task.checkCancellation()
                person.pass(seconds)
                try await Task.sleep(for: .milliseconds(1))
            }
        )
        controller.protectedWindowIsInFront = { _ in false }
        controller.installActiveLaneForTesting(id: "lane", session: session)
        return controller
    }

    private func withController(
        _ body: @MainActor (AppController, Person, AgentSession) async throws -> Void
    ) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-yield-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = AgentSession(
            goal: "g", config: ZeusConfig(), planner: DemoScriptedClient(),
            capturer: SyntheticScreenCapture(), inputDriver: DryRunInputDriver()
        )
        let person = Person()
        try await body(makeController(person, session, dir: dir), person, session)
    }

    private func isPaused(_ controller: AppController) -> Bool { controller.isLanePausedForTesting(id: "lane") }

    /// Lets the waiting loop run until `seconds` more of its own time has passed.
    private func letTimePass(_ seconds: Double, _ person: Person) async throws {
        let end = person.elapsed + seconds
        while person.elapsed < end { try await Task.sleep(for: .milliseconds(1)) }
    }

    @Test("Zeus waits while the person works and continues when they pause", .timeLimit(.minutes(1)))
    func continuesWhenPersonPauses() async throws {
        try await withController { controller, person, _ in
            controller.handleHumanTakeover()
            #expect(isPaused(controller))
            controller.handle(event: .paused(reason: "Paused — manual mouse/keyboard takeover"))
            #expect(controller.statusLabel == "Waiting for you…")

            try await letTimePass(60, person)
            #expect(isPaused(controller))

            person.isActive = false
            while isPaused(controller) { try await Task.sleep(for: .milliseconds(1)) }
            #expect(person.idle >= HumanYield.quietSeconds && person.idle < HumanYield.quietSeconds + 1)
            #expect(!controller.humanYield.isWaiting)
        }
    }

    @Test("An explicit pause is never undone", .timeLimit(.minutes(1)))
    func explicitPauseStays() async throws {
        try await withController { controller, person, _ in
            person.isActive = false
            controller.pauseOrResume()
            #expect(isPaused(controller) && !controller.humanYield.isWaiting)

            controller.handle(event: .paused(reason: "Paused by user"))
            #expect(controller.statusLabel == "Paused")
            controller.pauseOrResume()
            #expect(!isPaused(controller))
            controller.handle(event: .resumed)

            controller.handleHumanTakeover()
            #expect(controller.humanYield.isWaiting)
            controller.emergencyStop()
            #expect(!controller.humanYield.isWaiting)
        }
    }

    @Test("Zeus holds back while the screen is locked or a message to it is half written", .timeLimit(.minutes(1)))
    func holdsBackWhenUnavailable() async throws {
        try await withController { controller, person, _ in
            person.isActive = false
            person.isUnavailable = true
            controller.handleHumanTakeover()
            try await letTimePass(20, person)
            #expect(isPaused(controller))

            controller.inputText = "actually, use"
            person.isUnavailable = false
            try await letTimePass(20, person)
            #expect(isPaused(controller))

            controller.inputText = ""
            controller.showingParallelPrompt = true
            controller.parallelPrompt = "also check"
            try await letTimePass(20, person)
            #expect(isPaused(controller))

            controller.parallelPrompt = ""
            while isPaused(controller) { try await Task.sleep(for: .milliseconds(1)) }
        }
    }

    @Test("Zeus waits as long as a protected app is in front, however quiet it is", .timeLimit(.minutes(1)))
    func aProtectedAppIsLeftAlone() async throws {
        try await withController { controller, person, session in
            let isProtected = Mutex(true)
            controller.protectedWindowIsInFront = { _ in isProtected.withLock { $0 } }
            person.isActive = false
            controller.handle(event: .paused(reason: "A protected app is in front; paused for safety."), from: session)
            controller.handleHumanTakeover()
            try await letTimePass(30, person)
            #expect(isPaused(controller))
            isProtected.withLock { $0 = false }
            while isPaused(controller) { try await Task.sleep(for: .milliseconds(1)) }
        }
    }

    @Test("A session that stepped aside for another app continues too", .timeLimit(.minutes(1)))
    func safetyPauseContinues() async throws {
        try await withController { controller, person, session in
            person.isActive = false
            controller.handle(event: .paused(reason: "Active app switched; paused for safety."), from: session)
            #expect(isPaused(controller) && controller.humanYield.isWaiting)
            while isPaused(controller) { try await Task.sleep(for: .milliseconds(1)) }
        }
    }

    @Test("A safety pause arriving after the person paused does not continue by itself", .timeLimit(.minutes(1)))
    func lateSafetyPauseKeepsExplicitPause() async throws {
        try await withController { controller, _, session in
            controller.pauseOrResume()
            controller.handle(event: .paused(reason: "Active app switched; paused for safety."), from: session)
            #expect(isPaused(controller) && !controller.humanYield.isWaiting)

            controller.pauseOrResume()
            controller.handle(event: .paused(reason: "Active app switched; paused for safety."), from: session)
            #expect(controller.humanYield.isWaiting)
        }
    }

    @Test("A session the person paused stays paused when Zeus steps aside for another one", .timeLimit(.minutes(1)))
    func explicitPauseSurvivesTakeover() async throws {
        try await withController { controller, person, _ in
            person.isActive = false
            controller.pauseOrResume()
            let other = AgentSession(
                goal: "other", config: ZeusConfig(), planner: DemoScriptedClient(),
                capturer: SyntheticScreenCapture(), inputDriver: DryRunInputDriver()
            )
            controller.installActiveLaneForTesting(id: "other", session: other)
            controller.handleHumanTakeover()
            #expect(controller.isLanePausedForTesting(id: "other"))
            while controller.isLanePausedForTesting(id: "other") { try await Task.sleep(for: .milliseconds(1)) }
            #expect(isPaused(controller))
        }
    }

    @Test("Continuing by itself can be turned off", .timeLimit(.minutes(1)))
    func canBeTurnedOff() async throws {
        try await withController { controller, _, _ in
            controller.config.resumeAfterTakeover = false
            controller.handleHumanTakeover()
            #expect(isPaused(controller) && !controller.humanYield.isWaiting)
        }
        // Also while Zeus is already waiting for the person to stop.
        try await withController { controller, person, _ in
            person.isActive = false
            controller.handleHumanTakeover()
            #expect(controller.humanYield.isWaiting)
            controller.config.resumeAfterTakeover = false
            controller.saveConfig()
            #expect(!controller.humanYield.isWaiting)
            // Far longer than the waiting loop would need; each of its polls takes a millisecond here.
            try await Task.sleep(for: .milliseconds(200))
            #expect(isPaused(controller))
        }
        let old = try JSONDecoder().decode(ZeusConfig.self, from: Data("{}".utf8))
        #expect(old.resumeAfterTakeover)
    }
}
