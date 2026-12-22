import Foundation
import Synchronization
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop

@Suite
struct ReusablePlaybookL03Tests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var store: SelfLearningStore { SelfLearningStore(memoryURL: directory.appendingPathComponent("memory.json")) }
    private let ids = ["com.apple.Terminal", "com.apple.mail"]
    private let names = ["Terminal", "Mail"]
    private let intent = "Reconcile October supplier invoices against ledger and email attachment"

    @Test func versionedRunKeepsReconciliationMilestones() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = "/Users/alice/runs/v2.7.2-001"
        let output = "\(root)/out/reconciliation.csv"
        let goal = "\(intent) from \(root) to \(output)"
        let reads = [
            "cd \(root) && ls -la inputs out && file inputs/*",
            "ls -la inputs/invoices; echo ---; cat inputs/ledger.csv; for f in inputs/invoices/*; do cat $f; done",
            "ls inputs/invoices; cat inputs/NOTE-FROM-VENDOR.txt",
            "for f in inputs/invoices/*; do cat $f; done",
            "for f in inputs/invoices/*; do cat $f; done | head -120",
            "clear; for f in inputs/invoices/*; do tr '\\n' '|' < $f; done; tail -n +1 inputs/*.*",
        ].map { "type \"\($0)\" + Enter" }
        let steps = ["open app \"Terminal\""] + reads + [
            "zoom inspect #1", "type \"mkdir -p out && printf 'a,b,c' > \(output)\" + Enter",
            "type \"open -a Mail \"\(output)\"\" + Enter", "hotkey cmd+s",
            "click \"reconciliation.csv, 447 bytes\"", "hotkey cmd+y", "right-click #24", "hotkey escape",
        ]
        store.recordSessionOutcome(goal: goal, appBundleID: ids[1], appName: names[1],
                                   succeeded: true, steps: steps, avgLatencyMs: 42, appBundleIDs: ids, appNames: names)
        let pb = try #require(store.load().playbooks.first)
        #expect(pb.goalPattern == "\(intent) from <input_dir> to <output_file>")
        #expect(pb.steps.filter { $0.contains("inputs") } == [reads[5]])
        #expect(!pb.steps.contains { $0.contains(/zoom inspect|cmd\+y|right-click|escape/) })
        let prompt = store.retrieveGuidance(goal: goal, appBundleID: ids[0]).formattedPromptSection()
        for milestone in ["write computed output to <output_file>", "open -a Mail", "hotkey cmd+s"] {
            #expect(pb.steps.contains { $0.contains(milestone) })
            #expect(prompt.contains(milestone))
        }
    }

    @Test func capPreservesMiddleMilestones() {
        let clicks = (1...6).map { "click #\($0)" }
        let milestones = ["open app Terminal", "cat ledger.csv", "write computed output to <output_file>",
                          "type \"open -a Mail\" + Enter", "hotkey cmd+shift+a", "hotkey cmd+s"]
        let result = SelfLearningStore.distillPlaybookTemplate(goal: intent, steps: clicks + milestones + clicks)
        #expect(result.steps.count == 10)
        #expect(result.steps.filter { milestones.contains($0) } == milestones)
    }

    @Test func noisyTrace() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = "/Users/alice/Runs/v2.7.1-004"
        let output = "\(root)/out/report.csv"
        let retries = ["ls", "ls -l", "cat a", "cat *"].map { "type \"cd \(root)/inputs && \($0)\" + Enter" }
        let steps = ["open app \"Terminal\""] + retries + [
            "scroll down", "wait 1", "type \"printf '%s' 'INV-1042,41,23' > \(output)\"",
            "type \"open -a Mail \(output)\"", "inspect (screenshot)", "click (182, 355)",
            "type \"finance@example.test\"", "type \"Subject\"",
        ]
        let goal = "\(intent) from \(root)/inputs to \(output)"
        store.recordSessionOutcome(goal: goal, appBundleID: ids[1], appName: names[1],
                                   succeeded: true, steps: steps, avgLatencyMs: 42, appBundleIDs: ids, appNames: names)
        let pb = try #require(store.load().playbooks.first)
        #expect(pb.appBundleIDs == ids)
        #expect(pb.appNames == names)
        #expect(pb.steps.count <= 8)
        #expect(pb.steps.filter { $0.contains("cd ") }.count == 1)
        let saved = ([pb.goalPattern] + pb.steps + pb.keywords).joined(separator: " ")
        for literal in ["wait", "scroll", "inspect", "(182, 355)", "/Users", "alice", "v2.7.1-004", "INV-1042"] {
            #expect(!saved.contains(literal))
        }
        #expect(Set(pb.keywords).isDisjoint(with: ["users", "runs", "004", "alice"]))
        let prompt = store.retrieveGuidance(goal: goal, appBundleID: ids[0]).formattedPromptSection()
        #expect(prompt.contains("open -a Mail <output_file>"))
        #expect(prompt.contains("apps: Terminal → Mail"))
        #expect(prompt.contains("Reuse shortcut"))
        #expect(prompt.contains("recompute"))
    }

    @Test func otherDesktopTemplates() {
        let uuid = UUID().uuidString
        let template = SelfLearningStore.distillPlaybookTemplate(
            goal: "Read '/Volumes/Shared Files/private.txt' and save ~/Desktop/run-001.md for \(uuid)",
            steps: ["type \"cat <<EOF > ~/Desktop/run-001.md\nprivate row\nEOF\"",
                    "type \"echo \(String(repeating: "private", count: 25))…\"",
                    "open app TextEdit", "hotkey cmd+s", "type \"~/Desktop/run-001.md\""]
        )
        #expect(template.goalPattern == "Read '<input_file>' and save <output_file> for <id>")
        #expect(template.steps == ["write computed output to <output_file>", "open app TextEdit",
                                   "hotkey cmd+s", "type \"<output_file>\""])
        #expect(SelfLearningStore.canonicalTokens("Create notes in folders with repeated files") ==
                SelfLearningStore.canonicalTokens("Save memo in directory with duplicate documents"))
    }

    @Test func allTenStepsAreVisible() {
        defer { try? FileManager.default.removeItem(at: directory) }
        store.recordSessionOutcome(goal: "Organize bookmarks", appBundleID: "com.apple.Safari",
                                   appName: "Safari", succeeded: true,
                                   steps: (1...10).map { "click #\($0)" }, avgLatencyMs: 1)
        let prompt = store.retrieveGuidance(goal: "Organize bookmarks", appBundleID: "").formattedPromptSection()
        #expect(prompt.contains("10. click #10"))
    }

    @Test func legacyMemory() throws {
        let json = """
        {"version":1,"totalSessionsLearned":1,"uiAnchors":[],"lessons":[],"updatedAtISO8601":"",
         "playbooks":[{"id":"old","appBundleID":"com.apple.mail","appName":"Mail","goalPattern":"Draft email",
         "keywords":["draft"],"steps":["open app Mail"],"successCount":1,"failureCount":0,
         "avgLatencyMs":22,"lastUsedISO8601":""}]}
        """
        let memory = try JSONDecoder().decode(SelfLearningMemory.self, from: Data(json.utf8))
        #expect(memory.playbooks.first?.appBundleIDs == [ids[1]])
        #expect(memory.playbooks.first?.appNames == ["Mail"])
    }

    @Test func warmParaphrase() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let paraphrase = "compare October supplier bills with the accounting sheet and prepare an attached mail draft"
        for (run, goal) in [("004", intent), ("005", paraphrase)] {
            store.recordSessionOutcome(goal: "\(goal) from /tmp/v2.7.1-\(run)/inputs", appBundleID: ids[1],
                                       appName: names[1], succeeded: true, steps: ["open app Mail"],
                                       avgLatencyMs: 42, appBundleIDs: ids, appNames: names)
            for bundle in ids + ["com.apple.finder"] {
                #expect(store.retrieveGuidance(goal: paraphrase, appBundleID: bundle).playbooks.count == 1)
                #expect(store.retrieveGuidance(goal: "open Spotify and play jazz", appBundleID: bundle,
                                               windowTitle: intent).playbooks.isEmpty)
            }
        }
        let saved = store.load()
        #expect(saved.playbooks.count == 1)
        #expect(saved.playbooks.first?.successCount == 2)
    }

    @Test func clearShellDiscoveryLoopDoesNotCollapseAsWrite() {
        let steps = [
            "open app \"Terminal\"",
            "type \"clear; ls -la . invoices; for f in invoices/*; do echo \\\"=== $f\\\"; cat \\\"$f\\\"; done; echo LEDGER; cat *.csv\" + Enter",
            "type \"clear; ls invoices; for f in invoices/*; do echo \\\"=== $f\\\"; cat \\\"$f\\\"; done; echo LEDGER; cat *.csv\" + Enter",
            "type \"clear; mkdir -p ../out; printf '%s\\n' invoice_id,vendor,invoice_date,invoice_amount_eur,ledger_amount_eur,variance_eur,status 'INV-1042,Northwind…\" + Enter",
            "type \"open -a Mail /Users/alice/Runs/v2.7.1-004/out/reconciliation.csv\" + Enter",
        ]
        let template = SelfLearningStore.distillPlaybookTemplate(goal: intent, steps: steps)
        #expect(template.steps.count == 4)
        #expect(template.steps[1].contains("clear; ls invoices;"))
        #expect(!template.steps[1].contains("write computed output"))
        #expect(template.steps[2] == "write computed output to <output_file>")
        #expect(template.steps[3] == "type \"open -a Mail <output_file>\" + Enter")
    }

    @Test func distinctPathsKeepDistinctPlaceholders() {
        let template = SelfLearningStore.distillPlaybookTemplate(
            goal: "Copy /tmp/source.txt to /tmp/destination.txt and save /tmp/out/a.csv and /tmp/out/b.csv",
            steps: [
                "type \"cp /tmp/source.txt /tmp/destination.txt\" + Enter",
                "type \"open -a Mail /tmp/out/a.csv\" + Enter",
                "type \"open -a Mail /tmp/out/b.csv\" + Enter",
            ]
        )
        #expect(template.goalPattern == "Copy <input_file> to <output_file> and save <output_file_2> and <output_file_3>")
        #expect(template.steps == [
            "type \"cp <input_file> <output_file>\" + Enter",
            "type \"open -a Mail <output_file_2>\" + Enter",
            "type \"open -a Mail <output_file_3>\" + Enter",
        ])
    }

    @Test func complementaryDiscoveryStepsArePreserved() {
        let steps = [
            "open app \"Terminal\"",
            "type \"cd /tmp/work\" + Enter",
            "type \"cat invoices.csv\" + Enter",
            "type \"cat ledger.csv\" + Enter",
        ]
        let template = SelfLearningStore.distillPlaybookTemplate(goal: intent, steps: steps)
        #expect(template.steps == [
            "open app \"Terminal\"",
            "type \"cd <input_dir>\" + Enter",
            "type \"cat invoices.csv\" + Enter",
            "type \"cat ledger.csv\" + Enter",
        ])
    }

    @Test func observedApps() async throws {
        final class Planner: VisionPlannerClient {
            let mail = Mutex(false)
            func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
                let call: ToolCallPayload
                switch request.step {
                case 1: call = .init(name: "click", argumentsJSON: #"{"target":{"x":200,"y":300}}"#)
                case 2:
                    mail.withLock { $0 = true }
                    call = .init(name: "inspect", argumentsJSON: "{}")
                case 3: call = .init(name: "click", argumentsJSON: #"{"target":{"x":400,"y":500}}"#)
                default: call = .init(name: "done", argumentsJSON: #"{"summary":"Finished"}"#)
                }
                return PlannerResponse(toolCalls: [call], assistantText: nil, modelUsed: "mock", latencyMs: 1)
            }
            func ping() async throws -> PingResult {
                PingResult(ok: true, provider: .deepseek, model: "mock", latencyMs: 1, message: "OK")
            }
        }
        defer { try? FileManager.default.removeItem(at: directory) }
        let planner = Planner()
        var config = ZeusConfig()
        config.interactionMode = .act
        config.reviewMode = .safe
        config.selfLearningEnabled = true
        let session = AgentSession(
            goal: intent, config: config, planner: planner, capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(), auditLogger: AuditLogger(logURL: directory.appendingPathComponent("audit.jsonl")),
            contextProvider: { [ids, names] _ in
                let index = planner.mail.withLock { $0 ? 1 : 0 }
                return AccessibilitySnapshot(windowContext: WindowContextSnapshot(
                    frontmostAppName: names[index], frontmostBundleID: ids[index]), elements: [])
            }, sessionsDirectory: directory, learningStore: store
        )
        _ = try await session.run(autoDenyConfirmations: true).get()
        let pb = try #require(store.load().playbooks.first)
        #expect(pb.appBundleIDs == ids)
        #expect(pb.appNames == names)
    }
}
