import Foundation
import Synchronization
import Testing
@testable import ZeusDesktop
@testable import ZeusBrain
@testable import ZeusCore

/// Live, 27 December: "make a new document and turn on Wrap to Page" opened three documents, as the AI started over.
struct EmptyNewDocumentTests {
    private let new = DesktopAction.hotkey(keys: ["cmd", "n"])

    private func heldBack(after steps: [DesktopAction], request: String = "Make a new document and turn on Wrap to Page", app: String = "a", window: UInt32 = 2) -> Bool { verdict(after: steps, request: request, app: app, window: window) != nil }

    private func verdict(after steps: [DesktopAction], label: String? = nil, request: String = "", app: String = "a", window: UInt32 = 2) -> EmptyNewDocument.Verdict? {
        var check = EmptyNewDocument()
        for step in steps { check.record(step, label: label, app: "a", window: 1) }
        return check.verdict(on: new, app: app, window: window, request: request)
    }

    @Test func aSecondOneIsHeldBackOnceWhileTheFirstIsEmpty() {
        #expect(heldBack(after: [new]))
        #expect(heldBack(after: [new, .hotkey(keys: ["cmd", "shift", "w"]), .menu(path: "Format > Wrap to Page")]))
        #expect(heldBack(after: [.menu(path: "File > New")]))
        var check = EmptyNewDocument()
        check.record(new, app: "a", window: 1)
        let first = check.verdict(on: new, app: "a", window: 2, request: ""), second = check.verdict(on: new, app: "a", window: 2, request: "")
        #expect(first == .alreadyThere && second == nil, "Asked again, the AI may be right")
    }

    @Test func anotherOneIsMadeWhenItIsNeeded() {
        #expect(!heldBack(after: []))
        for step in [DesktopAction.typeText(text: "Hi", submit: false), .paste(text: "Hi"), .hotkey(keys: ["cmd", "w"]), .hotkey(keys: ["cmd", "v"]), .menu(path: "File > Close")] {
            #expect(!heldBack(after: [new, step]), "\(step)")
        }
        #expect(!heldBack(after: [new], window: 1), "The first try opened nothing")
        #expect(!heldBack(after: [new], app: "b"), "Another app")
        #expect(!heldBack(after: [new], request: "Make two new documents"))
        #expect(!heldBack(after: [.menu(path: "File > New Folder")]))
    }

    @Test func theButtonOfTheOpenPanelMakesOneToo() {
        let click = DesktopAction.click(target: .elementID(7), button: .left, clicks: 1)
        #expect(verdict(after: [click], label: "New Document") == .alreadyThere)
        #expect(verdict(after: [click], label: "Open") == nil)
        #expect(verdict(after: [new, .hotkey(keys: ["cmd", "shift", "w"])]) == .startsOver)
    }

    /// The live run: the button made one, then Cmd+N and the command came in one go.
    @Test func whatComesAfterTheSecondOneIsStillDone() async throws {
        let window = Mutex<UInt32>(1)
        var run = ScriptedRun(goal: "In TextEdit, make a new document and turn on Wrap to Page", app: "com.apple.TextEdit")
        run.windowNow = { window.withLock { $0 } }
        let pressed = Mutex<[[String]]>([])
        run.driver = OpensWindows(pressing: { keys in pressed.withLock { $0.append(keys) } }) { window.withLock { $0 += 1 } }
        _ = try await run.start([.keys(["cmd", "n"]), .turn([.keys(["cmd", "n"]), .keys(["cmd", "b"])]), .done("Done.")])
        #expect(pressed.withLock { $0 } == [["cmd", "n"], ["cmd", "b"]])
    }

    @Test func theSessionGoesOnInTheFirstOne() async throws {
        let window = Mutex<UInt32>(1), hints = Mutex<[String]>([])
        var run = ScriptedRun(goal: "In TextEdit, make a new document and turn on Wrap to Page", app: "com.apple.TextEdit", onHint: { hint in hints.withLock { $0.append(hint) } })
        run.windowNow = { window.withLock { $0 } }
        run.driver = OpensWindows { window.withLock { $0 += 1 } }
        _ = try await run.start([.keys(["cmd", "n"]), .keys(["cmd", "b"]), .keys(["cmd", "n"]), .done("Done.")])
        #expect(window.withLock { $0 } == 2, "Only one new document")
        #expect(hints.withLock { $0.contains { $0.contains("already made a new one") } })
    }
}

private actor OpensWindows: DesktopInputDriver {
    private let base = DryRunInputDriver()
    private let open: @Sendable () -> Void
    private let pressing: @Sendable ([String]) -> Void
    init(pressing: @escaping @Sendable ([String]) -> Void = { _ in }, _ open: @escaping @Sendable () -> Void) { self.open = open; self.pressing = pressing }
    func hotkey(_ keys: [String]) async throws {
        pressing(keys)
        if keys.contains("n") { open() }
        try await base.hotkey(keys)
    }
    func typeText(_ text: String, submit: Bool) async throws { try await base.typeText(text, submit: submit) }
    func click(at point: CGPoint, button: MouseButton, clicks: Int) async throws { try await base.click(at: point, button: button, clicks: clicks) }
    func move(to point: CGPoint) async throws { try await base.move(to: point) }
    func holdMouse(button: MouseButton) async throws { try await base.holdMouse(button: button) }
    func releaseMouse(button: MouseButton) async throws { try await base.releaseMouse(button: button) }
    func drag(from start: CGPoint, to end: CGPoint) async throws { try await base.drag(from: start, to: end) }
    func scroll(at point: CGPoint?, deltaX: Double, deltaY: Double) async throws { try await base.scroll(at: point, deltaX: deltaX, deltaY: deltaY) }
    func openApp(_ name: String) async throws { try await base.openApp(name) }
    func openURL(_ urlString: String) async throws { try await base.openURL(urlString) }
    func spotlight(_ query: String) async throws { try await base.spotlight(query) }
    func pasteText(_ text: String) async throws { try await base.pasteText(text) }
}
