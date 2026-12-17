import CoreGraphics
import Foundation
import ImageIO
import Testing
import ZeusCore
import ZeusDesktop

@Suite("DisplayAndCapture")
struct DisplayAndCaptureTests {
    private func makeSolidImage(
        width: Int = 320,
        height: Int = 200,
        background: (CGFloat, CGFloat, CGFloat) = (0.07, 0.09, 0.14),
        accentRect: CGRect? = nil,
        accentColor: (CGFloat, CGFloat, CGFloat) = (0.96, 0.96, 0.96)
    ) -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(red: background.0, green: background.1, blue: background.2, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if let rect = accentRect {
            ctx.setFillColor(red: accentColor.0, green: accentColor.1, blue: accentColor.2, alpha: 1.0)
            ctx.fill(rect)
        }
        return ctx.makeImage()!
    }

    private func makeElement(
        id: Int = 0,
        role: String = "AXButton",
        title: String,
        x: Double,
        y: Double,
        width: Double = 80,
        height: Double = 24
    ) -> UIElementSummary {
        UIElementSummary(
            elementID: id,
            role: role,
            title: title,
            frameX: x,
            frameY: y,
            frameWidth: width,
            frameHeight: height,
            normalizedCenterX: ((x + width / 2.0) / 1440.0 * 1000.0).rounded(),
            normalizedCenterY: ((y + height / 2.0) / 900.0 * 1000.0).rounded()
        )
    }

    @Test("DisplayManager derives Retina backing scale factor and preserves geometry across image resize")
    func displayGeometryRetinaMath() throws {
        let retina = DisplayManager.makeGeometry(
            displayID: 1,
            logicalBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
            pixelWidth: 2880,
            pixelHeight: 1800
        )
        #expect(retina.displayID == 1)
        #expect(retina.logicalWidth == 1440)
        #expect(retina.logicalHeight == 900)
        #expect(retina.pixelWidth == 2880)
        #expect(retina.pixelHeight == 1800)
        #expect(retina.backingScaleFactor == 2.0)
        #expect(retina.imageWidth == 2880)
        #expect(retina.imageHeight == 1800)

        let downscaled = retina.withImageSize(width: 1440, height: 900)
        #expect(downscaled.pixelWidth == 2880)
        #expect(downscaled.backingScaleFactor == 2.0)
        #expect(downscaled.imageWidth == 1440)
        #expect(downscaled.imageHeight == 900)

        let standard = DisplayManager.makeGeometry(
            displayID: 2,
            logicalBounds: CGRect(x: -1920, y: 120, width: 1920, height: 1080),
            pixelWidth: 1920,
            pixelHeight: 1080
        )
        #expect(standard.backingScaleFactor == 1.0)
        #expect(standard.logicalOriginX == -1920)
        #expect(standard.logicalOriginY == 120)

        let centerPt = try CoordinateNormalizer.resolve(
            point: PointSpec(x: 500, y: 500, unit: .grid1000),
            geometry: standard
        )
        #expect(abs(centerPt.logicalX - (-960.0)) < 0.01)
        #expect(abs(centerPt.logicalY - 660.0) < 0.01)
    }

    @Test("DisplayManager maps points across multi-monitor layouts and live CGGetActiveDisplayList")
    func displayManagerMultiMonitorLookup() {
        let left = DisplayManager.makeGeometry(
            displayID: 10,
            logicalBounds: CGRect(x: -1920, y: 120, width: 1920, height: 1080),
            pixelWidth: 1920,
            pixelHeight: 1080
        )
        let primary = DisplayManager.makeGeometry(
            displayID: 1,
            logicalBounds: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            pixelWidth: 5120,
            pixelHeight: 2880
        )
        let right = DisplayManager.makeGeometry(
            displayID: 20,
            logicalBounds: CGRect(x: 2560, y: 0, width: 1920, height: 1080),
            pixelWidth: 3840,
            pixelHeight: 2160
        )
        let layout = [primary, left, right]

        #expect(DisplayManager.displayContaining(point: CGPoint(x: -100, y: 500), in: layout)?.displayID == 10)
        #expect(DisplayManager.displayContaining(point: CGPoint(x: 0, y: 500), in: layout)?.displayID == 1)
        #expect(DisplayManager.displayContaining(point: CGPoint(x: 2559, y: 1439), in: layout)?.displayID == 1)
        #expect(DisplayManager.displayContaining(point: CGPoint(x: 2560, y: 500), in: layout)?.displayID == 20)
        #expect(DisplayManager.displayContaining(point: CGPoint(x: 9999, y: 9999), in: layout) == nil)
        #expect(DisplayManager.displayContaining(point: CGPoint(x: Double.nan, y: 0), in: layout) == nil)

        // Verify live CoreGraphics enumeration returns coherent display geometry.
        let active = DisplayManager.activeDisplays()
        let livePrimary = DisplayManager.primaryDisplay()
        #expect(livePrimary.logicalWidth > 0)
        #expect(livePrimary.logicalHeight > 0)
        #expect(livePrimary.pixelWidth > 0)
        #expect(livePrimary.pixelHeight > 0)
        #expect(livePrimary.backingScaleFactor >= 1.0)
        if !active.isEmpty {
            #expect(active.contains(where: { $0.displayID == livePrimary.displayID }))
            let mid = CGPoint(
                x: livePrimary.logicalOriginX + livePrimary.logicalWidth / 2.0,
                y: livePrimary.logicalOriginY + livePrimary.logicalHeight / 2.0
            )
            #expect(DisplayManager.displayContaining(point: mid) != nil)
        }
    }

