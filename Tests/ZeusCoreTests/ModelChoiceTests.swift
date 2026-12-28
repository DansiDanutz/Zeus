import Foundation
import Testing
@testable import ZeusBrain
@testable import ZeusCore

@Suite("Zeus chooses the model for each task")
struct ModelChoiceTests {
    private static let sonnet = ModelFallbackTarget(id: "s", provider: .claudeCodeCLI, model: "sonnet")
    private static let paid = ModelFallbackTarget(id: "p", provider: .openai, model: "gpt-6.1-terra")
    private static let free = ModelFallbackTarget(id: "f", provider: .freellmapi, model: "auto:free-first")
    private static let local = ModelFallbackTarget(id: "l", provider: .ollama, model: "qwen3-vl:8b-instruct")

    private func config(_ chain: [ModelFallbackTarget] = [paid, free, local, sonnet]) -> ZeusConfig {
        var config = ZeusConfig()
        config.provider = .deepseek
        config.model = "deepseek-flash"
        config.fallbackChain = chain
        return config
    }

    private func results(_ type: TaskType, _ provider: ProviderKind, _ model: String, wins: Int = 0, losses: Int = 0,
                         seconds: Double = 60, daysAgo: Double = 0) -> [ModelResult] {
        (0..<(wins + losses)).map { index in
            ModelResult(type: type, provider: provider, model: model, succeeded: index < wins, seconds: seconds,
                        date: Date().addingTimeInterval(-daysAgo * 86_400))
        }
    }

    private func choose(_ goal: String, _ config: ZeusConfig, _ results: [ModelResult] = [], canUse: Bool = true) -> ZeusConfig {
        ModelChooser.choose(goal: goal, config: config, results: results, canUse: { _ in canUse }).config
    }

