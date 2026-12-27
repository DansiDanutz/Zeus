import CoreGraphics
import CoreText
import ZeusCore
import Foundation

/// Renders a subtle, high-contrast 0..1000 normalized calibration ruler & grid onto a copy
/// of a captured frame strictly for VLM visual grounding (never displayed on the user's screen).
public enum CoordinateGridOverlay {
    public static func jpegData(
        for frame: CapturedFrame,
        drawGrid: Bool,
        compressionQuality: Double = 0.84
    ) -> Data {
        guard drawGrid, let source = frame.cgImage else {
            return frame.imageData
        }
        let calibrated = render(onto: source)
        return (try? ScreenCaptureUtilities.encodeJPEG(calibrated, compressionQuality: compressionQuality)) ?? frame.imageData
    }

    public static func render(onto sourceImage: CGImage) -> CGImage {
        let width = sourceImage.width
        let height = sourceImage.height
        guard width > 64, height > 64 else { return sourceImage }

        let colorSpace = sourceImage.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return sourceImage
        }

        let fullRect = CGRect(x: 0, y: 0, width: width, height: height)
        ctx.draw(sourceImage, in: fullRect)

        let w = CGFloat(width)
        let h = CGFloat(height)
        let tickFont = CTFontCreateWithName("Menlo-Bold" as CFString, max(10.0, min(13.0, h * 0.014)), nil)

        // Draw subtle dual-stroke major grid lines every 100 units (100..900) so lines read on dark & light UIs.
        ctx.saveGState()
        for step in stride(from: 100, through: 900, by: 100) {
            let norm = CGFloat(step) / 1000.0
            let x = (norm * w).rounded()
            let topDownY = (norm * h).rounded()
            let cgY = h - topDownY
            let isMid = (step == 500)

            // Dark backing stroke
            ctx.setStrokeColor(CGColor(red: 0.0, green: 0.0, blue: 0.0, alpha: isMid ? 0.34 : 0.22))
            ctx.setLineWidth(isMid ? 2.0 : 1.5)
            ctx.setLineDash(phase: 0, lengths: [6, 5])
            ctx.move(to: CGPoint(x: x, y: 0))
            ctx.addLine(to: CGPoint(x: x, y: h))
            ctx.move(to: CGPoint(x: 0, y: cgY))
            ctx.addLine(to: CGPoint(x: w, y: cgY))
            ctx.strokePath()

            // Crisp bright foreground hairline
            if isMid {
                ctx.setStrokeColor(CGColor(red: 0.25, green: 0.90, blue: 1.0, alpha: 0.34))
            } else {
                ctx.setStrokeColor(CGColor(red: 1.0, green: 0.94, blue: 0.65, alpha: 0.24))
            }
            ctx.setLineWidth(1.0)
            ctx.setLineDash(phase: 0, lengths: [6, 5])
            ctx.move(to: CGPoint(x: x, y: 0))
            ctx.addLine(to: CGPoint(x: x, y: h))
            ctx.move(to: CGPoint(x: 0, y: cgY))
            ctx.addLine(to: CGPoint(x: w, y: cgY))
            ctx.strokePath()
        }
        ctx.restoreGState()

        // Minor 50-unit perimeter ticks along all four edges
        ctx.saveGState()
        ctx.setLineWidth(1.5)
        ctx.setStrokeColor(CGColor(red: 1.0, green: 0.88, blue: 0.32, alpha: 0.72))
        let tickLen: CGFloat = 9
        for step in stride(from: 50, through: 950, by: 50) {
            let norm = CGFloat(step) / 1000.0
            let x = (norm * w).rounded()
            let cgY = h - (norm * h).rounded()
            ctx.move(to: CGPoint(x: x, y: h))
            ctx.addLine(to: CGPoint(x: x, y: h - tickLen))
            ctx.move(to: CGPoint(x: x, y: 0))
            ctx.addLine(to: CGPoint(x: x, y: tickLen))
            ctx.move(to: CGPoint(x: 0, y: cgY))
            ctx.addLine(to: CGPoint(x: tickLen, y: cgY))
            ctx.move(to: CGPoint(x: w, y: cgY))
            ctx.addLine(to: CGPoint(x: w - tickLen, y: cgY))
        }
        ctx.strokePath()
        ctx.restoreGState()

