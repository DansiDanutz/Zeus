import CoreGraphics
import Foundation
import ImageIO
import Metal
import Testing
import UniformTypeIdentifiers
@testable import ZeusUI

@Suite("Blossom Metal")
struct BlossomMetalTests {
    // MARK: - Uniform Layout

    @Test("BlossomUniforms matches the Metal float4 layout byte-for-byte")
    func uniformLayout() {
        #expect(MemoryLayout<BlossomUniforms>.stride == BlossomUniforms.expectedStride)
        #expect(MemoryLayout<BlossomUniforms>.stride == 208)
        #expect(MemoryLayout<BlossomUniforms>.size == 208)
        #expect(MemoryLayout<BlossomUniforms>.offset(of: \.viewport) == 0)
        #expect(MemoryLayout<BlossomUniforms>.offset(of: \.lens) == 16)
        #expect(MemoryLayout<BlossomUniforms>.offset(of: \.motion) == 32)
        #expect(MemoryLayout<BlossomUniforms>.offset(of: \.center) == 48)
        #expect(MemoryLayout<BlossomUniforms>.offset(of: \.lighting) == 64)
        #expect(MemoryLayout<BlossomUniforms>.offset(of: \.highlightX) == 80)
        #expect(MemoryLayout<BlossomUniforms>.offset(of: \.highlightY) == 96)
        #expect(MemoryLayout<BlossomUniforms>.offset(of: \.neutralWeights) == 112)
        #expect(MemoryLayout<BlossomUniforms>.offset(of: \.voiceWeights) == 128)
        #expect(MemoryLayout<BlossomUniforms>.offset(of: \.highlightShape) == 144)
        #expect(MemoryLayout<BlossomUniforms>.offset(of: \.saturation) == 160)
        #expect(MemoryLayout<BlossomUniforms>.offset(of: \.breathScale) == 164)
        #expect(MemoryLayout<BlossomUniforms>.offset(of: \.flight) == 168)
        #expect(MemoryLayout<BlossomUniforms>.offset(of: \.clearBlend) == 172)
        #expect(MemoryLayout<BlossomUniforms>.offset(of: \.tint) == 176)
        #expect(MemoryLayout<BlossomUniforms>.offset(of: \.accent) == 192)
    }

    @Test("Uniform builder packs state, phase and highlight directions")
    func uniformPacking() {
        let presentation = BlossomPresentation.resolve(
            state: .acting,
            micLevel: 0.0,
            reduceMotion: false,
            pulse: 0.5
        )
        let uniforms = BlossomUniforms.make(
            viewportSize: CGSize(width: 400, height: 52),
            restingCenter: CGPoint(x: 200, y: 26),
            lensSize: CGSize(width: 398, height: 50),
            phase: 1.5,
            centerOffset: SIMD2<Float>(2, -1),
            presentation: presentation,
            sectors: 96,
            rings: 28
        )
        #expect(uniforms.viewport == SIMD4<Float>(400, 52, 200, 26))
        #expect(uniforms.lens == SIMD4<Float>(398, 50, presentation.platter, presentation.voice))
        #expect(uniforms.motion == SIMD4<Float>(1.5, 96, 28, presentation.density))
        #expect(uniforms.center == SIMD4<Float>(202, 25, 0, presentation.rimStrength))
        #expect(uniforms.lighting == SIMD4<Float>(1, 1, presentation.neutralPulse, 1))
        #expect(uniforms.saturation == presentation.saturation)
        #expect(uniforms.breathScale == presentation.breathScale)
        #expect(uniforms.flight == 0)
        #expect(uniforms.clearBlend == 0)
        #expect(uniforms.accent == SIMD4<Float>(presentation.accent.x, presentation.accent.y, presentation.accent.z, 1))

        let xs = [uniforms.highlightX.x, uniforms.highlightX.y, uniforms.highlightX.z, uniforms.highlightX.w]
        let ys = [uniforms.highlightY.x, uniforms.highlightY.y, uniforms.highlightY.z, uniforms.highlightY.w]
        for index in 0..<4 {
            let length = (xs[index] * xs[index] + ys[index] * ys[index]).squareRoot()
            #expect(abs(length - 1.0) < 0.0001)
        }
    }

