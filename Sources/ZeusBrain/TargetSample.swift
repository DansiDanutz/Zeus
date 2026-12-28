import CoreGraphics
import Foundation
import ImageIO
import ZeusDesktop

/// The picture right around a click. When the controls of an app cannot be read, it shows whether the click did
/// anything there, while something else on the screen keeps moving.
enum TargetSample {
    private static let sidePoints = 96.0
    private static let cells = 12
    /// Mean difference between 0 and 1.
    private static let changeThreshold = 0.02

    /// Nil when it cannot be told.
    static func changed(from old: CapturedFrame, to new: CapturedFrame, around point: CGPoint) -> Bool? {
        guard let before = sample(old, around: point), let after = sample(new, around: point) else { return nil }
        let total = zip(before, after).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        return Double(total) / (Double(before.count) * 255) > changeThreshold
    }

    /// Finer than the comparison of whole frames, so that one new number somewhere counts too.
    static func isSame(_ old: CapturedFrame, _ new: CapturedFrame) -> Bool {
        guard let before = picture(of: old), let after = picture(of: new), before.width == after.width, before.height == after.height else { return false }
        let columns = 240, rows = max(1, columns * before.height / max(1, before.width))
        guard let one = grays(before, width: columns, height: rows), let other = grays(after, width: columns, height: rows) else { return false }
        return zip(one, other).allSatisfy { abs(Int($0) - Int($1)) <= sameCell }
    }

    /// What compression may change in a cell.
    private static let sameCell = 14

    private static func sample(_ frame: CapturedFrame, around point: CGPoint) -> [UInt8]? {
        guard let image = picture(of: frame), frame.geometry.logicalWidth > 0, frame.geometry.logicalHeight > 0 else { return nil }
        let scaleX = Double(image.width) / frame.geometry.logicalWidth, scaleY = Double(image.height) / frame.geometry.logicalHeight
        let area = CGRect(x: (Double(point.x) - frame.geometry.logicalOriginX - sidePoints / 2) * scaleX,
                          y: (Double(point.y) - frame.geometry.logicalOriginY - sidePoints / 2) * scaleY,
                          width: sidePoints * scaleX, height: sidePoints * scaleY)
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height)).integral
        guard !area.isEmpty, let crop = image.cropping(to: area) else { return nil }
        return grays(crop, width: cells, height: cells)
    }

    private static func grays(_ image: CGImage, width: Int, height: Int) -> [UInt8]? {
        var pixels = [UInt8](repeating: 0, count: width * height)
        let isDrawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return isDrawn ? pixels : nil
    }

    static func picture(of frame: CapturedFrame) -> CGImage? { frame.cgImage ?? decoded(frame.imageData) }

    private static func decoded(_ data: Data) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }
}
