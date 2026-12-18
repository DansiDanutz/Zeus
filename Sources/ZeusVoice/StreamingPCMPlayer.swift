import AVFoundation
import Foundation
import os

private let pcmPlayerLog = Logger(subsystem: "com.danslab.zeus", category: "streaming-pcm-player")

/// Low-latency streaming PCM16 audio output engine for live bidirectional WebSocket sessions,
/// supporting instant barge-in queue flush via generation epochs.
public final class StreamingPCMPlayer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.danslab.zeus.streaming-pcm-player")
    private let callbackQueue = DispatchQueue(label: "com.danslab.zeus.streaming-pcm-callbacks")

    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var activeSampleRate: Double = 0
    private var playbackEpoch: UInt64 = 0
    private var queuedBuffers: Int = 0
    private var speakingHandler: (@Sendable (Bool) -> Void)?
    private var currentlySpeaking: Bool = false

    public init() {}

    public func setOnSpeakingChanged(_ handler: (@Sendable (Bool) -> Void)?) {
        queue.async { [weak self] in
            self?.speakingHandler = handler
        }
    }

    /// Converts mono signed 16-bit little-endian PCM bytes into a playable Float32 `AVAudioPCMBuffer`.
    public static func makeFloat32Buffer(pcm16 data: Data, sampleRate: Double) -> AVAudioPCMBuffer? {
        guard sampleRate > 0, !data.isEmpty, data.count % 2 == 0 else { return nil }
        let frameCount = data.count / MemoryLayout<Int16>.size
        guard frameCount > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)),
              let dest = buffer.floatChannelData?[0] else {
            return nil
        }

        buffer.frameLength = AVAudioFrameCount(frameCount)
        data.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            let scale: Float = 1.0 / 32768.0
            for i in 0..<frameCount {
                dest[i] = Float(Int16(littleEndian: samples[i])) * scale
            }
        }
        return buffer
    }

    public func enqueue(pcm16Data: Data, sampleRate: Int) {
        guard !pcm16Data.isEmpty, sampleRate > 0 else { return }
        let rate = Double(sampleRate)
        queue.async { [weak self] in
            guard let self else { return }
            guard let buffer = Self.makeFloat32Buffer(pcm16: pcm16Data, sampleRate: rate) else { return }
            guard self.ensureEngineStarted(sampleRate: rate), let player = self.player else { return }

            let epoch = self.playbackEpoch
            self.queuedBuffers += 1
            self.setSpeakingLocked(true)
            player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                self?.queue.async { [weak self] in
                    self?.handleBufferCompleted(epoch: epoch)
                }
            }
            if !player.isPlaying {
                player.play()
            }
        }
    }

    public func interruptAndFlush() {
        queue.sync {
            playbackEpoch &+= 1
            queuedBuffers = 0
            player?.stop()
            setSpeakingLocked(false)
        }
    }

    public func stop() {
        queue.sync {
            playbackEpoch &+= 1
            queuedBuffers = 0
            player?.stop()
            engine?.stop()
            engine = nil
            player = nil
            activeSampleRate = 0
            setSpeakingLocked(false)
        }
    }

    private func ensureEngineStarted(sampleRate: Double) -> Bool {
        if let engine, engine.isRunning, abs(activeSampleRate - sampleRate) < 1.0, player != nil {
            return true
        }
        player?.stop()
        engine?.stop()
        engine = nil
        player = nil
        activeSampleRate = 0

        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
            return false
        }
        let newEngine = AVAudioEngine()
        let newPlayer = AVAudioPlayerNode()
        newEngine.attach(newPlayer)
        newEngine.connect(newPlayer, to: newEngine.mainMixerNode, format: format)
        do {
            try newEngine.start()
        } catch {
            pcmPlayerLog.error("StreamingPCMPlayer failed to start: \(error.localizedDescription)")
            return false
        }
        engine = newEngine
        player = newPlayer
        activeSampleRate = sampleRate
        return true
    }

    private func handleBufferCompleted(epoch: UInt64) {
        guard epoch == playbackEpoch else { return }
        queuedBuffers = max(0, queuedBuffers - 1)
        if queuedBuffers == 0 {
            setSpeakingLocked(false)
        }
    }

    private func setSpeakingLocked(_ speaking: Bool) {
        guard speaking != currentlySpeaking else { return }
        currentlySpeaking = speaking
        guard let handler = speakingHandler else { return }
        callbackQueue.async {
            handler(speaking)
        }
    }
}
