import CoreGraphics
import Foundation
import SQLite3
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop
@testable import ZeusUI
@testable import ZeusVoice

/// The points of the code review of 2.8.0.
@Suite("Code review of 2.8.0")
struct ReviewV280Tests {
    private func day(_ text: String) throws -> Date {
        let parts = try text.split(separator: "-").map { try #require(Int($0)) }
        return try #require(Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)))
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - What the person asked for

    @Test func tomorrowIsCountedFromWhenItWasSaid() throws {
        let said = try day("2027-01-11"), later = try day("2027-01-12")
        let shown = "Dentist. Starts on 12 January 2027 at 15:00 and ends at 16:00."
        func result(heardAt: Date) -> SavedEntryCheck.Result {
            SavedEntryCheck.check(request: "Add the dentist tomorrow at 15:00", corrections: [], typed: ["Dentist"], shown: [shown],
                                  bundleID: "com.apple.iCal", now: later, heardAt: { _ in heardAt })
        }
        #expect(result(heardAt: said) == .right)
        #expect(result(heardAt: later) != .right)
        #expect(OrderCheck.request(goal: "Book a table for tomorrow", corrections: [], heardAt: { _ in said })
            == OrderCheck.request(goal: "Book a table for 12 January 2027", corrections: [], heardAt: { _ in later }))
    }

    @Test func aRelativeCorrectionMakesTheOldTimeOrDayStale() {
        func times(_ correction: String) -> [Int] {
            OrderCheck.request(goal: "Book a table on 12 January 2027 at 19:00 for 2 people", corrections: [correction]).times
        }
        #expect(times("one hour later please") == [20 * 60])
        #expect(times("move it half an hour earlier") == [18 * 60 + 30])
        #expect(times("let it end one hour later").isEmpty)
        #expect(times("6 hours later").isEmpty)
        #expect(times("push it back an hour").isEmpty)
        #expect(times("a bit later").isEmpty)
        #expect(times("in the evening instead").isEmpty)
        #expect(times("make it noon").isEmpty)
        #expect(times("no, at 4").isEmpty)
        #expect(times("change it to 4 people") == [19 * 60])
        #expect(times("use the terrace") == [19 * 60])
        for aside in ["Also check opening hours and closed days", "tell me how many hours it takes", "check whether they open on Friday, and use the terrace",
                      "we stay for 2 hours", "a table on the 2nd floor", "Good evening, use the terrace", "add an alert 30 minutes before"] {
            let kept = OrderCheck.request(goal: "Book a table on 12 January 2027 at 19:00", corrections: [aside])
            #expect(kept.times == [19 * 60] && kept.days.count == 1, "\(aside)")
        }
        for change in ["check in on Friday", "check-out is the 15th", "make it Friday, and check the opening hours"] {
            #expect(OrderCheck.request(goal: "Book a room on 12 January 2027", corrections: [change]).days.isEmpty, "\(change)")
        }
        let moved = OrderCheck.request(goal: "Book a table on 12 January 2027 at 19:00", corrections: ["the week after"])
        #expect(moved.days.isEmpty && moved.times == [19 * 60])
        #expect(SavedEntryCheck.check(request: "Add the dentist on 12 January 2027 at 15:00", corrections: ["one hour later"], typed: ["Dentist"],
                                      shown: ["Dentist. Starts on 12 January 2027 at 16:00 and ends at 17:00."], bundleID: "com.apple.iCal") == .right)
        #expect(SavedEntryCheck.check(request: "Add the dentist on 12 January 2027 from 15:00 to 17:00", corrections: ["make it start one hour later"],
                                      typed: ["Dentist"], shown: ["Dentist. Starts on 12 January 2027 at 16:00 and ends at 17:00."], bundleID: "com.apple.iCal") == .right)
        // The entry that was not moved is noticed.
        #expect(SavedEntryCheck.check(request: "Add the dentist on 12 January 2027 at 15:00", corrections: ["one hour later"], typed: ["Dentist"],
                                      shown: ["Dentist. Starts on 12 January 2027 at 15:00 and ends at 15:30."], bundleID: "com.apple.iCal") != .right)
    }

    @Test func openingHoursAreNotTheBookedTime() {
        for text in ["Open until 22:00", "Open from 09:00 to 22:00", "Opening hours: 9:00 – 22:00", "Closes at 23:00", "Opening hours: 9:00 a.m. until 10:00 p.m."] {
            #expect(RequestedDetails(text, now: Date()).times.isEmpty, "\(text)")
        }
        #expect(RequestedDetails("Table from 19:00 to 21:00", now: Date()).times.contains(19 * 60))
    }

    @Test func adultsAndChildrenAreOneParty() {
        func findings(_ goal: String, _ shown: String, corrections: [String] = []) -> [OrderCheck.Finding] {
            OrderCheck.findings(asked: OrderCheck.request(goal: goal, corrections: corrections), shown: [shown])
        }
        #expect(findings("Book a table for 2 adults and 2 children", "Guests: 4").isEmpty)
        #expect(findings("Book a table for 4 people", "2 adults, 2 children").isEmpty)
        #expect(findings("Book a table for 2 adults and 2 children", "2 adults, 2 children").isEmpty)
        #expect(!findings("Book a table for 2 adults and 2 children", "Guests: 2").isEmpty)
        #expect(!findings("Book a table for 2 adults and 2 children", "2 adults, 1 child").isEmpty)
        #expect(findings("Book a table for 2 adults and 2 children", "Guests: 5", corrections: ["make it 5 people"]).isEmpty)
        #expect(findings("Book a table for 4 people", "3 adults", corrections: ["3 adults"]).isEmpty)
    }

    // MARK: - Noticing trouble

    @Test func withoutReadableControlsANewPictureCountsAsProgress() {
        var clicks = StuckLoopDetector()
        let click = ExecutedMutatingRecord(action: .click(target: .point(PointSpec(x: 5, y: 5)), button: .left, clicks: 1), resolvedPoint: CGPoint(x: 5, y: 5))
        for _ in 1...8 {
            clicks.recordExecuted(click)
            clicks.observeStep(frameChanged: true, hasPreviousFrame: true, content: nil)
        }
        #expect(!clicks.isStuck)
    }

    @Test func thePictureIsLeftOutOnlyWhenTheServiceStillHasIt() throws {
        let frame = CapturedFrame(geometry: DisplayGeometry(logicalWidth: 100, logicalHeight: 100), imageData: Data([1, 2, 3]), mimeType: "image/jpeg", cgImage: nil, thumbnail16x16: [], epoch: 1)
        let request = PlannerRequest(goal: "Open settings", step: 2, maxSteps: 10, interactionMode: .act, frame: frame, windowContext: WindowContextSnapshot(),
                                     elements: [], history: [], steeringDirectives: [], correctionFeedback: nil, useCoordinateGrid: false,
                                     useStreamingCommands: true, omitImageBecauseUnchanged: true)
        func blocks(previous: String?, stored: Bool) throws -> Int {
            let payload = OpenAIResponsesClient.buildResponsesPayload(request: request, model: "m", previousResponseID: previous, streaming: true, storeResponses: stored)
            let input = try #require(payload["input"] as? [[String: Any]])
            return try #require(input.first?["content"] as? [[String: Any]]).count
        }
        #expect(try blocks(previous: "r1", stored: true) == 1)
        #expect(try blocks(previous: "r1", stored: false) == 2)
        #expect(try blocks(previous: " ", stored: true) == 2)
        #expect(try blocks(previous: nil, stored: true) == 2)
    }

    /// Turning on the Dock's magnification: the click missed Settings, brought another app to the front, and all began again.
    @Test func openingAnAppAndClickingBesideItIsALoop() {
        var steps = StuckLoopDetector()
        let click = ExecutedMutatingRecord(action: .click(target: .point(PointSpec(x: 275, y: 155)), button: .left, clicks: 1), resolvedPoint: CGPoint(x: 704, y: 167))
        let open = ExecutedMutatingRecord(action: .typeText(text: "System Settings", submit: true), resolvedPoint: nil)
        func run(content: (Int) -> Int) -> StuckLoopDetector {
            var steps = StuckLoopDetector()
            for n in 0..<6 {
                steps.recordExecuted(n.isMultiple(of: 2) ? open : click)
                steps.observeStep(frameChanged: true, hasPreviousFrame: true, content: content(n))
            }
            return steps
        }
        steps = run { $0 % 2 }
        #expect(steps.isStuck && steps.recoveryHint?.contains("System Settings") == true)
        #expect(!run { $0 }.isStuck)
        // Waiting changes nothing about a loop, unless the page went on meanwhile.
        steps.observeStep(frameChanged: false, hasPreviousFrame: true, content: 1)
        #expect(steps.isStuck)
        steps.observeStep(frameChanged: true, hasPreviousFrame: true, content: 7)
        #expect(!steps.isStuck)
    }

    @Test func aClickOnAnotherAppsWindowIsHeldBackAndExplained() async throws {
        var run = ScriptedRun(goal: "Take the first entry")
        run.behind = { _ in WindowOwner(bundleID: "com.example.other", name: "Other", windowNumber: 0) }
        let held = try await run.start([.rightClick, .done("Done.")])
        #expect(!held.operations.contains { $0.lowercased().contains("click") })
        #expect(held.hints.contains { $0.contains("window of Other") })
        run.behind = { _ in WindowOwner(bundleID: "com.example.secret", name: "1Password", windowNumber: 0) }
        let unnamed = try await run.start([.rightClick, .done("Done.")])
        #expect(unnamed.hints.contains { $0.contains("window of another app") })
        #expect(!unnamed.hints.contains { $0.contains("1Password") })
        run.behind = { _ in WindowOwner(bundleID: "com.example.browser", name: "App", windowNumber: 0) }
        #expect(try await run.start([.rightClick, .done("Done."), .done("Done.")]).operations.contains { $0.lowercased().contains("click") })
    }

    @Test func menusAndTheDockAreNotBehind() {
        func row(_ pid: Int32, layer: Int, _ frame: CGRect) -> [String: Any] {
            let bounds: [String: Any] = ["X": frame.minX, "Y": frame.minY, "Width": frame.width, "Height": frame.height]
            return [kCGWindowLayer as String: NSNumber(value: layer), kCGWindowOwnerPID as String: NSNumber(value: pid), kCGWindowBounds as String: bounds as NSDictionary]
        }
        let screen = CGSize(width: 2560, height: 1080), dock = row(1, layer: 20, CGRect(origin: .zero, size: screen))
        let front = row(7, layer: 0, CGRect(x: 0, y: 0, width: 400, height: 300)), other = row(8, layer: 0, CGRect(x: 0, y: 0, width: 900, height: 900))
        let menu = row(7, layer: 101, CGRect(x: 300, y: 200, width: 300, height: 300))
        func behind(_ x: Double, _ y: Double, _ rows: [[String: Any]]) -> Int32? { WindowOwner.pidBehind(front: 7, at: CGPoint(x: x, y: y), rows: rows, screen: screen) }
        #expect(behind(100, 100, [dock, front, other]) == nil)
        #expect(behind(500, 400, [dock, front, other]) == 8)
        #expect(behind(500, 400, [menu, dock, front, other]) == nil)
        // Beside every window is the desktop.
        func desktop(front pid: Int32) -> Int32? { WindowOwner.pidBehind(front: pid, at: CGPoint(x: 2000, y: 1000), rows: [dock, front, other], screen: screen, desktop: 5) }
        #expect(desktop(front: 7) == 5 && desktop(front: 5) == nil)
        #expect(behind(2000, 1000, [dock, front, other]) == nil)
    }

    // MARK: - Private windows

    @Test func privateWindowsOfOtherBrowsers() {
        for bundle in ["com.kagi.kagimacos", "org.mozilla.librewolf", "net.waterfox.waterfox", "ai.perplexity.comet", "com.openai.atlas"] {
            #expect(SafetyGate.isPrivateBrowserWindow(windowTitle: "Bank (Private)", bundleID: bundle), "\(bundle)")
        }
        #expect(SafetyGate.isPrivateBrowserWindow(windowTitle: "Bank — Private Browsing", bundleID: "org.example.unknown"))
        #expect(SafetyGate.isPrivateBrowserWindow(windowTitle: "Bank (Incognito)", bundleID: "org.example.unknown"))
        #expect(!SafetyGate.isPrivateBrowserWindow(windowTitle: "Private", bundleID: "com.apple.Notes"))
        for title in ["Bank - Google Chrome Incognito Work", "Bank — Mozilla Firefox Private Browsing 2", "Bank - Microsoft Edge InPrivate Work"] {
            #expect(SafetyGate.isPrivateBrowserWindow(windowTitle: title, bundleID: "com.google.Chrome"), "\(title)")
        }
        for title in ["What incognito mode hides - Google Chrome", "Guide - Chrome incognito mode explained", "Guide - Google Chrome incognito mode"] {
            #expect(!SafetyGate.isPrivateBrowserWindow(windowTitle: title, bundleID: "com.apple.Safari"), "\(title)")
        }
    }

    @Test func aWindowBehindASeeThroughOneIsInSight() {
        func row(_ name: String, alpha: Double) -> [String: Any] {
            let bounds: [String: Any] = ["X": 0.0, "Y": 0.0, "Width": 400.0, "Height": 300.0]
            return [kCGWindowLayer as String: NSNumber(value: 0), kCGWindowAlpha as String: NSNumber(value: alpha),
                    kCGWindowName as String: name, kCGWindowBounds as String: bounds as NSDictionary]
        }
        #expect(WindowOwner.uncovered([row("Front", alpha: 0.6), row("Behind", alpha: 1)]).map(\.windowTitle) == ["Front", "Behind"])
        #expect(WindowOwner.uncovered([row("Front", alpha: 1), row("Behind", alpha: 1)]).map(\.windowTitle) == ["Front"])
    }

    // MARK: - Numbers

    @Test func numbersBelongToTheWindowThatWasRead() {
        let display = DisplayGeometry(logicalWidth: 1440, logicalHeight: 900)
        func button(_ title: String, x: Double) -> UIElementSummary {
            UIElementSummary(elementID: 0, role: "AXButton", title: title, frameX: x, frameY: 100, frameWidth: 80, frameHeight: 24,
                             normalizedCenterX: (x + 40) / 1440 * 1000, normalizedCenterY: 112 / 900.0 * 1000)
        }
        let elements = [button("Back", x: 0), button("Save", x: 200)]
        let snapshot = AccessibilitySnapshot(windowContext: WindowContextSnapshot(frontmostAppName: "App", frontmostBundleID: "app", frontmostPID: 7, windowNumber: 1),
                                             elements: elements)
        func badges(titles: [String], pid: pid_t = 7) -> Int {
            NumberedControls(readingTime: .zero).show(snapshot, on: display, identify: { point in
                let n = point.x < 150 ? 0 : 1
                return AXClickTargetIdentity(label: elements[n].title, role: "AXButton", pid: pid, windowTitle: titles[n], elementIdentityHash: n + 1,
                                             matchesFocusedWindow: true, frame: CGRect(x: elements[n].frameX, y: 100, width: 80, height: 24))
            }).badges.count
        }
        #expect(badges(titles: ["One", "One"]) == 2)
        #expect(badges(titles: ["One", "Two"]) == 1)
        #expect(badges(titles: ["One", "One"], pid: 8) == 0)
    }

    // MARK: - Voice

    @Test func anOlderSoundDoesNotShortenThePause() {
        var tracker = LiveSpeechEndpointTracker()
        tracker.update(partial: "Can you write me", at: 10)
        tracker.noteSpeech(at: 5)
        #expect(!tracker.shouldFinalize(at: 11.6))
        #expect(tracker.shouldFinalize(at: 11.7))
        tracker.noteSpeech(at: 11)
        #expect(!tracker.shouldFinalize(at: 11.7))
    }

    @Test func theSpeechModelTheSetupChoseIsUsed() throws {
        let home = try folder()
        defer { try? FileManager.default.removeItem(at: home) }
        let snapshot = home.appendingPathComponent("chosen").path, note = home.appendingPathComponent("parakeet-snapshot")
        try "\(snapshot)\n".write(to: note, atomically: true, encoding: .utf8)
        #expect(ParakeetTranscriber.inspectStatus(environment: ["ZEUS_VOICE_HOME": home.path]).modelSnapshotPath != snapshot)
        try FileManager.default.createDirectory(atPath: snapshot, withIntermediateDirectories: true)
        #expect(ParakeetTranscriber.inspectStatus(environment: ["ZEUS_VOICE_HOME": home.path]).modelSnapshotPath == snapshot)
    }

    // MARK: - History

    @Test func anOldHistoryIsReadAgainOnceEvenAfterAnInterruption() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("history.sqlite"), sessions = root.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let transcript = SessionTranscript(sessionID: "s1", goal: "One", provider: .deepseek, model: "m", interactionMode: .act, reviewMode: .never)
        try transcript.save(to: sessions)
        let store = try SQLiteHistoryStore(url: url)
        defer { store.close() }
        // Filled by an earlier version: the file counts as read, but its entry is an old one.
        #expect(try store.reindex(from: sessions) == 1)
        #expect(try store.reindex(from: sessions) == 0)
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
        func goal() -> String? { store.recent().first?.goal }
        #expect(sqlite3_exec(db, "UPDATE sessions SET goal = 'old'", nil, nil, nil) == SQLITE_OK)
        try store.updateIndex(from: sessions)
        #expect(goal() == "One")
        #expect(sqlite3_exec(db, "UPDATE sessions SET goal = 'kept'", nil, nil, nil) == SQLITE_OK)
        try store.updateIndex(from: sessions)
        #expect(goal() == "kept")
    }

    @Test func twoProgramsCanOpenAnOldHistoryTogether() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        for n in 0..<20 {
            let url = root.appendingPathComponent("\(n).sqlite")
            try SQLiteHistoryStore(url: url).close()
            var db: OpaquePointer?
            #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
            #expect(sqlite3_exec(db, "ALTER TABLE entries DROP COLUMN frame_file; ALTER TABLE sessions DROP COLUMN pauses;", nil, nil, nil) == SQLITE_OK)
            sqlite3_close(db)
            try await withThrowingTaskGroup(of: Void.self) { group in
                for _ in 0..<4 { group.addTask { try SQLiteHistoryStore(url: url).close() } }
                try await group.waitForAll()
            }
        }
    }

    @Test func aFailedHistoryUpgradeLeavesNothingOpen() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("history.sqlite"), store = try SQLiteHistoryStore(url: url)
        var db: OpaquePointer?
        defer { sqlite3_close(db); store.close() }
        #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
        try store.upsert(SessionTranscript(sessionID: "s0", goal: "Zero", provider: .deepseek, model: "m", interactionMode: .act, reviewMode: .never))
        #expect(sqlite3_exec(db, "INSERT INTO files (path, session_id, modified_at) VALUES ('x', 's0', 0); CREATE TRIGGER stop BEFORE DELETE ON files BEGIN SELECT RAISE(FAIL, 'no'); END;", nil, nil, nil) == SQLITE_OK)
        #expect(throws: (any Error).self) { try store.updateIndex(from: root) }
        #expect(sqlite3_exec(db, "DROP TRIGGER stop;", nil, nil, nil) == SQLITE_OK)
        try store.updateIndex(from: root)
        #expect(store.count() == 1)
    }

    @Test func aHistoryFileThatCouldNotBeReadIsTriedAgain() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("history.sqlite"), sessions = root.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        for id in ["s1", "s2"] {
            try SessionTranscript(sessionID: id, goal: id, provider: .deepseek, model: "m", interactionMode: .act, reviewMode: .never).save(to: sessions)
        }
        let broken = SessionTranscript.fileURL(for: "s2", in: sessions), whole = try Data(contentsOf: broken)
        try Data("{".utf8).write(to: broken)
        let first = HistoryIndex(transcriptDirectory: sessions, backend: .sqlite, sqliteURL: url)
        #expect(first.recent().count == 1)
        #expect(first.totalSessions() == HistoryIndex(transcriptDirectory: sessions, backend: .jsonl).totalSessions())
        first.close()
        try whole.write(to: broken)
        let second = HistoryIndex(transcriptDirectory: sessions, backend: .sqlite, sqliteURL: url)
        #expect(second.recent().count == 2 && second.totalSessions() == 2)
        // The saved file counts more than the index, which an earlier version may have filled.
        var db: OpaquePointer?
        defer { sqlite3_close(db); second.close() }
        #expect(sqlite3_open(url.path, &db) == SQLITE_OK && sqlite3_exec(db, "UPDATE sessions SET goal = 'old'", nil, nil, nil) == SQLITE_OK)
        #expect(try second.transcript(sessionID: "s1").goal == "s1")
    }

    // MARK: - Window and models

    @Test @MainActor func theBarFitsItsScreen() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = AppController(configStore: ConfigStore(configURL: root.appendingPathComponent("config.json")),
                                learningStore: SelfLearningStore(memoryURL: root.appendingPathComponent("memory.json")))
        let usual = app.preferredPillWidth
        app.widestBar = { usual - 50 }
        #expect(app.preferredPillWidth == usual - 50)
    }

    @Test @MainActor func aServiceWithoutAListKeepsTheModelUsedLast() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = AppController(configStore: ConfigStore(configURL: root.appendingPathComponent("config.json")),
                                learningStore: SelfLearningStore(memoryURL: root.appendingPathComponent("memory.json")))
        app.config.rememberedModels[ProviderKind.ollama.rawValue] = "mine:1b"
        let silent = ModelConnectionFinder(fetch: { _ in (Data("hello".utf8), 200) }, signedIn: { _ in false }, codexModelsFile: root)
        let switcher = ModelSwitcher(controller: app, finder: silent)
        await switcher.check()
        switcher.use(.ollama)
        #expect(app.config.model == "mine:1b")
    }
}
