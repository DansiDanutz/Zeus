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
        #expect(original.steps.contains(body))
        record(warm, warmSteps.filter { $0 != body }, "no-body")
        record(warm, Array(warmSteps.prefix(20)), "no-save-sheet")
        record(warm, Array(warmSteps.prefix(32)), "no-submit")
        let books = store.load().playbooks
        #expect(books.count == 1)
        #expect(books.first?.steps == original.steps)
        #expect(books.first?.sourceSessionID == "complete")
        #expect(books.first?.successCount == 4)
        record(warm, warmSteps, "complete-warm")
        #expect(store.load().playbooks.first?.sourceSessionID == "complete-warm")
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
                  role: String = "AXTextField", button: String = "Save") -> Bool {
            let context = WindowContextSnapshot(frontmostBundleID: bundle, focusedRole: role, focusedElementLabel: label)
            let element = UIElementSummary(elementID: 1, role: "AXButton", title: button, frameX: 0,
                frameY: 0, frameWidth: 10, frameHeight: 10, normalizedCenterX: 5, normalizedCenterY: 5)
            return AgentSession.shouldSkipTextEditWait(seconds: seconds, after: previous,
                eligible: AgentSession.canOptimizeTextEditWaits(goal ?? warm), needsPostDialogSettle: settling) {
                AccessibilitySnapshot(windowContext: context, elements: [element])
            }
        }
        #expect(skip(save, "Save As: text field", seconds: 1))
        #expect(skip(go, "Go to the folder:"))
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
