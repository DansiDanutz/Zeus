import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
import ZeusCore
@testable import ZeusDesktop

/// A window with lines of text beside a list that stays, drawn at any scale and place.
struct TextPicture {
    var geometry = DisplayGeometry(logicalWidth: 1440, logicalHeight: 900)
    var scale = 1.0
    /// How far the text is scrolled down, in points.
    var offset = 0.0
    /// A clock, a caret, or a film beside the text.
    var clock = 0
    var film: Int?
    var isUniform = false

    static let text = CGRect(x: 300, y: 80, width: 700, height: 760)

    func frame() -> CapturedFrame {
        let width = Int(geometry.logicalWidth * scale), height = Int(geometry.logicalHeight * scale)
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        func fill(_ rect: CGRect, _ gray: Double) { context.setFillColor(gray: gray, alpha: 1); context.fill(rect) }
        fill(CGRect(x: 0, y: 0, width: geometry.logicalWidth, height: geometry.logicalHeight), 1)
        context.saveGState()
        context.clip(to: Self.text)
        for line in 0..<200 where !isUniform {
            var random = UInt64(line + 1) &* 0x9E37_79B9_7F4A_7C15
            for word in 0..<9 {
                random = random &* 6_364_136_223_846_793_005 &+ 1
                let place = CGRect(x: Self.text.minX + Double(word) * 76 + Double(random >> 60), y: Self.text.minY + Double(line) * 26 - offset, width: 20 + Double((random >> 40) % 50), height: 14)
                fill(place, 0.1)
            }
        }
        context.restoreGState()
        fill(CGRect(x: 1350, y: 5, width: 12 + Double(clock % 5) * 8, height: 12), 0.2)
        if clock.isMultiple(of: 2) { fill(CGRect(x: 640, y: 420, width: 2, height: 18), 0) }
        if let film {
            for tile in 0..<40 { fill(CGRect(x: 1050 + Double(tile % 8) * 40, y: 200 + Double(tile / 8) * 40, width: 40, height: 40), Double((tile * 7 + film * 13) % 10) / 10) }
        }
        return CapturedFrame(geometry: geometry, imageData: Data(), mimeType: "image/png", cgImage: context.makeImage()!, thumbnail16x16: [UInt8](repeating: UInt8(truncatingIfNeeded: Int(offset) + (film ?? 0) * 40), count: 256))
    }
}

@Suite("Scrolling is checked by what moved")
struct ScrollWatchTests {
    private let area = ScrollWatch.area(around: CGPoint(x: 640, y: 450), window: TextPicture.text, screen: CGRect(x: 0, y: 0, width: 1440, height: 900), isHorizontal: false)

    private func movement(_ one: TextPicture, _ other: TextPicture, expected: Double = 1) -> ScrollCheck.Movement {
        ScrollCheck.movement(from: one.frame(), to: other.frame(), in: area, isHorizontal: false, expected: expected)
    }

    private func share(_ movement: ScrollCheck.Movement) -> Double? {
        if case let .moved(share) = movement { return share }
        return nil
    }

    @Test(arguments: [1.0, 2.0]) func howFarAndWhichWay(scale: Double) throws {
        let down = try #require(share(movement(TextPicture(scale: scale), TextPicture(scale: scale, offset: 240))))
        let up = try #require(share(movement(TextPicture(scale: scale, offset: 240), TextPicture(scale: scale), expected: -1)))
        #expect(abs(down * area.height - 240) < 8)
        #expect(abs(up * area.height + 240) < 8)
    }

    /// The text went back although it should go on.
    @Test func theWrongWayIsNoticed() throws {
        let share = try #require(share(movement(TextPicture(offset: 200), TextPicture())))
        #expect(share < 0)
    }

    @Test func aClockACaretAndAFilmAreNoScrolling() {
        #expect(movement(TextPicture(clock: 1, film: 1), TextPicture(clock: 2, film: 5)) == .still)
    }

    /// Wherever the pointer is, also where the text only begins, with a film somewhere else.
    @Test(arguments: [CGPoint(x: 320, y: 225), CGPoint(x: 640, y: 450), CGPoint(x: 900, y: 700)], [0.0, 200]) func whatStaysIsStillEverywhere(point: CGPoint, offset: Double) {
        let there = ScrollWatch.area(around: point, window: CGRect(x: 200, y: 100, width: 900, height: 740), screen: CGRect(x: 0, y: 0, width: 1440, height: 900), isHorizontal: false)
        let one = TextPicture(offset: offset, clock: 3, film: 3).frame(), other = TextPicture(offset: offset, clock: 4, film: 4).frame()
        #expect(ScrollCheck.movement(from: one, to: other, in: there, isHorizontal: false, expected: 1) == .still)
    }

    @Test func anEmptyAreaTellsNothing() {
        #expect(movement(TextPicture(isUniform: true), TextPicture(isUniform: true)) == .unclear)
    }

    @Test func anotherPageIsNoScrolling() {
        #expect(movement(TextPicture(), TextPicture(offset: 2600)) == .unclear)
    }

    /// A screen to the left of the main one has places below zero.
    @Test func aSecondScreenHasItsOwnPlaces() throws {
        let left = DisplayGeometry(logicalOriginX: -1440, logicalOriginY: -200, logicalWidth: 1440, logicalHeight: 900)
        let there = area.offsetBy(dx: -1440, dy: -200)
        let moved = ScrollCheck.movement(from: TextPicture(geometry: left, scale: 2).frame(), to: TextPicture(geometry: left, scale: 2, offset: 130).frame(), in: there, isHorizontal: false, expected: 1)
        let share = try #require(share(moved))
        #expect(abs(share * there.height - 130) < 8)
    }

