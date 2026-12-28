import CoreGraphics
import Foundation
import ZeusBrain
import ZeusCore
import ZeusDesktop
import ZeusVoice

private enum MCPInputError: Error, LocalizedError {
    case invalidPath(String)

    var errorDescription: String? {
        switch self {
        case let .invalidPath(message): message
        }
    }
}

public final class MCPServer: @unchecked Sendable {
    public typealias TaskConfirmation = @Sendable (String) async -> Bool
    private let taskConfirmation: TaskConfirmation?
    private let configStore: ConfigStore
    private let keychainStore: KeychainStore
    private let capturer: ScreenCapturing
    private let inputDriver: DesktopInputDriver
    private let auditLogger: AuditLogger
    private let learningStore: SelfLearningStore
    private let overlayIPC: OverlayIPCClient
    private let screenLockChecker: @Sendable () -> Bool
    private let windowsInSight: @Sendable () -> [WindowContextSnapshot]
    private let dryRunByDefault: Bool
    private let notesStore: NotesStore
    private let taskQueueStore: TaskQueueStore
    private let historyStore: HistoryStore
    private let homeDirectory: URL
    private let moviesDirectory: URL
    private let remoteLock = NSLock()
    private var remoteSession: RemoteDesktopSession?
    private var remoteStream: LiveScreenStream?

    public init(
        configStore: ConfigStore = ConfigStore(),
        keychainStore: KeychainStore = KeychainStore(),
        capturer: ScreenCapturing = ScreenCaptureKitDriver(),
        inputDriver: DesktopInputDriver = CoreGraphicsInputDriver(),
        auditLogger: AuditLogger = AuditLogger(),
        learningStore: SelfLearningStore = SelfLearningStore(),
        overlayIPC: OverlayIPCClient = OverlayIPCClient(),
        screenLockChecker: @escaping @Sendable () -> Bool = { ScreenLockInspector.isScreenLocked() },
        windowsInSight: @escaping @Sendable () -> [WindowContextSnapshot] = { WindowOwner.windowsInSight() },
        dryRunByDefault: Bool = false,
        notesStore: NotesStore = NotesStore(),
        taskQueueStore: TaskQueueStore = TaskQueueStore(),
        historyStore: HistoryStore = HistoryStore(),
        homeDirectory: URL? = nil,
        moviesDirectory: URL? = nil,
        taskConfirmation: TaskConfirmation? = nil
    ) {
        self.taskConfirmation = taskConfirmation
        self.configStore = configStore
        self.keychainStore = keychainStore
        self.capturer = capturer
        self.inputDriver = inputDriver
        self.auditLogger = auditLogger
        self.learningStore = learningStore
        self.overlayIPC = overlayIPC
        self.screenLockChecker = screenLockChecker
        self.windowsInSight = windowsInSight
        self.dryRunByDefault = dryRunByDefault
        self.notesStore = notesStore
        self.taskQueueStore = taskQueueStore
        self.historyStore = historyStore
        let resolvedHome = (homeDirectory ?? FileManager.default.homeDirectoryForCurrentUser)
            .standardizedFileURL
        self.homeDirectory = resolvedHome
        self.moviesDirectory = (moviesDirectory
            ?? resolvedHome.appendingPathComponent("Movies/Zeus", isDirectory: true))
            .standardizedFileURL
    }

    /// The control under the pointer and the one looked for can have different names. A destructive one decides.
    static func riskierLabel(
        hit: String?, resolved: String?, action: DesktopAction, context: WindowContextSnapshot
    ) -> String? {
        if let resolved,
           SafetyGate.classifyRisk(action: action, context: context, resolvedTargetLabel: resolved) == .destructive {
            return resolved
        }
        return hit ?? resolved
    }

