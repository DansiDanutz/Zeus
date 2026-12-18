import AppKit
import CoreGraphics
import Foundation
import ZeusCore

public enum InputExecutionError: Error, LocalizedError, Sendable {
    case accessibilityDenied
    case eventCreationFailed(String)
    case invalidHotkey(String)
    case appNotFound(String)

    public var errorDescription: String? {
        switch self {
        case .accessibilityDenied:
            "Accessibility control permission is required to send clicks and keystrokes."
        case let .eventCreationFailed(desc):
            "Failed to create synthetic input event: \(desc)"
        case let .invalidHotkey(key):
            "Unknown hotkey token: \(key)"
        case let .appNotFound(name):
            "Could not find application named \"\(name)\"."
        }
    }
}

public protocol DesktopInputDriver: Sendable {
    func move(to point: CGPoint) async throws
    func click(at point: CGPoint, button: MouseButton, clicks: Int) async throws
    func holdMouse(button: MouseButton) async throws
    func releaseMouse(button: MouseButton) async throws
    func drag(from start: CGPoint, to end: CGPoint) async throws
    func scroll(at point: CGPoint?, deltaX: Double, deltaY: Double) async throws
    func typeText(_ text: String, submit: Bool) async throws
    func hotkey(_ keys: [String]) async throws
    func openApp(_ name: String) async throws
    func openURL(_ urlString: String) async throws
}

public final class CoreGraphicsInputDriver: DesktopInputDriver, @unchecked Sendable {
    public init() {}

