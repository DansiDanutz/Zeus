import Foundation
import Testing
@testable import ZeusBrain
import ZeusCore
import ZeusDesktop

struct PlannerPromptPair3Tests {
    // v2.7.25-013, executed action summaries only. Substitute a portable output directory.
    private let folder = "/tmp"
    private var path: String { "\(folder)/tip.txt" }
    private var cold: String {
        #"Use TextEdit only — do not open Terminal and do not use shell commands. Create a new plain-text file at \#(path). Its entire content must be exactly these 19 characters: "Back up the ledger." Do not add quotes or any other words. Then save and stop."#
    }
    private var warm: String {
        #"Using TextEdit only (no Terminal or shell), make a new plain text file at \#(path). Its entire content must be exactly these 19 characters: "Back up the ledger." Do not add quotes or any other words. Save it and finish."#
    }
    private let body = #"type "Back up the ledger.""#
    private var coldSteps: [String] {
        [#"open app "TextEdit""#, "click #5", "hotkey cmd+n", "hotkey cmd+shift+t", "hotkey cmd+a",
         body, "hotkey cmd+s", "wait 0.8s", "hotkey cmd+shift+g", "hotkey cmd+a", "type \"\(folder)\"",
         "hotkey enter", "click #1", "hotkey cmd+a", #"type "tip.txt""#, "hotkey enter", "wait 0.8s"]
    }
    private var warmSteps: [String] {
        let inspect = "inspect (screenshot)"
        let directory = "type \"\(folder)\" + Enter"
        return [#"open app "TextEdit""#, "hotkey cmd+opt+w", "wait 0.5s", inspect,
                "hotkey cmd+shift+g", "wait 0.8s", directory, "wait 0.8s", inspect,
                "click #8", "wait 0.5s", "hotkey cmd+n", "wait 0.5s", "hotkey cmd+shift+t",
                "wait 0.5s", inspect, "click #1", "hotkey cmd+a", body, "hotkey cmd+s",
                "wait 0.8s", inspect, "hotkey cmd+shift+g", "wait 0.8s", directory, "wait 0.8s", inspect,
                "click #1", "hotkey cmd+a", #"type "tip.txt""#, "wait 0.5s", inspect, "click #12", "wait 1.0s", inspect]
    }

    @Test func outputAndGuidance() async throws {
        let frame = try await SyntheticScreenCapture().capture()
        for goal in [cold, warm] {
            #expect(AgentSession.goalOutputFilePaths(from: goal) == [path])
            #expect(AgentSession.goalRequestsOutputFile(goal))
            let message = PlannerPrompt.frameUserMessage(goal: goal, step: 1, maxSteps: 30,
                geometry: frame.geometry, windowContext: .init(), elements: [], excludedBlackoutApps: 0,
                recentHistory: [], steeringDirectives: [], correctionFeedback: nil)
            for phrase in ["frontmost", "Open panel", "New Document", "Cancel", "Save As", "verified Save sheet",
                           "Cmd+N", "Cmd+Shift+T", "Cmd+S", "Cmd+Shift+G", "exact filename"] {
                #expect(message.contains(phrase))
            }
            for phrase in ["Cmd+Opt+W", "wait 800ms", "Cmd+O", "[NO-TERMINAL GUI WORKFLOW]"] {
                #expect(!message.contains(phrase))
            }
        }
        for mode in InteractionMode.allCases {
            #expect(PlannerPrompt.streamingSystemPrompt(interactionMode: mode).count < 1_500)
        }
    }

    @Test func constrainedMake() {
        for goal in ["Do not make a new file at /tmp/source.txt", "Never make a new plain-text file at /tmp/x.txt",
                     "Make a copy of /tmp/source.txt", "Make a new file from /tmp/source.txt",
                     "Make a new file at /tmp", "Make a new file at /tmp/\(UUID())/absent.txt",
                     "Make a new file at, then inspect /tmp/source.txt", "Make /tmp/source.txt"] {
            #expect(AgentSession.goalOutputFilePaths(from: goal).isEmpty)
            #expect(!AgentSession.goalRequestsOutputFile(goal))
        }
    }

    @Test func negationIsScopedToTheWriteClause() {
        for phrase in ["Do not under any circumstances make a new file at",
                       "Never under any circumstances create a new plain text file at",
                       "Don't for any reason write", "Avoid making any changes that would save",
                       "Do not try to make a new file at", "Don't attempt to create a new file at",
                       "Never actually write", "Avoid trying to save", "Skip the attempt to make a new file at",
                       "Without actually attempting to create a new plain-text file at", "Do not ever save as",
                       "Do not try to write the output to", "Never attempt to create a new output file at"] {
            let goal = "Use TextEdit. \(phrase) \(path)."
            #expect(AgentSession.goalOutputFilePaths(from: goal).isEmpty)
            #expect(!AgentSession.goalRequestsOutputFile(goal))
            #expect(SelfLearningStore.textEditCreationPath(in: goal) == nil)
        }
        let mixed = "Do not try to create /tmp/ignored.txt. Use TextEdit and make a new file at \(path)."
        #expect(AgentSession.goalOutputFilePaths(from: mixed) == [path])
        #expect(AgentSession.goalRequestsOutputFile(mixed))
        #expect(AgentSession.goalRequestsOutputFile("Don't open Terminal. Save as report.txt."))
        #expect(!AgentSession.goalRequestsOutputFile("Don't attempt to save as report.txt."))
        #expect(!AgentSession.goalRequestsOutputFile("Please do not under any circumstances save as report.txt."))
        #expect(AgentSession.goalOutputFilePaths(from: "Do not alter the original; write \(path).") == [path])
    }

    @Test func priorProhibitionDoesNotCancelASeparateWrite() {
        for goal in [
            "Do not modify the original, write /tmp/report.txt.",
            "Do not alter the source file and write /tmp/report.txt.",
            "Do not change anything, instead save /tmp/report.txt.",
            "Do not email the results, save /tmp/report.txt.",
            "Never edit the original but create /tmp/report.txt.",
            "Don't delete the original then write /tmp/report.txt.",
            "Do not touch the original however save /tmp/report.txt.",
            "Do not overwrite the source and make a new file at /tmp/report.txt.",
            "Do not save /tmp/ignored.txt but instead write /tmp/report.txt.",
        ] {
            #expect(AgentSession.goalOutputFilePaths(from: goal) == ["/tmp/report.txt"])
            #expect(AgentSession.goalRequestsOutputFile(goal))
        }
        let goal = "Use TextEdit. Do not touch the original and make a new file at /tmp/report.txt."
        #expect(SelfLearningStore.textEditCreationPath(in: goal) == "/tmp/report.txt")
        #expect(AgentSession.goalRequestsOutputFile("Do not change the original, save as report.txt."))
    }

    @Test func completedRestrictionsLeaveTheNextWriteIntact() {
        let destination = "/tmp/report.txt"
        for (restriction, verb) in [("Do not modify the original\n", "Write"),
                                    ("Without using the clipboard please ", "save to"),
                                    ("Without opening Terminal, ", "write"),
                                    ("Without using a script please ", "write")] {
            let goal = "\(restriction)\(verb) \(destination)."
            #expect(AgentSession.goalOutputFilePaths(from: goal) == [destination])
            #expect(AgentSession.goalRequestsOutputFile(goal))
            #expect(SelfLearningStore.textEditCreationPath(in: goal) == destination)
            #expect(!AgentSession.isOutputOnlyTextEditCreation(goal))
            let creation = "Use TextEdit. \(restriction)make a new file at \(destination)."
            #expect(AgentSession.isOutputOnlyTextEditCreation(creation))
        }
        #expect(AgentSession.isOutputOnlyTextEditCreation(
            "Use TextEdit. Without using the clipboard create a new file at \(destination) containing hello."))
        for intent in ["In Mail", "Read /tmp/source.txt then", "Edit the existing document and"] {
            #expect(SelfLearningStore.textEditCreationPath(in: "\(intent) write \(destination).") == nil)
        }
        for phrase in ["Do not\nwrite", "Do not under any circumstances\nsave to",
                       "Do not\nmake a new file at", "Without saving", "Without writing",
                       "Without creating", "Without making a new file at", "Without trying to write",
                       "Do not touch the original or\nwrite", "Do not modify the original\nor write",
                       "Without using the clipboard do not save to"] {
            let goal = "Use TextEdit. \(phrase) \(destination)."
            #expect(AgentSession.goalOutputFilePaths(from: goal).isEmpty)
            #expect(!AgentSession.goalRequestsOutputFile(goal))
            #expect(SelfLearningStore.textEditCreationPath(in: goal) == nil)
        }
    }

