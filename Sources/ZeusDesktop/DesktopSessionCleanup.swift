import AppKit
import ApplicationServices
import OSLog

public struct DesktopWindowSnapshot: Sendable, Equatable {
    public let windowNumber: UInt32
    public let ownerPID: Int32
    public let title: String
    public let bundleID: String

    public init(windowNumber: UInt32, ownerPID: Int32, title: String, bundleID: String) {
        self.windowNumber = windowNumber
        self.ownerPID = ownerPID
        self.title = title
        self.bundleID = bundleID
    }
}

public struct DesktopBrowserTabSnapshot: Sendable, Equatable {
    public let windowNumber: UInt32
    public let ownerPID: Int32
    public let bundleID: String
    public let index: Int
    public let title: String

    public init(windowNumber: UInt32, ownerPID: Int32, bundleID: String, index: Int, title: String) {
        self.windowNumber = windowNumber
        self.ownerPID = ownerPID
        self.bundleID = bundleID
        self.index = index
        self.title = title
    }

    fileprivate var normalizedTitle: String { Self.normalizeTitle(title) }

    static func normalizeTitle(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.replacing(
            #/\s+-\s+High memory usage\s+-\s+[0-9.,]+\s*[KMGT]?B$/#,
            with: ""
        ).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public struct RunningAppSnapshot: Sendable, Equatable {
    public let pid: Int32
    public let bundleID: String
    public let appName: String

    public init(pid: Int32, bundleID: String, appName: String) {
        self.pid = pid
        self.bundleID = bundleID
        self.appName = appName
    }
}

public struct DesktopWorkspaceSnapshot: Sendable, Equatable {
    public let capturedAt: Date
    public let captureAvailable: Bool
    public let runningApps: [RunningAppSnapshot]
    public let windows: [DesktopWindowSnapshot]

    public let browserTabs: [DesktopBrowserTabSnapshot]
    public let capturedTabWindowNumbers: Set<UInt32>

    public init(capturedAt: Date = Date(), captureAvailable: Bool, runningApps: [RunningAppSnapshot], windows: [DesktopWindowSnapshot],
                browserTabs: [DesktopBrowserTabSnapshot] = [], capturedTabWindowNumbers: Set<UInt32> = []) {
        self.capturedAt = capturedAt
        self.captureAvailable = captureAvailable
        self.runningApps = runningApps
        self.windows = windows
        self.browserTabs = browserTabs
        self.capturedTabWindowNumbers = capturedTabWindowNumbers
    }
}

public struct DesktopCleanupPlan: Sendable, Equatable {
    static func windowTitlesMatch(cgName: String, axTitle: String) -> Bool {
        let cg = cgName.trimmingCharacters(in: .whitespacesAndNewlines)
        let ax = axTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cg.isEmpty, !ax.isEmpty else { return false }
        if cg == ax { return true }
        if ax.hasPrefix(cg + " - ") || ax.hasPrefix(cg + " — ") || ax.hasPrefix(cg + " – ") { return true }

        // Core Graphics can elide the middle of a long title before the browser adds its profile suffix.
        guard let ellipsis = cg.range(of: "…") else { return false }
        let prefix = String(cg[..<ellipsis.lowerBound])
        let suffix = String(cg[ellipsis.upperBound...])
        return prefix.count >= 4 && suffix.count >= 4 && ax.hasPrefix(prefix) && ax.contains(suffix)
    }

    static func selectUniqueAXMatchIndex(
        targetCGName: String,
        candidateAXTitles: [String],
        candidateMinimized: [Bool] = [],
        onScreenOnly: Bool = false
    ) -> Int? {
        var indices = Array(candidateAXTitles.indices)
        guard !indices.isEmpty else { return nil }
        if indices.count == 1 { return indices[0] }
        if onScreenOnly && candidateMinimized.count == candidateAXTitles.count {
            let visible = indices.filter { !candidateMinimized[$0] }
            if !visible.isEmpty {
                indices = visible
                if indices.count == 1 { return indices[0] }
            }
        }
        let cg = targetCGName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cg.isEmpty else { return nil }
        let exact = indices.filter {
            candidateAXTitles[$0].trimmingCharacters(in: .whitespacesAndNewlines) == cg
        }
        if exact.count == 1 { return exact[0] }
        let matched = indices.filter { windowTitlesMatch(cgName: cg, axTitle: candidateAXTitles[$0]) }
        return matched.count == 1 ? matched[0] : nil
    }

    public static func canCancelOpenPanelWindow(
        buttonTitles: [String],
        hasCancelButton: Bool,
        isEdited: Bool
    ) -> Bool {
        guard !isEdited, hasCancelButton else { return false }
        let normalized = buttonTitles.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let denyTerms = [
            "save", "don't save", "don’t save", "delete", "revert", "replace",
            "overwrite", "discard", "trash", "send", "submit", "erase",
            "remove", "confirm", "allow", "approve",
        ]
        if normalized.contains(where: { title in denyTerms.contains(where: { title.contains($0) }) }) {
            return false
        }
        return normalized.contains { title in
            title.contains(/\b(?:open|new\s+document|choose(?:\s+file)?|select)\b/)
        }
    }

    public static func isConfirmedAbsentAXAttribute(_ error: AXError) -> Bool {
        error == .noValue || error == .attributeUnsupported
    }

    public static func shouldTreatAXChildrenErrorAsLeaf(_ error: AXError) -> Bool {
        error == .noValue || error == .attributeUnsupported
    }

    public static func classifySheetButtonLabel(
        titleError: AXError,
        title: String?,
        descriptionError: AXError,
        description: String?
    ) -> String? {
        let titleOk = titleError == .success || isConfirmedAbsentAXAttribute(titleError)
        let descOk = descriptionError == .success || isConfirmedAbsentAXAttribute(descriptionError)
        guard titleOk, descOk else { return nil }
        let trimmedTitle = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty { return trimmedTitle }
        let trimmedDesc = (description ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedDesc.isEmpty ? nil : trimmedDesc
    }

    public static func isUntitledDocumentTitle(_ title: String) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.wholeMatch(of: #/(?i)^untitled(?:\s+\d+)?(?:\.(?:txt|rtf|rtfd))?$/#) != nil
    }

    public static func canDiscardEmptyUntitledSaveSheet(
        windowTitle: String,
        textAreaValues: [String],
        documentByteSize: Int64?,
        sheetTexts: [String],
        buttonTitles: [String]
    ) -> Bool {
        guard isUntitledDocumentTitle(windowTitle),
              !textAreaValues.isEmpty,
              textAreaValues.allSatisfy(\.isEmpty),
              documentByteSize == nil || documentByteSize == 0 else {
            return false
        }
        guard sheetTexts.contains(where: { $0.contains(#/(?i)\bdo you want to keep this new document\b/#) }) else {
            return false
        }
        let normalized = buttonTitles.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        guard !normalized.contains(where: { $0.contains("replace") || $0.contains("overwrite") }) else {
            return false
        }
        return normalized.contains("delete")
            && normalized.contains("cancel")
            && normalized.contains("save")
    }

    public static let browserBundleIDs: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome", "com.google.Chrome.canary",
        "com.brave.Browser", "company.thebrowser.Browser", "com.microsoft.edgemac", "com.vivaldi.Vivaldi",
        "com.operasoftware.Opera", "org.chromium.Chromium", "org.mozilla.firefox", "com.kagi.kagimacOS",
        "app.zen-browser.zen"
    ]

    public let tabsToClose: [DesktopBrowserTabSnapshot]
    public let windowsToClose: [DesktopWindowSnapshot]
    public let appsToTerminate: [RunningAppSnapshot]
    public let skippedReasons: [String]

    public init(windowsToClose: [DesktopWindowSnapshot], appsToTerminate: [RunningAppSnapshot],
                tabsToClose: [DesktopBrowserTabSnapshot] = [], skippedReasons: [String] = []) {
        self.tabsToClose = tabsToClose
        self.windowsToClose = windowsToClose
        self.appsToTerminate = appsToTerminate
        self.skippedReasons = skippedReasons
    }
}

public struct DesktopCleanupReport: Codable, Sendable, Equatable {
    public let closedTabs: [String]
    public let closedWindows: [String]
    public let terminatedApps: [String]
    public let skippedReasons: [String]

    public init(closedWindows: [String] = [], closedTabs: [String] = [],
                terminatedApps: [String] = [], skippedReasons: [String] = []) {
        self.closedTabs = closedTabs
        self.closedWindows = closedWindows
        self.terminatedApps = terminatedApps
        self.skippedReasons = skippedReasons
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        closedWindows = try values.decode([String].self, forKey: .closedWindows)
        closedTabs = try values.decodeIfPresent([String].self, forKey: .closedTabs) ?? []
        terminatedApps = try values.decode([String].self, forKey: .terminatedApps)
        skippedReasons = try values.decode([String].self, forKey: .skippedReasons)
    }
}

public extension DesktopWorkspaceSnapshot {
    var preExistingPIDs: Set<Int32> { Set(runningApps.map(\.pid)) }
    var preExistingBundleIDs: Set<String> { Set(runningApps.map(\.bundleID)) }
    var windowNumbersByPID: [Int32: Set<UInt32>] {
        Dictionary(grouping: windows, by: \.ownerPID).mapValues { Set($0.map(\.windowNumber)) }
    }
    var windowNumbersByBundleID: [String: Set<UInt32>] {
        Dictionary(grouping: windows, by: \.bundleID).mapValues { Set($0.map(\.windowNumber)) }
    }
}

public extension DesktopCleanupPlan {
    static func build(before: DesktopWorkspaceSnapshot, after: DesktopWorkspaceSnapshot,
                      observedBundleIDs: Set<String>, observedAppNames: Set<String>,
                      launchedAppNames: Set<String>, preserveBundleIDs: Set<String>,
                      openedURL: Bool = false, worked: WorkedWindows) -> Self {
        guard before.captureAvailable, after.captureAvailable else {
            return Self(windowsToClose: [], appsToTerminate: [], skippedReasons: ["window snapshot unavailable"])
        }
        let protected = preserveBundleIDs.union([
            "dev.danslab.zeus", "com.t3tools.t3code", "com.apple.loginwindow", "com.apple.dock",
            "com.apple.SystemUIServer", "com.apple.ControlCenter", "com.apple.WindowManager",
            "com.apple.NotificationCenter"
        ])
        let names = Set(observedAppNames.union(launchedAppNames).map { $0.lowercased() })
        let byPID = before.windowNumbersByPID
        let byBundle = before.windowNumbersByBundleID
        let pids = before.preExistingPIDs
        let bundles = before.preExistingBundleIDs
        let oldTabs = Dictionary(grouping: before.browserTabs, by: \.windowNumber)
        let currentTabs = Dictionary(grouping: after.browserTabs, by: \.windowNumber)
        var windows = [DesktopWindowSnapshot]()
        var tabs = [DesktopBrowserTabSnapshot]()
        var skipped = [String]()
        var touched = [RunningAppSnapshot]()
        var kept = Set<Int32>()
        for app in after.runningApps where !protected.contains(app.bundleID) {
            let observed = observedBundleIDs.contains(app.bundleID) || names.contains(app.appName.lowercased())
            let browser = browserBundleIDs.contains(app.bundleID)
            guard observed || (openedURL && browser) else { continue }
            let previousCount = windows.count + tabs.count
            // An app that ran before may also have a new window of the person's. If their window came first, Zeus may
            // have taken it for its own, so one window it cannot account for keeps all new ones open.
            let isNewApp = !pids.contains(app.pid) && !bundles.contains(app.bundleID)
            let isAmbiguous = !isNewApp && after.windows.contains { window in
                window.ownerPID == app.pid && window.windowNumber > 0 && !worked.contains(window)
                    && byPID[app.pid]?.contains(window.windowNumber) != true && byBundle[app.bundleID]?.contains(window.windowNumber) != true
            }
            for window in after.windows where window.ownerPID == app.pid && window.bundleID == app.bundleID {
                let number = window.windowNumber
                guard number > 0 else { continue }
                guard byPID[app.pid]?.contains(number) == true || byBundle[app.bundleID]?.contains(number) == true else {
                    if isNewApp, !worked.contains(window) {
                        // The person can open a window in an app that was not running before, too.
                        skipped.append("\(app.bundleID) #\(number) was not opened by Zeus")
                        kept.insert(app.pid)
                    } else if worked.contains(window) {
                        if isAmbiguous { skipped.append("\(app.bundleID) #\(number) may be the person's window") } else { windows.append(window) }
                    }
                    continue
                }
                guard browser, before.capturedTabWindowNumbers.contains(number),
                      after.capturedTabWindowNumbers.contains(number),
                      let old = oldTabs[number], let current = currentTabs[number],
                      !old.isEmpty, current.count > old.count,
                      (old + current).allSatisfy({ $0.ownerPID == app.pid && $0.bundleID == app.bundleID })
                else { continue }

                // Require every baseline tab title to be readable and remain accounted for; if a pre-existing tab
                // changed title or had an unreadable baseline title, skip conservatively so a user tab is never closed.
                guard old.allSatisfy({ !$0.normalizedTitle.isEmpty }) else {
                    skipped.append("\(app.bundleID) #\(number) unreadable baseline tab title")
                    continue
                }
                var remaining = Dictionary(grouping: old, by: \.normalizedTitle).mapValues(\.count)
                let unmatched = current.sorted { $0.index < $1.index }.filter { tab in
                    guard remaining[tab.normalizedTitle, default: 0] > 0 else { return true }
                    remaining[tab.normalizedTitle, default: 0] -= 1
                    return false
                }
                guard remaining.values.allSatisfy({ $0 == 0 }), unmatched.count == current.count - old.count else {
                    skipped.append("\(app.bundleID) #\(number) ambiguous tab changes")
                    continue
                }
                for tab in unmatched.reversed() {
                    if tab.normalizedTitle.isEmpty {
                        skipped.append("\(app.bundleID) #\(number) untitled tab")
                    } else if worked.contains(tab) {
                        tabs.append(tab)
                    }
                }
            }
            if observed || windows.count + tabs.count > previousCount { touched.append(app) }
        }
        let launched = Set(launchedAppNames.map { $0.lowercased() })
        let apps = touched.filter {
            $0.bundleID != "com.apple.finder" && !kept.contains($0.pid)
                && !pids.contains($0.pid)
                && !bundles.contains($0.bundleID)
                && (launched.contains($0.appName.lowercased()) || launched.contains($0.bundleID.lowercased()))
        }
        return Self(windowsToClose: windows, appsToTerminate: apps, tabsToClose: tabs, skippedReasons: skipped)
    }
}

public extension DesktopCleanupReport {
    var didMutateDesktop: Bool { !closedWindows.isEmpty || !closedTabs.isEmpty || !terminatedApps.isEmpty }
    var summary: String {
        let tabs = closedTabs.isEmpty ? "" : ", \(closedTabs.count) tabs"
        return "Desktop cleanup closed \(closedWindows.count) windows\(tabs) and terminated \(terminatedApps.count) apps."
            + (skippedReasons.isEmpty ? "" : " Skipped " + skippedReasons.joined(separator: ", "))
    }
}

public protocol DesktopCleanupManaging: Sendable {
    func captureSnapshot() -> DesktopWorkspaceSnapshot
    func performCleanup(before: DesktopWorkspaceSnapshot, observedBundleIDs: Set<String>,
                        observedAppNames: Set<String>, launchedAppNames: Set<String>,
                        preserveBundleIDs: Set<String>, openedURL: Bool, worked: WorkedWindows) -> DesktopCleanupReport
}

public struct NoOpDesktopCleanupManager: DesktopCleanupManaging {
    public init() {}
    public func captureSnapshot() -> DesktopWorkspaceSnapshot {
        .init(captureAvailable: false, runningApps: [], windows: [])
    }
    public func performCleanup(before: DesktopWorkspaceSnapshot, observedBundleIDs: Set<String>,
                               observedAppNames: Set<String>, launchedAppNames: Set<String>,
                               preserveBundleIDs: Set<String>, openedURL: Bool, worked: WorkedWindows) -> DesktopCleanupReport { .init() }
}

public struct LiveDesktopCleanupManager: DesktopCleanupManaging {
    private static let log = Logger(subsystem: "dev.danslab.zeus", category: "DesktopCleanup")

    public init() {}

    // Include hidden and minimized windows only in the protection set.
    public func captureSnapshot() -> DesktopWorkspaceSnapshot {
        snapshot(options: [.excludeDesktopElements])
    }

    private func snapshot(options: CGWindowListOption) -> DesktopWorkspaceSnapshot {
        let captured = Date()
        let apps = NSWorkspace.shared.runningApplications.compactMap { app -> RunningAppSnapshot? in
            guard app.activationPolicy == .regular, let id = app.bundleIdentifier else { return nil }
            return .init(pid: app.processIdentifier, bundleID: id, appName: app.localizedName ?? id)
        }
        let rows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]]
        let windows = (rows ?? []).compactMap { row -> DesktopWindowSnapshot? in
            guard (row[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let pid = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let number = (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  number > 0,
                  let app = apps.first(where: { $0.pid == pid }) else { return nil }
            return .init(windowNumber: number, ownerPID: pid,
                         title: row[kCGWindowName as String] as? String ?? "", bundleID: app.bundleID)
        }
        var tabs = [DesktopBrowserTabSnapshot]()
        var capturedNumbers = Set<UInt32>()
        let onScreenOnly = options.contains(.optionOnScreenOnly)
        for target in windows where DesktopCleanupPlan.browserBundleIDs.contains(target.bundleID) {
            guard let rows, let window = resolveAXWindow(for: target, rows: rows, onScreenOnly: onScreenOnly) else {
                Self.log.notice("Snapshot browser window #\(target.windowNumber) unresolved")
                continue
            }
            guard let elements = axTabs(in: window) else {
                Self.log.notice("Snapshot browser window #\(target.windowNumber) resolved, no tabs found")
                continue
            }
            let titles = elements.compactMap { tabTitle($0) }
            guard titles.count == elements.count else {
                Self.log.notice("Snapshot browser window #\(target.windowNumber) resolved, unreadable tab title, skipped")
                continue
            }
            Self.log.notice("Snapshot browser window #\(target.windowNumber) resolved, captured \(titles.count) tabs")
            capturedNumbers.insert(target.windowNumber)
            for (index, title) in titles.enumerated() {
                tabs.append(.init(windowNumber: target.windowNumber, ownerPID: target.ownerPID,
                                  bundleID: target.bundleID, index: index, title: title))
            }
        }
        return .init(capturedAt: captured, captureAvailable: rows != nil, runningApps: apps, windows: windows,
                     browserTabs: tabs, capturedTabWindowNumbers: capturedNumbers)
    }

    public func performCleanup(before: DesktopWorkspaceSnapshot, observedBundleIDs: Set<String>,
                               observedAppNames: Set<String>, launchedAppNames: Set<String>,
                               preserveBundleIDs: Set<String>, openedURL: Bool, worked: WorkedWindows) -> DesktopCleanupReport {
        let after = snapshot(options: [.optionOnScreenOnly, .excludeDesktopElements])
        let plan = DesktopCleanupPlan.build(before: before, after: after, observedBundleIDs: observedBundleIDs,
            observedAppNames: observedAppNames, launchedAppNames: launchedAppNames, preserveBundleIDs: preserveBundleIDs,
            openedURL: openedURL, worked: worked)
        var skipped = plan.skippedReasons
        var closed = [String]()
        var terminated = [String]()
        var keep = Set(before.windows.map(\.ownerPID))
        for window in plan.windowsToClose {
            let label = "\(window.bundleID) #\(window.windowNumber)"
            if let reason = close(window) {
                keep.insert(window.ownerPID)
                skipped.append("\(label) \(reason)")
            } else {
                closed.append(label)
            }
        }
        var closedTabs = [String]()
        for tab in plan.tabsToClose {
            let label = "\(tab.bundleID) tab \"\(tab.title)\""
            let baseline = before.browserTabs.filter { $0.windowNumber == tab.windowNumber }
            if let reason = close(tab, baseline: baseline) {
                skipped.append("\(label) \(reason)")
            } else {
                closedTabs.append(label)
            }
        }
        for app in plan.appsToTerminate where !keep.contains(app.pid) {
            guard let running = NSRunningApplication(processIdentifier: app.pid),
                  !running.isTerminated else { continue }
            // Never quit through a sheet, a hidden document or a failed close.
            let axApp = AXUIElementCreateApplication(app.pid)
            let hasNoWindows = confirmed {
                (attribute(axApp, kAXWindowsAttribute) as? [AXUIElement])?.isEmpty == true
            }
            guard running.bundleIdentifier == app.bundleID, hasNoWindows, running.terminate() else {
                skipped.append("\(app.appName) could not safely quit")
                continue
            }
            if confirmed({ running.isTerminated }) {
                terminated.append(app.appName)
            } else {
                skipped.append("\(app.appName) quit unconfirmed")
            }
        }
        return .init(closedWindows: closed, closedTabs: closedTabs, terminatedApps: terminated, skippedReasons: skipped)
    }

    // AX presses and graceful termination requests can succeed before the UI changes.
    private func confirmed(_ predicate: () -> Bool) -> Bool {
        for _ in 0..<25 {
            if predicate() { return true }
            Thread.sleep(forTimeInterval: 0.04)
        }
        return predicate()
    }

    private func attachedSheets(on window: AXUIElement) -> [AXUIElement] {
        var sheets: [AXUIElement] = []
        if let listed = attribute(window, "AXSheets") as? [AXUIElement] {
            for sheet in listed where !sheets.contains(where: { CFEqual($0, sheet) }) {
                sheets.append(sheet)
            }
        }
        if let children = attribute(window, kAXChildrenAttribute) as? [AXUIElement] {
            for child in children where attribute(child, kAXRoleAttribute) as? String == "AXSheet" {
                if !sheets.contains(where: { CFEqual($0, child) }) {
                    sheets.append(child)
                }
            }
        }
        return sheets
    }

    private func isWindowEdited(_ window: AXUIElement) -> Bool {
        if attribute(window, "AXEdited") as? Bool == true {
            return true
        }
        let children = attribute(window, kAXChildrenAttribute) as? [AXUIElement] ?? []
        return children.contains { child in
            guard attribute(child, kAXRoleAttribute) as? String == "AXMenuButton" else { return false }
            let title = (attribute(child, kAXTitleAttribute) as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return title.caseInsensitiveCompare("edited") == .orderedSame
        }
    }

    private func collectTextAreaValues(in window: AXUIElement) -> [String]? {
        let skippedRoles: Set<String> = [
            "AXSheet", "AXWebArea", "AXOutline", "AXTable", "AXList", "AXToolbar", "AXMenuBar",
        ]
        var values: [String] = []
        var incomplete = false
        func visit(_ element: AXUIElement, depth: Int) {
            guard !incomplete else { return }
            let childrenRes = attributeResult(element, kAXChildrenAttribute)
            let children: [AXUIElement]
            if childrenRes.error == .success {
                guard let typed = childrenRes.value as? [AXUIElement] else {
                    incomplete = true
                    return
                }
                children = typed
            } else if DesktopCleanupPlan.shouldTreatAXChildrenErrorAsLeaf(childrenRes.error) {
                return
            } else {
                incomplete = true
                return
            }
            if depth >= 5 {
                if !children.isEmpty { incomplete = true }
                return
            }
            for child in children {
                let roleRes = attributeResult(child, kAXRoleAttribute)
                guard roleRes.error == .success, let role = roleRes.value as? String else {
                    incomplete = true
                    return
                }
                if skippedRoles.contains(role) { continue }
                if role == "AXTextArea" {
                    let valRes = attributeResult(child, kAXValueAttribute)
                    guard valRes.error == .success, let text = valRes.value as? String else {
                        incomplete = true
                        return
                    }
                    values.append(text)
                } else {
                    visit(child, depth: depth + 1)
                }
                if incomplete { return }
            }
        }
        visit(window, depth: 0)
        guard !incomplete, !values.isEmpty else { return nil }
        return values
    }

    private func documentByteSizeIfBacked(on window: AXUIElement) -> (readable: Bool, size: Int64?) {
        let docRes = attributeResult(window, kAXDocumentAttribute)
        if DesktopCleanupPlan.isConfirmedAbsentAXAttribute(docRes.error) {
            return (true, nil)
        }
        guard docRes.error == .success, let rawDoc = docRes.value as? String else {
            return (false, nil)
        }
        let trimmed = rawDoc.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (true, nil) }
        guard let url = URL(string: trimmed), url.isFileURL else {
            return (false, nil)
        }
        let path = url.path
        guard FileManager.default.fileExists(atPath: path) else {
            return (true, nil)
        }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let number = attrs[.size] as? NSNumber else {
            return (false, nil)
        }
        return (true, number.int64Value)
    }

    private func collectSheetControls(
        in sheet: AXUIElement
    ) -> (complete: Bool, texts: [String], buttons: [(title: String, element: AXUIElement)]) {
        let skippedRoles: Set<String> = ["AXWebArea", "AXOutline", "AXTable", "AXList", "AXScrollArea"]
        var texts: [String] = []
        var buttons: [(title: String, element: AXUIElement)] = []
        var complete = true
        func visit(_ element: AXUIElement, depth: Int) {
            guard complete else { return }
            let childrenRes = attributeResult(element, kAXChildrenAttribute)
            let children: [AXUIElement]
            if childrenRes.error == .success {
                guard let typed = childrenRes.value as? [AXUIElement] else {
                    complete = false
                    return
                }
                children = typed
            } else if DesktopCleanupPlan.shouldTreatAXChildrenErrorAsLeaf(childrenRes.error) {
                return
            } else {
                complete = false
                return
            }
            if depth >= 6 {
                if !children.isEmpty { complete = false }
                return
            }
            for child in children {
                let roleRes = attributeResult(child, kAXRoleAttribute)
                guard roleRes.error == .success, let role = roleRes.value as? String else {
                    complete = false
                    return
                }
                if skippedRoles.contains(role) { continue }
                if role == "AXStaticText" {
                    let valRes = attributeResult(child, kAXValueAttribute)
                    let titleRes = attributeResult(child, kAXTitleAttribute)
                    let valOk = valRes.error == .success || DesktopCleanupPlan.isConfirmedAbsentAXAttribute(valRes.error)
                    let titleOk = titleRes.error == .success || DesktopCleanupPlan.isConfirmedAbsentAXAttribute(titleRes.error)
                    guard valOk, titleOk else {
                        complete = false
                        return
                    }
                    let val = (valRes.value as? String)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let title = (titleRes.value as? String)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let best = !val.isEmpty ? val : title
                    if !best.isEmpty { texts.append(best) }
                } else if role == "AXButton" {
                    let titleRes = attributeResult(child, kAXTitleAttribute)
                    let descRes = attributeResult(child, kAXDescriptionAttribute)
                    guard let best = DesktopCleanupPlan.classifySheetButtonLabel(
                        titleError: titleRes.error,
                        title: titleRes.value as? String,
                        descriptionError: descRes.error,
                        description: descRes.value as? String
                    ) else {
                        complete = false
                        return
                    }
                    buttons.append((title: best, element: child))
                } else {
                    visit(child, depth: depth + 1)
                }
                if !complete { return }
            }
        }
        visit(sheet, depth: 0)
        return (complete, texts, buttons)
    }

    private func isEmptyUntitledCandidate(_ window: AXUIElement, title: String) -> Bool {
        guard DesktopCleanupPlan.isUntitledDocumentTitle(title),
              let values = collectTextAreaValues(in: window),
              values.allSatisfy(\.isEmpty) else {
            return false
        }
        let doc = documentByteSizeIfBacked(on: window)
        return doc.readable && (doc.size ?? 0) == 0
    }

    private func dismissModalSheet(on window: AXUIElement) -> Bool {
        guard let sheet = attachedSheets(on: window).first else { return true }
        if let cancel = attribute(sheet, kAXCancelButtonAttribute),
           CFGetTypeID(cancel) == AXUIElementGetTypeID(),
           AXUIElementPerformAction(cancel as! AXUIElement, kAXPressAction as CFString) == .success {
            return confirmed { attachedSheets(on: window).isEmpty }
        }
        let controls = collectSheetControls(in: sheet)
        if let cancel = controls.buttons.first(where: { $0.title.caseInsensitiveCompare("cancel") == .orderedSame }),
           AXUIElementPerformAction(cancel.element, kAXPressAction as CFString) == .success {
            return confirmed { attachedSheets(on: window).isEmpty }
        }
        return false
    }

    private func discardEmptyUntitledSheetIfSafe(
        on window: AXUIElement,
        windowNumber: UInt32,
        fallbackTitle: String
    ) -> Bool {
        guard let sheet = attachedSheets(on: window).first else { return false }
        let liveTitle = (attribute(window, kAXTitleAttribute) as? String) ?? fallbackTitle
        guard let liveValues = collectTextAreaValues(in: window) else { return false }
        let liveDocument = documentByteSizeIfBacked(on: window)
        guard liveDocument.readable else { return false }
        let controls = collectSheetControls(in: sheet)
        guard controls.complete,
              DesktopCleanupPlan.canDiscardEmptyUntitledSaveSheet(
                  windowTitle: liveTitle,
                  textAreaValues: liveValues,
                  documentByteSize: liveDocument.size,
                  sheetTexts: controls.texts,
                  buttonTitles: controls.buttons.map(\.title)
              ),
              let deleteButton = controls.buttons.first(where: { $0.title.caseInsensitiveCompare("delete") == .orderedSame }) else {
            return false
        }
        let err = AXUIElementPerformAction(deleteButton.element, kAXPressAction as CFString)
        guard err == .success else {
            Self.log.notice("Empty untitled save-sheet delete press failed for window #\(windowNumber): AXError=\(err.rawValue)")
            return false
        }
        return confirmed {
            (CGWindowListCopyWindowInfo(.optionIncludingWindow, windowNumber) as? [[String: Any]])?.isEmpty == true
        }
    }

    private func attributeResult(_ element: AXUIElement, _ key: String) -> (error: AXError, value: CFTypeRef?) {
        AXUIElementSetMessagingTimeout(element, 0.25)
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, key as CFString, &value)
        if error == .success, let value {
            if CFGetTypeID(value) == AXUIElementGetTypeID() {
                AXUIElementSetMessagingTimeout(unsafeDowncast(value, to: AXUIElement.self), 0.25)
            } else if let array = value as? [AXUIElement] {
                for child in array {
                    AXUIElementSetMessagingTimeout(child, 0.25)
                }
            }
        }
        return (error, error == .success ? value : nil)
    }

    private func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        attributeResult(element, key).value
    }

    private func frame(_ window: AXUIElement) -> CGRect? {
        var point = CGPoint.zero
        var size = CGSize.zero
        guard let p = attribute(window, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = attribute(window, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID(),
              AXValueGetValue(p as! AXValue, .cgPoint, &point),
              AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }

    private func resolveAXWindow(for target: DesktopWindowSnapshot, rows: [[String: Any]], onScreenOnly: Bool = false) -> AXUIElement? {
        let pid = target.ownerPID
        guard NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == target.bundleID,
              let windows = attribute(AXUIElementCreateApplication(pid), kAXWindowsAttribute) as? [AXUIElement]
        else { return nil }
        // Require a one-to-one frame match, preferring exact titles for stacked windows.
        let matches = windows.filter { window in
            guard let bounds = frame(window) else { return false }
            let sameFrame = rows.filter { row in
                guard (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                      (row[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                      let dict = row[kCGWindowBounds as String] as? [String: Any] else { return false }
                return CGRect(dictionaryRepresentation: dict as CFDictionary) == bounds
            }
            let title = attribute(window, kAXTitleAttribute) as? String ?? ""
            let candidates: [[String: Any]]
            if sameFrame.count > 1 && !title.isEmpty {
                let exact = sameFrame.filter { ($0[kCGWindowName as String] as? String) == title }
                candidates = exact.count == 1 ? exact : sameFrame.filter {
                    DesktopCleanupPlan.windowTitlesMatch(cgName: $0[kCGWindowName as String] as? String ?? "",
                                                         axTitle: title)
                }
            } else {
                candidates = sameFrame
            }
            return candidates.count == 1 && AccessibilityInspector.resolveWindowNumber(
                ownerPID: pid, windowTitle: title, windowBounds: bounds, windowInfoList: candidates
            ) == target.windowNumber
        }
        if matches.count == 1 { return matches[0] }
        guard matches.count > 1 else { return nil }
        let targetCGName = (rows.first { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == target.windowNumber }?[kCGWindowName as String] as? String) ?? target.title
        let titles = matches.map { attribute($0, kAXTitleAttribute) as? String ?? "" }
        let minimized = matches.map { (attribute($0, kAXMinimizedAttribute) as? Bool) == true }
        return DesktopCleanupPlan.selectUniqueAXMatchIndex(
            targetCGName: targetCGName,
            candidateAXTitles: titles,
            candidateMinimized: minimized,
            onScreenOnly: onScreenOnly
        ).map { matches[$0] }
    }

    private func axTabs(in window: AXUIElement) -> [AXUIElement]? {
        var tabs = [AXUIElement]()
        func collect(_ element: AXUIElement, depth: Int, inTabGroup: Bool) {
            guard let role = attribute(element, kAXRoleAttribute) as? String, role != "AXWebArea" else { return }
            let groupedTab = inTabGroup && (role == "AXTab" || role == "AXRadioButton")
            if groupedTab || role == "AXTabButton" || attribute(element, kAXSubroleAttribute) as? String == "AXTabButton" {
                if !tabs.contains(where: { CFEqual($0, element) }) { tabs.append(element) }
                return
            }
            guard depth < 12,
                  let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] else { return }
            for child in children {
                collect(child, depth: depth + 1, inTabGroup: inTabGroup || role == "AXTabGroup")
            }
        }
        collect(window, depth: 0, inTabGroup: false)
        return tabs.isEmpty ? nil : tabs
    }

    private func tabTitle(_ tab: AXUIElement) -> String? {
        for key in [kAXTitleAttribute, kAXDescriptionAttribute] {
            if let title = (attribute(tab, key) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !title.isEmpty { return title }
        }
        return nil
    }

    private func requestTabClose(_ tab: AXUIElement, restoringSelectionFrom tabs: [AXUIElement]) -> Bool {
        func findCloseButton(_ element: AXUIElement, depth: Int) -> AXUIElement? {
            let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
            for child in children {
                let role = attribute(child, kAXRoleAttribute) as? String
                if role == "AXWebArea" { continue }
                if role == "AXButton" {
                    let isClose = attribute(child, kAXSubroleAttribute) as? String == "AXCloseButton"
                        || [kAXDescriptionAttribute, kAXTitleAttribute, "AXIdentifier"].contains {
                            (attribute(child, $0) as? String)?.localizedCaseInsensitiveContains("close") == true
                        }
                    if isClose { return child }
                } else if depth < 2, let nested = findCloseButton(child, depth: depth + 1) {
                    return nested
                }
            }
            return nil
        }
        if let closeButton = findCloseButton(tab, depth: 0),
           AXUIElementPerformAction(closeButton, kAXPressAction as CFString) == .success {
            return true
        }
        var actions: CFArray?
        let actionNames = AXUIElementCopyActionNames(tab, &actions) == .success ? (actions as? [String] ?? []) : []
        if actionNames.contains("AXClose"),
           AXUIElementPerformAction(tab, "AXClose" as CFString) == .success {
            return true
        }
        // Inactive Chrome tabs only materialize their Close AXButton once selected via AXPress.
        let previousSelected = tabs.first { candidate in
            !CFEqual(candidate, tab) && ((attribute(candidate, kAXValueAttribute) as? NSNumber)?.boolValue == true)
        }
        if actionNames.contains(kAXPressAction as String),
           AXUIElementPerformAction(tab, kAXPressAction as CFString) == .success {
            var revealedClose: AXUIElement?
            _ = confirmed {
                revealedClose = findCloseButton(tab, depth: 0)
                return revealedClose != nil
            }
            if let revealedClose,
               AXUIElementPerformAction(revealedClose, kAXPressAction as CFString) == .success {
                return true
            }
            if let previousSelected {
                _ = AXUIElementPerformAction(previousSelected, kAXPressAction as CFString)
            }
        }
        return false
    }

    private func close(_ target: DesktopBrowserTabSnapshot, baseline: [DesktopBrowserTabSnapshot]) -> String? {
        let snapshot = DesktopWindowSnapshot(windowNumber: target.windowNumber, ownerPID: target.ownerPID,
                                             title: "", bundleID: target.bundleID)
        guard let rows = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let window = resolveAXWindow(for: snapshot, rows: rows) else {
            Self.log.notice("Tab close in window #\(target.windowNumber) unresolved")
            return "tab unresolved"
        }
        guard let live = axTabs(in: window) else {
            Self.log.notice("Tab close in window #\(target.windowNumber) resolved, no tabs found")
            return "tab unresolved"
        }
        let liveCount = live.count
        Self.log.notice("Tab close in window #\(target.windowNumber) resolved, \(liveCount) live tabs, \(baseline.count) baseline")
        guard liveCount > 1, liveCount > baseline.count else { return "tab unresolved" }
        guard baseline.allSatisfy({ !$0.normalizedTitle.isEmpty }) else { return "unreadable baseline tab title" }

        // Verify every baseline tab title is still present live (a pre-existing tab may have renamed since planning).
        var liveRemaining = Dictionary(grouping: baseline, by: \.normalizedTitle).mapValues(\.count)
        let liveTitles = live.map { DesktopBrowserTabSnapshot.normalizeTitle(tabTitle($0) ?? "") }
        for liveTitle in liveTitles where liveRemaining[liveTitle, default: 0] > 0 {
            liveRemaining[liveTitle, default: 0] -= 1
        }
        guard liveRemaining.values.allSatisfy({ $0 == 0 }) else { return "ambiguous tab changes" }

        // If a duplicate disappeared since planning, never fall back to a protected copy.
        let title = target.normalizedTitle
        let matches = live.indices.filter { liveTitles[$0] == title }
        let protectedCount = baseline.filter { $0.normalizedTitle == title }.count
        let extras = matches.dropFirst(protectedCount)
        guard let index = extras.contains(target.index) ? target.index : extras.last else { return "tab unresolved" }
        guard requestTabClose(live[index], restoringSelectionFrom: live) else { return "tab close unavailable" }
        return confirmed { (axTabs(in: window)?.count ?? live.count) < live.count } ? nil : "tab close unconfirmed"
    }

    private func dismissOpenPanel(_ window: AXUIElement, windowNumber: UInt32) -> Bool {
        guard (attribute(window, "AXEdited") as? Bool) != true,
              (attribute(window, "AXSheets") as? [AXUIElement])?.isEmpty != false else {
            return false
        }
        let skippedRoles: Set<String> = ["AXWebArea", "AXOutline", "AXTable", "AXList", "AXScrollArea"]
        var buttonTitles: [String] = []
        var namedCancelButton: AXUIElement?
        func collectButtons(_ element: AXUIElement, depth: Int) {
            guard depth <= 6,
                  let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] else { return }
            for child in children {
                let role = attribute(child, kAXRoleAttribute) as? String ?? ""
                if skippedRoles.contains(role) { continue }
                if role == "AXButton" {
                    let title = (attribute(child, kAXTitleAttribute) as? String)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let desc = (attribute(child, kAXDescriptionAttribute) as? String)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let best = !title.isEmpty ? title : desc
                    if !best.isEmpty {
                        buttonTitles.append(best)
                        if best.caseInsensitiveCompare("cancel") == .orderedSame, namedCancelButton == nil {
                            namedCancelButton = child
                        }
                    }
                } else {
                    collectButtons(child, depth: depth + 1)
                }
            }
        }
        collectButtons(window, depth: 0)
        if let rawDefault = attribute(window, kAXDefaultButtonAttribute),
           CFGetTypeID(rawDefault) == AXUIElementGetTypeID() {
            let defaultBtn = rawDefault as! AXUIElement
            let title = (attribute(defaultBtn, kAXTitleAttribute) as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let desc = (attribute(defaultBtn, kAXDescriptionAttribute) as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let best = !title.isEmpty ? title : desc
            if !best.isEmpty {
                buttonTitles.append(best)
            }
        }
        let axCancelButton: AXUIElement? = {
            guard let raw = attribute(window, kAXCancelButtonAttribute),
                  CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
            return (raw as! AXUIElement)
        }()
        guard let cancelButton = axCancelButton ?? namedCancelButton,
              DesktopCleanupPlan.canCancelOpenPanelWindow(
                  buttonTitles: buttonTitles,
                  hasCancelButton: true,
                  isEdited: false
              ) else {
            return false
        }
        let err = AXUIElementPerformAction(cancelButton, kAXPressAction as CFString)
        guard err == .success else {
            Self.log.notice("Open panel cancel press failed for window #\(windowNumber): AXError=\(err.rawValue)")
            return false
        }
        return confirmed {
            (CGWindowListCopyWindowInfo(.optionIncludingWindow, windowNumber) as? [[String: Any]])?.isEmpty == true
        }
    }

    private func close(_ target: DesktopWindowSnapshot) -> String? {
        guard let rows = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return "unavailable" }
        if !rows.contains(where: { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == target.windowNumber }) {
            return nil
        }
        guard let window = resolveAXWindow(for: target, rows: rows) else { return "unresolved" }
        let subrole = attribute(window, kAXSubroleAttribute) as? String ?? ""
        if ["AXSheet", "AXDialog", "AXSystemDialog"].contains(subrole) {
            if subrole != "AXSheet",
               !isWindowEdited(window),
               dismissOpenPanel(window, windowNumber: target.windowNumber) {
                return nil
            }
            return "sheet/dialog"
        }
        let axTitle = (attribute(window, kAXTitleAttribute) as? String) ?? target.title
        let isCandidate = isEmptyUntitledCandidate(window, title: axTitle)
        if isWindowEdited(window), !isCandidate { return "unsaved changes" }
        if !attachedSheets(on: window).isEmpty {
            if isCandidate,
               discardEmptyUntitledSheetIfSafe(
                   on: window,
                   windowNumber: target.windowNumber,
                   fallbackTitle: axTitle
               ) {
                return nil
            }
            guard dismissModalSheet(on: window) else { return "has open sheet" }
        }
        var rawCloseButton: CFTypeRef?
        let closeAttrErr = AXUIElementCopyAttributeValue(window, kAXCloseButtonAttribute as CFString, &rawCloseButton)
        guard closeAttrErr == .success,
              let button = rawCloseButton,
              CFGetTypeID(button) == AXUIElementGetTypeID() else {
            Self.log.notice("Window #\(target.windowNumber) (\(target.bundleID), subrole=\(subrole)) missing AXCloseButton (AXError=\(closeAttrErr.rawValue))")
            if dismissOpenPanel(window, windowNumber: target.windowNumber) {
                return nil
            }
            return "close failed"
        }
        let closeButton = button as! AXUIElement
        if attribute(closeButton, kAXEnabledAttribute) as? Bool == false {
            Self.log.notice("Window #\(target.windowNumber) (\(target.bundleID), subrole=\(subrole)) AXCloseButton disabled")
            if dismissOpenPanel(window, windowNumber: target.windowNumber) {
                return nil
            }
            return "close disabled"
        }
        let pressErr = AXUIElementPerformAction(closeButton, kAXPressAction as CFString)
        guard pressErr == .success else {
            var hasSheet = !attachedSheets(on: window).isEmpty
            if !hasSheet && pressErr == .cannotComplete {
                for _ in 0..<3 {
                    Thread.sleep(forTimeInterval: 0.02)
                    if !attachedSheets(on: window).isEmpty {
                        hasSheet = true
                        break
                    }
                }
            }
            if hasSheet {
                if isCandidate,
                   discardEmptyUntitledSheetIfSafe(
                       on: window,
                       windowNumber: target.windowNumber,
                       fallbackTitle: axTitle
                   ) {
                    return nil
                }
                _ = dismissModalSheet(on: window)
                return "unsaved changes"
            }
            Self.log.notice("Window #\(target.windowNumber) (\(target.bundleID), subrole=\(subrole)) AXCloseButton press failed (AXError=\(pressErr.rawValue))")
            if dismissOpenPanel(window, windowNumber: target.windowNumber) {
                return nil
            }
            return "close failed"
        }
        var promptedToSave = false
        let closed = confirmed {
            let remaining = CGWindowListCopyWindowInfo(.optionIncludingWindow, target.windowNumber) as? [[String: Any]]
            if remaining?.isEmpty == true { return true }
            if !attachedSheets(on: window).isEmpty {
                promptedToSave = true
                return true
            }
            return false
        }
        if promptedToSave {
            if isCandidate,
               discardEmptyUntitledSheetIfSafe(
                   on: window,
                   windowNumber: target.windowNumber,
                   fallbackTitle: axTitle
               ) {
                return nil
            }
            _ = dismissModalSheet(on: window)
            return "unsaved changes"
        }
        return closed ? nil : "close unconfirmed"
    }
}
