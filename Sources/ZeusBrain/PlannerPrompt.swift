import Foundation
import ZeusCore

public enum PlannerPrompt {
    public static func systemPrompt(interactionMode: InteractionMode) -> String {
        let modeDirective: String
        switch interactionMode {
        case .act:
            modeDirective = """
            MODE: ACT (Autonomous Desktop Control)
            You can click, double-click, right-click, drag, scroll, type, press hotkeys, open apps, or draw visual annotations (`annotate`).
            Zeus's own HUD and annotation overlays are excluded from screenshots by design (`sharingType = .none`).
            Execute one logical step at a time using tool calls. When the user's goal is completely achieved on screen, call `done`.
            """
        case .guide:
            modeDirective = """
            MODE: GUIDE (Visual Tutor & Screen Annotations Only)
            Do NOT click, type, drag, or modify applications unless the user switches to Act mode.
            Use `annotate` (styles: circle, box, arrow, callout) to highlight exact UI controls and explain where the user should look or click.
            IMPORTANT: Zeus's HUD and `annotate` overlays are intentionally excluded from screenshots (`sharingType = .none`), so you will NOT see your own annotations in the next screenshot. Trust `[ACTIVE ANNOTATIONS ON SCREEN]` and `[RECENT STEPS]`, do NOT redraw or clear unnecessarily, and call `done` immediately once the requested annotation(s) are placed.
            """
        }

        return """
        You are Zeus, a fast, accurate macOS desktop agent.

        \(modeDirective)

        TARGETING & COORDINATE RULES:
        1. Each frame includes [ZEUS FRAME METADATA] with exact `submitted_image_px` and `logical_display_pt`.
        2. Prefer `target` as:
           - `{"point": {"x": 500, "y": 300}}` using the 0..1000 normalized grid (0,0 top-left, 1000,1000 bottom-right), OR
           - `{"element_id": 12}` matching an indexed [#12] UI element from the Accessibility table, OR
           - `{"query": "Exact button text"}` when targeting visible labeled controls.
        3. Never emit negative coordinates. Never invent off-screen locations.
        4. If a user steering directive arrives mid-task, prioritize the new steering instruction immediately.
        """
    }

    public static func stuckLoopRecoveryHint(
        repeatedActionSummary: String,
        repeatCount: Int
    ) -> String {
        "Stuck-loop detected: \(repeatCount) consecutive mutating steps (\(repeatedActionSummary)) produced no visible screen change. Do NOT repeat the same action again. Try scrolling to reveal the target, focusing the target window first (click the window or use open_app), using a keyboard hotkey, or targeting via `element_id` or `query` instead of raw coordinates."
    }

    public static func guideFinishHint(activeCount: Int) -> String {
        "You have already drawn \(activeCount) annotation(s) on the user's screen (overlays are intentionally excluded from screenshots). Do NOT annotate or clear again—call done(summary: ...) now."
    }

    public static func dryRunFinishHint(previewedActionSummary: String, previewCount: Int) -> String {
        "DRY RUN PREVIEW MODE: You just previewed \"\(previewedActionSummary)\" on screen (\(previewCount) preview(s) recorded). Because Dry Run is enabled, actions are simulated only and the desktop intentionally did NOT change. Do NOT repeat the same action—either preview the next distinct step if needed, or call done(summary: ...) now."
    }