    @Test func parentheticalsAndRenewedNegationsStillBlockWrites() {
        for goal in [
            "Do not, under any circumstances, make a new file at /tmp/x.txt.",
            "Do not under any circumstances make a new file at /tmp/x.txt.",
            "Do not, even if asked, write /tmp/x.txt.",
            "Do not, however, create /tmp/x.txt.",
            "Do not, no matter what, write /tmp/x.txt.",
            "Never, without permission, save /tmp/x.txt.",
            "Avoid making any changes that would save /tmp/x.txt.",
            "Do not change the original, and do not write /tmp/x.txt.",
            "Do not edit the source but never save /tmp/x.txt.",
            "Never try and make a new file at /tmp/x.txt.",
        ] {
            #expect(AgentSession.goalOutputFilePaths(from: goal).isEmpty)
            #expect(!AgentSession.goalRequestsOutputFile(goal))
            #expect(SelfLearningStore.textEditCreationPath(in: "Use TextEdit. \(goal)") == nil)
        }
    }

    @Test func sourceDependentGoalsAvoidTheCreationWorkflow() async throws {
        let frame = try await SyntheticScreenCapture().capture()
        let create = "make a new file at \(path)"
        let sources = ["the clipboard contents", "copied material", "pasted data", "selected text",
                       "a webpage", "the browser contents", "the last email", "a message"]
        let otherApps = ["from Firefox", "in Firefox", "and open Firefox", "using Firefox",
                         "and launch Obsidian", "and switch to Nova", "in anotherApp",
                         "with Firefox", "and run Waterfox"]
        let dependencies = sources.map { "Use TextEdit to \(create) containing \($0)." }
            + otherApps.map { "Use TextEdit to \(create) \($0)." }
        for goal in dependencies + ["Use TextEdit and Firefox to \(create).",
                     "Use TextEdit to \(create) from the selected text in Notes.",
                     "Use TextEdit to \(create) and launch Safari.",
                     "Open report.txt in TextEdit and \(create).",
                     "Use TextEdit to \(create) based on the clipboard.",
                     "Use TextEdit to \(create) from the selection.",
                     "Use TextEdit to \(create) using yesterday's memo.",
                     "Use TextEdit to \(create) and check budget.csv.",
                     "Use TextEdit only (no Terminal), \(create). Then open Terminal."] {
            #expect(SelfLearningStore.textEditCreationPath(in: goal) == nil)
            #expect(!AgentSession.canOptimizeTextEditWaits(goal))
            let message = PlannerPrompt.frameUserMessage(goal: goal, step: 1, maxSteps: 30,
                geometry: frame.geometry, windowContext: .init(), elements: [], excludedBlackoutApps: 0,
                recentHistory: [], steeringDirectives: [], correctionFeedback: nil)
            #expect(!message.contains("[TEXTEDIT NEW PLAIN-TEXT FILE]"))
        }
        #expect(AgentSession.isOutputOnlyTextEditCreation("Use TextEdit to \(create) with the text 'hello'."))
        #expect(AgentSession.isOutputOnlyTextEditCreation("Please \(create) with TextEdit."))
        for prefix in ["Use TextEdit only; do not use Terminal.", "Using TextEdit only (no Terminal or shell),",
                       "Use TextEdit without opening Terminal and", "Do not use Terminal, use TextEdit to",
                       "Use TextEdit only and do not use Terminal;"] {
            #expect(AgentSession.isOutputOnlyTextEditCreation("\(prefix) \(create)."))
        }
    }

