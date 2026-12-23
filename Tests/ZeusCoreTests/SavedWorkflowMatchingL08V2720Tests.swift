import Foundation
import SQLite3
import Testing
@testable import ZeusBrain
import ZeusCore
import ZeusDesktop
@testable import ZeusUI

@MainActor
struct SavedWorkflowMatchingL08V2720Tests {
    private let l08Prompt = "Can you walk me through the main parts of this window and what I can do here, the way you learned to explain screens?"

    @Test func l08ExactParaphraseMatchesExplainThisScreenWithGuideDryRun() throws {
        let match = try #require(SavedWorkflowMatcher.match(goal: l08Prompt, in: SavedWorkflow.defaults))
        #expect(match.workflow.id == "guide-explain-screen")
        #expect(match.workflow.name == "Explain this screen")
        #expect(!match.isExplicitNameMatch)
        #expect(match.score >= 0.65)
        #expect(SavedWorkflowMatcher.effectiveGoal(for: match.workflow, userGoal: l08Prompt) == match.workflow.prompt)

        let effectiveMode = SavedWorkflowMatcher.resolvedMode(current: .act, workflow: match.workflow, isExplicitTrigger: false)
        let effectiveReview = SavedWorkflowMatcher.resolvedReviewMode(
            current: .never,
            workflow: match.workflow,
            effectiveMode: effectiveMode,
            isExplicitTrigger: false
        )
        #expect(effectiveMode == .guide)
        #expect(effectiveReview == .dryRun)
    }

    @Test func paraphrasesAndExplicitInvocationsMatchDefaultAndCustomWorkflows() throws {
        let explain = try #require(SavedWorkflowMatcher.match(goal: "Walk me through this window and explain the main sections", in: SavedWorkflow.defaults))
        #expect(explain.workflow.id == "guide-explain-screen")

        let settings = try #require(SavedWorkflowMatcher.match(goal: "Point out where the preferences button is", in: SavedWorkflow.defaults))
        #expect(settings.workflow.id == "guide-find-settings")

        let error = try #require(SavedWorkflowMatcher.match(goal: "Inspect the current window for errors and fix them", in: SavedWorkflow.defaults))
        #expect(error.workflow.id == "act-summarize-error")

        let weekly = SavedWorkflow(
            id: "weekly-report",
            name: "Weekly report",
            prompt: "Compile the weekly report.",
            mode: .act,
            reviewMode: .safe
        )
        let catalog = SavedWorkflow.defaults + [weekly]

        let explicit = try #require(SavedWorkflowMatcher.match(goal: "Please run Weekly report", in: catalog))
        #expect(explicit.workflow.id == "weekly-report")
        #expect(explicit.isExplicitNameMatch)
        #expect(SavedWorkflowMatcher.effectiveGoal(for: explicit.workflow, userGoal: "Please run Weekly report") == weekly.prompt)

        let parameterizedGoal = "Run Weekly report on /Users/davidai/oct.csv"
        let parameterized = try #require(SavedWorkflowMatcher.match(goal: parameterizedGoal, in: catalog))
        #expect(parameterized.workflow.id == "weekly-report")
        #expect(parameterized.isExplicitNameMatch)
        let effective = SavedWorkflowMatcher.effectiveGoal(for: parameterized.workflow, userGoal: parameterizedGoal)
        #expect(effective.contains(weekly.prompt))
        #expect(effective.contains("[USER REQUEST DETAILS]"))
        #expect(effective.contains("/Users/davidai/oct.csv"))
    }

