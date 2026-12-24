import AppKit
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import os
import ScreenCaptureKit
import UniformTypeIdentifiers
import VideoToolbox
import ZeusCore

public enum ScreenCaptureError: Error, LocalizedError, Sendable {
    case permissionDenied
    case noDisplayAvailable
    case encodingFailed
    case captureFailed(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            "Screen & System Audio Recording permission is required."
        case .noDisplayAvailable:
            "No active display found for capture."
        case let .captureFailed(msg):
            "Screen capture failed: \(msg)"
        case .encodingFailed:
            "Failed to encode captured frame."
        }
    }
}

public struct CapturedFrame: @unchecked Sendable {
    public let geometry: DisplayGeometry
    public let imageData: Data
    public let mimeType: String
    public let cgImage: CGImage?
    public let thumbnail16x16: [UInt8]
    public let excludedAppCount: Int
    public let epoch: UInt64
    /// Monotonic start of an on-demand screenshot. Never stamp cached pixels at delivery.
    public let coldCaptureStartedAt: ContinuousClock.Instant?
    public let encodeMs: Double
    public let diffMs: Double

    public init(
        geometry: DisplayGeometry,
        imageData: Data,
        mimeType: String,
        cgImage: CGImage?,
        thumbnail16x16: [UInt8],
        excludedAppCount: Int = 0,
        epoch: UInt64 = 0,
        coldCaptureStartedAt: ContinuousClock.Instant? = nil,
        encodeMs: Double = 0,
        diffMs: Double = 0
    ) {
        self.geometry = geometry
        self.imageData = imageData
        self.mimeType = mimeType
        self.cgImage = cgImage
        self.thumbnail16x16 = thumbnail16x16
        self.excludedAppCount = excludedAppCount
        self.epoch = epoch
        self.coldCaptureStartedAt = coldCaptureStartedAt
        self.encodeMs = max(0, encodeMs)
        self.diffMs = max(0, diffMs)
    }

    /// Mean normalized pixel difference in [0.0, 1.0] against another frame thumbnail.
    public func normalizedDifference(from other: CapturedFrame) -> Double {
        let count = min(thumbnail16x16.count, other.thumbnail16x16.count)
        guard count > 0 else { return 1.0 }
        var total = 0
        for i in 0..<count {
            total += abs(Int(thumbnail16x16[i]) - Int(other.thumbnail16x16[i]))
        }
        return Double(total) / (Double(count) * 255.0)
    }
}

public protocol ScreenCapturing: Sendable {
    func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame
    func capture(maxDimension: Int, blackoutBundleIDs: [String], incognitoShieldEnabled: Bool) async throws -> CapturedFrame
    /// Marks the point immediately after an action changed the UI. A streaming
    /// capturer must not return a pre-action sample on the next capture.
    func invalidateCachedFrame() async
    /// Clears any lingering sample barrier at the start of an independent session.
    func clearFrameBarrier() async
    /// Returns the monotonically increasing sample epoch of the live stream (0 if non-streaming).
    func currentFrameEpoch() async -> UInt64
    /// Waits reactively on the live event clock until a changed UI settles or `maxWaitMs` expires,
    /// then lazily encodes the chosen frame.
    func waitForSettledFrame(
        afterEpoch: UInt64,
        maxWaitMs: Int,
        maxDimension: Int,
        blackoutBundleIDs: [String]
    ) async throws -> CapturedFrame
    func waitForSettledFrame(
        afterEpoch: UInt64,
        maxWaitMs: Int,
        maxDimension: Int,
        blackoutBundleIDs: [String],
        incognitoShieldEnabled: Bool
    ) async throws -> CapturedFrame
    func waitForSettledFrame(
        afterEpoch: UInt64,
        maxWaitMs: Int,
        maxDimension: Int,
        blackoutBundleIDs: [String],
        incognitoShieldEnabled: Bool,
        baselineLuma: [UInt8]?
    ) async throws -> CapturedFrame
    func latestNormalizedDifference(fromEpoch baselineEpoch: UInt64) async -> (delta: Double, changedTileFraction: Double)?
    func latestNormalizedDifference(fromLuma baselineLuma: [UInt8], afterEpoch: UInt64) async -> (delta: Double, changedTileFraction: Double)?
    func latestLumaFingerprint() async -> (luma: [UInt8], epoch: UInt64)?
}

public extension ScreenCapturing {
    func capture(maxDimension: Int, blackoutBundleIDs: [String], incognitoShieldEnabled: Bool) async throws -> CapturedFrame {
        try await capture(maxDimension: maxDimension, blackoutBundleIDs: blackoutBundleIDs)
    }
    func invalidateCachedFrame() async {}
    func clearFrameBarrier() async {}
    func currentFrameEpoch() async -> UInt64 { 0 }
    func latestNormalizedDifference(fromEpoch baselineEpoch: UInt64) async -> (delta: Double, changedTileFraction: Double)? {
        nil
    }
    func latestNormalizedDifference(fromLuma baselineLuma: [UInt8], afterEpoch: UInt64) async -> (delta: Double, changedTileFraction: Double)? {
        nil
    }
    func latestLumaFingerprint() async -> (luma: [UInt8], epoch: UInt64)? {
        nil
    }
    func waitForSettledFrame(
        afterEpoch: UInt64,
        maxWaitMs: Int,
        maxDimension: Int,
        blackoutBundleIDs: [String]
    ) async throws -> CapturedFrame {
        try await capture(maxDimension: maxDimension, blackoutBundleIDs: blackoutBundleIDs)
    }
    func waitForSettledFrame(
        afterEpoch: UInt64,
        maxWaitMs: Int,
        maxDimension: Int,
        blackoutBundleIDs: [String],
        incognitoShieldEnabled: Bool
    ) async throws -> CapturedFrame {
        try await waitForSettledFrame(
            afterEpoch: afterEpoch,
            maxWaitMs: maxWaitMs,
            maxDimension: maxDimension,
            blackoutBundleIDs: blackoutBundleIDs
        )
    }
    func waitForSettledFrame(
        afterEpoch: UInt64,
        maxWaitMs: Int,
        maxDimension: Int,
        blackoutBundleIDs: [String],
        incognitoShieldEnabled: Bool,
        baselineLuma: [UInt8]?
    ) async throws -> CapturedFrame {
        try await waitForSettledFrame(
            afterEpoch: afterEpoch,
            maxWaitMs: maxWaitMs,
            maxDimension: maxDimension,
            blackoutBundleIDs: blackoutBundleIDs,
            incognitoShieldEnabled: incognitoShieldEnabled
        )
    }
}

public final class ScreenCaptureKitDriver: ScreenCapturing, @unchecked Sendable {
    public init() {}

    public func capture(
        maxDimension: Int = 1280,
        blackoutBundleIDs: [String] = defaultPrivacyBlackoutBundleIDs
    ) async throws -> CapturedFrame {
        try await capture(
            maxDimension: maxDimension,
            blackoutBundleIDs: blackoutBundleIDs,
            displayID: nil,
            incognitoShieldEnabled: true
        )
    }

    public func capture(
        maxDimension: Int,
        blackoutBundleIDs: [String],
        incognitoShieldEnabled: Bool
    ) async throws -> CapturedFrame {
        try await capture(
            maxDimension: maxDimension,
            blackoutBundleIDs: blackoutBundleIDs,
            displayID: nil,
            incognitoShieldEnabled: incognitoShieldEnabled
        )
    }

    public func capture(
        maxDimension: Int = 1280,
        blackoutBundleIDs: [String] = defaultPrivacyBlackoutBundleIDs,
        displayID: UInt32?,
        incognitoShieldEnabled: Bool = true
    ) async throws -> CapturedFrame {
        let target = try await ScreenCaptureTargetBuilder.prepare(
            displayID: displayID,
            maxDimension: maxDimension,
            blackoutBundleIDs: blackoutBundleIDs,
            forStream: false,
            frameRate: 10,
            incognitoShieldEnabled: incognitoShieldEnabled
        )

        let cgImage: CGImage
        let startedAt = ContinuousClock.now
        do {
            cgImage = try await SCScreenshotManager.captureImage(
                contentFilter: target.filter,
                configuration: target.configuration
            )
        } catch {
            throw ScreenCaptureError.captureFailed(error.localizedDescription)
        }

        return try ScreenCaptureTargetBuilder.buildCapturedFrame(
            from: cgImage,
            baseGeometry: target.baseGeometry,
            excludedAppCount: target.excludedBlackoutAppCount,
            compressionQuality: 0.72,
            coldCaptureStartedAt: startedAt
        )
    }