    @Test("CapturedFrame normalizedDifference distinguishes imperceptible noise from real UI changes")
    func perceptualNormalizedDifferenceSensitivity() {
        let geom = DisplayManager.makeGeometry(
            displayID: 1,
            logicalBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
            pixelWidth: 2880,
            pixelHeight: 1800
        )

        let baseImage = makeSolidImage()
        let baseThumb = ScreenCaptureUtilities.computeThumbnail16x16(from: baseImage)
        let baseFrame = CapturedFrame(
            geometry: geom,
            imageData: Data(),
            mimeType: "image/jpeg",
            cgImage: baseImage,
            thumbnail16x16: baseThumb
        )
        let duplicateFrame = CapturedFrame(
            geometry: geom,
            imageData: Data(),
            mimeType: "image/jpeg",
            cgImage: baseImage,
            thumbnail16x16: baseThumb
        )
        #expect(baseFrame.normalizedDifference(from: duplicateFrame) == 0.0)

        // Subtle 2-unit luminance jitter stays strictly below AgentSession's 0.015 frameChanged threshold.
        let jitterThumb = baseThumb.map { val in val <= 253 ? val + 2 : val - 2 }
        let jitterFrame = CapturedFrame(
            geometry: geom,
            imageData: Data(),
            mimeType: "image/jpeg",
            cgImage: nil,
            thumbnail16x16: jitterThumb
        )
        let jitterDiff = baseFrame.normalizedDifference(from: jitterFrame)
        #expect(jitterDiff > 0.0)
        #expect(jitterDiff < 0.015)

        // A localized UI modal/banner change (~12% area) crosses the 0.015 sensitivity threshold clearly.
        let uiChangedImage = makeSolidImage(accentRect: CGRect(x: 90, y: 60, width: 120, height: 70))
        let uiChangedThumb = ScreenCaptureUtilities.computeThumbnail16x16(from: uiChangedImage)
        let uiChangedFrame = CapturedFrame(
            geometry: geom,
            imageData: Data(),
            mimeType: "image/jpeg",
            cgImage: uiChangedImage,
            thumbnail16x16: uiChangedThumb
        )
        let uiDiff = baseFrame.normalizedDifference(from: uiChangedFrame)
        #expect(uiDiff > 0.015)
        #expect(uiDiff < 0.5)

        // Extreme black vs white and empty thumbnails produce 1.0.
        let black = CapturedFrame(
            geometry: geom,
            imageData: Data(),
            mimeType: "image/jpeg",
            cgImage: nil,
            thumbnail16x16: [UInt8](repeating: 0, count: 256)
        )
        let white = CapturedFrame(
            geometry: geom,
            imageData: Data(),
            mimeType: "image/jpeg",
            cgImage: nil,
            thumbnail16x16: [UInt8](repeating: 255, count: 256)
        )
        let empty = CapturedFrame(
            geometry: geom,
            imageData: Data(),
            mimeType: "image/jpeg",
            cgImage: nil,
            thumbnail16x16: []
        )
        #expect(black.normalizedDifference(from: white) == 1.0)
        #expect(empty.normalizedDifference(from: white) == 1.0)
    }

