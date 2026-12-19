import CoreGraphics
import Foundation
import Metal
import MetalKit
import QuartzCore
import simd

// MARK: - Visual State & Palette

/// The four visual states of the command bar that influence the Blossom
/// liquid-glass material. Mirrors Skydive's BlossomMaterial state palette.
public enum BlossomVisualState: Sendable, Equatable {
    case idle
    case listening
    case acting
    case done
}

public enum BlossomPalette {
    /// Skydive's native blue accent used on the resting glass.
    public static let idleAccent = SIMD3<Float>(53.0 / 255.0, 102.0 / 255.0, 240.0 / 255.0)
    public static let listeningAccent = SIMD3<Float>(0.118, 0.902, 0.635)
    public static let actingAccent = SIMD3<Float>(0.847, 0.973, 0.337)
    public static let doneAccent = SIMD3<Float>(0.204, 0.886, 0.545)

    public static func accent(for state: BlossomVisualState) -> SIMD3<Float> {
        switch state {
        case .idle: return idleAccent
        case .listening: return listeningAccent
        case .acting: return actingAccent
        case .done: return doneAccent
        }
    }
}

// MARK: - Presentation Mapping

/// Resolved shader inputs derived from a pill visual state and live voice level.
/// Kept pure so it can be unit-tested independently of Metal.
public struct BlossomPresentation: Sendable, Equatable {
    public var accent: SIMD3<Float>
    public var voice: Float
    public var platter: Float
    public var micLevel: Float
    public var density: Float
    public var saturation: Float
    public var breathScale: Float
    public var neutralPulse: Float
    public var rimStrength: Float
    public var speechResponse: Float
    public var flight: Float
    public var clearBlend: Float
    public var tint: SIMD4<Float>
    public var shutter: SIMD2<Float>

    public init(
        accent: SIMD3<Float>,
        voice: Float,
        platter: Float,
        micLevel: Float,
        density: Float,
        saturation: Float,
        breathScale: Float,
        neutralPulse: Float,
        rimStrength: Float,
        speechResponse: Float,
        flight: Float,
        clearBlend: Float,
        tint: SIMD4<Float>,
        shutter: SIMD2<Float>
    ) {
        self.accent = accent
        self.voice = voice
        self.platter = platter
        self.micLevel = micLevel
        self.density = density
        self.saturation = saturation
        self.breathScale = breathScale
        self.neutralPulse = neutralPulse
        self.rimStrength = rimStrength
        self.speechResponse = speechResponse
        self.flight = flight
        self.clearBlend = clearBlend
        self.tint = tint
        self.shutter = shutter
    }

    /// Resolves a presentation from Zeus pill state. `pulse` is a 0...1 breathing
    /// oscillator supplied by the renderer (held constant under Reduce Motion).
    public static func resolve(
        state: BlossomVisualState,
        micLevel: Float,
        reduceMotion: Bool,
        pulse: Float
    ) -> BlossomPresentation {
        let mic = min(1.0, max(0.0, micLevel))
        let breath = min(1.0, max(0.0, pulse))
        let accent = BlossomPalette.accent(for: state)

        switch state {
        case .idle:
            return BlossomPresentation(
                accent: accent,
                voice: 0.34,
                platter: 1.0,
                micLevel: 0.0,
                density: 1.0,
                saturation: 1.0,
                breathScale: 1.0,
                neutralPulse: 0.38,
                rimStrength: 1.0,
                speechResponse: 0.72,
                flight: 0.0,
                clearBlend: 0.0,
                tint: .zero,
                shutter: .zero
            )

        case .listening:
            let voice = 0.58 + 0.42 * mic
            let platter = 0.93 + 0.07 * mic
            let breathScale = reduceMotion ? 1.0 : 1.0 + 0.016 * mic
            let neutralPulse = 0.34 + 0.14 * (reduceMotion ? 0.5 : breath) * mic
            return BlossomPresentation(
                accent: accent,
                voice: voice,
                platter: platter,
                micLevel: mic,
                density: 1.0 + 0.14 * mic,
                saturation: 1.0,
                breathScale: breathScale,
                neutralPulse: neutralPulse,
                rimStrength: 1.04 + 0.42 * mic,
                speechResponse: 0.95,
                flight: 0.0,
                clearBlend: 0.0,
                tint: .zero,
                shutter: .zero
            )

        case .acting:
            let breathScale = reduceMotion ? 1.0 : 1.0 + 0.010 * breath
            return BlossomPresentation(
                accent: accent,
                voice: 0.60 + 0.10 * breath,
                platter: 0.98,
                micLevel: 0.0,
                density: 1.02 + 0.04 * breath,
                saturation: 1.0,
                breathScale: breathScale,
                neutralPulse: 0.52 + 0.20 * breath,
                rimStrength: 1.10 + 0.12 * breath,
                speechResponse: 0.80,
                flight: 0.0,
                clearBlend: 0.0,
                tint: .zero,
                shutter: .zero
            )

        case .done:
            return BlossomPresentation(
                accent: accent,
                voice: 0.68,
                platter: 1.0,
                micLevel: 0.0,
                density: 1.05,
                saturation: 1.0,
                breathScale: 1.0,
                neutralPulse: 0.68,
                rimStrength: 1.18,
                speechResponse: 0.88,
                flight: 0.0,
                clearBlend: 0.0,
                tint: .zero,
                shutter: .zero
            )
        }
    }
}

