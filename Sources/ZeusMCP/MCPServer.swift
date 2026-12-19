import CoreGraphics
import Foundation
import ZeusBrain
import ZeusCore
import ZeusDesktop
import ZeusVoice

public final class MCPServer: @unchecked Sendable {
    private let configStore: ConfigStore
    private let keychainStore: KeychainStore
    private let capturer: ScreenCapturing
    private let inputDriver: DesktopInputDriver
    private let auditLogger: AuditLogger
    private let learningStore: SelfLearningStore
    private let overlayIPC: OverlayIPCClient
    private let screenLockChecker: @Sendable () -> Bool
    private let dryRunByDefault: Bool

    public init(
        configStore: ConfigStore = ConfigStore(),
        keychainStore: KeychainStore = KeychainStore(),
        capturer: ScreenCapturing = ScreenCaptureKitDriver(),
        inputDriver: DesktopInputDriver = CoreGraphicsInputDriver(),
        auditLogger: AuditLogger = AuditLogger(),
        learningStore: SelfLearningStore = SelfLearningStore(),
        overlayIPC: OverlayIPCClient = OverlayIPCClient(),
        screenLockChecker: @escaping @Sendable () -> Bool = { ScreenLockInspector.isScreenLocked() },
        dryRunByDefault: Bool = false
    ) {
        self.configStore = configStore
        self.keychainStore = keychainStore
        self.capturer = capturer
        self.inputDriver = inputDriver
        self.auditLogger = auditLogger
        self.learningStore = learningStore
        self.overlayIPC = overlayIPC
        self.screenLockChecker = screenLockChecker
        self.dryRunByDefault = dryRunByDefault
    }

