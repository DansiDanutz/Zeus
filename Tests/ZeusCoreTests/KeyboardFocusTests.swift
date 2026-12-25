import Foundation
import os
import Testing
@testable import ZeusDesktop

@Suite("Keyboard focus")
struct KeyboardFocusTests {
    private static let zeus: Int32 = 1
    private static let editor: Int32 = 42

    /// `active` lists who is active on each look; the last entry repeats.
    private func check(pid: Int32, active: [Int32], beneath: Int32?) async -> (reached: Bool, activated: [Int32]) {
        let looks = OSAllocatedUnfairLock(initialState: 0)
        let activated = OSAllocatedUnfairLock(initialState: [Int32]())
        let reached = await KeyboardFocus.ensureKeysReach(pid: pid, desktop: .init(
            ownPID: Self.zeus,
            activePID: { active[min(looks.withLock { $0 += 1; return $0 }, active.count) - 1] },
            pidBeneathZeus: { beneath },
            activate: { pid in
                activated.withLock { $0 += [pid] }
                return true
            }
        ))
        return (reached, activated.withLock { $0 })
    }

    @Test("Another active app is left alone")
    func otherAppActive() async {
        let result = await check(pid: Self.editor, active: [Self.editor], beneath: nil)
        #expect(result.reached && result.activated.isEmpty)
    }

    @Test("A different active app is not mistaken for the target")
    func unexpectedAppActive() async {
        let result = await check(pid: Self.editor, active: [77], beneath: nil)
        #expect(!result.reached && result.activated.isEmpty)
        #expect(await check(pid: 0, active: [77], beneath: nil).reached)
    }

    @Test("The target gets focus back even if activation is slow")
    func slowActivation() async {
        let result = await check(pid: Self.editor, active: [Self.zeus, Self.zeus, Self.zeus, Self.editor], beneath: nil)
        #expect(result.reached && result.activated == [Self.editor])
    }

    @Test("An unknown target is resolved to the app beneath Zeus", arguments: [Int32(0), zeus])
    func unknownTarget(pid: Int32) async {
        let result = await check(pid: pid, active: [Self.zeus, Self.editor], beneath: Self.editor)
        #expect(result.reached && result.activated == [Self.editor])
    }

    @Test("Keys are refused when no other app can take them", arguments: [nil, zeus])
    func nothingBeneath(beneath: Int32?) async {
        let result = await check(pid: 0, active: [Self.zeus], beneath: beneath)
        #expect(!result.reached && result.activated.isEmpty)
    }

    @Test("Keys are refused when Zeus keeps focus or a different app takes it", arguments: [zeus, Int32(77)])
    func wrongAppActive(active: Int32) async {
        #expect(await !check(pid: Self.editor, active: [Self.zeus, active], beneath: nil).reached)
    }
}
