import Testing
import ZeusCore

@Suite("CoordinateNormalizer")
struct CoordinateNormalizerTests {
    private let retinaGeom = DisplayGeometry(
        displayID: 1,
        logicalOriginX: 0,
        logicalOriginY: 0,
        logicalWidth: 2560,
        logicalHeight: 1440,
        pixelWidth: 5120,
        pixelHeight: 2880,
        backingScaleFactor: 2.0,
        imageWidth: 1440,
        imageHeight: 810
    )

    @Test("Resolves [0, 1] unit coordinates cleanly")
    func resolvesUnit01() throws {
        let resolved = try CoordinateNormalizer.resolve(
            point: PointSpec(x: 0.5, y: 0.25, unit: .auto),
            geometry: retinaGeom
        )
        #expect(resolved.inferredUnit == .unit01)
        #expect(abs(resolved.logicalX - 1280.0) < 0.01)
        #expect(abs(resolved.logicalY - 360.0) < 0.01)
        #expect(!resolved.wasClamped)
    }

    @Test("Resolves DeepSeek 0..1000 normalized grid cleanly on resized capture")
    func resolvesGrid1000() throws {
        let resolved = try CoordinateNormalizer.resolve(
            point: PointSpec(x: 500, y: 250, unit: .auto),
            geometry: retinaGeom
        )
        #expect(resolved.inferredUnit == .grid1000)
        #expect(abs(resolved.logicalX - 1280.0) < 0.01)
        #expect(abs(resolved.logicalY - 360.0) < 0.01)
        #expect(!resolved.wasClamped)
    }

    @Test("Resolves submitted image pixel coordinates (Valen-Team PR #52)")
    func resolvesSubmittedImagePixels() throws {
        // Submitted image is 1440x810; midpoint is (1080, 405) -> 0.75, 0.5 of logical 2560x1440
        let resolved = try CoordinateNormalizer.resolve(
            point: PointSpec(x: 1080, y: 405, unit: .pixels),
            geometry: retinaGeom
        )
        #expect(resolved.inferredUnit == .pixels)
        #expect(abs(resolved.logicalX - 1920.0) < 1.0)
        #expect(abs(resolved.logicalY - 720.0) < 1.0)
    }

    @Test("Resolves multi-monitor negative and offset display origins")
    func resolvesMultiMonitorOrigins() throws {
        let leftMonitor = DisplayGeometry(
            displayID: 2,
            logicalOriginX: -1920,
            logicalOriginY: 120,
            logicalWidth: 1920,
            logicalHeight: 1080,
            pixelWidth: 1920,
            pixelHeight: 1080,
            backingScaleFactor: 1.0,
            imageWidth: 1280,
            imageHeight: 720
        )
        let resolved = try CoordinateNormalizer.resolve(
            point: PointSpec(x: 500, y: 500, unit: .grid1000),
            geometry: leftMonitor
        )
        #expect(abs(resolved.logicalX - (-960.0)) < 0.01)
        #expect(abs(resolved.logicalY - 660.0) < 0.01)
    }

    @Test("Resolves box_2d midpoint and bounding rectangle")
    func resolvesBox2D() throws {
        let box = Box2D(ymin: 200, xmin: 400, ymax: 400, xmax: 600, unit: .auto)
        let pt = try CoordinateNormalizer.resolveBox(box, geometry: retinaGeom)
        let rect = try CoordinateNormalizer.resolveBoxRect(box, geometry: retinaGeom)
        #expect(abs(pt.logicalX - 1280.0) < 0.5)
        #expect(abs(pt.logicalY - 432.0) < 0.5)
        #expect(abs(rect.logicalWidth - 512.0) < 1.0)
        #expect(abs(rect.logicalHeight - 288.0) < 1.0)
    }

    @Test("Clamps out-of-range coordinates inside display bounds")
    func clampsOutOfBounds() throws {
        let resolved = try CoordinateNormalizer.resolve(
            point: PointSpec(x: 1800, y: 950, unit: .grid1000),
            geometry: retinaGeom
        )
        #expect(resolved.wasClamped)
        #expect(resolved.logicalX == 2559.0)
        #expect(resolved.logicalY == 1368.0)
    }
}
