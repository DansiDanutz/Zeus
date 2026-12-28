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

    /// The window in fine cells, so that one new number somewhere counts too. Without a window it is the whole picture.
    fileprivate static func cells(of frame: CapturedFrame, window: CGRect?) -> [UInt8]? {
        guard let image = window.map({ crop(frame, to: $0) }) ?? picture(of: frame) else { return nil }
        return grays(image, width: WindowPictures.columns, height: WindowPictures.rows)
    }

    private static func sample(_ frame: CapturedFrame, around point: CGPoint) -> [UInt8]? {
        let area = CGRect(x: Double(point.x) - sidePoints / 2, y: Double(point.y) - sidePoints / 2, width: sidePoints, height: sidePoints)
        return crop(frame, to: area).flatMap { grays($0, width: cells, height: cells) }
    }

    /// A part of the screen, given in points.
    private static func crop(_ frame: CapturedFrame, to place: CGRect) -> CGImage? {
        guard let image = picture(of: frame), frame.geometry.logicalWidth > 0, frame.geometry.logicalHeight > 0 else { return nil }
        let scaleX = Double(image.width) / frame.geometry.logicalWidth, scaleY = Double(image.height) / frame.geometry.logicalHeight
        let area = CGRect(x: (Double(place.minX) - frame.geometry.logicalOriginX) * scaleX, y: (Double(place.minY) - frame.geometry.logicalOriginY) * scaleY,
                          width: Double(place.width) * scaleX, height: Double(place.height) * scaleY)
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height)).integral
        return area.isEmpty ? nil : image.cropping(to: area)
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

/// The window after each of the same clicks. The clock of the menu bar is outside of it, and a caret blinks between two
/// pictures, while the next page or a number that counts up is always a new one.
struct WindowPictures: Sendable {
    fileprivate static let columns = 240, rows = 160
    /// What compression may change in a cell.
    private static let sameCell = 14
    private static let caretColumns = 3, caretRows = 12

    private var latest: [UInt8]?
    private var seen: [[UInt8]] = []

    /// Whether the last click left the window as it was.
    mutating func isUnchanged(from old: CapturedFrame?, to new: CapturedFrame, window: CGRect?) -> Bool {
        guard let now = TargetSample.cells(of: new, window: window) else { self = WindowPictures(); return false }
        if latest == nil, let before = old.flatMap({ TargetSample.cells(of: $0, window: window) }) { (latest, seen) = (before, [before]) }
        guard let before = latest else { (latest, seen) = (now, [now]); return false }
        latest = now
        let changed = Self.changes(before, now)
        if changed.isEmpty { return true }
        let isKnown = seen.contains { Self.changes($0, now).isEmpty }
        // A caret has two pictures, so the second one may be new.
        guard Self.isCaret(changed), isKnown || seen.count == 1 else { seen = [now]; return false }
        if !isKnown { seen.append(now) }
        return true
    }

    private static func changes(_ one: [UInt8], _ other: [UInt8]) -> [Int] {
        one.indices.filter { abs(Int(one[$0]) - Int(other[$0])) > sameCell }
    }

    private static func isCaret(_ cells: [Int]) -> Bool {
        let columns = cells.map { $0 % Self.columns }, rows = cells.map { $0 / Self.columns }
        guard let left = columns.min(), let right = columns.max(), let top = rows.min(), let bottom = rows.max() else { return false }
        return right - left < caretColumns && bottom - top < caretRows
    }
}
