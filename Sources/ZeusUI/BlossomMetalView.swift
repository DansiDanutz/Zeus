import AppKit
import MetalKit
import SwiftUI
import simd

/// Transparent `MTKView` host for the Blossom liquid-glass material.
public final class BlossomMTKView: MTKView {
    private nonisolated(unsafe) var occlusionObserver: NSObjectProtocol?
    private var contentIsActive = false
    private var freezeForReduceMotion = false

    public override var isOpaque: Bool { false }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        configureTransparentLayer()
        if let occlusionObserver {
            NotificationCenter.default.removeObserver(occlusionObserver)
            self.occlusionObserver = nil
        }
        if let window {
            occlusionObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.applyRenderPolicy()
                }
            }
        }
        applyRenderPolicy()
    }

    deinit {
        if let occlusionObserver {
            NotificationCenter.default.removeObserver(occlusionObserver)
        }
    }

    func setRenderInputs(active: Bool, reduceMotion: Bool) {
        contentIsActive = active
        freezeForReduceMotion = reduceMotion
        applyRenderPolicy()
        if reduceMotion {
            // Paused + enableSetNeedsDisplay: render exactly one frame for the update.
            setNeedsDisplay(bounds)
        }
    }

    private func applyRenderPolicy() {
        guard delegate != nil else {
            isPaused = true
            return
        }
        if freezeForReduceMotion {
            enableSetNeedsDisplay = true
            isPaused = true
            return
        }
        if let window, !window.occlusionState.contains(.visible) {
            isPaused = true
            return
        }
        enableSetNeedsDisplay = false
        preferredFramesPerSecond = contentIsActive ? 60 : 12
        isPaused = false
    }

    func configureTransparentLayer() {
        layer?.isOpaque = false
        layer?.backgroundColor = NSColor.clear.cgColor
        guard let metalLayer = layer as? CAMetalLayer else { return }
        metalLayer.isOpaque = false
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
    }
}

/// Pure render-cadence policy so the Metal surface idles at ~12 fps instead of
/// burning 60 fps while the pill is resting, and freezes completely for Reduce Motion.
public enum BlossomRenderPolicy {
    public static func framesPerSecond(
        state: BlossomVisualState,
        micLevel: Float,
        shutter: SIMD2<Float>
    ) -> Int {
        let active = state != .idle
            || micLevel > 0.02
            || abs(shutter.x) > 0.01
            || abs(shutter.y) > 0.01
        return active ? 60 : 12
    }

    public static func isPaused(reduceMotion: Bool, windowVisible: Bool) -> Bool {
        reduceMotion || !windowVisible
    }
}

/// SwiftUI bridge for `BlossomMetalRenderer`. Renders the Skydive Blossom
/// capsule glass into a transparent, hit-test-disabled Metal view.
public struct BlossomMetalSurface: NSViewRepresentable {
    public var state: BlossomVisualState
    public var micLevel: Float
    public var reduceMotion: Bool
    public var shutter: SIMD2<Float>

    public init(
        state: BlossomVisualState,
        micLevel: Float,
        reduceMotion: Bool,
        shutter: SIMD2<Float> = .zero
    ) {
        self.state = state
        self.micLevel = micLevel
        self.reduceMotion = reduceMotion
        self.shutter = shutter
    }

    @MainActor
    public final class Coordinator {
        var renderer: BlossomMetalRenderer?
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    public func makeNSView(context: Context) -> BlossomMTKView {
        let device = MTLCreateSystemDefaultDevice()
        let view = BlossomMTKView(frame: .zero, device: device)
        view.wantsLayer = true
        view.configureTransparentLayer()
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.framebufferOnly = true
        view.autoResizeDrawable = true
        view.enableSetNeedsDisplay = false
        view.preferredFramesPerSecond = 60
        view.presentsWithTransaction = false

        if let device, let renderer = BlossomMetalRenderer(device: device, pixelFormat: view.colorPixelFormat) {
            renderer.update(
                state: state,
                micLevel: micLevel,
                reduceMotion: reduceMotion,
                shutter: shutter
            )
            view.delegate = renderer
            context.coordinator.renderer = renderer
            view.isPaused = false
            view.setRenderInputs(
                active: BlossomRenderPolicy.framesPerSecond(state: state, micLevel: micLevel, shutter: shutter) == 60,
                reduceMotion: reduceMotion
            )
        } else {
            view.isPaused = true
        }
        return view
    }

    public func updateNSView(_ nsView: BlossomMTKView, context: Context) {
        nsView.configureTransparentLayer()
        context.coordinator.renderer?.update(
            state: state,
            micLevel: micLevel,
            reduceMotion: reduceMotion,
            shutter: shutter
        )
        nsView.setRenderInputs(
            active: BlossomRenderPolicy.framesPerSecond(state: state, micLevel: micLevel, shutter: shutter) == 60,
            reduceMotion: reduceMotion
        )
    }

    public static func dismantleNSView(_ nsView: BlossomMTKView, coordinator: Coordinator) {
        nsView.delegate = nil
        nsView.isPaused = true
        coordinator.renderer = nil
    }
}
