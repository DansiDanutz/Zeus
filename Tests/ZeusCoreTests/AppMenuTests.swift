import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop

@Suite("App menus and guides")
struct AppMenuTests {
    private let menu = [
        AppMenuCommand(path: ["File", "Export", "PDF…"]),
        AppMenuCommand(path: ["File", "Export", "Movie…"], keys: ["cmd", "e"]),
        AppMenuCommand(path: ["File", "Save"], keys: ["cmd", "s"]),
        AppMenuCommand(path: ["Clip", "Blade"], keys: ["cmd", "b"], isEnabled: false),
        AppMenuCommand(path: ["View", "Show", "Titles"]),
        AppMenuCommand(path: ["Edit", "Show", "Titles"]),
        AppMenuCommand(path: ["Edit", "Copy"], keys: ["cmd", "c"]),
        AppMenuCommand(path: ["Mailbox", "Erase Deleted Items"], keys: ["cmd", "k"]),
    ]

    @Test func findsACommandByItsPathOrAPartOfIt() {
        #expect(AppMenu.find("File > Export > PDF", in: menu) == .found(menu[0]))
        #expect(AppMenu.find("file → pdf...", in: menu) == .found(menu[0]))
        #expect(AppMenu.find("Movie", in: menu) == .found(menu[1]))
        #expect(AppMenu.find("Clip > Blade", in: menu) == .unavailable(menu[3]))
        #expect(AppMenu.find("Show > Titles", in: menu) == .several([menu[4], menu[5]]))
        #expect(AppMenu.find("Export > Audio", in: menu) == .none([menu[0], menu[1]]))
        #expect(AppMenu.find(" > ", in: menu) == .none([]))
    }

    @Test func readsShortcutsAsTheAppShowsThem() {
        #expect(AppMenu.keys(character: "E", virtualKey: nil, modifiers: 0) == ["cmd", "e"])
        #expect(AppMenu.keys(character: "D", virtualKey: nil, modifiers: 1) == ["cmd", "shift", "d"])
        #expect(AppMenu.keys(character: "`", virtualKey: nil, modifiers: 12) == ["ctrl", "`"])
        #expect(AppMenu.keys(character: "+", virtualKey: nil, modifiers: 0) == ["cmd", "shift", "="])
        #expect(AppMenu.keys(character: "", virtualKey: 123, modifiers: 2) == ["cmd", "opt", "left"])
        #expect(AppMenu.keys(character: "", virtualKey: 111, modifiers: 8) == ["f12"])
        // Fn chords arrange windows, and a bare letter would be typed into the text.
        #expect(AppMenu.keys(character: "F", virtualKey: nil, modifiers: 24) == nil)
        #expect(AppMenu.keys(character: "b", virtualKey: nil, modifiers: 8) == nil)
        #expect(AppMenu.keys(character: "é", virtualKey: 2, modifiers: 0) == nil)
    }

    @Test func listsWhatFitsTheRequestFirstAndStaysShort() throws {
        let many = (0..<200).map { AppMenuCommand(path: ["Tools", "Command number \($0)"], keys: ["cmd", "1"]) }
        let section = try #require(AppMenu.section(app: "Editor", commands: many + menu, request: "export the movie"))
        let lines = section.split(separator: "\n")
        #expect(lines[1] == "- File > Export > PDF…" && lines[2] == "- File > Export > Movie… = cmd+e")
        #expect(section.count <= AppMenu.maxSectionCharacters)
        #expect(!section.contains("Copy") && !section.contains("Blade"))
        #expect(AppMenu.section(app: "Editor", commands: [], request: "export") == nil)
    }

    @Test func windowTitlesAndUnrelatedCommandsAreNotSent() throws {
        let commands = [AppMenuCommand(path: ["Help", "Delete Data and Restart…"]),
                        AppMenuCommand(path: ["App", "Quit App"], keys: ["cmd", "q"]), AppMenuCommand(path: ["Window", "Next Tab"], keys: ["ctrl", "tab"])]
        let section = try #require(AppMenu.section(app: "App", commands: commands, request: "write the letter and restore the file"))
        #expect(AppMenu.isWindowTitle(AppMenuCommand(path: ["Window", "Letter to the bank"])) && !AppMenu.isWindowTitle(commands[2]))
        #expect(!AppMenu.isWindowTitle(AppMenuCommand(path: ["Window", "Bring All to Front"])))
        #expect(section.hasSuffix("\n- Window > Next Tab = ctrl+tab") && !section.contains("Delete") && !section.contains("Quit"))
    }

    @Test func aMenuCommandIsPressedAsItsShortcutOrInTheMenu() async throws {
        let pressed = Mutex([String]())
        var run = ScriptedRun(goal: "Export the clip as a movie and as a PDF")
        run.menu = menu
        run.pressesMenu = { path in pressed.withLock { $0.append(path) }; return true }
        let outcome = try await run.start([.menu("Export > Movie"), .menu("Export > PDF"), .done("Exported both.")])
        #expect(outcome.operations.contains { $0.contains("cmd") && $0.contains("e") })
        #expect(pressed.withLock { $0 } == ["File > Export > PDF…"])
        #expect(outcome.memorySections.first??.contains("File > Export > Movie… = cmd+e") == true)
    }

