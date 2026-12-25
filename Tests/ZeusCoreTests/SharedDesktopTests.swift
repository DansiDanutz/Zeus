import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop

@Suite("Working beside a person, quickly and privately")
struct SharedDesktopTests {
    @Test("A slow visual check does not hold up the next step", .timeLimit(.minutes(1)))
    func slowVerificationDoesNotBlock() async throws {
        let late = LateVerification(step: 4) {
            try? await Task.sleep(for: .seconds(30))
            return .contradicted(reason: "never read")
        }
        let start = ContinuousClock.now
        await late.waitBriefly()
        #expect(start.elapsedMilliseconds < 5_000)
        #expect(!late.isDone && late.note == nil)

        let quick = LateVerification(step: 5) { .contradicted(reason: "no change") }
        while !quick.isDone { try await Task.sleep(for: .milliseconds(1)) }
        #expect(quick.note == "Step 5 [Verifier]: no change")
    }

    @Test("Finishing waits for a check that may contradict it, but not forever", .timeLimit(.minutes(1)))
    func closingWait() async {
        let useful = LateVerification(step: 1) {
            try? await Task.sleep(for: .milliseconds(100))
            return .contradicted(reason: "no change")
        }
        await LateVerification.waitForAll([useful], atMostMs: 30_000)
        #expect(useful.note != nil)

        let stuck = LateVerification(step: 2) { try? await Task.sleep(for: .seconds(50)); return nil }
        await LateVerification.waitForAll([stuck, stuck], atMostMs: 50)
        #expect(!stuck.isDone)
    }

    @Test("Loading an older store drops keywords left by the text of earlier runs")
    func olderKeywordsAreRebuilt() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let book = LearnedPlaybook(
            appBundleID: "com.apple.mail", appName: "Mail", appBundleIDs: ["com.apple.mail"], appNames: ["Mail"],
            goalPattern: "Draft a routine status update in Mail", keywords: ["alice", "example", "routine"],
            steps: [#"open app "Mail""#], avgLatencyMs: 1, lastUsedISO8601: "", sampleGoal: nil, sourceSessionID: nil
        )
        for version in [1, 2] {
            try JSONEncoder().encode(SelfLearningMemory(version: version, playbooks: [book])).write(to: url)
            let keywords = try #require(SelfLearningStore(memoryURL: url).load().playbooks.first).keywords
            #expect(keywords.contains("alice") == (version == 2) && keywords.contains("routine"))
            // Loading alone also cleans the file.
            #expect(try String(contentsOf: url, encoding: .utf8).contains("alice") == (version == 2))
        }
    }

    @Test("Finder's own search shortcut is not used to open the Spotlight panel")
    func finderSearchIsNotThePanel() {
        let finder = SystemSymbolicHotkey(symbolID: 65, name: "Finder search", shortcut: "cmd+opt+space", enabled: true)
        #expect(SpotlightShortcutResolver.panelTokens(config: ZeusConfig(), systemShortcuts: [finder]) == nil)
    }

    @Test("Only text that cannot already have been sent is tried again")
    func retryAfterInterruption() {
        let chat = WindowContextSnapshot(frontmostAppName: "Chat", frontmostBundleID: "com.example.chat")
        let editor = WindowContextSnapshot(frontmostAppName: "TextEdit", frontmostBundleID: "com.apple.TextEdit")
        let lines = DesktopAction.typeText(text: "hi\nthere", submit: false)
        #expect(!AgentSession.canRetryAfterInterruption(lines, in: chat))
        #expect(AgentSession.canRetryAfterInterruption(lines, in: editor))
        #expect(AgentSession.canRetryAfterInterruption(.typeText(text: "hi", submit: true), in: chat))
    }

