import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit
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
}

public final class ScreenCaptureKitDriver: ScreenCapturing, @unchecked Sendable {
    public init() {}

    public func capture(
        maxDimension: Int = 1440,
        blackoutBundleIDs: [String] = defaultPrivacyBlackoutBundleIDs
    ) async throws -> CapturedFrame {
        guard CGPreflightScreenCaptureAccess() else {
            throw ScreenCaptureError.permissionDenied
        }

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw ScreenCaptureError.captureFailed(error.localizedDescription)
        }

        let mainDisplayID = CGMainDisplayID()
        guard let scDisplay = content.displays.first(where: { $0.displayID == mainDisplayID }) ?? content.displays.first else {
            throw ScreenCaptureError.noDisplayAvailable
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
        let logicalW = max(1.0, Double(bounds.width))
        let logicalH = max(1.0, Double(bounds.height))
        let scale = max(1.0, Double(nativePixelW) / logicalW)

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

        let cgImage: CGImage
        do {
            cgImage = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: streamConfig
            )
        } catch {
            throw ScreenCaptureError.captureFailed(error.localizedDescription)
        }

        let bitmap = NSBitmapImageRep(cgImage: cgImage)
        guard let jpegData = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.82]) else {
            throw ScreenCaptureError.encodingFailed
        }

        let geometry = DisplayGeometry(
            displayID: scDisplay.displayID,
            logicalOriginX: Double(bounds.origin.x),
            logicalOriginY: Double(bounds.origin.y),
            logicalWidth: logicalW,
            logicalHeight: logicalH,
            pixelWidth: nativePixelW,
            pixelHeight: nativePixelH,
            backingScaleFactor: scale,
            imageWidth: cgImage.width,
            imageHeight: cgImage.height
        )

        let privacyExcludedCount = excludedApps.filter { $0.processID != ownPID }.count
        return CapturedFrame(
            geometry: geometry,
            imageData: jpegData,
            mimeType: "image/jpeg",
            cgImage: cgImage,
            thumbnail16x16: ScreenCaptureUtilities.computeThumbnail16x16(from: cgImage),
            excludedAppCount: privacyExcludedCount
        )
    }

    public static func currentPrimaryGeometry() -> DisplayGeometry {
        let displayID = CGMainDisplayID()
        let bounds = CGDisplayBounds(displayID)
        let mode = CGDisplayCopyDisplayMode(displayID)
        let logicalW = max(1.0, Double(bounds.width))
        let logicalH = max(1.0, Double(bounds.height))
        let pixelW = mode?.pixelWidth ?? Int(logicalW)
        let pixelH = mode?.pixelHeight ?? Int(logicalH)
        let scale = max(1.0, Double(pixelW) / logicalW)
        return DisplayGeometry(
            displayID: displayID,
            logicalOriginX: Double(bounds.origin.x),
            logicalOriginY: Double(bounds.origin.y),
            logicalWidth: logicalW,
            logicalHeight: logicalH,
            pixelWidth: pixelW,
            pixelHeight: pixelH,
            backingScaleFactor: scale,
            imageWidth: pixelW,
            imageHeight: pixelH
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

    public func capture(maxDimension: Int = 1440, blackoutBundleIDs: [String] = []) async throws -> CapturedFrame {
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
