import AVFoundation
import Combine
import Foundation
import os
import Speech
import ZeusCore

public typealias StablePartialClauseDetector = ZeusCore.StablePartialClauseDetector

public enum LiveSpeechMath {
    public static func perceptualLoudness(samples: some Collection<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        let power = samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(samples.count)
        guard power > 0 else { return 0 }
        return Float(min(1, max(0, (10 * log10(power) + 52) / 36)))
    }
}

public struct LiveSpeechEndpointTracker: Sendable {
    public private(set) var partial = ""
    private var deadline: TimeInterval = .infinity
    private var hold: TimeInterval = 0
    public let shortCommandHold: TimeInterval?
    private let completeHold: TimeInterval
    private let incompleteHold: TimeInterval
    private var updatedAt: TimeInterval = 0

    public init(
        shortCommandHold: TimeInterval? = nil,
        completeHold: TimeInterval = 0.95,
        incompleteHold: TimeInterval = 1.65
    ) {
        self.shortCommandHold = shortCommandHold
        self.completeHold = completeHold
        self.incompleteHold = incompleteHold
    }

    public static func skydiveFast() -> LiveSpeechEndpointTracker {
        LiveSpeechEndpointTracker(
            shortCommandHold: 0.42,
            completeHold: 0.65,
            incompleteHold: 1.35
        )
    }

    @discardableResult
    public mutating func update(partial text: String, at now: TimeInterval) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != partial else { return false }
        partial = trimmed
        if VoiceTurnAssembler.looksIncomplete(trimmed) {
            hold = incompleteHold
        } else if let shortHold = shortCommandHold,
                  trimmed.split(whereSeparator: \.isWhitespace).count <= 5 {
            hold = shortHold
        } else {
            hold = completeHold
        }
        updatedAt = now
        noteSpeech(at: now)
        return true
    }

    /// Sound from before the latest words says nothing about a pause after them.
    public mutating func noteSpeech(at now: TimeInterval) {
        if !partial.isEmpty, now >= updatedAt { deadline = now + hold }
    }

    public func shouldFinalize(at now: TimeInterval) -> Bool {
        !partial.isEmpty && now >= deadline
    }
}

// The tap stays installed across requests. Serialize append and endAudio so a
// buffer can never be appended to a retired request.
private final class SpeechInput: Sendable {
    private let current = OSAllocatedUnfairLock<SFSpeechAudioBufferRecognitionRequest?>(uncheckedState: nil)

    func replace(with request: SFSpeechAudioBufferRecognitionRequest?) {
        current.withLockUnchecked {
            $0?.endAudio()
            $0 = request
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        current.withLockUnchecked { $0?.append(buffer) }
    }
}

@MainActor
public final class LiveSpeechRecognizer: ObservableObject {
    public nonisolated static let contextualStrings = [
        "Zeus", "Skydive", "T3 Code", "DeepSeek", "Claude", "OpenAI", "Kimi", "Safari",
        "Chrome", "Terminal", "Finder", "TextEdit", "GitHub", "ETHUSDT", "Fish Audio", "Kokoro"
    ]

    nonisolated public static func isFinalCompatible(speculative: String, final: String) -> Bool {
        SpeculativeTranscriptGuard.isFinalCompatible(speculative: speculative, final: final)
    }

    public struct OnDeviceFileTranscriptionResult: Sendable {
        public let transcript: String
        public let partialsCount: Int
        public let authorized: Bool
        public let authorizationStatus: String
        public let usedOnDevice: Bool
        public let error: String?

        public init(
            transcript: String,
            partialsCount: Int,
            authorized: Bool,
            authorizationStatus: String,
            usedOnDevice: Bool,
            error: String?
        ) {
            self.transcript = transcript
            self.partialsCount = partialsCount
            self.authorized = authorized
            self.authorizationStatus = authorizationStatus
            self.usedOnDevice = usedOnDevice
            self.error = error
        }
    }

    private final class FileTranscriptionGate: @unchecked Sendable {
        var resumed = false
        var latestText = ""
        var partialsCount = 0
        var task: SFSpeechRecognitionTask?
        var timeoutTask: Task<Void, Never>?
    }