    @Test("A remembered example's stand-in is recognised, ordinary angle brackets are not")
    func unfilledPlaceholders() {
        #expect(SelfLearningStore.hasUnfilledPlaceholder(.typeText(text: "<text for this task>", submit: true)))
        #expect(SelfLearningStore.hasUnfilledPlaceholder(.paste(text: "<output_dir>")))
        #expect(SelfLearningStore.hasUnfilledPlaceholder(.typeText(text: "cd <input_dir>", submit: true)))
        #expect(SelfLearningStore.hasUnfilledPlaceholder(.typeText(text: "<output_dir>/report.txt", submit: true)))
        for text in ["cat <path>", "<path_2>/a", "<id>"] {
            #expect(SelfLearningStore.hasUnfilledPlaceholder(.typeText(text: text, submit: true)))
        }
        let mixed = "<input_file>report.txt</input_file> <input_file>/report.txt"
        #expect(SelfLearningStore.hasUnfilledPlaceholder(.typeText(text: mixed, submit: true)))
        for text in ["<id>7</id>", "<input_file>report.txt</input_file>", "<path>a</path>"] {
            #expect(!SelfLearningStore.hasUnfilledPlaceholder(.typeText(text: text, submit: false)))
        }
        #expect(!SelfLearningStore.hasUnfilledPlaceholder(.typeText(text: "<b>hello</b>", submit: false)))
        #expect(!SelfLearningStore.hasUnfilledPlaceholder(.hotkey(keys: ["cmd", "a"])))
    }

    @Test("Finished checks are reported once, unfinished ones are kept", .timeLimit(.minutes(1)))
    func lateChecksAreNotLost() async throws {
        let slow = LateVerification(step: 1) { try? await Task.sleep(for: .seconds(30)); return nil }
        let quick = LateVerification(step: 2) { .contradicted(reason: "no change") }
        while !quick.isDone { try await Task.sleep(for: .milliseconds(1)) }
        var pending = [(check: slow, epoch: UInt64(0)), (check: quick, epoch: UInt64(0))]
        #expect(LateVerification.takeFinished(from: &pending) == ["Step 2 [Verifier]: no change"])
        #expect(pending.map(\.check.step) == [1])
        #expect(LateVerification.takeFinished(from: &pending).isEmpty)
    }

    @Test("Another app in front is refused, or questioned once when Zeus may have opened it")
    func keyboardHomeChecks() {
        let notes = WindowContextSnapshot(frontmostAppName: "Notes", frontmostBundleID: "com.apple.Notes")
        var home = KeyboardHome(bundleID: "com.apple.TextEdit", name: "TextEdit")
        #expect(home.check(notes, isProtected: true) == .refused)
        #expect(home.check(WindowContextSnapshot(), isProtected: true) == .refused)
        #expect(home.check(WindowContextSnapshot(), isProtected: false) == .inFront)
        home.mayHaveChanged = true
        #expect(home.check(notes, isProtected: true) == .questioned)
        home.questionedBundleID = "com.apple.Notes"
        #expect(home.check(notes, isProtected: true) == .accepted)

        func effect(_ action: DesktopAction, spotlight: String? = nil, terminal: Bool = false) -> KeyboardHome.Effect {
            KeyboardHome.effect(of: action, spotlightQuery: spotlight, inTerminal: terminal)
        }
        #expect(effect(.typeText(text: "a", submit: false)) == .stays)
        #expect(effect(.typeText(text: "a", submit: true)) == .mayChange)
        #expect(effect(.typeText(text: "Notes", submit: true), spotlight: "") == .opens("Notes"))
        // A Return inside the text opens it just the same.
        #expect(effect(.typeText(text: "es\n", submit: false), spotlight: "Not") == .opens("Notes"))
        #expect(effect(.typeText(text: "Notes\nHello", submit: true), spotlight: "") == .opens("Notes"))
        // Typing the name and pressing Return separately opens the same app.
        #expect(effect(.hotkey(keys: ["return"]), spotlight: "Notes") == .opens("Notes"))
        #expect(effect(.hotkey(keys: ["return"])) == .mayChange)
        #expect(effect(.hotkey(keys: ["escape"]), spotlight: "Notes") == .closesSpotlight && effect(.hotkey(keys: ["escape"])) == .stays)
        #expect(effect(.hotkey(keys: ["cmd", "space"]), spotlight: "") == .summonsSpotlight)
        #expect(effect(.typeText(text: "open -a Notes", submit: true), terminal: true) == .opens("Notes"))
        #expect(effect(.typeText(text: "open -a Notes", submit: true)) == .mayChange)
        #expect(effect(.hotkey(keys: ["cmd", "space"])) == .summonsSpotlight)
        #expect(effect(.hotkey(keys: ["cmd", "shift", "g"])) == .stays)
        #expect(effect(.hotkey(keys: ["cmd", "tab"])) == .changes)
    }