    // MARK: - Palette & Presentation

    @Test("Each pill state resolves a distinct Skydive accent")
    func statePalette() {
        #expect(BlossomPalette.accent(for: .idle) == SIMD3<Float>(53.0 / 255.0, 102.0 / 255.0, 240.0 / 255.0))
        #expect(BlossomPalette.accent(for: .listening) == SIMD3<Float>(0.118, 0.902, 0.635))
        #expect(BlossomPalette.accent(for: .acting) == SIMD3<Float>(0.847, 0.973, 0.337))
        #expect(BlossomPalette.accent(for: .done) == SIMD3<Float>(0.204, 0.886, 0.545))

        let idle = BlossomPresentation.resolve(state: .idle, micLevel: 0, reduceMotion: false, pulse: 0.5)
        let listeningQuiet = BlossomPresentation.resolve(state: .listening, micLevel: 0, reduceMotion: false, pulse: 0.5)
        let listeningLoud = BlossomPresentation.resolve(state: .listening, micLevel: 1, reduceMotion: false, pulse: 1.0)
        let acting = BlossomPresentation.resolve(state: .acting, micLevel: 0, reduceMotion: false, pulse: 0.5)
        let done = BlossomPresentation.resolve(state: .done, micLevel: 0, reduceMotion: false, pulse: 0.5)

        #expect(listeningLoud.voice > listeningQuiet.voice)
        #expect(listeningLoud.density > listeningQuiet.density)
        #expect(listeningLoud.rimStrength > listeningQuiet.rimStrength)
        #expect(listeningLoud.breathScale > 1.0)
        #expect(listeningQuiet.voice > idle.voice)
        #expect(acting.voice > idle.voice)
        #expect(done.neutralPulse > idle.neutralPulse)
        #expect(idle.flight == 0 && idle.clearBlend == 0)
        #expect(idle.tint == .zero)
    }

    @Test("Reduce Motion freezes breathing and speech response")
    func reduceMotionPresentation() {
        let moving = BlossomPresentation.resolve(state: .listening, micLevel: 1, reduceMotion: false, pulse: 1.0)
        let still = BlossomPresentation.resolve(state: .listening, micLevel: 1, reduceMotion: true, pulse: 1.0)
        #expect(still.breathScale == 1.0)
        #expect(moving.breathScale > 1.0)
        #expect(still.neutralPulse < moving.neutralPulse)
        #expect(still.accent == moving.accent)
    }

    // MARK: - Contour & Mesh

    @Test("Capsule contour stays inside the lens bounds for horizontal and vertical lenses")
    func contourBounds() {
        let horizontalSize = CGSize(width: 400, height: 50)
        let horizontalCenter = CGPoint(x: 200, y: 25)
        let horizontal = BlossomContour.rimPoints(size: horizontalSize, center: horizontalCenter, sectors: 96)
        #expect(horizontal.count == 96)
        for point in horizontal {
            #expect(abs(point.x - 200) <= 200.01)
            #expect(abs(point.y - 25) <= 25.01)
            #expect(point.x == point.z)
            #expect(point.y == point.w)
        }
        // Ends of the capsule reach the left and right bounds.
        #expect(horizontal.map(\.x).min()! <= 0.5)
        #expect(horizontal.map(\.x).max()! >= 399.5)

        let verticalSize = CGSize(width: 50, height: 400)
        let verticalCenter = CGPoint(x: 25, y: 200)
        let vertical = BlossomContour.rimPoints(size: verticalSize, center: verticalCenter, sectors: 64)
        #expect(vertical.count == 64)
        for point in vertical {
            #expect(abs(point.x - 25) <= 25.01)
            #expect(abs(point.y - 200) <= 200.01)
        }
        #expect(vertical.map(\.y).min()! <= 0.5)
        #expect(vertical.map(\.y).max()! >= 399.5)
    }

