import AppKit

/// Spotlight never becomes the active app, so its panel has to be seen before typing: otherwise the
/// query and Return land in whichever window was in front.
enum SpotlightPanel {
    static let openTimeoutMs = 1500
    static let closeTimeoutMs = 700
    static let pollMs = 30
    /// Smaller Spotlight windows are its menu bar item.
    private static let minimumSize = CGSize(width: 300, height: 40)

    /// Since macOS 27 the panel belongs to the Siri AI app; before, to Spotlight itself.
    private static let ownerBundleIDs = ["com.apple.Spotlight", "com.apple.campo"]

    /// Whether the panel is on screen, nil when that cannot be read. Replaced in tests, which must not
    /// open the real panel.
    @TaskLocal static var observe: @Sendable () -> Bool? = { readScreen() }

    static func isOpen() -> Bool { observe() == true }

    /// An unreadable screen does not count as closed: that would hand Spotlight's keys to an app.
    static func isClosed() -> Bool { observe() == false }

    private static func readScreen() -> Bool? {
        let pids = ownerBundleIDs.flatMap(NSRunningApplication.runningApplications(withBundleIdentifier:))
            .map(\.processIdentifier)
        let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        // The menu bar and Dock are always listed, so an empty list is a failed read.
        return rows.isEmpty ? nil : isOpen(rows: rows, spotlightPIDs: Set(pids))
    }

    static func isOpen(rows: [[String: Any]], spotlightPIDs: Set<Int32>) -> Bool {
        rows.contains { row in
            guard let pid = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, spotlightPIDs.contains(pid),
                  // The panel floats above the apps; an ordinary window of the same app is not it.
                  ((row[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0) > 0,
                  ((row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) > 0,
                  let bounds = row[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return false }
            return rect.width >= minimumSize.width && rect.height >= minimumSize.height
        }
    }

    @Sendable static func requireOpen() throws {
        guard isOpen() else { throw InputExecutionError.spotlightUnavailable }
    }

    /// The panel fades out for a moment after Escape or its shortcut. Returns false if it stayed, as it
    /// does when Escape only cleared the query.
    static func waitUntilClosed() async throws -> Bool {
        for _ in 0..<(closeTimeoutMs / pollMs) {
            if isClosed() { return true }
            try await Task.sleep(for: .milliseconds(pollMs))
        }
        return isClosed()
    }

    static func waitUntilOpen() async throws {
        for _ in 0..<(openTimeoutMs / pollMs) {
            if isOpen() { return }
            try await Task.sleep(for: .milliseconds(pollMs))
        }
        guard isOpen() else { throw InputExecutionError.spotlightUnavailable }
    }
}