        // Numeric ruler badges along all four edges (top, bottom, left, right)
        for step in stride(from: 100, through: 900, by: 100) {
            let label = "\(step)"
            let norm = CGFloat(step) / 1000.0
            let x = norm * w
            let cgY = h - (norm * h)

            // Top edge badge
            drawBadge(
                label,
                center: CGPoint(x: min(max(x, 22), w - 22), y: h - 13),
                font: tickFont,
                isHighlight: step == 500,
                in: ctx
            )
            // Bottom edge badge
            drawBadge(
                label,
                center: CGPoint(x: min(max(x, 22), w - 22), y: 13),
                font: tickFont,
                isHighlight: step == 500,
                in: ctx
            )
            // Left edge badge
            drawBadge(
                label,
                center: CGPoint(x: 20, y: min(max(cgY, 26), h - 28)),
                font: tickFont,
                isHighlight: step == 500,
                in: ctx
            )
            // Right edge badge
            drawBadge(
                label,
                center: CGPoint(x: w - 20, y: min(max(cgY, 26), h - 28)),
                font: tickFont,
                isHighlight: step == 500,
                in: ctx
            )
        }

        // Subtle crosshair ticks at (200,200)..(800,800) intersections for chart extrema grounding
        ctx.saveGState()
        ctx.setLineWidth(1.2)
        ctx.setStrokeColor(CGColor(red: 0.35, green: 0.94, blue: 1.0, alpha: 0.42))
        let crossRadius: CGFloat = 5.0
        for gx in stride(from: 200, through: 800, by: 200) {
            let cx = (CGFloat(gx) / 1000.0) * w
            for gy in stride(from: 200, through: 800, by: 200) {
                let cy = h - (CGFloat(gy) / 1000.0) * h
                ctx.move(to: CGPoint(x: cx - crossRadius, y: cy))
                ctx.addLine(to: CGPoint(x: cx + crossRadius, y: cy))
                ctx.move(to: CGPoint(x: cx, y: cy - crossRadius))
                ctx.addLine(to: CGPoint(x: cx, y: cy + crossRadius))
            }
        }
        ctx.strokePath()
        ctx.restoreGState()

