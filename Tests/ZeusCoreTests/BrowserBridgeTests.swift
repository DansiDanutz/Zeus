import Darwin
import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop

/// A browser with one page, answering as the extension does.
final class FakeBrowser: BrowserLinking {
    struct State { var isConnected = true; var name = ""; var asked: [BrowserRequest] = []; var document = "d1"; var title = "Profile" }
    let state = Mutex(State())
    let onChange: @Sendable (BrowserRequest) -> BrowserAnswer?
    init(_ onChange: @escaping @Sendable (BrowserRequest) -> BrowserAnswer? = { _ in nil }) { self.onChange = onChange }

    func browsers() -> [Int32] { state.withLock { $0.isConnected ? [77] : [] } }
    func bundleID(of browser: Int32) -> String { "com.google.Chrome" }

    var changes: [BrowserRequest] { state.withLock { $0.asked.filter(\.op.changesPage) } }

    func ask(_ request: BrowserRequest, browser: Int32) async -> BrowserAnswer {
        state.withLock { $0.asked.append(request) }
        switch request.op {
        case .tabs:
            var answer = BrowserAnswer(ok: true)
            answer.tabs = [BrowserTab(tab: 5, title: state.withLock { $0.title }, url: "https://example.com/profile", isActive: true, isFront: true)]
            return answer
        case .read:
            var answer = BrowserAnswer(ok: true)
            answer.title = state.withLock { $0.title }
            let (document, name) = state.withLock { ($0.document, $0.name) }
            answer.documents = [PageDocument(document: document, title: "Profile", url: "https://example.com/profile", frame: 0, controls: [
                PageControl(element: 1, signature: "s1", kind: "field", label: "Nickname", value: name),
                PageControl(element: 2, signature: "s2", kind: "button", label: "Delete account", value: ""),
                PageControl(element: 3, signature: "s3", kind: "button", label: "Refresh", value: ""),
            ], texts: ["Your profile"])]
            return answer
        default:
            if let answer = onChange(request) { return answer }
            if request.op == .fill { state.withLock { $0.name = request.value ?? "" } }
            var answer = BrowserAnswer(ok: true, sent: true)
            answer.value = request.value
            return answer
        }
    }
}

@Suite("Connection to the browsers")
struct BrowserBridgeTests {
    // MARK: - Commands

    @Test func onlyKnownStepsAreUnderstood() {
        #expect(PageCommand(operation: "fill", target: "p12", value: "Ana") == PageCommand(operation: .fill, target: "P12", value: "Ana"))
        #expect(PageCommand(operation: "check", target: "P3.2", value: nil)?.value == "on")
        for (operation, target, value) in [("fill", "P1", nil), ("fill", "12", "x"), ("run", "P1", "alert(1)"), ("click", "P1", "x"), ("click", "Save", nil),
                                           ("use", "P1", nil), ("scroll", "left", nil), ("check", "P1", "maybe")] as [(String, String, String?)] {
            #expect(PageCommand(operation: operation, target: target, value: value) == nil, "\(operation) \(target)")
        }
        #expect(StreamCommandParser.parse(line: #"page fill P4 "Ana \"A\" Pop""#) == .page(PageCommand(operation: .fill, target: "P4", value: #"Ana "A" Pop"#)))
        #expect(StreamCommandParser.parse(line: "page check P5 off") == .page(PageCommand(operation: .check, target: "P5", value: "off")))
        #expect(StreamCommandParser.parse(line: "page click P9") == .page(PageCommand(operation: .click, target: "P9")))
        for line in ["page", "page click", "page click P9 now", #"page fill P4 "a" P5"#, "page of notes"] {
            #expect(StreamCommandParser.parse(line: line) == nil, "\(line)")
            #expect(StreamCommandParser.isMalformedCommand(line: line))
        }
    }

    @Test func theToolCallMeansTheSame() throws {
        #expect(try ActionParser.parseAction(name: "page", args: ["operation": "select", "target": "P4", "value": 4]) == .page(PageCommand(operation: .select, target: "P4", value: "4")))
        #expect(try ActionParser.parseAction(name: "page", args: ["operation": "check", "target": "P4", "value": false]) == .page(PageCommand(operation: .check, target: "P4", value: "off")))
        #expect(throws: ActionParseError.self) { try ActionParser.parseAction(name: "page", args: ["operation": "eval", "target": "P4", "value": "1"]) }
        #expect(PlannerPrompt.toolSpecs.contains { $0.name == "page" })
    }

