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

    public init(
        geometry: DisplayGeometry,
        imageData: Data,
        mimeType: String,
        cgImage: CGImage?,
        thumbnail16x16: [UInt8],
        excludedAppCount: Int = 0
    ) {
        self.geometry = geometry
        self.imageData = imageData
        self.mimeType = mimeType
        self.cgImage = cgImage
        self.thumbnail16x16 = thumbnail16x16
        self.excludedAppCount = excludedAppCount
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
    /// Marks the point immediately after an action changed the UI. A streaming
    /// capturer must not return a pre-action sample on the next capture.
    func invalidateCachedFrame() async
    /// Clears any lingering sample barrier at the start of an independent session.
    func clearFrameBarrier() async
}

public extension ScreenCapturing {
    func invalidateCachedFrame() async {}
    func clearFrameBarrier() async {}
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
            displayID: nil
        )
    }

    public func capture(
        maxDimension: Int = 1280,
        blackoutBundleIDs: [String] = defaultPrivacyBlackoutBundleIDs,
        displayID: UInt32?
    ) async throws -> CapturedFrame {
        let target = try await ScreenCaptureTargetBuilder.prepare(
            displayID: displayID,
            maxDimension: maxDimension,
            blackoutBundleIDs: blackoutBundleIDs,
            forStream: false,
            frameRate: 10
        )

        let cgImage: CGImage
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
            compressionQuality: 0.72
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

        public init(
            displayID: UInt32? = nil,
            maxDimension: Int = 1280,
            blackoutBundleIDs: [String] = defaultPrivacyBlackoutBundleIDs,
            frameRate: Int = 20,
            compressionQuality: Double = 0.72
        ) {
            self.displayID = displayID
            self.maxDimension = maxDimension
            self.blackoutBundleIDs = blackoutBundleIDs
            self.frameRate = max(1, min(60, frameRate))
            self.compressionQuality = min(max(compressionQuality, 0.05), 1.0)
        }
    }

    public struct StreamStatus: Sendable, Equatable {
        public let isRunning: Bool
        public let bufferedCount: Int
        public let totalFramesReceived: UInt64
        public let lastErrorDescription: String?
    }

    private struct BufferedSample: @unchecked Sendable {
        let id: UInt64
        let cgImage: CGImage
        let baseGeometry: DisplayGeometry
        let excludedAppCount: Int
    }

    private final class StreamOutputRelay: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
        private struct RelayState: Sendable {
            var buffer: FrameRingBuffer<BufferedSample>
            var nextSampleID: UInt64 = 1
            var totalReceived: UInt64 = 0
            var lastErrorDescription: String?
        }

        private let stateLock: OSAllocatedUnfairLock<RelayState>
        private let baseGeometry: DisplayGeometry
        private let excludedAppCount: Int

        init(ringCapacity: Int, baseGeometry: DisplayGeometry, excludedAppCount: Int) {
            self.stateLock = OSAllocatedUnfairLock(
                initialState: RelayState(buffer: FrameRingBuffer<BufferedSample>(capacity: ringCapacity))
            )
            self.baseGeometry = baseGeometry
            self.excludedAppCount = excludedAppCount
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

            guard let cgImage = ScreenCaptureUtilities.cgImage(from: sampleBuffer) else {
                return
            }

            let geom = baseGeometry
            let excluded = excludedAppCount
            stateLock.withLock { state in
                let sample = BufferedSample(
                    id: state.nextSampleID,
                    cgImage: cgImage,
                    baseGeometry: geom,
                    excludedAppCount: excluded
                )
                state.nextSampleID += 1
                state.totalReceived += 1
                state.buffer.append(sample)
                state.lastErrorDescription = nil
            }
        }

        func stream(_ stream: SCStream, didStopWithError error: any Error) {
            let desc = error.localizedDescription
            stateLock.withLock { state in
                state.lastErrorDescription = desc
            }
        }

        func latestSample() -> BufferedSample? {
            stateLock.withLock { $0.buffer.latest }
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

        func clear() {
            stateLock.withLock { state in
                state.buffer.removeAll()
                state.lastErrorDescription = nil
            }
        }
    }

    public let ringCapacity: Int
    private let fallbackCapture: @Sendable (_ maxDimension: Int, _ blackoutBundleIDs: [String], _ displayID: UInt32?) async throws -> CapturedFrame
    private let sampleQueue = DispatchQueue(label: "dev.danslab.zeus.live-stream", qos: .userInteractive)

    private var stream: SCStream?
    private var relay: StreamOutputRelay?
    private var lifecycleGeneration: UInt64 = 0
    private var activeConfiguration: Configuration
    private var cachedSampleID: UInt64?
    private var cachedFrame: CapturedFrame?

    public init(
        ringCapacity: Int = 4,
        fallbackDriver: ScreenCaptureKitDriver = ScreenCaptureKitDriver()
    ) {
        self.ringCapacity = max(1, ringCapacity)
        self.fallbackCapture = { maxDimension, blackoutBundleIDs, displayID in
            try await fallbackDriver.capture(
                maxDimension: maxDimension,
                blackoutBundleIDs: blackoutBundleIDs,
                displayID: displayID
            )
        }
        self.activeConfiguration = Configuration()
    }

    public init(
        ringCapacity: Int,
        fallbackCapture: @escaping @Sendable (_ maxDimension: Int, _ blackoutBundleIDs: [String], _ displayID: UInt32?) async throws -> CapturedFrame
    ) {
        self.ringCapacity = max(1, ringCapacity)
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
        return relay.snapshotStatus(isRunning: stream != nil)
    }

    public func start(
        displayID: UInt32? = nil,
        maxDimension: Int = 1280,
        blackoutBundleIDs: [String] = defaultPrivacyBlackoutBundleIDs,
        frameRate: Int = 10,
        compressionQuality: Double = 0.72
    ) async throws {
        await stop()
        lifecycleGeneration &+= 1
        let startGeneration = lifecycleGeneration

        let config = Configuration(
            displayID: displayID,
            maxDimension: maxDimension,
            blackoutBundleIDs: blackoutBundleIDs,
            frameRate: frameRate,
            compressionQuality: compressionQuality
        )
        activeConfiguration = config

        let target = try await ScreenCaptureTargetBuilder.prepare(
            displayID: config.displayID,
            maxDimension: config.maxDimension,
            blackoutBundleIDs: config.blackoutBundleIDs,
            forStream: true,
            frameRate: config.frameRate
        )

        guard lifecycleGeneration == startGeneration else {
            return
        }

        let newRelay = StreamOutputRelay(
            ringCapacity: ringCapacity,
            baseGeometry: target.baseGeometry,
            excludedAppCount: target.excludedBlackoutAppCount
        )
        let newStream = SCStream(
            filter: target.filter,
            configuration: target.configuration,
            delegate: newRelay
        )

        do {
            try newStream.addStreamOutput(newRelay, type: .screen, sampleHandlerQueue: sampleQueue)
            try await newStream.startCapture()
        } catch {
            try? newStream.removeStreamOutput(newRelay, type: .screen)
            newRelay.clear()
            throw ScreenCaptureError.captureFailed(error.localizedDescription)
        }

        guard lifecycleGeneration == startGeneration else {
            try? newStream.removeStreamOutput(newRelay, type: .screen)
            newRelay.clear()
            try? await newStream.stopCapture()
            return
        }

        self.relay = newRelay
        self.stream = newStream
        self.cachedSampleID = nil
        self.cachedFrame = nil
    }

    public func latestFrame() async throws -> CapturedFrame {
        if let activeRelay = relay, stream != nil {
            if activeRelay.lastError() != nil {
                await stop()
            } else {
                // Allow a short window for the initial SCStream frame right after start().
                if activeRelay.latestSample() == nil {
                    for _ in 0..<8 {
                        try await Task.sleep(for: .milliseconds(15))
                        if activeRelay.latestSample() != nil || activeRelay.lastError() != nil || stream == nil {
                            break
                        }
                    }
                }

                if activeRelay.lastError() != nil {
                    await stop()
                } else {
                    // Never return a stale pre-action frame from before the latest UI mutation.
                    if let seenID = cachedSampleID {
                        for _ in 0..<6 {
                            if let current = activeRelay.latestSample(), current.id != seenID {
                                break
                            }
                            try await Task.sleep(for: .milliseconds(20))
                        }
                    }

                    if let sample = activeRelay.latestSample(), sample.id != cachedSampleID {
                        let frame = try ScreenCaptureTargetBuilder.buildCapturedFrame(
                            from: sample.cgImage,
                            baseGeometry: sample.baseGeometry,
                            excludedAppCount: sample.excludedAppCount,
                            compressionQuality: activeConfiguration.compressionQuality
                        )
                        cachedSampleID = sample.id
                        cachedFrame = frame
                        return frame
                    }
                }
            }
        }

        return try await fallbackCapture(
            activeConfiguration.maxDimension,
            activeConfiguration.blackoutBundleIDs,
            activeConfiguration.displayID
        )
    }

    /// Establishes a frame barrier after an action. The next capture waits for a
    /// sample newer than the latest one visible now; if SCStream does not deliver
    /// one (an idle screen), `latestFrame()` falls back to a fresh screenshot.
    public func invalidateCachedFrame() async {
        cachedFrame = nil
        cachedSampleID = relay?.latestSample()?.id
    }

    public func clearFrameBarrier() async {
        cachedSampleID = nil
        cachedFrame = nil
    }

    public func stop() async {
        lifecycleGeneration &+= 1
        let activeStream = stream
        let activeRelay = relay
        stream = nil
        relay = nil
        cachedSampleID = nil
        cachedFrame = nil

        if let activeStream {
            if let activeRelay {
                try? activeStream.removeStreamOutput(activeRelay, type: .screen)
                activeRelay.clear()
            }
            try? await activeStream.stopCapture()
        } else {
            activeRelay?.clear()
        }
    }

    public func capture(
        maxDimension: Int = 1280,
        blackoutBundleIDs: [String] = defaultPrivacyBlackoutBundleIDs
    ) async throws -> CapturedFrame {
        if stream != nil,
           activeConfiguration.maxDimension == maxDimension,
           Set(activeConfiguration.blackoutBundleIDs) == Set(blackoutBundleIDs) {
            return try await latestFrame()
        }

        return try await fallbackCapture(
            maxDimension,
            blackoutBundleIDs,
            activeConfiguration.displayID
        )
    }
}