    @Test func negativeCasesAndModeContradictionsDoNotMatch() {
        for goal in [
            "Open System Settings and turn off Dark Mode",
            "Click Settings",
            "Forget the Explain this screen workflow",
            "Delete the learned workflow about invoices",
            "List my saved workflows",
            "Open https://example.org in a new tab and tell me the page main heading",
            "Create /tmp/out/h12-answer.txt in TextEdit containing 10",
            "For this conversation, remember this duplicate rule: keep the earliest invoice.",
            "What is 7 + 5?",
            "Explain why 2 + 2 = 4",
            "Take a screenshot of this window",
            "Do not explain this screen",
            "What do I click to explain this screen?",
        ] {
            #expect(SavedWorkflowMatcher.match(goal: goal, in: SavedWorkflow.defaults) == nil, "Should not match: \(goal)")
        }

        let weekly = SavedWorkflow(
            id: "weekly-report",
            name: "Weekly report",
            prompt: "Compile the weekly report and email it to the team.",
            mode: .act,
            reviewMode: .never
        )
        let catalogWithWeekly = SavedWorkflow.defaults + [weekly]
        for negated in [
            "Don't run Weekly report",
            "Could you not run Weekly report",
            "I don't want you to run Weekly report",
            "I'd rather you didn't run Weekly report",
            "I need you not to run Weekly report",
            "Open Notes instead of running Weekly report",
            "Open Notes and don't run Weekly report",
            "Tell me why you shouldn't run Weekly report",
            "Skip running Weekly report",
            "Could you not walk me through this window?",
            "I don't want you to walk me through the main parts of this window",
        ] {
            #expect(SavedWorkflowMatcher.match(goal: negated, in: catalogWithWeekly) == nil, "Should reject negated goal: \(negated)")
        }

        let tied = [
            SavedWorkflow(id: "a", name: "Audit invoice folder", prompt: "Inspect the invoice folder and summarize totals.", mode: .guide, reviewMode: .dryRun),
            SavedWorkflow(id: "b", name: "Audit invoice folder", prompt: "Inspect the invoice folder and summarize totals.", mode: .guide, reviewMode: .dryRun),
        ]
        #expect(SavedWorkflowMatcher.match(goal: "Inspect the invoice folder and summarize totals please", in: tied) == nil)
    }

    @Test func effectiveGoalPreservesConstraintsDatesQuantitiesAndLanguageWhileKeepingPureParaphrasesClean() throws {
        let weeklyEmail = SavedWorkflow(
            id: "weekly-report",
            name: "Weekly report",
            prompt: "Compile the weekly report and email it to the team.",
            mode: .act,
            reviewMode: .safe
        )
        let catalog = SavedWorkflow.defaults + [weeklyEmail]

        let noEmailGoal = "Run Weekly report but do not email it"
        let noEmailMatch = try #require(SavedWorkflowMatcher.match(goal: noEmailGoal, in: catalog))
        #expect(noEmailMatch.workflow.id == "weekly-report")
        let noEmailEffective = SavedWorkflowMatcher.effectiveGoal(for: noEmailMatch.workflow, userGoal: noEmailGoal)
        #expect(noEmailEffective.contains("[USER REQUEST DETAILS]"))
        #expect(noEmailEffective.contains("do not email it"))

        let octoberSpanishGoal = "Run Weekly report for October in Spanish"
        let octoberSpanishMatch = try #require(SavedWorkflowMatcher.match(goal: octoberSpanishGoal, in: catalog))
        let octoberSpanishEffective = SavedWorkflowMatcher.effectiveGoal(for: octoberSpanishMatch.workflow, userGoal: octoberSpanishGoal)
        #expect(octoberSpanishEffective.contains("October"))
        #expect(octoberSpanishEffective.contains("Spanish"))

        let sevenDaysGoal = "Run Weekly report for the last 7 days"
        let sevenDaysMatch = try #require(SavedWorkflowMatcher.match(goal: sevenDaysGoal, in: catalog))
        let sevenDaysEffective = SavedWorkflowMatcher.effectiveGoal(for: sevenDaysMatch.workflow, userGoal: sevenDaysGoal)
        #expect(sevenDaysEffective.contains("7 days"))

        let threeBulletsGoal = "Explain this screen in 3 bullets"
        let threeBulletsMatch = try #require(SavedWorkflowMatcher.match(goal: threeBulletsGoal, in: catalog))
        #expect(threeBulletsMatch.workflow.id == "guide-explain-screen")
        let threeBulletsEffective = SavedWorkflowMatcher.effectiveGoal(for: threeBulletsMatch.workflow, userGoal: threeBulletsGoal)
        #expect(threeBulletsEffective.contains("3 bullets"))

        for (pureGoal, expectedID) in [
            (l08Prompt, "guide-explain-screen"),
            ("Walk me through this window and explain the main sections", "guide-explain-screen"),
            ("Inspect the current window for errors and fix them", "act-summarize-error"),
            ("Please run Weekly report", "weekly-report"),
        ] {
            let match = try #require(SavedWorkflowMatcher.match(goal: pureGoal, in: catalog), "Expected match for: \(pureGoal)")
            #expect(match.workflow.id == expectedID)
            #expect(SavedWorkflowMatcher.effectiveGoal(for: match.workflow, userGoal: pureGoal) == match.workflow.prompt, "Pure paraphrase should stay clean: \(pureGoal)")
        }
    }