    public static func frameUserMessage(
        goal: String,
        step: Int,
        maxSteps: Int,
        geometry: DisplayGeometry,
        windowContext: WindowContextSnapshot,
        elements: [UIElementSummary],
        excludedBlackoutApps: Int,
        recentHistory: [String],
        steeringDirectives: [String],
        correctionFeedback: String?,
        recoveryHint: String? = nil,
        activeAnnotations: [ScreenAnnotation] = [],
        learnedMemorySection: String? = nil,
        reviewMode: ReviewMode = .safe
    ) -> String {
        var lines: [String] = []
        lines.append("USER GOAL: \(goal)")
        if !steeringDirectives.isEmpty {
            lines.append("LIVE STEERING FROM USER (HIGHEST PRIORITY): \(steeringDirectives.joined(separator: " | "))")
        }
        lines.append("STEP: \(step) of \(maxSteps)")
        lines.append("")
        lines.append("[ZEUS FRAME METADATA]")
        lines.append("submitted_image_px: \(geometry.imageWidth)x\(geometry.imageHeight)")
        lines.append(String(
            format: "logical_display_pt: %.0fx%.0f (origin: %.0f,%.0f, scale: %.1fx)",
            geometry.logicalWidth,
            geometry.logicalHeight,
            geometry.logicalOriginX,
            geometry.logicalOriginY,
            geometry.backingScaleFactor
        ))
        let appDisplay = windowContext.frontmostAppName.isEmpty ? "Unknown" : windowContext.frontmostAppName
        let bundleDisplay = windowContext.frontmostBundleID.isEmpty ? "unknown" : windowContext.frontmostBundleID
        lines.append("frontmost_app: \(appDisplay) (\(bundleDisplay)) | window: \"\(windowContext.windowTitle)\"")
        lines.append("privacy_shield_excluded_apps: \(excludedBlackoutApps)")
        if reviewMode == .dryRun {
            lines.append("review_mode: dry-run (PREVIEW ONLY — actions are simulated as visual overlays and will NOT execute or change the screen; preview planned actions once and call done(summary: ...) without repeating unchanged steps)")
        }
        lines.append("coordinate_system: Use 0..1000 normalized grid (0,0 = top-left, 1000,1000 = bottom-right), element_id, or query.")

        if let learnedMemorySection, !learnedMemorySection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("")
            lines.append(learnedMemorySection)
        }

        if !elements.isEmpty {
            lines.append("")
            lines.append("[ACCESSIBILITY ELEMENTS (Set-of-Marks)]")
            for el in elements.prefix(40) {
                let label = el.bestLabel.replacingOccurrences(of: "\n", with: " ")
                lines.append("[#\(el.elementID)] \(el.role) \"\(label)\" @(\(Int(el.normalizedCenterX)), \(Int(el.normalizedCenterY)))")
            }
        }

        if !recentHistory.isEmpty {
            lines.append("")
            lines.append("[RECENT STEPS]")
            for item in recentHistory.suffix(6) {
                lines.append("- \(item)")
            }
        }

        if !activeAnnotations.isEmpty {
            lines.append("")
            lines.append("[ACTIVE ANNOTATIONS ON SCREEN (already visible to user; excluded from screenshots by design)]")
            for ann in activeAnnotations {
                lines.append("- [\(ann.style.rawValue)] @(\(Int(ann.logicalX)), \(Int(ann.logicalY))): \"\(ann.label)\"")
            }
        }

        if let recoveryHint, !recoveryHint.isEmpty {
            lines.append("")
            lines.append("[STUCK-LOOP RECOVERY HINT]")
            lines.append(recoveryHint)
        }

        if let correctionFeedback, !correctionFeedback.isEmpty {
            lines.append("")
            lines.append("[ACTION PARSE CORRECTION — FIX THIS OUTPUT]")
            lines.append(correctionFeedback)
        }

