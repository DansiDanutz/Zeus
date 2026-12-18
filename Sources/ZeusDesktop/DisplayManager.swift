import CoreGraphics
import Foundation
import ZeusCore

/// Enumerates active macOS displays and maps global logical coordinates to display geometry.
public enum DisplayManager {
    /// Enumerates all active displays via `CGGetActiveDisplayList`.
    public static func activeDisplays() -> [DisplayGeometry] {
        var displayCount: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &displayCount) == .success, displayCount > 0 else {
            return []
        }

        // Allocate a small buffer above the queried count in case a display activates concurrently.
        let capacity = Int(displayCount) + 4
        var displayIDs = [CGDirectDisplayID](repeating: 0, count: capacity)
        var actualCount: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(capacity), &displayIDs, &actualCount) == .success else {
            return []
        }

        return displayIDs
            .prefix(Int(actualCount))
            .compactMap { geometry(for: $0) }
    }

    /// Returns the `DisplayGeometry` for a specific active `CGDirectDisplayID`, or `nil` if inactive.
    public static func geometry(for displayID: CGDirectDisplayID) -> DisplayGeometry? {
        let bounds = CGDisplayBounds(displayID)
        guard bounds.width > 0, bounds.height > 0 else {
            return nil
        }

        let mode = CGDisplayCopyDisplayMode(displayID)
        let pixelW = mode?.pixelWidth ?? max(1, CGDisplayPixelsWide(displayID))
        let pixelH = mode?.pixelHeight ?? max(1, CGDisplayPixelsHigh(displayID))

        return makeGeometry(
            displayID: displayID,
            logicalBounds: bounds,
            pixelWidth: pixelW,
            pixelHeight: pixelH
        )
    }

    /// Returns the primary display (`CGMainDisplayID()`), falling back cleanly on headless systems.
    public static func primaryDisplay() -> DisplayGeometry {
        let mainID = CGMainDisplayID()
        if let main = geometry(for: mainID) {
            return main
        }
        if let first = activeDisplays().first {
            return first
        }
        return DisplayGeometry(
            displayID: mainID,
            logicalOriginX: 0,
            logicalOriginY: 0,
            logicalWidth: 1440,
            logicalHeight: 900,
            pixelWidth: 1440,
            pixelHeight: 900,
            backingScaleFactor: 1.0
        )
    }

    /// Returns the active display whose logical coordinate bounds contain `point`.
    public static func displayContaining(point: CGPoint) -> DisplayGeometry? {
        displayContaining(point: point, in: activeDisplays())
    }

    /// Pure hit-test returning the display from `displays` whose logical bounds contain `point`.
    public static func displayContaining(
        point: CGPoint,
        in displays: [DisplayGeometry]
    ) -> DisplayGeometry? {
        guard point.x.isFinite, point.y.isFinite else { return nil }
        return displays.first { display in
            logicalBounds(of: display).contains(point)
        }
    }

    /// Returns the logical bounding rectangle of `geometry` in global CoreGraphics coordinates.
    public static func logicalBounds(of geometry: DisplayGeometry) -> CGRect {
        CGRect(
            x: geometry.logicalOriginX,
            y: geometry.logicalOriginY,
            width: geometry.logicalWidth,
            height: geometry.logicalHeight
        )
    }

    /// Builds a normalized `DisplayGeometry` and derives Retina `backingScaleFactor`.
    public static func makeGeometry(
        displayID: UInt32,
        logicalBounds: CGRect,
        pixelWidth: Int,
        pixelHeight: Int,
        imageWidth: Int? = nil,
        imageHeight: Int? = nil
    ) -> DisplayGeometry {
        let logicalW = max(1.0, Double(logicalBounds.width))
        let logicalH = max(1.0, Double(logicalBounds.height))
        let safePixelW = max(1, pixelWidth)
        let safePixelH = max(1, pixelHeight)
        let scale = max(1.0, Double(safePixelW) / logicalW)

        return DisplayGeometry(
            displayID: displayID,
            logicalOriginX: Double(logicalBounds.origin.x),
            logicalOriginY: Double(logicalBounds.origin.y),
            logicalWidth: logicalW,
            logicalHeight: logicalH,
            pixelWidth: safePixelW,
            pixelHeight: safePixelH,
            backingScaleFactor: scale,
            imageWidth: imageWidth ?? safePixelW,
            imageHeight: imageHeight ?? safePixelH
        )
    }

    /// Maps a CoreGraphics top-left logical coordinate into AppKit bottom-left space and tests
    /// whether it falls inside `appKitRect` expanded by `padding` points.
    public static func isLogicalPointInsideAppKitRect(
        _ point: CGPoint,
        appKitRect: CGRect,
        primaryScreenHeight: CGFloat,
        padding: CGFloat = 14.0
    ) -> Bool {
        guard primaryScreenHeight > 0, !appKitRect.isEmpty else { return false }
        let appKitPoint = CGPoint(x: point.x, y: primaryScreenHeight - point.y)
        return appKitRect.insetBy(dx: -padding, dy: -padding).contains(appKitPoint)
    }
}