    public static func currentPrimaryGeometry() -> DisplayGeometry {
        DisplayManager.primaryDisplay()
    }
}

/// Fixed-capacity FIFO ring buffer retaining the most recent screen samples.
public struct FrameRingBuffer<Element: Sendable>: Sendable {
    public let capacity: Int
    private var storage: [Element?]
    private var writeIndex: Int = 0
    public private(set) var count: Int = 0

    public init(capacity: Int) {
        let safeCapacity = max(1, capacity)
        self.capacity = safeCapacity
        self.storage = Array(repeating: nil, count: safeCapacity)
    }

    public var isEmpty: Bool { count == 0 }

    public mutating func append(_ element: Element) {
        storage[writeIndex] = element
        writeIndex = (writeIndex + 1) % capacity
        if count < capacity {
            count += 1
        }
    }

    public var latest: Element? {
        guard count > 0 else { return nil }
        let latestIndex = (writeIndex - 1 + capacity) % capacity
        return storage[latestIndex]
    }

    /// Returns buffered elements in chronological order (oldest first, newest last).
    public func allElements() -> [Element] {
        guard count > 0 else { return [] }
        let start = (writeIndex - count + capacity) % capacity
        var ordered: [Element] = []
        ordered.reserveCapacity(count)
        for offset in 0..<count {
            let index = (start + offset) % capacity
            if let element = storage[index] {
                ordered.append(element)
            }
        }
        return ordered
    }

    public mutating func removeAll() {
        storage = Array(repeating: nil, count: capacity)
        writeIndex = 0
        count = 0
    }
}