        return ctx.makeImage() ?? sourceImage
    }

    public struct ZoomedCropResult: @unchecked Sendable {
        public let jpegData: Data
        public let cropSummary: String

        public init(jpegData: Data, cropSummary: String) {
            self.jpegData = jpegData
            self.cropSummary = cropSummary
        }
    }

    public static func cropAndCalibrate(
        from sourceImage: CGImage, box: Box2D, geometry: DisplayGeometry,
        compressionQuality: Double = 0.88
    ) -> ZoomedCropResult? {
        // The submitted bitmap can be smaller than the display's backing pixels.
        let width = Double(sourceImage.width), height = Double(sourceImage.height)
        let bounds = [box.xmin, box.ymin, box.xmax, box.ymax]
        guard bounds.allSatisfy(\.isFinite) else { return nil }
        let dx: Double, dy: Double
        switch box.unit {
        case .unit01: (dx, dy) = (1, 1)
        case .pixels: (dx, dy) = (width, height)
        case .auto where bounds.contains(where: { $0 > 1000 }): (dx, dy) = (width, height)
        case .auto, .grid1000: (dx, dy) = (1000, 1000)
        }
        let x0 = max(0, box.xmin / dx), x1 = min(1, box.xmax / dx)
        let y0 = max(0, box.ymin / dy), y1 = min(1, box.ymax / dy)
        guard x0 < x1, y0 < y1 else { return nil }
        let rect = CGRect(x: x0 * width, y: y0 * height,
                          width: (x1 - x0) * width, height: (y1 - y0) * height).integral
        guard rect.width >= 16, rect.height >= 16, let crop = sourceImage.cropping(to: rect) else { return nil }
        let scale = max(1, 1280 / max(rect.width, rect.height))
        let w = (rect.width * scale).rounded(), h = (rect.height * scale).rounded()
        guard let ctx = CGContext(data: nil, width: Int(w), height: Int(h), bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
        let font = CTFontCreateWithName("Menlo-Bold" as CFString, 13, nil)
        func ruler(_ low: Double, _ high: Double, horizontal: Bool) -> String {
            let start = Int((low * 1000).rounded()), end = Int((high * 1000).rounded())
            let length = horizontal ? w : h
            let spacing = max(1, Int(length / (horizontal ? 70 : 50)))
            let count = min(spacing, end - start)
            for i in 0...count {
                let value = start + Int((Double(end - start) * Double(i) / Double(max(1, count))).rounded())
                let pixel = Double(value) / 1000 * (horizontal ? width : height)
                let offset = pixel - (horizontal ? rect.minX : rect.minY)
                let pos = min(length - 1, max(0, (offset * scale).rounded())) + 0.5
                let y = h - pos
                ctx.setStrokeColor(CGColor(red: 1, green: 0.88, blue: 0.32, alpha: 0.75))
                ctx.setLineDash(phase: 0, lengths: [5, 5])
                ctx.move(to: horizontal ? CGPoint(x: pos, y: h) : CGPoint(x: 0, y: y))
                ctx.addLine(to: horizontal ? CGPoint(x: pos, y: 0) : CGPoint(x: w, y: y))
                ctx.strokePath()
                ctx.setLineDash(phase: 0, lengths: [])
                let center = horizontal ? CGPoint(x: min(w - 21, max(21, pos)), y: h - 12)
                                        : CGPoint(x: 21, y: min(h - 35, max(12, y)))
                drawBadge(String(value), center: center, font: font, isHighlight: value == 500, in: ctx)
            }
            return "[\(start)..\(end)]"
        }
        let x = ruler(x0, x1, horizontal: true)
        let y = ruler(y0, y1, horizontal: false)
        guard let image = ctx.makeImage(),
              let data = try? ScreenCaptureUtilities.encodeJPEG(image, compressionQuality: compressionQuality) else { return nil }
        return ZoomedCropResult(jpegData: data,
                                cropSummary: "Zoomed crop covers global 0..1000 X:\(x) Y:\(y)")
    }

    private static func drawBadge(
        _ text: String,
        center: CGPoint,
        font: CTFont,
        isHighlight: Bool,
        in ctx: CGContext
    ) {
        let fgColor = isHighlight
            ? CGColor(red: 0.35, green: 0.94, blue: 1.0, alpha: 1.0)
            : CGColor(red: 1.0, green: 0.86, blue: 0.28, alpha: 1.0)

        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: fgColor,
        ]
        guard let attrStr = CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary) else {
            return
        }
        let line = CTLineCreateWithAttributedString(attrStr)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let textWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let pillW = textWidth + 8
        let pillH = ascent + descent + 4
        let pillRect = CGRect(
            x: (center.x - pillW / 2.0).rounded(),
            y: (center.y - pillH / 2.0).rounded(),
            width: pillW.rounded(),
            height: pillH.rounded()
        )

        ctx.saveGState()
        let path = CGPath(roundedRect: pillRect, cornerWidth: 4, cornerHeight: 4, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(CGColor(red: 0.04, green: 0.05, blue: 0.10, alpha: 0.84))
        ctx.fillPath()

        ctx.addPath(path)
        ctx.setStrokeColor(isHighlight
            ? CGColor(red: 0.35, green: 0.94, blue: 1.0, alpha: 0.55)
            : CGColor(red: 1.0, green: 0.86, blue: 0.28, alpha: 0.45))
        ctx.setLineWidth(1.0)
        ctx.strokePath()

        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: pillRect.minX + 4, y: pillRect.minY + descent + 2)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}