    public nonisolated static func transcribeAudioFileOnDevice(
        url: URL,
        locale: Locale = Locale(identifier: "en-US"),
        timeoutSeconds: Double = 10.0,
        onPartial: (@MainActor @Sendable (String) -> Void)? = nil
    ) async -> OnDeviceFileTranscriptionResult {
        guard let usageDesc = Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") as? String,
              !usageDesc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return OnDeviceFileTranscriptionResult(
                transcript: "",
                partialsCount: 0,
                authorized: false,
                authorizationStatus: "missing-plist-key",
                usedOnDevice: false,
                error: "Missing NSSpeechRecognitionUsageDescription in the app bundle."
            )
        }

        let auth = SFSpeechRecognizer.authorizationStatus()
        let authLabel: String
        switch auth {
        case .authorized: authLabel = "authorized"
        case .notDetermined: authLabel = "notDetermined"
        case .denied: authLabel = "denied"
        case .restricted: authLabel = "restricted"
        @unknown default: authLabel = "unknown"
        }

        guard auth == .authorized else {
            return OnDeviceFileTranscriptionResult(
                transcript: "",
                partialsCount: 0,
                authorized: false,
                authorizationStatus: authLabel,
                usedOnDevice: false,
                error: "Speech recognition status is \(authLabel)"
            )
        }

        guard let speech = SFSpeechRecognizer(locale: locale),
              speech.isAvailable,
              speech.supportsOnDeviceRecognition else {
            return OnDeviceFileTranscriptionResult(
                transcript: "",
                partialsCount: 0,
                authorized: true,
                authorizationStatus: authLabel,
                usedOnDevice: false,
                error: "On-device speech recognition unavailable for \(locale.identifier)."
            )
        }

        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.contextualStrings = Self.contextualStrings

        let gate = OSAllocatedUnfairLock<FileTranscriptionGate>(initialState: FileTranscriptionGate())
        let boundedTimeoutMs = max(500, Int((timeoutSeconds * 1000.0).rounded()))

        return await withCheckedContinuation { continuation in
            @Sendable func finishOnce(transcript: String?, errorMessage: String?) {
                let outcome: (shouldResume: Bool, text: String, partials: Int, timeout: Task<Void, Never>?, recTask: SFSpeechRecognitionTask?) =
                    gate.withLockUnchecked { state in
                        guard !state.resumed else {
                            return (false, "", 0, nil, nil)
                        }
                        state.resumed = true
                        let resolvedText = (transcript?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                            ? transcript!.trimmingCharacters(in: .whitespacesAndNewlines)
                            : state.latestText.trimmingCharacters(in: .whitespacesAndNewlines)
                        let partials = state.partialsCount
                        let timeout = state.timeoutTask
                        let recTask = state.task
                        state.timeoutTask = nil
                        state.task = nil
                        return (true, resolvedText, partials, timeout, recTask)
                    }
                guard outcome.shouldResume else { return }
                outcome.timeout?.cancel()
                outcome.recTask?.cancel()
                continuation.resume(returning: OnDeviceFileTranscriptionResult(
                    transcript: outcome.text,
                    partialsCount: outcome.partials,
                    authorized: true,
                    authorizationStatus: authLabel,
                    usedOnDevice: true,
                    error: errorMessage
                ))
            }

            let timeoutTask = Task {
                try? await Task.sleep(for: .milliseconds(boundedTimeoutMs))
                finishOnce(transcript: nil, errorMessage: "On-device speech recognition timed out after \(timeoutSeconds)s")
            }

            let recognitionTask = speech.recognitionTask(with: request) { @Sendable result, error in
                if let result {
                    let text = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                    let isNewPartial = gate.withLockUnchecked { state -> Bool in
                        guard !state.resumed, !text.isEmpty, text != state.latestText else { return false }
                        state.latestText = text
                        state.partialsCount += 1
                        return true
                    }
                    if isNewPartial, let onPartial {
                        Task { @MainActor in
                            onPartial(text)
                        }
                    }
                    if result.isFinal {
                        finishOnce(transcript: text, errorMessage: nil)
                        return
                    }
                }
                if let error {
                    finishOnce(transcript: nil, errorMessage: error.localizedDescription)
                }
            }

            let cancelNow = gate.withLockUnchecked { state -> Bool in
                if state.resumed {
                    return true
                }
                state.timeoutTask = timeoutTask
                state.task = recognitionTask
                return false
            }
            if cancelNow {
                timeoutTask.cancel()
                recognitionTask.cancel()
            }
        }
    }

