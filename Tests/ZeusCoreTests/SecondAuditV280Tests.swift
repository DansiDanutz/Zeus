import AppKit
import CoreGraphics
import Foundation
import Network
import Synchronization
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop
@testable import ZeusMCP
@testable import ZeusUI
@testable import ZeusVoice

/// The second audit of 2.8.0, F-01 to F-22.
@Suite("Second audit of 2.8.0")
struct SecondAuditV280Tests {
    private let button = SecondAuditV280Tests.control("Continue", x: 300, y: 300, width: 80, height: 30)

    private static func control(_ title: String, id: Int = 1, x: Double, y: Double, width: Double, height: Double) -> UIElementSummary {
        let left: Double = x - width / 2, top: Double = y - height / 2
        return UIElementSummary(elementID: id, role: "AXButton", title: title, frameX: left, frameY: top, frameWidth: width, frameHeight: height,
                                normalizedCenterX: 70, normalizedCenterY: 100)
    }

    // MARK: - Finishing without having looked (F-01, F-02)

    @Test func theResultOfAClickIsLookedAtFirst() async throws {
        let run = ScriptedRun(goal: "Press Continue", elements: [button])
        let outcome = try await run.start([.turn([.click, .done("Pressed Continue.")]), .done("The next page is there.")])
        #expect(outcome.succeeded && outcome.summary.contains("next page"))
        #expect(outcome.clicks == 1 && outcome.hints.count == 2)
    }

    @Test func scrollingAndFinishingInOneAnswerIsFine() async throws {
        let outcome = try await ScriptedRun(goal: "Go down a bit", elements: [button]).start([.turn([.scroll, .done("Scrolled down.")])])
        #expect(outcome.succeeded && outcome.hints.count == 1)
    }

    @Test func theQuickJudgeDoesNotFinishWhatItCannotSee() async throws {
        var run = ScriptedRun(goal: "Turn on the night mode", elements: [button])
        run.judge = CompletingJudge()
        let outcome = try await run.start([.done("Night mode is on.")])
        #expect(outcome.succeeded && outcome.summary.contains("Night mode"))
        #expect(outcome.hints.count == 1)
    }

    // MARK: - Mail and files (F-03)

    @Test(arguments: ["Draft an email to alice@example.test and attach /tmp/out.csv", "Write an email to alice@example.test about the research",
                      "Please compose a new e-mail to Bob but don't send it", "Write me an email to Bob in Mail and save the text as /tmp/zeus-x.txt"])
    func aMailThatStaysIsADraft(goal: String) {
        #expect(AgentSession.CompletionEvidence(goal: goal).needsDraft)
    }

    @Test(arguments: ["Write an email to Bob and send it", "Create an email account", "Write an email in /tmp/zeus-mail.txt", "Write an email in Gmail to Bob",
                      "Write an email signature in Notes", "Read the email from Bob"])
    func otherMailTasksAreNoDrafts(goal: String) {
        #expect(!AgentSession.CompletionEvidence(goal: goal).needsDraft)
    }

    @Test func aDraftNobodyStartedIsNotDone() async throws {
        let outcome = try await ScriptedRun(goal: "Draft an email to alice@example.test", app: "com.apple.finder").start([.done("Email ready.")])
        #expect(!outcome.succeeded)
    }

    @Test func aCommandThatWasOnlyWrittenAttachesNothing() {
        let terminal = WindowContextSnapshot(frontmostAppName: "Terminal", frontmostBundleID: "com.apple.Terminal")
        var evidence = AgentSession.CompletionEvidence(goal: "Draft an email to alice@example.test and attach /tmp/out.csv")
        evidence.record(.typeText(text: "open -a Mail /tmp/out.csv", submit: false), in: terminal)
        #expect(!evidence.confirmedMailAttach)
        evidence.record(.hotkey(keys: ["return"]), in: terminal)
        #expect(evidence.confirmedMailAttach)
    }

    /// Whether the folders exist on this Mac makes no difference here.
    @Test func filesInTheHomeFolderAreChecked() {
        let home = NSHomeDirectory()
        #expect(AgentSession.withWholePaths("Write the list to ~/Desktop/zeus-list.txt") == "Write the list to \(home)/Desktop/zeus-list.txt")
        #expect(AgentSession.withWholePaths("Add the numbers and save it as zeus-sum.txt on my desktop").contains("\"\(home)/Desktop/zeus-sum.txt\""))
        #expect(AgentSession.withWholePaths("Save zeus-sum.txt to Documents").contains("\"\(home)/Documents/zeus-sum.txt\""))
        #expect(AgentSession.goalOutputFilePaths(from: "Move zeus-sum.txt to Downloads").isEmpty)
        #expect(AgentSession.goalOutputFilePaths(from: "Open ~/Desktop/zeus-list.txt").isEmpty)
    }

