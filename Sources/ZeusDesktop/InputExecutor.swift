import AppKit
import CoreGraphics
import Foundation
import ZeusCore

public enum InputExecutionError: Error, LocalizedError, Sendable {
    case accessibilityDenied
    case screenLocked
    case eventCreationFailed(String)
    case invalidHotkey(String)
    case appNotFound(String)
    case spotlightUnavailable
    /// Another app came to the front, so the rest was not sent.
    case targetLostFocus

    public var errorDescription: String? {
        switch self {
        case .targetLostFocus:
            "Another app came to the front, so the rest was not sent."
        case .accessibilityDenied:
            "Accessibility control permission is required to send clicks and keystrokes."
        case .screenLocked:
            "Desktop input is blocked while the macOS screen is locked."
        case let .eventCreationFailed(desc):
            "Failed to create synthetic input event: \(desc)"
        case let .invalidHotkey(key):
            "Unknown hotkey token: \(key)"
        case let .appNotFound(name):
            "Could not find application named \"\(name)\"."
        case .spotlightUnavailable:
            "Spotlight did not open, so nothing was typed."
        }
    }
}

public enum ScreenLockInspector {
    /// Checks only `CGSSessionScreenIsLocked` so headless CI runners without a console seat
    /// never false-positive as locked.
    public static func evaluateSessionDictionary(_ dict: [String: Any]?) -> Bool {
        guard let dict else { return false }
        if let locked = dict["CGSSessionScreenIsLocked"] as? Bool {
            return locked
        }
        if let lockedNum = dict["CGSSessionScreenIsLocked"] as? NSNumber {
            return lockedNum.boolValue
        }
        return false
    }

    public static func isScreenLocked() -> Bool {
        guard let cfDict = CGSessionCopyCurrentDictionary() else { return false }
        return evaluateSessionDictionary(cfDict as? [String: Any])
    }
}

/// A value snapshot of the general pasteboard, used to restore the user's
/// clipboard after Zeus injects temporary `paste` text.
public struct PasteboardSnapshot: Sendable {
    public struct Item: Sendable {
        public let data: [String: Data]
    }

    public let items: [Item]

    public init(items: [Item]) {
        self.items = items
    }

    public static func capture(from pasteboard: NSPasteboard) -> PasteboardSnapshot {
        let captured = (pasteboard.pasteboardItems ?? []).map { item -> Item in
            var values: [String: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    values[type.rawValue] = data
                }
            }
            return Item(data: values)
        }
        return PasteboardSnapshot(items: captured)
    }

    public func restore(to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        guard !items.isEmpty else { return }
        let objects = items.map { item -> NSPasteboardItem in
            let pasteboardItem = NSPasteboardItem()
            for (type, data) in item.data {
                pasteboardItem.setData(data, forType: NSPasteboard.PasteboardType(type))
            }
            return pasteboardItem
        }
        pasteboard.writeObjects(objects)
    }
}

public protocol DesktopInputDriver: Sendable {
    func move(to point: CGPoint) async throws
    func click(at point: CGPoint, button: MouseButton, clicks: Int) async throws
    func holdMouse(button: MouseButton) async throws
    func releaseMouse(button: MouseButton) async throws
    func releaseAllHeld() async
    func drag(from start: CGPoint, to end: CGPoint) async throws
    func drawPath(_ points: [CGPoint]) async throws
    func scroll(at point: CGPoint?, deltaX: Double, deltaY: Double) async throws
    func typeText(_ text: String, submit: Bool) async throws
    func hotkey(_ keys: [String]) async throws
    func openApp(_ name: String) async throws
    func openURL(_ urlString: String) async throws
    func spotlight(_ query: String) async throws
    func pasteText(_ text: String) async throws
    /// Zeus opened Spotlight, so keys belong to its panel and never to the app in front.
    var spotlightHasKeys: Bool { get }
}

public extension DesktopInputDriver {
    var spotlightHasKeys: Bool { false }

    func releaseAllHeld() async {}

    func drawPath(_ points: [CGPoint]) async throws {
        guard let first = points.first, points.count >= 2 else { return }
        try await move(to: first)
        try await holdMouse(button: .left)
        for pt in points.dropFirst() {
            try await move(to: pt)
        }
        try await releaseMouse(button: .left)
    }

    /// Skydive `spotlight "query"`: summon Spotlight, type the query, submit it.
    func spotlight(_ query: String) async throws {
        try await hotkey(["cmd", "space"])
        try await Task.sleep(for: .milliseconds(220))
        try await typeText(query, submit: true)
    }

    /// Skydive `paste "text"`: put text on the pasteboard, then Cmd+V into the focused field.
    func pasteText(_ text: String) async throws {
        await MainActor.run {
            let pasteboard = NSPasteboard.general
            pasteboard.prepareForNewContents(with: .currentHostOnly)
            let item = NSPasteboardItem()
            item.setString(text, forType: .string)
            item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
            item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
            pasteboard.writeObjects([item])
        }
        try await Task.sleep(for: .milliseconds(30))
        try await hotkey(["cmd", "v"])
    }
}

public final class CoreGraphicsInputDriver: DesktopInputDriver, @unchecked Sendable {
    public let mouseSpeed: MouseSpeed
    private let screenLockChecker: @Sendable () -> Bool
    private let accessibilityTrustChecker: @Sendable () -> Bool
    private let eventPoster: @Sendable (CGEvent) -> Void
    private let releaseSourceProvider: @Sendable () -> CGEventSource?
    private let releaseUpEventProvider: @Sendable (CGEventSource, CGEventType, CGPoint, CGMouseButton) -> CGEvent?
    private struct ActiveGestureState {
        let id: UUID
        let button: MouseButton
        let clickState: Int64
        let abortPoint: @Sendable () -> CGPoint
        var cancelRequested: Bool = false
        var downPosted: Bool = false
        var released: Bool = false
        var releaseFinished: Bool = false
        var releaseWaiters: [CheckedContinuation<Void, Never>] = []
        var task: Task<Void, Error>?
    }

    private let stateLock = NSLock()
    private let typingPostLock = NSLock()
    private var heldButton: MouseButton?
    private var failedReleaseButtons: Set<MouseButton> = []
    private var typingGeneration = 0
    /// Stays set when the panel turns out to be closed: until Zeus opens or clicks an app, keys meant
    /// for Spotlight would land in whatever is in front.
    private var isSpotlightExpected = false

    public var spotlightHasKeys: Bool { stateLock.withLock { isSpotlightExpected } }

    private func expectSpotlight(_ expected: Bool) { stateLock.withLock { isSpotlightExpected = expected } }