    /// Shows the text where the page has been scrolled to.
    private final class Page: ScreenCapturing, @unchecked Sendable {
        let offset = Mutex(0.0), pictures = Mutex(0)
        let step: Double, end: Double
        init(step: Double, end: Double) { (self.step, self.end) = (step, end) }
        func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame {
            let count = pictures.withLock { $0 += 1; return $0 }
            return TextPicture(offset: offset.withLock { $0 }, clock: count).frame()
        }
        func scroll(_ deltaY: Double) { offset.withLock { $0 = min(end, max(0, $0 + (deltaY < 0 ? step : -step))) } }
    }

    private func scroll(_ page: Page, times: Int, dy: Int = -240, between: ScriptedCall? = nil) async throws -> (hints: [String], sent: Int) {
        let driver = ScrollingDriver { page.scroll($0) }
        var run = ScriptedRun(goal: "Read the whole page")
        run.screen = page
        run.driver = driver
        run.windowFrame = TextPicture.text
        run.maxSteps = 14
        let calls = (0..<times).flatMap { _ in [ScriptedCall.scrollAt(640, 450, dy: dy)] + (between.map { [$0] } ?? []) }
        let result = try await run.start(calls + [.done("Read.")])
        return (result.hints, await driver.scrolls)
    }

    @Test func scrollingThatWorksIsNotQuestioned() async throws {
        let result = try await scroll(Page(step: 200, end: 5000), times: 5)
        #expect(result.sent == 5)
        #expect(!result.hints.contains { $0.contains("Scrolling") })
    }

    @Test func atTheEndItIsToldAndThenStopped() async throws {
        let result = try await scroll(Page(step: 200, end: 200), times: 7)
        #expect(result.sent == 4)
        #expect(result.hints[2].contains("Scrolling down moved nothing there"))
    }

    @Test func theWrongWayIsTold() async throws {
        let result = try await scroll(Page(step: -200, end: 5000), times: 1)
        #expect(!result.hints.contains { $0.contains("the other way") })
        let page = Page(step: -200, end: 5000)
        page.offset.withLock { $0 = 1000 }
        let wrong = try await scroll(page, times: 2)
        #expect(wrong.hints[1].contains("moved the content the other way"))
    }

    @Test func anotherStepInBetweenMayHaveHelped() {
        var watch = ScrollWatch()
        let geometry = DisplayGeometry(logicalWidth: 1440, logicalHeight: 900), point = CGPoint(x: 640, y: 450), still = TextPicture().frame()
        let down = DesktopAction.scroll(target: nil, deltaX: 0, deltaY: -240), up = DesktopAction.scroll(target: nil, deltaX: 0, deltaY: 240)
        for _ in 0..<3 {
            watch.noteSent(down, at: point, window: 1, frame: TextPicture.text, geometry: geometry, content: 5)
            let hint = watch.look(from: still, to: still, window: 1, content: 5)
            #expect(hint != nil)
        }
        #expect(watch.refusal(of: down, at: point) != nil)
        #expect(watch.refusal(of: up, at: point) == nil)
        #expect(watch.refusal(of: down, at: CGPoint(x: 100, y: 450)) == nil)
        let nothingNew = watch.look(from: still, to: still, window: 1, content: 5)
        #expect(nothingNew == nil && watch.refusal(of: down, at: point) != nil)
        // A film beside the text is no reason to try again. More text is.
        var other = watch
        _ = other.look(from: still, to: TextPicture(film: 4).frame(), window: 1, content: 5)
        #expect(other.refusal(of: down, at: point) != nil)
        _ = other.look(from: still, to: TextPicture(offset: 700).frame(), window: 1, content: 5)
        #expect(other.refusal(of: down, at: point) == nil)
        watch.noteSent(.hotkey(keys: ["escape"]), at: nil, window: 1, frame: nil, geometry: geometry, content: 5)
        #expect(watch.refusal(of: down, at: point) == nil)
    }

    private actor ScrollingDriver: DesktopInputDriver {
        private let base = DryRunInputDriver()
        private let onScroll: @Sendable (Double) -> Void
        private(set) var scrolls = 0
        init(_ onScroll: @escaping @Sendable (Double) -> Void) { self.onScroll = onScroll }
        func scroll(at point: CGPoint?, deltaX: Double, deltaY: Double) async throws { scrolls += 1; onScroll(deltaY) }
        func click(at point: CGPoint, button: MouseButton, clicks: Int) async throws { try await base.click(at: point, button: button, clicks: clicks) }
        func move(to point: CGPoint) async throws { try await base.move(to: point) }
        func holdMouse(button: MouseButton) async throws { try await base.holdMouse(button: button) }
        func releaseMouse(button: MouseButton) async throws { try await base.releaseMouse(button: button) }
        func drag(from start: CGPoint, to end: CGPoint) async throws { try await base.drag(from: start, to: end) }
        func typeText(_ text: String, submit: Bool) async throws { try await base.typeText(text, submit: submit) }
        func hotkey(_ keys: [String]) async throws { try await base.hotkey(keys) }
        func openApp(_ name: String) async throws { try await base.openApp(name) }
        func openURL(_ urlString: String) async throws { try await base.openURL(urlString) }
        func pasteText(_ text: String) async throws { try await base.pasteText(text) }
    }
}
