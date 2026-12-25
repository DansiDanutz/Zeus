import AppKit
import Synchronization

/// macOS serves accessibility calls about our own windows directly on the calling thread. Off the main
/// thread AppKit throws "NSWindow geometry should only be modified on the main thread", and unwinding
/// leaves SwiftUI's render lock held, so the whole app freezes. Such calls must run on the main thread.
public enum OwnWindowAccessibility {
    private static let clickThroughWindow = Mutex<Int?>(nil)

    /// The full-screen drawing layer covers every point but is never hit, so lookups may ignore it.
    public static func setClickThroughWindow(_ windowNumber: Int) {
        clickThroughWindow.withLock { $0 = windowNumber }
    }

    /// Runs a lookup at `point`, on the main thread when one of Zeus's own windows is there.
    static func serve<T>(at point: CGPoint, _ lookup: () -> T) -> T {
        serve(isOwnWindow: Thread.isMainThread ? false : covers(point), lookup)
    }

    static func serve<T>(isOwnWindow: Bool, _ lookup: () -> T) -> T {
        guard isOwnWindow, !Thread.isMainThread else { return lookup() }
        return DispatchQueue.main.sync(execute: lookup)
    }

    private static func covers(_ point: CGPoint) -> Bool {
        let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return covers(point, rows: rows, ownPID: ProcessInfo.processInfo.processIdentifier,
                      clickThrough: clickThroughWindow.withLock { $0 })
    }

    static func covers(_ point: CGPoint, rows: [[String: Any]], ownPID: Int32, clickThrough: Int?) -> Bool {
        rows.contains { row in
            guard (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == ownPID,
                  let number = (row[kCGWindowNumber as String] as? NSNumber)?.intValue, number != clickThrough,
                  let bounds = row[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return false }
            return rect.contains(point)
        }
    }
}