    /// Clicks, Return and Escape can all leave the panel open, so only seeing it closed gives the keys back.
    /// Being interrupted here is not an error: the click or key was already sent.
    private func releaseKeysOnceSpotlightCloses() async {
        if spotlightHasKeys, (try? await SpotlightPanel.waitUntilClosed()) == true { expectSpotlight(false) }
    }
    private var lastPointerLocation: CGPoint?
    /// Every click, drag or drawn path that is between its button-down and button-up, by id.
    /// One driver can serve several callers at once (all Remote Desktop clients share one), so
    /// each gesture keeps its own entry and sends its own button-up.
    private var activeGestures: [UUID: ActiveGestureState] = [:]
    private var _onBeforeGestureTaskStartForTesting: (@Sendable () async -> Void)?

    var onBeforeGestureTaskStartForTesting: (@Sendable () async -> Void)? {
        get { stateLock.withLock { _onBeforeGestureTaskStartForTesting } }
        set { stateLock.withLock { _onBeforeGestureTaskStartForTesting = newValue } }
    }

    /// - Parameters:
    ///   - accessibilityTrustChecker: whether this process may post input events.
    ///   - eventPoster: where tagged events go. Tests replace it to record events instead of
    ///     moving the real pointer.
    public convenience init(
        mouseSpeed: MouseSpeed = .instant,
        screenLockChecker: @escaping @Sendable () -> Bool = { ScreenLockInspector.isScreenLocked() },
        accessibilityTrustChecker: @escaping @Sendable () -> Bool = { AXIsProcessTrusted() },
        eventPoster: @escaping @Sendable (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) }
    ) {
        self.init(mouseSpeed: mouseSpeed, screenLockChecker: screenLockChecker,
                  accessibilityTrustChecker: accessibilityTrustChecker, eventPoster: eventPoster,
                  releaseSourceProvider: { CGEventSource(stateID: .hidSystemState) })
    }

    init(
        mouseSpeed: MouseSpeed = .instant,
        screenLockChecker: @escaping @Sendable () -> Bool,
        accessibilityTrustChecker: @escaping @Sendable () -> Bool,
        eventPoster: @escaping @Sendable (CGEvent) -> Void,
        releaseSourceProvider: @escaping @Sendable () -> CGEventSource?,
        releaseUpEventProvider: @escaping @Sendable (CGEventSource, CGEventType, CGPoint, CGMouseButton) -> CGEvent? = {
            CGEvent(mouseEventSource: $0, mouseType: $1, mouseCursorPosition: $2, mouseButton: $3)
        }
    ) {
        self.mouseSpeed = mouseSpeed
        self.screenLockChecker = screenLockChecker
        self.accessibilityTrustChecker = accessibilityTrustChecker
        self.eventPoster = eventPoster
        self.releaseSourceProvider = releaseSourceProvider
        self.releaseUpEventProvider = releaseUpEventProvider
    }

    var heldPointerButtonForTesting: MouseButton? {
        stateLock.withLock { heldButton }
    }

    func setHeldPointerButtonForTesting(_ button: MouseButton?) {
        stateLock.withLock { heldButton = button }
    }

    var failedReleaseButtonsForTesting: Set<MouseButton> {
        stateLock.withLock { failedReleaseButtons }
    }

    func setFailedReleaseButtonsForTesting(_ buttons: Set<MouseButton>) {
        stateLock.withLock { failedReleaseButtons = buttons }
    }

    public static func isCalculatorOrShortInput(_ text: String) -> Bool {
        guard !text.isEmpty, !text.contains("\n") else { return false }
        if text.count <= 32 {
            return true
        }
        let calculatorChars = CharacterSet(charactersIn: "0123456789+-*/=(),.% ")
        return text.unicodeScalars.allSatisfy { calculatorChars.contains($0) }
    }

    public static func isPureArithmeticExpression(_ text: String) -> Bool {
        guard !text.isEmpty, !text.contains("\n"), text.count <= 48 else { return false }
        let allowed = CharacterSet(charactersIn: "0123456789+-*/=.() %")
        guard text.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              text.unicodeScalars.contains(where: { $0.value >= 48 && $0.value <= 57 }) else {
            return false
        }
        if text.contains("+") || text.contains("*") || text.contains("/") {
            return true
        }
        guard text.contains("-") else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.wholeMatch(of: #/^\d{4}-\d{2}-\d{2}$/#) != nil
            || trimmed.wholeMatch(of: #/^\d{3,4}(?:-\d{3,4}){1,2}$/#) != nil {
            return false
        }
        return trimmed.contains(#/\d\s*-\s*\d/#)
    }

    public static func numericKeypadKeyCode(for scalar: UnicodeScalar) -> CGKeyCode? {
        switch scalar {
        case "0": 82
        case "1": 83
        case "2": 84
        case "3": 85
        case "4": 86
        case "5": 87
        case "6": 88
        case "7": 89
        case "8": 91
        case "9": 92
        case ".": 65
        case "*": 67
        case "+": 69
        case "/": 75
        case "-": 78
        case "=": 81
        default: nil
        }
    }

    public static func postHotkeySettleMilliseconds(for keys: [String]) -> Int {
        var normalized = Set<String>()
        var hasModifier = false
        for token in keys {
            switch token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "cmd", "command", "meta", "super", "⌘":
                normalized.insert("cmd")
                hasModifier = true
            case "shift", "⇧":
                normalized.insert("shift")
                hasModifier = true
            case "opt", "option", "alt", "⌥":
                normalized.insert("opt")
                hasModifier = true
            case "ctrl", "control", "⌃":
                normalized.insert("ctrl")
                hasModifier = true
            case let other:
                if !other.isEmpty { normalized.insert(other) }
            }
        }
        if normalized == ["cmd", "o"]
            || normalized == ["cmd", "shift", "g"]
            || normalized == ["cmd", "shift", "a"] {
            return 550
        }
        if normalized == ["cmd", "s"] {
            return 350
        }
        return hasModifier ? 25 : 0
    }

    /// Splits a line into UTF-16 event chunks without ever breaking surrogate pairs or grapheme
    /// clusters. When `preferPerCharacter` is true (short strings / Calculator expressions), each
    /// Swift `Character` is sent as its own event so apps that inspect only the first character
    /// receive the full input.
    public static func typingUTF16Chunks(for line: String, preferPerCharacter: Bool) -> [[UInt16]] {
        guard !line.isEmpty else { return [] }
        if preferPerCharacter {
            return line.map { Array(String($0).utf16) }
        }
        var chunks: [[UInt16]] = []
        var current: [UInt16] = []
        for ch in line {
            let units = Array(String(ch).utf16)
            if !current.isEmpty && current.count + units.count > 16 {
                chunks.append(current)
                current = []
            }
            current.append(contentsOf: units)
        }
        if !current.isEmpty {
            chunks.append(current)
        }
        return chunks
    }

    /// Generates cubic ease-out cursor approach waypoints and per-step sleep cadence.
    public static func glidePoints(
        from start: CGPoint,
        to end: CGPoint,
        speed: MouseSpeed
    ) -> (points: [CGPoint], stepDelayMs: Int) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let distance = hypot(dx, dy)
        guard speed != .instant, distance >= 12.0 else {
            return ([end], 0)
        }

        let steps: Int
        let delayMs: Int
        switch speed {
        case .instant:
            return ([end], 0)
        case .fast:
            steps = max(3, min(6, Int(ceil(distance / 160.0)) + 2))
            delayMs = 6
        case .natural:
            steps = max(6, min(14, Int(ceil(distance / 90.0)) + 3))
            delayMs = 9
        }

        var out: [CGPoint] = []
        out.reserveCapacity(steps)
        for i in 1...steps {
            if i == steps {
                out.append(end)
            } else {
                let t = Double(i) / Double(steps)
                let eased = 1.0 - pow(1.0 - t, 3.0)
                out.append(CGPoint(
                    x: start.x + dx * eased,
                    y: start.y + dy * eased
                ))
            }
        }
        return (out, delayMs)
    }

    private func readPointerState() -> (held: MouseButton?, last: CGPoint?) {
        stateLock.lock()
        defer { stateLock.unlock() }
        return (heldButton, lastPointerLocation)
    }

    private func writePointerState(held: MouseButton?? = nil, last: CGPoint? = nil) {
        stateLock.lock()
        if let held { heldButton = held }
        if let last { lastPointerLocation = last }
        stateLock.unlock()
    }

    public func move(to point: CGPoint) async throws {
        try ensureTrusted()
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            throw InputExecutionError.eventCreationFailed("move source")
        }
        let state = readPointerState()
        if let held = state.held {
            let start = state.last ?? CGEvent(source: nil)?.location ?? point
            try await interpolateDrag(
                from: start,
                to: point,
                button: held,
                stepDistance: 10.0,
                minSteps: 1,
                maxSteps: 12,
                delayMs: mouseSpeed == .natural ? 8 : 5,
                source: source
            )
            writePointerState(last: point)
            return
        }
        try await glidePointer(to: point, source: source)
        writePointerState(last: point)
    }

    private func glidePointer(to end: CGPoint, source: CGEventSource) async throws {
        let start = readPointerState().last ?? CGEvent(source: nil)?.location ?? end
        let glide = Self.glidePoints(from: start, to: end, speed: mouseSpeed)
        for (idx, waypoint) in glide.points.enumerated() {
            guard let evt = CGEvent(
                mouseEventSource: source,
                mouseType: .mouseMoved,
                mouseCursorPosition: waypoint,
                mouseButton: .left
            ) else {
                throw InputExecutionError.eventCreationFailed("move")
            }
            tagAndPost(evt)
            if glide.stepDelayMs > 0 && idx + 1 < glide.points.count {
                try await Task.sleep(for: .milliseconds(glide.stepDelayMs))
            }
        }
    }

    public func click(at point: CGPoint, button: MouseButton, clicks: Int) async throws {
        try ensureTrusted()
        await releaseRecordedHold()
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            throw InputExecutionError.eventCreationFailed("source")
        }

        // Move pointer cleanly before clicking; Zeus tags all synthetic events with zeusEventMagic
        // so hover visuals never trigger self-interruption.
        try await glidePointer(to: point, source: source)
        writePointerState(last: point)
        try await Task.sleep(for: .milliseconds(8))

        let downType: CGEventType = (button == .right) ? .rightMouseDown : .leftMouseDown
        let cgButton: CGMouseButton = (button == .right) ? .right : .left

        for clickIndex in 1...max(1, min(3, clicks)) {
            guard let down = CGEvent(mouseEventSource: source, mouseType: downType, mouseCursorPosition: point, mouseButton: cgButton) else {
                throw InputExecutionError.eventCreationFailed("click")
            }
            let clickState = Int64(clickIndex)
            down.setIntegerValueField(.mouseEventClickState, value: clickState)
            if clickIndex == 1 { try ClickCheck.run() }
            try await whileButtonDown(
                button,
                clickState: clickState,
                downEvent: down,
                source: source,
                completePoint: point,
                abortPoint: { point }
            ) {
                try await Task.sleep(for: .milliseconds(12))
            }
            if clickIndex < clicks {
                try await Task.sleep(for: .milliseconds(25))
            }
        }
        try await Task.sleep(for: .milliseconds(16))
        // A click in Spotlight's own field leaves it open; anywhere else closes it.
        await releaseKeysOnceSpotlightCloses()
    }

    public func holdMouse(button: MouseButton) async throws {
        try ensureTrusted()
        let state = readPointerState()
        if state.held == button {
            return
        }
        if state.held != nil {
            await releaseRecordedHold()
        }
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            throw InputExecutionError.eventCreationFailed("holdMouse source")
        }
        let point = state.last ?? CGEvent(source: nil)?.location ?? .zero
        let downType: CGEventType = (button == .right) ? .rightMouseDown : .leftMouseDown
        let cgButton: CGMouseButton = (button == .right) ? .right : .left
        guard let down = CGEvent(mouseEventSource: source, mouseType: downType, mouseCursorPosition: point, mouseButton: cgButton) else {
            throw InputExecutionError.eventCreationFailed("holdMouse")
        }
        down.setIntegerValueField(.mouseEventClickState, value: 1)
        down.setIntegerValueField(.mouseEventButtonNumber, value: button == .right ? 1 : 0)
        tagAndPost(down)
        writePointerState(held: .some(button), last: point)
        // Give drawing canvases (Freeform, Preview, Excalidraw) time to register pen touchdown.
        try await Task.sleep(for: .milliseconds(20))
    }

    public func releaseMouse(button: MouseButton) async throws {
        do {
            try ensureTrusted()
        } catch InputExecutionError.screenLocked {
            writePointerState(held: .some(nil))
            throw InputExecutionError.screenLocked
        }
        let state = readPointerState()
        let releaseBtn = state.held ?? button
        guard let source = releaseSourceProvider() else {
            writePointerState(held: .some(nil))
            _ = stateLock.withLock { failedReleaseButtons.insert(releaseBtn) }
            throw InputExecutionError.eventCreationFailed("releaseMouse source")
        }
        let point = state.last ?? CGEvent(source: nil)?.location ?? .zero
        let upType: CGEventType = (releaseBtn == .right) ? .rightMouseUp : .leftMouseUp
        let cgButton: CGMouseButton = (releaseBtn == .right) ? .right : .left
        guard let up = releaseUpEventProvider(source, upType, point, cgButton) else {
            writePointerState(held: .some(nil))
            _ = stateLock.withLock { failedReleaseButtons.insert(releaseBtn) }
            throw InputExecutionError.eventCreationFailed("releaseMouse")
        }
        up.setIntegerValueField(.mouseEventClickState, value: 1)
        up.setIntegerValueField(.mouseEventButtonNumber, value: releaseBtn == .right ? 1 : 0)
        tagAndPost(up)
        _ = stateLock.withLock { failedReleaseButtons.remove(releaseBtn) }
        writePointerState(held: .some(nil), last: point)
        try await Task.sleep(for: .milliseconds(14))
    }

    public func releaseAllHeld() async {
        let pendingGestures: [(id: UUID, downPosted: Bool, task: Task<Void, Error>?)] = typingPostLock.withLock {
            stateLock.withLock {
                typingGeneration &+= 1
                let pending = activeGestures.values.filter { !$0.released }
                activeGestures = activeGestures.mapValues { gesture in
                    guard !gesture.released else { return gesture }
                    var cancelled = gesture
                    cancelled.cancelRequested = true
                    return cancelled
                }
                return pending.map { (id: $0.id, downPosted: $0.downPosted, task: $0.task) }
            }
        }
        // Stop every running gesture first, then release them one by one.
        for gesture in pendingGestures {
            gesture.task?.cancel()
        }
        for gesture in pendingGestures {
            await releaseCancelledGesture(id: gesture.id, downPosted: gesture.downPosted, task: gesture.task)
        }
        await releaseRecordedHold()
        let failedButtons = stateLock.withLock { failedReleaseButtons }
        for button in failedButtons {
            guard let source = CGEventSource(stateID: .hidSystemState) else { break }
            let point = readPointerState().last ?? CGEvent(source: nil)?.location ?? .zero
            if postButtonUp(button, at: point, source: source) {
                _ = stateLock.withLock { failedReleaseButtons.remove(button) }
            }
        }
    }

    /// Releases the one button recorded as held: a `holdMouse` hold, or a button whose button-up
    /// could not be created. Unlike `releaseAllHeld()` it leaves running gestures alone, so a
    /// caller that starts a click, drag, hold or drawn path clears the hold without cutting
    /// short another caller's gesture on the same driver.
    private func releaseRecordedHold() async {
        guard let held = readPointerState().held else { return }
        do {
            try await releaseMouse(button: held)
        } catch {
            writePointerState(held: .some(nil))
        }
    }

    public func drag(from start: CGPoint, to end: CGPoint) async throws {
        try ensureTrusted()
        await releaseRecordedHold()
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            throw InputExecutionError.eventCreationFailed("drag source")
        }

        try await glidePointer(to: start, source: source)
        writePointerState(last: start)
        try await Task.sleep(for: .milliseconds(10))

        guard let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: start, mouseButton: .left) else {
            throw InputExecutionError.eventCreationFailed("drag down")
        }
        down.setIntegerValueField(.mouseEventClickState, value: 1)
        down.setIntegerValueField(.mouseEventButtonNumber, value: 0)
        // A drag that is cut short is released where it began, so nothing is dropped halfway.
        let naturalSpeed = mouseSpeed == .natural
        nonisolated(unsafe) let gestureSource = source
        try await whileButtonDown(
            .left,
            downEvent: down,
            source: source,
            completePoint: end,
            abortPoint: { start }
        ) {
            try await Task.sleep(for: .milliseconds(22))
            try await self.interpolateDrag(
                from: start,
                to: end,
                button: .left,
                stepDistance: 14.0,
                minSteps: 6,
                maxSteps: 16,
                delayMs: naturalSpeed ? 6 : 3,
                source: gestureSource
            )
        }
        try await Task.sleep(for: .milliseconds(14))
    }

    public func drawPath(_ points: [CGPoint]) async throws {
        guard points.count >= 2 else { return }
        try ensureTrusted()
        await releaseRecordedHold()
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            throw InputExecutionError.eventCreationFailed("drawPath source")
        }

        if let moveStart = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: points[0], mouseButton: .left) {
            tagAndPost(moveStart)
        }
        writePointerState(last: points[0])
        try await Task.sleep(for: .milliseconds(8))

        guard let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: points[0], mouseButton: .left) else {
            throw InputExecutionError.eventCreationFailed("drawPath down")
        }
        down.setIntegerValueField(.mouseEventClickState, value: 1)
        down.setIntegerValueField(.mouseEventButtonNumber, value: 0)

        // A stroke that is cut short ends at the last waypoint that was posted.
        nonisolated(unsafe) let gestureSource = source
        try await whileButtonDown(
            .left,
            downEvent: down,
            source: source,
            completePoint: points[points.count - 1],
            abortPoint: { self.readPointerState().last ?? points[0] }
        ) {
            try await Task.sleep(for: .milliseconds(18))
            var prev = points[0]
            for next in points.dropFirst() {
                try await self.interpolateDrag(
                    from: prev,
                    to: next,
                    button: .left,
                    stepDistance: 10.0,
                    minSteps: 1,
                    maxSteps: 6,
                    delayMs: 2,
                    source: gestureSource
                )
                prev = next
            }
        }
        try await Task.sleep(for: .milliseconds(14))
    }

    private func interpolateDrag(
        from start: CGPoint,
        to end: CGPoint,
        button: MouseButton,
        stepDistance: Double,
        minSteps: Int,
        maxSteps: Int,
        delayMs: Int,
        source: CGEventSource
    ) async throws {
        let distance = hypot(end.x - start.x, end.y - start.y)
        let steps = max(minSteps, min(maxSteps, Int(ceil(distance / max(1.0, stepDistance)))))
        let dragType: CGEventType = (button == .right) ? .rightMouseDragged : .leftMouseDragged
        let cgButton: CGMouseButton = (button == .right) ? .right : .left
        let buttonNum: Int64 = (button == .right) ? 1 : 0
        var prev = start

        for step in 1...steps {
            try Task.checkCancellation()
            let t = Double(step) / Double(steps)
            let pt = CGPoint(
                x: start.x + (end.x - start.x) * t,
                y: start.y + (end.y - start.y) * t
            )
            guard let evt = CGEvent(mouseEventSource: source, mouseType: dragType, mouseCursorPosition: pt, mouseButton: cgButton) else {
                throw InputExecutionError.eventCreationFailed("dragMove")
            }
            evt.setIntegerValueField(.mouseEventClickState, value: 1)
            evt.setIntegerValueField(.mouseEventButtonNumber, value: buttonNum)
            evt.setIntegerValueField(.mouseEventDeltaX, value: Int64((pt.x - prev.x).rounded()))
            evt.setIntegerValueField(.mouseEventDeltaY, value: Int64((pt.y - prev.y).rounded()))
            tagAndPost(evt)
            prev = pt
            // Recorded per waypoint, so a drag cut short is released where the pointer really is.
            writePointerState(last: pt)
            if delayMs > 0 {
                try await Task.sleep(for: .milliseconds(delayMs))
            }
        }
    }

    public func scroll(at point: CGPoint?, deltaX: Double, deltaY: Double) async throws {
        try ensureTrusted()
        if let point {
            try await move(to: point)
            try await Task.sleep(for: .milliseconds(15))
        }
        let safeDeltaY: Int32 = deltaY.isFinite ? Int32(max(-10_000.0, min(10_000.0, deltaY.rounded()))) : 0
        let safeDeltaX: Int32 = deltaX.isFinite ? Int32(max(-10_000.0, min(10_000.0, deltaX.rounded()))) : 0
        guard let source = CGEventSource(stateID: .hidSystemState),
              let event = CGEvent(
                  scrollWheelEvent2Source: source,
                  units: .pixel,
                  wheelCount: 2,
                  wheel1: safeDeltaY,
                  wheel2: safeDeltaX,
                  wheel3: 0
              ) else {
            throw InputExecutionError.eventCreationFailed("scroll")
        }
        tagAndPost(event)
    }

    public func typeText(_ text: String, submit: Bool) async throws {
        guard spotlightHasKeys else {
            let destination = KeyDestination.current()
            let check: @Sendable () throws -> Void = { try Self.requireFront(destination) }
            // Remote Desktop sends one key at a time, so only text that is submitted is known to be complete.
            guard submit, !text.contains(where: \.isNewline) else { return try await typeText(text, submit: submit, check: check) }
            let generation = stateLock.withLock { typingGeneration }
            try await typeText(text, submit: false, generation: generation, check: check)
            try await Task.sleep(for: .milliseconds(25))
            guard stateLock.withLock({ typingGeneration == generation }) else { throw CancellationError() }
            if SaveNameField.selectWrongName(typed: text, pid: destination) {
                try await typeText(text, submit: false, generation: generation, check: check)
            }
            return try await typeText("", submit: true, generation: generation, check: check)
        }
        // Spotlight takes one line, and its first Return opens the result. Further lines would have nowhere
        // to go, so such a text is refused before any of it is sent.
        let query = text.prefix { !$0.isNewline }
        let rest = text[query.endIndex...]
        guard rest.allSatisfy(\.isNewline) else { throw InputExecutionError.spotlightUnavailable }
        let submitsQuery = submit || !rest.isEmpty
        try await SpotlightPanel.waitUntilOpen()
        try await typeText(String(query), submit: submitsQuery, check: SpotlightPanel.requireOpen)
        if submitsQuery { await releaseKeysOnceSpotlightCloses() }
    }

    private static func requireFront(_ pid: Int32?) throws {
        guard pid == KeyDestination.frontPID() else { throw InputExecutionError.targetLostFocus }
    }

    /// `check` runs before every keystroke: the person can close Spotlight, or an app can come forward,
    /// at any moment, and the rest would land in the wrong window.
    /// `generation`: the typing this continues, which a pause may have ended since.
    private func typeText(_ text: String, submit: Bool, generation started: Int? = nil, check: @Sendable () throws -> Void) async throws {
        try ensureTrusted()
        let generation = started ?? stateLock.withLock { typingGeneration }
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            throw InputExecutionError.eventCreationFailed("typeText source")
        }

        // Send lines separated by explicit Return key events. Short strings and Calculator-style
        // numeric/operator input emit one grapheme cluster per event so non-textbox apps receive
        // every character; longer prose groups up to 16 UTF-16 units without splitting graphemes.
        let arithmetic = Self.isPureArithmeticExpression(text)
        let perChar = arithmetic || Self.isCalculatorOrShortInput(text)
        let delayMs = arithmetic ? 15 : (perChar ? 6 : 12)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        for (lineIdx, line) in lines.enumerated() {
            let chunks = Self.typingUTF16Chunks(for: String(line), preferPerCharacter: perChar)
            for var chunk in chunks {
                let mappedKey: CGKeyCode? = (arithmetic && chunk.count == 1)
                    ? UnicodeScalar(chunk[0]).flatMap(Self.numericKeypadKeyCode(for:))
                    : nil
                guard let down = CGEvent(keyboardEventSource: source, virtualKey: mappedKey ?? 0, keyDown: true),
                      let up = CGEvent(keyboardEventSource: source, virtualKey: mappedKey ?? 0, keyDown: false) else {
                    throw InputExecutionError.eventCreationFailed("unicode key")
                }
                down.flags = mappedKey != nil ? [.maskNumericPad] : []
                up.flags = mappedKey != nil ? [.maskNumericPad] : []
                down.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
                up.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
                try check()
                try typingPostLock.withLock {
                    guard stateLock.withLock({ typingGeneration == generation }) else {
                        throw CancellationError()
                    }
                    tagAndPost(down)
                    tagAndPost(up)
                }
                try await Task.sleep(for: .milliseconds(delayMs))
            }
            if lineIdx < lines.count - 1 {
                try check()
                guard stateLock.withLock({ typingGeneration == generation }) else { throw CancellationError() }
                try await pressVirtualKey(36, flags: [], source: source)
            }
        }

        if submit {
            guard stateLock.withLock({ typingGeneration == generation }) else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(25))
            guard stateLock.withLock({ typingGeneration == generation }) else { throw CancellationError() }
            try check()
            do { try await pressVirtualKey(36, flags: [], source: source) } catch is CancellationError {
                // Return was already down, so the text is submitted; reporting it as cut short would invite a repeat.
            }
        }
    }

    public func hotkey(_ keys: [String]) async throws { try await hotkey(keys, summonsSpotlight: false) }

    /// `summonsSpotlight`: the person may have given Spotlight another shortcut than Cmd+Space.
    private func hotkey(_ keys: [String], summonsSpotlight: Bool) async throws {
        try ensureTrusted()
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            throw InputExecutionError.eventCreationFailed("hotkey source")
        }

        var flags: CGEventFlags = []
        var primaryKey: CGKeyCode?

        for token in keys {
            let normalized = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            switch normalized {
            case "cmd", "command", "meta", "super", "⌘":
                flags.insert(.maskCommand)
            case "shift", "⇧":
                flags.insert(.maskShift)
            case "opt", "option", "alt", "⌥":
                flags.insert(.maskAlternate)
            case "ctrl", "control", "⌃":
                flags.insert(.maskControl)
            case "fn":
                flags.insert(.maskSecondaryFn)
            default:
                guard primaryKey == nil else {
                    throw InputExecutionError.invalidHotkey(keys.joined(separator: "+"))
                }
                guard let code = Self.keyCodeMap[normalized] else {
                    throw InputExecutionError.invalidHotkey(token)
                }
                primaryKey = code
            }
        }

        guard let keyCode = primaryKey else {
            throw InputExecutionError.invalidHotkey(keys.joined(separator: "+"))
        }
        let isReturn = keyCode == 36 || keyCode == 76
        let opensSpotlight = summonsSpotlight || (keyCode == 49 && flags == .maskCommand)
        if opensSpotlight {
            // Set first: if this is cut short, the shortcut may already have been sent.
            expectSpotlight(true)
            if SpotlightPanel.isOpen() {
                // The person may have opened it. The shortcut would close it and send the query to the app
                // beneath, so what is typed there is replaced instead; Escape closes it.
                try await pressVirtualKey(0, flags: .maskCommand, source: source)
            } else {
                try await pressVirtualKey(keyCode, flags: flags, source: source)
            }
        } else if spotlightHasKeys {
            try await SpotlightPanel.waitUntilOpen()
            try await pressVirtualKey(keyCode, flags: flags, source: source)
            if isReturn || keyCode == 53 { await releaseKeysOnceSpotlightCloses() }
        } else {
            if let destination = KeyDestination.pid { try Self.requireFront(destination) }
            try await pressVirtualKey(keyCode, flags: flags, source: source)
        }
        let extraMs = Self.postHotkeySettleMilliseconds(for: keys) - (flags.isEmpty ? 0 : 25)
        if extraMs > 0 {
            try await Task.sleep(for: .milliseconds(extraMs))
        }
    }

    /// Skydive `spotlight "query"`: summon Spotlight without colliding with
    /// Zeus's own global hotkeys, then type and submit the query.
    public func spotlight(_ query: String) async throws {
        try ensureTrusted()
        let wasOpen = SpotlightPanel.isOpen()
        expectSpotlight(true)
        if wasOpen {
            // Its shortcut would close it; replace whatever was typed there instead.
            try await hotkey(["cmd", "a"])
        } else if let tokens = SpotlightShortcutResolver.panelTokens() {
            try await hotkey(tokens, summonsSpotlight: true)
        } else {
            let spotlightApp = URL(fileURLWithPath: "/System/Library/CoreServices/Spotlight.app")
            if FileManager.default.fileExists(atPath: spotlightApp.path) {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                _ = try? await NSWorkspace.shared.openApplication(
                    at: spotlightApp,
                    configuration: configuration
                )
            } else {
                try await hotkey(["cmd", "space"])
            }
        }
        try await SpotlightPanel.waitUntilOpen()
        // The panel is drawn slightly before its field accepts keys.
        try await Task.sleep(for: .milliseconds(120))
        guard SpotlightPanel.isOpen() else { throw InputExecutionError.spotlightUnavailable }
        try await typeText(query, submit: true, check: SpotlightPanel.requireOpen)
        await releaseKeysOnceSpotlightCloses()
    }

    /// Skydive `paste "text"`: put text on the pasteboard, press Cmd+V, then
    /// restore the user's previous clipboard contents.
    public func pasteText(_ text: String) async throws {
        try ensureTrusted()
        let snapshot = await MainActor.run {
            PasteboardSnapshot.capture(from: NSPasteboard.general)
        }
        await MainActor.run {
            let pasteboard = NSPasteboard.general
            pasteboard.prepareForNewContents(with: .currentHostOnly)
            let item = NSPasteboardItem()
            item.setString(text, forType: .string)
            item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
            item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
            pasteboard.writeObjects([item])
        }
        do {
            try await Task.sleep(for: .milliseconds(30))
            try await hotkey(["cmd", "v"])
            try await Task.sleep(for: .milliseconds(140))
        } catch {
            await MainActor.run {
                snapshot.restore(to: NSPasteboard.general)
            }
            throw error
        }
        await MainActor.run {
            snapshot.restore(to: NSPasteboard.general)
        }
    }

    public func openApp(_ name: String) async throws {
        try await launchApp(name)
        expectSpotlight(false)
    }

    private func launchApp(_ name: String) async throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let runningMatch = await MainActor.run {
            NSWorkspace.shared.runningApplications.first {
                ($0.localizedName ?? "").caseInsensitiveCompare(trimmed) == .orderedSame ||
                ($0.bundleIdentifier ?? "").caseInsensitiveCompare(trimmed) == .orderedSame
            }
        }
        if let app = runningMatch {
            if let bundleURL = app.bundleURL {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                _ = try await NSWorkspace.shared.openApplication(at: bundleURL, configuration: config)
            } else {
                guard await MainActor.run(body: { app.activate() }) else {
                    throw InputExecutionError.eventCreationFailed("Could not bring \(trimmed) forward")
                }
            }
            return
        }

        if let url = Self.locateApplicationURL(named: trimmed) {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
            return
        }

        if let bundleURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: trimmed) {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            _ = try await NSWorkspace.shared.openApplication(at: bundleURL, configuration: config)
            return
        }

        // This very app, not another one of the same name that happens to run.
        if let url = Self.closestInstalledApp(to: trimmed) {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
            return
        }

        throw InputExecutionError.appNotFound(name)
    }

    public static func validatedOpenURL(_ urlString: String) -> URL? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else { return nil }
        if SafetyGate.isSafeSpotifyURI(trimmed) {
            return url
        }
        if let folder = StandardFolder(link: trimmed) { return folder.url }
        guard let scheme = url.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              url.host != nil else {
            return nil
        }
        return url
    }

    public func openURL(_ urlString: String) async throws {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = Self.validatedOpenURL(trimmed) else {
            throw InputExecutionError.eventCreationFailed("Unsupported or unsafe URL scheme: \(urlString)")
        }
        let opened = await MainActor.run { NSWorkspace.shared.open(url) }
        if !opened {
            throw InputExecutionError.eventCreationFailed("Could not open URL \(trimmed)")
        }
        expectSpotlight(false)
    }

    // MARK: - Helpers

    private func ensureTrusted() throws {
        if screenLockChecker() {
            throw InputExecutionError.screenLocked
        }
        guard accessibilityTrustChecker() else {
            throw InputExecutionError.accessibilityDenied
        }
    }

    private func tagAndPost(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: zeusEventMagic)
        eventPoster(event)
    }

    /// Posts the button-up that ends a click, drag or drawn path. Synchronous on purpose: it
    /// has to run from a `catch` after the task was cancelled, where nothing may suspend.
    /// Returns `false` when the event could not be created; only then is the button recorded
    /// as held, so `releaseAllHeld()` can still release it.
    @discardableResult
    private func postButtonUp(_ button: MouseButton, at point: CGPoint, clickState: Int64 = 1, source: CGEventSource) -> Bool {
        let upType: CGEventType = (button == .right) ? .rightMouseUp : .leftMouseUp
        let cgButton: CGMouseButton = (button == .right) ? .right : .left
        guard let up = CGEvent(mouseEventSource: source, mouseType: upType, mouseCursorPosition: point, mouseButton: cgButton) else {
            _ = stateLock.withLock { failedReleaseButtons.insert(button) }
            return false
        }
        up.setIntegerValueField(.mouseEventClickState, value: clickState)
        up.setIntegerValueField(.mouseEventButtonNumber, value: button == .right ? 1 : 0)
        tagAndPost(up)
        _ = stateLock.withLock { failedReleaseButtons.remove(button) }
        writePointerState(last: point)
        return true
    }

    /// Ends one gesture for `releaseAllHeld()`, which has already asked it to stop: waits for its
    /// body to finish, then posts the button-up unless the gesture has posted it itself.
    private func releaseCancelledGesture(id: UUID, downPosted: Bool, task: Task<Void, Error>?) async {
        if let task {
            _ = await task.result
        } else if !downPosted {
            // The release arrived while the mouse-down was being posted: whileButtonDown sees
            // cancelRequested right after tagAndPost returns, skips body() and posts the
            // matching button-up itself.
            await waitForGestureRelease(id: id)
            return
        }
        guard let claimed = claimGestureRelease(id: id) else {
            await waitForGestureRelease(id: id)
            return
        }
        if let source = CGEventSource(stateID: .hidSystemState) {
            postButtonUp(claimed.button, at: claimed.abortPoint(), clickState: claimed.clickState, source: source)
        } else {
            writePointerState(held: .some(claimed.button))
        }
        completeGestureRelease(id: id)
    }

    private func claimGestureRelease(id: UUID) -> (button: MouseButton, clickState: Int64, abortPoint: @Sendable () -> CGPoint)? {
        stateLock.withLock {
            guard var gesture = activeGestures[id], !gesture.released else {
                return nil
            }
            gesture.released = true
            activeGestures[id] = gesture
            return (gesture.button, gesture.clickState, gesture.abortPoint)
        }
    }

    private func completeGestureRelease(id: UUID) {
        let waiters: [CheckedContinuation<Void, Never>] = stateLock.withLock {
            guard var gesture = activeGestures[id] else { return [] }
            gesture.releaseFinished = true
            let pending = gesture.releaseWaiters
            gesture.releaseWaiters.removeAll()
            activeGestures[id] = gesture
            return pending
        }
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func waitForGestureRelease(id: UUID) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumeImmediately: Bool = stateLock.withLock {
                guard var gesture = activeGestures[id], !gesture.releaseFinished else {
                    return true
                }
                gesture.releaseWaiters.append(continuation)
                activeGestures[id] = gesture
                return false
            }
            if resumeImmediately {
                continuation.resume()
            }
        }
    }

    private func beginGestureBody(id: UUID) -> Bool {
        stateLock.withLock {
            guard let gesture = activeGestures[id],
                  !gesture.cancelRequested,
                  !gesture.released else {
                return false
            }
            return true
        }
    }

    private func finishGesture(id: UUID) {
        let waiters: [CheckedContinuation<Void, Never>] = stateLock.withLock {
            activeGestures.removeValue(forKey: id)?.releaseWaiters ?? []
        }
        for waiter in waiters {
            waiter.resume()
        }
    }

    /// Runs `body` while `button` is down. Coordinates cancellation, normal completion and
    /// `releaseAllHeld()` through a shared atomic release claim so exactly one button-up is
    /// posted and no further drag waypoints run after an emergency release.
    ///
    /// The button stays the gesture's own: it is not recorded as a hold, so a concurrent `move`
    /// is never turned into a drag; only if the up event cannot be created is it marked held.
    /// Each gesture has its own entry in `activeGestures`, so a second caller on the same driver
    /// neither takes over this gesture's release nor loses its own.
    private func whileButtonDown(
        _ button: MouseButton,
        clickState: Int64 = 1,
        downEvent: CGEvent,
        source: CGEventSource,
        completePoint: CGPoint,
        abortPoint: @escaping @Sendable () -> CGPoint,
        _ body: @escaping @Sendable () async throws -> Void
    ) async throws {
        if Task.isCancelled {
            throw CancellationError()
        }
        let gestureID = UUID()
        stateLock.withLock {
            activeGestures[gestureID] = ActiveGestureState(
                id: gestureID,
                button: button,
                clickState: clickState,
                abortPoint: abortPoint,
                cancelRequested: false,
                downPosted: false,
                released: false,
                task: nil
            )
        }
        defer { finishGesture(id: gestureID) }
        // Post mouse-down outside stateLock so eventPoster callbacks may safely inspect driver
        // state or trigger releaseAllHeld() without deadlocking.
        tagAndPost(downEvent)
        let alreadyCancelled: Bool = stateLock.withLock {
            guard var gesture = activeGestures[gestureID] else { return true }
            gesture.downPosted = true
            activeGestures[gestureID] = gesture
            return gesture.cancelRequested
        }
        if alreadyCancelled || Task.isCancelled {
            if claimGestureRelease(id: gestureID) != nil {
                postButtonUp(button, at: abortPoint(), clickState: clickState, source: source)
                completeGestureRelease(id: gestureID)
            } else {
                await waitForGestureRelease(id: gestureID)
            }
            throw CancellationError()
        }
        if let hook = onBeforeGestureTaskStartForTesting {
            await hook()
        }
        let startedTask: Task<Void, Error>? = stateLock.withLock {
            guard var gesture = activeGestures[gestureID],
                  !gesture.cancelRequested,
                  !gesture.released else {
                return nil
            }
            let task = Task {
                guard self.beginGestureBody(id: gestureID) else {
                    throw CancellationError()
                }
                try await body()
            }
            gesture.task = task
            activeGestures[gestureID] = gesture
            return task
        }
        guard let gestureTask = startedTask else {
            if claimGestureRelease(id: gestureID) != nil {
                postButtonUp(button, at: abortPoint(), clickState: clickState, source: source)
                completeGestureRelease(id: gestureID)
            } else {
                await waitForGestureRelease(id: gestureID)
            }
            throw CancellationError()
        }
        do {
            try await withTaskCancellationHandler {
                try await gestureTask.value
            } onCancel: {
                gestureTask.cancel()
            }
        } catch {
            if claimGestureRelease(id: gestureID) != nil {
                postButtonUp(button, at: abortPoint(), clickState: clickState, source: source)
                completeGestureRelease(id: gestureID)
            } else {
                await waitForGestureRelease(id: gestureID)
            }
            throw error
        }
        guard claimGestureRelease(id: gestureID) != nil else {
            await waitForGestureRelease(id: gestureID)
            throw CancellationError()
        }
        let posted = postButtonUp(button, at: completePoint, clickState: clickState, source: source)
        completeGestureRelease(id: gestureID)
        guard posted else {
            throw InputExecutionError.eventCreationFailed("button up")
        }
    }

    private func pressVirtualKey(_ keyCode: CGKeyCode, flags: CGEventFlags, source: CGEventSource) async throws {
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            throw InputExecutionError.eventCreationFailed("key \(keyCode)")
        }
        down.flags = flags
        up.flags = flags
        let release = try flags.isEmpty ? nil : Self.modifierRelease(source: source)
        tagAndPost(down)
        do {
            // Cancelled mid-press: the keys are still released, or they stay down system-wide.
            defer {
                tagAndPost(up)
                if let release { tagAndPost(release) }
            }
            try await Task.sleep(for: .milliseconds(16))
        }
        if !flags.isEmpty {
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    /// macOS keeps the modifiers of the last key event as held. Without this, a click or key sent after
    /// Cmd+0 arrived as Cmd+click or Cmd+Return.
    private static func modifierRelease(source: CGEventSource) throws -> CGEvent {
        let leftCommand: CGKeyCode = 55
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: leftCommand, keyDown: false) else {
            throw InputExecutionError.eventCreationFailed("modifier release")
        }
        event.type = .flagsChanged
        event.flags = []
        return event
    }

    /// The app's bundle ID, or nil when it is not installed under that name.
    public static func bundleID(ofApp name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let running = NSWorkspace.shared.runningApplications.first {
            ($0.localizedName ?? "").caseInsensitiveCompare(trimmed) == .orderedSame
                || ($0.bundleIdentifier ?? "").caseInsensitiveCompare(trimmed) == .orderedSame
        }
        if let id = running?.bundleIdentifier { return id }
        if let url = locateApplicationURL(named: trimmed) { return Bundle(url: url)?.bundleIdentifier }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: trimmed) == nil ? nil : trimmed
    }

    /// "Antigravity" for "Antigravity IDE", "Chrome" for "Google Chrome": the one name that begins or ends with these words.
    static func closestAppName(to name: String, among apps: [String]) -> String? {
        let wanted = name.lowercased().split(whereSeparator: \.isWhitespace)
        guard name.count >= shortestAppName else { return nil }
        if let same = apps.first(where: { $0.lowercased().split(whereSeparator: \.isWhitespace) == wanted }) { return same }
        let fitting = Set(apps.filter {
            let words = $0.lowercased().split(whereSeparator: \.isWhitespace)
            // "Foo" is never "Uninstall Foo" or "Foo Uninstaller".
            guard words.allSatisfy({ !setupWords.contains(String($0)) || wanted.contains($0) }) else { return false }
            return words.starts(with: wanted) || words.reversed().starts(with: wanted.reversed())
        })
        return fitting.count == 1 ? fitting.first : nil
    }

    private static let setupWords: Set<String> = ["install", "uninstall", "uninstaller", "installer", "remover", "remove", "updater", "update", "setup"]
    /// "App" or "IDE" could be anything.
    private static let shortestAppName = 4

    public static func bundleID(ofShortAppName name: String) -> String? {
        closestInstalledApp(to: name.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { Bundle(url: $0)?.bundleIdentifier }
    }

    static func closestInstalledApp(to name: String, environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        let apps = applicationFolders(environment: environment).flatMap { root in
            ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).filter { $0.hasSuffix(".app") }
                .map { (name: String($0.dropLast(4)), url: URL(fileURLWithPath: root).appendingPathComponent($0)) }
        }
        guard let found = closestAppName(to: name, among: apps.map(\.name)) else { return nil }
        let same = apps.filter { $0.name == found }.map(\.url)
        // Two copies of one app are the same app; two apps of one name are not.
        return Set(same.map { Bundle(url: $0)?.bundleIdentifier ?? $0.resolvingSymlinksInPath().path }).count == 1 ? same.first : nil
    }

    public static func locateApplicationURL(
        named name: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.contains(".."),
              !trimmed.contains("\0") else {
            return nil
        }
        let appFilename = trimmed.lowercased().hasSuffix(".app") ? trimmed : "\(trimmed).app"
        for root in applicationFolders(environment: environment) {
            let candidate = URL(fileURLWithPath: root).appendingPathComponent(appFilename)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    static func applicationFolders(environment: [String: String]) -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
        let known = ["/Applications", "/System/Applications", "/System/Applications/Utilities", home]
        let extra = (environment["ZEUS_EXTRA_APP_DIRS"] ?? "").split(separator: ":").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        return extra.reduce(known) { $1.isEmpty || $0.contains($1) ? $0 : $0 + [$1] }
    }

    private static let keyCodeMap: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19,
        "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28,
        "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "enter": 36, "return": 36,
        "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45,
        "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50, "backspace": 51, "delete": 51,
        "esc": 53, "escape": 53,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97,
        "f7": 98, "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
        "left": 123, "right": 124, "down": 125, "up": 126,
        "f13": 105, "f14": 107, "f15": 113, "forwarddelete": 117,
        "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
    ]

    /// Public lookup used by remote-desktop key input and other external drivers.
    public static func keyCode(for token: String) -> CGKeyCode? {
        keyCodeMap[token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()]
    }
}

