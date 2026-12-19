import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers
import VideoToolbox
import ZeusCore

public struct RemoteEncodedVideoFrame: Sendable {
    public let codec: RemoteVideoCodec
    public let width: Int
    public let height: Int
    public let timestampMs: UInt32
    public let isKeyframe: Bool
    public let payload: Data
    public let parameterSetDescription: Data?

    public init(
        codec: RemoteVideoCodec,
        width: Int,
        height: Int,
        timestampMs: UInt32,
        isKeyframe: Bool,
        payload: Data,
        parameterSetDescription: Data? = nil
    ) {
        self.codec = codec
        self.width = width
        self.height = height
        self.timestampMs = timestampMs
        self.isKeyframe = isKeyframe
        self.payload = payload
        self.parameterSetDescription = parameterSetDescription
    }
}

public enum RemoteFrameImageEncoder {
    public static func jpegData(from cgImage: CGImage, quality: CGFloat = 0.72) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { return nil }
        CGImageDestinationAddImage(
            destination,
            cgImage,
            [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    public static func resized(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0 else { return nil }
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }
}

private final class RemoteEncoderCallbackBox: @unchecked Sendable {
    weak var encoder: RemoteVideoEncoder?
}

private func remoteVideoEncoderOutputCallback(
    outputCallbackRefCon: UnsafeMutableRawPointer?,
    sourceFrameRefCon: UnsafeMutableRawPointer?,
    status: OSStatus,
    infoFlags: VTEncodeInfoFlags,
    sampleBuffer: CMSampleBuffer?
) {
    guard let refCon = outputCallbackRefCon else { return }
    let box = Unmanaged<RemoteEncoderCallbackBox>.fromOpaque(refCon).takeUnretainedValue()
    let tag = sourceFrameRefCon.map { Int(bitPattern: $0) } ?? 0
    box.encoder?.handleEncodedFrame(tag: tag, status: status, infoFlags: infoFlags, sampleBuffer: sampleBuffer)
}

/// Hardware-accelerated H.264/H.265 encoder (VideoToolbox) for ZEUS Remote Desktop.
/// Produces AVCC/HVCC length-prefixed NAL payloads plus the avcC/hvcC decoder
/// description required by browser WebCodecs.
public final class RemoteVideoEncoder: @unchecked Sendable {
    public let codec: RemoteVideoCodec
    public let width: Int
    public let height: Int

    private var session: VTCompressionSession!
    private let callbackBox = RemoteEncoderCallbackBox()
    private let stateLock = NSLock()
    private var nextTag = 0
    private var pendingContinuations: [Int: CheckedContinuation<RemoteEncodedVideoFrame?, Never>] = [:]

    public static let frameTimeoutSeconds: Double = 2

    public init?(
        codec: RemoteVideoCodec,
        width: Int,
        height: Int,
        fps: Int = 12,
        bitrate: Int? = nil
    ) {
        guard codec == .h264 || codec == .hevc, width > 0, height > 0 else { return nil }
        let codecType: CMVideoCodecType = codec == .hevc ? CMVideoCodecType(kCMVideoCodecType_HEVC) : CMVideoCodecType(kCMVideoCodecType_H264)
        var sessionOut: VTCompressionSession?
        let boxPointer = Unmanaged.passUnretained(callbackBox).toOpaque()
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ]
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: codecType,
            encoderSpecification: nil,
            imageBufferAttributes: attributes as CFDictionary,
            compressedDataAllocator: nil,
            outputCallback: remoteVideoEncoderOutputCallback,
            refcon: boxPointer,
            compressionSessionOut: &sessionOut
        )
        guard status == noErr, let session = sessionOut else { return nil }
        self.codec = codec
        self.width = width
        self.height = height
        self.session = session
        callbackBox.encoder = self

        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        let keyInterval = max(1, fps * 2)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: keyInterval))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: NSNumber(value: 2))
        let resolvedBitrate = bitrate ?? max(600_000, min(8_000_000, width * height * 4))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: resolvedBitrate))
        if codec == .h264 {
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Main_AutoLevel)
        } else {
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_HEVC_Main_AutoLevel)
        }
        VTCompressionSessionPrepareToEncodeFrames(session)
    }

    deinit {
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        VTCompressionSessionInvalidate(session)
        let pending = stateLock.withLock {
            let continuations = Array(pendingContinuations.values)
            pendingContinuations.removeAll()
            return continuations
        }
        for continuation in pending {
            continuation.resume(returning: nil)
        }
    }

    /// Encodes one frame, awaiting the VideoToolbox callback without blocking a
    /// cooperative thread. Each request carries a unique tag so a late callback
    /// after a timeout is safely ignored instead of desynchronising the next frame.
    public func encode(image: CGImage, timestampMs: UInt32, forceKeyframe: Bool = false) async -> RemoteEncodedVideoFrame? {
        let resized = image.width == width && image.height == height
            ? image
            : RemoteFrameImageEncoder.resized(image, width: width, height: height)
        guard let source = resized else { return nil }

        guard let pixelBuffer = Self.makePixelBuffer(from: source, width: width, height: height) else {
            return nil
        }
        var formatOut: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescriptionOut: &formatOut
        ) == noErr, let formatDescription = formatOut else {
            return nil
        }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 1000),
            presentationTimeStamp: CMTime(value: Int64(timestampMs), timescale: 1000),
            decodeTimeStamp: .invalid
        )
        var sampleBufferOut: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: formatDescription,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBufferOut
        ) == noErr, sampleBufferOut != nil else {
            return nil
        }

        let tag = nextRequestTag()

        var frameProperties: CFDictionary?
        if forceKeyframe {
            frameProperties = [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary
        }
        return await withCheckedContinuation { (continuation: CheckedContinuation<RemoteEncodedVideoFrame?, Never>) in
            stateLock.withLock { pendingContinuations[tag] = continuation }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.frameTimeoutSeconds))
                guard !Task.isCancelled else { return }
                self?.resumePending(tag: tag, with: nil)
            }
            let status = VTCompressionSessionEncodeFrame(
                session,
                imageBuffer: pixelBuffer,
                presentationTimeStamp: CMTime(value: Int64(timestampMs), timescale: 1000),
                duration: .invalid,
                frameProperties: frameProperties,
                sourceFrameRefcon: UnsafeMutableRawPointer(bitPattern: tag),
                infoFlagsOut: nil
            )
            if status != noErr {
                resumePending(tag: tag, with: nil)
            }
        }
    }

    private func nextRequestTag() -> Int {
        stateLock.withLock {
            nextTag += 1
            if nextTag <= 0 { nextTag = 1 }
            return nextTag
        }
    }

    private func resumePending(tag: Int, with frame: RemoteEncodedVideoFrame?) {
        let continuation = stateLock.withLock { pendingContinuations.removeValue(forKey: tag) }
        continuation?.resume(returning: frame)
    }

    fileprivate func handleEncodedFrame(
        tag: Int,
        status: OSStatus,
        infoFlags: VTEncodeInfoFlags,
        sampleBuffer: CMSampleBuffer?
    ) {
        guard status == noErr,
              !infoFlags.contains(.frameDropped),
              let sampleBuffer,
              CMSampleBufferDataIsReady(sampleBuffer),
              let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else {
            resumePending(tag: tag, with: nil)
            return
        }

        let length = CMBlockBufferGetDataLength(dataBuffer)
        guard length > 0 else {
            resumePending(tag: tag, with: nil)
            return
        }
        var payload = Data(count: length)
        let copyStatus = payload.withUnsafeMutableBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferCopyDataBytes(dataBuffer, atOffset: 0, dataLength: length, destination: base)
        }
        guard copyStatus == kCMBlockBufferNoErr else {
            resumePending(tag: tag, with: nil)
            return
        }

        var isKeyframe = true
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
           let attachment = attachments.first {
            let notSync = (attachment[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false
            isKeyframe = !notSync
        }

        var description: Data?
        if let format = CMSampleBufferGetFormatDescription(sampleBuffer),
           let built = Self.parameterSetDescription(from: format, codec: codec) {
            description = built
        }

        let timestamp = UInt32(max(0, CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer)) * 1000.0))
        let frame = RemoteEncodedVideoFrame(
            codec: codec,
            width: width,
            height: height,
            timestampMs: timestamp,
            isKeyframe: isKeyframe,
            payload: payload,
            parameterSetDescription: description
        )
        resumePending(tag: tag, with: frame)
    }

    private static func makePixelBuffer(from image: CGImage, width: Int, height: Int) -> CVPixelBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let attributes: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attributes as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let buffer = pixelBuffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: base,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo
        ) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return buffer
    }

    private static func parameterSetDescription(
        from format: CMVideoFormatDescription,
        codec: RemoteVideoCodec
    ) -> Data? {
        var parameterSets: [Data] = []
        let maxCount = 8
        for index in 0..<maxCount {
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            var count = 0
            var nalLength: Int32 = 4
            let status: OSStatus
            if codec == .hevc {
                status = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                    format,
                    parameterSetIndex: index,
                    parameterSetPointerOut: &pointer,
                    parameterSetSizeOut: &size,
                    parameterSetCountOut: &count,
                    nalUnitHeaderLengthOut: &nalLength
                )
            } else {
                status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    format,
                    parameterSetIndex: index,
                    parameterSetPointerOut: &pointer,
                    parameterSetSizeOut: &size,
                    parameterSetCountOut: &count,
                    nalUnitHeaderLengthOut: &nalLength
                )
            }
            guard status == noErr, let pointer, size > 0 else { break }
            parameterSets.append(Data(bytes: pointer, count: size))
            if index == 0 {
                // `count` is only populated after a successful query of index 0.
                if count <= 1 { break }
            }
            if index + 1 >= count { break }
        }
        guard let first = parameterSets.first else { return nil }
        if codec == .h264 {
            return buildAVCC(parameterSets: parameterSets, first: first)
        } else {
            return buildHVCC(parameterSets: parameterSets, first: first)
        }
    }

    private static func buildAVCC(parameterSets: [Data], first sps: Data) -> Data {
        var out = Data()
        out.append(1)
        out.append(sps.count > 1 ? sps[1] : 0x64)
        out.append(sps.count > 2 ? sps[2] : 0x00)
        out.append(sps.count > 3 ? sps[3] : 0x1F)
        out.append(0xFF) // reserved + lengthSizeMinusOne = 3 (4-byte NAL lengths)
        let spsList = parameterSets.filter { ($0.first ?? 0) & 0x1F == 7 }
        let ppsList = parameterSets.filter { ($0.first ?? 0) & 0x1F == 8 }
        out.append(UInt8(0xE0 | min(31, spsList.count)))
        for spsItem in spsList {
            out.append(UInt8((spsItem.count >> 8) & 0xFF))
            out.append(UInt8(spsItem.count & 0xFF))
            out.append(spsItem)
        }
        out.append(UInt8(min(255, ppsList.count)))
        for ppsItem in ppsList {
            out.append(UInt8((ppsItem.count >> 8) & 0xFF))
            out.append(UInt8(ppsItem.count & 0xFF))
            out.append(ppsItem)
        }
        return out
    }

    private static func buildHVCC(parameterSets: [Data], first sps: Data) -> Data {
        var out = Data()
        let profileByte = sps.count > 1 ? sps[1] : 0x01
        out.append(1) // configurationVersion
        out.append(profileByte) // general_profile_space/tier/profile_idc
        for index in 2..<6 { out.append(sps.count > index ? sps[index] : 0) }
        for index in 6..<12 { out.append(sps.count > index ? sps[index] : 0) }
        out.append(sps.count > 12 ? sps[12] : 0x5A) // level_idc
        out.append(0xF0) // min_spatial_segmentation_idc high
        out.append(0x00)
        out.append(0xFC) // parallelismType
        out.append(0xFD) // chromaFormat = 1
        out.append(0xF8) // bitDepthLumaMinus8
        out.append(0xF8) // bitDepthChromaMinus8
        out.append(0x00) // avgFrameRate
        out.append(0x00)
        out.append(0x0F) // constantFrameRate=0, numTemporalLayers=1, temporalIdNested=0, lengthSizeMinusOne=3
        let vpsList = parameterSets.filter { ($0.first ?? 0) >> 1 == 32 }
        let spsList = parameterSets.filter { ($0.first ?? 0) >> 1 == 33 }
        let ppsList = parameterSets.filter { ($0.first ?? 0) >> 1 == 34 }
        let arrays: [(nalType: UInt8, items: [Data])] = [(32, vpsList), (33, spsList), (34, ppsList)]
        out.append(UInt8(arrays.count))
        for array in arrays {
            out.append(0x80 | array.nalType) // array_completeness = 1
            out.append(UInt8((array.items.count >> 8) & 0xFF))
            out.append(UInt8(array.items.count & 0xFF))
            for item in array.items {
                out.append(UInt8((item.count >> 8) & 0xFF))
                out.append(UInt8(item.count & 0xFF))
                out.append(item)
            }
        }
        return out
    }
}