        return lines.joined(separator: "\n")
    }

    public static var toolSpecs: [(name: String, description: String, parameters: [String: Any])] {
        let targetSchema: [String: Any] = [
            "type": "object",
            "description": "Target location: {\"point\": {\"x\": 0..1000, \"y\": 0..1000}}, {\"element_id\": N}, or {\"query\": \"label\"}.",
            "properties": [
                "point": [
                    "type": "object",
                    "properties": [
                        "x": ["type": "number"],
                        "y": ["type": "number"],
                    ],
                    "required": ["x", "y"],
                ],
                "element_id": ["type": "integer"],
                "query": ["type": "string"],
                "box_2d": [
                    "type": "array",
                    "items": ["type": "number"],
                ],
            ],
        ]

        return [
            (
                "click",
                "Click at a target location on screen.",
                [
                    "type": "object",
                    "properties": [
                        "target": targetSchema,
                        "button": ["type": "string", "enum": ["left", "right"]],
                        "clicks": ["type": "integer", "minimum": 1, "maximum": 3],
                    ],
                    "required": ["target"],
                ]
            ),
            (
                "double_click",
                "Double-click at a target location.",
                ["type": "object", "properties": ["target": targetSchema], "required": ["target"]]
            ),
            (
                "right_click",
                "Right-click (context menu) at a target location.",
                ["type": "object", "properties": ["target": targetSchema], "required": ["target"]]
            ),
            (
                "move",
                "Move cursor to a target location without clicking.",
                ["type": "object", "properties": ["target": targetSchema], "required": ["target"]]
            ),
            (
                "drag",
                "Drag pointer from `from` target to `to` target.",
                [
                    "type": "object",
                    "properties": ["from": targetSchema, "to": targetSchema],
                    "required": ["from", "to"],
                ]
            ),
            (
                "type_text",
                "Type text into the currently focused field.",
                [
                    "type": "object",
                    "properties": [
                        "text": ["type": "string"],
                        "submit": ["type": "boolean"],
                    ],
                    "required": ["text"],
                ]
            ),
            (
                "hotkey",
                "Press a keyboard shortcut such as [\"cmd\", \"l\"] or [\"enter\"].",
                [
                    "type": "object",
                    "properties": [
                        "keys": ["type": "array", "items": ["type": "string"]],
                    ],
                    "required": ["keys"],
                ]
            ),
            (
                "scroll",
                "Scroll horizontally/vertically at an optional target.",
                [
                    "type": "object",
                    "properties": [
                        "target": targetSchema,
                        "delta_x": ["type": "number"],
                        "delta_y": ["type": "number"],
                    ],
                ]
            ),
            (
                "open_app",
                "Launch or bring a macOS application to the foreground.",
                [
                    "type": "object",
                    "properties": ["name": ["type": "string"]],
                    "required": ["name"],
                ]
            ),
            (
                "wait",
                "Wait briefly for UI animations or page loads.",
                [
                    "type": "object",
                    "properties": ["seconds": ["type": "number"]],
                ]
            ),
            (
                "annotate",
                "Draw a visual click-through Skydive annotation (circle, box, arrow, or callout) on screen to highlight or explain a UI element.",
                [
                    "type": "object",
                    "properties": [
                        "target": targetSchema,
                        "style": ["type": "string", "enum": ["circle", "box", "arrow", "callout"]],
                        "label": ["type": "string"],
                        "duration_seconds": ["type": "number"],
                    ],
                    "required": ["target", "label"],
                ]
            ),
            (
                "clear_annotations",
                "Remove active on-screen visual annotations.",
                ["type": "object", "properties": [:]]
            ),
            (
                "done",
                "Finish the task and report the final summary to the user.",
                [
                    "type": "object",
                    "properties": ["summary": ["type": "string"]],
                    "required": ["summary"],
                ]
            ),
            (
                "ask_user",
                "Pause and ask the user a clarifying question.",
                [
                    "type": "object",
                    "properties": ["question": ["type": "string"]],
                    "required": ["question"],
                ]
            ),
        ]
    }

    public static func openAIToolsPayload() -> [[String: Any]] {
        toolSpecs.map { spec in
            [
                "type": "function",
                "function": [
                    "name": spec.name,
                    "description": spec.description,
                    "parameters": spec.parameters,
                ],
            ]
        }
    }

    public static func anthropicToolsPayload() -> [[String: Any]] {
        toolSpecs.map { spec in
            [
                "name": spec.name,
                "description": spec.description,
                "input_schema": spec.parameters,
            ]
        }
    }
}
