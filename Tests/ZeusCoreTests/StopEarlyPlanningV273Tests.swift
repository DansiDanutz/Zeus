import Testing
import ZeusBrain

@Suite
struct StopEarlyPlanningV273Tests {
    @Test func missingInputStopsAfterOneCheck() {
        let prompt = PlannerPrompt.systemPrompt(interactionMode: .act)
        #expect(prompt.contains("Check a stated input path or file once with `ls` or `test -e`"))
        #expect(prompt.contains("If missing, never search other folders or apps"))
        #expect(prompt.contains("Immediately report it missing via `done`"))
        #expect(prompt.contains("`ask_user` if the user must choose an alternative"))
    }

    @Test func conflictingChoicesRequireOneQuestion() {
        let prompt = PlannerPrompt.systemPrompt(interactionMode: .act)
        #expect(prompt.contains("conflicting choices and the user said not to guess"))
        #expect(prompt.contains("skip Mail and unrelated folders"))
        #expect(prompt.contains("immediately call `ask_user`"))
        #expect(prompt.contains("one concise 1–2 sentence question listing only the concrete choices"))
        #expect(prompt.contains("no search-status narration"))
    }

    @Test func streamingActStopsEarlyAndKeepsMailGuidance() {
        let prompt = PlannerPrompt.streamingSystemPrompt(interactionMode: .act)
        #expect(prompt.contains("Missing input: check once, never search elsewhere, done/ask."))
        #expect(prompt.contains("Ambiguous: ask listing options."))
        #expect(prompt.contains("commands only"))
        #expect(prompt.contains("canvas draw 16"))
        #expect(prompt.contains("press cmd+shift+a"))
        #expect(prompt.contains("avoid osascript"))
        #expect(prompt.contains("verify attachment before done"))
        #expect(prompt.count < 1500)
    }

    @Test func guideOmitsActRules() {
        let streaming = PlannerPrompt.streamingSystemPrompt(interactionMode: .guide)
        #expect(streaming.count < 1500)
        for prompt in [PlannerPrompt.systemPrompt(interactionMode: .guide), streaming] {
            #expect(!prompt.contains("test -e"))
            #expect(!prompt.contains("never search other folders"))
            #expect(!prompt.contains("skip Mail and unrelated folders"))
            #expect(!prompt.contains("Missing input:"))
            #expect(!prompt.contains("Ambiguous:"))
            #expect(!prompt.contains("press cmd+shift+a"))
        }
    }
}
