import Testing
import ZeusBrain

@Suite
struct MailAttachmentGuidanceV271Tests {
    @Test func actVerifiesDraftAttachmentWithoutSending() {
        let prompt = PlannerPrompt.systemPrompt(interactionMode: .act)
        #expect(prompt.contains("Cmd+Shift+A"))
        #expect(prompt.contains("Choose File"))
        #expect(prompt.contains("open -a Mail"))
        #expect(prompt.contains("inside Terminal"))
        #expect(prompt.contains("osascript"))
        #expect(prompt.contains("verify the attachment chip or icon in the compose window before calling `done`"))
        #expect(prompt.contains("Never click Send for a draft-only request"))
    }

    @Test func streamingActKeepsAttachmentGuidanceCompact() {
        let prompt = PlannerPrompt.streamingSystemPrompt(interactionMode: .act)
        #expect(prompt.contains("press cmd+shift+a"))
        #expect(prompt.contains("avoid osascript"))
        #expect(prompt.contains("verify attachment before done"))
        #expect(!prompt.contains("open -a Mail"))
        #expect(prompt.count < 1500)
    }

    @Test func guideOmitsMailActions() {
        let streaming = PlannerPrompt.streamingSystemPrompt(interactionMode: .guide)
        #expect(streaming.count < 1500)
        for prompt in [PlannerPrompt.systemPrompt(interactionMode: .guide), streaming] {
            #expect(!prompt.contains("open -a Mail"))
            #expect(!prompt.lowercased().contains("cmd+shift+a"))
        }
    }
}
