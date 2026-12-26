import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
import ZeusCore
@testable import ZeusDesktop

@Suite("Only what Zeus opened counts as its own")
struct WindowOwnershipTests {
    private func window(_ number: UInt32, _ title: String) -> WindowContextSnapshot {
        WindowContextSnapshot(windowTitle: title, windowNumber: number)
    }

    /// Which of the windows seen after an action from the inbox are taken for its result.
    private func shown(_ windows: [WindowContextSnapshot], takeoverEpoch: UInt64 = 0, mayOpenWindow: Bool = true) -> [Bool] {
        var result = AwaitedResult(before: window(1, "Inbox"), takeoverEpoch: 0, mayOpenWindow: mayOpenWindow)
        return windows.map { result.isShown(in: $0, takeoverEpoch: takeoverEpoch) }
    }

    @Test func theFirstChangeAfterAnActionIsItsResult() {
        let seen = shown([window(1, "Inbox"), window(2, "Loading"), window(2, "Example"), window(3, "The person's page")])
        #expect(seen == [true, true, true, false])
    }

    @Test func aPageInTheSameWindowIsTheResultToo() {
        #expect(shown([window(1, "Example"), window(2, "The person's page")]) == [true, false])
    }

    @Test func typingInABrowserOpensNoWindow() {
        #expect(shown([window(2, "The person's page"), window(1, "Example")], mayOpenWindow: false) == [false, true])
        let chrome = "com.google.Chrome"
        #expect(!AwaitedResult.mayOpenWindow(.typeText(text: "example.com", submit: true), in: chrome))
        #expect(!AwaitedResult.mayOpenWindow(.hotkey(keys: ["cmd", "t"]), in: chrome))
        #expect(AwaitedResult.mayOpenWindow(.hotkey(keys: ["cmd", "n"]), in: chrome))
        #expect(AwaitedResult.mayOpenWindow(.typeText(text: "x", submit: true), in: "com.apple.finder"))
    }

    @Test func nothingIsClaimedOnceThePersonTookOver() {
        #expect(shown([window(2, "Example")], takeoverEpoch: 1) == [false])
        #expect(shown([window(0, "Unknown window")]) == [false])
    }

    @Test func theSameTitleIsNotTheSameWindow() {
        var worked = WorkedWindows()
        worked.note(window(5, "Untitled"))
        #expect(worked.contains(DesktopWindowSnapshot(windowNumber: 5, ownerPID: 7, title: "Untitled", bundleID: "app")))
        #expect(!worked.contains(DesktopWindowSnapshot(windowNumber: 6, ownerPID: 7, title: "Untitled", bundleID: "app")))
        #expect(worked.contains(DesktopBrowserTabSnapshot(windowNumber: 5, ownerPID: 7, bundleID: "app", index: 0, title: "Untitled")))
        #expect(!worked.contains(DesktopBrowserTabSnapshot(windowNumber: 6, ownerPID: 7, bundleID: "app", index: 0, title: "Untitled")))
    }
}

@Suite("A browser shares its page only while a session needs it")
struct PageSharingTests {
    private final class Browser: Sendable {
        let shares = Mutex(false)
        let isStubborn = Mutex(false)
        var sharing: PageSharing {
            PageSharing(isShared: { _ in self.shares.withLock { $0 } }, share: { _, isOn in
                if isOn || !self.isStubborn.withLock({ $0 }) { self.shares.withLock { $0 = isOn } }
            })
        }
        var isShared: Bool { shares.withLock { $0 } }
    }

    @Test func theLastSessionEndsIt() {
        let browser = Browser()
        let sharing = browser.sharing
        sharing.wake(7)
        #expect(!browser.isShared, "Nobody would end it")
        sharing.begin()
        sharing.begin()
        sharing.wake(7)
        sharing.end()
        #expect(browser.isShared)
        sharing.end()
        #expect(!browser.isShared)
    }

    @Test func aBrowserThatDidNotStopIsAskedAgain() {
        let browser = Browser()
        let sharing = browser.sharing
        browser.isStubborn.withLock { $0 = true }
        sharing.begin()
        sharing.wake(7)
        sharing.end()
        #expect(browser.isShared)
        browser.isStubborn.withLock { $0 = false }
        sharing.begin()
        sharing.end()
        #expect(!browser.isShared)
    }

    @Test func whatThePersonSwitchedOnStaysOn() {
        let browser = Browser()
        browser.shares.withLock { $0 = true }
        let sharing = browser.sharing
        sharing.begin()
        sharing.wake(7)
        sharing.end()
        #expect(browser.isShared)
    }

    @Test func sessionsThatOverlapLeaveNothingOn() async {
        let browser = Browser()
        let sharing = browser.sharing
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<200 {
                group.addTask {
                    sharing.begin()
                    sharing.wake(7)
                    sharing.end()
                }
            }
        }
        #expect(!browser.isShared)
    }
}