    @Test("CGImageDestination JPEG encoding, FrameRingBuffer, and LiveScreenStream idle status")
    func jpegEncodingAndRingBuffer() async throws {
        let image = makeSolidImage(width: 240, height: 160, accentRect: CGRect(x: 40, y: 40, width: 80, height: 40))
        let jpegData = try ScreenCaptureUtilities.encodeJPEG(image, compressionQuality: 0.82)
        #expect(jpegData.count > 100)
        #expect(jpegData[0] == 0xFF && jpegData[1] == 0xD8)

        let source = CGImageSourceCreateWithData(jpegData as CFData, nil)
        let decoded = source.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        #expect(decoded?.width == 240)
        #expect(decoded?.height == 160)

        var ring = FrameRingBuffer<Int>(capacity: 3)
        #expect(ring.isEmpty)
        for value in 1...5 {
            ring.append(value)
        }
        #expect(ring.count == 3)
        #expect(ring.latest == 5)
        #expect(ring.allElements() == [3, 4, 5])
        ring.removeAll()
        #expect(ring.isEmpty)
        #expect(ring.latest == nil)

        let stream = LiveScreenStream()
        let status = await stream.status()
        #expect(!status.isRunning)
        #expect(status.bufferedCount == 0)
        #expect(status.totalFramesReceived == 0)
        #expect(status.lastErrorDescription == nil)

        // Verify clean fallback when stream is not started.
        let fallbackStream = LiveScreenStream(ringCapacity: 4) { maxDim, blackout, _ in
            try await SyntheticScreenCapture().capture(maxDimension: maxDim, blackoutBundleIDs: blackout)
        }
        let fallbackFrame = try await fallbackStream.latestFrame()
        #expect(fallbackFrame.mimeType == "image/jpeg")
        #expect(!fallbackFrame.imageData.isEmpty)
        let protocolFrame = try await fallbackStream.capture(maxDimension: 720, blackoutBundleIDs: ["com.example.secret"])
        #expect(protocolFrame.geometry.imageWidth == 720)
        #expect(protocolFrame.excludedAppCount == 1)
    }

    @Test("AccessibilityInspector sorts Set-of-Marks elements deterministically in reading order")
    func setOfMarksReadingOrderSorting() {
        #expect(AccessibilityInspector.sortAndIndexReadingOrder([]).isEmpty)

        // Row 1 (toolbar, centerY ~ 56 even with mixed heights 24pt vs 32pt): Back, Search, Share
        let back = makeElement(id: 99, title: "Back", x: 20, y: 44, width: 40, height: 24)
        let search = makeElement(id: 42, role: "AXTextField", title: "Search", x: 140, y: 40, width: 320, height: 32)
        let share = makeElement(id: 7, title: "Share", x: 520, y: 44, width: 50, height: 24)

        // Row 2 (content header, centerY = 132): Sidebar, Main CTA
        let sidebar = makeElement(id: 3, title: "Sidebar", x: 20, y: 120, width: 100, height: 24)
        let mainCTA = makeElement(id: 1, title: "Create Key", x: 300, y: 120, width: 120, height: 24)

        // Row 3 (footer, centerY = 262): Cancel, Confirm
        let cancel = makeElement(id: 55, title: "Cancel", x: 200, y: 250, width: 80, height: 24)
        let confirm = makeElement(id: 12, title: "Confirm", x: 310, y: 250, width: 80, height: 24)

        let expectedTitles = ["Back", "Search", "Share", "Sidebar", "Create Key", "Cancel", "Confirm"]

        // Scrambled input orders must always converge to identical reading-order indices 1...7.
        let scrambledA = [confirm, share, sidebar, back, cancel, search, mainCTA]
        let scrambledB = [mainCTA, cancel, back, confirm, search, share, sidebar]

        let sortedA = AccessibilityInspector.sortAndIndexReadingOrder(scrambledA)
        let sortedB = AccessibilityInspector.sortAndIndexReadingOrder(scrambledB)

        #expect(sortedA.map(\.title) == expectedTitles)
        #expect(sortedB.map(\.title) == expectedTitles)
        #expect(sortedA.map(\.elementID) == [1, 2, 3, 4, 5, 6, 7])
        #expect(sortedA == sortedB)

        // Ensure tighter vertically separated rows outside rowTolerance remain distinct rows.
        let row1Right = makeElement(title: "Row1Right", x: 300, y: 10, width: 80, height: 16) // centerY = 18
        let row2Left = makeElement(title: "Row2Left", x: 10, y: 30, width: 80, height: 16)   // centerY = 38
        let tightSorted = AccessibilityInspector.sortAndIndexReadingOrder([row2Left, row1Right], rowTolerance: 8.0)
        #expect(tightSorted.map(\.title) == ["Row1Right", "Row2Left"])
        #expect(tightSorted.map(\.elementID) == [1, 2])

        // Verify resolveElementID and resolveSemanticQuery work with the sorted indices.
        #expect(AccessibilityInspector.resolveElementID(2, in: sortedA)?.title == "Search")
        #expect(AccessibilityInspector.resolveSemanticQuery("create key", in: sortedA)?.elementID == 5)
    }
}
