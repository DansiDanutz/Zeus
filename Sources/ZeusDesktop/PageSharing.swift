import ApplicationServices
import Synchronization

/// Which browsers share their page because Zeus asked, and how many sessions need that. The browser is asked while
/// the lock is held: otherwise a session that starts while another ends could be forgotten.
final class PageSharing: Sendable {
    private let state = Mutex((users: 0, woken: Set<Int32>()))
    private let isShared: @Sendable (Int32) -> Bool
    private let share: @Sendable (Int32, Bool) -> Void

    init(isShared: @escaping @Sendable (Int32) -> Bool, share: @escaping @Sendable (Int32, Bool) -> Void) {
        self.isShared = isShared
        self.share = share
    }

    func begin() { state.withLock { $0.users += 1 } }

    /// Without a session there would be nobody to end it again.
    func wake(_ pid: Int32) {
        state.withLock { state in
            guard state.users > 0, !isShared(pid) else { return }
            share(pid, true)
            state.woken.insert(pid)
        }
    }

    /// The last session ends the sharing. A browser that still shares is kept, so that the next session tries again.
    func end() {
        state.withLock { state in
            state.users = max(0, state.users - 1)
            guard state.users == 0 else { return }
            state.woken = state.woken.filter { pid in
                share(pid, false)
                return isShared(pid)
            }
        }
    }
}

extension PageSharing {
    private static let attribute = "AXEnhancedUserInterface"

    static let live = PageSharing(
        isShared: { pid in
            var current: CFTypeRef?
            AXUIElementCopyAttributeValue(application(pid), attribute as CFString, &current)
            return (current as? NSNumber)?.boolValue == true
        },
        // Chrome reports an error here even when it does what it was asked.
        share: { pid, isOn in
            _ = AXUIElementSetAttributeValue(application(pid), attribute as CFString, isOn ? kCFBooleanTrue : kCFBooleanFalse)
        }
    )

    private static func application(_ pid: Int32) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        return app
    }
}