    @Test func aButtonThatDeletesIsJudgedByItsName() {
        let click = DesktopAction.page(PageCommand(operation: .click, target: "P2")), context = WindowContextSnapshot(windowTitle: "x")
        #expect(SafetyGate.classifyRisk(action: click, context: context, resolvedTargetLabel: "Delete account") == .destructive)
        #expect(SafetyGate.classifyRisk(action: click, context: context, resolvedTargetLabel: "Refresh") == .low)
        #expect(SafetyGate.classifyRisk(action: click, context: context) == .elevated)
        #expect(!SafetyGate.targetsFocusedWindow(click) && click.isMutating)
    }

    // MARK: - Messages

    @Test func messagesAreCutWhereTheyEnd() throws {
        let one = NativeFrame.encode(Data("one".utf8)), two = NativeFrame.encode(Data("twotwo".utf8))
        var buffer = one + two.prefix(6)
        #expect(try NativeFrame.take(from: &buffer, limit: 100) == Data("one".utf8))
        #expect(try NativeFrame.take(from: &buffer, limit: 100) == nil)
        buffer += two.dropFirst(6)
        #expect(try NativeFrame.take(from: &buffer, limit: 100) == Data("twotwo".utf8) && buffer.isEmpty)
        var long = NativeFrame.encode(Data(repeating: 1, count: 200))
        #expect(throws: NativeFrame.Failure.self) { try NativeFrame.take(from: &long, limit: 100) }
    }

    private static func folder() -> URL { URL(fileURLWithPath: "/tmp/zeus-test-\(UUID().uuidString.prefix(8))") }

    /// Runs the host with pipes in place of the browser.
    private func withHost(answering answer: @escaping @Sendable (BrowserRequest) -> [Data], _ body: (BrowserLink, URL) async throws -> Void) async throws {
        let folder = Self.folder(), fromBrowser = Pipe(), toBrowser = Pipe()
        defer { try? FileManager.default.removeItem(at: folder) }
        let host = BrowserHost(folder: folder, browser: 4242, input: fromBrowser.fileHandleForReading.fileDescriptor, output: toBrowser.fileHandleForWriting.fileDescriptor)
        let isEnded = Mutex(false)
        Thread.detachNewThread { try? host.serve(); isEnded.withLock { $0 = true } }
        let reading = toBrowser.fileHandleForReading, writing = fromBrowser.fileHandleForWriting
        // The host ignores broken pipes for its whole process, which is this one here.
        for end in [writing, toBrowser.fileHandleForWriting] { _ = fcntl(end.fileDescriptor, F_SETNOSIGPIPE, 1) }
        Thread.detachNewThread {
            var buffer = Data()
            while case let data = reading.availableData, !data.isEmpty {
                buffer += data
                while let body = try? NativeFrame.take(from: &buffer, limit: 1_000_000), let request = try? JSONDecoder().decode(BrowserRequest.self, from: body) {
                    for data in answer(request) { try? writing.write(contentsOf: data) }
                }
            }
        }
        let link = BrowserLink(folder: folder, timeout: .milliseconds(400))
        for _ in 0..<100 where link.browsers().isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(link.browsers() == [4242])
        try await body(link, folder)
        // The browser closes the connection, and nothing is left behind.
        try writing.close()
        for _ in 0..<100 where !isEnded.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(link.browsers().isEmpty)
        try toBrowser.fileHandleForWriting.close()
        withExtendedLifetime((fromBrowser, toBrowser)) {}
    }

    private static func reply(_ request: BrowserRequest, value: String? = nil) -> Data {
        var answer = BrowserAnswer(id: request.id, ok: true)
        answer.value = value
        return NativeFrame.encode(try! JSONEncoder().encode(answer))
    }