    @Test("Pigment contour scales toward the resting center")
    func pigmentContour() {
        let size = CGSize(width: 300, height: 50)
        let center = CGPoint(x: 150, y: 25)
        let physical = BlossomContour.rimPoints(size: size, center: center, sectors: 48, pigmentScale: 1.0)
        let pigment = BlossomContour.rimPoints(size: size, center: center, sectors: 48, pigmentScale: 0.9)
        for (p, g) in zip(physical, pigment) {
            // Physical rim matches between calls; pigment rim pulls inward.
            #expect(g.x == p.x)
            #expect(g.y == p.y)
            let pigmentX = Swift.abs(Float(g.z) - Float(center.x))
            let physicalX = Swift.abs(Float(g.x) - Float(center.x)) + 0.001
            let pigmentY = Swift.abs(Float(g.w) - Float(center.y))
            let physicalY = Swift.abs(Float(g.y) - Float(center.y)) + 0.001
            #expect(pigmentX <= physicalX)
            #expect(pigmentY <= physicalY)
        }
    }

    @Test("Mesh indices form a center fan plus ring quads with valid vertex ids")
    func meshIndices() {
        let sectors = 8
        let rings = 4
        let indices = BlossomContour.indices(sectors: sectors, rings: rings)
        #expect(indices.count == sectors * (6 * rings - 3))
        #expect(indices.count % 3 == 0)
        let vertexCount = UInt32(1 + sectors * rings)
        #expect(indices.allSatisfy { $0 < vertexCount })
        #expect(indices.filter { $0 == 0 }.count == sectors)

        for sector in 0..<sectors {
            let next = (sector + 1) % sectors
            let first = UInt32(1 + sector * rings)
            let second = UInt32(1 + next * rings)
            var found = false
            var index = 0
            while index + 2 < indices.count {
                if indices[index] == 0, indices[index + 1] == first, indices[index + 2] == second {
                    found = true
                    break
                }
                index += 3
            }
            #expect(found)
        }
    }

    // MARK: - Metal Resources & Rendering