/// Warm low-latency `SCStream` capture pipeline backed by a bounded ring buffer.
/// Excludes Zeus HUD and `privacyBlackoutBundleIDs` at the compositor level and falls back
/// cleanly to `SCScreenshotManager.captureImage` when the stream has not yielded a frame or stops.
public actor LiveScreenStream: ScreenCapturing {
    public struct Configuration: Sendable, Equatable {
        public let displayID: UInt32?
        public let maxDimension: Int
        public let blackoutBundleIDs: [String]
        public let frameRate: Int
        public let compressionQuality: Double
        public let incognitoShieldEnabled: Bool

        public init(
            displayID: UInt32? = nil,
            maxDimension: Int = 1280,
            blackoutBundleIDs: [String] = defaultPrivacyBlackoutBundleIDs,
            frameRate: Int = 20,
            compressionQuality: Double = 0.72,
            incognitoShieldEnabled: Bool = true
        ) {
            self.displayID = displayID
            self.maxDimension = maxDimension
            self.blackoutBundleIDs = blackoutBundleIDs
            self.frameRate = max(1, min(60, frameRate))
            self.compressionQuality = min(max(compressionQuality, 0.05), 1.0)
            self.incognitoShieldEnabled = incognitoShieldEnabled
        }
    }

    public struct StreamStatus: Sendable, Equatable {
        public let isRunning: Bool
        public let bufferedCount: Int
        public let totalFramesReceived: UInt64
        public let lastErrorDescription: String?
    }

    private final class StreamOutputRelay: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
        private struct RelayState: Sendable {
            var buffer: FrameRingBuffer<RawFrameSample>
            var nextSampleID: UInt64 = 1
            var totalReceived: UInt64 = 0
            var lastErrorDescription: String?
            var lastDiffMs: Double = 0
            var excludedAppCount: Int
            var isSuspendedForFilterRefresh: Bool = false
            var minAcceptedPTS: CMTime = .invalid
            var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
        }

        private let stateLock: OSAllocatedUnfairLock<RelayState>
        private let baseGeometry: DisplayGeometry

        init(ringCapacity: Int, baseGeometry: DisplayGeometry, excludedAppCount: Int) {
            self.stateLock = OSAllocatedUnfairLock(
                initialState: RelayState(
                    buffer: FrameRingBuffer<RawFrameSample>(capacity: ringCapacity),
                    excludedAppCount: excludedAppCount
                )
            )
            self.baseGeometry = baseGeometry
            super.init()
        }

        func stream(
            _ stream: SCStream,
            didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
            of type: SCStreamOutputType
        ) {
            guard type == .screen,
                  CMSampleBufferIsValid(sampleBuffer),
                  CMSampleBufferDataIsReady(sampleBuffer) else {
                return
            }

            if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
               let first = attachments.first,
               let rawStatus = first[.status] as? Int,
               let status = SCFrameStatus(rawValue: rawStatus) {
                guard status == .complete || status == .started else {
                    return
                }
            }

            let samplePTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            let allowedBeforeDecode = stateLock.withLock { state in
                ScreenCaptureUtilities.shouldAcceptStreamSample(
                    isSuspended: state.isSuspendedForFilterRefresh,
                    samplePTS: samplePTS,
                    minAcceptedPTS: state.minAcceptedPTS
                )
            }
            guard allowedBeforeDecode else {
                return
            }

            guard let cgImage = ScreenCaptureUtilities.cgImage(from: sampleBuffer) else {
                return
            }

            // Compute fast 160x100 luma fingerprint directly without JPEG encoding inside callback.
            let diffStart = ContinuousClock.now
            let luma = FrameLumaFingerprint.compute(from: cgImage)
            let geom = baseGeometry

            let resumedWaiters: [CheckedContinuation<Void, Never>] = stateLock.withLock { state in
                // Re-check under the lock in case beginFilterRefresh() fired during decode/luma.
                guard ScreenCaptureUtilities.shouldAcceptStreamSample(
                    isSuspended: state.isSuspendedForFilterRefresh,
                    samplePTS: samplePTS,
                    minAcceptedPTS: state.minAcceptedPTS
                ) else {
                    return []
                }
                let delta: Double
                if let prev = state.buffer.latest {
                    delta = FrameLumaFingerprint.normalizedMeanAbsoluteDifference(prev.luma, luma)
                } else {
                    delta = 1.0
                }
                let diffMs = diffStart.elapsedMilliseconds
                let sample = RawFrameSample(
                    epoch: state.nextSampleID,
                    timestamp: .now,
                    cgImage: cgImage,
                    baseGeometry: geom,
                    luma: luma,
                    deltaFromPrevious: delta,
                    excludedAppCount: state.excludedAppCount
                )
                state.nextSampleID &+= 1
                state.totalReceived &+= 1
                state.lastDiffMs = diffMs
                state.buffer.append(sample)
                state.lastErrorDescription = nil
                let pending = Array(state.waiters.values)
                state.waiters.removeAll()
                return pending
            }
            for waiter in resumedWaiters {
                waiter.resume()
            }
        }

        func stream(_ stream: SCStream, didStopWithError error: any Error) {
            let desc = error.localizedDescription
            let resumedWaiters: [CheckedContinuation<Void, Never>] = stateLock.withLock { state in
                state.lastErrorDescription = desc
                let pending = Array(state.waiters.values)
                state.waiters.removeAll()
                return pending
            }
            for waiter in resumedWaiters {
                waiter.resume()
            }
        }

        func seedForTesting(_ sample: RawFrameSample) {
            stateLock.withLock { state in
                state.buffer.append(sample)
                state.nextSampleID = sample.epoch + 1
                state.totalReceived = 1
            }
        }

        func appendForTesting(_ sample: RawFrameSample) {
            let resumedWaiters: [CheckedContinuation<Void, Never>] = stateLock.withLock { state in
                state.buffer.append(sample)
                state.nextSampleID = max(state.nextSampleID, sample.epoch + 1)
                state.totalReceived &+= 1
                let pending = Array(state.waiters.values)
                state.waiters.removeAll()
                return pending
            }
            for waiter in resumedWaiters {
                waiter.resume()
            }
        }

        func latestSample() -> RawFrameSample? {
            stateLock.withLock { $0.buffer.latest }
        }

        func currentEpoch() -> UInt64 {
            stateLock.withLock { state in
                state.nextSampleID > 1 ? (state.nextSampleID - 1) : 0
            }
        }

        func lastDiffMs() -> Double {
            stateLock.withLock { $0.lastDiffMs }
        }

        func samples(afterEpoch epoch: UInt64) -> [RawFrameSample] {
            stateLock.withLock { state in
                state.buffer.allElements().filter { $0.epoch > epoch }
            }
        }

        func sample(atOrBeforeEpoch epoch: UInt64) -> RawFrameSample? {
            stateLock.withLock { state in
                state.buffer.allElements().last(where: { $0.epoch <= epoch })
            }
        }

        func baselineAndLatestSamples(baselineEpoch: UInt64) -> (baseline: RawFrameSample, latest: RawFrameSample)? {
            guard baselineEpoch > 0 else { return nil }
            return stateLock.withLock { state in
                let all = state.buffer.allElements()
                guard let latest = all.last, latest.epoch > baselineEpoch else { return nil }
                let baseline = all.first(where: { $0.epoch == baselineEpoch })
                    ?? all.last(where: { $0.epoch <= baselineEpoch })
                    ?? all.first
                guard let baseline, baseline.epoch < latest.epoch else { return nil }
                return (baseline, latest)
            }
        }

        func waitForSampleSignal(afterEpoch knownEpoch: UInt64, timeoutMs: Int) async {
            let alreadyReady = stateLock.withLock { state in
                state.lastErrorDescription != nil || (state.nextSampleID - 1) > knownEpoch
            }
            if alreadyReady { return }

            let token = UUID()
            let timeoutTask = Task {
                try? await Task.sleep(for: .milliseconds(max(1, timeoutMs)))
                self.cancelWaiter(token: token)
            }
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let resumeNow = stateLock.withLock { state -> Bool in
                        if state.lastErrorDescription != nil || (state.nextSampleID - 1) > knownEpoch || Task.isCancelled {
                            return true
                        }
                        state.waiters[token] = continuation
                        return false
                    }
                    if resumeNow {
                        continuation.resume()
                    }
                }
            } onCancel: {
                self.cancelWaiter(token: token)
            }
            timeoutTask.cancel()
        }

        func cancelWaiter(token: UUID) {
            let cont = stateLock.withLock { state in
                state.waiters.removeValue(forKey: token)
            }
            cont?.resume()
        }

        func snapshotStatus(isRunning: Bool) -> StreamStatus {
            stateLock.withLock { state in
                StreamStatus(
                    isRunning: isRunning && state.lastErrorDescription == nil,
                    bufferedCount: state.buffer.count,
                    totalFramesReceived: state.totalReceived,
                    lastErrorDescription: state.lastErrorDescription
                )
            }
        }

        func lastError() -> String? {
            stateLock.withLock { $0.lastErrorDescription }
        }

        func beginFilterRefresh() {
            let resumedWaiters: [CheckedContinuation<Void, Never>] = stateLock.withLock { state in
                state.isSuspendedForFilterRefresh = true
                state.buffer.removeAll()
                let pending = Array(state.waiters.values)
                state.waiters.removeAll()
                return pending
            }
            for waiter in resumedWaiters {
                waiter.resume()
            }
        }

        func endFilterRefresh(excludedAppCount: Int, minAcceptedPTS: CMTime) {
            let resumedWaiters: [CheckedContinuation<Void, Never>] = stateLock.withLock { state in
                state.excludedAppCount = excludedAppCount
                state.minAcceptedPTS = minAcceptedPTS
                state.buffer.removeAll()
                state.isSuspendedForFilterRefresh = false
                let pending = Array(state.waiters.values)
                state.waiters.removeAll()
                return pending
            }
            for waiter in resumedWaiters {
                waiter.resume()
            }
        }

        func clear() {
            let resumedWaiters: [CheckedContinuation<Void, Never>] = stateLock.withLock { state in
                state.buffer.removeAll()
                state.lastErrorDescription = nil
                let pending = Array(state.waiters.values)
                state.waiters.removeAll()
                return pending
            }
            for waiter in resumedWaiters {
                waiter.resume()
            }
        }
    }

    public let ringCapacity: Int
    private let fallbackCapture: @Sendable (_ maxDimension: Int, _ blackoutBundleIDs: [String], _ displayID: UInt32?, _ incognitoShieldEnabled: Bool) async throws -> CapturedFrame
    private let excludedWindowIDsProvider: @Sendable (_ blackoutBundleIDs: [String], _ incognitoShieldEnabled: Bool) -> Set<CGWindowID>
    private let privacyWindowIDsProviderForAppFilter: (@Sendable (_ incognitoShieldEnabled: Bool) -> Set<CGWindowID>)?
    private let excludedAppPIDsProviderForAppFilter: (@Sendable (_ blackoutBundleIDs: [String]) -> Set<pid_t>)?
    private let sampleQueue = DispatchQueue(label: "dev.danslab.zeus.live-stream", qos: .userInteractive)

    private struct UncheckedStreamBox: @unchecked Sendable {
        let stream: SCStream
    }

    private var streamBox: UncheckedStreamBox?
    private var relay: StreamOutputRelay?
    private var lifecycleGeneration: UInt64 = 0
    private var activeConfiguration: Configuration
    private var activeExcludedWindowIDs: Set<CGWindowID> = []
    private var activeFilterUsesAppExclusion: Bool = false
    private var activeExcludedAppPIDs: Set<pid_t> = []
    private var cachedSampleID: UInt64?
    private var cachedMaxDimension: Int = 1280
    private var cachedFrame: CapturedFrame?
    private var stalledEpoch: UInt64?

    private var stalenessThreshold: Duration = .milliseconds(1500)

    var hasCachedFrameOrBarrier: Bool { cachedFrame != nil || cachedSampleID != nil }
    var isStalled: Bool { stalledEpoch != nil }

    func seedForTesting(_ sample: RawFrameSample, stalenessThreshold: Duration) {
        precondition(relay == nil)
        let seeded = StreamOutputRelay(
            ringCapacity: ringCapacity, baseGeometry: sample.baseGeometry, excludedAppCount: sample.excludedAppCount
        )
        seeded.seedForTesting(sample)
        relay = seeded
        stalledEpoch = nil
        self.stalenessThreshold = stalenessThreshold
    }

    func appendForTesting(_ sample: RawFrameSample) {
        relay?.appendForTesting(sample)
    }

    private func captureAfterStall(stalledEpoch epoch: UInt64, maxDimension: Int) async throws -> CapturedFrame {
        cachedFrame = nil
        cachedSampleID = nil
        stalledEpoch = max(stalledEpoch ?? 0, epoch)
        return try await fallbackCapture(
            maxDimension, activeConfiguration.blackoutBundleIDs,
            activeConfiguration.displayID, activeConfiguration.incognitoShieldEnabled
        )
    }

    public init(
        ringCapacity: Int = 16,
        fallbackDriver: ScreenCaptureKitDriver = ScreenCaptureKitDriver()
    ) {
        self.ringCapacity = max(1, ringCapacity)
        self.fallbackCapture = { maxDimension, blackoutBundleIDs, displayID, incognitoShieldEnabled in
            try await fallbackDriver.capture(
                maxDimension: maxDimension,
                blackoutBundleIDs: blackoutBundleIDs,
                displayID: displayID,
                incognitoShieldEnabled: incognitoShieldEnabled
            )
        }
        self.excludedWindowIDsProvider = { blackoutBundleIDs, incognitoShieldEnabled in
            ScreenCaptureUtilities.currentExcludedWindowIDs(
                blackoutBundleIDs: blackoutBundleIDs,
                incognitoShieldEnabled: incognitoShieldEnabled
            )
        }
        self.privacyWindowIDsProviderForAppFilter = { incognitoShieldEnabled in
            ScreenCaptureUtilities.currentPrivacyExcludedWindowIDs(
                incognitoShieldEnabled: incognitoShieldEnabled
            )
        }
        self.excludedAppPIDsProviderForAppFilter = { blackoutBundleIDs in
            ScreenCaptureUtilities.currentExcludedAppPIDs(
                blackoutBundleIDs: blackoutBundleIDs
            )
        }
        self.activeConfiguration = Configuration()
    }

    public init(
        ringCapacity: Int,
        fallbackCapture: @escaping @Sendable (_ maxDimension: Int, _ blackoutBundleIDs: [String], _ displayID: UInt32?) async throws -> CapturedFrame
    ) {
        self.ringCapacity = max(1, ringCapacity)
        self.fallbackCapture = { maxDimension, blackoutBundleIDs, displayID, _ in
            try await fallbackCapture(maxDimension, blackoutBundleIDs, displayID)
        }
        self.excludedWindowIDsProvider = { blackoutBundleIDs, incognitoShieldEnabled in
            ScreenCaptureUtilities.currentExcludedWindowIDs(
                blackoutBundleIDs: blackoutBundleIDs,
                incognitoShieldEnabled: incognitoShieldEnabled
            )
        }
        self.privacyWindowIDsProviderForAppFilter = { incognitoShieldEnabled in
            ScreenCaptureUtilities.currentPrivacyExcludedWindowIDs(
                incognitoShieldEnabled: incognitoShieldEnabled
            )
        }
        self.excludedAppPIDsProviderForAppFilter = { blackoutBundleIDs in
            ScreenCaptureUtilities.currentExcludedAppPIDs(
                blackoutBundleIDs: blackoutBundleIDs
            )
        }
        self.activeConfiguration = Configuration()
    }

    public init(
        ringCapacity: Int,
        privacyWindowIDsProvider: @escaping @Sendable (_ incognitoShieldEnabled: Bool) -> Set<CGWindowID>,
        fallbackCapture: @escaping @Sendable (_ maxDimension: Int, _ blackoutBundleIDs: [String], _ displayID: UInt32?, _ incognitoShieldEnabled: Bool) async throws -> CapturedFrame
    ) {
        self.ringCapacity = max(1, ringCapacity)
        self.excludedWindowIDsProvider = { _, incognitoShieldEnabled in
            privacyWindowIDsProvider(incognitoShieldEnabled)
        }
        self.privacyWindowIDsProviderForAppFilter = nil
        self.excludedAppPIDsProviderForAppFilter = nil
        self.fallbackCapture = fallbackCapture
        self.activeConfiguration = Configuration()
    }

    public init(
        ringCapacity: Int,
        excludedWindowIDsProvider: @escaping @Sendable (_ blackoutBundleIDs: [String], _ incognitoShieldEnabled: Bool) -> Set<CGWindowID>,
        fallbackCapture: @escaping @Sendable (_ maxDimension: Int, _ blackoutBundleIDs: [String], _ displayID: UInt32?, _ incognitoShieldEnabled: Bool) async throws -> CapturedFrame
    ) {
        self.ringCapacity = max(1, ringCapacity)
        self.excludedWindowIDsProvider = excludedWindowIDsProvider
        self.privacyWindowIDsProviderForAppFilter = nil
        self.excludedAppPIDsProviderForAppFilter = nil
        self.fallbackCapture = fallbackCapture
        self.activeConfiguration = Configuration()
    }

    public func status() -> StreamStatus {
        guard let relay else {
            return StreamStatus(
                isRunning: false,
                bufferedCount: 0,
                totalFramesReceived: 0,
                lastErrorDescription: nil
            )
        }
        return relay.snapshotStatus(isRunning: streamBox != nil)
    }

    public func start(
        displayID: UInt32? = nil,
        maxDimension: Int = 1280,
        blackoutBundleIDs: [String] = defaultPrivacyBlackoutBundleIDs,
        frameRate: Int = 20,
        compressionQuality: Double = 0.72,
        incognitoShieldEnabled: Bool = true
    ) async throws {
        await stop()
        lifecycleGeneration &+= 1
        let startGeneration = lifecycleGeneration

        let config = Configuration(
            displayID: displayID,
            maxDimension: maxDimension,
            blackoutBundleIDs: blackoutBundleIDs,
            frameRate: frameRate,
            compressionQuality: compressionQuality,
            incognitoShieldEnabled: incognitoShieldEnabled
        )
        activeConfiguration = config

        let baselineAppPIDs = excludedAppPIDsProviderForAppFilter?(config.blackoutBundleIDs) ?? []
        let target = try await ScreenCaptureTargetBuilder.prepare(
            displayID: config.displayID,
            maxDimension: config.maxDimension,
            blackoutBundleIDs: config.blackoutBundleIDs,
            forStream: true,
            frameRate: config.frameRate,
            incognitoShieldEnabled: config.incognitoShieldEnabled
        )

        guard lifecycleGeneration == startGeneration else {
            return
        }

        let newRelay = StreamOutputRelay(
            ringCapacity: ringCapacity,
            baseGeometry: target.baseGeometry,
            excludedAppCount: target.excludedBlackoutAppCount
        )
        let newStreamBox = UncheckedStreamBox(stream: SCStream(
            filter: target.filter,
            configuration: target.configuration,
            delegate: newRelay
        ))

        do {
            try newStreamBox.stream.addStreamOutput(newRelay, type: .screen, sampleHandlerQueue: sampleQueue)
            try await newStreamBox.stream.startCapture()
        } catch {
            try? newStreamBox.stream.removeStreamOutput(newRelay, type: .screen)
            newRelay.clear()
            throw ScreenCaptureError.captureFailed(error.localizedDescription)
        }

        guard lifecycleGeneration == startGeneration else {
            try? newStreamBox.stream.removeStreamOutput(newRelay, type: .screen)
            newRelay.clear()
            try? await newStreamBox.stream.stopCapture()
            return
        }

        self.relay = newRelay
        self.streamBox = newStreamBox
        self.activeExcludedWindowIDs = target.excludedWindowIDs
        self.activeFilterUsesAppExclusion = target.usesAppExclusion
        self.activeExcludedAppPIDs = baselineAppPIDs.isEmpty ? target.excludedAppPIDs : baselineAppPIDs
        self.cachedSampleID = nil
        self.cachedMaxDimension = config.maxDimension
        self.cachedFrame = nil
        self.stalledEpoch = nil
    }

    /// Detects newly opened/closed blackout-app, private, or vault windows (or changes to
    /// `blackoutBundleIDs` / `incognitoShieldEnabled`) and updates the live `SCContentFilter`
    /// before any frame is returned. Returns `true` when refreshed.
    private func refreshPrivacyFilterIfNeeded(
        blackoutBundleIDs: [String],
        incognitoShieldEnabled: Bool
    ) async throws -> Bool {
        let blackoutChanged = Set(blackoutBundleIDs.map { $0.lowercased() }) != Set(activeConfiguration.blackoutBundleIDs.map { $0.lowercased() })
        let shieldChanged = incognitoShieldEnabled != activeConfiguration.incognitoShieldEnabled
        let shouldRefresh: Bool
        let liveIDs: Set<CGWindowID>
        if activeFilterUsesAppExclusion,
           streamBox != nil,
           let privacyProvider = privacyWindowIDsProviderForAppFilter,
           let appPIDsProvider = excludedAppPIDsProviderForAppFilter {
            let livePrivacyIDs = privacyProvider(incognitoShieldEnabled)
            let liveAppPIDs = appPIDsProvider(blackoutBundleIDs)
            shouldRefresh = ScreenCaptureUtilities.needsPrivacyFilterRefresh(
                filterUsesAppExclusion: true,
                blackoutChanged: blackoutChanged,
                shieldChanged: shieldChanged,
                livePrivacyWindowIDs: livePrivacyIDs,
                liveExcludedAppPIDs: liveAppPIDs,
                activeExcludedAppPIDs: activeExcludedAppPIDs,
                liveExcludedWindowIDs: [],
                activeExcludedWindowIDs: activeExcludedWindowIDs
            )
            liveIDs = []
        } else {
            liveIDs = excludedWindowIDsProvider(blackoutBundleIDs, incognitoShieldEnabled)
            shouldRefresh = ScreenCaptureUtilities.needsPrivacyFilterRefresh(
                filterUsesAppExclusion: false,
                blackoutChanged: blackoutChanged,
                shieldChanged: shieldChanged,
                livePrivacyWindowIDs: [],
                liveExcludedAppPIDs: [],
                activeExcludedAppPIDs: activeExcludedAppPIDs,
                liveExcludedWindowIDs: liveIDs,
                activeExcludedWindowIDs: activeExcludedWindowIDs
            )
        }
        guard shouldRefresh else {
            return false
        }
        cachedFrame = nil
        cachedSampleID = nil
        stalledEpoch = nil
        relay?.beginFilterRefresh()
        if let activeStream = streamBox?.stream {
            do {
                let baselineAppPIDs = excludedAppPIDsProviderForAppFilter?(blackoutBundleIDs) ?? []
                let target = try await ScreenCaptureTargetBuilder.prepare(
                    displayID: activeConfiguration.displayID,
                    maxDimension: activeConfiguration.maxDimension,
                    blackoutBundleIDs: blackoutBundleIDs,
                    forStream: true,
                    frameRate: activeConfiguration.frameRate,
                    incognitoShieldEnabled: incognitoShieldEnabled
                )
                try await activeStream.updateContentFilter(target.filter)
                let cutoffPTS = CMClockGetTime(CMClockGetHostTimeClock())
                activeConfiguration = Configuration(
                    displayID: activeConfiguration.displayID,
                    maxDimension: activeConfiguration.maxDimension,
                    blackoutBundleIDs: blackoutBundleIDs,
                    frameRate: activeConfiguration.frameRate,
                    compressionQuality: activeConfiguration.compressionQuality,
                    incognitoShieldEnabled: incognitoShieldEnabled
                )
                activeExcludedWindowIDs = target.excludedWindowIDs
                activeFilterUsesAppExclusion = target.usesAppExclusion
                activeExcludedAppPIDs = baselineAppPIDs.isEmpty ? target.excludedAppPIDs : baselineAppPIDs
                relay?.endFilterRefresh(
                    excludedAppCount: target.excludedBlackoutAppCount,
                    minAcceptedPTS: cutoffPTS
                )
            } catch {
                // Never leave an unfiltered live stream running after a failed privacy refresh.
                await stop()
                throw error
            }
        } else {
            activeConfiguration = Configuration(
                displayID: activeConfiguration.displayID,
                maxDimension: activeConfiguration.maxDimension,
                blackoutBundleIDs: blackoutBundleIDs,
                frameRate: activeConfiguration.frameRate,
                compressionQuality: activeConfiguration.compressionQuality,
                incognitoShieldEnabled: incognitoShieldEnabled
            )
            activeExcludedWindowIDs = liveIDs
            activeFilterUsesAppExclusion = false
            activeExcludedAppPIDs = []
        }
        return true
    }

    public func currentFrameEpoch() async -> UInt64 {
        relay?.currentEpoch() ?? 0
    }

    public func latestNormalizedDifference(
        fromEpoch baselineEpoch: UInt64
    ) async -> (delta: Double, changedTileFraction: Double)? {
        guard streamBox != nil,
              let activeRelay = relay,
              activeRelay.lastError() == nil,
              let pair = activeRelay.baselineAndLatestSamples(baselineEpoch: baselineEpoch) else {
            return nil
        }
        let delta = FrameLumaFingerprint.normalizedMeanAbsoluteDifference(pair.baseline.luma, pair.latest.luma)
        let tiles = FrameLumaFingerprint.tileChangeFraction(pair.baseline.luma, pair.latest.luma)
        return (delta, tiles)
    }

    static func computeNormalizedDifference(
        baselineLuma: [UInt8],
        latestSample: RawFrameSample?,
        afterEpoch: UInt64
    ) -> (delta: Double, changedTileFraction: Double)? {
        guard let latest = latestSample, latest.epoch > afterEpoch else { return nil }
        let delta = FrameLumaFingerprint.effectiveMeanAbsoluteDifference(baselineLuma, latest.luma)
        let tiles = FrameLumaFingerprint.tileChangeFraction(baselineLuma, latest.luma)
        return (delta, tiles)
    }

    public func latestNormalizedDifference(
        fromLuma baselineLuma: [UInt8],
        afterEpoch: UInt64
    ) async -> (delta: Double, changedTileFraction: Double)? {
        guard streamBox != nil,
              let activeRelay = relay,
              activeRelay.lastError() == nil else {
            return nil
        }
        return Self.computeNormalizedDifference(
            baselineLuma: baselineLuma,
            latestSample: activeRelay.latestSample(),
            afterEpoch: afterEpoch
        )
    }

    public func latestLumaFingerprint() async -> (luma: [UInt8], epoch: UInt64)? {
        guard streamBox != nil,
              let activeRelay = relay,
              activeRelay.lastError() == nil,
              let latest = activeRelay.latestSample() else {
            return nil
        }
        return (latest.luma, latest.epoch)
    }

    public func latestFrame() async throws -> CapturedFrame {
        try await latestFrame(
            targetMaxDimension: activeConfiguration.maxDimension,
            blackoutBundleIDs: activeConfiguration.blackoutBundleIDs,
            incognitoShieldEnabled: activeConfiguration.incognitoShieldEnabled
        )
    }

    private func latestFrame(
        targetMaxDimension: Int,
        blackoutBundleIDs: [String],
        incognitoShieldEnabled: Bool
    ) async throws -> CapturedFrame {
        let refreshed = try await refreshPrivacyFilterIfNeeded(
            blackoutBundleIDs: blackoutBundleIDs,
            incognitoShieldEnabled: incognitoShieldEnabled
        )
        let resolvedDim = max(64, min(targetMaxDimension, activeConfiguration.maxDimension))
        let quality = resolvedDim <= 1024 ? min(activeConfiguration.compressionQuality, 0.65) : activeConfiguration.compressionQuality

        if let activeRelay = relay {
            if activeRelay.lastError() != nil {
                await stop()
            } else {
                // Allow a short reactive wait for the initial (or post-filter-refresh) SCStream frame.
                if activeRelay.latestSample() == nil {
                    await activeRelay.waitForSampleSignal(
                        afterEpoch: activeRelay.currentEpoch(),
                        timeoutMs: refreshed ? 200 : 140
                    )
                }

                if activeRelay.lastError() != nil {
                    await stop()
                } else {
                    // Respect any post-action barrier or stalled epoch reactively, then return the latest
                    // healthy stream frame (even if desktop pixels were idle) instead of falling back to slow
                    // cold screenshot capture.
                    let barrierEpoch = max(cachedSampleID ?? 0, stalledEpoch ?? 0)
                    if barrierEpoch > 0, activeRelay.currentEpoch() <= barrierEpoch {
                        await activeRelay.waitForSampleSignal(afterEpoch: barrierEpoch, timeoutMs: 80)
                    }

                    if let sample = activeRelay.latestSample() {
                        if let stalled = stalledEpoch {
                            if sample.epoch <= stalled {
                                return try await captureAfterStall(stalledEpoch: stalled, maxDimension: resolvedDim)
                            }
                            stalledEpoch = nil
                        } else if let seenID = cachedSampleID, activeRelay.currentEpoch() <= seenID,
                                  sample.timestamp.duration(to: .now) > stalenessThreshold {
                            return try await captureAfterStall(stalledEpoch: sample.epoch, maxDimension: resolvedDim)
                        }
                        if let cached = cachedFrame, sample.epoch == cachedSampleID, cachedMaxDimension == resolvedDim {
                            return cached
                        }
                        let scaledImage = ScreenCaptureUtilities.downscale(sample.cgImage, maxDimension: resolvedDim)
                        let frame = try ScreenCaptureTargetBuilder.buildCapturedFrame(
                            from: scaledImage,
                            baseGeometry: sample.baseGeometry,
                            excludedAppCount: sample.excludedAppCount,
                            compressionQuality: quality,
                            epoch: sample.epoch,
                            diffMs: activeRelay.lastDiffMs()
                        )
                        cachedSampleID = sample.epoch
                        cachedMaxDimension = resolvedDim
                        cachedFrame = frame
                        return frame
                    }
                }
            }
        }

        return try await fallbackCapture(
            resolvedDim,
            activeConfiguration.blackoutBundleIDs,
            activeConfiguration.displayID,
            incognitoShieldEnabled
        )
    }

    public func waitForSettledFrame(
        afterEpoch: UInt64,
        maxWaitMs: Int,
        maxDimension: Int,
        blackoutBundleIDs: [String]
    ) async throws -> CapturedFrame {
        try await waitForSettledFrame(
            afterEpoch: afterEpoch,
            maxWaitMs: maxWaitMs,
            maxDimension: maxDimension,
            blackoutBundleIDs: blackoutBundleIDs,
            incognitoShieldEnabled: activeConfiguration.incognitoShieldEnabled
        )
    }

    public func waitForSettledFrame(
        afterEpoch: UInt64,
        maxWaitMs: Int,
        maxDimension: Int,
        blackoutBundleIDs: [String],
        incognitoShieldEnabled: Bool
    ) async throws -> CapturedFrame {
        try await waitForSettledFrame(
            afterEpoch: afterEpoch,
            maxWaitMs: maxWaitMs,
            maxDimension: maxDimension,
            blackoutBundleIDs: blackoutBundleIDs,
            incognitoShieldEnabled: incognitoShieldEnabled,
            baselineLuma: nil
        )
    }

    public func waitForSettledFrame(
        afterEpoch: UInt64,
        maxWaitMs: Int,
        maxDimension: Int,
        blackoutBundleIDs: [String],
        incognitoShieldEnabled: Bool,
        baselineLuma: [UInt8]?
    ) async throws -> CapturedFrame {
        let refreshed = try await refreshPrivacyFilterIfNeeded(
            blackoutBundleIDs: blackoutBundleIDs,
            incognitoShieldEnabled: incognitoShieldEnabled
        )
        guard !refreshed,
              let activeRelay = relay,
              activeRelay.lastError() == nil,
              maxDimension <= activeConfiguration.maxDimension,
              Set(activeConfiguration.blackoutBundleIDs) == Set(blackoutBundleIDs) else {
            return try await capture(
                maxDimension: maxDimension,
                blackoutBundleIDs: blackoutBundleIDs,
                incognitoShieldEnabled: incognitoShieldEnabled
            )
        }

        let resolvedDim = max(64, min(maxDimension, activeConfiguration.maxDimension))
        let quality = resolvedDim <= 1024 ? min(activeConfiguration.compressionQuality, 0.65) : activeConfiguration.compressionQuality

        let start = ContinuousClock.now
        let resolvedBaselineLuma = baselineLuma
            ?? activeRelay.sample(atOrBeforeEpoch: afterEpoch)?.luma
            ?? activeRelay.latestSample()?.luma
        var evaluator = FrameSettleEvaluator(
            postActionEpoch: afterEpoch,
            baselineLuma: resolvedBaselineLuma,
            hardDeadlineMs: max(20, maxWaitMs)
        )
        var lastEvaluatedEpoch = afterEpoch
        var chosenSample: RawFrameSample?

        while chosenSample == nil && !Task.isCancelled {
            let newSamples = activeRelay.samples(afterEpoch: lastEvaluatedEpoch)
            for sample in newSamples {
                lastEvaluatedEpoch = max(lastEvaluatedEpoch, sample.epoch)
                switch evaluator.ingest(sample, now: sample.timestamp, startedAt: start) {
                case .waitingForChange, .animating:
                    continue
                case let .settled(settledSample):
                    chosenSample = settledSample
                case let .timedOut(latestSample):
                    chosenSample = latestSample
                }
                if chosenSample != nil { break }
            }
            if chosenSample != nil { break }

            let remainingMs = Double(max(20, maxWaitMs)) - start.elapsedMilliseconds
            if remainingMs <= 1.0 {
                chosenSample = evaluator.latestAfterEpoch ?? activeRelay.latestSample()
                break
            }
            var waitBudgetMs = remainingMs
            if evaluator.sawChange, let latest = evaluator.latestAfterEpoch {
                if case let .settled(silentSample) = evaluator.evaluateSilence(now: .now, startedAt: start) {
                    chosenSample = silentSample
                    break
                }
                let silenceRemainingMs = Double(FrameSettleEvaluator.postChangeSilenceSettleMs)
                    - max(0.0, latest.timestamp.elapsedMilliseconds)
                if silenceRemainingMs <= 1.0 {
                    chosenSample = latest
                    break
                }
                waitBudgetMs = min(waitBudgetMs, silenceRemainingMs)
            }
            await activeRelay.waitForSampleSignal(
                afterEpoch: lastEvaluatedEpoch,
                timeoutMs: max(5, Int(waitBudgetMs.rounded(.up)))
            )
            if activeRelay.lastError() != nil {
                break
            }
        }

        if let sample = chosenSample ?? evaluator.latestAfterEpoch ?? activeRelay.latestSample(),
           activeRelay.lastError() == nil {
            if evaluator.latestAfterEpoch == nil, sample.epoch <= afterEpoch,
               (sample.timestamp.duration(to: .now) > stalenessThreshold
                || (stalledEpoch.map { sample.epoch <= $0 } ?? false)) {
                return try await captureAfterStall(stalledEpoch: sample.epoch, maxDimension: resolvedDim)
            }
            if let stalled = stalledEpoch, sample.epoch > stalled {
                stalledEpoch = nil
            }
            let scaledImage = ScreenCaptureUtilities.downscale(sample.cgImage, maxDimension: resolvedDim)
            let frame = try ScreenCaptureTargetBuilder.buildCapturedFrame(
                from: scaledImage,
                baseGeometry: sample.baseGeometry,
                excludedAppCount: sample.excludedAppCount,
                compressionQuality: quality,
                epoch: sample.epoch,
                diffMs: activeRelay.lastDiffMs()
            )
            cachedSampleID = sample.epoch
            cachedMaxDimension = resolvedDim
            cachedFrame = frame
            return frame
        }

        return try await capture(
            maxDimension: maxDimension,
            blackoutBundleIDs: blackoutBundleIDs,
            incognitoShieldEnabled: incognitoShieldEnabled
        )
    }

    /// Establishes a frame barrier after an action. The next capture waits for a
    /// sample newer than the latest one visible now before re-using the healthy stream.
    public func invalidateCachedFrame() async {
        cachedFrame = nil
        cachedSampleID = relay?.currentEpoch()
    }

    public func clearFrameBarrier() async {
        cachedSampleID = nil
        cachedFrame = nil
    }

    public func stop() async {
        lifecycleGeneration &+= 1
        let activeStreamBox = streamBox
        let activeRelay = relay
        streamBox = nil
        relay = nil
        activeExcludedWindowIDs = []
        activeFilterUsesAppExclusion = false
        activeExcludedAppPIDs = []
        cachedSampleID = nil
        cachedFrame = nil
        stalledEpoch = nil

        if let activeStreamBox {
            if let activeRelay {
                try? activeStreamBox.stream.removeStreamOutput(activeRelay, type: .screen)
                activeRelay.clear()
            }
            try? await activeStreamBox.stream.stopCapture()
        } else {
            activeRelay?.clear()
        }
    }

    public func capture(
        maxDimension: Int = 1280,
        blackoutBundleIDs: [String] = defaultPrivacyBlackoutBundleIDs
    ) async throws -> CapturedFrame {
        try await capture(
            maxDimension: maxDimension,
            blackoutBundleIDs: blackoutBundleIDs,
            incognitoShieldEnabled: activeConfiguration.incognitoShieldEnabled
        )
    }

    public func capture(
        maxDimension: Int = 1280,
        blackoutBundleIDs: [String] = defaultPrivacyBlackoutBundleIDs,
        incognitoShieldEnabled: Bool
    ) async throws -> CapturedFrame {
        if relay != nil,
           maxDimension <= activeConfiguration.maxDimension,
           Set(activeConfiguration.blackoutBundleIDs) == Set(blackoutBundleIDs) {
            return try await latestFrame(
                targetMaxDimension: maxDimension,
                blackoutBundleIDs: blackoutBundleIDs,
                incognitoShieldEnabled: incognitoShieldEnabled
            )
        }

        let _ = try await refreshPrivacyFilterIfNeeded(
            blackoutBundleIDs: blackoutBundleIDs,
            incognitoShieldEnabled: incognitoShieldEnabled
        )
        return try await fallbackCapture(
            maxDimension,
            blackoutBundleIDs,
            activeConfiguration.displayID,
            incognitoShieldEnabled
        )
    }
}

