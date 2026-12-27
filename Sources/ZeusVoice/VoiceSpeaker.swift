import Foundation
@preconcurrency import AVFoundation
import os
import ZeusCore

private let speakerLog = Logger(subsystem: "com.danslab.zeus", category: "voice-speaker")

/// A neural synthesis path. There is deliberately no Apple system voice route:
/// when none of these works Zeus stays silent and the on-screen text is the caption.
enum VoiceRoute: Equatable, Sendable {
    case fishS2Local
    case kokoroLocal
    case chatterboxLocal
    case fishCloud
}

struct VoiceReadiness: Equatable, Sendable {
    var fishS2: Bool
    var kokoro: Bool
    var chatterbox: Bool
    var cloudKey: Bool
}

struct VoicePlan: Equatable, Sendable {
    /// Tried in order until one produces audio.
    let routes: [VoiceRoute]
    let warmsFishS2: Bool
}

private struct SpeechRequest: Sendable {
    let sentences: [String]
    let voice: String
    let speed: Double
    var referenceAudioPath = ""
    var referenceText = ""
    var fishAPIKey = ""
    var fishModel = "s2-pro"
    var fishVoiceID = ""
}

/// Temp audio files produced for one response, so none outlive an interruption.
private final class SpeechFileLedger: @unchecked Sendable {
    private let lock = NSLock()
    private var files: Set<URL> = []
    private var isClosed = false

    func add(_ url: URL) {
        let closed = lock.withLock {
            if !isClosed { files.insert(url) }
            return isClosed
        }
        if closed { Self.delete(url) }
    }

    func discard(_ url: URL) {
        lock.withLock { _ = files.remove(url) }
        Self.delete(url)
    }

    func close() {
        let remaining = lock.withLock {
            isClosed = true
            let current = files
            files = []
            return current
        }
        remaining.forEach(Self.delete)
    }

    private static func delete(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            speakerLog.error("Could not delete speech audio: \(error.localizedDescription)")
        }
    }
}

private final class PlayerDelegate: NSObject, AVAudioPlayerDelegate, Sendable {
    private let onFinish: @Sendable (ObjectIdentifier) -> Void

    init(onFinish: @escaping @Sendable (ObjectIdentifier) -> Void) {
        self.onFinish = onFinish
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        onFinish(ObjectIdentifier(player))
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        onFinish(ObjectIdentifier(player))
    }
}

/// Skydive neural text-to-speech playback coordinator supporting local MLX models
/// (Fish Audio S2 Pro 8-bit, Kokoro-82M-bf16, Chatterbox-8bit) and the Fish Studio
/// Cloud API, with instant barge-in interruption.
@MainActor
public final class VoiceSpeaker {
    nonisolated private static let fishS2ModelID = "mlx-community/fish-audio-s2-pro-8bit"
    nonisolated private static let kokoroModelID = "mlx-community/Kokoro-82M-bf16"
    nonisolated private static let chatterboxModelID = "mlx-community/chatterbox-8bit"
    nonisolated private static let defaultVoice = "af_heart"
    nonisolated private static let minSentenceLength = 25

    public var onSpeakingStateChanged: ((Bool) -> Void)?
    /// Fires when a response could not be voiced, so the UI can rely on captions.
    public var onSpeechUnavailable: ((String) -> Void)?

    private let mlxBackend = LocalMLXVoiceBackend()
    /// Kokoro has its own worker so a slow Fish S2 load never blocks the instant voice.
    private let instantBackend = LocalMLXVoiceBackend()
    private let cloudClient = FishAudioTTSClient()

    private var generation = 0
    private var speechTask: Task<Void, Never>?
    private var player: AVAudioPlayer?
    private var playbackContinuation: CheckedContinuation<Void, Never>?
    private var isActive = false

    private lazy var playerDelegate = PlayerDelegate { [weak self] finished in
        Task { @MainActor in self?.playbackEnded(finished) }
    }