private enum ScreenCaptureTargetBuilder {
    struct PreparedTarget {
        let filter: SCContentFilter
        let configuration: SCStreamConfiguration
        let baseGeometry: DisplayGeometry
        let excludedBlackoutAppCount: Int
    }

    static func prepare(
        displayID: UInt32?,
        maxDimension: Int,
        blackoutBundleIDs: [String],
        forStream: Bool,
        frameRate: Int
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

        let filter = SCContentFilter(
            display: scDisplay,
            excludingApplications: excludedApps,
            exceptingWindows: []
        )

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
            streamConfig.queueDepth = 4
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
            excludedBlackoutAppCount: privacyExcludedCount
        )
    }

    static func buildCapturedFrame(
        from cgImage: CGImage,
        baseGeometry: DisplayGeometry,
        excludedAppCount: Int,
        compressionQuality: Double
    ) throws -> CapturedFrame {
        let jpegData = try ScreenCaptureUtilities.encodeJPEG(
            cgImage,
            compressionQuality: compressionQuality
        )
        return CapturedFrame(
            geometry: baseGeometry.withImageSize(width: cgImage.width, height: cgImage.height),
            imageData: jpegData,
            mimeType: "image/jpeg",
            cgImage: cgImage,
            thumbnail16x16: ScreenCaptureUtilities.computeThumbnail16x16(from: cgImage),
            excludedAppCount: excludedAppCount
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
            excludedAppCount: blackoutBundleIDs.count
        )
    }
}

public enum ScreenCaptureUtilities {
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
        var image: CGImage?
        let status = VTCreateCGImageFromCVPixelBuffer(pixelBuffer, options: nil, imageOut: &image)
        if status == noErr, let image {
            return image
        }
        return copyBGRAImage(from: pixelBuffer)
    }

    private static func copyBGRAImage(from pixelBuffer: CVPixelBuffer) -> CGImage? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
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
}