    public var onLevel: @MainActor @Sendable (Float) -> Void = { _ in }
    public var onPartialTranscript: @MainActor @Sendable (String) -> Void = { _ in }
    public var onFinalUtterance: @MainActor @Sendable (String) -> Void = { _ in }
    public var onFallbackRequired: @MainActor @Sendable (String) -> Void = { _ in }
    @Published public private(set) var isListening = false

    public var currentEndpointShortHoldSeconds: TimeInterval {
        endpoint.shortCommandHold ?? 0
    }

    private let engine = AVAudioEngine()
    private let input = SpeechInput()
    private let meterState = OSAllocatedUnfairLock<(sessionID: UUID?, level: Float, speechAt: TimeInterval)>(
        initialState: (sessionID: nil, level: 0, speechAt: 0)
    )
    private var recognizer: SFSpeechRecognizer?
    private var task: SFSpeechRecognitionTask?
    private var timer: Task<Void, Never>?
    private var session = UUID()
    private var generation = UUID()
    private var rolloverAt: TimeInterval = .infinity
    private var endpoint = LiveSpeechEndpointTracker.skydiveFast()
    private var prefix = ""
    private var tapInstalled = false
    nonisolated(unsafe) private var configurationObserver: NSObjectProtocol?
    private var activeInputDeviceUID: String?
    private var activeEnableHardwareAEC: Bool = true
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    public init() {}

    deinit {
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
        }
    }

    nonisolated static func shouldAttemptRouteRecovery(
        isListening: Bool,
        expectedSession: UUID,
        currentSession: UUID
    ) -> Bool {
        isListening && expectedSession == currentSession
    }

