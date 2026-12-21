import AVFoundation
import Foundation
import os
import ZeusCore

public enum AudioRecorderError: Error, LocalizedError, Sendable {
    case permissionDenied
    case formatUnavailable
    case engineStartFailed(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied: "Microphone permission is required for voice commands."
        case .formatUnavailable: "Unable to create 16kHz mono audio recording format."
        case let .engineStartFailed(msg): "Audio engine failed to start: \(msg)"
        }
    }
}

public struct VADConfig: Sendable, Equatable {
    public var speechStartThreshold: Float
    public var speechContinueThreshold: Float
    public var bargeInThreshold: Float
    public var speechMinDurationMs: Int
    public var maxOnsetGapMs: Int
    public var endSilenceDurationMs: Int
    public var maxUtteranceDurationMs: Int
    public var echoCooldownMs: Int
    public var adaptiveNoiseFloor: Bool

    public init(
        speechStartThreshold: Float = 0.045,
        speechContinueThreshold: Float = 0.020,
        bargeInThreshold: Float = 0.24,
        speechMinDurationMs: Int = 220,
        maxOnsetGapMs: Int = 0,
        endSilenceDurationMs: Int = 1350,
        maxUtteranceDurationMs: Int = 25_000,
        echoCooldownMs: Int = 500,
        adaptiveNoiseFloor: Bool = false
    ) {
        self.speechStartThreshold = speechStartThreshold
        self.speechContinueThreshold = speechContinueThreshold
        self.bargeInThreshold = bargeInThreshold
        self.speechMinDurationMs = speechMinDurationMs
        self.maxOnsetGapMs = max(0, maxOnsetGapMs)
        self.endSilenceDurationMs = endSilenceDurationMs
        self.maxUtteranceDurationMs = maxUtteranceDurationMs
        self.echoCooldownMs = echoCooldownMs
        self.adaptiveNoiseFloor = adaptiveNoiseFloor
    }

    public static func forSpeedProfile(_ profile: SpeedProfile, adaptiveNoiseFloor: Bool = true) -> VADConfig {
        switch profile {
        case .fastest:
            return VADConfig(speechMinDurationMs: 100, maxOnsetGapMs: 100, endSilenceDurationMs: 520, adaptiveNoiseFloor: adaptiveNoiseFloor)
        case .balanced:
            return VADConfig(speechMinDurationMs: 120, maxOnsetGapMs: 90, endSilenceDurationMs: 720, adaptiveNoiseFloor: adaptiveNoiseFloor)
        case .careful:
            return VADConfig(speechMinDurationMs: 180, maxOnsetGapMs: 60, endSilenceDurationMs: 1200, adaptiveNoiseFloor: adaptiveNoiseFloor)
        }
    }
}

public enum VADAction: Equatable, Sendable {
    case none
    case speechStarted(bargeIn: Bool)
    case utteranceEnded
}

/// Deterministic voice activity detector: idle → pendingSpeech → activeSpeech ↔ trailingSilence.
/// While Zeus is speaking (and briefly afterwards) only loud input passes, so the
/// speaker's own echo cannot start an utterance but a real interruption can.
public struct VADStateMachine: Sendable {
    public enum Phase: Equatable, Sendable {
        case idle
        case pendingSpeech
        case activeSpeech
        case trailingSilence
    }

    private static let bargeInSustainMs = 120

    public let config: VADConfig
    public private(set) var phase: Phase = .idle
    public private(set) var speakerActive = false
    public private(set) var lastSpeakerEndedMs: Int?
    private var pendingMs = 0
    private var onsetGapMs = 0
    private var silenceMs = 0
    private var utteranceMs = 0
    private var noiseFloor = AdaptiveRoomNoiseFloor()

    public var isSpeaking: Bool {
        phase == .activeSpeech || phase == .trailingSilence
    }

    public init(config: VADConfig = VADConfig()) {
        self.config = config
    }

    public mutating func setSpeakerActive(_ active: Bool, elapsedMs: Int) {
        if !speakerActive && active && phase == .pendingSpeech {
            reset()
        }
        if speakerActive && !active {
            lastSpeakerEndedMs = elapsedMs
        }
        speakerActive = active
    }

    public mutating func processFrame(rms: Float, durationMs: Int, totalElapsedMs: Int) -> VADAction {
        if config.adaptiveNoiseFloor && phase == .idle {
            noiseFloor.observe(rms: rms, durationMs: durationMs)
        }
        return isSpeaking
            ? continueUtterance(rms: rms, durationMs: durationMs)
            : detectOnset(rms: rms, durationMs: durationMs, totalElapsedMs: totalElapsedMs)
    }

    /// Drops the current utterance. Speaker/echo state is kept.
    public mutating func reset() {
        phase = .idle
        pendingMs = 0
        onsetGapMs = 0
        silenceMs = 0
        utteranceMs = 0
    }

    private mutating func detectOnset(rms: Float, durationMs: Int, totalElapsedMs: Int) -> VADAction {
        let inCooldown = !speakerActive
            && lastSpeakerEndedMs.map { totalElapsedMs - $0 < config.echoCooldownMs } == true
        let baseStart = config.adaptiveNoiseFloor
            ? noiseFloor.effectiveStartThreshold(base: config.speechStartThreshold)
            : config.speechStartThreshold
        let threshold = speakerActive || inCooldown ? config.bargeInThreshold : baseStart
        guard rms >= threshold else {
            if phase == .pendingSpeech && config.maxOnsetGapMs > 0 {
                onsetGapMs += durationMs
                if onsetGapMs <= config.maxOnsetGapMs {
                    return .none
                }
            }
            reset()
            return .none
        }

        onsetGapMs = 0
        pendingMs += durationMs
        phase = .pendingSpeech
        let requiredMs = speakerActive
            ? min(Self.bargeInSustainMs, config.speechMinDurationMs)
            : config.speechMinDurationMs
        guard pendingMs >= requiredMs else { return .none }

        phase = .activeSpeech
        utteranceMs = pendingMs
        silenceMs = 0
        return .speechStarted(bargeIn: speakerActive)
    }

    private mutating func continueUtterance(rms: Float, durationMs: Int) -> VADAction {
        utteranceMs += durationMs
        let contThreshold = config.adaptiveNoiseFloor
            ? noiseFloor.effectiveContinueThreshold(base: config.speechContinueThreshold)
            : config.speechContinueThreshold
        let isSilent = rms < contThreshold
        silenceMs = isSilent ? silenceMs + durationMs : 0
        phase = isSilent ? .trailingSilence : .activeSpeech

        guard silenceMs >= config.endSilenceDurationMs || utteranceMs >= config.maxUtteranceDurationMs else {
            return .none
        }
        reset()
        return .utteranceEnded
    }
}

/// Keeps at least `capacityMs` of the most recent audio so speech onsets are not clipped.
struct PreRollBuffer<Element> {
    let capacityMs: Int
    private var items: [(element: Element, durationMs: Int)] = []
    private var totalMs = 0