    @Test func manyQuestionsGetTheirOwnAnswers() async throws {
        try await withHost(answering: { [Self.reply($0, value: $0.value)] }) { link, folder in
            #expect(BrowserSocket.isPrivate(folder))
            await withTaskGroup(of: Bool.self) { group in
                for number in 0..<60 { group.addTask { await link.ask(BrowserRequest(op: .fill, value: "\(number)"), browser: 4242).value == "\(number)" } }
                for await isRight in group { #expect(isRight) }
            }
        }
    }

    @Test func aMissingAnswerToAChangeIsUncertainAndToALookIsNot() async throws {
        try await withHost(answering: { _ in [] }) { link, _ in
            let press = await link.ask(BrowserRequest(op: .click), browser: 4242)
            #expect(!press.ok && press.sent == true && press.code == "connection_lost", "\(press)")
            #expect(await link.ask(BrowserRequest(op: .read), browser: 4242).sent == false)
        }
    }

    @Test func anAnswerThatIsNoAnswerIsNotTaken() async throws {
        try await withHost(answering: { request in [NativeFrame.encode(Data("{\"id\":\"\(request.id)\",\"ok\":\"yes\"}".utf8))] }) { link, _ in
            let answer = await link.ask(BrowserRequest(op: .click), browser: 4242)
            #expect(answer.code == "unreadable_answer" && answer.sent == true, "\(answer)")
        }
    }

    @Test func anOpenFolderOrAnotherExtensionIsRefused() throws {
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o777])
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: folder.path)
        FileManager.default.createFile(atPath: folder.appendingPathComponent("\(getpid())-\(getpid()).sock").path, contents: nil)
        #expect(BrowserLink(folder: folder).browsers().isEmpty)
        #expect(BrowserHost.isCalledByBrowser(["chrome-extension://abc/"]) && !BrowserHost.isCalledByBrowser(["run", "x"]) && !BrowserHost.isCalledByBrowser([]))
        #expect(BrowserHost.run(arguments: ["chrome-extension://abcdefghijklmnopabcdefghijklmnop/"], folder: folder) == 1)
    }

    // MARK: - Setting up

    @Test func setupWritesOnlyItsOwnFileAndTakesItAwayAgain() throws {
        let support = Self.folder()
        defer { try? FileManager.default.removeItem(at: support) }
        let setup = BrowserSetup(support: support), chrome = try #require(BrowserSetup.browsers.first)
        #expect(setup.present().isEmpty)
        try FileManager.default.createDirectory(at: support.appendingPathComponent("Google/Chrome"), withIntermediateDirectories: true)
        #expect(setup.present() == [chrome] && setup.state(for: chrome) == .notSetUp)
        #expect(throws: BrowserSetup.Failure.self) { try setup.install(for: chrome, program: "/nowhere/zeus") }
        try setup.install(for: chrome, program: "/bin/ls")
        #expect(setup.state(for: chrome) == .setUp(program: "/bin/ls"))
        let fields = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: setup.manifest(for: chrome))) as? [String: Any])
        #expect(fields["allowed_origins"] as? [String] == [BrowserContract.extensionOrigin] && fields["type"] as? String == "stdio" && fields["name"] as? String == "dev.danslab.zeus.browser")
        #expect(try setup.uninstall(for: chrome) && setup.state(for: chrome) == .notSetUp)
        #expect(try !setup.uninstall(for: chrome))
        // A file that somebody else wrote stays.
        try Data("{}".utf8).write(to: setup.manifest(for: chrome))
        #expect(throws: BrowserSetup.Failure.self) { try setup.install(for: chrome, program: "/bin/ls") }
        #expect(throws: BrowserSetup.Failure.self) { try setup.uninstall(for: chrome) }
    }

    @Test func theExtensionAsksForNoSiteByItself() throws {
        let folder = IsolatedBrowser.root.appendingPathComponent("packaging/browser-extension")
        let fields = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("manifest.json"))) as? [String: Any])
        #expect(fields["host_permissions"] == nil && fields["content_scripts"] == nil && fields["externally_connectable"] == nil)
        #expect(fields["incognito"] as? String == "not_allowed")
        #expect(Set(fields["permissions"] as? [String] ?? []) == ["nativeMessaging", "scripting", "activeTab", "alarms"])
        let code = try ["background.js", "page.js", "popup.js"].map { try String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8) }.joined()
        for word in ["eval(", "new Function", "innerHTML", "fetch(", "XMLHttpRequest", "document.cookie", "localStorage"] { #expect(!code.contains(word), "\(word)") }
        #expect(code.contains(BrowserContract.hostName) && code.contains("const VERSION = \(BrowserContract.version);"))
    }

    // MARK: - In a task

    private func run(_ browser: FakeBrowser, goal: String = "Write Ana as nickname in my profile", title: String = "My document", frontPID: Int32 = 7, reviewMode: ReviewMode = .never,
                     allows: Bool = true, _ calls: [ScriptedCall]) async throws -> ScriptedRun.Outcome {
        try await ScriptedRun(goal: goal, reviewMode: reviewMode, maxSteps: 7, allows: allows, title: title, browser: browser, frontPID: frontPID).start(calls)
    }

    @Test func thePageInFrontIsUsedWithoutChoosingIt() async throws {
        let browser = FakeBrowser()
        let run = try await run(browser, title: "Profile - Google Chrome", frontPID: 77, [.page("fill", "Nickname", "Ana"), .done("Written.")])
        #expect(run.succeeded && browser.changes.map(\.value) == ["Ana"] && run.operations.isEmpty, "\(run)")
        #expect(browser.changes.first?.document == "d1" && browser.changes.first?.signature == "s1")
    }

    @Test func anotherPageInFrontIsNotMistakenForIt() async throws {
        let browser = FakeBrowser()
        let run = try await run(browser, title: "Bank - Google Chrome", frontPID: 77, [.page("fill", "Nickname", "Ana"), .done("Not possible.")])
        #expect(browser.changes.isEmpty)
        #expect(run.memorySections.first??.contains("T1 \"Profile\"") == true && run.memorySections.first??.contains("P1 ") == false)
    }

    @Test func aChangeThatMayHaveHappenedIsNotDoneAgainByItself() async throws {
        let browser = FakeBrowser { $0.op == .click ? BrowserAnswer(ok: false, code: "connection_lost", message: "The browser did not answer.", sent: true) : nil }
        let run = try await run(browser, [.page("use", "Profile"), .turn([.page("click", "Refresh"), .page("fill", "Nickname", "Ana")]), .done("Done.")])
        #expect(browser.changes.map(\.op) == [.click], "\(browser.changes)")
        #expect(run.hints.contains { $0.hasPrefix("UNCERTAIN") } && run.operations.isEmpty, "\(run.hints)")
    }

    @Test func aRefusedStepIsPlannedAgain() async throws {
        let isFirst = Mutex(true)
        let browser = FakeBrowser { _ in isFirst.withLock { first in defer { first = false }; return first ? BrowserAnswer(ok: false, code: "control_gone", message: "The control is no longer on the page.") : nil } }
        let run = try await run(browser, [.page("use", "Profile"), .page("fill", "Nickname", "Ana"), .page("fill", "Nickname", "Ana"), .done("Written.")])
        #expect(run.succeeded && browser.changes.count == 2, "\(run)")
    }

    @Test func whenTheExtensionIsGoneTheScreenIsUsed() async throws {
        let browser = FakeBrowser()
        browser.state.withLock { $0.isConnected = false }
        let run = try await run(browser, [.page("fill", "P1", "Ana"), .done("Not possible.")])
        #expect(browser.changes.isEmpty && run.memorySections.allSatisfy { $0?.contains("WEB PAGE") != true })
        #expect(run.hints.contains { $0.contains("Use the controls on the screen instead") }, "\(run.hints)")
    }

    @Test func deletingNeedsTheSameConsentAsOnTheScreen() async throws {
        let browser = FakeBrowser()
        let run = try await run(browser, goal: "Refresh my profile", reviewMode: .safe, allows: false, [.page("use", "Profile"), .page("click", "Delete account"), .done("Done.")])
        #expect(browser.changes.isEmpty && !run.succeeded, "\(run)")
    }

    @Test func aRehearsalChangesNothing() async throws {
        let browser = FakeBrowser()
        _ = try await run(browser, reviewMode: .dryRun, [.page("use", "Profile"), .page("fill", "Nickname", "Ana"), .done("Done.")])
        #expect(browser.changes.isEmpty)
    }

    @Test func hiddenAppsAndVaultsAreNotReadThroughTheBrowserEither() async throws {
        let browser = FakeBrowser()
        browser.state.withLock { $0.title = "1Password" }
        let run = try await run(browser, [.done("Nothing.")])
        #expect(run.memorySections.allSatisfy { $0?.contains("1Password") != true }, "\(run.memorySections)")
    }

    @Test func sendTimeoutIsAppliedToBrowserSockets() throws {
        var fds: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        defer { close(fds[0]); close(fds[1]) }
        BrowserSocket.setSendTimeout(fds[0], seconds: 3)
        var tv = timeval()
        var len = socklen_t(MemoryLayout<timeval>.size)
        #expect(getsockopt(fds[0], SOL_SOCKET, SO_SNDTIMEO, &tv, &len) == 0)
        #expect(tv.tv_sec == 3)
    }
}
