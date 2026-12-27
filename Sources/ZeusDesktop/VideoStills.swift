import AVFoundation
import CoreGraphics
import CoreText
import Foundation

/// Stills from a whole video on one picture, evenly spread, so that a short scene is seen without searching the timeline.
public struct VideoStills: Sendable {
    public let jpegData: Data
    public let length: Double
    /// Seconds between two stills.
    public let spacing: Double

    public init(jpegData: Data, length: Double, spacing: Double) {
        self.jpegData = jpegData
        self.length = length
        self.spacing = spacing
    }

    private static let columns = 6
    private static let maxStills = 36
    private static let tile = CGSize(width: 256, height: 144)
    private static let timeLimit = Duration.seconds(8)

    /// The middle of each part, so that the first and last still are not a fade or an empty end.
    static func times(length: Double) -> [Double] {
        guard length.isFinite, length > 0 else { return [] }
        let count = min(maxStills, max(1, Int(length.rounded(.up))))
        return (0..<count).map { (Double($0) + 0.5) * length / Double(count) }
    }

    public static func clock(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded(.down))
        let hours = whole >= 3600 ? "\(whole / 3600):" : ""
        return hours + String(format: hours.isEmpty ? "%d:%02d" : "%02d:%02d", whole / 60 % 60, whole % 60)
    }

    /// Nil when the file is no readable video, or reading it takes too long.
    public static func make(from file: URL) async -> VideoStills? {
        let asset = AVURLAsset(url: file)
        let generator = AVAssetImageGenerator(asset: asset)
        let reading = Reading(asset: asset, generator: generator)
        let limit = Task {
            try await Task.sleep(for: timeLimit)
            reading.cancel()
        }
        defer { limit.cancel() }
        guard let length = try? await asset.load(.duration).seconds else { return nil }
        let times = times(length: length)
        guard !times.isEmpty else { return nil }
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = tile
        let tolerance = CMTime(seconds: min(0.5, length / Double(times.count) / 4), preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        var stills: [Double: CGImage] = [:]
        for await result in generator.images(for: times.map { CMTime(seconds: $0, preferredTimescale: 600) }) {
            guard case let .success(requested, image, _) = result,
                  let time = times.min(by: { abs($0 - requested.seconds) < abs($1 - requested.seconds) }) else { continue }
            stills[time] = image
        }
        // With holes in it the picture would hide a scene.
        guard stills.count == times.count, let sheet = draw(times.compactMap { time in stills[time].map { (time, $0) } }),
              let data = try? ScreenCaptureUtilities.encodeJPEG(sheet, compressionQuality: 0.8) else { return nil }
        return VideoStills(jpegData: data, length: length, spacing: length / Double(times.count))
    }

    /// Cancelling from another task is what these classes are made for.
    private struct Reading: @unchecked Sendable {
        let asset: AVURLAsset
        let generator: AVAssetImageGenerator

        func cancel() {
            asset.cancelLoading()
            generator.cancelAllCGImageGeneration()
        }
    }

    private static func draw(_ stills: [(time: Double, image: CGImage)]) -> CGImage? {
        let rows = (stills.count + columns - 1) / columns
        let height = CGFloat(rows) * tile.height
        guard let context = CGContext(data: nil, width: columns * Int(tile.width), height: Int(height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        for (index, still) in stills.enumerated() {
            let place = CGRect(x: CGFloat(index % columns) * tile.width, y: height - CGFloat(index / columns + 1) * tile.height,
                               width: tile.width, height: tile.height)
            let scale = min(tile.width / CGFloat(still.image.width), tile.height / CGFloat(still.image.height))
            let size = CGSize(width: CGFloat(still.image.width) * scale, height: CGFloat(still.image.height) * scale)
            context.draw(still.image, in: CGRect(x: place.midX - size.width / 2, y: place.midY - size.height / 2, width: size.width, height: size.height)
                .insetBy(dx: 1, dy: 1))
            label(clock(still.time), at: CGPoint(x: place.minX + 4, y: place.minY + 4), in: context)
        }
        return context.makeImage()
    }

    private static func label(_ text: String, at corner: CGPoint, in context: CGContext) {
        let attributes = [kCTFontAttributeName: CTFontCreateWithName("Menlo-Bold" as CFString, 16, nil), kCTForegroundColorAttributeName: CGColor(gray: 1, alpha: 1)] as CFDictionary
        guard let string = CFAttributedStringCreate(nil, text as CFString, attributes) else { return }
        let line = CTLineCreateWithAttributedString(string)
        context.setFillColor(CGColor(gray: 0, alpha: 0.8))
        context.fill(CGRect(x: corner.x, y: corner.y, width: CTLineGetTypographicBounds(line, nil, nil, nil) + 8, height: 22))
        context.textPosition = CGPoint(x: corner.x + 4, y: corner.y + 6)
        CTLineDraw(line, context)
    }
}