    @Test func preserveBodySegmentsInOrderOrDeclineAnOversizedTemplate() {
        let start = ["hotkey cmd+n", "hotkey cmd+shift+t"]
        let end = ["hotkey cmd+s", "hotkey cmd+shift+g", #"type "/tmp" + Enter"#,
                   "hotkey cmd+a", #"type "tip.txt" + Enter"#]
        for segments in [[#"type "Alpha""#, #"type "Beta""#],
                         [#"type "Alpha""#, "hotkey enter", #"paste "Beta""#],
                         [#"type "Alpha""#, #"type "Alpha""#, "hotkey return"]] {
            let steps = SelfLearningStore.distillPlaybookTemplate(goal: cold, steps: start + segments + end).steps
            #expect(steps.count <= 10)
            #expect(Array(steps.dropFirst(start.count).prefix(segments.count)) == segments)
            #expect(steps.last == end.last)
        }
        let many = (1...12).map { "type \"line \($0)\"" }
        let oversized = SelfLearningStore.distillPlaybookTemplate(goal: cold, steps: start + many + end).steps
        #expect(oversized.isEmpty)
    }

    @Test func shellWordsInsideTextEditAreLiteralBodySegments() {
        let start = [#"open app "TextEdit""#, "hotkey cmd+n"]
        let end = ["hotkey cmd+s", "hotkey cmd+shift+g", #"type "/tmp" + Enter"#, #"type "tip.txt" + Enter"#]
        for words in [["cat", "find"], ["cat", "cat"], ["find", "find"], ["cat", "find cat"], ["ls *", "find *"]] {
            let segments = words.map { "type \"\($0)\"" }
            let steps = SelfLearningStore.distillPlaybookTemplate(goal: warm, steps: start + segments + end).steps
            #expect(Array(steps.dropFirst(start.count).prefix(segments.count)) == segments)
            #expect(steps.last == end.last)
        }
        let literal = start + [#"type "cat""#, #"type "cat file""#]
        #expect(SelfLearningStore.distillPlaybookTemplate(goal: "Write in TextEdit", steps: literal).steps == literal)
    }

    @Test func literalShellExamplesStayInTheDocumentAndComputedValuesStayAbstract() {
        let end = ["hotkey cmd+s", "hotkey cmd+shift+g", #"type "/tmp" + Enter"#, #"type "tip.txt" + Enter"#]
        let computed = "write computed output to <output_file>"
        for example in [#"type "echo hi > /tmp/a.txt""#, #"paste "printf hello > /tmp/a.txt""#, #"type "printf alpha,beta,3 > /tmp/a.txt""#, #"type "cat <<EOF""#] {
            let steps = SelfLearningStore.distillPlaybookTemplate(goal: warm, steps: ["hotkey cmd+n", example] + end).steps
            #expect(steps.dropFirst().first == example.replacing("/tmp/a.txt", with: "<output_file_2>"))
            #expect(steps.last == end.last)
            let shell = SelfLearningStore.distillPlaybookTemplate(goal: "Write a report", steps: ["open app Terminal", example])
            #expect(shell.steps == ["open app Terminal", computed])
        }
        let exampleGoal = warm + " The body should contain echo hi > /tmp/a.txt."
        let literal = SelfLearningStore.distillPlaybookTemplate(goal: exampleGoal,
            steps: ["open app TextEdit", "hotkey cmd+n", #"type "echo hi > /tmp/a.txt""#])
        #expect(literal.steps.last?.hasPrefix(#"type "echo hi > "#) == true)
        for row in [#"type "order,amount,1234""#, computed] {
            let steps = SelfLearningStore.distillPlaybookTemplate(goal: warm,
                steps: ["hotkey cmd+n", "click #1", "hotkey cmd+a", row] + end).steps
            #expect(steps.prefix(3) == ["hotkey cmd+n", computed, "hotkey cmd+s"])
            #expect(steps.last == end.last)
        }
    }

    @Test func saveCompactionPreservesFieldTargeting() {
        let start = ["hotkey cmd+n", body, "hotkey cmd+s", "hotkey cmd+shift+g"]
        let name = ["hotkey cmd+a", #"type "tip.txt" + Enter"#]
        for (beforeFolder, beforeName) in [([], []), (["click #4"], ["hotkey tab"]),
                                           (["hotkey tab"], [#"click @"Save As""#]),
                                           (["click (201, 88)"], ["hotkey tab", "hotkey tab"])] {
            let raw = start + beforeFolder + [#"type "/tmp" + Enter"#] + beforeName + name
            let expected = start + beforeFolder + [#"type "<output_dir>" + Enter"#] + beforeName + name
            #expect(SelfLearningStore.distillPlaybookTemplate(goal: cold, steps: raw).steps == expected)
        }
    }

    @Test func scrubbedRunFilenameStillProtectsCompleteSave() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json"))
        for (id, steps) in [("complete", coldSteps), ("partial", ["hotkey cmd+n", body])] {
            _ = store.recordSessionOutcome(goal: cold.replacing("tip.txt", with: "run-001.txt"),
                appBundleID: "com.apple.TextEdit", appName: "TextEdit", succeeded: true,
                steps: steps.map { $0.replacing("tip.txt", with: "run-001.txt") }, avgLatencyMs: 20, sourceSessionID: id)
            let book = try #require(store.load().playbooks.first)
            #expect(book.steps.last == #"type "<id>.txt" + Enter"#)
            #expect(book.sourceSessionID == "complete")
        }
    }

    @Test func saveMilestonesSurviveCap() {
        for (goal, raw) in [(cold, coldSteps), (warm, warmSteps)] {
            let recordedFolder = "/tmp/v2.7.25-013-l12-pair3/out"
            let (pattern, steps) = SelfLearningStore.distillPlaybookTemplate(
                goal: goal.replacing(folder, with: recordedFolder),
                steps: raw.map { $0.replacing(folder, with: recordedFolder) })
            #expect(pattern.contains("<output_file>"))
            #expect(steps.count <= 10)
            #expect(!steps.contains("hotkey cmd+opt+w"))
            #expect(steps.filter { $0 == "hotkey cmd+shift+g" }.count == 1)
            let required = ["hotkey cmd+n", "hotkey cmd+shift+t", body, "hotkey cmd+s", "hotkey cmd+shift+g",
                            #"type "<output_dir>" + Enter"#, "hotkey cmd+a"]
            var remaining = steps[...]
            for step in required {
                guard let index = remaining.firstIndex(of: step) else {
                    Issue.record("Missing \(step) in \(steps)")
                    break
                }
                remaining = remaining.suffix(from: index + 1)
            }
            #expect(remaining.contains(#"type "tip.txt" + Enter"#)
                || remaining.suffix(2) == [#"type "tip.txt""#, "click #12"])
        }
    }

    @Test func incompleteSuccessPreservesCompleteSave() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json"))
        func record(_ goal: String, _ steps: [String], _ id: String) {
            _ = store.recordSessionOutcome(goal: goal, appBundleID: "com.apple.TextEdit", appName: "TextEdit",
                succeeded: true, steps: steps, avgLatencyMs: 20, sourceSessionID: id)
        }
        record(cold, coldSteps, "complete")
        let original = try #require(store.load().playbooks.first)
        // The step stays in its place; the document's text is not learned, in the steps or anywhere else.
        let typed = try #require(original.steps.firstIndex(of: #"type "<text for this task>""#))
        #expect(typed < (original.steps.firstIndex(of: "hotkey cmd+s") ?? 0))
        #expect(!(try String(contentsOf: dir.appendingPathComponent("memory.json"), encoding: .utf8)).contains("ledger"))
        record(warm, warmSteps.filter { $0 != body }, "no-body")
        record(warm, Array(warmSteps.prefix(20)), "no-save-sheet")
        record(warm, Array(warmSteps.prefix(32)), "no-submit")
        let books = store.load().playbooks
        #expect(books.count == 1)
        #expect(books.first?.steps == original.steps)
        #expect(books.first?.sourceSessionID == "complete")
        #expect(books.first?.successCount == 4)
        for click in ["click #12", "click #42", #"click "Cancel""#] {
            record(warm, warmSteps.map { $0 == "click #12" ? click : $0 }, "unresolved")
            #expect(store.load().playbooks.first?.sourceSessionID == "complete")
        }
        for submit in [#"click "Save""#, #"click @"Save""#, "hotkey enter", "hotkey return"] {
            record(warm, warmSteps.map { $0 == "click #12" ? submit : $0 }, submit)
            #expect(store.load().playbooks.first?.sourceSessionID == submit)
        }
    }

    @Test func goToFolderRequiresTheExactOutputDirectory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json"))
        func record(_ destination: String, _ id: String) {
            let steps = ["hotkey cmd+n", body, "hotkey cmd+s", "hotkey cmd+shift+g",
                         "type \"\(destination)\" + Enter", #"type "tip.txt" + Enter"#]
            _ = store.recordSessionOutcome(goal: warm, appBundleID: "com.apple.TextEdit", appName: "TextEdit",
                succeeded: true, steps: steps, avgLatencyMs: 20, sourceSessionID: id)
        }
        record(folder, "original")
        for destination in ["/tmp/other.txt", path, "<output_file>", "<output_file_2>", "/tmp/other"] {
            record(destination, "wrong-destination")
            let saved = try #require(store.load().playbooks.first)
            #expect(saved.sourceSessionID == "original")
            #expect(saved.steps.contains(#"type "<output_dir>" + Enter"#))
        }
        record(folder, "valid-update")
        #expect(store.load().playbooks.first?.sourceSessionID == "valid-update")
    }

    @Test func completeSaveProtectionRequiresBothGoalAndAppScope() throws {
        let editor = "com.apple.TextEdit"
        let multi = [editor, "com.apple.Notes"]
        for (oldIDs, newIDs, oldGoal) in [(multi, multi, cold), ([editor], multi, cold),
                                         ([editor], [editor], cold + " Read the input first.")] {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: dir) }
            let store = SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json"))
            let complete = SelfLearningStore.distillPlaybookTemplate(goal: cold, steps: coldSteps).steps
            _ = store.recordSessionOutcome(goal: oldGoal, appBundleID: editor, appName: "TextEdit", succeeded: true,
                steps: complete, avgLatencyMs: 20, appBundleIDs: oldIDs, sourceSessionID: "original")
            _ = store.recordSessionOutcome(goal: oldGoal, appBundleID: editor, appName: "TextEdit", succeeded: true,
                steps: ["hotkey cmd+n", body], avgLatencyMs: 10, appBundleIDs: newIDs, sourceSessionID: "updated")
            let books = store.load().playbooks
            #expect(books.count == 1)
            #expect(books.first?.sourceSessionID == "updated")
        }
    }

    @Test func creationScopeExcludesOtherWork() {
        #expect(AgentSession.isOutputOnlyTextEditCreation(cold))
        #expect(AgentSession.isOutputOnlyTextEditCreation(warm))
        for goal in [warm + " Read /tmp/source.txt first.", warm + " Also save /tmp/another.txt.",
                     warm + " Create a draft email.", warm + " Edit the existing document.",
                     warm + " Read the selected file first.", warm.replacing("Using TextEdit", with: "Without TextEdit"),
                     warm.replacing("Using TextEdit", with: "Mention TextEdit"),
                     warm.replacing("make a new", with: "do not make a new"),
                     warm.replacing("TextEdit", with: "Notes"), warm.replacing("tip.txt", with: "tip.rtf")] {
            #expect(!AgentSession.isOutputOnlyTextEditCreation(goal))
        }
    }

    @Test func onlyImmediateVerifiedSheetsSkipShortPlannerWaits() {
        let save = DesktopAction.hotkey(keys: ["cmd", "s"])
        let go = DesktopAction.hotkey(keys: ["cmd", "shift", "g"])
        func skip(_ previous: DesktopAction?, _ label: String, seconds: Double = 0.8,
                  bundle: String = "com.apple.TextEdit", goal: String? = nil, settling: Bool = false,
                  role: String = "AXTextField", button: String = "Save", controlRole: String = "AXButton") -> Bool {
            let context = WindowContextSnapshot(frontmostBundleID: bundle, focusedRole: role, focusedElementLabel: label)
            let element = UIElementSummary(elementID: 1, role: controlRole, title: button, frameX: 0,
                frameY: 0, frameWidth: 10, frameHeight: 10, normalizedCenterX: 5, normalizedCenterY: 5)
            return AgentSession.shouldSkipTextEditWait(seconds: seconds, after: previous,
                eligible: AgentSession.canOptimizeTextEditWaits(goal ?? warm), needsPostDialogSettle: settling) {
                AccessibilitySnapshot(windowContext: context, elements: button.isEmpty ? [] : [element])
            }
        }
        #expect(skip(save, "Save As: text field", seconds: 1))
        #expect(skip(go, "Go to the folder:"))
        #expect(skip(go, "Go to Folder:", button: "Save As"))
        #expect(skip(go, "Go to Folder:", button: "Save As:", controlRole: "AXTextField"))
        #expect(!skip(go, "Go to Folder:", button: "Save", controlRole: "AXStaticText"))
        #expect(!skip(go, "Go to the folder:", button: ""))
        #expect(!skip(go, "Go to the folder:", button: "Cancel"))
        #expect(!skip(go, "Go to the folder:", button: "Go"))
        #expect(!skip(nil, "Save As"))
        #expect(!skip(save, ""))
        #expect(!skip(save, "Save As", role: "AXTextArea"))
        #expect(!skip(save, "Save As", button: "Open"))
        #expect(!skip(go, "Go to the folder:", button: "New Document"))
        #expect(!skip(go, "Save As"))
        #expect(!skip(save, "Go to the folder:"))
        #expect(!skip(save, "Save As", seconds: 1.01))
        #expect(!skip(save, "Save As", button: "Convert"))
        #expect(!skip(save, "Save As", settling: true))
        #expect(!skip(save, "Save As", bundle: "com.apple.mail"))
        #expect(!skip(save, "Save As", goal: warm + " Wait 0.8s after saving."))
        #expect(!skip(go, "Go to Folder", goal: warm + " Pause briefly."))
        #expect(!skip(save, "Save As", goal: warm + " Attach to a Mail draft."))
        for keys in [["cmd", "n"], ["cmd", "shift", "t"], ["enter"], ["cmd", "shift", "s"]] {
            #expect(!skip(.hotkey(keys: keys), "Save As"))
        }
    }
}