// MARK: - GPU Uniform Layout (must match BlossomSurface.metal byte-for-byte)

@frozen
public struct BlossomUniforms {
    public var viewport: SIMD4<Float>
    public var lens: SIMD4<Float>
    public var motion: SIMD4<Float>
    public var center: SIMD4<Float>
    public var lighting: SIMD4<Float>
    public var highlightX: SIMD4<Float>
    public var highlightY: SIMD4<Float>
    public var neutralWeights: SIMD4<Float>
    public var voiceWeights: SIMD4<Float>
    public var highlightShape: SIMD4<Float>
    public var saturation: Float
    public var breathScale: Float
    public var flight: Float
    public var clearBlend: Float
    public var tint: SIMD4<Float>
    public var accent: SIMD4<Float>

    public static let expectedStride = 208

    /// Four fixed highlight directions in local material coordinates.
    public static let highlightDirections: [SIMD2<Float>] = [
        normalize(SIMD2<Float>(-0.62, -0.78)),
        normalize(SIMD2<Float>(0.64, -0.77)),
        normalize(SIMD2<Float>(0.86, 0.51)),
        normalize(SIMD2<Float>(-0.76, 0.65)),
    ]

    public static let neutralWeights = SIMD4<Float>(1.0, 0.62, 0.48, 0.30)
    public static let voiceWeights = SIMD4<Float>(1.0, 0.82, 0.62, 0.42)

    public init(
        viewport: SIMD4<Float>,
        lens: SIMD4<Float>,
        motion: SIMD4<Float>,
        center: SIMD4<Float>,
        lighting: SIMD4<Float>,
        highlightX: SIMD4<Float>,
        highlightY: SIMD4<Float>,
        neutralWeights: SIMD4<Float>,
        voiceWeights: SIMD4<Float>,
        highlightShape: SIMD4<Float>,
        saturation: Float,
        breathScale: Float,
        flight: Float,
        clearBlend: Float,
        tint: SIMD4<Float>,
        accent: SIMD4<Float>
    ) {
        self.viewport = viewport
        self.lens = lens
        self.motion = motion
        self.center = center
        self.lighting = lighting
        self.highlightX = highlightX
        self.highlightY = highlightY
        self.neutralWeights = neutralWeights
        self.voiceWeights = voiceWeights
        self.highlightShape = highlightShape
        self.saturation = saturation
        self.breathScale = breathScale
        self.flight = flight
        self.clearBlend = clearBlend
        self.tint = tint
        self.accent = accent
    }

