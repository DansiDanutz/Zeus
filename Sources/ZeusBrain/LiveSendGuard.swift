import ZeusCore
import ZeusDesktop

/// Live voice acts without a closing check, so a press that books, orders or sends is reported as sent and not as
/// done, and the same press on an unchanged page is refused: a slow page would otherwise get it twice.
struct LiveSendGuard {
    static let notConfirmed = "Sent, but not confirmed. Look at the page and tell the person only what it shows. Do not press it again."
    static let refusal = "This was already sent and the page has not changed since. Look for the result; do not send it again."

    private struct Press: Equatable {
        let label: String
        let window: UInt32
        let page: [String]
    }

    private var last: Press?
    private var earlier: Press?

    /// Whether this press sends something that cannot simply be taken back.
    static func isFinal(_ action: DesktopAction, label: String?) -> Bool {
        switch action {
        case .click, .doubleClick, .tripleClick: label.map { $0.count <= 60 && SentWrite.isFinal($0) } ?? false
        default: false
        }
    }

    /// Returns false when exactly this was already pressed and nothing on the page is different.
    mutating func admit(label: String, window: UInt32, elements: [UIElementSummary]) -> Bool {
        let press = Press(label: label, window: window, page: elements.map { "\($0.role)|\($0.title)|\($0.label)|\($0.value)" })
        guard press != last else { return false }
        (earlier, last) = (last, press)
        return true
    }

    /// The press that was admitted last did not leave this Mac.
    mutating func forget() { (last, earlier) = (earlier, nil) }
}