    public func runStdioLoop() async {
        while let line = Swift.readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if let response = await handleLine(trimmed),
               let lineData = (response + "\n").data(using: .utf8) {
                FileHandle.standardOutput.write(lineData)
            }
        }
    }

    public func handleLine(_ line: String) async -> String? {
        guard let data = line.data(using: .utf8),
              let req = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let method = req["method"] as? String else {
            return encodeJSONRPCError(id: NSNull(), code: -32700, message: "Parse error")
        }

        let id = req["id"]
        if method == "notifications/initialized" || method == "initialized" {
            return nil
        }

        guard let responseID = id else {
            // Notification without id requires no response.
            return nil
        }

        let params = (req["params"] as? [String: Any]) ?? [:]

        switch method {
        case "initialize":
            return encodeJSONRPCResult(id: responseID, result: [
                "protocolVersion": "2024-11-05",
                "serverInfo": [
                    "name": "zeus",
                    "version": zeusVersion,
                ],
                "capabilities": [
                    "tools": [:],
                ],
            ])

        case "ping":
            return encodeJSONRPCResult(id: responseID, result: [:])

        case "tools/list":
            return encodeJSONRPCResult(id: responseID, result: [
                "tools": Self.toolDefinitions,
            ])

        case "tools/call":
            guard let name = params["name"] as? String, !name.isEmpty else {
                return encodeJSONRPCError(id: responseID, code: -32602, message: "Missing tool name")
            }
            let args = (params["arguments"] as? [String: Any]) ?? [:]
            let result = await executeTool(name: name, args: args)
            return encodeJSONRPCResult(id: responseID, result: result)

        default:
            return encodeJSONRPCError(id: responseID, code: -32601, message: "Method not found: \(method)")
        }
    }

    public static var toolDefinitions: [[String: Any]] {
        let targetProp: [String: Any] = [
            "type": "object",
            "description": "Target: {\"point\":{\"x\":500,\"y\":300}}, flat {\"x\":500,\"y\":300}, {\"box_2d\":[...]}, {\"element_id\":N}, or {\"query\":\"label\"}.",
        ]
        return [
            [
                "name": "zeus_status",
                "description": "Return macOS permissions, active DeepSeek/model config, Privacy Blackout count, and Ollama/Whisper readiness.",
                "inputSchema": ["type": "object", "properties": [:]],
            ],
            [
                "name": "zeus_screenshot",
                "description": "Capture the primary display excluding Zeus HUD and Privacy Blackout apps. Returns base64 JPEG plus exact DisplayGeometry.",
                "inputSchema": [
                    "type": "object",
                    "properties": ["max_dimension": ["type": "integer"]],
                ],
            ],
            [
                "name": "zeus_ocr",
                "description": "Run Apple Vision OCR on the current display and return recognized text boxes with logical & 0..1000 coordinates.",
                "inputSchema": [
                    "type": "object",
                    "properties": ["accurate": ["type": "boolean"]],
                ],
            ],
            [
                "name": "zeus_inspect_ui",
                "description": "Inspect the frontmost application window and return indexed Set-of-Marks Accessibility elements.",
                "inputSchema": ["type": "object", "properties": [:]],
            ],
            [
                "name": "zeus_click",
                "description": "Click a target on screen (supports point, flat x/y, box_2d, element_id, or query) with SafetyGate enforcement.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "target": targetProp,
                        "x": ["type": "number"],
                        "y": ["type": "number"],
                        "query": ["type": "string"],
                        "element_id": ["type": "integer"],
                        "button": ["type": "string", "enum": ["left", "right"]],
                        "clicks": ["type": "integer"],
                        "dry_run": ["type": "boolean"],
                    ],
                ],
            ],
            [
                "name": "zeus_type",
                "description": "Type text into the focused element using ZEUS-tagged synthetic keyboard events.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "text": ["type": "string"],
                        "submit": ["type": "boolean"],
                        "dry_run": ["type": "boolean"],
                    ],
                    "required": ["text"],
                ],
            ],
            [
                "name": "zeus_hotkey",
                "description": "Press a keyboard chord such as [\"cmd\", \"l\"].",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "keys": ["type": "array", "items": ["type": "string"]],
                        "dry_run": ["type": "boolean"],
                    ],
                    "required": ["keys"],
                ],
            ],
            [
                "name": "zeus_scroll",
                "description": "Scroll horizontally/vertically at an optional target.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "x": ["type": "number"],
                        "y": ["type": "number"],
                        "delta_x": ["type": "number"],
                        "delta_y": ["type": "number"],
                        "dry_run": ["type": "boolean"],
                    ],
                ],
            ],
            [
                "name": "zeus_drag",
                "description": "Drag from one target to another.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "from": targetProp,
                        "to": targetProp,
                        "dry_run": ["type": "boolean"],
                    ],
                    "required": ["from", "to"],
                ],
            ],
            [
                "name": "zeus_open_app",
                "description": "Open or focus a macOS application by name or bundle identifier.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "app": ["type": "string"],
                        "dry_run": ["type": "boolean"],
                    ],
                    "required": ["app"],
                ],
            ],
            [
                "name": "zeus_annotate",
                "description": "Draw a non-destructive Skydive visual annotation directly on the live Zeus.app transparent overlay canvas.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "target": targetProp,
                        "to": targetProp,
                        "x": ["type": "number"],
                        "y": ["type": "number"],
                        "style": ["type": "string", "enum": AnnotationStyle.allCases.map(\.rawValue)],
                        "label": ["type": "string"],
                        "color": ["type": "string"],
                        "color_hex": ["type": "string"],
                        "step": ["type": "integer"],
                        "step_number": ["type": "integer"],
                        "duration_seconds": ["type": "number"],
                        "id": ["type": "string"],
                        "keep": ["type": "boolean"],
                        "line_width": ["type": "number"],
                        "straight": ["type": "boolean"],
                        "points": ["type": "array", "items": ["type": "array", "items": ["type": "number"]]],
                    ],
                    "required": ["label"],
                ],
            ],
            [
                "name": "zeus_clear_annotations",
                "description": "Clear active Skydive visual annotations (or a specific annotation by `id`) on the live Zeus.app overlay.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "id": ["type": "string"],
                    ],
                ],
            ],
            [
                "name": "zeus_list_displays",
                "description": "Enumerate active macOS displays with displayID, logical origin/size, pixel size, and backing scale factor.",
                "inputSchema": ["type": "object", "properties": [:]],
            ],
            [
                "name": "zeus_memory",
                "description": "Inspect, query, teach, or reset Zeus's local self-learning memory (playbooks, UI anchors, and rules).",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "action": ["type": "string", "enum": ["stats", "query", "teach", "reset"]],
                        "goal": ["type": "string"],
                        "app_bundle_id": ["type": "string"],
                        "rule": ["type": "string"],
                    ],
                ],
            ],
            [
                "name": "zeus_run_task",
                "description": "Run Zeus's full autonomous vision loop to complete or visually guide a desktop task.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "goal": ["type": "string"],
                        "provider": ["type": "string"],
                        "model": ["type": "string"],
                        "mode": ["type": "string", "enum": ["act", "guide"]],
                        "dry_run": ["type": "boolean"],
                        "max_steps": ["type": "integer"],
                    ],
                    "required": ["goal"],
                ],
            ],
        ]
    }

    public static func printClientConfigJSON(binaryPath: String) -> String {
        let obj: [String: Any] = [
            "mcpServers": [
                "zeus": [
                    "command": binaryPath,
                    "args": ["mcp"],
                ],
            ],
        ]
        guard let data = try? JSONSerialization.data(
                  withJSONObject: obj,
                  options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
              ),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    // MARK: - Tool Execution

    private func executeTool(name: String, args: [String: Any]) async -> [String: Any] {
        do {
            switch name {
            case "zeus_status":
                let config = configStore.load()
                let perms = PermissionInspector.currentStatus()
                let cred = keychainStore.resolveCredential(for: config.provider)
                let geom = ScreenCaptureKitDriver.currentPrimaryGeometry()
                let whisper = VoiceTranscriber.inspectStatus()
                let statusObj: [String: Any] = [
                    "version": zeusVersion,
                    "provider": config.provider.rawValue,
                    "model": config.model,
                    "credentialSource": cred.source,
                    "interactionMode": config.interactionMode.rawValue,
                    "reviewMode": config.reviewMode.rawValue,
                    "privacyBlackoutCount": config.privacyBlackoutBundleIDs.count,
                    "permissions": [
                        "screenRecording": perms.screenRecording.rawValue,
                        "accessibility": perms.accessibility.rawValue,
                        "microphone": perms.microphone.rawValue,
                        "macOSVersion": perms.macOSVersion,
                        "accessibilitySettingsLabel": perms.accessibilitySettingsLabel,
                    ],
                    "displayGeometry": [
                        "logicalWidth": geom.logicalWidth,
                        "logicalHeight": geom.logicalHeight,
                        "backingScaleFactor": geom.backingScaleFactor,
                    ],
                    "whisperReady": whisper.isReady,
                ]
                return textResult(encodePrettyJSON(statusObj))

            case "zeus_screenshot":
                let config = configStore.load()
                let maxDim = (args["max_dimension"] as? Int) ?? 1440
                let frame = try await capturer.capture(maxDimension: maxDim, blackoutBundleIDs: config.privacyBlackoutBundleIDs)
                let meta: [String: Any] = [
                    "imageWidth": frame.geometry.imageWidth,
                    "imageHeight": frame.geometry.imageHeight,
                    "logicalWidth": frame.geometry.logicalWidth,
                    "logicalHeight": frame.geometry.logicalHeight,
                    "excludedPrivacyApps": frame.excludedAppCount,
                ]
                return [
                    "content": [
                        ["type": "text", "text": encodePrettyJSON(meta)],
                        ["type": "image", "data": frame.imageData.base64EncodedString(), "mimeType": frame.mimeType],
                    ],
                ]

            case "zeus_ocr":
                let config = configStore.load()
                let accurate = (args["accurate"] as? Bool) ?? false
                let frame = try await capturer.capture(maxDimension: 1440, blackoutBundleIDs: config.privacyBlackoutBundleIDs)
                guard let cgImage = frame.cgImage else {
                    return errorResult("No image buffer available for OCR.")
                }
                let items = try await VisionOCREngine.recognizeText(in: cgImage, geometry: frame.geometry, accurate: accurate)
                let payload = items.prefix(80).map { item -> [String: Any] in
                    [
                        "text": item.text,
                        "confidence": item.confidence,
                        "normX": item.normalizedCenterX,
                        "normY": item.normalizedCenterY,
                        "logicalX": item.logicalCenterX,
                        "logicalY": item.logicalCenterY,
                    ]
                }
                return textResult(encodePrettyJSON(["items": payload]))

            case "zeus_inspect_ui":
                let config = configStore.load()
                let geom = ScreenCaptureKitDriver.currentPrimaryGeometry()
                let snap = AccessibilityInspector.privacyFilteredSnapshot(
                    AccessibilityInspector.captureSnapshot(geometry: geom),
                    blackoutBundleIDs: config.privacyBlackoutBundleIDs
                )
                let elements = snap.elements.map { el -> [String: Any] in
                    [
                        "element_id": el.elementID,
                        "role": el.role,
                        "title": el.title,
                        "label": el.label,
                        "normX": el.normalizedCenterX,
                        "normY": el.normalizedCenterY,
                    ]
                }
                return textResult(encodePrettyJSON([
                    "frontmostApp": snap.windowContext.frontmostAppName,
                    "bundleID": snap.windowContext.frontmostBundleID,
                    "windowTitle": snap.windowContext.windowTitle,
                    "elements": elements,
                ]))

            case "zeus_click":
                let action = try ActionParser.parseAction(name: "click", args: args)
                return try await performMCPDesktopAction(action: action, args: args)

            case "zeus_type":
                let action = try ActionParser.parseAction(name: "type_text", args: args)
                return try await performMCPDesktopAction(action: action, args: args)

            case "zeus_hotkey":
                let action = try ActionParser.parseAction(name: "hotkey", args: args)
                return try await performMCPDesktopAction(action: action, args: args)

            case "zeus_scroll":
                let action = try ActionParser.parseAction(name: "scroll", args: args)
                return try await performMCPDesktopAction(action: action, args: args)

            case "zeus_drag":
                let action = try ActionParser.parseAction(name: "drag", args: args)
                return try await performMCPDesktopAction(action: action, args: args)

            case "zeus_open_app":
                let appName = (args["app"] as? String) ?? (args["name"] as? String) ?? ""
                let action = try ActionParser.parseAction(name: "open_app", args: ["name": appName])
                return try await performMCPDesktopAction(action: action, args: args)

            case "zeus_annotate":
                var normalizedArgs = args
                if normalizedArgs["color"] == nil, let colorHexArg = normalizedArgs["color_hex"] as? String {
                    normalizedArgs["color"] = colorHexArg
                }
                let action = try ActionParser.parseAction(name: "annotate", args: normalizedArgs)
                let geom = ScreenCaptureKitDriver.currentPrimaryGeometry()
                guard case let .annotate(target, style, label, duration, toTarget, colorHex, stepNum, points, options) = action else {
                    return errorResult("Invalid annotate arguments.")
                }
                let resolvedPrimary = try await resolveAnnotationTarget(target: target, geometry: geom)
                let resolvedSecondary: CGPoint?
                if let toTarget {
                    resolvedSecondary = try await resolvePointOnly(target: toTarget, geometry: geom)
                } else {
                    resolvedSecondary = nil
                }
                let resolvedPoints = try points?.map { spec in
                    let pt = try CoordinateNormalizer.resolve(point: spec, geometry: geom)
                    return [pt.logicalX, pt.logicalY]
                }
                let annotation = ScreenAnnotation(
                    style: style,
                    logicalX: Double(resolvedPrimary.point.x),
                    logicalY: Double(resolvedPrimary.point.y),
                    endLogicalX: resolvedSecondary.map { Double($0.x) },
                    endLogicalY: resolvedSecondary.map { Double($0.y) },
                    points: resolvedPoints,
                    stepNumber: stepNum,
                    width: resolvedPrimary.width ?? 160,
                    height: resolvedPrimary.height ?? 52,
                    label: label,
                    colorHex: colorHex ?? "#F5B82E",
                    ttlSeconds: duration.map { min(max($0, 3.0), 45.0) } ?? 20.0,
                    annotationID: options?.annotationID,
                    keep: options?.keep ?? false,
                    iconName: options?.iconName,
                    lineWidth: options?.lineWidth,
                    straight: options?.straight ?? false
                )
                let delivery = await overlayIPC.send(.annotate(annotation))
                var payload: [String: Any] = [
                    "ok": delivery.delivered,
                    "annotationID": annotation.annotationID ?? annotation.id,
                    "style": style.rawValue,
                    "label": label,
                    "logicalX": Double(resolvedPrimary.point.x),
                    "logicalY": Double(resolvedPrimary.point.y),
                    "deliveredToOverlay": delivery.delivered,
                ]
                if let endPt = resolvedSecondary {
                    payload["endLogicalX"] = Double(endPt.x)
                    payload["endLogicalY"] = Double(endPt.y)
                }
                if let ack = delivery.ack {
                    payload["activeAnnotations"] = ack.activeAnnotationCount
                    payload["overlayPID"] = ack.pid
                }
                if let note = delivery.note {
                    payload["note"] = note
                }
                return textResult(encodePrettyJSON(payload))

            case "zeus_clear_annotations":
                let hasExplicitSelector = args.keys.contains("id") || args.keys.contains("annotation_id")
                let command: OverlayIPCCommand
                let validatedEraseID: String?
                if hasExplicitSelector {
                    guard let rawSelector = (args["id"] as? String) ?? (args["annotation_id"] as? String) else {
                        return errorResult("Invalid annotation id: identifier must be a non-empty string.")
                    }
                    let normalized = ScreenAnnotation.normalizeID(rawSelector)
                    guard !normalized.isEmpty else {
                        return errorResult("Invalid annotation id: identifier must be a non-empty string.")
                    }
                    validatedEraseID = normalized
                    command = .eraseAnnotation(id: normalized)
                } else {
                    validatedEraseID = nil
                    command = .clearAnnotations()
                }
                let delivery = await overlayIPC.send(command)
                var payload: [String: Any] = [
                    "ok": delivery.delivered,
                    "cleared": delivery.delivered,
                    "deliveredToOverlay": delivery.delivered,
                ]
                if let validatedEraseID {
                    payload["erasedID"] = validatedEraseID
                }
                if let ack = delivery.ack {
                    payload["activeAnnotations"] = ack.activeAnnotationCount
                    payload["overlayPID"] = ack.pid
                }
                if let note = delivery.note {
                    payload["note"] = note
                }
                return textResult(encodePrettyJSON(payload))

            case "zeus_list_displays":
                return textResult(encodePrettyJSON(listActiveDisplaysPayload()))

            case "zeus_memory":
                return handleMemoryTool(args: args)

            case "zeus_run_task":
                guard let goal = args["goal"] as? String, !goal.isEmpty else {
                    return errorResult("Missing required argument `goal`.")
                }
                var config = configStore.load()
                if let provStr = args["provider"] as? String, let prov = ProviderKind(rawValue: provStr) {
                    config.provider = prov
                    config.model = prov.defaultModel
                }
                if let model = args["model"] as? String, !model.isEmpty {
                    config.model = model
                }
                if let modeStr = args["mode"] as? String, let mode = InteractionMode(rawValue: modeStr) {
                    config.interactionMode = mode
                }
                if let maxSteps = args["max_steps"] as? Int, maxSteps > 0 {
                    config.maxSteps = min(50, maxSteps)
                }
                let dryRun = dryRunByDefault || ((args["dry_run"] as? Bool) ?? (config.reviewMode == .dryRun))
                if dryRun {
                    config.reviewMode = .dryRun
                }
                let client = ProviderFactory.makeClient(config: config, keychain: keychainStore)
                let session = AgentSession(
                    goal: goal,
                    config: config,
                    planner: client,
                    capturer: capturer,
                    inputDriver: dryRun ? DryRunInputDriver() : inputDriver,
                    auditLogger: auditLogger,
                    learningStore: learningStore
                )
                let res = await session.run(autoDenyConfirmations: true)
                switch res {
                case let .success(summary):
                    return textResult(encodePrettyJSON(["ok": true, "summary": summary]))
                case let .failure(err):
                    return errorResult(err.localizedDescription)
                }

            default:
                return errorResult("Unknown tool: \(name)")
            }
        } catch {
            return errorResult(error.localizedDescription)
        }
    }

    private func performMCPDesktopAction(action: DesktopAction, args: [String: Any]) async throws -> [String: Any] {
        let config = configStore.load()
        let isDryRun = dryRunByDefault || ((args["dry_run"] as? Bool) ?? false) || (config.reviewMode == .dryRun)
        if !isDryRun && screenLockChecker() {
            return errorResult("Desktop action blocked: macOS screen is locked.")
        }
        let geom = ScreenCaptureKitDriver.currentPrimaryGeometry()
        let rawAxSnap = AccessibilityInspector.captureSnapshot(geometry: geom)
        let axSnap = AccessibilityInspector.privacyFilteredSnapshot(
            rawAxSnap,
            blackoutBundleIDs: config.privacyBlackoutBundleIDs
        )

        var resolvedPt: CGPoint?
        var resolvedSecondPt: CGPoint?
        var resolvedLabel: String?

        switch action {
        case let .click(target, _, _), let .doubleClick(target), let .tripleClick(target), let .rightClick(target), let .move(target):
            let res = try await resolveTarget(target: target, geometry: geom, axElements: axSnap.elements, blackoutBundleIDs: config.privacyBlackoutBundleIDs)
            resolvedPt = res.point
            resolvedLabel = res.label
        case let .drag(from, to):
            let r1 = try await resolveTarget(target: from, geometry: geom, axElements: axSnap.elements, blackoutBundleIDs: config.privacyBlackoutBundleIDs)
            let r2 = try await resolveTarget(target: to, geometry: geom, axElements: axSnap.elements, blackoutBundleIDs: config.privacyBlackoutBundleIDs)
            resolvedPt = r1.point
            resolvedSecondPt = r2.point
            resolvedLabel = r1.label
        case let .scroll(target, _, _):
            if let target {
                let res = try await resolveTarget(target: target, geometry: geom, axElements: axSnap.elements, blackoutBundleIDs: config.privacyBlackoutBundleIDs)
                resolvedPt = res.point
                resolvedLabel = res.label
            }
        default:
            break
        }

        let start = ContinuousClock.now
        let risk = SafetyGate.classifyRisk(
            action: action,
            context: rawAxSnap.windowContext,
            resolvedTargetLabel: resolvedLabel
        )
        let verdict = SafetyGate.evaluate(
            action: action,
            context: rawAxSnap.windowContext,
            interactionMode: config.interactionMode,
            reviewMode: isDryRun ? .dryRun : config.reviewMode,
            resolvedTargetLabel: resolvedLabel,
            allowDestructiveInNeverMode: config.allowDestructiveInNeverMode
        )

        let elapsedMs: () -> Int = {
            let d = start.duration(to: .now)
            return max(1, Int(d.components.seconds * 1000) + Int(d.components.attoseconds / 1_000_000_000_000_000))
        }

        switch verdict {
        case let .dryRunPreview(reason):
            await auditLogger.append(
                sessionID: "mcp",
                step: 0,
                action: action.summary,
                risk: risk,
                verdict: "dry_run",
                durationMs: elapsedMs(),
                note: reason
            )
            return textResult(encodePrettyJSON([
                "ok": true,
                "dryRun": true,
                "action": action.summary,
                "logicalX": resolvedPt?.x as Any,
                "logicalY": resolvedPt?.y as Any,
                "note": reason,
            ]))
        case let .confirm(reason), let .block(reason):
            await auditLogger.append(
                sessionID: "mcp",
                step: 0,
                action: action.summary,
                risk: risk,
                verdict: "blocked",
                durationMs: elapsedMs(),
                note: reason
            )
            return errorResult("Confirmation required / blocked via MCP: \(reason)")
        case .allow:
            break
        }

        switch action {
        case let .click(_, button, clicks):
            if let pt = resolvedPt { try await inputDriver.click(at: pt, button: button, clicks: clicks) }
        case .drag:
            if let p1 = resolvedPt, let p2 = resolvedSecondPt { try await inputDriver.drag(from: p1, to: p2) }
        case let .typeText(text, submit):
            try await inputDriver.typeText(text, submit: submit)
        case let .hotkey(keys):
            try await inputDriver.hotkey(keys)
        case let .scroll(_, dx, dy):
            try await inputDriver.scroll(at: resolvedPt, deltaX: dx, deltaY: dy)
        case let .openApp(name):
            try await inputDriver.openApp(name)
        case let .openURL(url):
            try await inputDriver.openURL(url)
        case let .holdMouse(button):
            try await inputDriver.holdMouse(button: button)
        case let .releaseMouse(button):
            try await inputDriver.releaseMouse(button: button)
        default:
            break
        }

        await auditLogger.append(
            sessionID: "mcp",
            step: 0,
            action: action.summary,
            risk: risk,
            verdict: "executed",
            durationMs: elapsedMs()
        )

        return textResult(encodePrettyJSON([
            "ok": true,
            "dryRun": false,
            "action": action.summary,
            "logicalX": resolvedPt?.x as Any,
            "logicalY": resolvedPt?.y as Any,
        ]))
    }

    private func listActiveDisplaysPayload() -> [String: Any] {
        var count: UInt32 = 0
        let countStatus = CGGetActiveDisplayList(0, nil, &count)
        var displays: [[String: Any]] = []
        if countStatus == .success, count > 0 {
            var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
            var actualCount: UInt32 = 0
            if CGGetActiveDisplayList(count, &ids, &actualCount) == .success {
                let mainID = CGMainDisplayID()
                for displayID in ids.prefix(Int(actualCount)) {
                    let bounds = CGDisplayBounds(displayID)
                    let mode = CGDisplayCopyDisplayMode(displayID)
                    let logicalW = Double(bounds.width)
                    let logicalH = Double(bounds.height)
                    let pixelW = mode?.pixelWidth ?? Int(CGDisplayPixelsWide(displayID))
                    let pixelH = mode?.pixelHeight ?? Int(CGDisplayPixelsHigh(displayID))
                    let scale = max(1.0, Double(pixelW) / max(1.0, logicalW))
                    displays.append([
                        "displayID": Int(displayID),
                        "isMain": displayID == mainID,
                        "logicalOriginX": Double(bounds.origin.x),
                        "logicalOriginY": Double(bounds.origin.y),
                        "logicalWidth": logicalW,
                        "logicalHeight": logicalH,
                        "pixelWidth": pixelW,
                        "pixelHeight": pixelH,
                        "backingScaleFactor": scale,
                    ])
                }
            }
        }
        return [
            "count": displays.count,
            "displays": displays,
        ]
    }

    private func resolveAnnotationTarget(target: ActionTarget, geometry: DisplayGeometry) async throws -> (point: CGPoint, width: Double?, height: Double?) {
        if case let .box(box) = target {
            let rect = try CoordinateNormalizer.resolveBoxRect(box, geometry: geometry)
            return (CGPoint(x: rect.centerLogicalX, y: rect.centerLogicalY), rect.logicalWidth, rect.logicalHeight)
        }
        let blackoutIDs = configStore.load().privacyBlackoutBundleIDs
        let axSnap = AccessibilityInspector.privacyFilteredSnapshot(
            AccessibilityInspector.captureSnapshot(geometry: geometry),
            blackoutBundleIDs: blackoutIDs
        )
        if case let .elementID(id) = target, let el = AccessibilityInspector.resolveElementID(id, in: axSnap.elements) {
            return (CGPoint(x: el.logicalCenterX, y: el.logicalCenterY), max(12.0, el.frameWidth), max(12.0, el.frameHeight))
        }
        let res = try await resolveTarget(target: target, geometry: geometry, axElements: axSnap.elements, blackoutBundleIDs: blackoutIDs)
        return (res.point, nil, nil)
    }

    private func resolvePointOnly(target: ActionTarget, geometry: DisplayGeometry) async throws -> CGPoint {
        let blackoutIDs = configStore.load().privacyBlackoutBundleIDs
        let axSnap = AccessibilityInspector.privacyFilteredSnapshot(
            AccessibilityInspector.captureSnapshot(geometry: geometry),
            blackoutBundleIDs: blackoutIDs
        )
        let res = try await resolveTarget(target: target, geometry: geometry, axElements: axSnap.elements, blackoutBundleIDs: blackoutIDs)
        return res.point
    }

    private func resolveTarget(
        target: ActionTarget,
        geometry: DisplayGeometry,
        axElements: [UIElementSummary],
        blackoutBundleIDs: [String]
    ) async throws -> (point: CGPoint, label: String?) {
        switch target {
        case let .point(spec):
            let resolved = try CoordinateNormalizer.resolve(point: spec, geometry: geometry)
            return (CGPoint(x: resolved.logicalX, y: resolved.logicalY), nil)
        case let .box(box):
            let resolved = try CoordinateNormalizer.resolveBox(box, geometry: geometry)
            return (CGPoint(x: resolved.logicalX, y: resolved.logicalY), nil)
        case let .elementID(id):
            guard let el = AccessibilityInspector.resolveElementID(id, in: axElements) else {
                throw AgentSessionError.targetNotFound("Accessibility element #\(id) not found.")
            }
            return (CGPoint(x: el.logicalCenterX, y: el.logicalCenterY), el.bestLabel)
        case let .query(query):
            if let el = AccessibilityInspector.resolveSemanticQuery(query, in: axElements) {
                return (CGPoint(x: el.logicalCenterX, y: el.logicalCenterY), el.bestLabel)
            }
            let frame = try await capturer.capture(maxDimension: 1440, blackoutBundleIDs: blackoutBundleIDs)
            if let img = frame.cgImage {
                let items = try await VisionOCREngine.recognizeText(in: img, geometry: frame.geometry)
                if let hit = VisionOCREngine.findBestMatch(query: query, in: items) {
                    return (CGPoint(x: hit.logicalCenterX, y: hit.logicalCenterY), hit.text)
                }
            }
            throw AgentSessionError.targetNotFound("No UI element or OCR match for \"\(query)\".")
        }
    }

    private func handleMemoryTool(args: [String: Any]) -> [String: Any] {
        let action = ((args["action"] as? String) ?? "stats").lowercased()
        switch action {
        case "reset":
            try? learningStore.reset()
            return textResult(encodePrettyJSON(["ok": true, "reset": true]))
        case "teach":
            guard let rule = args["rule"] as? String, !rule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return errorResult("Missing required argument `rule` for teach.")
            }
            let appID = args["app_bundle_id"] as? String
            do {
                let lesson = try learningStore.teachLesson(rule, appBundleID: appID)
                return textResult(encodePrettyJSON([
                    "ok": true,
                    "lessonID": lesson.id,
                    "rule": lesson.rule,
                    "scope": lesson.appBundleID ?? "global",
                ]))
            } catch {
                return errorResult(error.localizedDescription)
            }
        case "query":
            let goal = (args["goal"] as? String) ?? ""
            let appID = (args["app_bundle_id"] as? String) ?? ""
            let guidance = learningStore.retrieveGuidance(goal: goal, appBundleID: appID)
            return textResult(encodePrettyJSON([
                "ok": true,
                "playbooks": guidance.playbooks.count,
                "anchors": guidance.anchors.count,
                "lessons": guidance.lessons.count,
                "promptSection": guidance.formattedPromptSection(),
            ]))
        default:
            let mem = learningStore.load()
            return textResult(encodePrettyJSON([
                "ok": true,
                "totalSessionsLearned": mem.totalSessionsLearned,
                "playbooks": mem.playbooks.count,
                "uiAnchors": mem.uiAnchors.count,
                "lessons": mem.lessons.count,
            ]))
        }
    }

    private func textResult(_ text: String) -> [String: Any] {
        [
            "content": [
                ["type": "text", "text": text],
            ],
        ]
    }

    private func errorResult(_ message: String) -> [String: Any] {
        [
            "isError": true,
            "content": [
                ["type": "text", "text": message],
            ],
        ]
    }

    private func encodePrettyJSON(_ obj: [String: Any]) -> String {
        let sanitized = obj.compactMapValues { value -> Any? in
            if case Optional<Any>.none = value { return nil }
            return value
        }
        guard let data = try? JSONSerialization.data(withJSONObject: sanitized, options: [.prettyPrinted, .sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    private func encodeJSONRPCResult(id: Any, result: [String: Any]) -> String {
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "result": result,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let str = String(data: data, encoding: .utf8) else {
            return "{\"jsonrpc\":\"2.0\",\"id\":null,\"result\":{}}"
        }
        return str
    }

    private func encodeJSONRPCError(id: Any, code: Int, message: String) -> String {
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "error": [
                "code": code,
                "message": message,
            ],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let str = String(data: data, encoding: .utf8) else {
            return "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32603,\"message\":\"Internal error\"}}"
        }
        return str
    }
}