    public static func make(
        viewportSize: CGSize,
        restingCenter: CGPoint,
        lensSize: CGSize,
        phase: Float,
        centerOffset: SIMD2<Float>,
        presentation: BlossomPresentation,
        sectors: Int,
        rings: Int
    ) -> BlossomUniforms {
        let dirs = highlightDirections
        let highlightX = SIMD4<Float>(dirs[0].x, dirs[1].x, dirs[2].x, dirs[3].x)
        let highlightY = SIMD4<Float>(dirs[0].y, dirs[1].y, dirs[2].y, dirs[3].y)
        let width = Float(max(viewportSize.width, 1.0))
        let height = Float(max(viewportSize.height, 1.0))
        let centerX = Float(restingCenter.x) + centerOffset.x
        let centerY = Float(restingCenter.y) + centerOffset.y
        return BlossomUniforms(
            viewport: SIMD4<Float>(width, height, Float(restingCenter.x), Float(restingCenter.y)),
            lens: SIMD4<Float>(
                Float(max(lensSize.width, 1.0)),
                Float(max(lensSize.height, 1.0)),
                presentation.platter,
                presentation.voice
            ),
            motion: SIMD4<Float>(phase, Float(sectors), Float(rings), presentation.density),
            center: SIMD4<Float>(centerX, centerY, presentation.micLevel, presentation.rimStrength),
            lighting: SIMD4<Float>(1.0, 1.0, presentation.neutralPulse, 1.0),
            highlightX: highlightX,
            highlightY: highlightY,
            neutralWeights: neutralWeights,
            voiceWeights: voiceWeights,
            highlightShape: SIMD4<Float>(0.30, 0.24, 0.55, presentation.speechResponse),
            saturation: presentation.saturation,
            breathScale: presentation.breathScale,
            flight: presentation.flight,
            clearBlend: presentation.clearBlend,
            tint: presentation.tint,
            accent: SIMD4<Float>(presentation.accent.x, presentation.accent.y, presentation.accent.z, 1.0)
        )
    }
}

// MARK: - Capsule Contour & Mesh Topology

/// Generates the stadium/capsule rim contour consumed by `blossomVertex`.
/// Rim points are absolute canvas points with y increasing downward, matching
/// the shader's top-left coordinate space.
public enum BlossomContour {
    /// Returns one `float4` per sector: `xy` is the physical resting rim point and
    /// `zw` is the pigment rim point (identical by default).
    public static func rimPoints(
        size: CGSize,
        center: CGPoint,
        sectors: Int,
        pigmentScale: Float = 1.0
    ) -> [SIMD4<Float>] {
        let count = max(3, sectors)
        let halfWidth = max(Float(size.width) * 0.5, 0.5)
        let halfHeight = max(Float(size.height) * 0.5, 0.5)
        let shortRadius = min(halfWidth, halfHeight)
        let swapAxes = halfHeight > halfWidth
        // Work in a horizontal-capsule frame, then transpose for tall lenses.
        let longHalf = swapAxes ? halfHeight : halfWidth
        let shortHalf = swapAxes ? halfWidth : halfHeight
        let spine = max(longHalf - shortRadius, 0.0)
        let straightLength = 2.0 * spine
        let capLength = Float.pi * shortRadius
        let perimeter = 2.0 * straightLength + 2.0 * capLength
        let cx = Float(center.x)
        let cy = Float(center.y)

        var points: [SIMD4<Float>] = []
        points.reserveCapacity(count)
        for index in 0..<count {
            var t = perimeter * Float(index) / Float(count)
            t = t.truncatingRemainder(dividingBy: perimeter)
            if t < 0 { t += perimeter }

            var x: Float
            var y: Float
            if t < straightLength {
                // Top straight edge, left to right.
                x = -spine + t
                y = -shortHalf
            } else if t < straightLength + capLength {
                // Right semicircular cap.
                let angle = -Float.pi * 0.5 + (t - straightLength) / shortRadius
                x = spine + shortRadius * cos(angle)
                y = shortRadius * sin(angle)
            } else if t < 2.0 * straightLength + capLength {
                // Bottom straight edge, right to left.
                x = spine - (t - straightLength - capLength)
                y = shortHalf
            } else {
                // Left semicircular cap.
                let angle = Float.pi * 0.5 + (t - 2.0 * straightLength - capLength) / shortRadius
                x = -spine + shortRadius * cos(angle)
                y = shortRadius * sin(angle)
            }

            if swapAxes {
                swap(&x, &y)
            }
            let pointX = cx + x
            let pointY = cy + y
            let pigmentX = cx + x * pigmentScale
            let pigmentY = cy + y * pigmentScale
            points.append(SIMD4<Float>(pointX, pointY, pigmentX, pigmentY))
        }
        return points
    }