private enum ScreenCaptureTargetBuilder {
    struct PreparedTarget: @unchecked Sendable {
        let filter: SCContentFilter
        let configuration: SCStreamConfiguration
        let baseGeometry: DisplayGeometry
        let excludedBlackoutAppCount: Int
        let excludedWindowIDs: Set<CGWindowID>
        let usesAppExclusion: Bool
        let excludedAppPIDs: Set<pid_t>
    }

    static func prepare(
        displayID: UInt32?,
        maxDimension: Int,
        blackoutBundleIDs: [String],
        forStream: Bool,
        frameRate: Int,
        incognitoShieldEnabled: Bool = true
    ) async throws -> PreparedTarget {
        guard CGPreflightScreenCaptureAccess() else {
            throw ScreenCaptureError.permissionDenied
        }

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw ScreenCaptureError.captureFailed(error.localizedDescription)
        }

        let scDisplay: SCDisplay
        if let requestedID = displayID {
            guard let matched = content.displays.first(where: { $0.displayID == requestedID }) else {
                throw ScreenCaptureError.noDisplayAvailable
            }
            scDisplay = matched
        } else {
            let mainDisplayID = CGMainDisplayID()
            guard let matched = content.displays.first(where: { $0.displayID == mainDisplayID }) ?? content.displays.first else {
                throw ScreenCaptureError.noDisplayAvailable
            }
            scDisplay = matched
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        var excludedBundleSet = Set(blackoutBundleIDs.map { $0.lowercased() })
        excludedBundleSet.insert(zeusBundleIdentifier.lowercased())
        if let mainBundle = Bundle.main.bundleIdentifier {
            excludedBundleSet.insert(mainBundle.lowercased())
        }

        let excludedApps = content.applications.filter { app in
            if app.processID == ownPID {
                return true
            }
            return excludedBundleSet.contains(app.bundleIdentifier.lowercased())
        }
        let excludedAppPIDs = Set(excludedApps.map(\.processID))
        let privateOrVaultWindows = content.windows.filter { win in
            let title = win.title ?? ""
            let ownerBundle = win.owningApplication?.bundleIdentifier ?? ""
            let ownerName = win.owningApplication?.applicationName ?? ""
            return ScreenCaptureUtilities.matchesPrivacyExclusion(
                windowTitle: title,
                appName: ownerName,
                bundleID: ownerBundle,
                incognitoShieldEnabled: incognitoShieldEnabled
            )
        }
        var excludedWindowMap: [CGWindowID: SCWindow] = [:]
        for win in content.windows where win.owningApplication.map({ excludedAppPIDs.contains($0.processID) }) == true {
            excludedWindowMap[win.windowID] = win
        }
        for win in privateOrVaultWindows {
            excludedWindowMap[win.windowID] = win
        }
        let excludedWindowIDs = Set(excludedWindowMap.keys)

        let filter: SCContentFilter
        if privateOrVaultWindows.isEmpty {
            filter = SCContentFilter(
                display: scDisplay,
                excludingApplications: excludedApps,
                exceptingWindows: []
            )
        } else {
            filter = SCContentFilter(
                display: scDisplay,
                excludingWindows: Array(excludedWindowMap.values)
            )
        }

        let bounds = CGDisplayBounds(scDisplay.displayID)
        let mode = CGDisplayCopyDisplayMode(scDisplay.displayID)
        let nativePixelW = mode?.pixelWidth ?? scDisplay.width
        let nativePixelH = mode?.pixelHeight ?? scDisplay.height
        let baseGeometry = DisplayManager.makeGeometry(
            displayID: scDisplay.displayID,
            logicalBounds: bounds.width > 0 && bounds.height > 0
                ? bounds
                : CGRect(x: 0, y: 0, width: max(1, scDisplay.width), height: max(1, scDisplay.height)),
            pixelWidth: nativePixelW,
            pixelHeight: nativePixelH
        )

        let targetLongEdge = max(320, maxDimension)
        let rawLongEdge = max(nativePixelW, nativePixelH)
        let resizeRatio = rawLongEdge > targetLongEdge ? Double(targetLongEdge) / Double(rawLongEdge) : 1.0
        let outputW = max(1, Int((Double(nativePixelW) * resizeRatio).rounded()))
        let outputH = max(1, Int((Double(nativePixelH) * resizeRatio).rounded()))

        let streamConfig = SCStreamConfiguration()
        streamConfig.width = outputW
        streamConfig.height = outputH
        streamConfig.showsCursor = false
        streamConfig.scalesToFit = true
        if forStream {
            streamConfig.pixelFormat = kCVPixelFormatType_32BGRA
            streamConfig.queueDepth = 6
            streamConfig.minimumFrameInterval = CMTime(
                value: 1,
                timescale: CMTimeScale(max(1, min(60, frameRate)))
            )
        }

        let privacyExcludedCount = excludedApps.filter { $0.processID != ownPID }.count
        return PreparedTarget(
            filter: filter,
            configuration: streamConfig,
            baseGeometry: baseGeometry,
            excludedBlackoutAppCount: privacyExcludedCount,
            excludedWindowIDs: excludedWindowIDs,
            usesAppExclusion: privateOrVaultWindows.isEmpty,
            excludedAppPIDs: excludedAppPIDs
        )
    }