    public func runStdioLoop() async {
        let lines = AsyncStream<String> { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                while let line = Swift.readLine(strippingNewline: true) {
                    continuation.yield(line)
                }
                continuation.finish()
            }
        }
        for await line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if let response = await handleLine(trimmed),
               let lineData = (response + "\n").data(using: .utf8) {
                FileHandle.standardOutput.write(lineData)
            }
        }
        let oldStream: LiveScreenStream? = remoteLock.withLock {
            remoteSession?.stop()
            remoteSession = nil
            let stream = remoteStream
            remoteStream = nil
            return stream
        }
        if let oldStream {
            await oldStream.stop()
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
                "name": "zeus_ink",
                "description": "Apply Skydive Ink DSL lines (circle, line, box, polyline, arc, platter, label, text1, pen1..7, eraser, bg, selection, up, clear, sleep) on the live Zeus.app overlay canvas.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "commands": ["type": "array", "items": ["type": "string"]],
                        "command": ["type": "string"],
                        "clear": ["type": "boolean"],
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
                        "action": ["type": "string", "enum": ["stats", "query", "teach", "suggestions", "reset"]],
                        "goal": ["type": "string"],
                        "app_bundle_id": ["type": "string"],
                        "rule": ["type": "string"],
                    ],
                ],
            ],
            [
                "name": "zeus_run_task",
                "description": "Run Zeus's full autonomous vision loop to complete or visually guide a desktop task. Actions requiring review are denied unless the server was started with --interactive for local approval.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "goal": ["type": "string"],
                        "provider": ["type": "string"],
                        "model": ["type": "string"],
                        "mode": ["type": "string", "enum": ["act", "guide"]],
                        "dry_run": ["type": "boolean"],
                        "max_steps": ["type": "integer"],
                        "executor": ["type": "boolean", "description": "Carry the task through without asking, except at the hard guards."],
                        "unlimited": ["type": "boolean", "description": "No limit on steps and time."],
                        "mandate_id": ["type": "string", "description": "Use this standing mandate."],
                    ],
                    "required": ["goal"],
                ],
            ],
            [
                "name": "zeus_notes",
                "description": "Skydive-style notes VFS (notes.md, task1/notes.md, memory.md, preferences.md). Actions: list, read, write, append, delete.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "action": ["type": "string", "enum": ["list", "read", "write", "append", "delete"]],
                        "path": ["type": "string"],
                        "content": ["type": "string"],
                    ],
                    "required": ["action"],
                ],
            ],
            [
                "name": "zeus_tasks",
                "description": "Priority task queue (Skydive task list parity). Actions: list, add, next, activate, complete, remove, priority.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "action": ["type": "string", "enum": ["list", "add", "next", "activate", "complete", "remove", "priority"]],
                        "title": ["type": "string"],
                        "detail": ["type": "string"],
                        "priority": ["type": "integer"],
                        "id": ["type": "string"],
                    ],
                    "required": ["action"],
                ],
            ],
            [
                "name": "zeus_history",
                "description": "Query persisted ZEUS session history (recent sessions, search by goal/action, transcript, or reindex JSONL into SQLite).",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "action": ["type": "string", "enum": ["recent", "search", "transcript", "reindex"]],
                        "query": ["type": "string"],
                        "session_id": ["type": "string"],
                        "limit": ["type": "integer"],
                    ],
                ],
            ],
            [
                "name": "zeus_remote",
                "description": "Control ZEUS Remote Desktop (Skydive RemoteScreen parity): pairing-code protected browser player streaming JPEG/H.264/H.265 screen frames with remote pointer/keyboard input.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "action": ["type": "string", "enum": ["status", "start", "stop"]],
                        "port": ["type": "integer"],
                        "remote_scale": ["type": "integer"],
                        "fps": ["type": "integer"],
                        "codec": ["type": "string", "enum": ["jpeg", "h264", "hevc"]],
                        "require_pairing": ["type": "boolean", "description": "Always enforced by MCP (pairing is mandatory over MCP)."],
                        "allow_remote_input": ["type": "boolean"],
                    ],
                    "required": ["action"],
                ],
            ],
            [
                "name": "zeus_decide",
                "description": "Run the cheap local speech decision tier: is this transcript addressed to Zeus, is the user done, and is the instruction risky? Optional local Ollama first-token logprob confidence.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "transcript": ["type": "string"],
                        "is_running": ["type": "boolean"],
                        "pending_confirmation": ["type": "boolean"],
                        "threshold": ["type": "number"],
                        "use_ollama": ["type": "boolean"],
                        "use_decision2": ["type": "boolean"],
                        "model": ["type": "string"],
                    ],
                    "required": ["transcript"],
                ],
            ],
            [
                "name": "zeus_movie",
                "description": "Export a recorded ZEUS session as a .mov movie with replay cards (or captured frames), optional audio and embedded instructions.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "action": ["type": "string", "enum": ["export"]],
                        "session_id": ["type": "string"],
                        "output": ["type": "string", "description": "Destination .mov confined to ~/Movies/Zeus (relative paths resolve inside it)."],
                        "audio_path": ["type": "string", "description": "Optional WAV/M4A/MP3/AIFF/CAF narration inside your home directory."],
                        "seconds_per_step": ["type": "number"],
                    ],
                    "required": ["action"],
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
                let cred = keychainStore.resolveCredential(for: config.provider, allowInteractiveUI: false)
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

            case "zeus_ink":
                return await handleInkTool(args: args)

            case "zeus_list_displays":
                return textResult(encodePrettyJSON(listActiveDisplaysPayload()))

            case "zeus_memory":
                return handleMemoryTool(args: args)

            case "zeus_notes":
                return handleNotesTool(args: args)

            case "zeus_tasks":
                return handleTasksTool(args: args)

            case "zeus_history":
                return handleHistoryTool(args: args)

            case "zeus_remote":
                return await handleRemoteTool(args: args)

            case "zeus_decide":
                return await handleDecideTool(args: args)

            case "zeus_movie":
                return await handleMovieTool(args: args)

            case "zeus_run_task":
                guard let goal = args["goal"] as? String, !goal.isEmpty else {
                    return errorResult("Missing required argument `goal`.")
                }
                var config = configStore.load()
                let savedProvider = config.provider
                if let rawProv = args["provider"] {
                    guard let provStr = rawProv as? String, let prov = ProviderKind(rawValue: provStr) else {
                        return errorResult("Invalid provider override.")
                    }
                    if savedProvider.isLocalOnly && !prov.isLocalOnly {
                        return [
                            "content": [["type": "text", "text": encodePrettyJSON([
                                "ok": false,
                                "policy_clamped": true,
                                "effective_provider": savedProvider.rawValue,
                                "error": "Local-only privacy policy active: caller cannot escalate from \(savedProvider.rawValue) to cloud provider \(prov.rawValue) over MCP.",
                            ])]],
                            "isError": true,
                        ]
                    }
                    // Never the address entered for another service: the key would go there.
                    config = config.using(prov)
                }
                if let model = args["model"] as? String, !model.isEmpty {
                    config.model = model
                }
                let requestedMode: InteractionMode?
                if let requested = args["mode"] {
                    guard let raw = requested as? String, let mode = InteractionMode(rawValue: raw) else {
                        return errorResult("Invalid interaction mode.")
                    }
                    requestedMode = mode
                } else {
                    requestedMode = nil
                }
                let requestedDryRun: Bool?
                if let rawDryRun = args["dry_run"] {
                    guard let parsedDryRun = rawDryRun as? Bool else {
                        return errorResult("Invalid dry_run: must be a boolean.")
                    }
                    requestedDryRun = parsedDryRun
                } else {
                    requestedDryRun = nil
                }
                let effectiveDryRun = dryRunByDefault || config.reviewMode == .dryRun || (requestedDryRun == true)
                let modeClamped = (requestedMode == .act && config.interactionMode == .guide)
                let dryRunClamped = (requestedDryRun == false && effectiveDryRun)
                if modeClamped || dryRunClamped {
                    var reasons: [String] = []
                    if dryRunClamped {
                        reasons.append("Dry run policy active: caller cannot disable dry_run over MCP.")
                    }
                    if modeClamped {
                        reasons.append("Guide mode policy active: caller cannot escalate to act mode over MCP.")
                    }
                    return [
                        "content": [["type": "text", "text": encodePrettyJSON([
                            "ok": false,
                            "policy_clamped": true,
                            "effective_mode": config.interactionMode.rawValue,
                            "effective_review_mode": effectiveDryRun ? ReviewMode.dryRun.rawValue : config.reviewMode.rawValue,
                            "dry_run": effectiveDryRun,
                            "error": reasons.joined(separator: " "),
                        ])]],
                        "isError": true,
                    ]
                }
                if requestedMode == .guide {
                    config.interactionMode = .guide
                }
                if let maxSteps = args["max_steps"] as? Int, maxSteps > 0 {
                    config.maxSteps = TaskLimits.steps(maxSteps, executorMode: config.executorPolicyMode)
                }
                let dryRun = effectiveDryRun
                if dryRun {
                    config.reviewMode = .dryRun
                }
                if !dryRun && config.interactionMode != .guide {
                    if args["executor"] as? Bool == true {
                        config.executorPolicyMode = true
                        config.reviewMode = .never
                        config.allowVaultAutofill = true
                    }
                    if args["unlimited"] as? Bool == true {
                        config.unlimitedMissionLimits = true
                    }
                }
                let mandateStore = MandateStore()
                let modelResults = ModelResultStore()
                let activeMandate: MissionMandate?
                if let mandateID = args["mandate_id"] as? String, !mandateID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    guard let found = mandateStore.mandate(id: mandateID), found.isActive() else {
                        return errorResult("Mandate \"\(mandateID)\" was not found or is inactive.")
                    }
                    activeMandate = found
                } else if config.autoMatchMandates {
                    activeMandate = mandateStore.match(goal: goal)
                } else {
                    activeMandate = nil
                }
                let needsVault = config.allowVaultAutofill || activeMandate?.allows(.vaultFill) == true
                if args["provider"] == nil, args["model"] == nil {
                    config = ProviderFactory.choice(for: goal, config: config, store: modelResults).config
                }
                let client = ProviderFactory.makeClient(config: config, keychain: keychainStore)
                let session = AgentSession(
                    goal: goal,
                    config: config,
                    planner: client,
                    capturer: capturer,
                    inputDriver: dryRun ? DryRunInputDriver() : inputDriver,
                    auditLogger: auditLogger,
                    sessionsDirectory: historyStore.directory,
                    learningStore: learningStore,
                    blindVault: needsVault ? KeychainBlindVault() : nil,
                    activeMandate: activeMandate,
                    mandateStore: mandateStore,
                    confirmationHandler: taskConfirmation,
                    screenLockChecker: screenLockChecker,
                    escalationPlannerProvider: ProviderFactory.escalation(for: config, keychain: keychainStore),
                    refusalFallbackProvider: ProviderFactory.refusalFallback(for: config, keychain: keychainStore),
                    modelResults: modelResults
                )
                let res = await session.run(autoDenyConfirmations: taskConfirmation == nil)
                switch res {
                case let .success(summary):
                    return textResult(encodePrettyJSON([
                        "ok": true,
                        "summary": summary,
                        "outcome": await session.lastOutcome?.json ?? [:],
                        "effective_mode": config.interactionMode.rawValue,
                        "effective_review_mode": config.reviewMode.rawValue,
                        "dry_run": dryRun,
                        "model": "\(config.provider.rawValue)/\(config.model)",
                    ]))
                case let .failure(err):
                    return errorResult(encodePrettyJSON([
                        "ok": false,
                        "error": err.localizedDescription,
                        "outcome": await session.lastOutcome?.json ?? [:],
                    ]))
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
            blackoutBundleIDs: config.privacyBlackoutBundleIDs,
            incognitoShieldEnabled: config.incognitoShieldEnabled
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

        // Resolved names may come from OCR or an AX value. Compare only like hit tests.
        let initialHit = resolvedPt.flatMap { AccessibilityInspector.actionLabelAt(logicalPoint: $0) }
        let start = ContinuousClock.now
        let elapsedMs: () -> Int = {
            let d = start.duration(to: .now)
            return max(1, Int(d.components.seconds * 1000) + Int(d.components.attoseconds / 1_000_000_000_000_000))
        }
        let report = SafetyGate.reportingAction(action, context: rawAxSnap.windowContext)
        let effectiveInitialLabel = Self.riskierLabel(
            hit: initialHit, resolved: resolvedLabel, action: action, context: rawAxSnap.windowContext
        )
        if !isDryRun && config.interactionMode != .guide && SafetyGate.targetsFocusedWindow(action)
            && SafetyGate.isProtectedWindow(
                rawAxSnap.windowContext,
                blackoutBundleIDs: config.privacyBlackoutBundleIDs,
                incognitoShieldEnabled: config.incognitoShieldEnabled
            ) {
            let reason = "Protected app is in front — desktop input is blocked."
            await auditLogger.append(
                sessionID: "mcp",
                step: 0,
                action: report.summary,
                risk: .destructive,
                verdict: "blocked",
                durationMs: elapsedMs(),
                note: reason
            )
            return errorResult("Confirmation required / blocked via MCP: \(reason)")
        }
        let risk = SafetyGate.classifyRisk(
            action: action,
            context: rawAxSnap.windowContext,
            resolvedTargetLabel: effectiveInitialLabel
        )
        let verdict = SafetyGate.evaluate(
            action: action,
            context: rawAxSnap.windowContext,
            interactionMode: config.interactionMode,
            reviewMode: isDryRun ? .dryRun : config.reviewMode,
            resolvedTargetLabel: effectiveInitialLabel,
            allowDestructiveInNeverMode: config.allowDestructiveInNeverMode,
            executorPolicyMode: config.executorPolicyMode,
            maxAutoSpendUSD: config.maxAutoSpendUSD
        )

        switch verdict {
        case let .dryRunPreview(reason):
            await auditLogger.append(
                sessionID: "mcp",
                step: 0,
                action: report.summary,
                risk: risk,
                verdict: "dry_run",
                durationMs: elapsedMs(),
                note: reason
            )
            return textResult(encodePrettyJSON([
                "ok": true,
                "dryRun": true,
                "action": report.summary,
                "logicalX": resolvedPt?.x as Any,
                "logicalY": resolvedPt?.y as Any,
                "note": reason,
            ]))
        case let .confirm(reason), let .block(reason):
            await auditLogger.append(
                sessionID: "mcp",
                step: 0,
                action: report.summary,
                risk: risk,
                verdict: "blocked",
                durationMs: elapsedMs(),
                note: reason
            )
            return errorResult("Confirmation required / blocked via MCP: \(reason)")
        case .allow:
            break
        }

        if WindowOwner.screenshotShowsProtected(action, blackoutBundleIDs: config.privacyBlackoutBundleIDs,
                                                incognitoShieldEnabled: config.incognitoShieldEnabled, windows: windowsInSight) {
            await auditLogger.append(sessionID: "mcp", step: 0, action: report.summary, risk: .destructive, verdict: "blocked",
                                     durationMs: elapsedMs(), note: WindowOwner.screenshotRefusal)
            return errorResult("Blocked via MCP: \(WindowOwner.screenshotRefusal)")
        }
        let current = AccessibilityInspector.captureSnapshot(geometry: geom).windowContext
        if SafetyGate.targetsFocusedWindow(action)
            && SafetyGate.isProtectedWindow(
                current,
                blackoutBundleIDs: config.privacyBlackoutBundleIDs,
                incognitoShieldEnabled: config.incognitoShieldEnabled
            ) {
            let reason = "Protected app is in front — desktop input is blocked."
            await auditLogger.append(
                sessionID: "mcp",
                step: 0,
                action: report.summary,
                risk: .destructive,
                verdict: "blocked",
                durationMs: elapsedMs(),
                note: reason
            )
            return errorResult("Confirmation required / blocked via MCP: \(reason)")
        }
        let hit = resolvedPt.flatMap { AccessibilityInspector.actionLabelAt(logicalPoint: $0) }
        guard !Task.isCancelled, !screenLockChecker(),
              SafetyGate.targetIsStable(action: action, expected: rawAxSnap.windowContext, current: current,
                                        originalLabel: initialHit, currentLabel: hit),
              SafetyGate.evaluate(action: action, context: current, interactionMode: config.interactionMode,
                                  reviewMode: config.reviewMode, resolvedTargetLabel: hit ?? resolvedLabel,
                                  allowDestructiveInNeverMode: config.allowDestructiveInNeverMode,
                                  executorPolicyMode: config.executorPolicyMode,
                                  maxAutoSpendUSD: config.maxAutoSpendUSD) == .allow else {
            await auditLogger.append(
                sessionID: "mcp",
                step: 0,
                action: report.summary,
                risk: risk,
                verdict: "blocked",
                durationMs: elapsedMs(),
                note: "Desktop target changed or requires review before dispatch."
            )
            return errorResult("Desktop target changed or requires review. No action sent.")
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
            action: report.summary,
            risk: risk,
            verdict: "executed",
            durationMs: elapsedMs()
        )

        return textResult(encodePrettyJSON([
            "ok": true,
            "dryRun": false,
            "action": report.summary,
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


    private func handleNotesTool(args: [String: Any]) -> [String: Any] {
        let store = notesStore
        let action = ((args["action"] as? String) ?? "list").lowercased()
        let path = (args["path"] as? String) ?? NotesStore.defaultNotePath
        do {
            switch action {
            case "list":
                return textResult(encodePrettyJSON(["ok": true, "notes": store.list()]))
            case "read":
                guard let content = store.read(path) else {
                    return errorResult("Note \(path) not found.")
                }
                guard let normalized = NotesStore.normalize(path) else {
                    return errorResult("Invalid note path \(path).")
                }
                return textResult(encodePrettyJSON(["ok": true, "path": normalized, "content": content]))
            case "write":
                let content = (args["content"] as? String) ?? ""
                let normalized = try store.write(path, content: content)
                return textResult(encodePrettyJSON(["ok": true, "path": normalized, "bytes": content.utf8.count]))
            case "append":
                let content = (args["content"] as? String) ?? ""
                let normalized = try store.append(path, text: content)
                return textResult(encodePrettyJSON(["ok": true, "path": normalized, "appended": content.utf8.count]))
            case "delete":
                try store.delete(path)
                return textResult(encodePrettyJSON(["ok": true, "deleted": path]))
            default:
                return errorResult("Unknown notes action: \(action)")
            }
        } catch {
            return errorResult(error.localizedDescription)
        }
    }

    private func handleTasksTool(args: [String: Any]) -> [String: Any] {
        let store = taskQueueStore
        let action = ((args["action"] as? String) ?? "list").lowercased()
        do {
            switch action {
            case "list":
                let tasks = store.list().map(Self.taskPayload)
                return textResult(encodePrettyJSON(["ok": true, "tasks": tasks]))
            case "add":
                guard let title = args["title"] as? String else {
                    return errorResult("Missing required argument `title` for add.")
                }
                let task = try store.add(
                    title: title,
                    detail: (args["detail"] as? String) ?? "",
                    priority: (args["priority"] as? Int) ?? 0
                )
                return textResult(encodePrettyJSON(["ok": true, "task": Self.taskPayload(task)]))
            case "next":
                guard let task = store.next() else {
                    return textResult(encodePrettyJSON(["ok": true, "task": NSNull()]))
                }
                return textResult(encodePrettyJSON(["ok": true, "task": Self.taskPayload(task)]))
            case "activate":
                let task = try store.activate((args["id"] as? String) ?? "")
                return textResult(encodePrettyJSON(["ok": true, "task": Self.taskPayload(task)]))
            case "complete":
                let task = try store.complete((args["id"] as? String) ?? "")
                return textResult(encodePrettyJSON(["ok": true, "task": Self.taskPayload(task)]))
            case "priority":
                let task = try store.setPriority((args["id"] as? String) ?? "", priority: (args["priority"] as? Int) ?? 0)
                return textResult(encodePrettyJSON(["ok": true, "task": Self.taskPayload(task)]))
            case "remove":
                try store.remove((args["id"] as? String) ?? "")
                return textResult(encodePrettyJSON(["ok": true, "removed": args["id"] ?? ""]))
            default:
                return errorResult("Unknown tasks action: \(action)")
            }
        } catch {
            return errorResult(error.localizedDescription)
        }
    }

    private static func taskPayload(_ task: ZeusTask) -> [String: Any] {
        [
            "id": task.id.uuidString,
            "short_id": task.idPrefix,
            "title": task.title,
            "detail": task.detail,
            "priority": task.priority,
            "status": task.status.rawValue,
        ]
    }

    private func handleHistoryTool(args: [String: Any]) -> [String: Any] {
        let store = historyStore
        let action = ((args["action"] as? String) ?? "recent").lowercased()
        if action == "reindex" {
            let index = HistoryIndex(transcriptDirectory: store.directory, backend: .sqlite)
            do {
                let count = try index.reindex(force: true)
                return textResult(encodePrettyJSON(["ok": true, "indexed": count, "backend": "sqlite"]))
            } catch {
                return errorResult("SQLite reindex failed: \(error.localizedDescription)")
            }
        }
        if action == "transcript" {
            guard let sessionID = (args["session_id"] as? String) ?? (args["id"] as? String), !sessionID.isEmpty else {
                return errorResult("Missing required argument `session_id` for transcript.")
            }
            do {
                let transcript = try store.transcript(sessionID: sessionID)
                let steps: [[String: Any]] = transcript.steps.enumerated().map { offset, step in
                    [
                        "index": offset,
                        "step": step.step,
                        "timestamp": step.timestamp,
                        "action": step.actionSummary,
                        "risk": step.risk,
                        "verdict": step.verdict,
                        "logical_x": step.logicalX ?? NSNull(),
                        "logical_y": step.logicalY ?? NSNull(),
                        "frame_changed": step.frameChanged,
                        "latency_ms": step.latencyMs,
                        "steering": step.steeringDirectives,
                    ] as [String: Any]
                }
                return textResult(encodePrettyJSON([
                    "ok": true,
                    "session": [
                        "id": transcript.sessionID,
                        "goal": transcript.goal,
                        "provider": transcript.provider.rawValue,
                        "model": transcript.model,
                        "mode": transcript.interactionMode.rawValue,
                        "review_mode": transcript.reviewMode.rawValue,
                        "started_at": transcript.startedAt,
                        "ended_at": transcript.endedAt ?? NSNull(),
                        "outcome": transcript.outcome,
                        "final_summary": transcript.finalSummary ?? NSNull(),
                        "task_outcome": transcript.taskOutcome?.json ?? NSNull(),
                    ] as [String: Any],
                    "steps": steps,
                ]))
            } catch {
                return errorResult("Session transcript not found: \(sessionID)")
            }
        }
        let limit = max(1, min(100, (args["limit"] as? Int) ?? 20))
        let summaries: [HistorySessionSummary]
        switch action {
        case "search":
            summaries = store.search((args["query"] as? String) ?? "", limit: limit)
        default:
            summaries = store.recent(limit: limit)
        }
        let payload: [[String: Any]] = summaries.map { s in
            [
                "id": s.id,
                "goal": s.goal,
                "provider": s.provider,
                "model": s.model,
                "started_at": s.startedAt,
                "ended_at": s.endedAt ?? NSNull(),
                "outcome": s.outcome,
                "final_summary": s.finalSummary ?? NSNull(),
                "steps": s.stepCount,
            ]
        }
        return textResult(encodePrettyJSON(["ok": true, "sessions": payload]))
    }

    private func handleRemoteTool(args: [String: Any]) async -> [String: Any] {
        let action = ((args["action"] as? String) ?? "status").lowercased()
        let config = configStore.load()
        switch action {
        case "start":
            if dryRunByDefault || config.reviewMode == .dryRun || config.interactionMode == .guide {
                return errorResult("Remote desktop cannot start in dry-run or Guide mode. Switch to Act mode with live review first.")
            }
            var remote = config.remoteDesktop
            if let port = args["port"] as? Int, let parsed = UInt16(exactly: port) { remote.port = parsed }
            if let scale = args["remote_scale"] as? Int { remote.remoteScale = scale }
            if let fps = args["fps"] as? Int { remote.fps = fps }
            if let raw = args["codec"] as? String, let codec = RemoteVideoCodec(rawValue: raw.lowercased()) {
                remote.codec = codec
            }
            // MCP callers may never disable pairing: an unpaired listener would
            // expose remote control of the Mac without a secret.
            remote.requirePairing = true
            if let allow = args["allow_remote_input"] as? Bool { remote.allowRemoteInput = allow }
            // LAN exposure is a local CLI/Settings action; MCP sessions bind loopback only.
            remote.allowLAN = false
            remote.enabled = true
            let remoteCapturer: ScreenCapturing
            let streamToStore: LiveScreenStream?
            if capturer is ScreenCaptureKitDriver {
                let stream = LiveScreenStream(ringCapacity: 4)
                try? await stream.start(
                    maxDimension: max(1280, remote.remoteScale),
                    blackoutBundleIDs: config.privacyBlackoutBundleIDs,
                    frameRate: max(12, remote.fps),
                    compressionQuality: 0.7,
                    incognitoShieldEnabled: config.incognitoShieldEnabled
                )
                remoteCapturer = stream
                streamToStore = stream
            } else {
                remoteCapturer = capturer
                streamToStore = nil
            }
            do {
                let session = RemoteDesktopSession(
                    configuration: remote,
                    capturer: remoteCapturer,
                    inputDriver: RemoteDesktopInputDriver(
                        geometryProvider: { ScreenCaptureKitDriver.currentPrimaryGeometry() },
                        contextProvider: { AccessibilityInspector.captureWindowContext() },
                        interactionMode: config.interactionMode,
                        reviewMode: config.reviewMode,
                        allowDestructiveInNeverMode: config.allowDestructiveInNeverMode,
                        executorPolicyMode: config.executorPolicyMode,
                        maxAutoSpendUSD: config.maxAutoSpendUSD,
                        privacyBlackoutBundleIDs: config.privacyBlackoutBundleIDs,
                        incognitoShieldEnabled: config.incognitoShieldEnabled,
                        auditLogger: auditLogger,
                        sessionID: "mcp-remote"
                    ),
                    blackoutBundleIDs: config.privacyBlackoutBundleIDs,
                    incognitoShieldEnabled: config.incognitoShieldEnabled
                )
                let info = try await session.start()
                let oldStream: LiveScreenStream? = remoteLock.withLock {
                    remoteSession?.stop()
                    remoteSession = session
                    let prev = remoteStream
                    remoteStream = streamToStore
                    return prev
                }
                if let oldStream {
                    await oldStream.stop()
                }
                return textResult(encodePrettyJSON([
                    "ok": true,
                    "running": true,
                    "port": Int(info.port),
                    "pairingCode": info.pairingCode,
                    "playerURL": info.playerURLString,
                    "streamURL": info.streamURLString,
                    "codec": info.codec.rawValue,
                    "remoteScale": info.remoteScale,
                    "fps": info.fps,
                    "pairingRequired": true,
                    "allowLAN": info.allowLAN,
                ]))
            } catch {
                if let streamToStore {
                    await streamToStore.stop()
                }
                return errorResult("Remote desktop failed to start: \(error.localizedDescription)")
            }
        case "stop":
            let stream: LiveScreenStream? = remoteLock.withLock {
                remoteSession?.stop()
                remoteSession = nil
                let old = remoteStream
                remoteStream = nil
                return old
            }
            if let stream { await stream.stop() }
            return textResult(encodePrettyJSON(["ok": true, "running": false]))
        default:
            let (status, isRunning) = remoteLock.withLock { (remoteSession?.status(), remoteSession != nil) }
            var payload: [String: Any] = [
                "ok": true,
                "running": isRunning,
                "configuredEnabled": config.remoteDesktop.enabled,
                "configuredPort": Int(config.remoteDesktop.port),
                "configuredCodec": config.remoteDesktop.codec.rawValue,
                "configuredRemoteScale": config.remoteDesktop.remoteScale,
                "configuredAllowLAN": config.remoteDesktop.allowLAN,
            ]
            if let status {
                payload["port"] = Int(status.port)
                payload["clients"] = status.connectedClients
                payload["pairedClients"] = status.pairedClients
                payload["pairingCode"] = status.pairingCode
                payload["playerURL"] = "http://127.0.0.1:\(status.port)/"
            }
            payload["infoAvailable"] = isRunning
            return textResult(encodePrettyJSON(payload))
        }
    }

    private func handleDecideTool(args: [String: Any]) async -> [String: Any] {
        guard let transcript = args["transcript"] as? String, !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return errorResult("Missing required argument `transcript`.")
        }
        let config = configStore.load()
        let isRunning = args["is_running"] as? Bool ?? false
        let pending = args["pending_confirmation"] as? Bool ?? false
        let threshold = (args["threshold"] as? NSNumber)?.doubleValue ?? config.decisionModelThreshold
        let useOllama = args["use_ollama"] as? Bool ?? config.decisionModelUseOllama
        let useDecision2 = args["use_decision2"] as? Bool ?? (config.decision2Enabled && config.decision2ForVoiceIntent)
        var resolvedDecision: SpeechDecision?
        if useDecision2,
           !config.provider.isLocalOnly,
           config.provider != .demo,
           let googleKey = KeychainStore().resolveCredential(for: .gemini, allowKeychain: false).apiKey,
           !googleKey.isEmpty {
            let judge = GeminiDecision2Client(apiKey: googleKey, dailyBudgetUSD: config.decision2DailyBudgetUSD)
            if let verdict = try? await judge.classifySpeech(
                transcript: transcript,
                isRunning: isRunning,
                hasPendingConfirmation: pending
            ) {
                resolvedDecision = verdict.toSpeechDecision(
                    transcript: transcript,
                    isRunning: isRunning,
                    threshold: threshold
                )
            }
        }
        let decision: SpeechDecision
        if let resolvedDecision {
            decision = resolvedDecision
        } else if useOllama {
            let model = (args["model"] as? String) ?? config.decisionModelOllamaModel
            decision = await OllamaLogprobClassifier(model: model).classify(
                transcript,
                isRunning: isRunning,
                hasPendingConfirmation: pending,
                threshold: threshold
            )
        } else {
            decision = SpeechDecisionModel.evaluate(
                transcript,
                isRunning: isRunning,
                hasPendingConfirmation: pending,
                threshold: threshold
            )
        }
        return textResult(encodePrettyJSON([
            "ok": true,
            "kind": decision.kind.rawValue,
            "addressed": decision.isAddressedToMe,
            "confidence": decision.addressedConfidence,
            "done": decision.isDone,
            "risky": decision.isRisky,
            "riskTerms": decision.matchedRiskTerms,
            "reasons": decision.reasons,
            "source": decision.source,
        ]))
    }

    private func handleMovieTool(args: [String: Any]) async -> [String: Any] {
        let action = ((args["action"] as? String) ?? "export").lowercased()
        guard action == "export" else {
            return errorResult("Unsupported zeus_movie action `\(action)`. Use `export`.")
        }
        do {
            let transcript: SessionTranscript
            if let sessionID = (args["session_id"] as? String) ?? (args["id"] as? String), !sessionID.isEmpty {
                transcript = try historyStore.transcript(sessionID: sessionID)
            } else if let latest = historyStore.recent(limit: 1).first {
                transcript = try historyStore.transcript(sessionID: latest.id)
            } else {
                return errorResult("No recorded sessions to export.")
            }
            let moviesDirectory = try zeusMoviesDirectory()
            let outputURL: URL
            if let explicit = args["output"] as? String, !explicit.isEmpty {
                outputURL = try confinedMovieOutputURL(explicit, in: moviesDirectory)
            } else {
                outputURL = moviesDirectory.appendingPathComponent("zeus-\(transcript.sessionID).mov")
            }
            try? FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let audioURL: URL?
            if let audioPath = args["audio_path"] as? String, !audioPath.isEmpty {
                audioURL = try confinedAudioURL(audioPath)
            } else {
                audioURL = nil
            }
            let seconds = (args["seconds_per_step"] as? NSNumber)?.doubleValue ?? 2.4
            let result = try await SessionMovieExporter.export(MovieExportRequest(
                transcript: transcript,
                outputURL: outputURL,
                audioURL: audioURL,
                sessionsDirectory: historyStore.directory,
                secondsPerStep: seconds
            ))
            return textResult(encodePrettyJSON([
                "ok": true,
                "output": result.outputURL.path,
                "durationSeconds": result.durationSeconds,
                "frames": result.videoFrameCount,
                "liveFrames": result.liveFrameCount,
                "width": result.width,
                "height": result.height,
                "hasAudio": result.hasAudioTrack,
            ]))
        } catch {
            return errorResult("Movie export failed: \(error.localizedDescription)")
        }
    }

    private func zeusMoviesDirectory() throws -> URL {
        let fm = FileManager.default
        let base = moviesDirectory
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        let resolved = base.resolvingSymlinksInPath().standardizedFileURL
        let attrs = try? fm.attributesOfItem(atPath: resolved.path)
        if let type = attrs?[.type] as? FileAttributeType, type != .typeDirectory {
            throw MCPInputError.invalidPath("~/Movies/Zeus is not a directory.")
        }
        return resolved
    }

    /// Confines MCP movie output to `~/Movies/Zeus`, rejecting `..`, symlinks,
    /// non-`.mov` extensions and directories.
    private func confinedMovieOutputURL(_ raw: String, in base: URL) throws -> URL {
        let fm = FileManager.default
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw MCPInputError.invalidPath("Empty output path.") }
        if (trimmed as NSString).pathComponents.contains("..") {
            throw MCPInputError.invalidPath("Output path must not contain `..`.")
        }
        let candidate: URL
        if trimmed.hasPrefix("/") {
            candidate = URL(fileURLWithPath: trimmed)
        } else if trimmed.hasPrefix("~") {
            candidate = URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath)
        } else {
            candidate = base.appendingPathComponent(trimmed)
        }
        let standardized = candidate.standardizedFileURL
        let resolved = standardized.resolvingSymlinksInPath().standardizedFileURL
        guard standardized.pathExtension.lowercased() == "mov" else {
            throw MCPInputError.invalidPath("Output path must end with .mov.")
        }
        if let dest = try? fm.destinationOfSymbolicLink(atPath: standardized.path), !dest.isEmpty {
            throw MCPInputError.invalidPath("Output path must not be a symlink.")
        }
        if let attrs = try? fm.attributesOfItem(atPath: standardized.path),
           let type = attrs[.type] as? FileAttributeType, type != .typeRegular {
            throw MCPInputError.invalidPath("Output path must be a regular file.")
        }
        guard resolved.path.hasPrefix(base.path + "/") else {
            throw MCPInputError.invalidPath("Output path must be inside ~/Movies/Zeus.")
        }
        let resolvedParent = resolved.deletingLastPathComponent()
        guard resolvedParent.path == base.path || resolvedParent.path.hasPrefix(base.path + "/") else {
            throw MCPInputError.invalidPath("Output directory resolves outside ~/Movies/Zeus.")
        }
        return resolved
    }

    /// Validates an optional narration file: inside the home directory, no `..`,
    /// no symlinks, one of the supported audio extensions, regular file.
    private func confinedAudioURL(_ raw: String) throws -> URL {
        let fm = FileManager.default
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw MCPInputError.invalidPath("Empty audio path.") }
        if (trimmed as NSString).pathComponents.contains("..") {
            throw MCPInputError.invalidPath("Audio path must not contain `..`.")
        }
        let home = homeDirectory.resolvingSymlinksInPath().standardizedFileURL
        let candidate: URL
        if trimmed.hasPrefix("/") {
            candidate = URL(fileURLWithPath: trimmed)
        } else if trimmed.hasPrefix("~") {
            candidate = URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath)
        } else {
            candidate = home.appendingPathComponent(trimmed)
        }
        let standardized = candidate.standardizedFileURL
        let resolved = standardized.resolvingSymlinksInPath().standardizedFileURL
        let allowedExtensions: Set<String> = ["wav", "m4a", "mp3", "aiff", "aif", "caf"]
        guard allowedExtensions.contains(standardized.pathExtension.lowercased()) else {
            throw MCPInputError.invalidPath("Audio path must be a WAV, M4A, MP3, AIFF or CAF file.")
        }
        if let dest = try? fm.destinationOfSymbolicLink(atPath: standardized.path), !dest.isEmpty {
            throw MCPInputError.invalidPath("Audio path must not be a symlink.")
        }
        guard resolved.path.hasPrefix(home.path + "/") else {
            throw MCPInputError.invalidPath("Audio path must be inside your home directory.")
        }
        guard let attrs = try? fm.attributesOfItem(atPath: standardized.path),
              let type = attrs[.type] as? FileAttributeType,
              type == .typeRegular else {
            throw MCPInputError.invalidPath("Audio file not found or not a regular file.")
        }
        return resolved
    }

    private func handleInkTool(args: [String: Any]) async -> [String: Any] {
        var rawLines: [String] = []
        if let commands = args["commands"] as? [String] {
            rawLines.append(contentsOf: commands)
        } else if let commands = args["commands"] as? String {
            rawLines.append(contentsOf: commands.split(whereSeparator: \.isNewline).map(String.init))
        }
        if let command = args["command"] as? String {
            rawLines.append(contentsOf: command.split(whereSeparator: \.isNewline).map(String.init))
        }
        let lines = rawLines
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else {
            return errorResult("Missing required argument `commands` (Skydive Ink DSL lines).")
        }
        var parsed: [InkCommand] = []
        if (args["clear"] as? Bool) == true {
            parsed.append(.clear)
        }
        var invalid: [String] = []
        for line in lines {
            if let command = InkDSLParser.parse(line: line) {
                parsed.append(command)
            } else {
                invalid.append(line)
            }
        }
        guard invalid.isEmpty else {
            return errorResult("Invalid ink command(s): " + invalid.joined(separator: " | "))
        }
        let delivery = await overlayIPC.send(.ink(parsed))
        var payload: [String: Any] = [
            "ok": delivery.delivered,
            "applied": parsed.count,
            "commands": parsed.map(\.summary),
            "deliveredToOverlay": delivery.delivered,
        ]
        if let ack = delivery.ack {
            payload["activeInkItems"] = ack.activeAnnotationCount
            payload["overlayPID"] = ack.pid
        }
        if let note = delivery.note {
            payload["note"] = note
        }
        return textResult(encodePrettyJSON(payload))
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
        case "suggestions":
            let existing = configStore.load().workflows
            let suggestions = learningStore.pendingWorkflowSuggestions(existingWorkflows: existing)
            let rows: [[String: Any]] = suggestions.map { s in
                [
                    "id": s.id,
                    "name": s.name,
                    "goalPattern": s.goalPattern,
                    "appName": s.appName,
                    "steps": s.steps,
                    "successCount": s.successCount,
                    "successRate": s.successRate,
                ]
            }
            return textResult(encodePrettyJSON([
                "ok": true,
                "count": rows.count,
                "suggestions": rows,
            ]))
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