    /// Triangle indices for the indexed mesh: a center fan for ring one plus
    /// quads between consecutive rings/sectors. No culling is used, so winding
    /// is chosen to stay consistent with increasing sector/ring order.
    public static func indices(sectors: Int, rings: Int) -> [UInt32] {
        let sectorCount = max(3, sectors)
        let ringCount = max(2, rings)
        let vertexCount = 1 + sectorCount * ringCount
        var result: [UInt32] = []
        result.reserveCapacity(sectorCount * (6 * ringCount - 3))

        @inline(__always)
        func vertex(_ sector: Int, _ ring: Int) -> UInt32 {
            let normalizedSector = ((sector % sectorCount) + sectorCount) % sectorCount
            return UInt32(1 + normalizedSector * ringCount + ring)
        }

        for sector in 0..<sectorCount {
            let next = (sector + 1) % sectorCount
            result.append(0)
            result.append(vertex(sector, 0))
            result.append(vertex(next, 0))
        }

        for ring in 0..<(ringCount - 1) {
            for sector in 0..<sectorCount {
                let next = (sector + 1) % sectorCount
                let a = vertex(sector, ring)
                let b = vertex(sector, ring + 1)
                let c = vertex(next, ring)
                let d = vertex(next, ring + 1)
                result.append(contentsOf: [a, b, c, b, d, c])
            }
        }

        assert(result.allSatisfy { $0 < UInt32(vertexCount) })
        return result
    }
}

// MARK: - Shader Loading

public enum BlossomMetalError: Error, Equatable, Sendable {
    case missingShader(String)
    case unsupportedDevice
    case pipelineCreationFailed
}

public enum BlossomMetalLibrary {
    /// Compiled shader libraries are expensive to build from source and are
    /// safe to share per device, so cache them for the lifetime of the process.
    private final class LibraryCache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [ObjectIdentifier: (device: MTLDevice, libraries: [String: MTLLibrary])] = [:]

        func library(
            device: MTLDevice,
            name: String,
            make: () throws -> MTLLibrary
        ) rethrows -> MTLLibrary {
            let key = ObjectIdentifier(device)
            if let hit = lock.withLock({ entries[key]?.libraries[name] }) {
                return hit
            }
            let built = try make()
            return lock.withLock {
                if let existing = entries[key]?.libraries[name] {
                    return existing
                }
                var entry = entries[key] ?? (device: device, libraries: [:])
                entry.libraries[name] = built
                entries[key] = entry
                return built
            }
        }
    }

    private static let cache = LibraryCache()

    public static func source(named name: String) -> String? {
        guard let url = Bundle.module.url(forResource: name, withExtension: "metal") else {
            return nil
        }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    public static func makeLibrary(device: MTLDevice, named name: String) throws -> MTLLibrary {
        guard let source = source(named: name) else {
            throw BlossomMetalError.missingShader(name)
        }
        return try cache.library(device: device, name: name) {
            try device.makeLibrary(source: source, options: nil)
        }
    }
}

// MARK: - DockMotionBlur Postprocessing

/// Offscreen 21-tap tapered shutter blur pass from `DockMotionBlur.metal`.
/// Operates on premultiplied pixels produced by the Blossom pass.
public final class DockMotionBlurPipeline {
    public let pipelineState: MTLRenderPipelineState