    static func buildCapturedFrame(
        from cgImage: CGImage,
        baseGeometry: DisplayGeometry,
        excludedAppCount: Int,
        compressionQuality: Double,
        epoch: UInt64 = 0,
        coldCaptureStartedAt: ContinuousClock.Instant? = nil,
        diffMs: Double = 0
    ) throws -> CapturedFrame {
        let encStart = ContinuousClock.now
        let jpegData = try ScreenCaptureUtilities.encodeJPEG(
            cgImage,
            compressionQuality: compressionQuality
        )
        let encodeMs = encStart.elapsedMilliseconds
        return CapturedFrame(
            geometry: baseGeometry.withImageSize(width: cgImage.width, height: cgImage.height),
            imageData: jpegData,
            mimeType: "image/jpeg",
            cgImage: cgImage,
            thumbnail16x16: ScreenCaptureUtilities.computeThumbnail16x16(from: cgImage),
            excludedAppCount: excludedAppCount,
            epoch: epoch,
            coldCaptureStartedAt: coldCaptureStartedAt,
            encodeMs: encodeMs,
            diffMs: diffMs
        )
    }
}

public final class SyntheticScreenCapture: ScreenCapturing, @unchecked Sendable {
    public let geometry: DisplayGeometry

    public init(
        geometry: DisplayGeometry = DisplayGeometry(
            displayID: 1,
            logicalOriginX: 0,
            logicalOriginY: 0,
            logicalWidth: 1440,
            logicalHeight: 900,
            pixelWidth: 2880,
            pixelHeight: 1800,
            backingScaleFactor: 2.0,
            imageWidth: 1440,
            imageHeight: 900
        )
    ) {
        self.geometry = geometry
    }

