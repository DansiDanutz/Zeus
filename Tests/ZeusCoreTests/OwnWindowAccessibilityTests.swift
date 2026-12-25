import CoreGraphics
import Foundation
import Testing
@testable import ZeusDesktop

/// macOS serves accessibility calls about our own windows on the calling thread. Off the main thread
/// AppKit throws, and the exception leaves SwiftUI's render lock held, which freezes Zeus for good.
@Suite("Accessibility of Zeus's own windows")
struct OwnWindowAccessibilityTests {
    private static let own: Int32 = 42

    private static func row(pid: Int32, number: Int, _ rect: CGRect) -> [String: Any] {
        [
            kCGWindowOwnerPID as String: NSNumber(value: pid),
            kCGWindowNumber as String: NSNumber(value: number),
            kCGWindowBounds as String: rect.dictionaryRepresentation as NSDictionary as! [String: Any],
        ]
    }

    private static let bar = CGRect(x: 100, y: 20, width: 400, height: 60)
    private static let screen = CGRect(x: 0, y: 0, width: 2560, height: 1080)
    private static let canvas = 900

    @Test("Finds a Zeus window under the point")
    func coversOwnWindow() {
        let rows = [Self.row(pid: Self.own, number: 3, Self.bar)]
        #expect(covers(CGPoint(x: 200, y: 40), rows))
        #expect(!covers(CGPoint(x: 900, y: 500), rows))
    }

    @Test("Ignores other apps and Zeus's click-through drawing layer")
    func ignoresOthersAndCanvas() {
        let rows = [
            Self.row(pid: Self.own, number: Self.canvas, Self.screen),
            Self.row(pid: 7, number: 5, Self.screen),
        ]
        #expect(!covers(CGPoint(x: 200, y: 40), rows))
    }

    @Test("A full-screen window the person can click counts, such as gaze calibration")
    func coversFullScreenPanel() {
        #expect(covers(CGPoint(x: 900, y: 500), [Self.row(pid: Self.own, number: 12, Self.screen)]))
    }

    private func covers(_ point: CGPoint, _ rows: [[String: Any]]) -> Bool {
        OwnWindowAccessibility.covers(point, rows: rows, ownPID: Self.own, clickThrough: Self.canvas)
    }

    @Test("Lookups that can land on a Zeus window run on the main thread, others stay where they are")
    func hopsToMainOnlyForOwnWindow() async {
        let threads = await Task.detached {
            (
                OwnWindowAccessibility.serve(isOwnWindow: true) { Thread.isMainThread },
                OwnWindowAccessibility.serve(isOwnWindow: false) { Thread.isMainThread }
            )
        }.value
        #expect(threads.0)
        #expect(!threads.1)
    }

    @Test("Zeus never inspects its own process")
    func doesNotInspectItself() {
        #expect(!AccessibilityInspector.canInspect(pid: ProcessInfo.processInfo.processIdentifier, isTrusted: true))
        #expect(AccessibilityInspector.canInspect(pid: 1, isTrusted: true))
        #expect(!AccessibilityInspector.canInspect(pid: 1, isTrusted: false))
        #expect(!AccessibilityInspector.canInspect(pid: 0, isTrusted: true))
    }
}