    public init?(device: MTLDevice, pixelFormat: MTLPixelFormat) {
        guard let library = try? BlossomMetalLibrary.makeLibrary(device: device, named: "DockMotionBlur"),
              let vertex = library.makeFunction(name: "dockFullscreen"),
              let fragment = library.makeFunction(name: "dockShutter") else {
            return nil
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "BlossomDockShutter"
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = pixelFormat
        guard let state = try? device.makeRenderPipelineState(descriptor: descriptor) else {
            return nil
        }
        self.pipelineState = state
    }

    public func encode(
        source: MTLTexture,
        shutter: SIMD2<Float>,
        encoder: MTLRenderCommandEncoder
    ) {
        encoder.setRenderPipelineState(pipelineState)
        encoder.setFragmentTexture(source, index: 0)
        var value = shutter
        encoder.setFragmentBytes(&value, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }
}

// MARK: - Blossom Metal Renderer

/// Renders the capsule liquid-glass material from `BlossomSurface.metal` into
/// an `MTKView`. Deliberately nonisolated so shader compilation and offscreen
/// snapshot rendering never block the main actor (`MTKView` calls `draw(in:)`
/// on the main thread, which a nonisolated method satisfies directly).
public final class BlossomMetalRenderer: NSObject, MTKViewDelegate {
    public static let defaultSectorCount = 96
    public static let defaultRingCount = 28
    public static let lensInset: CGFloat = 1.0

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let blossomPipeline: MTLRenderPipelineState
    private let dockPipeline: DockMotionBlurPipeline?
    private let indexBuffer: MTLBuffer
    private let indexCount: Int
    private let sectors: Int
    private let rings: Int
    private let pixelFormat: MTLPixelFormat

    private var offscreenTexture: MTLTexture?
    private var offscreenSize: CGSize = .zero

    private var targetState: BlossomVisualState = .idle
    private var targetMicLevel: Float = 0
    private var reduceMotion: Bool = false
    private var externalShutter: SIMD2<Float> = .zero

    private var currentPresentation: BlossomPresentation =
        BlossomPresentation.resolve(state: .idle, micLevel: 0, reduceMotion: false, pulse: 0.5)
    private var hasSettledFrame = false
    private var phase: Float = 0
    private var lastTimestamp: CFTimeInterval = 0
    private var smoothedSway: SIMD2<Float> = .zero
    private var previousSway: SIMD2<Float> = .zero
    private var currentShutter: SIMD2<Float> = .zero
    private var stateShutter: SIMD2<Float> = .zero

    public init?(
        device: MTLDevice? = MTLCreateSystemDefaultDevice(),
        pixelFormat: MTLPixelFormat = .bgra8Unorm,
        sectors: Int = BlossomMetalRenderer.defaultSectorCount,
        rings: Int = BlossomMetalRenderer.defaultRingCount
    ) {
        guard let device, let queue = device.makeCommandQueue() else { return nil }
        guard let library = try? BlossomMetalLibrary.makeLibrary(device: device, named: "BlossomSurface"),
              let vertex = library.makeFunction(name: "blossomVertex"),
              let fragment = library.makeFunction(name: "blossomFragment") else {
            return nil
        }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "BlossomSurface"
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = pixelFormat
        attachment.isBlendingEnabled = true
        attachment.rgbBlendOperation = .add
        attachment.alphaBlendOperation = .add
        attachment.sourceRGBBlendFactor = .one
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha

        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else {
            return nil
        }

        let safeSectors = max(3, sectors)
        let safeRings = max(2, rings)
        let indices = BlossomContour.indices(sectors: safeSectors, rings: safeRings)
        guard let indexBuffer = device.makeBuffer(
            bytes: indices,
            length: indices.count * MemoryLayout<UInt32>.stride,
            options: .storageModeShared
        ) else {
            return nil
        }

        self.device = device
        self.commandQueue = queue
        self.blossomPipeline = pipeline
        self.dockPipeline = DockMotionBlurPipeline(device: device, pixelFormat: pixelFormat)
        self.indexBuffer = indexBuffer
        self.indexCount = indices.count
        self.sectors = safeSectors
        self.rings = safeRings
        self.pixelFormat = pixelFormat
        super.init()
        assert(MemoryLayout<BlossomUniforms>.stride == BlossomUniforms.expectedStride)
    }

    public func update(
        state: BlossomVisualState,
        micLevel: Float,
        reduceMotion: Bool,
        shutter: SIMD2<Float> = .zero
    ) {
        if state != targetState {
            let expands = state == .listening || state == .acting
            stateShutter = SIMD2<Float>(expands ? 0.030 : -0.026, 0.010)
        }
        targetState = state
        targetMicLevel = min(1.0, max(0.0, micLevel))
        self.reduceMotion = reduceMotion
        externalShutter = shutter
    }

    /// Snap any in-flight smoothing so a freshly created view starts at rest.
    public func resetSmoothing() {
        hasSettledFrame = false
        lastTimestamp = 0
        phase = 0
        smoothedSway = .zero
        previousSway = .zero
        currentShutter = .zero
        stateShutter = .zero
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        offscreenSize = .zero
    }

    /// Renders one deterministic frame of the Blossom material into a BGRA8
    /// `CGImage`, without needing a window or drawable. Used for tests and
    /// visual snapshots.
    public func renderSnapshot(
        size: CGSize,
        scale: CGFloat = 2.0,
        state: BlossomVisualState,
        micLevel: Float = 0.0,
        reduceMotion: Bool = true,
        pulse: Float = 0.5,
        phase: Float = 0.0,
        shutter: SIMD2<Float> = .zero
    ) -> CGImage? {
        let pointWidth = max(2.0, size.width)
        let pointHeight = max(2.0, size.height)
        let pixelWidth = max(1, Int((pointWidth * scale).rounded()))
        let pixelHeight = max(1, Int((pointHeight * scale).rounded()))

        let textureDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: pixelWidth,
            height: pixelHeight,
            mipmapped: false
        )
        textureDescriptor.usage = [.renderTarget, .shaderRead]
        textureDescriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let texture = device.makeTexture(descriptor: textureDescriptor),
              let commandBuffer = commandQueue.makeCommandBuffer() else {
            return nil
        }

        let restingCenter = CGPoint(x: pointWidth * 0.5, y: pointHeight * 0.5)
        let lensSize = CGSize(
            width: max(2.0, pointWidth - Self.lensInset * 2.0),
            height: max(2.0, pointHeight - Self.lensInset * 2.0)
        )
        let presentation = BlossomPresentation.resolve(
            state: state,
            micLevel: micLevel,
            reduceMotion: reduceMotion,
            pulse: pulse
        )
        let rimPoints = BlossomContour.rimPoints(size: lensSize, center: restingCenter, sectors: sectors)
        let uniforms = BlossomUniforms.make(
            viewportSize: CGSize(width: pointWidth, height: pointHeight),
            restingCenter: restingCenter,
            lensSize: lensSize,
            phase: phase,
            centerOffset: .zero,
            presentation: presentation,
            sectors: sectors,
            rings: rings
        )

        let wantsShutter = simd_length(shutter) >= 0.0008
        var intermediateTexture: MTLTexture?
        if wantsShutter, let dockPipeline {
            guard let intermediate = device.makeTexture(descriptor: textureDescriptor) else { return nil }
            intermediateTexture = intermediate
            let blossomPass = MTLRenderPassDescriptor()
            blossomPass.colorAttachments[0].texture = intermediate
            blossomPass.colorAttachments[0].loadAction = .clear
            blossomPass.colorAttachments[0].storeAction = .store
            blossomPass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: blossomPass) else {
                return nil
            }
            encodeBlossom(encoder: encoder, uniforms: uniforms, rimPoints: rimPoints)
            encoder.endEncoding()

            let shutterPass = MTLRenderPassDescriptor()
            shutterPass.colorAttachments[0].texture = texture
            shutterPass.colorAttachments[0].loadAction = .clear
            shutterPass.colorAttachments[0].storeAction = .store
            shutterPass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            guard let blurEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: shutterPass) else {
                return nil
            }
            dockPipeline.encode(source: intermediate, shutter: shutter, encoder: blurEncoder)
            blurEncoder.endEncoding()
        } else {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
                return nil
            }
            encodeBlossom(encoder: encoder, uniforms: uniforms, rimPoints: rimPoints)
            encoder.endEncoding()
        }

        if texture.storageMode == .managed, let blit = commandBuffer.makeBlitCommandEncoder() {
            blit.synchronize(resource: texture)
            blit.endEncoding()
        }
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        _ = intermediateTexture

        let bytesPerRow = pixelWidth * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * pixelHeight)
        texture.getBytes(
            &bytes,
            bytesPerRow: bytesPerRow,
            from: MTLRegionMake2D(0, 0, pixelWidth, pixelHeight),
            mipmapLevel: 0
        )
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue
            | CGImageAlphaInfo.premultipliedFirst.rawValue
        return CGImage(
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    public func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        let dt: Float
        if lastTimestamp > 0 {
            dt = Float(min(max(now - lastTimestamp, 1.0 / 240.0), 1.0 / 20.0))
        } else {
            dt = 1.0 / 60.0
        }
        lastTimestamp = now

        let pulse: Float = reduceMotion ? 0.65 : Float(0.5 + 0.5 * sin(now * 2.6))
        var desired = BlossomPresentation.resolve(
            state: targetState,
            micLevel: targetMicLevel,
            reduceMotion: reduceMotion,
            pulse: pulse
        )
        desired.shutter = externalShutter

        if !hasSettledFrame {
            currentPresentation = desired
            hasSettledFrame = true
        } else {
            let alpha = 1.0 - exp(-dt * 8.0)
            currentPresentation = Self.blend(from: currentPresentation, to: desired, alpha: alpha)
        }

        let phaseVelocity: Float = reduceMotion ? 0.0 : (0.65 + 2.7 * currentPresentation.voice + 2.3 * currentPresentation.micLevel)
        phase += dt * phaseVelocity
        if phase > 6_000 { phase = phase.truncatingRemainder(dividingBy: 2.0 * .pi) }

        let swayMagnitude = reduceMotion ? 0.0 : 0.45 * currentPresentation.micLevel
        let desiredSway = SIMD2<Float>(sin(phase * 0.9), cos(phase * 0.7)) * swayMagnitude
        smoothedSway += (desiredSway - smoothedSway) * (1.0 - exp(-dt * 10.0))

        let viewSize = view.bounds.size
        let restingCenter = CGPoint(x: viewSize.width * 0.5, y: viewSize.height * 0.5)
        let lensSize = CGSize(
            width: max(2.0, viewSize.width - Self.lensInset * 2.0),
            height: max(2.0, viewSize.height - Self.lensInset * 2.0)
        )
        guard viewSize.width > 1.0, viewSize.height > 1.0 else { return }

        // Track glass sway as a tiny shutter vector so the DockMotionBlur pass
        // softly smears edges while the surface moves.
        let width = max(Float(viewSize.width), 1.0)
        let height = max(Float(viewSize.height), 1.0)
        let swayVelocity = SIMD2<Float>(
            (smoothedSway.x - previousSway.x) / width,
            (smoothedSway.y - previousSway.y) / height
        ) * 1.4
        previousSway = smoothedSway
        if reduceMotion {
            stateShutter = .zero
        } else {
            stateShutter *= exp(-dt * 11.0)
            if simd_length(stateShutter) < 0.0004 { stateShutter = .zero }
        }
        let combinedShutter = SIMD2<Float>(
            min(0.06, max(-0.06, externalShutter.x + swayVelocity.x + stateShutter.x)),
            min(0.06, max(-0.06, externalShutter.y + swayVelocity.y + stateShutter.y))
        )
        currentShutter += (combinedShutter - currentShutter) * (1.0 - exp(-dt * 14.0))
        if simd_length(currentShutter) < 0.0008 { currentShutter = .zero }

        guard let passDescriptor = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let commandBuffer = commandQueue.makeCommandBuffer() else {
            return
        }

        let rimPoints = BlossomContour.rimPoints(size: lensSize, center: restingCenter, sectors: sectors)
        let uniforms = BlossomUniforms.make(
            viewportSize: viewSize,
            restingCenter: restingCenter,
            lensSize: lensSize,
            phase: phase,
            centerOffset: smoothedSway,
            presentation: currentPresentation,
            sectors: sectors,
            rings: rings
        )

        let wantsBlur = simd_length(currentShutter) >= 0.0008
        let blurTexture: MTLTexture? = wantsBlur ? offscreenTexture(for: view.drawableSize) : nil

        if let dockPipeline, let blurTexture {
            renderOffscreen(
                texture: blurTexture,
                commandBuffer: commandBuffer,
                uniforms: uniforms,
                rimPoints: rimPoints
            )
            passDescriptor.colorAttachments[0].loadAction = .clear
            passDescriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: passDescriptor) else {
                return
            }
            dockPipeline.encode(source: blurTexture, shutter: currentShutter, encoder: encoder)
            encoder.endEncoding()
        } else {
            passDescriptor.colorAttachments[0].loadAction = .clear
            passDescriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: passDescriptor) else {
                return
            }
            encodeBlossom(encoder: encoder, uniforms: uniforms, rimPoints: rimPoints)
            encoder.endEncoding()
        }

        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    private func renderOffscreen(
        texture: MTLTexture,
        commandBuffer: MTLCommandBuffer,
        uniforms: BlossomUniforms,
        rimPoints: [SIMD4<Float>]
    ) {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = texture
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].storeAction = .store
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encodeBlossom(encoder: encoder, uniforms: uniforms, rimPoints: rimPoints)
        encoder.endEncoding()
    }

    private func encodeBlossom(
        encoder: MTLRenderCommandEncoder,
        uniforms: BlossomUniforms,
        rimPoints: [SIMD4<Float>]
    ) {
        encoder.setRenderPipelineState(blossomPipeline)
        var uniformsCopy = uniforms
        let uniformLength = MemoryLayout<BlossomUniforms>.stride
        encoder.setVertexBytes(&uniformsCopy, length: uniformLength, index: 1)
        encoder.setFragmentBytes(&uniformsCopy, length: uniformLength, index: 1)
        var rimCopy = rimPoints
        encoder.setVertexBytes(
            &rimCopy,
            length: rimCopy.count * MemoryLayout<SIMD4<Float>>.stride,
            index: 0
        )
        encoder.drawIndexedPrimitives(
            type: .triangle,
            indexCount: indexCount,
            indexType: .uint32,
            indexBuffer: indexBuffer,
            indexBufferOffset: 0
        )
    }

    private func offscreenTexture(for size: CGSize) -> MTLTexture? {
        let width = max(1, Int(size.width.rounded()))
        let height = max(1, Int(size.height.rounded()))
        if let offscreenTexture,
           offscreenSize.width == size.width,
           offscreenSize.height == size.height {
            return offscreenTexture
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        offscreenTexture = texture
        offscreenSize = size
        return texture
    }

    private static func blend(
        from a: BlossomPresentation,
        to b: BlossomPresentation,
        alpha: Float
    ) -> BlossomPresentation {
        let t = min(1.0, max(0.0, alpha))
        func mix(_ x: Float, _ y: Float) -> Float { x + (y - x) * t }
        return BlossomPresentation(
            accent: a.accent + (b.accent - a.accent) * t,
            voice: mix(a.voice, b.voice),
            platter: mix(a.platter, b.platter),
            micLevel: mix(a.micLevel, b.micLevel),
            density: mix(a.density, b.density),
            saturation: mix(a.saturation, b.saturation),
            breathScale: mix(a.breathScale, b.breathScale),
            neutralPulse: mix(a.neutralPulse, b.neutralPulse),
            rimStrength: mix(a.rimStrength, b.rimStrength),
            speechResponse: mix(a.speechResponse, b.speechResponse),
            flight: mix(a.flight, b.flight),
            clearBlend: mix(a.clearBlend, b.clearBlend),
            tint: a.tint + (b.tint - a.tint) * t,
            shutter: a.shutter + (b.shutter - a.shutter) * t
        )
    }
}