    @Test("Metal shader resources load and compile", .enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func shadersCompile() throws {
        #expect(!Thread.isMainThread)
        #expect(BlossomMetalLibrary.source(named: "BlossomSurface")?.contains("blossomFragment") == true)
        #expect(BlossomMetalLibrary.source(named: "DockMotionBlur")?.contains("dockShutter") == true)
        #expect(BlossomMetalLibrary.source(named: "MissingShader") == nil)
        #expect(BlossomMetalRenderer(device: nil) == nil)

        let device = try #require(MTLCreateSystemDefaultDevice())
        let blossomLibrary = try BlossomMetalLibrary.makeLibrary(device: device, named: "BlossomSurface")
        let cachedLibrary = try BlossomMetalLibrary.makeLibrary(device: device, named: "BlossomSurface")
        let cacheReturnedSameLibrary = (cachedLibrary as AnyObject) === (blossomLibrary as AnyObject)
        #expect(cacheReturnedSameLibrary)
        #expect(blossomLibrary.makeFunction(name: "blossomVertex") != nil)
        #expect(blossomLibrary.makeFunction(name: "blossomFragment") != nil)
        let dockLibrary = try BlossomMetalLibrary.makeLibrary(device: device, named: "DockMotionBlur")
        #expect(dockLibrary.makeFunction(name: "dockFullscreen") != nil)
        #expect(dockLibrary.makeFunction(name: "dockShutter") != nil)

        #expect(BlossomMetalRenderer(device: device) != nil)
        #expect(DockMotionBlurPipeline(device: device, pixelFormat: .bgra8Unorm) != nil)
    }

    @Test("Offscreen snapshot renders premultiplied translucent glass", .enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func snapshotRendersGlass() throws {
        #expect(!Thread.isMainThread)
        let device = try #require(MTLCreateSystemDefaultDevice())
        let renderer = try #require(BlossomMetalRenderer(device: device))
        guard let image = renderer.renderSnapshot(
            size: CGSize(width: 276, height: 52),
            scale: 2.0,
            state: .listening,
            micLevel: 0.85,
            reduceMotion: true
        ) else {
            Issue.record("Blossom snapshot failed")
            return
        }
        #expect(image.width == 552)
        #expect(image.height == 104)
        guard let raw = image.dataProvider?.data else {
            Issue.record("Blossom snapshot has no pixel data")
            return
        }
        let data = raw as Data
        let bytesPerRow = image.bytesPerRow
        func pixel(x: Int, y: Int) -> (b: UInt8, g: UInt8, r: UInt8, a: UInt8) {
            let offset = y * bytesPerRow + x * 4
            return (data[offset], data[offset + 1], data[offset + 2], data[offset + 3])
        }

        let center = pixel(x: image.width / 2, y: image.height / 2)
        #expect(center.a > 80)
        #expect(center.a < 255)
        // Listening accent is emerald: green dominates the chromatic face.
        #expect(center.g > center.b)

        let corner = pixel(x: 0, y: 0)
        #expect(corner.a == 0)

        // Top lip is brighter than the deep center due to the frost shoulder.
        let lip = pixel(x: image.width / 2, y: 3)
        #expect(lip.a > 0)
        let centerLuma = Int(center.r) + Int(center.g) + Int(center.b)
        let lipLuma = Int(lip.r) + Int(lip.g) + Int(lip.b)
        #expect(lipLuma > centerLuma)

        // DockMotionBlur pass also produces a valid frame.
        guard let blurred = renderer.renderSnapshot(
            size: CGSize(width: 276, height: 52),
            scale: 2.0,
            state: .acting,
            micLevel: 0.0,
            reduceMotion: true,
            shutter: SIMD2<Float>(0.03, 0.0)
        ) else {
            Issue.record("Blossom shutter snapshot failed")
            return
        }
        #expect(blurred.width == 552)
        #expect(blurred.height == 104)
        guard let blurredRaw = blurred.dataProvider?.data else {
            Issue.record("Blurred snapshot has no pixel data")
            return
        }
        let blurredData = blurredRaw as Data
        let blurredCenterOffset = (image.height / 2) * blurred.bytesPerRow + (image.width / 2) * 4
        #expect(blurredData[blurredCenterOffset + 3] > 80)

        if let directory = ProcessInfo.processInfo.environment["ZEUS_BLOSSOM_SNAPSHOT_DIR"] {
            try? writeBlossomSnapshots(renderer: renderer, directory: directory)
        }
    }

    private func writeBlossomSnapshots(renderer: BlossomMetalRenderer, directory: String) throws {
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (state, name) in [
            (BlossomVisualState.idle, "idle"),
            (BlossomVisualState.listening, "listening"),
            (BlossomVisualState.acting, "acting"),
            (BlossomVisualState.done, "done"),
        ] {
            guard let image = renderer.renderSnapshot(
                size: CGSize(width: 410, height: 52),
                scale: 2.0,
                state: state,
                micLevel: state == .listening ? 0.85 : 0.0,
                reduceMotion: true,
                pulse: 0.8
            ) else { continue }
            let url = folder.appendingPathComponent("blossom-\(name).png")
            guard let destination = CGImageDestinationCreateWithURL(
                url as CFURL,
                UTType.png.identifier as CFString,
                1,
                nil
            ) else { continue }
            CGImageDestinationAddImage(destination, image, nil)
            CGImageDestinationFinalize(destination)
        }
    }
}