    @Test("The type of a task comes from its words", arguments: [
        ("Open T3 Code and fix the failing tests in the repo", TaskType.coding),
        ("Write a Python script that renames my files", .coding),
        ("Cut the intro in DaVinci Resolve and export the video", .media),
        ("Edit the video and add captions", .media),
        ("Reply to the last email from the bank", .messages),
        ("Put the totals into the spreadsheet", .documents),
        ("Book a table for 4 at 19:00 on opentable.com", .web),
        ("Find a discount code for these shoes and buy them online", .web),
        ("Play a video on YouTube", .web),
        ("Turn on dark mode", .desktop),
    ])
    func taskType(goal: String, type: TaskType) { #expect(TaskType.of(goal) == type) }

    @Test("Everyday tasks start with the person's model, and coding with the strongest subscription")
    func typeOfTask() {
        #expect(choose("Turn on dark mode", config()).model == "deepseek-flash")
        let coding = choose("Fix the failing tests in the repo", config())
        #expect(coding.provider == .claudeCodeCLI)
        #expect(coding.model == "sonnet")
    }

    @Test("The person's own model is the first backup of the chosen one, at the address entered for it")
    func backup() {
        var mine = config()
        mine.customBaseURL = "https://models.example.com/v1"
        let chosen = choose("Fix the failing tests in the repo", mine)
        #expect(chosen.fallbackChain.first?.provider == .deepseek)
        #expect(chosen.fallbackChain.first?.model == "deepseek-flash")
        #expect(!chosen.fallbackChain.contains { $0.model == "sonnet" })
        #expect(chosen.fallbackChain.count == mine.fallbackChain.count)
        #expect(chosen.resolvedBaseURL(for: .deepseek) == "https://models.example.com/v1")
        #expect(chosen.customBaseURL.isEmpty)
    }

    @Test("A model that keeps failing at one type loses only that type")
    func failures() {
        let bad = results(.web, .deepseek, "deepseek-flash", losses: 4)
        #expect(choose("Book a table on opentable.com", config(), bad).model == "sonnet")
        #expect(choose("Turn on dark mode", config(), bad).model == "deepseek-flash")
    }

    @Test("What worked before beats the expectation, and one bad day does not count for ever")
    func experience() {
        let good = results(.coding, .deepseek, "deepseek-flash", wins: 8) + results(.coding, .claudeCodeCLI, "sonnet", wins: 1, losses: 3)
        #expect(choose("Fix the failing tests in the repo", config(), good).model == "deepseek-flash")
        let old = results(.web, .deepseek, "deepseek-flash", losses: 4, daysAgo: 90)
        #expect(choose("Book a table on opentable.com", config(), old).model == "deepseek-flash")
    }

    @Test("Of two that both work, the faster one")
    func speed() {
        let both = results(.web, .deepseek, "deepseek-flash", wins: 12, seconds: 200) + results(.web, .claudeCodeCLI, "sonnet", wins: 12, seconds: 40)
        #expect(choose("Book a table on opentable.com", config(), both).model == "sonnet")
    }

    @Test("Never a paid service the person did not choose first, however good it was")
    func noNewCosts() {
        let paidWins = results(.web, .openai, "gpt-6.1-terra", wins: 20) + results(.web, .deepseek, "deepseek-flash", losses: 6)
        #expect(choose("Book a table on opentable.com", config([Self.paid]), paidWins).provider == .deepseek)
    }

    @Test("A free service is only first when it has already done such a task")
    func freeNeedsProof() {
        let bad = results(.web, .deepseek, "deepseek-flash", losses: 6)
        #expect(choose("Book a table on opentable.com", config([Self.free]), bad).provider == .deepseek)
        let proven = bad + results(.web, .freellmapi, "auto:free-first", wins: 3)
        #expect(choose("Book a table on opentable.com", config([Self.free]), proven).provider == .freellmapi)
    }

    @Test("A setup that stays on this Mac stays there")
    func staysLocal() {
        var mine = config()
        mine.provider = .ollama
        mine.model = "qwen3:8b"
        let bad = results(.coding, .ollama, "qwen3:8b", losses: 9)
        #expect(choose("Fix the failing tests in the repo", mine, bad).provider == .ollama)
    }

    @Test("Switched off, without backups, or not installed: the person's model")
    func untouched() {
        let goal = "Fix the failing tests in the repo"
        var off = config()
        off.autoChooseModel = false
        #expect(choose(goal, off) == off)
        var alone = config()
        alone.autoFallbackEnabled = false
        #expect(choose(goal, alone) == alone)
        #expect(choose(goal, config(), canUse: false) == config())
        var disabled = Self.sonnet
        disabled.enabled = false
        #expect(choose(goal, config([disabled])).model == "deepseek-flash")
    }

    @Test("Settings saved by an earlier version let Zeus choose")
    func earlierSettings() throws {
        var saved = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(config())) as? [String: Any])
        saved["autoChooseModel"] = nil
        let read = try JSONDecoder().decode(ZeusConfig.self, from: JSONSerialization.data(withJSONObject: saved))
        #expect(read.autoChooseModel)
    }

    @Test("Results survive a restart, are private, skip damaged lines and never hold the task's words")
    func store() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("results-\(UUID().uuidString)/model-results.jsonl")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try ModelResultStore(url: url).add(results(.web, .deepseek, "deepseek-flash", wins: 1))
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{damaged\n".utf8))
        try handle.close()
        try ModelResultStore(url: url).add(results(.coding, .claudeCodeCLI, "sonnet", losses: 1))
        let read = ModelResultStore(url: url).all()
        #expect(read.map(\.type) == [.web, .coding])
        #expect(read.map(\.succeeded) == [true, false])
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test("The model that finished the task gets the credit, and the one that was replaced does not")
    func credit() {
        let mine = config()
        func verdicts(_ switchedTo: String?, _ succeeded: Bool) -> [String] {
            ModelChooser.results(goal: "Book a table on opentable.com", config: mine, switchedTo: switchedTo, succeeded: succeeded, seconds: 5)
                .map { "\($0.model) \($0.succeeded)" }
        }
        #expect(verdicts(nil, true) == ["deepseek-flash true"])
        #expect(verdicts("sonnet", true) == ["deepseek-flash false", "sonnet true"])
        #expect(verdicts("Claude (Claude Code CLI) · sonnet", true) == ["deepseek-flash false", "sonnet true"])
        #expect(verdicts("deepseek-flash", true) == ["deepseek-flash true"])
        #expect(verdicts("sonnet", false) == ["deepseek-flash false", "sonnet false"])
        #expect(verdicts("Something else", true) == ["deepseek-flash false"])
    }

    private func remembered(_ calls: [ScriptedCall], _ change: (inout ScriptedRun) -> Void = { _ in }) async throws -> [ModelResult] {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("results-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        var script = ScriptedRun(goal: "What does the window on opentable.com show?")
        script.modelResults = ModelResultStore(url: url)
        change(&script)
        _ = try await script.start(calls)
        return ModelResultStore(url: url).all()
    }

    @Test("A finished task is remembered for its model")
    func remembersSuccess() async throws {
        let found = try await remembered([.wait, .done("It shows a list of restaurants.")])
        #expect(found.map(\.succeeded) == [true])
        #expect(found.first?.type == .web)
        #expect(found.first?.model == ZeusConfig().model)
    }

    @Test("Running out of steps counts against the model, a preview and a guide count for nothing")
    func remembersFailure() async throws {
        let failed = try await remembered([.wait], { $0.maxSteps = 2 })
        #expect(failed.map(\.succeeded) == [false])
        let preview = try await remembered([.done("Shown.")], { $0.reviewMode = .dryRun })
        #expect(preview.isEmpty)
        let guide = try await remembered([.done("Shown.")], { $0.interactionMode = .guide })
        #expect(guide.isEmpty)
    }
}
