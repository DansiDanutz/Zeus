import Foundation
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
            prompt: "Compile the weekly report.",
            mode: .act,
            reviewMode: .safe
        )
        #expect(SavedWorkflowMatcher.match(goal: "Don't run Weekly report", in: SavedWorkflow.defaults + [weekly]) == nil)

        let tied = [
            SavedWorkflow(id: "a", name: "Audit invoice folder", prompt: "Inspect the invoice folder and summarize totals.", mode: .guide, reviewMode: .dryRun),
            SavedWorkflow(id: "b", name: "Audit invoice folder", prompt: "Inspect the invoice folder and summarize totals.", mode: .guide, reviewMode: .dryRun),
        ]
        #expect(SavedWorkflowMatcher.match(goal: "Inspect the invoice folder and summarize totals please", in: tied) == nil)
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
}