    @Test("Typing stops as soon as another app comes to the front", arguments: ["abcdef", "a\nb\nc"])
    func typingStopsWhenFocusIsLost(text: String) async throws {
        let posted = Mutex(0)
        let driver = CoreGraphicsInputDriver(
            screenLockChecker: { false }, accessibilityTrustChecker: { true }, eventPoster: { _ in posted.withLock { $0 += 1 } }
        )
        // Four key events are one or two characters; then app 2 takes over.
        try await KeyDestination.$frontPID.withValue({ posted.withLock { $0 } < 4 ? 1 : 2 }) {
            try await KeyDestination.$pid.withValue(1) {
                await #expect(throws: InputExecutionError.self) { try await driver.typeText(text, submit: true) }
                #expect(posted.withLock { $0 } == 4)
                await #expect(throws: InputExecutionError.self) { try await driver.hotkey(["return"]) }
                #expect(posted.withLock { $0 } == 4)
            }
        }
    }

    @Test("A sum is calculated once, and only the right result counts as done")
    func calculatorResult() {
        let app = CalculatorCheck.bundleID
        #expect(!CalculatorCheck.submits("37+65=", submit: true, bundleID: app))
        #expect(CalculatorCheck.submits("37+65", submit: true, bundleID: app))
        #expect(CalculatorCheck.submits("x=", submit: true, bundleID: "com.apple.Terminal"))
        #expect(CalculatorCheck.wholeResult(of: "17*6") == "102" && CalculatorCheck.wholeResult(of: "408/4=") == "102")
        #expect(CalculatorCheck.wholeResult(of: "1/3") == nil && CalculatorCheck.wholeResult(of: "5/0") == nil)
        #expect(CalculatorCheck.wholeResult(of: "9+") == nil)
        #expect(CalculatorCheck.wholeResult(of: "٣+٤") == nil && CalculatorCheck.wholeResult(of: "３+４") == nil)
        #expect(CalculatorCheck.wholeResult(of: "1" + String(repeating: "+1", count: 5000)) == nil)

        let calculator = WindowContextSnapshot(frontmostAppName: "Calculator", frontmostBundleID: app)
        func shown(_ value: String, after text: String) -> Bool {
            CalculatorCheck.resultIsShown(after: .typeText(text: text, submit: true), context: calculator) { _ in ["\u{200E}37+65", value] }
        }
        #expect(shown("\u{200E}102", after: "37+65") && !shown("167", after: "37+65="))
        #expect(shown("1,234,000", after: "1234*1000"))

        // The remembered example has no trailing "=", so it cannot be combined with Return again.
        let steps = SelfLearningStore.distillPlaybookTemplate(
            goal: "Open Calculator and compute 37 + 65", steps: [#"open app "Calculator""#, #"type "37+65=""#]
        ).steps
        #expect(steps.last == #"type "<expression using digits and + - * />" + Enter"#)
    }

    @Test("Zeus uses the pointer in the gaps between the person's mouse movements")
    func waitsForPointerGap() async throws {
        var sleeps = 0
        try await PersonPointer.waitForGap(secondsSinceMove: { sleeps < 4 ? 0.1 : 1 }, sleep: { _ in sleeps += 1 })
        #expect(sleeps == 4)

        sleeps = 0
        try await PersonPointer.waitForGap(secondsSinceMove: { 0 }, sleep: { _ in sleeps += 1 })
        #expect(Double(sleeps * PersonPointer.pollMs) >= PersonPointer.maxWaitSeconds * 1000 - Double(PersonPointer.pollMs))
        #expect(AgentSession.movesPointer(.scroll(target: nil, deltaX: 0, deltaY: 5)))
        #expect(!AgentSession.movesPointer(.typeText(text: "a", submit: false)))
    }

    @Test("Mouse movement alone pauses only when asked to; clicks and keys always do")
    @MainActor func mouseMovementAlone() {
        for pauses in [true, false] {
            let monitor = TakeoverGuard()
            var takeovers = 0
            monitor.onHumanTakeover = { takeovers += 1 }
            monitor.pausesOnMouseMove = { pauses }
            var moves = 0
            monitor.noteMouseMove = { moves += 1 }
            monitor.setAgentActive(true)
            for x in [0.0, 100, 200] {
                monitor.handlePhysicalEvent(type: .mouseMoved, keyCode: -1, location: CGPoint(x: x, y: 0), flags: [])
            }
            #expect(takeovers == (pauses ? 2 : 0) && moves == 3)
            let before = takeovers
            monitor.handlePhysicalEvent(type: .leftMouseDown, keyCode: -1, location: .zero, flags: [])
            monitor.handlePhysicalEvent(type: .keyDown, keyCode: 0, location: .zero, flags: [])
            #expect(takeovers == before + 2)
        }
    }

    @Test("Spotlight's menu bar item does not count as its open panel")
    func spotlightPanelDetection() {
        func row(_ pid: Int32, _ width: Double, _ height: Double, layer: Int = 23) -> [String: Any] {
            [kCGWindowOwnerPID as String: NSNumber(value: pid), kCGWindowLayer as String: NSNumber(value: layer),
             kCGWindowBounds as String: ["X": 0.0, "Y": 0.0, "Width": width, "Height": height]]
        }
        #expect(SpotlightPanel.isOpen(rows: [row(9, 680, 60)], spotlightPIDs: [9]))
        #expect(!SpotlightPanel.isOpen(rows: [row(9, 38, 24), row(4, 900, 700)], spotlightPIDs: [9]))
        // An ordinary window of the app that owns the panel.
        #expect(!SpotlightPanel.isOpen(rows: [row(9, 900, 700, layer: 0)], spotlightPIDs: [9]))
    }

    /// Tracks what reaches the app in front while Spotlight is open or closed.
    private func withSpotlight(
        opensOnShortcut: Bool = true, _ body: (CoreGraphicsInputDriver, borrowing Mutex<Bool>, borrowing Mutex<Int>) async throws -> Void
    ) async throws {
        let open = Mutex(false), posted = Mutex(0)
        let driver = CoreGraphicsInputDriver(
            screenLockChecker: { false }, accessibilityTrustChecker: { true },
            eventPoster: { event in
                posted.withLock { $0 += 1 }
                // The test panel covers the top left corner.
                if event.type == .leftMouseDown, event.location.x > 100 { open.withLock { $0 = false } }
                guard event.type == .keyDown else { return }
                switch event.getIntegerValueField(.keyboardEventKeycode) {
                case 49 where event.flags.contains(.maskCommand): open.withLock { $0 = opensOnShortcut && !$0 }
                case 36, 53: open.withLock { $0 = false }
                default: break
                }
            }
        )
        try await SpotlightPanel.$observe.withValue({ open.withLock { $0 } }) { try await body(driver, open, posted) }
    }

    @Test("Keys meant for Spotlight never reach the app beneath it, however often they are retried")
    func spotlightClosedByThePerson() async throws {
        try await withSpotlight { driver, open, posted in
            try await driver.hotkey(["cmd", "space"])
            try await driver.typeText("Cal", submit: false)
            open.withLock { $0 = false }
            let before = posted.withLock { $0 }
            for keys in [["cmd", "a"], ["return"], ["escape"], ["cmd", "v"]] {
                await #expect(throws: InputExecutionError.self) { try await driver.hotkey(keys) }
            }
            for _ in 0..<2 {
                await #expect(throws: InputExecutionError.self) { try await driver.typeText("Calculator", submit: true) }
            }
            #expect(posted.withLock { $0 } == before && driver.spotlightHasKeys)
            // Its shortcut opens it again.
            try await driver.hotkey(["cmd", "space"])
            try await driver.typeText("Calculator", submit: true)
            #expect(!driver.spotlightHasKeys && posted.withLock { $0 } > before)
            // Return sent as a line break closes it as well.
            try await driver.hotkey(["cmd", "space"])
            try await driver.typeText("Calculator\n", submit: false)
            #expect(!driver.spotlightHasKeys)
            // One Return is enough: a second would reach the app that opened.
            try await driver.hotkey(["cmd", "space"])
            try await driver.typeText("Calculator\n", submit: true)
            #expect(!driver.spotlightHasKeys)
            // Lines after the first have nowhere to go, so none of it is sent.
            try await driver.hotkey(["cmd", "space"])
            let beforeLines = posted.withLock { $0 }
            await #expect(throws: InputExecutionError.self) { try await driver.typeText("Notes\nHello", submit: true) }
            #expect(posted.withLock { $0 } == beforeLines && driver.spotlightHasKeys)
        }
    }

    @Test("Closing Spotlight gives the keys back to the app", arguments: [["escape"], ["return"]])
    func spotlightClosedByZeus(keys: [String]) async throws {
        try await withSpotlight { driver, _, _ in
            try await driver.hotkey(["cmd", "space"])
            #expect(driver.spotlightHasKeys)
            try await driver.hotkey(keys)
            #expect(!driver.spotlightHasKeys)
        }
    }

    @Test("Cmd+Space keeps a Spotlight that is already open", arguments: [true, false])
    func spotlightAlreadyOpen(openedByThePerson: Bool) async throws {
        try await withSpotlight { driver, open, _ in
            if openedByThePerson { open.withLock { $0 = true } } else { try await driver.hotkey(["cmd", "space"]) }
            try await driver.hotkey(["cmd", "space"])
            #expect(driver.spotlightHasKeys && open.withLock { $0 })
            try await driver.typeText("Calculator", submit: true)
        }
    }

    @Test("A click in Spotlight's field keeps the keys there; a click elsewhere gives them back")
    func clickWhileSpotlightIsOpen() async throws {
        try await withSpotlight { driver, _, _ in
            try await driver.hotkey(["cmd", "space"])
            try await driver.click(at: CGPoint(x: 10, y: 10), button: .left, clicks: 2)
            #expect(driver.spotlightHasKeys)
            try await driver.typeText("Notes", submit: false)
            try await driver.click(at: CGPoint(x: 500, y: 500), button: .left, clicks: 1)
            #expect(!driver.spotlightHasKeys)
        }
    }

    @Test("Keys stay with Spotlight unless it is seen closed", arguments: [true, nil] as [Bool?])
    func spotlightNotSeenClosed(afterwards: Bool?) async throws {
        let isSubmitted = Mutex(false)
        let driver = CoreGraphicsInputDriver(
            screenLockChecker: { false }, accessibilityTrustChecker: { true },
            eventPoster: { event in
                if [36, 53].contains(event.getIntegerValueField(.keyboardEventKeycode)) { isSubmitted.withLock { $0 = true } }
            }
        )
        // Still open when nothing matched the query; nil when the screen could not be read.
        try await SpotlightPanel.$observe.withValue({ isSubmitted.withLock { $0 } ? afterwards : true }) {
            for act in [
                { try await driver.typeText("nothing like this", submit: true) },
                { try await driver.hotkey(["return"]) },
                { try await driver.hotkey(["escape"]) },
                { try await driver.click(at: CGPoint(x: 10, y: 10), button: .left, clicks: 1) },
            ] as [@Sendable () async throws -> Void] {
                isSubmitted.withLock { $0 = false }
                try await driver.hotkey(["cmd", "space"])
                try await act()
                #expect(driver.spotlightHasKeys)
            }
        }
    }

    @Test("Nothing is typed when Spotlight does not open")
    func spotlightDoesNotOpen() async throws {
        try await withSpotlight(opensOnShortcut: false) { driver, _, posted in
            try await driver.hotkey(["cmd", "space"])
            let before = posted.withLock { $0 }
            await #expect(throws: InputExecutionError.self) { try await driver.typeText("Calculator", submit: true) }
            #expect(posted.withLock { $0 } == before && driver.spotlightHasKeys)
        }
    }

    @Test("Cmd+Space counts as Spotlight's shortcut unless it was changed or belongs to Zeus")
    func spotlightDefaultShortcut() {
        var config = ZeusConfig()
        config.voiceHotkey = "opt+space"
        config.commandHotkey = "ctrl+space"
        #expect(SpotlightShortcutResolver.untouchedDefault(config: config, stored: [:]) == ["cmd", "space"])
        #expect(SpotlightShortcutResolver.untouchedDefault(config: config, stored: ["64": ["enabled": false]]) == nil)
        config.commandHotkey = "cmd+space"
        #expect(SpotlightShortcutResolver.untouchedDefault(config: config, stored: [:]) == nil)
    }

    @Test("Text is never written into an app other than the one that was checked")
    func backgroundTypingChecksTheApp() {
        for panel in [true, nil] as [Bool?] {
            KeyDestination.$frontPID.withValue({ 1 }) {
                SpotlightPanel.$observe.withValue({ panel }) {
                    #expect(!AccessibilityInspector.performBackgroundType("a", submit: false, expectedPID: 1))
                }
            }
        }
        KeyDestination.$frontPID.withValue({ 2 }) {
            #expect(!AccessibilityInspector.performBackgroundType("a", submit: false, expectedPID: 1))
            #expect(!AccessibilityInspector.performBackgroundType("a", submit: false, expectedPID: 0))
        }
    }

    @Test("An address typed into an app is not kept in learning memory")
    func addressIsNotRemembered() {
        let goal = SelfLearningStore.redactPrivateText(
            "Write to alice@example.com in Mail", typedIn: [#"type "alice@example.com""#], app: "Mail"
        )
        #expect(!goal.contains("alice") && !goal.contains("example.com") && goal.hasSuffix("in Mail"))
    }

    @Test("Test runs never use the person's own Zeus folder")
    func testsAreIsolated() {
        #expect(!ZeusPaths.appSupportDirectory.path.contains("Library/Application Support"))
        #expect(!SessionTranscript.defaultDirectory.path.contains("Library/Application Support"))
    }

    @Test("Session records hide keys, tokens and passwords", arguments: [
        "github_pat_11ABCDEFG0123456789", "xoxb-1234567890-abcdef", "gsk_abcdefghijklmnop", "xai-abcdefghijklmnop",
        "AKIAIOSFODNN7EXAMPLE", "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0.c2lnbmF0dXJl", "npm_abcdefghijklmnop1234",
    ])
    func sanitizeHidesSecrets(secret: String) {
        #expect(!SessionTranscript.sanitize("typed \(secret) here").contains(secret))
    }

    @Test("Hiding secrets keeps ordinary text and labels")
    func sanitizeKeepsOrdinaryText() {
        #expect(SessionTranscript.sanitize("https://dan:hunter22@example.com/x") == "https://dan:[REDACTED_KEY]@example.com/x")
        #expect(!SessionTranscript.sanitize("AWS_SECRET_ACCESS_KEY=wJalrXUtnFEMI").contains("wJalr"))
        #expect(!SessionTranscript.sanitize("-----BEGIN RSA PRIVATE KEY-----\nMIIE\n-----END RSA PRIVATE KEY-----").contains("MIIE"))
        for text in ["Read /Users/me/Documents/Projects/Invoices/2026/INV-1043.txt", "used 1650 tokens", "token: 12"] {
            #expect(SessionTranscript.sanitize(text) == text)
        }
    }

    @Test("Text typed into apps is not learned unless the request says it")
    func typedTextIsNotLearned() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-typed-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        func learned(_ goal: String, _ steps: [String]) -> [String] {
            let store = SelfLearningStore(memoryURL: folder.appendingPathComponent("\(UUID().uuidString).json"))
            store.recordSessionOutcome(goal: goal, appBundleID: "a", appName: "A", succeeded: true, steps: steps, avgLatencyMs: 1)
            return store.load().playbooks.first?.steps ?? []
        }
        let mail = learned("Reply to the landlord in Mail", ["open app \"Mail\"", "type \"My salary is 4200, call me\"", "paste \"Kind regards, Jo\""])
        #expect(!mail.joined().contains("salary") && !mail.joined().contains("regards"))
        #expect(mail.first == #"open app "Mail""# && mail.count == 3)
        #expect(learned("Open the site", ["open app \"Notes\"", "type \"<b>my salary is 4200</b>\""]).last?.contains("salary") == false)
        #expect(learned("Save it", ["open app \"TextEdit\"", "type \"<output_dir>\" + Enter"]).last == #"type "<output_dir>" + Enter"#)
        #expect(learned("List files", ["open app \"Terminal\"", "type \"du -sh .\" + Enter"]).last == #"type "du -sh ." + Enter"#)

        // A message spelled out in the goal is not kept there either, nor as keywords.
        let url0 = folder.appendingPathComponent("goal.json")
        SelfLearningStore(memoryURL: url0).recordSessionOutcome(
            goal: "Write My salary is 4200 to Anna in Mail", appBundleID: "com.apple.mail", appName: "Mail", succeeded: true,
            steps: [#"open app "Mail""#, #"type "my salary is 4200""#], avgLatencyMs: 1
        )
        let saved = try String(contentsOf: url0, encoding: .utf8).lowercased()
        #expect(saved.contains("anna") && !saved.contains("salary") && !saved.contains("4200"))

        #expect(learned("Tell the doctor", ["open app \"Mail\"", "type \"find my medical records tomorrow\""]).last?.contains("medical") == false)
        #expect(learned("Note it", ["open app \"Notes\"", "type \"<my salary is 4200>\""]).last?.contains("salary") == false)

        // Steps show long text cut off, yet all of it leaves the goal.
        let long = (1...40).map { "secret\($0)" }.joined(separator: " ")
        let url1 = folder.appendingPathComponent("long.json")
        SelfLearningStore(memoryURL: url1).recordSessionOutcome(
            goal: "In Notes write \(long)", appBundleID: "com.apple.Notes", appName: "Notes", succeeded: true,
            steps: [#"open app "Notes""#, DesktopAction.typeText(text: long, submit: false).summary], avgLatencyMs: 1
        )
        #expect(!(try String(contentsOf: url1, encoding: .utf8)).contains("secret"))

        // Text saved by an older version disappears when that memory is read.
        let url = folder.appendingPathComponent("old.json")
        let old = SelfLearningMemory(playbooks: [LearnedPlaybook(
            appBundleID: "com.apple.mail", appName: "Mail", goalPattern: "Reply to the landlord", keywords: ["reply"],
            steps: [#"open app "Mail""#, #"type "My salary is 4200, call me""#], avgLatencyMs: 1
        )])
        try JSONEncoder().encode(old).write(to: url)
        #expect(SelfLearningStore(memoryURL: url).load().playbooks.first?.steps.last == #"type "<text for this task>""#)
    }
}