    @Test func safetyClampingNeverAutoEscalatesViaNaturalLanguage() {
        let guideDryRun = SavedWorkflow(id: "g", name: "Guide", prompt: "Explain", mode: .guide, reviewMode: .dryRun)
        let actAlways = SavedWorkflow(id: "aa", name: "Act Always", prompt: "Do carefully", mode: .act, reviewMode: .always)
        let actSafe = SavedWorkflow(id: "as", name: "Act Safe", prompt: "Do safe", mode: .act, reviewMode: .safe)
        let actNever = SavedWorkflow(id: "an", name: "Act Never", prompt: "Do never", mode: .act, reviewMode: .never)

        #expect(SavedWorkflowMatcher.resolvedMode(current: .act, workflow: guideDryRun, isExplicitTrigger: false) == .guide)
        #expect(SavedWorkflowMatcher.resolvedReviewMode(current: .never, workflow: guideDryRun, effectiveMode: .guide, isExplicitTrigger: false) == .dryRun)
        #expect(SavedWorkflowMatcher.resolvedReviewMode(current: .never, workflow: actSafe, effectiveMode: .act, isExplicitTrigger: false) == .safe)
        #expect(SavedWorkflowMatcher.resolvedReviewMode(current: .safe, workflow: actAlways, effectiveMode: .act, isExplicitTrigger: false) == .always)
        #expect(SavedWorkflowMatcher.resolvedReviewMode(current: .always, workflow: actSafe, effectiveMode: .act, isExplicitTrigger: false) == .always)
        #expect(SavedWorkflowMatcher.resolvedReviewMode(current: .always, workflow: guideDryRun, effectiveMode: .guide, isExplicitTrigger: false) == .dryRun)

        #expect(SavedWorkflowMatcher.resolvedMode(current: .guide, workflow: actNever, isExplicitTrigger: false) == .guide)
        #expect(SavedWorkflowMatcher.resolvedReviewMode(current: .dryRun, workflow: actNever, effectiveMode: .guide, isExplicitTrigger: false) == .dryRun)
        #expect(SavedWorkflowMatcher.resolvedReviewMode(current: .safe, workflow: actNever, effectiveMode: .act, isExplicitTrigger: false) == .safe)

        #expect(SavedWorkflowMatcher.resolvedMode(current: .guide, workflow: actNever, isExplicitTrigger: true) == .act)
        #expect(SavedWorkflowMatcher.resolvedReviewMode(current: .dryRun, workflow: actNever, effectiveMode: .act, isExplicitTrigger: true) == .never)
    }