    public init() {}

    public var isSpeaking: Bool {
        isActive
    }

    public func speak(_ text: String, rate: Float = AVSpeechUtteranceDefaultSpeechRate) {
        let clean = Self.sanitizeForSpeech(text)
        guard !clean.isEmpty else { return }
        let request = SpeechRequest(
            sentences: [clean],
            voice: Self.defaultVoice,
            speed: Double(max(0.7, min(1.4, rate / 0.48)))
        )
        start(request, engine: .kokoroLocal)
    }

    public func speak(_ text: String, config: ZeusConfig, fishAPIKey: String?) {
        let sentences = Self.splitIntoSentences(text)
        guard !sentences.isEmpty else { return }
        start(Self.makeRequest(sentences: sentences, config: config, fishAPIKey: fishAPIKey), engine: config.voiceEngine)
    }

    /// Settings "Test Voice": uses exactly the selected engine, with no fallback,
    /// and returns once audio starts (or fails).
    public func previewSpeak(
        _ text: String,
        config: ZeusConfig,
        fishAPIKey: String?
    ) async -> (engineLabel: String, latencyMs: Int, error: String?) {
        let label = config.voiceEngine.shortBadgeName
        let sentences = Self.splitIntoSentences(text)
        guard !sentences.isEmpty else { return (label, 0, "Nothing to speak.") }

        let request = Self.makeRequest(sentences: sentences, config: config, fishAPIKey: fishAPIKey)
        let route: VoiceRoute
        switch config.voiceEngine {
        case .fishS2Local: route = .fishS2Local
        case .kokoroLocal: route = .kokoroLocal
        case .chatterboxLocal: route = .chatterboxLocal
        case .fishStudioCloud, .fishRealtimeCloud, .fishLive3Agent:
            guard !request.fishAPIKey.isEmpty else {
                return (label, 0, FishAudioTTSError.missingAPIKey.localizedDescription)
            }
            route = .fishCloud
        case .systemApple:
            route = .kokoroLocal
        }
        let readiness = Self.currentReadiness(hasCloudKey: !request.fishAPIKey.isEmpty)
        guard Self.isReady(route, readiness) else {
            return (label, 0, "\(label) is not installed (model or MLX runtime missing).")
        }

        stop()
        let token = generation
        let clock = ContinuousClock()
        let startedAt = clock.now
        let failure: String? = await withCheckedContinuation { continuation in
            speechTask = Task { [weak self] in
                guard let self else {
                    continuation.resume(returning: "Voice engine was released.")
                    return
                }
                await self.run(request, routes: [route], token: token) { error in
                    continuation.resume(returning: error)
                }
            }
        }
        let elapsed = startedAt.duration(to: clock.now).components
        let latencyMs = Int(elapsed.seconds) * 1000 + Int(elapsed.attoseconds / 1_000_000_000_000_000)
        return (label, latencyMs, failure)
    }

    /// Preloads the selected local model so the first reply is not delayed by a cold load.
    public func warmup(config: ZeusConfig) {
        let readiness = Self.currentReadiness(hasCloudKey: false)
        switch config.voiceEngine {
        case .fishS2Local:
            if readiness.kokoro { warm(instantBackend, Self.kokoroModelID) }
            if readiness.fishS2 { warm(mlxBackend, Self.fishS2ModelID) }
        case .kokoroLocal, .systemApple:
            if readiness.kokoro { warm(instantBackend, Self.kokoroModelID) }
        case .chatterboxLocal:
            if readiness.chatterbox { warm(mlxBackend, Self.chatterboxModelID) }
        case .fishRealtimeCloud, .fishLive3Agent, .fishStudioCloud:
            break
        }
    }

    public func shutdown() async {
        stop()
        await mlxBackend.shutdown()
        await instantBackend.shutdown()
    }

    public nonisolated func shutdownSync() {
        mlxBackend.shutdownSync()
        instantBackend.shutdownSync()
    }

