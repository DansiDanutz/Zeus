import Testing
@testable import ZeusCore
@testable import ZeusUI

@Suite("v3.0 AppController state machines")
struct AppControllerStateMachineV3Tests {
    @Suite("v3.0 voice session state machine")
    struct VoiceSession {
        @Test("starts idle with untouched generations")
        func startsIdle() {
            let machine = VoiceSessionStateMachine()

            #expect(machine.mode == .idle)
            #expect(!machine.isLiveVoiceActive)
            #expect(!machine.isFishTalkActive)
            #expect(machine.modeGeneration == 0)
            #expect(machine.socketGeneration == 0)
            #expect(machine.talkStartGeneration == 0)
        }

        @Test("beginMode bumps only the mode generation; refineMode bumps nothing")
        func beginAndRefine() {
            var machine = VoiceSessionStateMachine()

            let generation = machine.beginMode(.localVAD)
            machine.refineMode(.liveMultimodalAct(backendName: "Gemini"))

            #expect(generation == 1)
            #expect(machine.modeGeneration == 1)
            #expect(machine.socketGeneration == 0)
            #expect(machine.mode == .liveMultimodalAct(backendName: "Gemini"))
            #expect(machine.isLiveVoiceActive)
        }

        @Test("socket and Talk-start generations advance independently")
        func independentGenerations() {
            var machine = VoiceSessionStateMachine()

            #expect(machine.beginSocket() == 1)
            #expect(machine.beginTalkStart() == 1)
            #expect(machine.beginTalkStart() == 2)
            #expect(machine.socketGeneration == 1)
            #expect(machine.modeGeneration == 0)
        }

        @Test("stopAll returns to idle and invalidates every generation")
        func stopAll() {
            var machine = VoiceSessionStateMachine()
            machine.beginMode(.externalLiveSpeech)

            machine.stopAll()

            #expect(machine.mode == .idle)
            #expect(machine.modeGeneration == 2)
            #expect(machine.socketGeneration == 1)
            #expect(machine.talkStartGeneration == 1)
        }

        @Test("Talk mode cannot be refined into another transport")
        func talkIsSticky() {
            var machine = VoiceSessionStateMachine()
            machine.beginMode(.fishDuplexTalk)

            machine.refineMode(.localVAD)
            machine.refineMode(.liveMultimodalAct(backendName: "Fish"))
            machine.syncLiveVoice(false)

            #expect(machine.mode == .fishDuplexTalk)
            #expect(machine.isFishTalkActive)
        }

        @Test("Fish Talk socket failure goes strictly to idle, never local VAD")
        func talkFailureStops() {
            var machine = VoiceSessionStateMachine()
            machine.setTalkActive(true)
            machine.beginMode(.fishDuplexTalk)

            let action = machine.handleSocketFailure()

            #expect(action == .stopTalk)
            #expect(machine.mode == .idle)
            #expect(machine.handleSocketFailure() == .ignore)
            #expect(machine.mode == .idle)
        }

        @Test("Act socket failure falls back to local VAD")
        func actFailureFallsBack() {
            var machine = VoiceSessionStateMachine()
            machine.beginMode(.liveMultimodalAct(backendName: "OpenAI"))

            #expect(machine.handleSocketFailure() == .fallBackToLocalVAD)
            #expect(machine.mode == .localVAD)
        }

        @Test("echo cancellation needs AEC enabled and audible playback")
        func hardwareAEC() {
            var config = ZeusConfig()
            config.enableHardwareAEC = true
            config.voiceSpeakBackEnabled = false

            #expect(!VoiceSessionStateMachine.effectiveHardwareAECEnabled(config: config))
            #expect(VoiceSessionStateMachine.effectiveHardwareAECEnabled(config: config, forceAudioPlayback: true))

            config.enableHardwareAEC = false
            #expect(!VoiceSessionStateMachine.effectiveHardwareAECEnabled(config: config, forceAudioPlayback: true))
        }
    }

    @Suite("v3.0 lane prompt policy")
    struct LanePrompts {
        private final class Owner: Sendable {}

        private let ownerA = Owner()
        private let ownerB = Owner()

