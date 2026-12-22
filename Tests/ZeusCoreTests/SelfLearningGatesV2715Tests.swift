import Foundation
import Testing
import ZeusCore

struct SelfLearningGatesV2715Tests {
    private let app = "com.example.Editor"

    private func withStore(_ body: (SelfLearningStore, URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("memory.json")
        try body(SelfLearningStore(memoryURL: url), url)
    }

    @Test func newestFiveWinEvenWithinOneSecond() throws {
        try withStore { store, _ in
            let rules = (1...6).map { "Save to folder \($0)." }
            for rule in rules { try store.teachLesson(rule, appBundleID: app) }
            var memory = store.load()
            try #require(memory.lessons.count == rules.count)
            for index in memory.lessons.indices {
                memory.lessons[index].createdAtISO8601 = "2026-01-01T00:00:00Z"
            }
            try store.save(memory)
            let tied = store.retrieveGuidance(goal: "", appBundleID: app)
            #expect(tied.lessons.map(\.rule) == Array(rules.reversed().prefix(5)))

            memory.lessons[0].createdAtISO8601 = "2026-01-01T00:00:01Z"
            try store.save(memory)
            let newer = store.retrieveGuidance(goal: "", appBundleID: app)
            #expect(newer.lessons.first?.rule == rules[0])
        }
    }

    @Test func pruningRetainsTheNewestOfTiedLessons() throws {
        try withStore { store, _ in
            let lessons = (0..<SelfLearningStore.maxLessons).map {
                LearnedLesson(rule: "Rule \($0)", source: "recovery", createdAtISO8601: "2026-01-01T00:00:00Z")
            }
            try store.save(SelfLearningMemory(lessons: lessons))
            let taught = try store.teachLesson("Keep the latest correction.")
            let retained = store.load().lessons
            #expect(retained.count == SelfLearningStore.maxLessons)
            #expect(retained.contains(taught))
            #expect(!retained.contains(lessons[0]))
        }
    }

    @Test func reteachingRefreshesOnlyTheMatchingScope() throws {
        try withStore { store, _ in
            let original = LearnedLesson(appBundleID: app, rule: "Save as CSV.", source: "user",
                                         confidence: 0.95, createdAtISO8601: "2000-01-01T00:00:00Z")
            try store.save(SelfLearningMemory(lessons: [original]))
            let other = try store.teachLesson("Save as PDF.", appBundleID: app)
            let refreshed = try store.teachLesson("  SAVE AS CSV.  ", appBundleID: app.lowercased())
            #expect(refreshed.createdAtISO8601 > original.createdAtISO8601)
            #expect(store.load().lessons == [other, refreshed])
            let global = try store.teachLesson("Save as CSV.")
            let guidance = store.retrieveGuidance(goal: "", appBundleID: app)
            #expect(guidance.lessons == [refreshed, other, global])
        }
    }

    @Test func repeatedSessionLessonsRefreshProvenanceWithinScope() throws {
        try withStore { store, _ in
            for (bundle, session) in [(app, "old"), ("com.example.Other", "other"), (app.lowercased(), "new")] {
                store.recordSessionOutcome(
                    goal: "Save invoices", appBundleID: bundle, appName: "Editor", succeeded: true,
                    steps: ["hotkey cmd+s"], avgLatencyMs: 1, steeringDirectives: ["Always save invoices as CSV."],
                    recoveredFromStuckLoop: true, sourceSessionID: session
                )
            }
            let lessons = store.load().lessons
            #expect(lessons.compactMap(\.sourceSessionID) == ["other", "other", "new", "new"])
            #expect(lessons.map(\.source) == ["steering", "recovery", "steering", "recovery"])
        }
    }

    @Test func redactsCredentialsWithoutChangingProse() {
        let suffix = "0123456789ABCDEF"
        let prefixes = ["AKIA", "ASIA", "ghp_", "github_pat_", "xoxb-", "hf_", "gsk_", "sk-ant-",
                        "sk-proj-", "sk-or-v1-", "xai-", "xai_", "AIza"]
        let credentials = prefixes.map { $0 + suffix } + [
            "access_token=sample", "ACCESS-TOKEN: short", "bEaReR abc._-~+/==", String(repeating: "A", count: 36),
            "DB_PASSWORD=samplePass42", "MY_API_KEY=secret123", "AWS_SECRET_ACCESS_KEY=secret456",
            #"password="a&b""#, "token='x&y'"
        ]
        for credential in credentials {
            #expect(SelfLearningStore.redactSecrets(credential) == "[REDACTED]")
        }
        let prose = "Use internationalization for the alphabet. Keep asiaabcdefghijklmnop unchanged."
        #expect(SelfLearningStore.redactSecrets(prose) == prose)
        #expect(SelfLearningStore.redactSecrets("access_token=test&view=list") == "[REDACTED]&view=list")
        #expect(SelfLearningStore.redactSecrets(#"foo=1 DB_PASSWORD="a&b" bar=2"#) == "foo=1 [REDACTED] bar=2")
    }

    @Test func taughtRulesAreRedactedBeforeReturningAndSaving() throws {
        try withStore { store, url in
            let key = "AKIA" + "0123456789ABCDEF"
            let lesson = try store.teachLesson("Avoid \(key)")
            #expect(lesson.rule == "Avoid [REDACTED]")
            let saved = try String(contentsOf: url, encoding: .utf8)
            #expect(!saved.contains(key))
            let prompt = store.retrieveGuidance(goal: "", appBundleID: app).formattedPromptSection()
            #expect(prompt.contains("Avoid [REDACTED]"))
            #expect(!prompt.contains(key))
        }
    }

    @Test func legacyMemoryIsRedactedBeforeUse() throws {
        try withStore { store, url in
            let key = "github_pat_" + "0123456789ABCDEF"
            let goal = "Archive invoices"
            let sample = String(repeating: "Archive ", count: 32)
            let book = LearnedPlaybook(
                appBundleID: app, appName: "Editor", goalPattern: "\(goal) \(key)",
                keywords: SelfLearningStore.canonicalTokens(goal).sorted(), steps: ["Paste \(key)"],
                sampleGoal: sample + key
            )
            let lesson = LearnedLesson(rule: "Avoid \(key)", source: "user")
            let raw = SelfLearningMemory(playbooks: [book], lessons: [lesson])
            try JSONEncoder().encode(raw).write(to: url)

            let memory = store.load()
            #expect(memory.lessons.first?.rule == "Avoid [REDACTED]")
            let loaded = try #require(memory.playbooks.first)
            #expect(loaded.goalPattern == "\(goal) [REDACTED]")
            #expect(loaded.steps == ["Paste [REDACTED]"])
            #expect(loaded.sampleGoal == sample + "[REDACTED]")
            let prompt = store.retrieveGuidance(goal: goal, appBundleID: app).formattedPromptSection()
            #expect(prompt.contains("Avoid [REDACTED]"))
            #expect(prompt.contains("Paste [REDACTED]"))
            #expect(!prompt.contains(key))
        }
    }
}