    public func capture(maxDimension: Int = 1920, blackoutBundleIDs: [String] = []) async throws -> CapturedFrame {
        let startedAt = ContinuousClock.now
        let width = max(64, min(maxDimension, geometry.imageWidth))
        let height = max(64, Int((Double(width) * Double(geometry.imageHeight) / Double(max(1, geometry.imageWidth))).rounded()))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw ScreenCaptureError.encodingFailed
        }

        ctx.setFillColor(red: 0.07, green: 0.09, blue: 0.14, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(red: 0.96, green: 0.72, blue: 0.18, alpha: 1.0)
        ctx.fill(CGRect(x: width / 2 - 90, y: height / 2 - 22, width: 180, height: 44))

        guard let cgImage = ctx.makeImage() else {
            throw ScreenCaptureError.encodingFailed
        }
        let bitmap = NSBitmapImageRep(cgImage: cgImage)
        let data = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.7]) ?? Data()

        return CapturedFrame(
            geometry: geometry.withImageSize(width: width, height: height),
            imageData: data,
            mimeType: "image/jpeg",
            cgImage: cgImage,
            thumbnail16x16: ScreenCaptureUtilities.computeThumbnail16x16(from: cgImage),
            excludedAppCount: blackoutBundleIDs.count,
            coldCaptureStartedAt: startedAt
        )
    }
}