    init(capacityMs: Int) {
        self.capacityMs = capacityMs
    }

    mutating func append(_ element: Element, durationMs: Int) {
        items.append((element, durationMs))
        totalMs += durationMs
        while let oldest = items.first, totalMs - oldest.durationMs >= capacityMs {
            totalMs -= oldest.durationMs
            items.removeFirst()
        }
    }

    mutating func drain() -> [Element] {
        let drained = items.map(\.element)
        items = []
        totalMs = 0
        return drained
    }
}

/// Retains lead-in pre-roll audio separately from pending-onset audio so tolerated plosive/syllable
/// gaps never evict the first speech frame before onset is confirmed.
struct VADOnsetBuffer<Element> {
    static func pendingBufferCapacityMs(for config: VADConfig) -> Int {
        max(2500, config.speechMinDurationMs + max(500, config.maxOnsetGapMs * 4))
    }

    private var preRoll: PreRollBuffer<Element>
    private var pendingOnset: [(element: Element, durationMs: Int)] = []
    private var pendingTotalMs = 0
    let maxPendingMs: Int

    init(leadCapacityMs: Int, maxPendingMs: Int = 2500) {
        self.preRoll = PreRollBuffer(capacityMs: leadCapacityMs)
        self.maxPendingMs = max(0, maxPendingMs)
    }

    mutating func recordIdle(_ element: Element, durationMs: Int) {
        if !pendingOnset.isEmpty {
            for item in pendingOnset {
                preRoll.append(item.element, durationMs: item.durationMs)
            }
            pendingOnset = []
            pendingTotalMs = 0
        }
        preRoll.append(element, durationMs: durationMs)
    }

    mutating func recordPending(_ element: Element, durationMs: Int) {
        pendingOnset.append((element, durationMs))
        pendingTotalMs += durationMs
        while pendingTotalMs > maxPendingMs, !pendingOnset.isEmpty {
            let overflow = pendingOnset.removeFirst()
            pendingTotalMs -= overflow.durationMs
            preRoll.append(overflow.element, durationMs: overflow.durationMs)
        }
    }

    mutating func drainOnSpeechStarted() -> [Element] {
        let lead = preRoll.drain()
        let pending = pendingOnset.map(\.element)
        pendingOnset = []
        pendingTotalMs = 0
        return lead + pending
    }

    mutating func clear() {
        _ = preRoll.drain()
        pendingOnset = []
        pendingTotalMs = 0
    }
}

/// Converts tap buffers to mono Int16 PCM at a fixed sample rate. Confined to one tap thread.
final class PCMResampler {
    let outputFormat: AVAudioFormat
    private let converter: AVAudioConverter
    private let ratio: Double

    /// macOS VoiceProcessingIO exposes a 4-channel `DiscreteInOrder` input layout;
    /// `AVAudioConverter` defaults `channelMap` to `[-1]` (silence) when downmixing
    /// discrete layouts to mono. Route channel 0 explicitly instead.
    static func sanitizedChannelMap(
        existing: [NSNumber],
        inputChannels: Int,
        outputChannels: Int
    ) -> [NSNumber]? {
        guard outputChannels == 1, inputChannels >= 1 else { return nil }
        if existing.isEmpty || existing.allSatisfy({ $0.intValue < 0 }) {
            return [NSNumber(value: 0)]
        }
        return nil
    }

    init(inputFormat: AVAudioFormat, sampleRate: Double) throws {
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
              let outputFormat = AVAudioFormat(
                  commonFormat: .pcmFormatInt16,
                  sampleRate: sampleRate,
                  channels: 1,
                  interleaved: true
              ),
              let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
            throw AudioRecorderError.formatUnavailable
        }
        if let fixedMap = Self.sanitizedChannelMap(
            existing: converter.channelMap,
            inputChannels: Int(inputFormat.channelCount),
            outputChannels: Int(outputFormat.channelCount)
        ) {
            converter.channelMap = fixedMap
        }
        self.outputFormat = outputFormat
        self.converter = converter
        self.ratio = sampleRate / inputFormat.sampleRate
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 16)
        guard let converted = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return nil }

        var error: NSError?
        var consumed = false
        converter.convert(to: converted, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard error == nil, converted.frameLength > 0 else { return nil }
        return converted
    }
}

private let recorderLog = Logger(subsystem: "com.danslab.zeus", category: "voice-recorder")

private func makeWAVFile(at url: URL, format: AVAudioFormat) throws -> AVAudioFile {
    try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
}

/// State of one continuous listening session. Every member is guarded by `lock`.
private final class VADSession: @unchecked Sendable {
    struct Event {
        var startedBargeIn: Bool?
        var finishedURL: URL?
    }

    private static let preRollLeadMs = 300

    private let lock = NSLock()
    private let format: AVAudioFormat
    private var machine: VADStateMachine
    private var onsetBuffer: VADOnsetBuffer<AVAudioPCMBuffer>
    private var file: AVAudioFile?
    private var fileURL: URL?
    private var elapsedMs = 0
    private var isStopped = false

    init(config: VADConfig, format: AVAudioFormat) {
        self.format = format
        self.machine = VADStateMachine(config: config)
        self.onsetBuffer = VADOnsetBuffer(
            leadCapacityMs: Self.preRollLeadMs,
            maxPendingMs: VADOnsetBuffer<AVAudioPCMBuffer>.pendingBufferCapacityMs(for: config)
        )
    }

    func setSpeakerActive(_ active: Bool) {
        lock.withLock { machine.setSpeakerActive(active, elapsedMs: elapsedMs) }
    }

    func ingest(_ buffer: AVAudioPCMBuffer, rms: Float, durationMs: Int) -> Event {
        lock.withLock {
            guard !isStopped else { return Event() }
            elapsedMs += durationMs

            switch machine.processFrame(rms: rms, durationMs: durationMs, totalElapsedMs: elapsedMs) {
            case let .speechStarted(bargeIn):
                guard openFile() else {
                    onsetBuffer.clear()
                    return Event()
                }
                for earlier in onsetBuffer.drainOnSpeechStarted() {
                    write(earlier)
                }
                write(buffer)
                return Event(startedBargeIn: bargeIn)
            case .utteranceEnded:
                write(buffer)
                onsetBuffer.clear()
                return Event(finishedURL: closeFile())
            case .none:
                if file != nil {
                    write(buffer)
                } else if machine.phase == .pendingSpeech {
                    onsetBuffer.recordPending(buffer, durationMs: durationMs)
                } else {
                    onsetBuffer.recordIdle(buffer, durationMs: durationMs)
                }
                return Event()
            }
        }
    }

