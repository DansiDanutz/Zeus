import CoreGraphics
import Foundation
import Testing
import ZeusCore
import ZeusDesktop

struct WindowIdentityV3Tests {
    @Test func legacySnapshot() throws {
        let data = Data(#"{"frontmostBundleID":"com.apple.Safari","windowTitle":"Draft"}"#.utf8)
        let snapshot = try JSONDecoder().decode(WindowContextSnapshot.self, from: data)
        #expect(snapshot.frontmostPID == 0)
        #expect(snapshot.windowNumber == 0)
        #expect(snapshot.windowTitle == "Draft")
    }

    private func context(_ title: String = "Draft", pid: Int32 = 12, number: UInt32 = 34) -> WindowContextSnapshot {
        WindowContextSnapshot(frontmostBundleID: "com.apple.Safari", windowTitle: title,
                              focusedRole: "AXTextField", focusedElementLabel: "Editor",
                              frontmostPID: pid, windowNumber: number)
    }

    private func stable(_ expected: WindowContextSnapshot, _ current: WindowContextSnapshot) -> Bool {
        SafetyGate.targetIsStable(action: .typeText(text: "hello", submit: false), expected: expected, current: current)
    }

    @Test func rejectsProcessAndWindowChanges() {
        #expect(!stable(context(), context(pid: 13)))
        #expect(!stable(context(), context(number: 35)))
    }

    @Test func titleChecksRemainActive() {
        #expect(stable(context(), context("Draft — Edited")))
        #expect(!stable(context("Google Docs"), context("Bank Wire")))
        #expect(stable(context(), context(pid: 0, number: 0)))
        #expect(!stable(context("Google Docs", number: 0), context("Bank Wire")))
    }

    @Test func matchesNormalWindowsInFrontToBackOrder() {
        func bounds(_ x: CGFloat) -> CGRect { CGRect(x: x, y: 0, width: 800, height: 600) }
        func row(_ number: UInt32, _ title: String, _ x: CGFloat, pid: Int32 = 12, layer: Int = 0) -> [String: Any] {
            [kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer,
             kCGWindowNumber as String: number, kCGWindowName as String: title,
             kCGWindowBounds as String: bounds(x).dictionaryRepresentation]
        }
        let rows = [row(1, "Draft", 100, pid: 13), row(2, "Draft", 100, layer: 1),
                    row(3, "Other", 100), row(4, "Draft", 400), row(5, "Draft", 105)]
        func resolve(_ title: String, _ frame: CGRect? = nil, pid: Int32 = 12) -> UInt32 {
            AccessibilityInspector.resolveWindowNumber(ownerPID: pid, windowTitle: title,
                                                       windowBounds: frame, windowInfoList: rows)
        }
        #expect(resolve("Draft") == 4)
        #expect(resolve("Draft", bounds(100)) == 5)
        #expect(resolve("", bounds(390)) == 4)
        #expect(resolve("") == 3)
        #expect(resolve("Draft", pid: 99) == 0)
    }
}
