import AVFoundation
import CoreGraphics
import CoreMedia
import CoreText
import Foundation
import ImageIO
import ZeusCore

public struct MovieExportRequest: Sendable {
    public var transcript: SessionTranscript
    public var outputURL: URL
    public var audioURL: URL?
    /// Optional real screenshots (one per step). When nil, clean replay cards are rendered.
    public var frames: [CGImage]?
    /// Directory holding the session JSON and `<sessionID>-frames` screenshots;
    /// when set, recorded step screenshots are used automatically.
    public var sessionsDirectory: URL?
    public var secondsPerStep: Double
    public var titleDurationSeconds: Double
    public var fps: Int
    public var width: Int
    public var height: Int

    public init(
        transcript: SessionTranscript,
        outputURL: URL,
        audioURL: URL? = nil,
        frames: [CGImage]? = nil,
        sessionsDirectory: URL? = nil,
        secondsPerStep: Double = 2.4,
        titleDurationSeconds: Double = 2.6,
        fps: Int = 24,
        width: Int = 1280,
        height: Int = 720
    ) {
        self.transcript = transcript
        self.outputURL = outputURL
        self.audioURL = audioURL
        self.frames = frames
        self.sessionsDirectory = sessionsDirectory
        self.secondsPerStep = max(0.4, secondsPerStep)
        self.titleDurationSeconds = max(0.4, titleDurationSeconds)
        self.fps = min(max(fps, 1), 60)
        self.width = max(64, width)
        self.height = max(64, height)
    }
}

public struct MovieExportResult: Sendable, Equatable {
    public let outputURL: URL
    public let durationSeconds: Double
    public let videoFrameCount: Int
    /// Number of steps that used a real recorded session screenshot.
    public let liveFrameCount: Int
    public let width: Int
    public let height: Int
    public let hasAudioTrack: Bool
    public let embeddedInstructions: String
}

public enum MovieExportError: Error, LocalizedError, Sendable {
    case cannotCreateWriter
    case cannotAddInput(String)
    case cannotStartWriting(String)
    case noFrames
    case writerFailed(String)
    case destinationNotAFile(String)

    public var errorDescription: String? {
        switch self {
        case .cannotCreateWriter: "Could not create movie writer."
        case let .cannotAddInput(name): "Could not add movie input: \(name)"
        case let .cannotStartWriting(message): "Could not start movie writing: \(message)"
        case .noFrames: "No frames were generated for the movie."
        case let .writerFailed(message): "Movie export failed: \(message)"
        case let .destinationNotAFile(path): "Movie export destination is not a regular file: \(path)"
        }
    }
}

/// Exports a recorded ZEUS session as a `.mov` movie with optional audio,
/// replay-card visuals (or real captured frames) and embedded instructions
/// (Skydive movie export parity).
public enum SessionMovieExporter {
    public struct TimelineFrame: Sendable {
        public let image: CGImage
        public let duration: Double
    }

    public static func instructionsText(for transcript: SessionTranscript) -> String {
        var lines: [String] = []
        lines.append("ZEUS SESSION INSTRUCTIONS")
        lines.append("Goal: \(transcript.goal)")
        lines.append("Provider: \(transcript.provider.rawValue) / \(transcript.model)")
        lines.append("Mode: \(transcript.interactionMode.rawValue) · Review: \(transcript.reviewMode.rawValue)")
        lines.append("Outcome: \(transcript.outcome)")
        if let summary = transcript.finalSummary, !summary.isEmpty {
            lines.append("Summary: \(summary)")
        }
        lines.append("")
        lines.append("Steps:")
        for step in transcript.steps {
            lines.append("\(step.step). \(step.actionSummary) [\(step.verdict)] (\(step.latencyMs) ms)")
        }
        return lines.joined(separator: "\n")
    }

    static func shouldAbortReadinessWait(status: AVAssetWriter.Status) -> Bool {
        status == .failed || status == .cancelled
    }

