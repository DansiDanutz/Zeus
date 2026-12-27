import CoreGraphics
import Foundation
import Synchronization
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop

/// A booking page that keeps its own list of what was really booked, so a test does not rely on what Zeus says.
final class BookingSite: Sendable {
    enum Answer: Sendable {
        case confirms
        /// Books, but shows another branch on the confirmation.
        case confirmsBranch(String)
        case says(String)
        /// Books, and the page never answers. The press reports a time-out.
        case timesOut
        /// Books, and the page only answers after this many looks.
        case confirmsLate(looks: Int)
        /// The form stays, with a message, and nothing is booked.
        case refusesOnce(String)
    }

    struct State { var bookings: [[String]] = []; var presses = 0; var looksSinceBooking = 0; var fields: [String] }
    let answer: Answer
    let earlier: [String]
    let state: Mutex<State>

    static let form = ["Restaurant: Bistro Red East", "Date: 2027-01-12", "Time: 19:00", "People: 4"]

    init(_ answer: Answer, earlier: [String] = [], fields: [String] = BookingSite.form) {
        self.answer = answer
        self.earlier = earlier
        state = Mutex(State(fields: fields))
    }

    var bookings: [[String]] { state.withLock { $0.bookings } }
    var presses: Int { state.withLock { $0.presses } }

    func press() throws {
        try state.withLock { state in
            state.presses += 1
            if case .refusesOnce = answer, state.presses == 1 { return }
            state.bookings.append(state.fields)
            if case .timesOut = answer { throw NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut, userInfo: [NSLocalizedDescriptionKey: "The request timed out."]) }
        }
    }

    func page() -> WindowText {
        state.withLock { state in
            let form = WindowText(texts: earlier + ["Book a table"], fields: state.fields)
            guard state.presses > 0 else { return form }
            state.looksSinceBooking += 1
            func confirmation(_ branch: String) -> WindowText {
                WindowText(texts: earlier + ["Your table at \(branch) is confirmed for 4 people on 2027-01-12 at 19:00.", "Confirmation number: BR-1042"])
            }
            switch answer {
            case .confirms: return confirmation("Bistro Red East")
            case let .confirmsBranch(name): return confirmation(name)
            case let .says(text): return WindowText(texts: earlier + [text])
            case .timesOut: return form
            case let .confirmsLate(looks): return state.looksSinceBooking > looks ? confirmation("Bistro Red East") : form
            case let .refusesOnce(message): return state.presses == 1 ? WindowText(texts: form.texts + [message], fields: state.fields) : confirmation("Bistro Red East")
            }
        }
    }

    static let button = UIElementSummary(
        elementID: 1, role: "AXButton", title: "Book table", label: "", value: "", frameX: 100, frameY: 100, frameWidth: 80, frameHeight: 24,
        normalizedCenterX: 100, normalizedCenterY: 100)
}

/// Presses the site's button; everything else goes nowhere.
actor BookingDriver: DesktopInputDriver {
    private let base = DryRunInputDriver()
    private let site: BookingSite
    init(_ site: BookingSite) { self.site = site }
    func click(at point: CGPoint, button: MouseButton, clicks: Int) async throws { try ClickCheck.run(); try site.press() }
    func move(to point: CGPoint) async throws { try await base.move(to: point) }
    func holdMouse(button: MouseButton) async throws { try await base.holdMouse(button: button) }
    func releaseMouse(button: MouseButton) async throws { try await base.releaseMouse(button: button) }
    func drag(from start: CGPoint, to end: CGPoint) async throws { try await base.drag(from: start, to: end) }
    func scroll(at point: CGPoint?, deltaX: Double, deltaY: Double) async throws { try await base.scroll(at: point, deltaX: deltaX, deltaY: deltaY) }
    func typeText(_ text: String, submit: Bool) async throws { try await base.typeText(text, submit: submit) }
    func hotkey(_ keys: [String]) async throws { try await base.hotkey(keys) }
    func openApp(_ name: String) async throws { try await base.openApp(name) }
    func openURL(_ urlString: String) async throws { try await base.openURL(urlString) }
    func spotlight(_ query: String) async throws { try await base.spotlight(query) }
    func pasteText(_ text: String) async throws { try await base.pasteText(text) }
}
