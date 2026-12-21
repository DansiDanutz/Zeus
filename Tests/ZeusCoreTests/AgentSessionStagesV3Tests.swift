import CoreGraphics
import Foundation
import Testing
import ZeusCore
import ZeusDesktop
@testable import ZeusBrain

/// Capturer stub that answers only the two diff probes the settle stage reads.
private struct DiffProbeCapturer: ScreenCapturing {
    var lumaDiff: (delta: Double, changedTileFraction: Double)?
    var epochDiff: (delta: Double, changedTileFraction: Double)?

    func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame {
        throw CancellationError()
    }

    func latestNormalizedDifference(fromEpoch baselineEpoch: UInt64) async -> (delta: Double, changedTileFraction: Double)? {
        epochDiff
    }

    func latestNormalizedDifference(fromLuma baselineLuma: [UInt8], afterEpoch: UInt64) async -> (delta: Double, changedTileFraction: Double)? {
        lumaDiff
    }
}

private let painted = (delta: 0.05, changedTileFraction: 0.5)
private let unchanged = (delta: 0.0, changedTileFraction: 0.0)
private let baseline: (luma: [UInt8], epoch: UInt64) = (Array(repeating: 0, count: 256), 7)

private func frame(width: Int = 1280, height: Int = 800) -> CapturedFrame {
    CapturedFrame(
        geometry: DisplayGeometry(logicalWidth: Double(width), logicalHeight: Double(height), imageWidth: width, imageHeight: height),
        imageData: Data(),
        mimeType: "image/jpeg",
        cgImage: nil,
        thumbnail16x16: []
    )
}

@Suite("AgentSession extracted stage helpers")
struct AgentSessionStagesV3Tests {
    @Test("Full-screen or oversized zoom crops are degenerate", arguments: [
        Box2D(ymin: 0, xmin: 0, ymax: 1000, xmax: 1000, unit: .grid1000),
        Box2D(ymin: 100, xmin: 100, ymax: 900, xmax: 900, unit: .grid1000),
        Box2D(ymin: 0, xmin: 0, ymax: 1, xmax: 1, unit: .unit01),
        Box2D(ymin: 0, xmin: 0, ymax: 800, xmax: 1280, unit: .pixels),
        Box2D(ymin: 0, xmin: 0, ymax: 800, xmax: 1280, unit: .auto),
    ])
    func oversizedZoomRejected(box: Box2D) {
        #expect(AgentSession.isDegenerateFullScreenZoom(box: box, frame: frame()))
    }

    @Test("Focused crops, including one-axis-wide strips, are allowed", arguments: [
        Box2D(ymin: 100, xmin: 100, ymax: 400, xmax: 400, unit: .grid1000),
        Box2D(ymin: 0, xmin: 0, ymax: 100, xmax: 1000, unit: .grid1000),
        Box2D(ymin: 0.1, xmin: 0.1, ymax: 0.5, xmax: 0.5, unit: .unit01),
        Box2D(ymin: 50, xmin: 50, ymax: 300, xmax: 500, unit: .pixels),
        Box2D(ymin: 100, xmin: 100, ymax: 400, xmax: 400, unit: .auto),
    ])
    func focusedZoomAllowed(box: Box2D) {
        #expect(!AgentSession.isDegenerateFullScreenZoom(box: box, frame: frame()))
    }

    @Test("Text entry and risky hotkeys need live window context on the fast path", arguments: [
        DesktopAction.typeText(text: "hello", submit: false),
        DesktopAction.paste(text: "hello"),
        DesktopAction.hotkey(keys: ["cmd", "delete"]),
        DesktopAction.hotkey(keys: ["Command", "Backspace"]),
    ])
    func requiresLiveContext(action: DesktopAction) {
        #expect(AgentSession.requiresLiveWindowContextOnFastPath(action))
    }

    @Test("Benign actions skip the live window probe", arguments: [
        DesktopAction.hotkey(keys: ["cmd", "c"]),
        DesktopAction.click(target: .elementID(1), button: .left, clicks: 1),
        DesktopAction.wait(seconds: 1),
    ])
    func skipsLiveContext(action: DesktopAction) {
        #expect(!AgentSession.requiresLiveWindowContextOnFastPath(action))
    }

    @Test("Warm app that already painted settles quickly")
    func warmPainted() async {
        let wait = await AgentSession.openAppSettleMaxWaitMs(
            preActionBaseline: baseline, preActionCGImage: nil, turnBaselineEpoch: 7,
            capturer: DiffProbeCapturer(lumaDiff: painted)
        )
        #expect(wait == 120)
    }

    @Test("Cold launch with an unchanged screen keeps the long wait")
    func coldUnchanged() async {
        // An unchanged screen wins over a frontmost switch: the window has not drawn yet.
        let wait = await AgentSession.openAppSettleMaxWaitMs(
            preActionBaseline: baseline, preActionCGImage: nil, turnBaselineEpoch: 7,
            preFrontmostBundleID: "com.apple.finder", postFrontmostBundleID: "com.apple.Safari",
            capturer: DiffProbeCapturer(lumaDiff: unchanged)
        )
        #expect(wait == 1200)
    }

    @Test("Evicted ring-buffer baseline still compares against the preserved fingerprint")
    func evictedRingBuffer() async {
        let wait = await AgentSession.openAppSettleMaxWaitMs(
            preActionBaseline: baseline, preActionCGImage: nil, turnBaselineEpoch: 7,
            capturer: DiffProbeCapturer(lumaDiff: painted, epochDiff: nil)
        )
        #expect(wait == 120)
    }

    @Test("AX-first zero-capture falls back to the frontmost switch", arguments: [
        ("com.apple.Safari", 120),
        ("com.apple.finder", 1200),
        ("", 1200),
    ])
    func zeroCaptureFallback(postBundleID: String, expected: Int) async {
        let wait = await AgentSession.openAppSettleMaxWaitMs(
            preActionCGImage: nil, turnBaselineEpoch: 0,
            preFrontmostBundleID: "com.apple.finder", postFrontmostBundleID: postBundleID,
            capturer: DiffProbeCapturer()
        )
        #expect(wait == expected)
    }
}
