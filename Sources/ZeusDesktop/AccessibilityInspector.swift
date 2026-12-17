import AppKit
@preconcurrency import ApplicationServices
import Foundation
import ZeusCore

public struct AccessibilitySnapshot: Sendable {
    public let windowContext: WindowContextSnapshot
    public let elements: [UIElementSummary]

    public init(windowContext: WindowContextSnapshot, elements: [UIElementSummary]) {
        self.windowContext = windowContext
        self.elements = elements
    }
}

public enum AccessibilityInspector {
    private static let interactiveRoles: Set<String> = [
        "AXButton", "AXLink", "AXTextField", "AXSecureTextField", "AXTextArea",
        "AXMenuItem", "AXMenuBarItem", "AXCheckBox", "AXRadioButton", "AXTabButton",
        "AXPopUpButton", "AXComboBox", "AXSlider", "AXSwitch", "AXDisclosureTriangle",
    ]

    public static func captureSnapshot(
        geometry: DisplayGeometry,
        maxElements: Int = 80
    ) -> AccessibilitySnapshot {
        guard let frontApp = NSWorkspace.shared.frontmostApplication else {
            return AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: [])
        }

        let appName = frontApp.localizedName ?? ""
        let bundleID = frontApp.bundleIdentifier ?? ""

        guard AXIsProcessTrusted() else {
            return AccessibilitySnapshot(
                windowContext: WindowContextSnapshot(
                    frontmostAppName: appName,
                    frontmostBundleID: bundleID
                ),
                elements: []
            )
        }

        let appElement = AXUIElementCreateApplication(frontApp.processIdentifier)
        let focusedWindow = copyElement(appElement, attribute: "AXFocusedWindow")
        let windowTitle = focusedWindow.flatMap { copyString($0, attribute: "AXTitle") } ?? ""
        let focusedUI = copyElement(appElement, attribute: "AXFocusedUIElement")
        let focusedRole = focusedUI.flatMap { copyString($0, attribute: "AXRole") } ?? ""

        let context = WindowContextSnapshot(
            frontmostAppName: appName,
            frontmostBundleID: bundleID,
            windowTitle: windowTitle,
            focusedRole: focusedRole,
            isSecureTextFieldFocused: focusedRole == "AXSecureTextField"
        )

        let root = focusedWindow ?? appElement
        let elements = traverseInteractiveElements(
            root: root,
            geometry: geometry,
            maxElements: maxElements
        )

        return AccessibilitySnapshot(windowContext: context, elements: elements)
    }

    public static func resolveElementID(_ id: Int, in elements: [UIElementSummary]) -> UIElementSummary? {
        elements.first { $0.elementID == id }
    }

    public static func resolveSemanticQuery(_ query: String, in elements: [UIElementSummary]) -> UIElementSummary? {
        let lower = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return nil }

        if let exact = elements.first(where: {
            $0.title.lowercased() == lower || $0.label.lowercased() == lower
        }) {
            return exact
        }
        if let contains = elements.first(where: {
            $0.title.lowercased().contains(lower) ||
                $0.label.lowercased().contains(lower) ||
                $0.value.lowercased().contains(lower)
        }) {
            return contains
        }
        return nil
    }

    // MARK: - Private AX Helpers

    private static func traverseInteractiveElements(
        root: AXUIElement,
        geometry: DisplayGeometry,
        maxElements: Int
    ) -> [UIElementSummary] {
        var results: [UIElementSummary] = []
        var queue: [AXUIElement] = [root]
        var visited = 0
        let visitBudget = 320

        while !queue.isEmpty && results.count < maxElements && visited < visitBudget {
            let current = queue.removeFirst()
            visited += 1

            let role = copyString(current, attribute: "AXRole") ?? ""
            if interactiveRoles.contains(role),
               let frame = copyFrame(current),
               frame.width >= 4, frame.height >= 4 {
                let title = copyString(current, attribute: "AXTitle") ?? ""
                let label = copyString(current, attribute: "AXDescription") ?? ""
                let value = copyString(current, attribute: "AXValue") ?? ""

                if !title.isEmpty || !label.isEmpty || role == "AXTextField" || role == "AXSecureTextField" {
                    let cx = Double(frame.midX)
                    let cy = Double(frame.midY)
                    let normX = (((cx - geometry.logicalOriginX) / max(1.0, geometry.logicalWidth)) * 1000.0).rounded()
                    let normY = (((cy - geometry.logicalOriginY) / max(1.0, geometry.logicalHeight)) * 1000.0).rounded()

                    results.append(
                        UIElementSummary(
                            elementID: results.count + 1,
                            role: role,
                            title: String(title.prefix(80)),
                            label: String(label.prefix(80)),
                            value: role == "AXSecureTextField" ? "" : String(value.prefix(40)),
                            frameX: Double(frame.origin.x),
                            frameY: Double(frame.origin.y),
                            frameWidth: Double(frame.width),
                            frameHeight: Double(frame.height),
                            normalizedCenterX: min(max(normX, 0), 1000),
                            normalizedCenterY: min(max(normY, 0), 1000)
                        )
                    )
                }
            }

            if let children = copyElementArray(current, attribute: "AXChildren") {
                queue.append(contentsOf: children.prefix(40))
            }
        }

        return results
    }

    private static func copyElement(_ element: AXUIElement, attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard status == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private static func copyElementArray(_ element: AXUIElement, attribute: String) -> [AXUIElement]? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard status == .success, let array = value as? [AXUIElement] else {
            return nil
        }
        return array
    }

    private static func copyString(_ element: AXUIElement, attribute: String) -> String? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard status == .success else { return nil }
        return value as? String
    }

    private static func copyFrame(_ element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, "AXPosition" as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, "AXSize" as CFString, &sizeRef) == .success,
              let posRef, let sizeRef,
              CFGetTypeID(posRef) == AXValueGetTypeID(),
              CFGetTypeID(sizeRef) == AXValueGetTypeID() else {
            return nil
        }
        var point = CGPoint.zero
        var size = CGSize.zero
        let posVal = unsafeDowncast(posRef, to: AXValue.self)
        let sizeVal = unsafeDowncast(sizeRef, to: AXValue.self)
        guard AXValueGetValue(posVal, .cgPoint, &point),
              AXValueGetValue(sizeVal, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: point, size: size)
    }
}