    /// Stops the session and deletes any half-recorded utterance.
    func stop() {
        lock.withLock {
            isStopped = true
            guard let url = closeFile() else { return }
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                recorderLog.error("Could not delete partial utterance: \(error.localizedDescription)")
            }
        }
    }

    private func openFile() -> Bool {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-vad-\(UUID().uuidString).wav")
        do {
            file = try makeWAVFile(at: url, format: format)
            fileURL = url
            return true
        } catch {
            recorderLog.error("Could not create utterance file: \(error.localizedDescription)")
            machine.reset()
            return false
        }
    }

    private func write(_ buffer: AVAudioPCMBuffer) {
        do {
            try file?.write(from: buffer)
        } catch {
            recorderLog.error("Could not write utterance audio: \(error.localizedDescription)")
        }
    }

    private func closeFile() -> URL? {
        let url = fileURL
        file?.close()
        file = nil
        fileURL = nil
        return url
    }
}

public final class AudioRecorder: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let vadEngine = AVAudioEngine()
    private let pcmEngine = AVAudioEngine()
    private let vadEngineLock = NSLock()
    private let recordingEngineLock = NSLock()
    private let pcmEngineLock = NSLock()
    private var outputFile: AVAudioFile?
    private var outputURL: URL?
    private var levelCallback: (@Sendable (Float) -> Void)?
    private var vadSession: VADSession?
    private var vadGeneration: UInt64 = 0
    private var vadConfigurationObserver: NSObjectProtocol?
    private var vadRecoveryRequest: VADRecoveryRequest?
    private var recoveringVADGeneration: UInt64?
    private var recordingConfigurationObserver: NSObjectProtocol?
    private var recordingRecoveryRequest: RecordingRecoveryRequest?
    private var recoveringRecordingGeneration: UInt64?
    private var recordingActive = false
    private var pcmStreamActive = false
    private var pcmGeneration: UInt64 = 0
    private var pcmConfigurationObserver: NSObjectProtocol?
    private var pcmRecoveryRequest: PCMRecoveryRequest?
    private var recoveringPCMGeneration: UInt64?

    deinit {
        if let pcmConfigurationObserver { NotificationCenter.default.removeObserver(pcmConfigurationObserver) }
        if let vadConfigurationObserver { NotificationCenter.default.removeObserver(vadConfigurationObserver) }
        if let recordingConfigurationObserver { NotificationCenter.default.removeObserver(recordingConfigurationObserver) }
    }
    private var recordingGeneration: UInt64 = 0
    private var isSpeakerActive = false
    private let lock = NSLock()
    private let requestMicrophoneAccess: @Sendable () async -> Bool

    private struct VADRecoveryRequest: @unchecked Sendable {
        let config: VADConfig
        let inputDeviceUID: String?
        let enableHardwareAEC: Bool
        let onLevel: (@Sendable (Float) -> Void)?
        let onSpeechStart: (@Sendable (Bool) -> Void)?
        let onUtteranceReady: @Sendable (URL) -> Void
        let onRecoveryError: (@Sendable (String) -> Void)?
    }

    private struct RecordingRecoveryRequest: @unchecked Sendable {
        let inputDeviceUID: String?
        let onLevel: (@Sendable (Float) -> Void)?
        let onRecoveryError: (@Sendable (String) -> Void)?
    }

    static func shouldAttemptConfigurationRecovery(
        isActive: Bool,
        expectedGeneration: UInt64,
        currentGeneration: UInt64
    ) -> Bool {
        isActive && expectedGeneration == currentGeneration
    }

    private struct PCMRecoveryRequest: @unchecked Sendable {
        let sampleRate: Int
        let inputDeviceUID: String?
        let enableHardwareAEC: Bool
        let onLevel: (@Sendable (Float) -> Void)?
        let onPCMChunk: @Sendable (Data) -> Void
        let onRecoveryError: @Sendable (String) -> Void
    }

    /// - Parameter requestMicrophoneAccess: asks macOS for microphone access. Tests replace it;
    ///   the app uses the system prompt.
    public init(
        requestMicrophoneAccess: @escaping @Sendable () async -> Bool = {
            await AVCaptureDevice.requestAccess(for: .audio)
        }
    ) {
        self.requestMicrophoneAccess = requestMicrophoneAccess
    }

    var isRecordingEngineRunningForTesting: Bool { engine.isRunning }

    /// Runs a synchronous primary -> optional fallback audio-engine start while checking a
    /// generation predicate before primary start, before fallback start, and after either start
    /// succeeds so a concurrent stop can never leave capture running.
    static func runCancellableStartWithFallback(
        isCurrentGeneration: () -> Bool,
        startPrimary: () throws -> Void,
        shouldFallback: (Error) -> Bool,
        cleanupPrimary: () -> Void,
        startFallback: () throws -> Void,
        cleanupAll: () -> Void
    ) throws -> Bool {
        guard isCurrentGeneration() else { return false }
        do {
            try startPrimary()
        } catch {
            cleanupPrimary()
            guard shouldFallback(error) else {
                cleanupAll()
                throw error
            }
            guard isCurrentGeneration() else {
                cleanupAll()
                return false
            }
            do {
                try startFallback()
            } catch {
                cleanupAll()
                throw error
            }
        }
        guard isCurrentGeneration() else {
            cleanupAll()
            return false
        }
        return true
    }

    /// A claim on the next push-to-talk recording, taken at the moment the user asks for it.
    public struct RecordingReservation: Sendable {
        fileprivate let generation: UInt64
    }

    /// Reserves the next recording. Call it synchronously where the key goes down:
    /// `startRecording` runs off the caller's actor and may begin late, and a `stopRecording()`
    /// that arrives in between must still cancel it.
    public func reserveRecording() -> RecordingReservation {
        lock.withLock {
            recordingGeneration &+= 1
            return RecordingReservation(generation: recordingGeneration)
        }
    }

    /// Starts a push-to-talk recording. Throws `CancellationError` when `stopRecording()` ran
    /// after the reservation was taken: the key is already up, so the microphone must not open.
    public func startRecording(
        reservation: RecordingReservation? = nil,
        inputDeviceUID: String? = nil,
        onLevel: (@Sendable (Float) -> Void)? = nil,
        onRecoveryError: (@Sendable (String) -> Void)? = nil
    ) async throws -> URL {
        let generation = (reservation ?? reserveRecording()).generation
        guard isCurrentRecording(generation) else {
            throw CancellationError()
        }
        // The first answer to this prompt can take seconds, so a stop can overtake it.
        let granted = await requestMicrophoneAccess()
        guard granted else {
            throw AudioRecorderError.permissionDenied
        }
        // Strict lock order: recordingEngineLock -> lock (never reversed). Holding the engine
        // lock across the start means a stop either runs before it, and cancels it here, or
        // after it, and finds a running engine to stop.
        return try recordingEngineLock.withLock {
            guard isCurrentRecording(generation) else {
                throw CancellationError()
            }
            return try startRecordingEngine(
                generation: generation,
                inputDeviceUID: inputDeviceUID,
                onLevel: onLevel,
                onRecoveryError: onRecoveryError
            )
        }
    }

    private func isCurrentRecording(_ generation: UInt64) -> Bool {
        lock.withLock { recordingGeneration == generation }
    }

    /// Opens the microphone and starts writing the WAV file. Caller holds `recordingEngineLock`.
    private func startRecordingEngine(
        generation: UInt64,
        inputDeviceUID: String?,
        onLevel: (@Sendable (Float) -> Void)?,
        onRecoveryError: (@Sendable (String) -> Void)?
    ) throws -> URL {
        AudioDeviceDiscovery.applyInputDevice(uid: inputDeviceUID, to: engine)
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        let resampler = try PCMResampler(inputFormat: inputFormat, sampleRate: 16_000)

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-voice-\(UUID().uuidString).wav")
        let audioFile = try makeWAVFile(at: url, format: resampler.outputFormat)

        lock.withLock {
            self.outputFile = audioFile
            self.outputURL = url
            self.levelCallback = onLevel
            self.recordingActive = true
        }

        installRecordingTap(inputNode: inputNode, inputFormat: inputFormat, resampler: resampler)

        engine.prepare()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            lock.withLock {
                recordingActive = false
                outputFile?.close()
                outputFile = nil
                outputURL = nil
                levelCallback = nil
            }
            try? FileManager.default.removeItem(at: url)
            throw AudioRecorderError.engineStartFailed(error.localizedDescription)
        }
        installRecordingConfigurationObserver(
            request: RecordingRecoveryRequest(
                inputDeviceUID: inputDeviceUID,
                onLevel: onLevel,
                onRecoveryError: onRecoveryError
            ),
            generation: generation
        )
        return url
    }

    private func installRecordingTap(
        inputNode: AVAudioInputNode,
        inputFormat: AVAudioFormat,
        resampler: PCMResampler
    ) {
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { [weak self] buffer, _ in
            guard let self else { return }

            let rms = Self.computeRMS(buffer: buffer)
            let callback = self.lock.withLock { self.levelCallback }
            callback?(rms)

            guard let converted = resampler.convert(buffer) else { return }
            self.lock.withLock {
                do {
                    try self.outputFile?.write(from: converted)
                } catch {
                    recorderLog.error("Could not write recording: \(error.localizedDescription)")
                }
            }
        }
    }

    private func installRecordingConfigurationObserver(request: RecordingRecoveryRequest, generation: UInt64) {
        let oldObserver = lock.withLock { () -> NSObjectProtocol? in
            guard Self.shouldAttemptConfigurationRecovery(
                isActive: recordingActive,
                expectedGeneration: generation,
                currentGeneration: recordingGeneration
            ) else { return nil }
            recordingRecoveryRequest = request
            let old = recordingConfigurationObserver
            recordingConfigurationObserver = nil
            return old
        }
        if let oldObserver { NotificationCenter.default.removeObserver(oldObserver) }
        let token = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            self?.scheduleRecordingRecovery(expectedGeneration: generation)
        }
        let shouldKeep = lock.withLock { () -> Bool in
            guard Self.shouldAttemptConfigurationRecovery(
                isActive: recordingActive,
                expectedGeneration: generation,
                currentGeneration: recordingGeneration
            ) else { return false }
            recordingConfigurationObserver = token
            return true
        }
        if !shouldKeep { NotificationCenter.default.removeObserver(token) }
    }

    private func scheduleRecordingRecovery(expectedGeneration: UInt64) {
        let request = lock.withLock { () -> RecordingRecoveryRequest? in
            guard Self.shouldAttemptConfigurationRecovery(
                isActive: recordingActive,
                expectedGeneration: expectedGeneration,
                currentGeneration: recordingGeneration
            ), recoveringRecordingGeneration != expectedGeneration, let recordingRecoveryRequest else { return nil }
            recoveringRecordingGeneration = expectedGeneration
            return recordingRecoveryRequest
        }
        guard let request else { return }
        Task { [weak self] in
            guard let self else { return }
            defer {
                self.lock.withLock {
                    if self.recoveringRecordingGeneration == expectedGeneration {
                        self.recoveringRecordingGeneration = nil
                    }
                }
            }
            Self.runGenerationScopedRecovery(
                isCurrent: {
                    self.lock.withLock {
                        Self.shouldAttemptConfigurationRecovery(
                            isActive: self.recordingActive,
                            expectedGeneration: expectedGeneration,
                            currentGeneration: self.recordingGeneration
                        ) && self.recordingRecoveryRequest != nil
                    }
                },
                restart: {
                    try self.recordingEngineLock.withLock {
                        guard self.lock.withLock({
                            Self.shouldAttemptConfigurationRecovery(
                                isActive: self.recordingActive,
                                expectedGeneration: expectedGeneration,
                                currentGeneration: self.recordingGeneration
                            ) && self.outputFile != nil
                        }) else { return }
                        let inputNode = self.engine.inputNode
                        inputNode.removeTap(onBus: 0)
                        self.engine.stop()
                        AudioDeviceDiscovery.applyInputDevice(uid: request.inputDeviceUID, to: self.engine)
                        let newFormat = inputNode.outputFormat(forBus: 0)
                        let newResampler = try PCMResampler(inputFormat: newFormat, sampleRate: 16_000)
                        self.installRecordingTap(inputNode: inputNode, inputFormat: newFormat, resampler: newResampler)
                        self.engine.prepare()
                        try self.engine.start()
                    }
                },
                reportError: { message in
                    recorderLog.error("\(message)")
                    request.onRecoveryError?(message)
                }
            )
        }
    }

    public func stopRecording() -> URL? {
        // Invalidate a start that is reserved, waiting for permission, or about to open the engine.
        let observer = lock.withLock { () -> NSObjectProtocol? in
            recordingGeneration &+= 1
            recordingActive = false
            recordingRecoveryRequest = nil
            let obs = recordingConfigurationObserver
            recordingConfigurationObserver = nil
            return obs
        }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        return recordingEngineLock.withLock {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            return lock.withLock {
                let url = outputURL
                outputFile?.close()
                outputFile = nil
                outputURL = nil
                levelCallback = nil
                return url
            }
        }
    }

    /// Tells the continuous detector that Zeus is (or stopped) playing audio.
    public func setSpeakerActive(_ active: Bool) {
        let session = lock.withLock {
            isSpeakerActive = active
            return vadSession
        }
        session?.setSpeakerActive(active)
    }

    public func startContinuousVAD(
        config: VADConfig = VADConfig(),
        inputDeviceUID: String? = nil,
        enableHardwareAEC: Bool = true,
        onLevel: (@Sendable (Float) -> Void)? = nil,
        onSpeechStart: (@Sendable (Bool) -> Void)? = nil,
        onRecoveryError: (@Sendable (String) -> Void)? = nil,
        onUtteranceReady: @escaping @Sendable (URL) -> Void
    ) async throws {
        let myGen: UInt64 = lock.withLock {
            vadGeneration &+= 1
            return vadGeneration
        }
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            throw AudioRecorderError.permissionDenied
        }
        let request = VADRecoveryRequest(
            config: config,
            inputDeviceUID: inputDeviceUID,
            enableHardwareAEC: enableHardwareAEC,
            onLevel: onLevel,
            onSpeechStart: onSpeechStart,
            onUtteranceReady: onUtteranceReady,
            onRecoveryError: onRecoveryError
        )
        try startContinuousVAD(request, generation: myGen)
        installVADConfigurationObserver(request: request, generation: myGen)
    }

    private func startContinuousVAD(_ request: VADRecoveryRequest, generation myGen: UInt64) throws {
        let config = request.config
        let inputDeviceUID = request.inputDeviceUID
        let enableHardwareAEC = request.enableHardwareAEC
        let onLevel = request.onLevel
        let onSpeechStart = request.onSpeechStart
        let onUtteranceReady = request.onUtteranceReady

        // Strict lock order: vadEngineLock -> lock (never reversed).
        try vadEngineLock.withLock {
            let isCurrent: () -> Bool = { [self] in
                self.lock.withLock { self.vadGeneration == myGen }
            }
            guard isCurrent() else { return }
            tearDownVADLocked()

            let inputNode = vadEngine.inputNode
            var activeSession: VADSession?
            let cleanupAll: () -> Void = { [self] in
                let session = self.lock.withLock { () -> VADSession? in
                    let cur = self.vadSession
                    self.vadSession = nil
                    return cur
                }
                self.vadEngine.inputNode.removeTap(onBus: 0)
                self.vadEngine.stop()
                session?.stop()
                activeSession?.stop()
                activeSession = nil
            }

            do {
                _ = try Self.runCancellableStartWithFallback(
                    isCurrentGeneration: isCurrent,
                    startPrimary: {
                        _ = AudioDeviceDiscovery.configureVoiceProcessing(enabled: enableHardwareAEC, on: vadEngine)
                        AudioDeviceDiscovery.applyInputDevice(uid: inputDeviceUID, to: vadEngine)
                        var inputFormat = inputNode.outputFormat(forBus: 0)
                        if enableHardwareAEC && (inputFormat.sampleRate <= 0 || inputFormat.channelCount == 0) {
                            _ = AudioDeviceDiscovery.configureVoiceProcessing(enabled: false, on: vadEngine)
                            AudioDeviceDiscovery.applyInputDevice(uid: inputDeviceUID, to: vadEngine)
                            inputFormat = inputNode.outputFormat(forBus: 0)
                        }
                        let resampler = try PCMResampler(inputFormat: inputFormat, sampleRate: 16_000)
                        let session = VADSession(config: config, format: resampler.outputFormat)
                        let speakerActive = lock.withLock {
                            guard vadGeneration == myGen else { return Optional<Bool>.none }
                            vadSession = session
                            return isSpeakerActive
                        }
                        guard let speakerActive else {
                            session.stop()
                            return
                        }
                        activeSession = session
                        session.setSpeakerActive(speakerActive)

                        inputNode.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { buffer, _ in
                            let rms = Self.computeRMS(buffer: buffer)
                            onLevel?(rms)

                            guard let converted = resampler.convert(buffer) else { return }
                            let durationMs = Int((Double(buffer.frameLength) * 1000 / inputFormat.sampleRate).rounded())
                            let event = session.ingest(converted, rms: rms, durationMs: durationMs)
                            if let bargeIn = event.startedBargeIn {
                                onSpeechStart?(bargeIn)
                            }
                            if let url = event.finishedURL {
                                onUtteranceReady(url)
                            }
                        }

                        guard isCurrent() else { return }
                        vadEngine.prepare()
                        try vadEngine.start()
                    },
                    shouldFallback: { _ in enableHardwareAEC },
                    cleanupPrimary: {
                        recorderLog.warning("VoiceProcessingIO failed to start; cleaning up before optional raw mic fallback.")
                        cleanupAll()
                    },
                    startFallback: {
                        _ = AudioDeviceDiscovery.configureVoiceProcessing(enabled: false, on: vadEngine)
                        AudioDeviceDiscovery.applyInputDevice(uid: inputDeviceUID, to: vadEngine)
                        let fallbackFormat = inputNode.outputFormat(forBus: 0)
                        let fallbackResampler = try PCMResampler(inputFormat: fallbackFormat, sampleRate: 16_000)
                        let fallbackSession = VADSession(config: config, format: fallbackResampler.outputFormat)
                        let activeNow = lock.withLock {
                            guard vadGeneration == myGen else { return Optional<Bool>.none }
                            vadSession = fallbackSession
                            return isSpeakerActive
                        }
                        guard let activeNow else {
                            fallbackSession.stop()
                            return
                        }
                        activeSession = fallbackSession
                        fallbackSession.setSpeakerActive(activeNow)

                        inputNode.installTap(onBus: 0, bufferSize: 2048, format: fallbackFormat) { buffer, _ in
                            let rms = Self.computeRMS(buffer: buffer)
                            onLevel?(rms)

                            guard let converted = fallbackResampler.convert(buffer) else { return }
                            let durationMs = Int((Double(buffer.frameLength) * 1000 / fallbackFormat.sampleRate).rounded())
                            let event = fallbackSession.ingest(converted, rms: rms, durationMs: durationMs)
                            if let bargeIn = event.startedBargeIn {
                                onSpeechStart?(bargeIn)
                            }
                            if let url = event.finishedURL {
                                onUtteranceReady(url)
                            }
                        }

                        guard isCurrent() else { return }
                        vadEngine.prepare()
                        try vadEngine.start()
                    },
                    cleanupAll: cleanupAll
                )
            } catch let error as AudioRecorderError {
                throw error
            } catch {
                throw AudioRecorderError.engineStartFailed(error.localizedDescription)
            }
        }
    }

    static func shouldTearDown(currentGeneration: UInt64, stopGeneration: UInt64) -> Bool {
        currentGeneration <= stopGeneration
    }

    private func installVADConfigurationObserver(request: VADRecoveryRequest, generation: UInt64) {
        let oldObserver = lock.withLock { () -> NSObjectProtocol? in
            guard Self.shouldAttemptConfigurationRecovery(
                isActive: vadSession != nil,
                expectedGeneration: generation,
                currentGeneration: vadGeneration
            ) else { return nil }
            vadRecoveryRequest = request
            let old = vadConfigurationObserver
            vadConfigurationObserver = nil
            return old
        }
        if let oldObserver { NotificationCenter.default.removeObserver(oldObserver) }
        let token = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: vadEngine,
            queue: nil
        ) { [weak self] _ in
            self?.scheduleVADRecovery(expectedGeneration: generation)
        }
        let shouldKeep = lock.withLock { () -> Bool in
            guard Self.shouldAttemptConfigurationRecovery(
                isActive: vadSession != nil,
                expectedGeneration: generation,
                currentGeneration: vadGeneration
            ) else { return false }
            vadConfigurationObserver = token
            return true
        }
        if !shouldKeep { NotificationCenter.default.removeObserver(token) }
    }

    private func scheduleVADRecovery(expectedGeneration: UInt64) {
        let request = lock.withLock { () -> VADRecoveryRequest? in
            guard Self.shouldAttemptConfigurationRecovery(
                isActive: vadSession != nil,
                expectedGeneration: expectedGeneration,
                currentGeneration: vadGeneration
            ), recoveringVADGeneration != expectedGeneration, let vadRecoveryRequest else { return nil }
            recoveringVADGeneration = expectedGeneration
            return vadRecoveryRequest
        }
        guard let request else { return }
        Task { [weak self] in
            guard let self else { return }
            defer {
                self.lock.withLock {
                    if self.recoveringVADGeneration == expectedGeneration {
                        self.recoveringVADGeneration = nil
                    }
                }
            }
            Self.runGenerationScopedRecovery(
                isCurrent: {
                    self.lock.withLock {
                        Self.shouldAttemptConfigurationRecovery(
                            isActive: self.vadSession != nil,
                            expectedGeneration: expectedGeneration,
                            currentGeneration: self.vadGeneration
                        ) && self.vadRecoveryRequest != nil
                    }
                },
                restart: { try self.startContinuousVAD(request, generation: expectedGeneration) },
                reportError: { message in
                    recorderLog.error("\(message)")
                    request.onRecoveryError?(message)
                }
            )
        }
    }

    public func stopContinuousVAD() {
        let stopped: (UInt64, NSObjectProtocol?) = lock.withLock {
            vadGeneration &+= 1
            vadRecoveryRequest = nil
            let observer = vadConfigurationObserver
            vadConfigurationObserver = nil
            return (vadGeneration, observer)
        }
        if let observer = stopped.1 { NotificationCenter.default.removeObserver(observer) }
        vadEngineLock.withLock {
            tearDownVADLocked(ifGenerationAtMost: stopped.0)
        }
    }

    private func tearDownVADLocked(ifGenerationAtMost maxGen: UInt64? = nil) {
        let session = lock.withLock { () -> VADSession? in
            if let maxGen, !Self.shouldTearDown(currentGeneration: vadGeneration, stopGeneration: maxGen) {
                return nil
            }
            let current = vadSession
            vadSession = nil
            return current
        }
        guard let session else { return }
        vadEngine.inputNode.removeTap(onBus: 0)
        vadEngine.stop()
        session.stop()
    }

    public func startPCMStream(
        sampleRate: Int,
        inputDeviceUID: String? = nil,
        enableHardwareAEC: Bool = true,
        onLevel: (@Sendable (Float) -> Void)? = nil,
        onRecoveryError: @escaping @Sendable (String) -> Void = { _ in },
        onPCMChunk: @escaping @Sendable (Data) -> Void
    ) async throws {
        let myGen: UInt64 = lock.withLock {
            pcmGeneration &+= 1
            return pcmGeneration
        }
        guard await requestMicrophoneAccess() else {
            throw AudioRecorderError.permissionDenied
        }
        let request = PCMRecoveryRequest(
            sampleRate: sampleRate,
            inputDeviceUID: inputDeviceUID,
            enableHardwareAEC: enableHardwareAEC,
            onLevel: onLevel,
            onPCMChunk: onPCMChunk,
            onRecoveryError: onRecoveryError
        )
        try startPCMStream(request, generation: myGen)
        installPCMConfigurationObserver(request: request, generation: myGen)
    }

    private func startPCMStream(_ request: PCMRecoveryRequest, generation myGen: UInt64) throws {
        let sampleRate = request.sampleRate
        let inputDeviceUID = request.inputDeviceUID
        let enableHardwareAEC = request.enableHardwareAEC
        let onLevel = request.onLevel
        let onPCMChunk = request.onPCMChunk

        // Strict lock order: pcmEngineLock -> lock (never reversed).
        try pcmEngineLock.withLock {
            let isCurrent: () -> Bool = { [self] in
                self.lock.withLock { self.pcmGeneration == myGen }
            }
            guard isCurrent() else { return }
            tearDownPCMStreamLocked()

            let inputNode = pcmEngine.inputNode
            let cleanupAll: () -> Void = { [self] in
                self.lock.withLock { self.pcmStreamActive = false }
                self.pcmEngine.inputNode.removeTap(onBus: 0)
                self.pcmEngine.stop()
            }

            do {
                _ = try Self.runCancellableStartWithFallback(
                    isCurrentGeneration: isCurrent,
                    startPrimary: {
                        _ = AudioDeviceDiscovery.configureVoiceProcessing(enabled: enableHardwareAEC, on: pcmEngine)
                        AudioDeviceDiscovery.applyInputDevice(uid: inputDeviceUID, to: pcmEngine)
                        var inputFormat = inputNode.outputFormat(forBus: 0)
                        if enableHardwareAEC && (inputFormat.sampleRate <= 0 || inputFormat.channelCount == 0) {
                            _ = AudioDeviceDiscovery.configureVoiceProcessing(enabled: false, on: pcmEngine)
                            AudioDeviceDiscovery.applyInputDevice(uid: inputDeviceUID, to: pcmEngine)
                            inputFormat = inputNode.outputFormat(forBus: 0)
                        }
                        let resampler = try PCMResampler(inputFormat: inputFormat, sampleRate: Double(sampleRate))
                        let armed = lock.withLock { () -> Bool in
                            guard pcmGeneration == myGen else { return false }
                            pcmStreamActive = true
                            return true
                        }
                        guard armed else { return }

                        inputNode.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { [weak self] buffer, _ in
                            guard let self, self.lock.withLock({ self.pcmStreamActive && self.pcmGeneration == myGen }) else { return }
                            let rms = Self.computeRMS(buffer: buffer)
                            onLevel?(rms)

                            guard let converted = resampler.convert(buffer),
                                  let samples = converted.int16ChannelData?[0],
                                  converted.frameLength > 0 else {
                                return
                            }
                            let byteCount = Int(converted.frameLength) * MemoryLayout<Int16>.size
                            let pcmData = Data(bytes: samples, count: byteCount)
                            onPCMChunk(pcmData)
                        }

                        guard isCurrent() else { return }
                        pcmEngine.prepare()
                        try pcmEngine.start()
                    },
                    shouldFallback: { _ in enableHardwareAEC },
                    cleanupPrimary: {
                        recorderLog.warning("VoiceProcessingIO PCM stream failed to start; cleaning up before optional raw mic fallback.")
                        cleanupAll()
                    },
                    startFallback: {
                        _ = AudioDeviceDiscovery.configureVoiceProcessing(enabled: false, on: pcmEngine)
                        AudioDeviceDiscovery.applyInputDevice(uid: inputDeviceUID, to: pcmEngine)
                        let fallbackFormat = inputNode.outputFormat(forBus: 0)
                        let fallbackResampler = try PCMResampler(inputFormat: fallbackFormat, sampleRate: Double(sampleRate))
                        let armed = lock.withLock { () -> Bool in
                            guard pcmGeneration == myGen else { return false }
                            pcmStreamActive = true
                            return true
                        }
                        guard armed else { return }

                        inputNode.installTap(onBus: 0, bufferSize: 2048, format: fallbackFormat) { [weak self] buffer, _ in
                            guard let self, self.lock.withLock({ self.pcmStreamActive && self.pcmGeneration == myGen }) else { return }
                            let rms = Self.computeRMS(buffer: buffer)
                            onLevel?(rms)

                            guard let converted = fallbackResampler.convert(buffer),
                                  let samples = converted.int16ChannelData?[0],
                                  converted.frameLength > 0 else {
                                return
                            }
                            let byteCount = Int(converted.frameLength) * MemoryLayout<Int16>.size
                            let pcmData = Data(bytes: samples, count: byteCount)
                            onPCMChunk(pcmData)
                        }

                        guard isCurrent() else { return }
                        pcmEngine.prepare()
                        try pcmEngine.start()
                    },
                    cleanupAll: cleanupAll
                )
            } catch let error as AudioRecorderError {
                throw error
            } catch {
                throw AudioRecorderError.engineStartFailed(error.localizedDescription)
            }
        }
    }

    private func installPCMConfigurationObserver(request: PCMRecoveryRequest, generation: UInt64) {
        let oldObserver = lock.withLock { () -> NSObjectProtocol? in
            guard pcmGeneration == generation, pcmStreamActive else { return nil }
            pcmRecoveryRequest = request
            let old = pcmConfigurationObserver
            pcmConfigurationObserver = nil
            return old
        }
        if let oldObserver { NotificationCenter.default.removeObserver(oldObserver) }
        let token = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: pcmEngine,
            queue: nil
        ) { [weak self] _ in
            self?.schedulePCMRecovery(expectedGeneration: generation)
        }
        let shouldKeep = lock.withLock { () -> Bool in
            guard pcmGeneration == generation, pcmStreamActive else { return false }
            pcmConfigurationObserver = token
            return true
        }
        if !shouldKeep { NotificationCenter.default.removeObserver(token) }
    }

    private func schedulePCMRecovery(expectedGeneration: UInt64) {
        let request = lock.withLock { () -> PCMRecoveryRequest? in
            guard pcmGeneration == expectedGeneration, pcmStreamActive,
                  recoveringPCMGeneration != expectedGeneration, let pcmRecoveryRequest else { return nil }
            recoveringPCMGeneration = expectedGeneration
            return pcmRecoveryRequest
        }
        guard let request else { return }
        Task { [weak self] in
            guard let self else { return }
            defer {
                self.lock.withLock {
                    if self.recoveringPCMGeneration == expectedGeneration { self.recoveringPCMGeneration = nil }
                }
            }
            Self.runGenerationScopedRecovery(
                isCurrent: {
                    self.lock.withLock {
                        self.pcmGeneration == expectedGeneration && self.pcmRecoveryRequest != nil
                    }
                },
                restart: { try self.startPCMStream(request, generation: expectedGeneration) },
                reportError: request.onRecoveryError
            )
        }
    }

    static func runGenerationScopedRecovery(
        isCurrent: () -> Bool,
        restart: () throws -> Void,
        reportError: (String) -> Void
    ) {
        guard isCurrent() else { return }
        do {
            try restart()
        } catch {
            guard isCurrent() else { return }
            reportError("Audio input changed, but microphone capture could not restart: \(error.localizedDescription)")
        }
    }

    public func stopPCMStream() {
        let stopped: (UInt64, NSObjectProtocol?) = lock.withLock {
            pcmGeneration &+= 1
            let observer = pcmConfigurationObserver
            pcmConfigurationObserver = nil
            pcmRecoveryRequest = nil
            return (pcmGeneration, observer)
        }
        if let observer = stopped.1 { NotificationCenter.default.removeObserver(observer) }
        pcmEngineLock.withLock {
            tearDownPCMStreamLocked(ifGenerationAtMost: stopped.0)
        }
    }

    private func tearDownPCMStreamLocked(ifGenerationAtMost maxGen: UInt64? = nil) {
        let wasActive = lock.withLock { () -> Bool in
            if let maxGen, !Self.shouldTearDown(currentGeneration: pcmGeneration, stopGeneration: maxGen) {
                return false
            }
            let cur = pcmStreamActive
            pcmStreamActive = false
            return cur
        }
        guard wasActive else { return }
        pcmEngine.inputNode.removeTap(onBus: 0)
        pcmEngine.stop()
    }

    /// Level on the 0...1 meter scale shared by the UI and the VAD thresholds.
    static func computeRMS(buffer: AVAudioPCMBuffer) -> Float {
        guard let channelData = buffer.floatChannelData else { return 0 }
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return 0 }
        let samples = channelData[0]
        var sum: Float = 0
        for i in 0..<frameLength {
            let s = samples[i]
            sum += s * s
        }
        let rms = sqrt(sum / Float(frameLength))
        return min(1.0, max(0.0, rms * 6.0))
    }

    public struct AudioHardwareProbeResult: Codable, Sendable, Equatable {
        public let inputDeviceCount: Int
        public let defaultInputName: String
        public let sampleRate: Double
        public let channelCount: Int
        public let vpioRequested: Bool
        public let vpioActive: Bool
        public let callbacksReceived: Int
        public let peakRMS: Float
        public let resampledPeakInt16: Int
        public let durationMs: Double
        public let errorMessage: String?

        private enum CodingKeys: String, CodingKey {
            case inputDeviceCount
            case defaultInputName
            case sampleRate
            case channelCount
            case vpioRequested
            case vpioActive
            case callbacksReceived
            case peakRMS
            case resampledPeakInt16
            case durationMs
            case errorMessage
        }

        public init(
            inputDeviceCount: Int,
            defaultInputName: String,
            sampleRate: Double,
            channelCount: Int,
            vpioRequested: Bool,
            vpioActive: Bool,
            callbacksReceived: Int,
            peakRMS: Float,
            resampledPeakInt16: Int = 0,
            durationMs: Double,
            errorMessage: String? = nil
        ) {
            self.inputDeviceCount = inputDeviceCount
            self.defaultInputName = defaultInputName
            self.sampleRate = sampleRate
            self.channelCount = channelCount
            self.vpioRequested = vpioRequested
            self.vpioActive = vpioActive
            self.callbacksReceived = callbacksReceived
            self.peakRMS = peakRMS
            self.resampledPeakInt16 = resampledPeakInt16
            self.durationMs = durationMs
            self.errorMessage = errorMessage
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.inputDeviceCount = try c.decode(Int.self, forKey: .inputDeviceCount)
            self.defaultInputName = try c.decode(String.self, forKey: .defaultInputName)
            self.sampleRate = try c.decode(Double.self, forKey: .sampleRate)
            self.channelCount = try c.decode(Int.self, forKey: .channelCount)
            self.vpioRequested = try c.decode(Bool.self, forKey: .vpioRequested)
            self.vpioActive = try c.decode(Bool.self, forKey: .vpioActive)
            self.callbacksReceived = try c.decode(Int.self, forKey: .callbacksReceived)
            self.peakRMS = try c.decode(Float.self, forKey: .peakRMS)
            self.resampledPeakInt16 = try c.decodeIfPresent(Int.self, forKey: .resampledPeakInt16) ?? 0
            self.durationMs = try c.decode(Double.self, forKey: .durationMs)
            self.errorMessage = try c.decodeIfPresent(String.self, forKey: .errorMessage)
        }
    }

    private final class HardwareProbeTapState: @unchecked Sendable {
        let lock = NSLock()
        var callbacks = 0
        var peakRMS: Float = 0
        var resampledPeakInt16 = 0

        func record(rms: Float, resampledPeak: Int) {
            lock.withLock {
                callbacks += 1
                if rms > peakRMS { peakRMS = rms }
                if resampledPeak > resampledPeakInt16 { resampledPeakInt16 = resampledPeak }
            }
        }

        func snapshot() -> (callbacks: Int, peakRMS: Float, resampledPeakInt16: Int) {
            lock.withLock { (callbacks, peakRMS, resampledPeakInt16) }
        }
    }

    public static func runHardwareSelfCheck(
        inputDeviceUID: String? = nil,
        enableHardwareAEC: Bool = true,
        durationMs: Int = 350
    ) async -> AudioHardwareProbeResult {
        let start = ContinuousClock.now
        func elapsedMs() -> Double {
            let d = ContinuousClock.now - start
            return Double(d.components.seconds) * 1000.0 + Double(d.components.attoseconds) / 1e15
        }

        let devices = AudioDeviceDiscovery.inputDevices()
        let defaultUID = AudioDeviceDiscovery.defaultInputDeviceUID()
        let preferredUID = inputDeviceUID ?? defaultUID
        let defaultName = devices.first(where: { $0.uid == preferredUID })?.name
            ?? devices.first?.name
            ?? "None"

        guard !devices.isEmpty else {
            return AudioHardwareProbeResult(
                inputDeviceCount: 0,
                defaultInputName: defaultName,
                sampleRate: 0,
                channelCount: 0,
                vpioRequested: enableHardwareAEC,
                vpioActive: false,
                callbacksReceived: 0,
                peakRMS: 0,
                durationMs: elapsedMs(),
                errorMessage: "No audio input devices found."
            )
        }

        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        guard granted else {
            return AudioHardwareProbeResult(
                inputDeviceCount: devices.count,
                defaultInputName: defaultName,
                sampleRate: 0,
                channelCount: 0,
                vpioRequested: enableHardwareAEC,
                vpioActive: false,
                callbacksReceived: 0,
                peakRMS: 0,
                durationMs: elapsedMs(),
                errorMessage: "Microphone permission denied."
            )
        }

        let probeEngine = AVAudioEngine()
        var vpioActive = false
        if enableHardwareAEC {
            vpioActive = AudioDeviceDiscovery.configureVoiceProcessing(enabled: true, on: probeEngine)
        }
        AudioDeviceDiscovery.applyInputDevice(uid: inputDeviceUID, to: probeEngine)

        let inputNode = probeEngine.inputNode
        var format = inputNode.outputFormat(forBus: 0)
        if vpioActive && (format.sampleRate <= 0 || format.channelCount == 0) {
            _ = AudioDeviceDiscovery.configureVoiceProcessing(enabled: false, on: probeEngine)
            AudioDeviceDiscovery.applyInputDevice(uid: inputDeviceUID, to: probeEngine)
            vpioActive = false
            format = inputNode.outputFormat(forBus: 0)
        }

        guard format.sampleRate > 0, format.channelCount > 0 else {
            return AudioHardwareProbeResult(
                inputDeviceCount: devices.count,
                defaultInputName: defaultName,
                sampleRate: format.sampleRate,
                channelCount: Int(format.channelCount),
                vpioRequested: enableHardwareAEC,
                vpioActive: vpioActive,
                callbacksReceived: 0,
                peakRMS: 0,
                durationMs: elapsedMs(),
                errorMessage: "Invalid audio input format (\(format.sampleRate) Hz, \(format.channelCount) ch)."
            )
        }

        let tapState = HardwareProbeTapState()
        let resampler = try? PCMResampler(inputFormat: format, sampleRate: 16_000)
        inputNode.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in
            let rms = Self.computeRMS(buffer: buffer)
            var peak16 = 0
            if let converted = resampler?.convert(buffer),
               let samples = converted.int16ChannelData?[0] {
                let count = Int(converted.frameLength)
                for i in 0..<count {
                    let v = abs(Int(samples[i]))
                    if v > peak16 { peak16 = v }
                }
            }
            tapState.record(rms: rms, resampledPeak: peak16)
        }

        probeEngine.prepare()
        do {
            try probeEngine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            return AudioHardwareProbeResult(
                inputDeviceCount: devices.count,
                defaultInputName: defaultName,
                sampleRate: format.sampleRate,
                channelCount: Int(format.channelCount),
                vpioRequested: enableHardwareAEC,
                vpioActive: vpioActive,
                callbacksReceived: 0,
                peakRMS: 0,
                resampledPeakInt16: 0,
                durationMs: elapsedMs(),
                errorMessage: "Failed to start AVAudioEngine: \(error.localizedDescription)"
            )
        }

        try? await Task.sleep(for: .milliseconds(max(50, durationMs)))
        inputNode.removeTap(onBus: 0)
        probeEngine.stop()

        let snap = tapState.snapshot()
        let errMessage: String?
        if snap.callbacks == 0 {
            errMessage = "Zero audio tap callbacks captured."
        } else if snap.peakRMS > 0.005 && snap.resampledPeakInt16 == 0 {
            errMessage = "Resampled 16kHz mono PCM16 output was silent (channelMap drop)."
        } else {
            errMessage = nil
        }
        return AudioHardwareProbeResult(
            inputDeviceCount: devices.count,
            defaultInputName: defaultName,
            sampleRate: format.sampleRate,
            channelCount: Int(format.channelCount),
            vpioRequested: enableHardwareAEC,
            vpioActive: vpioActive,
            callbacksReceived: snap.callbacks,
            peakRMS: snap.peakRMS,
            resampledPeakInt16: snap.resampledPeakInt16,
            durationMs: elapsedMs(),
            errorMessage: errMessage
        )
    }
}