        private var lanes: [LanePromptPolicy.Lane] {
            [
                .init(id: "a", sessionID: ObjectIdentifier(ownerA)),
                .init(id: "b", sessionID: ObjectIdentifier(ownerB)),
            ]
        }

        private func unrelated(
            lanes: [LanePromptPolicy.Lane],
            paused: Set<String> = [],
            exempt: ObjectIdentifier? = nil,
            singleLaneExempt: Bool = true,
            liveConfirmation: Bool = false
        ) -> [String] {
            LanePromptPolicy.unrelatedActiveLaneIDs(
                lanes: lanes,
                pausedLaneIDs: paused,
                exemptSessionID: exempt,
                exemptAllIfNoOwnerAndSingleLane: singleLaneExempt,
                hasLiveConfirmation: liveConfirmation
            )
        }

        @Test("aggregate pause is recomputed when a lane is removed")
        func aggregatePause() {
            let paused: Set<String> = ["b"]

            #expect(!LanePromptPolicy.aggregateIsPaused(activeLaneIDs: ["a", "b"], pausedLaneIDs: paused))
            #expect(LanePromptPolicy.aggregateIsPaused(activeLaneIDs: ["b"], pausedLaneIDs: paused))
            #expect(!LanePromptPolicy.aggregateIsPaused(activeLaneIDs: [String](), pausedLaneIDs: paused))
        }

        @Test("prompt owner is exempt while a concurrent lane is not")
        func ownerExempt() {
            #expect(unrelated(lanes: lanes, exempt: ObjectIdentifier(ownerA)) == ["b"])
            #expect(unrelated(lanes: lanes, paused: ["b"], exempt: ObjectIdentifier(ownerA)).isEmpty)
        }

        @Test("an ownerless prompt exempts a lone lane but never concurrent lanes")
        func ownerlessPrompt() {
            let lone = Array(lanes.prefix(1))

            #expect(unrelated(lanes: lone).isEmpty)
            #expect(unrelated(lanes: lone, liveConfirmation: true) == ["a"])
            #expect(unrelated(lanes: lone, singleLaneExempt: false) == ["a"])
            #expect(unrelated(lanes: lanes) == ["a", "b"])
        }

        @Test("takeover grace exempts its owner only until the deadline")
        func graceWindow() {
            var policy = LanePromptPolicy()
            let now = ContinuousClock.now
            let owner = ObjectIdentifier(ownerA)

            policy.grantTakeoverGrace(ownerSessionID: owner, live: false, now: now)

            #expect(policy.activeGraceOwner(now: now.advanced(by: .milliseconds(349))) == .init(sessionID: owner, live: false))
            #expect(policy.activeGraceOwner(now: now.advanced(by: LanePromptPolicy.takeoverGraceDuration)) == nil)

            policy.clearTakeoverGrace()
            #expect(policy.activeGraceOwner(now: now) == nil)
            #expect(policy.takeoverGraceDeadline == nil)
            #expect(policy.takeoverGraceOwner == nil)
        }

        private func guardActive(
            running: Bool = false,
            paused: Bool = false,
            acting: Bool = false,
            review: ReviewMode = .safe,
            glide: Bool = false,
            prompt: Bool = false,
            unrelatedActive: Bool = false
        ) -> Bool {
            LanePromptPolicy.shouldActivateTakeoverGuard(
                isRunning: running,
                isPaused: paused,
                isLiveVoiceMode: acting,
                hasLiveCoordinator: acting,
                isLiveCoordinatorActing: acting,
                isGlideScrolling: glide,
                interactionMode: .act,
                reviewMode: review,
                hasPendingPrompt: prompt,
                hasUnrelatedActiveProducers: unrelatedActive
            )
        }

        @Test("takeover guard follows active input producers")
        func takeoverGuard() {
            #expect(!guardActive())
            #expect(guardActive(running: true))
            #expect(!guardActive(running: true, paused: true))
            #expect(guardActive(glide: true))
            #expect(guardActive(acting: true))
            #expect(!guardActive(acting: true, review: .dryRun))
        }

        @Test("a pending prompt arms the guard only for unrelated producers")
        func takeoverGuardDuringPrompt() {
            #expect(!guardActive(running: true, prompt: true))
            #expect(guardActive(running: true, prompt: true, unrelatedActive: true))
        }
    }
}