    public func start(
        locale: Locale = Locale(identifier: "en-US"),
        inputDeviceUID: String? = nil,
        enableHardwareAEC: Bool = true
    ) async {
        stop()
        let id = session
        for key in ["NSMicrophoneUsageDescription", "NSSpeechRecognitionUsageDescription"] {
            guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String,
                  !value.isEmpty else { return fallback("Missing \(key) in the app bundle.") }
        }
        let authorized = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { @Sendable status in
                continuation.resume(returning: status == .authorized)
            }
        }
        guard session == id else { return }
        guard authorized else { return fallback("Speech recognition permission unavailable.") }
        let microphone = await AVCaptureDevice.requestAccess(for: .audio)
        guard session == id else { return }
        guard microphone else { return fallback("Microphone permission unavailable.") }
        guard let speech = SFSpeechRecognizer(locale: locale), speech.isAvailable,
              speech.supportsOnDeviceRecognition else {
            return fallback("On-device speech recognition unavailable for \(locale.identifier).")
        }
        recognizer = speech
        activeInputDeviceUID = inputDeviceUID
        activeEnableHardwareAEC = enableHardwareAEC
        do {
            try installTapAndStartEngine(
                id: id,
                inputDeviceUID: inputDeviceUID,
                enableHardwareAEC: enableHardwareAEC
            )
        } catch {
            return fallback(error.localizedDescription)
        }
        installConfigurationObserver(sessionID: id)
        isListening = true
        timer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                guard let self, self.session == id else { return }
                self.tick()
            }
        }
    }

    private func installTapAndStartEngine(
        id: UUID,
        inputDeviceUID: String?,
        enableHardwareAEC: Bool
    ) throws {
        _ = AudioDeviceDiscovery.configureVoiceProcessing(enabled: enableHardwareAEC, on: engine)
        AudioDeviceDiscovery.applyInputDevice(uid: inputDeviceUID, to: engine)
        let node = engine.inputNode
        var format = node.outputFormat(forBus: 0)
        if enableHardwareAEC && (format.channelCount == 0 || format.sampleRate <= 0) {
            _ = AudioDeviceDiscovery.configureVoiceProcessing(enabled: false, on: engine)
            AudioDeviceDiscovery.applyInputDevice(uid: inputDeviceUID, to: engine)
            format = node.outputFormat(forBus: 0)
        }
        guard format.channelCount > 0, format.sampleRate > 0 else {
            throw NSError(
                domain: "LiveSpeechRecognizer",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "No microphone input available."]
            )
        }
        let monoSpeechFormat: AVAudioFormat? = format.channelCount > 1
            ? AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1)
            : nil
        if tapInstalled {
            engine.stop()
            node.removeTap(onBus: 0)
            tapInstalled = false
        }
        beginRequest()
        let meterState = self.meterState
        meterState.withLock { $0 = (sessionID: id, level: 0, speechAt: 0) }
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable [input, monoSpeechFormat, meterState] buffer, _ in
            if let monoSpeechFormat,
               let src = buffer.floatChannelData?[0],
               buffer.frameLength > 0,
               let mono = AVAudioPCMBuffer(pcmFormat: monoSpeechFormat, frameCapacity: buffer.frameLength),
               let dst = mono.floatChannelData?[0] {
                mono.frameLength = buffer.frameLength
                dst.update(from: src, count: Int(buffer.frameLength))
                input.append(mono)
            } else {
                input.append(buffer)
            }
            guard let channel = buffer.floatChannelData?[0] else { return }
            let samples = UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))
            let level = LiveSpeechMath.perceptualLoudness(samples: samples)
            let uptime = ProcessInfo.processInfo.systemUptime
            meterState.withLock { state in
                guard state.sessionID == id else { return }
                state.level = max(state.level, level)
                if level > 0.25 {
                    state.speechAt = uptime
                }
            }
        }
        tapInstalled = true
        engine.prepare()
        try engine.start()
    }

    private func installConfigurationObserver(sessionID: UUID) {
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
            self.configurationObserver = nil
        }
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleConfigurationChange(expectedSession: sessionID)
            }
        }
    }

    private func handleConfigurationChange(expectedSession: UUID) {
        guard Self.shouldAttemptRouteRecovery(
            isListening: isListening,
            expectedSession: expectedSession,
            currentSession: session
        ) else { return }
        do {
            try installTapAndStartEngine(
                id: expectedSession,
                inputDeviceUID: activeInputDeviceUID,
                enableHardwareAEC: activeEnableHardwareAEC
            )
        } catch {
            fallback("Audio input route changed.")
        }
    }

    public func stop() {
        session = UUID()
        generation = UUID()
        meterState.withLock { $0 = (sessionID: nil, level: 0, speechAt: 0) }
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
            self.configurationObserver = nil
        }
        timer?.cancel()
        timer = nil
        if tapInstalled {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        input.replace(with: nil)
        task?.cancel()
        task = nil
        recognizer = nil
        endpoint = LiveSpeechEndpointTracker.skydiveFast()
        prefix = ""
        isListening = false
    }

    private func fallback(_ reason: String) {
        stop()
        onFallbackRequired(reason)
    }

    private func tick() {
        guard engine.isRunning, recognizer?.isAvailable == true else {
            return fallback("Live microphone or speech recognition became unavailable.")
        }
        let sampled = meterState.withLock { state -> (level: Float, speechAt: TimeInterval) in
            let current = (state.level, state.speechAt)
            state.level = 0
            state.speechAt = 0
            return current
        }
        if sampled.speechAt > 0 {
            endpoint.noteSpeech(at: sampled.speechAt)
        }
        onLevel(sampled.level)
        if endpoint.shouldFinalize(at: now) {
            let text = endpoint.partial
            endpoint = LiveSpeechEndpointTracker.skydiveFast()
            beginRequest()
            onFinalUtterance(text)
        } else if now >= rolloverAt {
            beginRequest()
        }
    }

    private func beginRequest() {
        guard let recognizer else { return }
        let id = UUID()
        generation = id
        prefix = endpoint.partial
        rolloverAt = now + 50
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.contextualStrings = Self.contextualStrings
        input.replace(with: request)
        task?.cancel()
        task = recognizer.recognitionTask(with: request) { @Sendable [weak self] result, error in
            let text = result?.bestTranscription.formattedString ?? ""
            let final = result?.isFinal == true
            let failure = error?.localizedDescription
            let nsError = error as NSError?
            let noSpeech = nsError?.domain == "kAFAssistantErrorDomain" && nsError?.code == 1110
            Task { @MainActor in
                guard let self, self.generation == id else { return }
                let combined = self.prefix.isEmpty ? text : self.prefix + " " + text
                if !text.isEmpty, self.endpoint.update(partial: combined, at: self.now) {
                    self.onPartialTranscript(self.endpoint.partial)
                }
                guard self.generation == id else { return }
                if final || noSpeech {
                    // Even a recognizer final may be a pause in an incomplete command.
                    self.beginRequest()
                } else if let failure {
                    self.fallback(failure)
                }
            }
        }
    }
}