    @Test func notFoundIsNoExcuseWhenTheFileIsThere() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = folder.appendingPathComponent("in.txt").path, output = folder.appendingPathComponent("out.txt").path
        try "1".write(toFile: input, atomically: true, encoding: .utf8)
        let evidence = AgentSession.CompletionEvidence(goal: "Read \(input) and write the sum to \(output)")
        #expect(evidence.outputFailure(summary: "The file was not found.", windowContext: nil) != nil)
        try FileManager.default.removeItem(atPath: input)
        #expect(evidence.outputFailure(summary: "The file was not found.", windowContext: nil) == nil)
    }

    // MARK: - Reminders that were ignored (F-04)

    @Test func anAdmittedMistakeIsNotAcceptedTheSecondTime() async throws {
        let outcome = try await ScriptedRun(goal: "Change the second line", elements: [button])
            .start([.done("Changed it. The third line was accidentally changed too.")])
        #expect(!outcome.succeeded)
    }

    @Test func anUndoneMistakeIsAccepted() async throws {
        let outcome = try await ScriptedRun(goal: "Change the second line", elements: [button])
            .start([.done("The third line was accidentally changed too."), .click, .done("The third line was accidentally changed and is back as it was.")])
        #expect(outcome.succeeded)
    }

    // MARK: - A stronger model (F-05, F-06)

    private func keychain() -> KeychainStore { KeychainStore(service: "dev.danslab.zeus.tests-\(UUID().uuidString)") }

    @Test func aServiceThatIsNotRunningIsPassedOver() async throws {
        var config = ZeusConfig().using(.custom, model: "one")
        config.customBaseURL = "https://example.test/v1"
        config.fallbackChain = [
            ModelFallbackTarget(id: "a", provider: .freellmapi, model: "auto", enabled: true),
            ModelFallbackTarget(id: "b", provider: .lmstudio, model: "local", enabled: true),
        ]
        let escalated = try #require(ProviderFactory.buildEscalatedClient(from: config, keychain: keychain()))
        #expect(escalated.label.contains("auto"))
        #expect(escalated.client is FallbackVisionPlannerClient)
        config.fallbackChain.removeLast()
        #expect(ProviderFactory.buildEscalatedClient(from: config, keychain: keychain())?.client is OpenAICompatibleClient)
    }

    @Test func gettingStuckNeverLeadsToASmallerModel() {
        #expect(ProviderFactory.strength(of: "claude-sonnet-5-5") < ProviderFactory.strength(of: "claude-opus-5-5"))
        #expect(ProviderFactory.strength(of: "gpt-6-luna") < ProviderFactory.strength(of: "gpt-6"))
        var config = ZeusConfig().using(.lmstudio, model: "big-pro")
        config.fallbackChain = [ModelFallbackTarget(id: "a", provider: .lmstudio, model: "big-mini", enabled: true)]
        #expect(ProviderFactory.buildEscalatedClient(from: config, keychain: keychain()) == nil)
        config.model = "big-nano"
        #expect(ProviderFactory.buildEscalatedClient(from: config, keychain: keychain()) != nil)
    }

    @Test func aMissingFileDoesNotHideThatZeusIsStuck() async throws {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-\(UUID().uuidString).txt").path
        var run = ScriptedRun(goal: "Do not use Terminal. Write the list to \(output)", app: "com.apple.TextEdit", elements: [button])
        run.title = "Other.txt"
        run.focusedRole = "AXTextArea"
        run.escalates = true
        let outcome = try await run.start([.keys(["cmd", "s"]), .keys(["cmd", "s"]), .keys(["cmd", "s"]), .keys(["cmd", "s"]), .nothing])
        #expect(outcome.escalations == 1)
        #expect(outcome.hints.contains { $0.contains(output) && $0.contains(PlannerPrompt.stuckLoopRecoveryHint(repeatedActionSummary: "", repeatCount: 0).prefix(20)) })
    }

    // MARK: - Protected windows (F-07, F-08)

    @Test(arguments: ["copy", "select all", "scroll down", "screenshot to clipboard"], ["Chrome", "1Password"])
    func shortcutsStopAtAProtectedWindow(goal: String, app: String) async throws {
        var run = ScriptedRun(goal: goal, app: app == "Chrome" ? "com.google.Chrome" : "com.1password.1password")
        run.title = app == "Chrome" ? "Bank - Google Chrome (Incognito)" : "All items"
        run.usesShortcuts = true
        let outcome = try await run.start([.done("Done.")])
        #expect(!outcome.succeeded)
        #expect(outcome.operations.isEmpty && outcome.hints.isEmpty)
    }

    @Test func shortcutsWorkElsewhere() async throws {
        var run = ScriptedRun(goal: "copy")
        run.usesShortcuts = true
        let outcome = try await run.start([.done("Done.")])
        #expect(outcome.succeeded && outcome.operations.count == 1)
    }

    @Test(arguments: [true, false])
    func aScreenshotNeverShowsAProtectedWindowInTheBackground(isProtected: Bool) async throws {
        var run = ScriptedRun(goal: "screenshot to clipboard")
        run.usesShortcuts = true
        run.inSight = [WindowContextSnapshot(frontmostAppName: isProtected ? "1Password" : "Notes", windowTitle: "All items")]
        let outcome = try await run.start([.done("Done.")])
        #expect(outcome.succeeded == !isProtected)
        #expect(outcome.operations.isEmpty == isProtected)
    }

    @Test func aPageAboutPrivateWindowsIsNotOne() {
        func isProtected(_ title: String, _ bundle: String) -> Bool {
            SafetyGate.isProtectedWindow(WindowContextSnapshot(frontmostBundleID: bundle, windowTitle: title))
        }
        #expect(!isProtected("Manage your passwords - MDN", "com.apple.Safari"))
        #expect(!isProtected("Incognito mode - Wikipedia", "com.google.Chrome"))
        #expect(!isProtected("Private", "com.apple.Notes"))
        #expect(isProtected("New Tab - Incognito", "com.google.Chrome"))
        #expect(isProtected("Example - Google Chrome (Incognito)", "com.google.Chrome"))
        // An open file of passwords stays out of sight.
        #expect(isProtected("passwords.md", "com.apple.TextEdit"))
    }

    @Test @MainActor func scrollingOnStopsAtAProtectedWindow() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = AppController(configStore: ConfigStore(configURL: root.appendingPathComponent("config.json")),
                                learningStore: SelfLearningStore(memoryURL: root.appendingPathComponent("memory.json")))
        app.protectedWindowIsInFront = { _ in true }
        app.startGlideScroll(direction: "down", speed: "slow")
        #expect(app.isGlideScrolling)
        for _ in 0..<200 where app.isGlideScrolling { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!app.isGlideScrolling)
    }

    // MARK: - Sending and deleting (F-09)

    private func risk(_ action: DesktopAction, _ bundle: String, title: String = "", role: String = "AXTextArea", label: String = "") -> RiskLevel {
        SafetyGate.classifyRisk(action: action, context: WindowContextSnapshot(
            frontmostBundleID: bundle, windowTitle: title, focusedRole: role, focusedElementLabel: label))
    }

    @Test(arguments: ["com.apple.MobileSMS", "com.tinyspeck.slackmacgap", "com.hnc.Discord", "net.whatsapp.WhatsApp", "ru.keepcoder.Telegram", "com.microsoft.teams2"])
    func returnSendsInAChat(bundle: String) {
        #expect(risk(.hotkey(keys: ["return"]), bundle) == .destructive)
        #expect(risk(.typeText(text: "Hello", submit: true), bundle) == .destructive)
        #expect(risk(.typeText(text: "Hello", submit: false), bundle) == .low)
        #expect(risk(.hotkey(keys: ["shift", "return"]), bundle) == .low)
        #expect(risk(.typeText(text: "Anna", submit: true), bundle, role: "AXSearchField") == .low)
    }

    @Test func returnElsewhereSendsNothing() {
        #expect(risk(.hotkey(keys: ["return"]), "com.apple.mail") == .low)
        #expect(risk(.typeText(text: "slack.com", submit: true), "com.google.Chrome", title: "Slack | general", role: "AXTextField") == .low)
        #expect(risk(.typeText(text: "Hi", submit: true), "com.google.Chrome", title: "general - Slack") == .destructive)
    }

    @Test(arguments: ["Send Message", "Send Email", "Send Now", "Send Reply", "Send", "Discard Draft", "Move to Bin", "Move 2 Items to Trash", "Senden"])
    func sendingAndDiscardingIsAsked(label: String) {
        #expect(SafetyGate.classifyRisk(action: .click(target: .query(label), button: .left, clicks: 1), context: WindowContextSnapshot()) == .destructive)
    }

    @Test(arguments: ["Sender", "Recently sent", "Sent", "Move to Archive", "Send feedback settings", "Trash"])
    func otherLabelsAreNotAsked(label: String) {
        #expect(SafetyGate.classifyRisk(action: .click(target: .query(label), button: .left, clicks: 1), context: WindowContextSnapshot()) == .low)
    }

    // MARK: - Numbers (F-10, F-11)

    @Test func everySpokenNumberIsUnderstood() {
        let expected = ["click thirteen": 13, "press twenty four": 24, "click forty-eight": 48, "tap number twenty": 20, "click two": 2, "click 49": 49, "click ninety nine": 99]
        for (text, number) in expected { #expect(NumberedControls.command(in: text) == .pick(number), "\(text)") }
        for text in ["click twenty ten", "click save", "click save as", "click on it"] { #expect(NumberedControls.command(in: text) == nil, "\(text)") }
    }

    @Test func aBadgeLiesInItsControl() {
        for size in [CGSize(width: 12, height: 10), CGSize(width: 200, height: 40)] {
            let control = Self.control("A", x: 300, y: 300, width: size.width, height: size.height)
            let frame = CGRect(x: control.frameX, y: control.frameY, width: size.width, height: size.height)
            #expect(frame.contains(NumberedControls.badgeCenter(of: control)))
        }
        let row = (0..<4).map { Self.control("B\($0)", id: $0, x: 100 + Double($0) * 30, y: 100, width: 26, height: 26) }
        #expect(NumberedControls.choose(from: row).count == 4)
    }

    // MARK: - Keys (F-12, F-13)

    @Test func anotherServiceForOneTaskGetsItsOwnAddress() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let hits = Mutex(0)
        let listener = try NWListener(using: .tcp, on: .any)
        defer { listener.cancel() }
        listener.newConnectionHandler = { connection in
            hits.withLock { $0 += 1 }
            connection.start(queue: .global())
            let refusal = Data("HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, _, _ in
                connection.send(content: refusal, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        let port = await withCheckedContinuation { continuation in
            listener.stateUpdateHandler = { state in if case .ready = state { continuation.resume(returning: listener.port!.rawValue) } }
            listener.start(queue: .global())
        }
        let store = ConfigStore(configURL: root.appendingPathComponent("config.json"))
        var config = ZeusConfig().using(.ollama, model: "own")
        config.customBaseURL = "http://127.0.0.1:\(port)/v1"
        config.autoFallbackEnabled = false
        config.escalateModelOnStuck = false
        config.reviewMode = .dryRun
        config.maxSteps = 1
        try store.save(config)
        let server = MCPServer(
            configStore: store, capturer: SyntheticScreenCapture(), inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: root.appendingPathComponent("audit.jsonl")),
            learningStore: SelfLearningStore(memoryURL: root.appendingPathComponent("memory.json")),
            historyStore: HistoryStore(directory: root.appendingPathComponent("sessions")))
        func request(_ more: String) -> String {
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"zeus_run_task","arguments":{"goal":"Look at this"\#(more)}}}"#
        }
        // LM Studio stands for any other service: it runs on this Mac, so that the test asks nobody outside.
        _ = await server.handleLine(request(#","provider":"lmstudio""#))
        #expect(hits.withLock { $0 } == 0)
        let answer = await server.handleLine(request(""))
        #expect(hits.withLock { $0 } > 0, "\(String(describing: answer))")
    }

    @Test func noOtherCodeSwitchesTheServiceByHand() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        for file in ["ZeusCLI/ZeusCLI.swift", "ZeusMCP/MCPServer.swift", "ZeusBrain/SpeedBenchmark.swift", "ZeusBrain/SkydiveEvalHarness.swift"] {
            let code = try String(contentsOf: sources.appendingPathComponent(file), encoding: .utf8)
            #expect(!code.contains(/config\.provider = (?!\.demo)/), "\(file)")
        }
    }

    @Test func aKeyIsNeverSentInTheClear() async {
        for provider in [ProviderKind.custom, .openai, .anthropic] {
            #expect(ModelConnectionFinder.request(for: provider, key: "secret", baseURL: "http://example.test/v1") == nil)
            #expect(ModelConnectionFinder.request(for: provider, key: "secret", baseURL: "https://example.test/v1") != nil)
        }
        #expect(ModelConnectionFinder.request(for: .custom, key: "secret", baseURL: "http://127.0.0.1:9/v1") != nil)
        #expect(ModelConnectionFinder.request(for: .custom, key: nil, baseURL: "http://example.test/v1") != nil)
        await #expect(throws: ProviderClientError.self) {
            try await OpenAICompatibleClient(provider: .custom, baseURL: "http://example.test/v1", model: "m", apiKey: "secret").ping()
        }
        await #expect(throws: ProviderClientError.self) {
            try await AnthropicClient(baseURL: "http://example.test/v1", model: "m", apiKey: "secret").ping()
        }
    }

    // MARK: - Helper programs (F-15, F-18, F-19)

    /// Ends only when it is forced to.
    private func stubborn(_ seconds: String) -> [String] { ["-c", "trap '' TERM; while true; do sleep \(seconds); done"] }
    private func unique() -> String { "0.\(Int.random(in: 100_000...999_999))" }

    @Test func aSignInThatDoesNotReactIsEnded() async {
        let mark = unique()
        await CLISignIn.run(program: "/bin/sh", arguments: stubborn(mark), limit: .milliseconds(200))
        #expect(await ProcessList.waitUntilGone(mark))
    }

    @Test func quittingEndsEveryHelper() throws {
        let children = ChildProcesses(), mark = unique()
        func helper() -> Process {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = stubborn(mark)
            return process
        }
        let running = helper()
        try children.run(running)
        // Until the shell has read its first line it still reacts to being asked.
        Thread.sleep(forTimeInterval: 0.3)
        children.endAll()
        running.waitUntilExit()
        #expect(!running.isRunning)
        #expect(throws: CancellationError.self) { try children.run(helper()) }
    }

    @Test func cancellingEndsTheTranscriber() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), mark = unique()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let program = folder.appendingPathComponent("whisper-cli").path
        try "#!/bin/sh\ntrap '' TERM\nwhile true; do sleep \(mark); done\n".write(toFile: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program)
        let work = Task { try await VoiceTranscriber.runWhisperCLI(executablePath: program, modelPath: "m", audioPath: "a") }
        try await Task.sleep(for: .milliseconds(300))
        let start = ContinuousClock.now
        work.cancel()
        await #expect(throws: CancellationError.self) { try await work.value }
        #expect(ContinuousClock.now - start < .seconds(20))
        #expect(await ProcessList.waitUntilGone(program))
    }

    // MARK: - Remote desktop (F-20)

    @Test func nothingIsClickedAfterTheConnectionEnded() async throws {
        let client = RemoteClient(connection: NWConnection(host: "127.0.0.1", port: 9, using: .tcp))
        let done = Mutex([Int]())
        let started = AsyncStream<Void>.makeStream(), release = AsyncStream<Void>.makeStream()
        client.enqueueInput(maxQueued: 8) {
            done.withLock { $0.append(1) }
            started.continuation.yield()
            for await _ in release.stream { break }
        }
        for number in 2...5 { client.enqueueInput(maxQueued: 8) { done.withLock { $0.append(number) } } }
        for await _ in started.stream { break }
        client.close()
        release.continuation.yield()
        try await Task.sleep(for: .milliseconds(200))
        #expect(done.withLock { $0 } == [1])
    }

    @Test(.timeLimit(.minutes(1))) func aCancelledStartEnds() async {
        let server = RemoteDesktopServer(configuration: RemoteDesktopConfiguration(enabled: true, port: 0, requirePairing: false, allowLAN: false))
        defer { server.stop() }
        // The moment of the cancel differs each time, before, during and after the start.
        for round in 0..<300 {
            let start = Task { try await server.start() }
            for _ in 0..<(round % 60) { await Task.yield() }
            if round.isMultiple(of: 2) { start.cancel() } else { server.stop() }
            if round % 60 > 30 { try? await Task.sleep(for: .microseconds(round)) }
            start.cancel()
            _ = await start.result
        }
        #expect(await (try? server.start()) != nil)
    }

    // MARK: - The size of the bar (F-22)

    @Test func theBarStaysAsHighAsItWasPulled() {
        let taller = BarScale.normal.pulled(to: 400, content: 250, limit: 520)
        #expect(taller.openHeight == 400 && taller.height >= 1)
        // A short content cannot get shorter, and long content elsewhere keeps its size.
        let shorter = taller.pulled(to: 200, content: 250, limit: 520)
        #expect(shorter.openHeight == nil && shorter.height == 1)
        #expect(BarScale.normal.pulled(to: 460, content: 520, limit: 520).height < 1)
        #expect(taller.larger.openHeight == 400)
        let defaults = UserDefaults(suiteName: "zeus-tests-\(UUID().uuidString)")!
        taller.save(to: defaults)
        #expect(BarScale.load(from: defaults) == taller)
        BarScale.normal.save(to: defaults)
        #expect(BarScale.load(from: defaults).openHeight == nil)
    }

    @Test @MainActor func aLargerBarHasLargerCorners() {
        let view = HUDVisualEffectContainerView(frame: .zero)
        view.applyCornerRadius(26 * 1.6)
        #expect(abs((view.layer?.cornerRadius ?? 0) - 41.6) < 0.1)
    }
}
