import AppKit
import Foundation
import simd
import SwiftUI
import ZeusCore
import ZeusDesktop

@MainActor
public final class GazeCalibrationModel: ObservableObject {
    public static let dotPositions: [SIMD2<Double>] = [
        SIMD2(0.15, 0.15), SIMD2(0.50, 0.15), SIMD2(0.85, 0.15),
        SIMD2(0.15, 0.50), SIMD2(0.50, 0.50), SIMD2(0.85, 0.50),
        SIMD2(0.15, 0.85), SIMD2(0.50, 0.85), SIMD2(0.85, 0.85),
    ]

    public static let samplesPerDot = 3

    @Published public var currentDotIndex: Int = 0
    @Published public var samplesForCurrentDot: Int = 0
    @Published public var statusText: String = "Look at the gold dot and click it (or press Space)"
    @Published public var isComplete: Bool = false

    private var collectedSamples: [GazeFit.Sample] = []

    public init() {}

    public var currentDot: SIMD2<Double> {
        let clamped = min(max(0, currentDotIndex), Self.dotPositions.count - 1)
        return Self.dotPositions[clamped]
    }

    public var progressFraction: Double {
        let total = Double(Self.dotPositions.count * Self.samplesPerDot)
        let done = Double(currentDotIndex * Self.samplesPerDot + samplesForCurrentDot)
        return min(1.0, max(0.0, done / max(1.0, total)))
    }

    /// Records one feature vector for the active dot. Returns `true` when all 9 dots complete.
    @discardableResult
    public func recordSample(_ features: [Double]) -> Bool {
        guard !isComplete else { return true }
        let dot = currentDot
        collectedSamples.append(GazeFit.Sample(dot: currentDotIndex, normalizedPoint: dot, features: features))
        samplesForCurrentDot += 1
        if samplesForCurrentDot >= Self.samplesPerDot {
            currentDotIndex += 1
            samplesForCurrentDot = 0
            if currentDotIndex >= Self.dotPositions.count {
                isComplete = true
                statusText = "Calibration complete"
                return true
            }
            statusText = "Dot \(currentDotIndex + 1) of \(Self.dotPositions.count) — look here and click or press Space"
        } else {
            statusText = "Hold gaze (\(samplesForCurrentDot)/\(Self.samplesPerDot)) — click or press Space again"
        }
        return false
    }

    public func finalize(aspectRatio: Double, displayID: UInt32) -> GazeFit? {
        GazeTracker.shared.saveCalibration(
            dots: collectedSamples,
            aspectRatio: aspectRatio,
            displayID: displayID
        )
    }

    public func reset() {
        currentDotIndex = 0
        samplesForCurrentDot = 0
        collectedSamples.removeAll()
        isComplete = false
        statusText = "Look at the gold dot and click it (or press Space)"
    }
}

private struct GazeCalibrationView: View {
    @ObservedObject var model: GazeCalibrationModel
    let onCaptureSample: () -> Void
    let onCancel: () -> Void

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let target = model.currentDot

            ZStack {
                Color.black.opacity(0.84)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onCaptureSample()
                    }

                VStack(spacing: 10) {
                    Text("Zeus 9-Dot Eye-Tracking Calibration")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(Color.white)
                    Text(model.statusText)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.85))
                    ProgressView(value: model.progressFraction)
                        .frame(width: 280)
                        .tint(ZeusTheme.electricGold)
                    Button("Cancel (Esc)", action: onCancel)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .padding(.top, 4)
                }

                // Target dot positioned in normalized screen coordinates.
                if !model.isComplete {
                    ZStack {
                        Circle()
                            .stroke(ZeusTheme.electricGold.opacity(0.45), lineWidth: 2.5)
                            .frame(width: 48, height: 48)
                        Circle()
                            .fill(ZeusTheme.electricGold)
                            .frame(width: 18, height: 18)
                        Circle()
                            .fill(Color.black)
                            .frame(width: 5, height: 5)
                    }
                    .position(x: w * target.x, y: h * target.y)
                    .onTapGesture {
                        onCaptureSample()
                    }
                }
            }
        }
    }
}

@MainActor
public final class GazeCalibrationWindowController {
    private let model = GazeCalibrationModel()
    private let onComplete: (String) -> Void
    private var panel: NSPanel?
    private var keyMonitor: Any?

    public init(onComplete: @escaping (String) -> Void) {
        self.onComplete = onComplete
    }

    public func show() {
        model.reset()
        let screen = NSScreen.main ?? NSScreen.screens.first
        let frame = screen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let displayGeo = DisplayManager.primaryDisplay()

        let win = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        win.level = .screenSaver
        win.backgroundColor = .clear
        win.isOpaque = false
        win.hasShadow = false
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let root = GazeCalibrationView(
            model: model,
            onCaptureSample: { [weak self] in
                self?.captureSample(displayGeo: displayGeo)
            },
            onCancel: { [weak self] in
                self?.dismiss(summary: GazeTracker.shared.calibrationSummary)
            }
        )
        win.contentView = NSHostingView(rootView: root)
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        panel = win

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 { // Escape
                self.dismiss(summary: GazeTracker.shared.calibrationSummary)
                return nil
            }
            if event.keyCode == 49 { // Space
                self.captureSample(displayGeo: displayGeo)
                return nil
            }
            return event
        }
    }

    private func captureSample(displayGeo: DisplayGeometry) {
        guard let features = GazeTracker.shared.captureCurrentFeatureVector(maxAge: 0.8) else {
            model.statusText = "No face/pupil sample yet — center your face in view and retry"
            return
        }
        let finished = model.recordSample(features)
        if finished {
            let aspect = displayGeo.logicalWidth / max(1.0, displayGeo.logicalHeight)
            _ = model.finalize(aspectRatio: aspect, displayID: displayGeo.displayID)
            dismiss(summary: GazeTracker.shared.calibrationSummary)
        }
    }

    private func dismiss(summary: String) {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        panel?.orderOut(nil)
        panel = nil
        onComplete(summary)
    }
}