    public func stop() {
        generation += 1
        speechTask?.cancel()
        speechTask = nil
        player?.stop()
        finishPlayback()
        isActive = false
        onSpeakingStateChanged?(false)
    }

    // MARK: - Pipeline

    private func start(_ request: SpeechRequest, engine: VoiceEngineKind) {
        stop()
        let token = generation
        speechTask = Task { [weak self] in
            guard let self else { return }
            let readiness = Self.currentReadiness(hasCloudKey: !request.fishAPIKey.isEmpty)
            let warmed = await self.mlxBackend.isModelWarmed(Self.fishS2ModelID)
            let plan = Self.makePlan(engine: engine, readiness: readiness, fishS2Warmed: warmed)
            guard token == self.generation else { return }
            if plan.warmsFishS2 { self.warm(self.mlxBackend, Self.fishS2ModelID) }
            await self.run(request, routes: plan.routes, token: token, onStart: nil)
        }
    }

    /// Plays the first route that yields audio. `onStart` is called exactly once:
    /// with nil when audio starts, otherwise with the reason it never did.
    private func run(
        _ request: SpeechRequest,
        routes: [VoiceRoute],
        token: Int,
        onStart: ((String?) -> Void)?
    ) async {
        var report = onStart
        var started = false
        var failure = "No neural voice is available; showing captions only."
        let ledger = SpeechFileLedger()
        defer { ledger.close() }

        for route in routes where token == generation {
            do {
                for try await url in audioStream(for: route, request: request, ledger: ledger) {
                    guard token == generation else { break }
                    try await play(url) {
                        if !started {
                            started = true
                            isActive = true
                            onSpeakingStateChanged?(true)
                        }
                        report?(nil)
                        report = nil
                    }
                    ledger.discard(url)
                }
                if started { break }
            } catch {
                failure = error.localizedDescription
                speakerLog.error("Voice route failed: \(failure)")
                // Never restart a half-spoken reply in another voice.
                if started { break }
            }
        }

        guard token == generation else {
            report?("Speech was interrupted.")
            return
        }
        if started {
            isActive = false
            onSpeakingStateChanged?(false)
        } else {
            report?(failure)
            onSpeechUnavailable?(failure)
            onSpeakingStateChanged?(false)
        }
    }

    private func play(_ url: URL, onStart: () -> Void) async throws {
        let next = try AVAudioPlayer(contentsOf: url)
        next.delegate = playerDelegate
        var didPlay = false
        await withCheckedContinuation { continuation in
            player = next
            playbackContinuation = continuation
            didPlay = next.play()
            if didPlay {
                onStart()
            } else {
                finishPlayback()
            }
        }
        guard didPlay else {
            throw LocalMLXVoiceError.synthesisFailed("Audio output could not start.")
        }
    }

    private func playbackEnded(_ finished: ObjectIdentifier) {
        guard let player, ObjectIdentifier(player) == finished else { return }
        finishPlayback()
    }

    private func finishPlayback() {
        player = nil
        let continuation = playbackContinuation
        playbackContinuation = nil
        continuation?.resume()
    }

    private func warm(_ backend: LocalMLXVoiceBackend, _ modelID: String) {
        Task {
            do {
                try await backend.warmup(modelID: modelID)
                if modelID == Self.kokoroModelID {
                    try await Self.prime(backend)
                }
            } catch is CancellationError {
                return
            } catch {
                speakerLog.error("Voice warmup failed for \(modelID): \(error.localizedDescription)")
            }
        }
    }

    /// Kokoro's first synthesis takes seconds (phonemizer setup), later ones well under 100ms.
    /// Spend that cost during warmup on audio that is never played.
    nonisolated private static func prime(_ backend: LocalMLXVoiceBackend) async throws {
        let ledger = SpeechFileLedger()
        defer { ledger.close() }
        for try await url in await backend.synthesizeStream(
            modelID: kokoroModelID,
            text: "Ready.",
            voice: defaultVoice,
            speed: 1,
            stream: false
        ) {
            ledger.add(url)
        }
    }