    private static func waitUntilReady(input: AVAssetWriterInput, writer: AVAssetWriter) async throws {
        while !input.isReadyForMoreMediaData {
            if shouldAbortReadinessWait(status: writer.status) {
                throw MovieExportError.writerFailed(
                    writer.error?.localizedDescription ?? "writer status \(writer.status.rawValue)"
                )
            }
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(4))
        }
        if shouldAbortReadinessWait(status: writer.status) {
            throw MovieExportError.writerFailed(
                writer.error?.localizedDescription ?? "writer status \(writer.status.rawValue)"
            )
        }
    }

    public static func export(_ request: MovieExportRequest) async throws -> MovieExportResult {
        let transcript = request.transcript
        let width = evenDimension(request.width)
        let height = evenDimension(request.height)
        let fps = max(1, request.fps)

        let titleImage = renderFrame(
            transcript: transcript,
            stepIndex: nil,
            progress: 0,
            size: CGSize(width: width, height: height)
        )
        var timeline: [TimelineFrame] = []
        if let titleImage {
            timeline.append(TimelineFrame(image: titleImage, duration: request.titleDurationSeconds))
        }
        var liveFrameCount = 0
        for (index, step) in transcript.steps.enumerated() {
            let image: CGImage?
            if let provided = request.frames, index < provided.count {
                image = provided[index]
            } else if let captured = loadSessionFrame(
                for: step,
                sessionID: transcript.sessionID,
                sessionsDirectory: request.sessionsDirectory
            ) {
                image = captured
                liveFrameCount += 1
            } else {
                image = renderFrame(
                    transcript: transcript,
                    stepIndex: index,
                    progress: 1.0,
                    size: CGSize(width: width, height: height)
                )
            }
            if let image {
                timeline.append(TimelineFrame(image: image, duration: request.secondsPerStep))
            }
        }
        guard !timeline.isEmpty else { throw MovieExportError.noFrames }

        let fileManager = FileManager.default
        if let attrs = try? fileManager.attributesOfItem(atPath: request.outputURL.path),
           let type = attrs[.type] as? FileAttributeType {
            guard type == .typeRegular else {
                throw MovieExportError.destinationNotAFile(request.outputURL.path)
            }
            try? fileManager.removeItem(at: request.outputURL)
        }
        try? fileManager.createDirectory(
            at: request.outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: request.outputURL, fileType: .mov)
        } catch {
            throw MovieExportError.cannotCreateWriter
        }
        let instructions = instructionsText(for: transcript)
        writer.metadata = metadataItems(transcript: transcript, instructions: instructions)

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 2_400_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264MainAutoLevel,
                AVVideoMaxKeyFrameIntervalKey: max(1, fps * 2),
            ],
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
        )
        guard writer.canAdd(videoInput) else { throw MovieExportError.cannotAddInput("video") }
        writer.add(videoInput)

        var audioInput: AVAssetWriterInput?
        var audioReader: AVAssetReader?
        var audioReaderOutput: AVAssetReaderTrackOutput?
        var hasAudio = false
        if let audioURL = request.audioURL, fileManager.fileExists(atPath: audioURL.path) {
            let asset = AVURLAsset(url: audioURL)
            if let track = (try? await asset.loadTracks(withMediaType: .audio))?.first,
               let reader = try? AVAssetReader(asset: asset) {
                let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: 44_100,
                    AVNumberOfChannelsKey: 2,
                    AVLinearPCMBitDepthKey: 16,
                    AVLinearPCMIsFloatKey: false,
                    AVLinearPCMIsBigEndianKey: false,
                    AVLinearPCMIsNonInterleaved: false,
                ])
                output.alwaysCopiesSampleData = false
                if reader.canAdd(output) {
                    reader.add(output)
                    let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                        AVFormatIDKey: kAudioFormatMPEG4AAC,
                        AVSampleRateKey: 44_100,
                        AVNumberOfChannelsKey: 2,
                        AVEncoderBitRateKey: 128_000,
                    ])
                    input.expectsMediaDataInRealTime = false
                    if writer.canAdd(input) {
                        writer.add(input)
                        audioInput = input
                        audioReader = reader
                        audioReaderOutput = output
                        hasAudio = true
                    }
                }
            }
        }

        guard writer.startWriting() else {
            throw MovieExportError.cannotStartWriting(writer.error?.localizedDescription ?? "unknown error")
        }
        writer.startSession(atSourceTime: .zero)

        let timescale: Int32 = 600
        var appendCount = 0
        var cursorSeconds = 0.0
        for item in timeline {
            let frameCount = max(1, Int((item.duration * Double(fps)).rounded()))
            guard let pixelBuffer = makePixelBuffer(from: item.image, width: width, height: height) else { continue }
            for _ in 0..<frameCount {
                try await waitUntilReady(input: videoInput, writer: writer)
                let time = CMTime(seconds: cursorSeconds, preferredTimescale: timescale)
                if adaptor.append(pixelBuffer, withPresentationTime: time) {
                    appendCount += 1
                } else if shouldAbortReadinessWait(status: writer.status) {
                    throw MovieExportError.writerFailed(
                        writer.error?.localizedDescription ?? "writer status \(writer.status.rawValue)"
                    )
                }
                cursorSeconds += 1.0 / Double(fps)
            }
        }
        videoInput.markAsFinished()
        guard appendCount > 0 else {
            writer.cancelWriting()
            throw MovieExportError.noFrames
        }

        if let audioInput, let audioReader, let audioReaderOutput {
            if audioReader.startReading() {
                var appendedAudio = false
                while let sampleBuffer = audioReaderOutput.copyNextSampleBuffer() {
                    try await waitUntilReady(input: audioInput, writer: writer)
                    if audioInput.append(sampleBuffer) {
                        appendedAudio = true
                    } else if shouldAbortReadinessWait(status: writer.status) {
                        throw MovieExportError.writerFailed(
                            writer.error?.localizedDescription ?? "writer status \(writer.status.rawValue)"
                        )
                    }
                }
                audioInput.markAsFinished()
                if !appendedAudio {
                    hasAudio = false
                }
            } else {
                audioInput.markAsFinished()
                hasAudio = false
            }
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.finishWriting {
                continuation.resume()
            }
        }
        guard writer.status == .completed else {
            throw MovieExportError.writerFailed(writer.error?.localizedDescription ?? "writer status \(writer.status.rawValue)")
        }

        return MovieExportResult(
            outputURL: request.outputURL,
            durationSeconds: cursorSeconds,
            videoFrameCount: appendCount,
            liveFrameCount: liveFrameCount,
            width: width,
            height: height,
            hasAudioTrack: hasAudio,
            embeddedInstructions: instructions
        )
    }

    // MARK: - Replay Card Renderer

    public static func renderFrame(
        transcript: SessionTranscript,
        stepIndex: Int?,
        progress: Double,
        size: CGSize
    ) -> CGImage? {
        let width = Int(size.width)
        let height = Int(size.height)
        guard width > 0, height > 0,
              let ctx = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }

        let w = CGFloat(width)
        let h = CGFloat(height)
        let scale = max(0.5, min(w / 1280.0, h / 720.0))

        // Background gradient
        let colors = [
            CGColor(red: 0.027, green: 0.039, blue: 0.071, alpha: 1),
            CGColor(red: 0.075, green: 0.110, blue: 0.192, alpha: 1),
        ] as CFArray
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: h),
                end: CGPoint(x: w, y: 0),
                options: []
            )
        }

        // Top accent bar
        ctx.setFillColor(CGColor(red: 0.96, green: 0.72, blue: 0.18, alpha: 1))
        ctx.fill(CGRect(x: 0, y: h - 6 * scale, width: w, height: 6 * scale))

        let margin = 56 * scale
        drawText("ZEUS REPLAY", at: CGPoint(x: margin, y: h - 88 * scale), font: "HelveticaNeue-Bold", size: 22 * scale, color: CGColor(red: 0.96, green: 0.72, blue: 0.18, alpha: 1), context: ctx, maxWidth: w - margin * 2)
        drawWrappedText(
            transcript.goal,
            originTopLeft: CGPoint(x: margin, y: 112 * scale),
            font: "HelveticaNeue-Bold",
            size: 34 * scale,
            color: CGColor(red: 0.93, green: 0.95, blue: 1.0, alpha: 1),
            context: ctx,
            maxWidth: w - margin * 2,
            maxLines: 2,
            canvasHeight: h
        )

        let meta = "\(transcript.provider.rawValue) / \(transcript.model) · \(transcript.outcome) · \(transcript.steps.count) steps"
        drawText(meta, at: CGPoint(x: margin, y: h - 154 * scale), font: "HelveticaNeue", size: 16 * scale, color: CGColor(red: 0.66, green: 0.72, blue: 0.84, alpha: 1), context: ctx, maxWidth: w - margin * 2)

        let contentTop = 210 * scale
        if let stepIndex, transcript.steps.indices.contains(stepIndex) {
            let step = transcript.steps[stepIndex]
            let cardRect = CGRect(x: margin, y: margin, width: w - margin * 2, height: h - contentTop - margin)

            // Card
            let cardPath = CGPath(roundedRect: cardRect, cornerWidth: 22 * scale, cornerHeight: 22 * scale, transform: nil)
            ctx.addPath(cardPath)
            ctx.setFillColor(CGColor(red: 0.063, green: 0.086, blue: 0.14, alpha: 0.94))
            ctx.fillPath()
            ctx.addPath(cardPath)
            ctx.setStrokeColor(CGColor(red: 0.23, green: 0.32, blue: 0.52, alpha: 1))
            ctx.setLineWidth(2 * scale)
            ctx.strokePath()

            let badgeText = "STEP \(step.step) · \(step.verdict.uppercased())"
            drawText(badgeText, at: CGPoint(x: cardRect.minX + 32 * scale, y: cardRect.maxY - 54 * scale), font: "HelveticaNeue-Bold", size: 16 * scale, color: CGColor(red: 0.22, green: 0.88, blue: 1.0, alpha: 1), context: ctx, maxWidth: cardRect.width - 64 * scale)

            drawWrappedText(
                step.actionSummary,
                originTopLeft: CGPoint(x: cardRect.minX + 32 * scale, y: h - cardRect.maxY + 68 * scale),
                font: "HelveticaNeue-Bold",
                size: 28 * scale,
                color: CGColor(red: 0.95, green: 0.96, blue: 1.0, alpha: 1),
                context: ctx,
                maxWidth: cardRect.width - 64 * scale,
                maxLines: 4,
                canvasHeight: h
            )

            let foot = "risk: \(step.risk) · latency: \(step.latencyMs) ms · frame changed: \(step.frameChanged ? "yes" : "no")"
            drawText(foot, at: CGPoint(x: cardRect.minX + 32 * scale, y: cardRect.minY + 70 * scale), font: "HelveticaNeue", size: 15 * scale, color: CGColor(red: 0.66, green: 0.72, blue: 0.84, alpha: 1), context: ctx, maxWidth: cardRect.width - 64 * scale)

            // Progress bar
            let barRect = CGRect(x: cardRect.minX + 32 * scale, y: cardRect.minY + 34 * scale, width: cardRect.width - 64 * scale, height: 8 * scale)
            ctx.setFillColor(CGColor(red: 0.14, green: 0.20, blue: 0.33, alpha: 1))
            ctx.fill(barRect)
            let fraction = CGFloat(min(1.0, max(0.0, progress)))
            ctx.setFillColor(CGColor(red: 0.96, green: 0.72, blue: 0.18, alpha: 1))
            ctx.fill(CGRect(x: barRect.minX, y: barRect.minY, width: barRect.width * fraction, height: barRect.height))
        } else {
            // Title card: step list preview
            let lines = transcript.steps.prefix(6).map { "\($0.step). \($0.actionSummary)" }
            var yTop = contentTop
            for line in lines {
                drawText(line, at: CGPoint(x: margin, y: h - yTop - 22 * scale), font: "HelveticaNeue", size: 20 * scale, color: CGColor(red: 0.93, green: 0.95, blue: 1.0, alpha: 0.92), context: ctx, maxWidth: w - margin * 2)
                yTop += 34 * scale
            }
            if let summary = transcript.finalSummary, !summary.isEmpty {
                drawWrappedText(
                    summary,
                    originTopLeft: CGPoint(x: margin, y: yTop + 18 * scale),
                    font: "HelveticaNeue-Medium",
                    size: 20 * scale,
                    color: CGColor(red: 0.60, green: 0.92, blue: 0.74, alpha: 1),
                    context: ctx,
                    maxWidth: w - margin * 2,
                    maxLines: 2,
                    canvasHeight: h
                )
            }
        }

        return ctx.makeImage()
    }

    // MARK: - Helpers

    private static func evenDimension(_ value: Int) -> Int {
        let clamped = max(64, value)
        return clamped % 2 == 0 ? clamped : clamped + 1
    }

    private static func metadataItems(transcript: SessionTranscript, instructions: String) -> [AVMetadataItem] {
        func item(identifier: AVMetadataIdentifier, value: String) -> AVMetadataItem {
            let entry = AVMutableMetadataItem()
            entry.identifier = identifier
            entry.value = value as NSString
            entry.extendedLanguageTag = "und"
            return entry
        }
        return [
            item(identifier: .quickTimeMetadataTitle, value: "Zeus Session — \(transcript.goal)"),
            item(identifier: .quickTimeMetadataDescription, value: transcript.finalSummary ?? transcript.outcome),
            item(identifier: .quickTimeMetadataComment, value: instructions),
        ]
    }

    private static func makePixelBuffer(from image: CGImage, width: Int, height: Int) -> CVPixelBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let attributes: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
        ]
        guard CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attributes as CFDictionary,
            &pixelBuffer
        ) == kCVReturnSuccess, let buffer = pixelBuffer else { return nil }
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
        let targetSize = CGSize(width: width, height: height)
        let imageAspect = CGFloat(image.width) / CGFloat(max(1, image.height))
        let targetAspect = targetSize.width / targetSize.height
        var drawRect = CGRect(origin: .zero, size: targetSize)
        if imageAspect > targetAspect {
            let fittedHeight = targetSize.width / imageAspect
            drawRect = CGRect(x: 0, y: (targetSize.height - fittedHeight) * 0.5, width: targetSize.width, height: fittedHeight)
        } else if imageAspect < targetAspect {
            let fittedWidth = targetSize.height * imageAspect
            drawRect = CGRect(x: (targetSize.width - fittedWidth) * 0.5, y: 0, width: fittedWidth, height: targetSize.height)
        }
        ctx.draw(image, in: drawRect)
        return buffer
    }

    private static func loadSessionFrame(
        for step: TranscriptStep,
        sessionID: String,
        sessionsDirectory: URL?
    ) -> CGImage? {
        guard let directory = sessionsDirectory,
              let rawName = step.frameFile?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawName.isEmpty,
              !rawName.contains("/"),
              !rawName.contains("\\"),
              rawName != ".", rawName != ".." else { return nil }
        let framesDirectory = SessionTranscript.framesDirectory(for: sessionID, in: directory).standardizedFileURL
        let candidate = framesDirectory.appendingPathComponent(rawName, isDirectory: false).standardizedFileURL
        guard candidate.deletingLastPathComponent().path == framesDirectory.path else { return nil }
        let fm = FileManager.default
        if let dest = try? fm.destinationOfSymbolicLink(atPath: candidate.path), !dest.isEmpty { return nil }
        guard let attrs = try? fm.attributesOfItem(atPath: candidate.path),
              (attrs[.type] as? FileAttributeType) == .typeRegular,
              let size = attrs[.size] as? NSNumber,
              size.intValue > 0, size.intValue <= 8_000_000,
              let source = CGImageSourceCreateWithURL(candidate as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(
            source,
            0,
            [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        )
    }

    private static func attributed(_ text: String, font: String, size: CGFloat, color: CGColor) -> CFAttributedString {
        let ctFont = CTFontCreateWithName(font as CFString, size, nil)
        let attributes: [CFString: Any] = [
            kCTFontAttributeName: ctFont,
            kCTForegroundColorAttributeName: color,
        ]
        return CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attributes as CFDictionary)!
    }

    private static func drawText(
        _ text: String,
        at point: CGPoint,
        font: String,
        size: CGFloat,
        color: CGColor,
        context: CGContext,
        maxWidth: CGFloat
    ) {
        let attr = attributed(text, font: font, size: size, color: color)
        let line = CTLineCreateWithAttributedString(attr)
        var width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        var drawLine = line
        if width > maxWidth, maxWidth > 0 {
            let truncated = CTLineCreateTruncatedLine(line, Double(maxWidth), .end, CTLineCreateWithAttributedString(attributed("…", font: font, size: size, color: color)))
            if let truncated { drawLine = truncated }
            width = maxWidth
        }
        context.textPosition = point
        CTLineDraw(drawLine, context)
    }

    private static func drawWrappedText(
        _ text: String,
        originTopLeft: CGPoint,
        font: String,
        size: CGFloat,
        color: CGColor,
        context: CGContext,
        maxWidth: CGFloat,
        maxLines: Int,
        canvasHeight: CGFloat
    ) {
        let attr = attributed(text, font: font, size: size, color: color)
        let framesetter = CTFramesetterCreateWithAttributedString(attr)
        let lineHeight = size * 1.25
        var remaining = text as NSString
        var lineIndex = 0
        var cursorY = canvasHeight - originTopLeft.y
        while remaining.length > 0 && lineIndex < maxLines {
            // Find the longest prefix that fits in maxWidth.
            var low = 1
            var high = remaining.length
            var best = 1
            while low <= high {
                let mid = (low + high) / 2
                let candidate = remaining.substring(to: mid)
                let candidateAttr = attributed(candidate, font: font, size: size, color: color)
                let line = CTLineCreateWithAttributedString(candidateAttr)
                let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
                if width <= maxWidth {
                    best = mid
                    low = mid + 1
                } else {
                    high = mid - 1
                }
            }
            if best < remaining.length {
                // Prefer breaking at whitespace.
                let prefix = remaining.substring(to: best)
                if let space = prefix.lastIndex(of: " "), space > prefix.startIndex {
                    best = prefix.distance(from: prefix.startIndex, to: space)
                }
            }
            var lineText = remaining.substring(to: best)
            if best < remaining.length && lineIndex == maxLines - 1 {
                lineText += "…"
            }
            let lineAttr = attributed(lineText, font: font, size: size, color: color)
            let line = CTLineCreateWithAttributedString(lineAttr)
            context.textPosition = CGPoint(x: originTopLeft.x, y: cursorY - size * 0.92)
            CTLineDraw(line, context)
            remaining = remaining.substring(from: min(remaining.length, best)) as NSString
            remaining = remaining.trimmingCharacters(in: .whitespacesAndNewlines) as NSString
            cursorY -= lineHeight
            lineIndex += 1
            _ = framesetter
        }
    }
}
