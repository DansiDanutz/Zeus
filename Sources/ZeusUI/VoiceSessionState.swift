import ZeusCore

/// Which voice transport currently owns the session.
public enum VoiceSessionMode: Sendable, Equatable {
    case idle
    case localVAD
    case externalLiveSpeech
    case liveMultimodalAct(backendName: String)
    case fishDuplexTalk
}

/// Voice mode and the generation counters that invalidate stale async work.
///
/// Every callback captures a generation before suspending and compares it afterwards,
/// so a stopped or replaced session can never touch the current one.
struct VoiceSessionStateMachine: Sendable {
    /// What the owner must do after the current live socket fails.
    enum SocketFailureAction: Sendable, Equatable {
        case ignore
        /// Talk mode is audio-only: it stops, and never falls back to desktop control.
        case stopTalk
        case fallBackToLocalVAD
    }

    private(set) var mode: VoiceSessionMode = .idle
    private(set) var modeGeneration: UInt64 = 0
    private(set) var socketGeneration: UInt64 = 0
    private(set) var talkStartGeneration: UInt64 = 0

    var isLiveVoiceActive: Bool { mode != .idle }
    var isFishTalkActive: Bool { mode == .fishDuplexTalk }

    /// Apple VoiceProcessingIO echo cancellation is only useful when Zeus itself plays audio.
    /// In talk-in / text-reply mode VPIO adds ~1s startup delay and triggers continuous
    /// CoreAudio downlink I/O faults on input-only engines.
    static func effectiveHardwareAECEnabled(config: ZeusConfig, forceAudioPlayback: Bool = false) -> Bool {
        config.enableHardwareAEC && (forceAudioPlayback || config.voiceSpeakBackEnabled)
    }

    /// Starts a new voice session and returns its mode generation.
    @discardableResult
    mutating func beginMode(_ newMode: VoiceSessionMode) -> UInt64 {
        mode = newMode
        modeGeneration &+= 1
        return modeGeneration
    }

    /// Records the transport picked for the running session without starting a new one.
    /// Talk mode cannot be refined into a desktop-capable transport.
    mutating func refineMode(_ newMode: VoiceSessionMode) {
        guard mode != .fishDuplexTalk else { return }
        mode = newMode
    }

    /// Keeps the mode consistent with the published live-voice flag. Talk mode is left
    /// alone: only `setTalkActive` and `stopAll` end it.
    mutating func syncLiveVoice(_ active: Bool) {
        if active {
            if mode == .idle { mode = .localVAD }
        } else if mode != .fishDuplexTalk {
            mode = .idle
        }
    }

    mutating func setTalkActive(_ active: Bool) {
        if active {
            mode = .fishDuplexTalk
        } else if mode == .fishDuplexTalk {
            mode = .idle
        }
    }

    @discardableResult
    mutating func beginSocket() -> UInt64 {
        socketGeneration &+= 1
        return socketGeneration
    }

    /// Supersedes any Talk start still waiting on credential lookup.
    @discardableResult
    mutating func beginTalkStart() -> UInt64 {
        talkStartGeneration &+= 1
        return talkStartGeneration
    }

    /// Ends the session and invalidates every outstanding generation.
    mutating func stopAll() {
        mode = .idle
        modeGeneration &+= 1
        socketGeneration &+= 1
        talkStartGeneration &+= 1
    }

    mutating func handleSocketFailure() -> SocketFailureAction {
        switch mode {
        case .idle:
            return .ignore
        case .fishDuplexTalk:
            mode = .idle
            return .stopTalk
        case .localVAD, .externalLiveSpeech, .liveMultimodalAct:
            mode = .localVAD
            return .fallBackToLocalVAD
        }
    }
}