public enum ScreenCaptureUtilities {
    /// Fast CGImage downscale to `maxDimension` long edge (returns source untouched when already smaller).
    public static func downscale(_ image: CGImage, maxDimension: Int) -> CGImage {
        let cap = max(64, maxDimension)
        let w = image.width
        let h = image.height
        let longest = max(w, h)
        guard longest > cap, longest > 0 else { return image }

        let scale = Double(cap) / Double(longest)
        let targetW = max(1, Int((Double(w) * scale).rounded()))
        let targetH = max(1, Int((Double(h) * scale).rounded()))
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: targetW * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else {
            return image
        }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        return ctx.makeImage() ?? image
    }

    /// Encodes a `CGImage` to JPEG directly via `CGImageDestination` (`ImageIO`).
    public static func encodeJPEG(
        _ image: CGImage,
        compressionQuality: Double = 0.72
    ) throws -> Data {
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw ScreenCaptureError.encodingFailed
        }

        let clampedQuality = min(max(compressionQuality, 0.05), 1.0)
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: clampedQuality
        ]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw ScreenCaptureError.encodingFailed
        }
        return mutableData as Data
    }

    /// Extracts a `CGImage` from a video `CMSampleBuffer` (fast VideoToolbox path with BGRA copy fallback).
    public static func cgImage(from sampleBuffer: CMSampleBuffer) -> CGImage? {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return nil
        }
        return detachedCGImage(from: pixelBuffer)
    }

    // Ring entries must never retain a surface from ScreenCaptureKit's finite pool.
    static func detachedCGImage(from pixelBuffer: CVPixelBuffer) -> CGImage? {
        if CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA {
            return copyBGRAImage(from: pixelBuffer)
        }
        var image: CGImage?
        guard VTCreateCGImageFromCVPixelBuffer(pixelBuffer, options: nil, imageOut: &image) == noErr,
              let image,
              let context = CGContext(
                  data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }

    private static func copyBGRAImage(from pixelBuffer: CVPixelBuffer) -> CGImage? {
        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return nil
        }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let srcBytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard width > 0, height > 0 else { return nil }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ), let dstData = ctx.data else {
            return nil
        }

        let copyBytes = min(srcBytesPerRow, width * 4)
        for row in 0..<height {
            let srcRow = baseAddress.advanced(by: row * srcBytesPerRow)
            let dstRow = dstData.advanced(by: row * width * 4)
            memcpy(dstRow, srcRow, copyBytes)
        }
        return ctx.makeImage()
    }

    public static func computeThumbnail16x16(from image: CGImage) -> [UInt8] {
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side)
        let graySpace = CGColorSpaceCreateDeviceGray()
        pixels.withUnsafeMutableBytes { buf in
            guard let ptr = buf.baseAddress,
                  let ctx = CGContext(
                      data: ptr,
                      width: side,
                      height: side,
                      bitsPerComponent: 8,
                      bytesPerRow: side,
                      space: graySpace,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else {
                return
            }
            ctx.interpolationQuality = .low
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        return pixels
    }

    /// Vault windows are always excluded; private/incognito browser windows are excluded
    /// only when `incognitoShieldEnabled` is true.
    public static func matchesPrivacyExclusion(
        windowTitle: String,
        appName: String,
        bundleID: String,
        incognitoShieldEnabled: Bool
    ) -> Bool {
        if SafetyGate.isVaultWindow(windowTitle: windowTitle, appName: appName, bundleID: bundleID) {
            return true
        }
        if incognitoShieldEnabled,
           SafetyGate.isPrivateBrowserWindow(windowTitle: windowTitle, bundleID: bundleID) {
            return true
        }
        return false
    }

    /// Returns `true` only when the relay is not suspended for a privacy filter refresh
    /// and (when a post-refresh host-clock cutoff is set) the sample presentation timestamp
    /// is valid and at or after that cutoff.
    public static func shouldAcceptStreamSample(
        isSuspended: Bool,
        samplePTS: CMTime,
        minAcceptedPTS: CMTime
    ) -> Bool {
        if isSuspended {
            return false
        }
        if minAcceptedPTS.isValid {
            guard samplePTS.isValid, CMTimeCompare(samplePTS, minAcceptedPTS) >= 0 else {
                return false
            }
        }
        return true
    }

    /// Returns `true` if a window belongs to Zeus itself, a privacy-blackout app, a vault app/window,
    /// or (when `incognitoShieldEnabled` is true) a private/incognito browser window.
    public static func shouldExcludeWindow(
        ownerPID: pid_t,
        ownPID: pid_t = ProcessInfo.processInfo.processIdentifier,
        windowTitle: String,
        appName: String,
        bundleID: String,
        blackoutBundleIDs: [String],
        incognitoShieldEnabled: Bool
    ) -> Bool {
        if ownerPID == ownPID {
            return true
        }
        let lowerBundle = bundleID.lowercased()
        if !lowerBundle.isEmpty {
            if lowerBundle == zeusBundleIdentifier.lowercased() {
                return true
            }
            if let mainBundle = Bundle.main.bundleIdentifier?.lowercased(), lowerBundle == mainBundle {
                return true
            }
            if blackoutBundleIDs.contains(where: { $0.lowercased() == lowerBundle }) {
                return true
            }
        }
        return matchesPrivacyExclusion(
            windowTitle: windowTitle,
            appName: appName,
            bundleID: bundleID,
            incognitoShieldEnabled: incognitoShieldEnabled
        )
    }

    /// Returns `ownPID` plus PIDs of running apps matching Zeus's bundle identifier(s)
    /// or `blackoutBundleIDs` (case-insensitive).
    public static func currentExcludedAppPIDs(
        blackoutBundleIDs: [String],
        ownPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> Set<pid_t> {
        var bundleSet = Set(blackoutBundleIDs.map { $0.lowercased() })
        bundleSet.insert(zeusBundleIdentifier.lowercased())
        if let mainBundle = Bundle.main.bundleIdentifier {
            bundleSet.insert(mainBundle.lowercased())
        }
        var pids: Set<pid_t> = [ownPID]
        for app in NSWorkspace.shared.runningApplications {
            if let bid = app.bundleIdentifier?.lowercased(), bundleSet.contains(bid) {
                pids.insert(app.processIdentifier)
            }
        }
        return pids
    }

    /// Determines whether `LiveScreenStream` must rebuild its `SCContentFilter`.
    /// App-level filters already exclude all windows owned by excluded PIDs, so HUD/pill window
    /// ID churn within Zeus itself does not require refreshing the stream filter.
    public static func needsPrivacyFilterRefresh(
        filterUsesAppExclusion: Bool,
        blackoutChanged: Bool,
        shieldChanged: Bool,
        livePrivacyWindowIDs: Set<CGWindowID>,
        liveExcludedAppPIDs: Set<pid_t>,
        activeExcludedAppPIDs: Set<pid_t>,
        liveExcludedWindowIDs: Set<CGWindowID>,
        activeExcludedWindowIDs: Set<CGWindowID>
    ) -> Bool {
        if blackoutChanged || shieldChanged {
            return true
        }
        if filterUsesAppExclusion {
            return !livePrivacyWindowIDs.isEmpty || liveExcludedAppPIDs != activeExcludedAppPIDs
        }
        return liveExcludedWindowIDs != activeExcludedWindowIDs
    }

    /// Scans all on-screen windows owned by Zeus, blackout apps, vault windows, or (when enabled)
    /// private/incognito browser windows so mixed window-level capture filters never leak new
    /// windows from blackout apps while an incognito/vault window is visible.
    public static func currentExcludedWindowIDs(
        blackoutBundleIDs: [String],
        incognitoShieldEnabled: Bool,
        ownPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> Set<CGWindowID> {
        guard let windowList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }
        var bundleCache: [pid_t: String] = [:]
        var excluded: Set<CGWindowID> = []
        for info in windowList {
            guard let rawID = info[kCGWindowNumber as String] as? NSNumber else { continue }
            let windowID = CGWindowID(rawID.uint32Value)
            let title = (info[kCGWindowName as String] as? String) ?? ""
            let appName = (info[kCGWindowOwnerName as String] as? String) ?? ""
            let ownerPID = (info[kCGWindowOwnerPID as String] as? pid_t) ?? 0
            let bundleID: String
            if let cached = bundleCache[ownerPID] {
                bundleID = cached
            } else {
                let resolved = ownerPID > 0
                    ? (NSRunningApplication(processIdentifier: ownerPID)?.bundleIdentifier ?? "")
                    : ""
                bundleCache[ownerPID] = resolved
                bundleID = resolved
            }
            if shouldExcludeWindow(
                ownerPID: ownerPID,
                ownPID: ownPID,
                windowTitle: title,
                appName: appName,
                bundleID: bundleID,
                blackoutBundleIDs: blackoutBundleIDs,
                incognitoShieldEnabled: incognitoShieldEnabled
            ) {
                excluded.insert(windowID)
            }
        }
        return excluded
    }

    /// Lightweight on-screen window scan used by `LiveScreenStream` to detect newly opened
    /// or retitled private/vault windows during an active capture session.
    public static func currentPrivacyExcludedWindowIDs(incognitoShieldEnabled: Bool) -> Set<CGWindowID> {
        guard let windowList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }
        var bundleCache: [pid_t: String] = [:]
        var excluded: Set<CGWindowID> = []
        for info in windowList {
            guard let rawID = info[kCGWindowNumber as String] as? NSNumber else { continue }
            let windowID = CGWindowID(rawID.uint32Value)
            let title = (info[kCGWindowName as String] as? String) ?? ""
            let appName = (info[kCGWindowOwnerName as String] as? String) ?? ""
            let ownerPID = (info[kCGWindowOwnerPID as String] as? pid_t) ?? 0
            let bundleID: String
            if let cached = bundleCache[ownerPID] {
                bundleID = cached
            } else {
                let resolved = ownerPID > 0
                    ? (NSRunningApplication(processIdentifier: ownerPID)?.bundleIdentifier ?? "")
                    : ""
                bundleCache[ownerPID] = resolved
                bundleID = resolved
            }
            if matchesPrivacyExclusion(
                windowTitle: title,
                appName: appName,
                bundleID: bundleID,
                incognitoShieldEnabled: incognitoShieldEnabled
            ) {
                excluded.insert(windowID)
            }
        }
        return excluded
    }
}