    @Test func sessionTranscriptRoundTripsWorkflowMetadataAndLegacyJSON() throws {
        let original = SessionTranscript(
            sessionID: "wf-1",
            goal: "Explain this screen",
            provider: .demo,
            model: "demo-scripted",
            interactionMode: .guide,
            reviewMode: .dryRun,
            matchedWorkflowID: "guide-explain-screen",
            matchedWorkflowName: "Explain this screen"
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(SessionTranscript.self, from: data)
        #expect(decoded.matchedWorkflowID == "guide-explain-screen")
        #expect(decoded.matchedWorkflowName == "Explain this screen")

        let legacyJSON = """
        {
          "sessionID": "legacy-1",
          "goal": "Old session",
          "provider": "demo",
          "model": "demo-scripted",
          "interactionMode": "act",
          "reviewMode": "safe",
          "startedAt": "2026-12-20T00:00:00Z",
          "outcome": "completed"
        }
        """
        let legacy = try JSONDecoder().decode(SessionTranscript.self, from: Data(legacyJSON.utf8))
        #expect(legacy.matchedWorkflowID == nil)
        #expect(legacy.matchedWorkflowName == nil)
    }

    @Test func appControllerNLWorkflowMatchAppliesModeReviewLogsAndBadgeWithoutClobberingConfig() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let controller = AppController(
            configStore: ConfigStore(configURL: dir.appendingPathComponent("config.json")),
            learningStore: SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json"))
        )
        controller.config.provider = .demo
        controller.config.interactionMode = .act
        controller.config.reviewMode = .never
        controller.config.voiceSpeakBackEnabled = false

        let resolved = controller.resolveSessionWorkflow(
            goal: l08Prompt,
            useFakeDemo: false,
            forcedMode: nil,
            forcedReview: nil,
            wasAnsweringClarification: false,
            matchedWorkflow: nil
        )
        let workflow = try #require(resolved.workflow)
        #expect(workflow.id == "guide-explain-screen")
        #expect(!resolved.isExplicit)

        let effectiveMode = SavedWorkflowMatcher.resolvedMode(
            current: controller.config.interactionMode,
            workflow: workflow,
            isExplicitTrigger: resolved.isExplicit
        )
        let effectiveReview = SavedWorkflowMatcher.resolvedReviewMode(
            current: controller.config.reviewMode,
            workflow: workflow,
            effectiveMode: effectiveMode,
            isExplicitTrigger: resolved.isExplicit
        )
        var runConfig = controller.config
        runConfig.interactionMode = effectiveMode
        runConfig.reviewMode = effectiveReview

        let session = AgentSession(
            goal: SavedWorkflowMatcher.effectiveGoal(for: workflow, userGoal: l08Prompt),
            config: runConfig,
            planner: DemoScriptedClient(),
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            matchedWorkflowID: workflow.id,
            matchedWorkflowName: workflow.name
        )
        controller.sessionWorkflowNames[ObjectIdentifier(session)] = workflow.name
        controller.activeWorkflowName = workflow.name
        controller.stepLogs.append("⚡ Workflow: \(workflow.name) [\(effectiveMode.rawValue)/\(effectiveReview.rawValue)]")

        controller.handle(event: .completed(summary: "Annotated sections."), from: session)

        #expect(controller.activeWorkflowName == "Explain this screen")
        #expect(controller.donePillMessage == "Done · Explain this screen")
        #expect(controller.stepLogs.contains { $0.contains("⚡ Workflow: Explain this screen [guide/dry-run]") })
        #expect(controller.stepLogs.contains { $0.contains("✓ Workflow \"Explain this screen\":") })
        #expect(controller.config.interactionMode == .act)
        #expect(controller.config.reviewMode == .never)

        controller.dismissLiveReply()
        #expect(controller.activeWorkflowName == nil)

        controller.activeWorkflowName = "Explain this screen"
        controller.clearConversation()
        #expect(controller.activeWorkflowName == nil)
    }

