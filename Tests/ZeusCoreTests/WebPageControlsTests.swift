import CoreGraphics
import Foundation
import Testing
@testable import ZeusBrain
import ZeusCore
@testable import ZeusDesktop

@Suite("Zeus sees the fields of a web page, not only the browser around it")
struct WebPageControlsTests {
    private func control(_ role: String, _ title: String, x: Double = 0, y: Double = 0, value: String = "") -> UIElementSummary {
        UIElementSummary(elementID: 0, role: role, title: title, label: "", value: value, frameX: x, frameY: y,
                         frameWidth: 20, frameHeight: 20, normalizedCenterX: 0, normalizedCenterY: 0)
    }

    @Test func aFormIsNotCrowdedOutByTabsOrLinks() {
        let links = (0..<80).map { control("AXLink", "Link \($0)", x: Double($0)) }
        let tabs = (0..<30).map { control("AXRadioButton", "Tab \($0)", x: Double($0), y: 40) }
        let chosen = WebPageControls.choose(
            page: links + [control("AXTextField", "Name", y: 200), control("AXButton", "Book", y: 300)],
            toolbar: tabs + [control("AXTextField", "Address", y: 60)])
        #expect(chosen.count == WebPageControls.pageLimit + WebPageControls.toolbarLimit)
        #expect(["Name", "Book", "Address"].allSatisfy { name in chosen.contains { $0.title == name } })
    }

    @Test func aControlFoundTwiceIsListedOnce() {
        let field = control("AXTextField", "Name", x: 10, y: 200)
        #expect(WebPageControls.choose(page: [field], toolbar: [field]).count == 1)
    }

    @Test func partsThatAreScrolledAwayAreLeftOut() {
        let window = CGRect(x: 100, y: 100, width: 800, height: 600)
        #expect(WebPageControls.isOnScreen(CGRect(x: 200, y: 200, width: 100, height: 20), window: window))
        #expect(!WebPageControls.isOnScreen(CGRect(x: 200, y: 1900, width: 100, height: 20), window: window))
        #expect(!WebPageControls.isOnScreen(CGRect(x: 200, y: 200, width: 1, height: 1), window: window))
    }

    @Test func thePlannerIsToldWhatAFieldHolds() {
        let geometry = DisplayGeometry(displayID: 1, logicalOriginX: 0, logicalOriginY: 0, logicalWidth: 1000, logicalHeight: 1000, pixelWidth: 1000,
                                       pixelHeight: 1000, backingScaleFactor: 1, imageWidth: 1000, imageHeight: 1000)
        let elements = (1...50).map { control("AXLink", "Link \($0)") } + [control("AXTextField", "People", value: "3")]
        let message = PlannerPrompt.frameUserMessage(
            goal: "Book a room", step: 1, maxSteps: 5, geometry: geometry, windowContext: WindowContextSnapshot(frontmostBundleID: "com.google.Chrome"),
            elements: elements, excludedBlackoutApps: 0, recentHistory: [], steeringDirectives: [], correctionFeedback: nil)
        #expect(message.contains("AXTextField \"People\" holding \"3\""))
    }
}
