import Testing
@testable import ZeusCore

@Suite("Keys go to their owner, workflows take details")
struct KeyOwnerAndWorkflowDetailTests {
    @Test(arguments: [("sk-ant-api03-x", ProviderKind.deepseek, "Anthropic"), (" sk-or-v1-x\n", .openai, "OpenRouter"),
                      ("sk-proj-x", .deepseek, "OpenAI"), ("AIzaSyx", .openrouter, "Gemini")])
    func aKeyOfAnotherServiceIsNotSaved(key: String, provider: ProviderKind, owner: String) {
        let message = APIKeyOwner.mismatch(key: key, provider: provider)
        #expect(message?.contains("from \(owner)") == true)
        #expect(message?.contains(key) == false)
    }

    @Test(arguments: [("sk-ant-api03-x", ProviderKind.anthropic), ("sk-1234", .deepseek), ("sk-1234", .openai), ("sk-ant-x", .custom), ("AIzax", .gemini)])
    func theRightOrAnUnknownKeyIsSaved(key: String, provider: ProviderKind) {
        #expect(APIKeyOwner.mismatch(key: key, provider: provider) == nil)
    }

    @Test(arguments: ["Run workflow Weekly report with October figures", "run my Weekly report workflow for ACME"])
    func aWorkflowGetsTheDetailsOfTheRequest(goal: String) {
        let workflow = SavedWorkflow(name: "Weekly report", prompt: "Open Numbers and summarise this week's sales.")
        let match = SavedWorkflowMatcher.match(goal: goal, in: [workflow])
        #expect(match?.workflow == workflow)
        let effective = SavedWorkflowMatcher.effectiveGoal(for: workflow, userGoal: goal)
        #expect(effective.hasPrefix(workflow.prompt))
        #expect(effective.contains(goal))
    }
}
