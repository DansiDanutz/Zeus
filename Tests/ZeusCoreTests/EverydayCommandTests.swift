import Foundation
import Testing
@testable import ZeusBrain
import ZeusCore
import ZeusDesktop

@Suite("Everyday commands run at once, without an AI")
struct EverydayCommandTests {
    private func match(_ goal: String, _ mode: InteractionMode = .act) -> DesktopAction? {
        FastCommandRouter.match(goal: goal, interactionMode: mode, appExists: { ["Calculator", "Safari", "Google Chrome", "Music"].contains($0) })
    }

    @Test(arguments: ["Hey Zeus, can you open Chrome?", "could you please open Chrome", "Zeus, open Chrome please.", "please open Chrome"])
    func politeWordsDoNotNeedAnAI(goal: String) {
        #expect(match(goal) == .openApp(name: "Google Chrome"))
    }

    @Test(arguments: ["please", "Hey Zeus", "can you", "Zeus, please", "hey zeus, open chrome and find flights", "can you open Chrome, then scroll down"])
    func politeWordsAloneOrTwoStepsAreNoCommand(goal: String) {
        #expect(match(goal) == nil)
    }

    @Test(arguments: [
        ("start of line", ["cmd", "left"]), ("end of line", ["cmd", "right"]),
        ("select previous word", ["shift", "alt", "left"]), ("select next word", ["shift", "alt", "right"]),
        ("select to the start of the line", ["shift", "cmd", "left"]), ("select to the end of the line", ["shift", "cmd", "right"]),
        ("copy selection", ["cmd", "c"]), ("bold the selection", ["cmd", "b"]),
        ("italicize the selection", ["cmd", "i"]), ("underline the selection", ["cmd", "u"]),
        ("find on page", ["cmd", "f"]), ("last tab", ["cmd", "9"]), ("switch to tab 3", ["cmd", "3"]),
        ("go to the next tab", ["ctrl", "tab"]), ("press the left arrow key", ["left"]),
    ])
    func textAndTabCommands(goal: String, keys: [String]) {
        #expect(match(goal) == .hotkey(keys: keys))
    }

    @Test func aTabNumberOutsideOneToEightIsNoShortcut() {
        #expect(match("switch to tab 0") == nil)
        #expect(match("switch to tab 9") == nil)
        #expect(match("switch to tab 12") == nil)
    }

    @Test func scrollingByAnAmount() {
        #expect(match("scroll down a bit") == .scroll(target: nil, deltaX: 0, deltaY: -180))
        #expect(match("scroll up a little") == .scroll(target: nil, deltaX: 0, deltaY: 180))
        #expect(match("scroll up 400") == .scroll(target: nil, deltaX: 0, deltaY: 400))
        #expect(match("scroll down 3000") == .scroll(target: nil, deltaX: 0, deltaY: -3000))
        #expect(match("scroll down 3001") == nil)
        #expect(match("scroll down 0") == nil)
    }

    @Test(arguments: ["Desplázate hacia abajo", "Derulează în jos", "向下滚动", "Scrolle nach unten!", "Fais défiler vers le bas", "向下滚动。"])
    func scrollingDownInOtherLanguages(goal: String) {
        #expect(match(goal) == .scroll(target: nil, deltaX: 0, deltaY: -360))
    }

    @Test func appsInOtherLanguages() {
        #expect(match("Deschide calculatorul") == .openApp(name: "Calculator"))
        #expect(match("Öffne den Browser") == .openApp(name: "Safari"))
        // An accent typed as a separate mark is the same letter.
        #expect(match("Derulează în sus".decomposedStringWithCanonicalMapping) == .scroll(target: nil, deltaX: 0, deltaY: 360))
        #expect(match("Deschide calculatorul", .guide) == nil)
    }

    @Test func aPhraseNeverMeansTwoThings() {
        let all = TranslatedCommands.scrollDown + TranslatedCommands.scrollUp + TranslatedCommands.openCalculator + TranslatedCommands.openBrowser
        #expect(Set(all).count == all.count)
    }

    @Test(arguments: [("open downloads", StandardFolder.downloads), ("Open my Pictures folder", .pictures), ("open the documents folder", .documents), ("open videos", .movies)])
    func standardFoldersOpenInFinder(goal: String, folder: StandardFolder) {
        #expect(match(goal) == .openURL(url: folder.url.absoluteString))
        #expect(SafetyGate.classifyRisk(action: .openURL(url: folder.url.absoluteString), context: WindowContextSnapshot(), resolvedTargetLabel: nil) == .elevated)
        #expect(CoreGraphicsInputDriver.validatedOpenURL(folder.url.absoluteString) == folder.url)
    }

    @Test func anAppWithAFoldersNameIsStillTheApp() {
        #expect(match("open Music") == .openApp(name: "Music"))
        #expect(match("open the music folder") == .openURL(url: StandardFolder.music.url.absoluteString))
    }

    @Test(arguments: ["file:///etc/", "file:///", "Downloads/x.app", "Downloads/../.ssh/", "Library/"])
    func otherFileLinksStayRefused(path: String) {
        let home = FileManager.default.homeDirectoryForCurrentUser.absoluteString
        let link = path.hasPrefix("file:") ? path : home + path
        #expect(StandardFolder(link: link) == nil)
        #expect(SafetyGate.classifyRisk(action: .openURL(url: link), context: WindowContextSnapshot(), resolvedTargetLabel: nil) == .destructive)
        #expect(CoreGraphicsInputDriver.validatedOpenURL(link) == nil)
    }
}