    public func move(to point: CGPoint) async throws {
        try ensureTrusted()
        guard let source = CGEventSource(stateID: .hidSystemState),
              let event = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left) else {
            throw InputExecutionError.eventCreationFailed("move")
        }
        tagAndPost(event)
    }

    public func click(at point: CGPoint, button: MouseButton, clicks: Int) async throws {
        try ensureTrusted()
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            throw InputExecutionError.eventCreationFailed("source")
        }

        // Move pointer cleanly before clicking; Zeus tags all synthetic events with zeusEventMagic
        // so hover visuals never trigger self-interruption.
        if let moveEvt = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left) {
            tagAndPost(moveEvt)
        }
        try await Task.sleep(for: .milliseconds(16))

        let downType: CGEventType = (button == .right) ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = (button == .right) ? .rightMouseUp : .leftMouseUp
        let cgButton: CGMouseButton = (button == .right) ? .right : .left

        for clickIndex in 1...max(1, min(3, clicks)) {
            guard let down = CGEvent(mouseEventSource: source, mouseType: downType, mouseCursorPosition: point, mouseButton: cgButton),
                  let up = CGEvent(mouseEventSource: source, mouseType: upType, mouseCursorPosition: point, mouseButton: cgButton) else {
                throw InputExecutionError.eventCreationFailed("click")
            }
            down.setIntegerValueField(.mouseEventClickState, value: Int64(clickIndex))
            up.setIntegerValueField(.mouseEventClickState, value: Int64(clickIndex))
            tagAndPost(down)
            try await Task.sleep(for: .milliseconds(20))
            tagAndPost(up)
            if clickIndex < clicks {
                try await Task.sleep(for: .milliseconds(35))
            }
        }
        try await Task.sleep(for: .milliseconds(25))
    }

    public func holdMouse(button: MouseButton) async throws {
        try ensureTrusted()
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            throw InputExecutionError.eventCreationFailed("holdMouse source")
        }
        let point = CGEvent(source: nil)?.location ?? .zero
        let downType: CGEventType = (button == .right) ? .rightMouseDown : .leftMouseDown
        let cgButton: CGMouseButton = (button == .right) ? .right : .left
        guard let down = CGEvent(mouseEventSource: source, mouseType: downType, mouseCursorPosition: point, mouseButton: cgButton) else {
            throw InputExecutionError.eventCreationFailed("holdMouse")
        }
        tagAndPost(down)
    }

    public func releaseMouse(button: MouseButton) async throws {
        try ensureTrusted()
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            throw InputExecutionError.eventCreationFailed("releaseMouse source")
        }
        let point = CGEvent(source: nil)?.location ?? .zero
        let upType: CGEventType = (button == .right) ? .rightMouseUp : .leftMouseUp
        let cgButton: CGMouseButton = (button == .right) ? .right : .left
        guard let up = CGEvent(mouseEventSource: source, mouseType: upType, mouseCursorPosition: point, mouseButton: cgButton) else {
            throw InputExecutionError.eventCreationFailed("releaseMouse")
        }
        tagAndPost(up)
    }

    public func drag(from start: CGPoint, to end: CGPoint) async throws {
        try ensureTrusted()
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            throw InputExecutionError.eventCreationFailed("drag source")
        }

        if let moveStart = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: start, mouseButton: .left) {
            tagAndPost(moveStart)
        }
        try await Task.sleep(for: .milliseconds(20))

        guard let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: start, mouseButton: .left) else {
            throw InputExecutionError.eventCreationFailed("drag down")
        }
        tagAndPost(down)

        let steps = 12
        for step in 1...steps {
            let t = Double(step) / Double(steps)
            let pt = CGPoint(
                x: start.x + (end.x - start.x) * t,
                y: start.y + (end.y - start.y) * t
            )
            if let dragEvt = CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: pt, mouseButton: .left) {
                tagAndPost(dragEvt)
            }
            try await Task.sleep(for: .milliseconds(16))
        }

        guard let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: end, mouseButton: .left) else {
            throw InputExecutionError.eventCreationFailed("drag up")
        }
        tagAndPost(up)
    }

    public func scroll(at point: CGPoint?, deltaX: Double, deltaY: Double) async throws {
        try ensureTrusted()
        if let point {
            try await move(to: point)
            try await Task.sleep(for: .milliseconds(15))
        }
        guard let source = CGEventSource(stateID: .hidSystemState),
              let event = CGEvent(
                  scrollWheelEvent2Source: source,
                  units: .pixel,
                  wheelCount: 2,
                  wheel1: Int32(deltaY.rounded()),
                  wheel2: Int32(deltaX.rounded()),
                  wheel3: 0
              ) else {
            throw InputExecutionError.eventCreationFailed("scroll")
        }
        tagAndPost(event)
    }

    public func typeText(_ text: String, submit: Bool) async throws {
        try ensureTrusted()
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            throw InputExecutionError.eventCreationFailed("typeText source")
        }

        // Send lines separated by explicit Return key events; chunk each line in 16 UTF-16 code units
        // to stay reliable inside browsers and Electron apps without per-char focus checks.
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        for (lineIdx, line) in lines.enumerated() {
            let utf16 = Array(String(line).utf16)
            var index = 0
            while index < utf16.count {
                let end = min(index + 16, utf16.count)
                var chunk = Array(utf16[index..<end])
                guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                      let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else {
                    throw InputExecutionError.eventCreationFailed("unicode key")
                }
                down.flags = []
                up.flags = []
                down.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
                up.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
                tagAndPost(down)
                tagAndPost(up)
                index = end
                try await Task.sleep(for: .milliseconds(12))
            }
            if lineIdx < lines.count - 1 {
                try await pressVirtualKey(36, flags: [], source: source)
            }
        }

        if submit {
            try await Task.sleep(for: .milliseconds(25))
            try await pressVirtualKey(36, flags: [], source: source)
        }
    }

    public func hotkey(_ keys: [String]) async throws {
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
                guard let code = Self.keyCodeMap[normalized] else {
                    throw InputExecutionError.invalidHotkey(token)
                }
                primaryKey = code
            }
        }

        guard let keyCode = primaryKey else {
            throw InputExecutionError.invalidHotkey(keys.joined(separator: "+"))
        }
        try await pressVirtualKey(keyCode, flags: flags, source: source)
    }

    public func openApp(_ name: String) async throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let runningMatch = await MainActor.run {
            NSWorkspace.shared.runningApplications.first {
                ($0.localizedName ?? "").caseInsensitiveCompare(trimmed) == .orderedSame ||
                ($0.bundleIdentifier ?? "").caseInsensitiveCompare(trimmed) == .orderedSame
            }
        }
        if let app = runningMatch {
            _ = await MainActor.run { app.activate() }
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

        throw InputExecutionError.appNotFound(name)
    }

    public func openURL(_ urlString: String) async throws {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              url.host != nil else {
            throw InputExecutionError.eventCreationFailed("Unsupported or unsafe URL scheme: \(urlString)")
        }
        let opened = await MainActor.run { NSWorkspace.shared.open(url) }
        if !opened {
            throw InputExecutionError.eventCreationFailed("Could not open URL \(trimmed)")
        }
    }

    // MARK: - Helpers

    private func ensureTrusted() throws {
        guard AXIsProcessTrusted() else {
            throw InputExecutionError.accessibilityDenied
        }
    }

    private func tagAndPost(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: zeusEventMagic)
        event.post(tap: .cghidEventTap)
    }

    private func pressVirtualKey(_ keyCode: CGKeyCode, flags: CGEventFlags, source: CGEventSource) async throws {
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            throw InputExecutionError.eventCreationFailed("key \(keyCode)")
        }
        down.flags = flags
        up.flags = flags
        tagAndPost(down)
        try await Task.sleep(for: .milliseconds(16))
        tagAndPost(up)
        if !flags.isEmpty {
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    public static func locateApplicationURL(named name: String) -> URL? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.contains(".."),
              !trimmed.contains("\0") else {
            return nil
        }
        let appFilename = trimmed.lowercased().hasSuffix(".app") ? trimmed : "\(trimmed).app"
        let searchRoots = [
            "/Applications",
            "/System/Applications",
            "/System/Applications/Utilities",
            "/Volumes/XS1000/Applications",
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path,
        ]
        for root in searchRoots {
            let candidate = URL(fileURLWithPath: root).appendingPathComponent(appFilename)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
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
        "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
    ]
}

public actor DryRunInputDriver: DesktopInputDriver {
    public private(set) var recordedOperations: [String] = []

    public init() {}

    public func move(to point: CGPoint) async throws {
        recordedOperations.append("move(\(Int(point.x)), \(Int(point.y)))")
    }

    public func click(at point: CGPoint, button: MouseButton, clicks: Int) async throws {
        recordedOperations.append("click(\(Int(point.x)), \(Int(point.y)), \(button.rawValue), x\(clicks))")
    }

    public func holdMouse(button: MouseButton) async throws {
        recordedOperations.append("holdMouse(\(button.rawValue))")
    }

    public func releaseMouse(button: MouseButton) async throws {
        recordedOperations.append("releaseMouse(\(button.rawValue))")
    }

    public func drag(from start: CGPoint, to end: CGPoint) async throws {
        recordedOperations.append("drag(\(Int(start.x)), \(Int(start.y)) -> \(Int(end.x)), \(Int(end.y)))")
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
}