    /// Synthesizes ahead of playback: chunk N+1 is produced while chunk N plays.
    private func audioStream(
        for route: VoiceRoute,
        request: SpeechRequest,
        ledger: SpeechFileLedger
    ) -> AsyncThrowingStream<URL, Error> {
        let primary = mlxBackend
        let instant = instantBackend
        let cloud = cloudClient
        // Fish S2 streams its own chunks, so it gets the whole reply at once.
        let segments = route == .fishS2Local ? [request.sentences.joined(separator: " ")] : request.sentences

        let synthesize: @Sendable (String) async throws -> AsyncThrowingStream<URL, Error> = { segment in
            switch route {
            case .fishS2Local, .chatterboxLocal:
                return await primary.synthesizeStream(
                    modelID: route == .fishS2Local ? Self.fishS2ModelID : Self.chatterboxModelID,
                    text: segment,
                    voice: request.voice,
                    speed: request.speed,
                    refAudioPath: request.referenceAudioPath,
                    refText: request.referenceText,
                    stream: route == .fishS2Local
                )
            case .kokoroLocal:
                return await instant.synthesizeStream(
                    modelID: Self.kokoroModelID,
                    text: segment,
                    voice: request.voice,
                    speed: request.speed,
                    stream: false
                )
            case .fishCloud:
                let url = try await cloud.synthesize(
                    text: segment,
                    apiKey: request.fishAPIKey,
                    model: request.fishModel,
                    referenceID: request.fishVoiceID
                )
                return AsyncThrowingStream { continuation in
                    continuation.yield(url)
                    continuation.finish()
                }
            }
        }

        return AsyncThrowingStream { continuation in
            let producer = Task.detached {
                do {
                    for segment in segments {
                        try Task.checkCancellation()
                        for try await url in try await synthesize(segment) {
                            ledger.add(url)
                            continuation.yield(url)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in producer.cancel() }
        }
    }

    // MARK: - Routing

    nonisolated static func makePlan(
        engine: VoiceEngineKind,
        readiness: VoiceReadiness,
        fishS2Warmed: Bool
    ) -> VoicePlan {
        var warmsFishS2 = false
        let preferred: [VoiceRoute]
        switch engine {
        case .fishS2Local:
            // Cold Fish S2 takes many seconds: answer with Kokoro now, warm Fish for next time.
            if readiness.fishS2 && !fishS2Warmed && readiness.kokoro {
                warmsFishS2 = true
                preferred = [.kokoroLocal, .fishS2Local]
            } else {
                preferred = [.fishS2Local, .kokoroLocal]
            }
        case .kokoroLocal, .systemApple:
            preferred = [.kokoroLocal]
        case .chatterboxLocal:
            preferred = [.chatterboxLocal, .kokoroLocal]
        case .fishStudioCloud, .fishRealtimeCloud, .fishLive3Agent:
            preferred = [.fishCloud, .kokoroLocal]
        }
        return VoicePlan(routes: preferred.filter { isReady($0, readiness) }, warmsFishS2: warmsFishS2)
    }

    nonisolated private static func isReady(_ route: VoiceRoute, _ readiness: VoiceReadiness) -> Bool {
        switch route {
        case .fishS2Local: readiness.fishS2
        case .kokoroLocal: readiness.kokoro
        case .chatterboxLocal: readiness.chatterbox
        case .fishCloud: readiness.cloudKey
        }
    }

    nonisolated private static func currentReadiness(hasCloudKey: Bool) -> VoiceReadiness {
        let status = LocalMLXVoiceBackend.inspectStatus(fishCloudKeyPresent: hasCloudKey)
        let hasRuntime = status.venvPythonPath != nil && status.workerScriptPath != nil
        return VoiceReadiness(
            fishS2: hasRuntime && status.fishS2Cached,
            kokoro: hasRuntime && status.kokoroCached,
            chatterbox: hasRuntime && status.chatterboxCached,
            cloudKey: hasCloudKey
        )
    }

    nonisolated private static func makeRequest(
        sentences: [String],
        config: ZeusConfig,
        fishAPIKey: String?
    ) -> SpeechRequest {
        SpeechRequest(
            sentences: sentences,
            voice: config.voiceName,
            speed: config.voiceSpeechRate,
            referenceAudioPath: config.voiceCustomReferenceAudioPath,
            referenceText: config.voiceCustomReferenceText,
            fishAPIKey: fishAPIKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            fishModel: config.fishAudioModel,
            fishVoiceID: config.fishAudioVoiceID
        )
    }

    // MARK: - Text

    nonisolated public static func splitIntoSentences(_ text: String) -> [String] {
        let cleaned = sanitizeForSpeech(text, maxChars: 1600)
        guard !cleaned.isEmpty else { return [] }

        // A terminator only ends a sentence before whitespace or the end, so "3.14" stays whole.
        var fragments: [String] = []
        var current = ""
        var sawTerminator = false
        for character in cleaned {
            if sawTerminator && character.isWhitespace {
                fragments.append(current)
                current = ""
                sawTerminator = false
                continue
            }
            current.append(character)
            if ".!?".contains(character) {
                sawTerminator = true
            } else if !"\"')]”’".contains(character) {
                sawTerminator = false
            }
        }
        if !current.isEmpty { fragments.append(current) }

        // Merge tiny fragments forward; a tiny tail joins the previous sentence.
        var sentences: [String] = []
        var pending = ""
        for fragment in fragments {
            pending = pending.isEmpty ? fragment : "\(pending) \(fragment)"
            if pending.count >= minSentenceLength {
                sentences.append(pending)
                pending = ""
            }
        }
        if !pending.isEmpty {
            if let last = sentences.popLast() {
                sentences.append("\(last) \(pending)")
            } else {
                sentences.append(pending)
            }
        }
        return sentences
    }

    /// Strips markdown formatting, code fences/backticks, URLs inside markdown links,
    /// and excessive whitespace before truncating cleanly at a word boundary.
    nonisolated public static func sanitizeForSpeech(_ text: String, maxChars: Int = 220) -> String {
        var output = text
        guard !output.isEmpty, maxChars > 0 else { return "" }

        // Replace markdown links `[label](url)` with `label`.
        if let linkRegex = try? NSRegularExpression(pattern: #"\[([^\]]+)\]\(([^)]+)\)"#) {
            let range = NSRange(output.startIndex..<output.endIndex, in: output)
            output = linkRegex.stringByReplacingMatches(in: output, range: range, withTemplate: "$1")
        }

        // Strip markdown headings, bold/italic markers, blockquotes, and inline code ticks.
        for token in ["```", "**", "__", "~~", "`"] {
            output = output.replacingOccurrences(of: token, with: "")
        }
        if let headingRegex = try? NSRegularExpression(pattern: #"(?m)^\s*(?:#{1,6}|>|[-*+])\s+"#) {
            let range = NSRange(output.startIndex..<output.endIndex, in: output)
            output = headingRegex.stringByReplacingMatches(in: output, range: range, withTemplate: "")
        }

        // Collapse newlines & repeated whitespace into single spaces.
        output = output
            .components(separatedBy: CharacterSet.whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard output.count > maxChars else { return output }

        let limitIndex = output.index(output.startIndex, offsetBy: maxChars)
        let prefix = String(output[..<limitIndex])
        if let lastSpace = prefix.lastIndex(of: " "), prefix.distance(from: prefix.startIndex, to: lastSpace) > maxChars / 2 {
            return String(prefix[..<lastSpace]) + "…"
        }
        return prefix + "…"
    }
}