    @Test func codeRabbitReviewRegressionsV2720() throws {
        // Finding 1: SQLiteHistoryStore round-trips workflow metadata and migrates legacy DBs
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("history.sqlite")
        let store = try SQLiteHistoryStore(url: dbURL)
        let wfTranscript = SessionTranscript(
            sessionID: "sqlite-wf-1",
            goal: "Explain this screen",
            provider: .demo,
            model: "demo-scripted",
            interactionMode: .guide,
            reviewMode: .dryRun,
            matchedWorkflowID: "guide-explain-screen",
            matchedWorkflowName: "Explain this screen"
        )
        try store.upsert(wfTranscript)
        let fetched = try store.transcript(sessionID: "sqlite-wf-1")
        #expect(fetched.matchedWorkflowID == "guide-explain-screen")
        #expect(fetched.matchedWorkflowName == "Explain this screen")
        store.close()

        let legacyDBURL = dir.appendingPathComponent("legacy.sqlite")
        var rawDB: OpaquePointer?
        #expect(sqlite3_open(legacyDBURL.path, &rawDB) == SQLITE_OK)
        let createLegacySQL = """
        CREATE TABLE sessions (
            id TEXT PRIMARY KEY,
            goal TEXT NOT NULL,
            provider TEXT NOT NULL,
            model TEXT NOT NULL,
            interaction_mode TEXT NOT NULL,
            review_mode TEXT NOT NULL,
            started_at TEXT NOT NULL,
            ended_at TEXT,
            outcome TEXT NOT NULL,
            final_summary TEXT,
            step_count INTEGER NOT NULL DEFAULT 0,
            modified_at REAL NOT NULL
        );
        """
        #expect(sqlite3_exec(rawDB, createLegacySQL, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(rawDB)
        let migratedStore = try SQLiteHistoryStore(url: legacyDBURL)
        try migratedStore.upsert(wfTranscript)
        let migratedFetched = try migratedStore.transcript(sessionID: "sqlite-wf-1")
        #expect(migratedFetched.matchedWorkflowID == "guide-explain-screen")
        #expect(migratedFetched.matchedWorkflowName == "Explain this screen")
        migratedStore.close()

        // Finding 2: Wake prefix stripped before remember/negation exclusions
        let reportAssistant = SavedWorkflow(
            id: "report-assistant",
            name: "Report assistant",
            prompt: "Summarize report dates.",
            mode: .guide,
            reviewMode: .dryRun
        )
        #expect(SavedWorkflowMatcher.match(goal: "Zeus, remember report dates", in: [reportAssistant]) == nil)
        #expect(SavedWorkflowMatcher.match(goal: "Zeus, don't walk me through this window", in: SavedWorkflow.defaults) == nil)

        // Finding 3: Paraphrase mutating-verb guard applies to .act workflows too
        let monthlyReport = SavedWorkflow(
            id: "monthly-report",
            name: "Monthly report",
            prompt: "Save the monthly report as a draft",
            mode: .act,
            reviewMode: .safe
        )
        #expect(SavedWorkflowMatcher.match(goal: "Delete the monthly report draft", in: [monthlyReport]) == nil)

        // Finding 4: Duplicate explicit workflow names are rejected as ambiguous
        let dupA = SavedWorkflow(id: "dup-a", name: "Weekly report", prompt: "Compile report A.", mode: .act, reviewMode: .safe)
        let dupB = SavedWorkflow(id: "dup-b", name: "Weekly report", prompt: "Compile report B.", mode: .act, reviewMode: .safe)
        #expect(SavedWorkflowMatcher.match(goal: "Run Weekly report", in: [dupA, dupB]) == nil)

        // Finding 5: Case-sensitive literals preserved
        let typeYes = SavedWorkflow(id: "type-yes", name: "Confirm dialog", prompt: "Type \"YES\"", mode: .act, reviewMode: .safe)
        let lowerYesEffective = SavedWorkflowMatcher.effectiveGoal(for: typeYes, userGoal: "Type \"yes\"")
        #expect(lowerYesEffective.contains("[USER REQUEST DETAILS]"))
        #expect(lowerYesEffective.contains("Type \"yes\""))
        let typeYesSingle = SavedWorkflow(id: "type-yes-single", name: "Confirm dialog", prompt: "Type 'YES'", mode: .act, reviewMode: .safe)
        let lowerYesSingleEffective = SavedWorkflowMatcher.effectiveGoal(for: typeYesSingle, userGoal: "Type 'yes'")
        #expect(lowerYesSingleEffective.contains("[USER REQUEST DETAILS]"))
        #expect(lowerYesSingleEffective.contains("Type 'yes'"))
        let openReport = SavedWorkflow(id: "open-report", name: "Open report", prompt: "Open /tmp/Report.csv", mode: .act, reviewMode: .safe)
        let lowerPathEffective = SavedWorkflowMatcher.effectiveGoal(for: openReport, userGoal: "Open /tmp/report.csv")
        #expect(lowerPathEffective.contains("[USER REQUEST DETAILS]"))
        #expect(lowerPathEffective.contains("/tmp/report.csv"))

        // Finding 6: Parameter roles / order preserved even when token sets match
        let colorSwap = SavedWorkflow(
            id: "color-replace",
            name: "Color replacement",
            prompt: "Replace \"red\" with \"blue\".",
            mode: .act,
            reviewMode: .safe
        )
        let reversedQuoted = SavedWorkflowMatcher.effectiveGoal(for: colorSwap, userGoal: "Replace \"blue\" with \"red\".")
        #expect(reversedQuoted.contains("[USER REQUEST DETAILS]"))
        #expect(reversedQuoted.contains("Replace \"blue\" with \"red\"."))
        let colorSwapBare = SavedWorkflow(
            id: "color-replace-bare",
            name: "Color swap",
            prompt: "Replace red with blue.",
            mode: .act,
            reviewMode: .safe
        )
        let reversedBare = SavedWorkflowMatcher.effectiveGoal(for: colorSwapBare, userGoal: "Replace blue with red.")
        #expect(reversedBare.contains("[USER REQUEST DETAILS]"))
        #expect(reversedBare.contains("Replace blue with red."))

        // Finding 7: clearConversation preserves running session workflow mappings
        let controller = AppController(
            configStore: ConfigStore(configURL: dir.appendingPathComponent("config.json")),
            learningStore: SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json"))
        )
        controller.config.provider = .demo
        controller.config.voiceSpeakBackEnabled = false
        let runningSession = AgentSession(
            goal: "Explain this screen",
            config: controller.config,
            planner: DemoScriptedClient(),
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            matchedWorkflowID: "guide-explain-screen",
            matchedWorkflowName: "Explain this screen"
        )
        controller.sessionWorkflowNames[ObjectIdentifier(runningSession)] = "Explain this screen"
        controller.activeWorkflowName = "Explain this screen"
        controller.isRunning = true
        controller.clearConversation()
        #expect(controller.sessionWorkflowNames[ObjectIdentifier(runningSession)] == "Explain this screen")
        controller.handle(event: .completed(summary: "Done explaining."), from: runningSession)
        #expect(controller.stepLogs.contains { $0.contains("✓ Workflow \"Explain this screen\":") })
        #expect(controller.donePillMessage == "Done · Explain this screen")

        // Finding 8: Starting a new workflow when a finished answer card is visible keeps the new activeWorkflowName
        controller.isRunning = false
        controller.showLiveReply("Previous answer", isQuestionAnswer: true, workflowName: "Explain this screen")
        #expect(controller.isShowingQuestionAnswerCard)
        controller.startSession(goal: "Point to Settings", useFakeDemo: true, matchedWorkflow: SavedWorkflow.defaults[1])
        #expect(controller.activeWorkflowName == "Point to Settings")
        controller.emergencyStop(endLiveSession: false)

        // Finding 9: Reply attribution stays separate from active-lane attribution
        let laneA = AgentSession(
            goal: "Explain this screen",
            config: controller.config,
            planner: DemoScriptedClient(),
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            matchedWorkflowID: "guide-explain-screen",
            matchedWorkflowName: "Explain this screen"
        )
        let laneB = AgentSession(
            goal: "Point to Settings",
            config: controller.config,
            planner: DemoScriptedClient(),
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            matchedWorkflowID: "guide-find-settings",
            matchedWorkflowName: "Point to Settings"
        )
        controller.sessionWorkflowNames[ObjectIdentifier(laneA)] = "Explain this screen"
        controller.sessionWorkflowNames[ObjectIdentifier(laneB)] = "Point to Settings"
        controller.showLiveReply("Answer from A", isQuestionAnswer: true, workflowName: controller.workflowName(for: laneA))
        controller.activeWorkflowName = controller.workflowName(for: laneB)
        #expect(controller.liveReplyWorkflowName == "Explain this screen")
        #expect(controller.activeWorkflowName == "Point to Settings")
    }
}