    @Test func aMissingMenuCommandIsExplainedInsteadOfTried() async throws {
        let pressed = Mutex(0)
        var run = ScriptedRun(goal: "Export the audio")
        run.menu = menu
        run.pressesMenu = { _ in pressed.withLock { $0 += 1 }; return true }
        let outcome = try await run.start([.menu("Export > Audio"), .done("Nothing to export.")])
        #expect(outcome.hints.contains { $0.contains("no menu command") && $0.contains("Movie") })
        #expect(pressed.withLock { $0 } == 0)
    }

    @Test func deletingAndSendingThroughAMenuIsJudgedLikeAButton() {
        let context = WindowContextSnapshot(frontmostAppName: "Mail", frontmostBundleID: "com.apple.mail", windowTitle: "Inbox")
        for path in ["Mailbox > Erase Deleted Items", "Message > Send", "File > Delete", "Zeus > Quit Zeus", "File > Close Window"] {
            #expect(SafetyGate.classifyRisk(action: .menu(path: path), context: context) == .destructive, "\(path)")
        }
        #expect(SafetyGate.classifyRisk(action: .menu(path: "File > Export > PDF"), context: context) == .elevated)
        #expect(SafetyGate.targetsFocusedWindow(.menu(path: "File > Export")))
    }

    @Test func aRiskyMenuCommandKeepsItsNameForTheQuestion() async throws {
        var run = ScriptedRun(goal: "Tidy the mailbox")
        run.menu = menu
        run.reviewMode = .safe
        run.allows = false
        let outcome = try await run.start([.menu("Mailbox > Erase Deleted Items"), .done("Tidied.")])
        #expect(!outcome.operations.contains { $0.contains("hotkey") })
    }

    @Test func aCommandThePersonWantsToPressIsNotUsed() async throws {
        let pressed = Mutex(0)
        var run = ScriptedRun(goal: "Show me where Publish is, I will press it myself")
        run.menu = [AppMenuCommand(path: ["File", "Publish"])]
        run.pressesMenu = { _ in pressed.withLock { $0 += 1 }; return true }
        _ = try await run.start([.menu("File > Publish"), .annotate, .done("It is in the File menu.")])
        #expect(pressed.withLock { $0 } == 0)
    }

    @Test func theShortcutKeepsTheHigherRiskOfTheTwo() {
        let mail = WindowContextSnapshot(frontmostAppName: "Mail", frontmostBundleID: "com.apple.mail", windowTitle: "Inbox")
        let sendAgain = AppMenuCommand(path: ["Message", "Go Out"], keys: ["cmd", "shift", "d"])
        #expect(SafetyGate.classifyRisk(action: AppMenu.action(for: sendAgain, in: mail), context: mail) == .destructive)
        #expect(SafetyGate.classifyRisk(action: AppMenu.action(for: menu[7], in: mail), context: mail) == .destructive)
        #expect(AppMenu.action(for: menu[1], in: mail) == .hotkey(keys: ["cmd", "e"]))
    }

    @Test func parsesTheMenuCommandLine() {
        #expect(StreamCommandParser.parse(line: "menu \"File > Export\"") == .menu(path: "File > Export"))
        #expect(StreamCommandParser.parse(line: "menu File") == nil)
        #expect(StreamCommandParser.isMalformedCommand(line: "menu File"))
    }

    @Test func guidesAreSentOnlyForTheToolInUse() throws {
        func names(_ bundle: String, _ title: String = "", _ request: String = "") -> [String] {
            AppGuides.guides(bundleID: bundle, windowTitle: title, request: request).map(\.name)
        }
        #expect(names("com.t3tools.t3code") == ["T3 Code"])
        #expect(names("com.adobe.PremierePro.26") == ["Premiere Pro"])
        #expect(names("com.apple.Terminal", "zeus — claude — 120×40") == ["Claude Code"])
        #expect(names("com.apple.TextEdit", "claude notes").isEmpty)
        #expect(names("com.apple.finder", "", "Open Blender and cut the clip") == ["Blender"])
        #expect(names("com.apple.finder", "", "Resolved: clear the cache").isEmpty)
        #expect(AppGuides.section(bundleID: "com.apple.mail", windowTitle: "Inbox", request: "Write to Ana") == nil)
        let section = try #require(AppGuides.section(bundleID: "com.t3tools.t3code", windowTitle: "", request: "start a new thread"))
        #expect(section.contains("Escape STOPS") && section.contains(AppGuides.codingHabits) && !section.contains(AppGuides.videoHabits))
    }

    @Test func everyGuideStaysShort() {
        for guide in AppGuides.all {
            #expect(guide.text.count < 700, "\(guide.name)")
            #expect(!guide.bundleIDs.isEmpty || guide.command != nil, "\(guide.name)")
            let section = AppGuides.section(bundleID: guide.bundleIDs.first ?? "com.apple.Terminal", windowTitle: guide.command ?? "", request: "") ?? ""
            #expect((1...AppGuides.maxCharacters).contains(section.count), "\(guide.name)")
        }
    }

    @Test func twoProgramsQuittingAtOnceDoNotStopZeus() {
        #expect(WindowGeometryContext.byProcess([(-1, "a"), (-1, "b"), (7, "c")]) == [7: "c"])
    }
}