public actor DryRunInputDriver: DesktopInputDriver {
    public private(set) var recordedOperations: [String] = []
    private var heldButton: MouseButton?

    public init() {}

    public func move(to point: CGPoint) async throws {
        if let heldButton {
            recordedOperations.append("dragMove(\(Int(point.x)), \(Int(point.y)), \(heldButton.rawValue))")
        } else {
            recordedOperations.append("move(\(Int(point.x)), \(Int(point.y)))")
        }
    }

    public func click(at point: CGPoint, button: MouseButton, clicks: Int) async throws {
        heldButton = nil
        recordedOperations.append("click(\(Int(point.x)), \(Int(point.y)), \(button.rawValue), x\(clicks))")
    }

    public func holdMouse(button: MouseButton) async throws {
        heldButton = button
        recordedOperations.append("holdMouse(\(button.rawValue))")
    }

    public func releaseMouse(button: MouseButton) async throws {
        heldButton = nil
        recordedOperations.append("releaseMouse(\(button.rawValue))")
    }

    public func releaseAllHeld() async {
        if let heldButton {
            self.heldButton = nil
            recordedOperations.append("releaseMouse(\(heldButton.rawValue))")
        }
    }

    public func drag(from start: CGPoint, to end: CGPoint) async throws {
        heldButton = nil
        recordedOperations.append("drag(\(Int(start.x)), \(Int(start.y)) -> \(Int(end.x)), \(Int(end.y)))")
    }

    public func drawPath(_ points: [CGPoint]) async throws {
        guard points.count >= 2 else { return }
        heldButton = nil
        recordedOperations.append("drawPath(\(points.count) pts)")
    }

    public func scroll(at point: CGPoint?, deltaX: Double, deltaY: Double) async throws {
        recordedOperations.append("scroll(dx:\(Int(deltaX)), dy:\(Int(deltaY)))")
    }

    public func typeText(_ text: String, submit: Bool) async throws {
        recordedOperations.append("type(\(text), submit:\(submit))")
    }

    public func hotkey(_ keys: [String]) async throws {
        recordedOperations.append("hotkey(\(keys.joined(separator: "+")))")
    }

    public func openApp(_ name: String) async throws {
        recordedOperations.append("openApp(\(name))")
    }

    public func openURL(_ urlString: String) async throws {
        recordedOperations.append("openURL(\(urlString))")
    }

    public func spotlight(_ query: String) async throws {
        recordedOperations.append("spotlight(\(query))")
    }

    public func pasteText(_ text: String) async throws {
        recordedOperations.append("paste(\(text))")
    }
}
