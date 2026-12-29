import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop

indirect enum ScriptedCall {
    case done(String), click, rightClick, type(String), keys([String]), wait, annotate, shortMark, longWait, nothing
    /// Several commands in one answer.
    case turn([ScriptedCall])
    case fill(Int, String)
    case namedClick(x: Int, y: Int, String)
    case pointClick(button: String, clicks: Int)
    /// A page step on the control with this name, or on the first tab for "use".
    case page(String, String, String? = nil)
    /// A step through macOS itself. "$id" stands for the identifier found last.
    case mac(String, [String: String])
    case find(String), scrollAt(Int, Int, dy: Int)
    case write(String), scroll, clearMarks, menu(String), open(String), paste(String), ink(String)

    var payload: ToolCallPayload {
        switch self {
        case let .done(text): ToolCallPayload(name: "done", argumentsJSON: "{\"summary\":\"\(text)\"}")
        case .click: ToolCallPayload(name: "left_click", argumentsJSON: #"{"element_id":1}"#)
        case .rightClick: ToolCallPayload(name: "right_click", argumentsJSON: #"{"x":300,"y":300}"#)
        case let .type(text): ToolCallPayload(name: "type_text", argumentsJSON: "{\"text\":\"\(text)\",\"submit\":false}")
        case let .keys(keys): ToolCallPayload(name: "hotkey", argumentsJSON: "{\"keys\":[\(keys.map { "\"\($0)\"" }.joined(separator: ","))]}")
        case .wait: ToolCallPayload(name: "wait", argumentsJSON: #"{"seconds":0.05}"#)
        case .longWait: ToolCallPayload(name: "wait", argumentsJSON: #"{"seconds":3.2}"#)
        case .shortMark: ToolCallPayload(name: "annotate", argumentsJSON: #"{"x":300,"y":300,"style":"box","label":"Total","duration_seconds":3}"#)
        case .annotate: ToolCallPayload(name: "annotate", argumentsJSON: #"{"x":300,"y":300,"style":"box","label":"Total"}"#)
        case let .fill(id, text): ToolCallPayload(name: "type_text", argumentsJSON: "{\"target\":{\"element_id\":\(id)},\"text\":\"\(text)\"}")
        case let .namedClick(x, y, name): ToolCallPayload(name: "click", argumentsJSON: "{\"target\":{\"point\":{\"x\":\(x),\"y\":\(y),\"unit\":\"px\"}},\"name\":\"\(name)\"}")
        case let .pointClick(button, clicks): ToolCallPayload(name: "click", argumentsJSON: "{\"x\":300,\"y\":300,\"button\":\"\(button)\",\"clicks\":\(clicks)}")
        case .nothing, .turn: ToolCallPayload(name: "", argumentsJSON: "{}")
        case let .page(operation, target, value):
            ToolCallPayload(name: "page", argumentsJSON: String(decoding: try! JSONEncoder().encode(["operation": operation, "target": target].merging(value.map { ["value": $0] } ?? [:]) { $1 }), as: UTF8.self))
        case let .mac(operation, fields):
            ToolCallPayload(name: "mac", argumentsJSON: String(decoding: try! JSONEncoder().encode(fields.merging(["operation": operation]) { $1 }), as: UTF8.self))
        case let .write(text): ToolCallPayload(name: "type_text", argumentsJSON: "{\"text\":\"\(text)\",\"submit\":true}")
        case let .open(name): ToolCallPayload(name: "open_app", argumentsJSON: "{\"name\":\"\(name)\"}")
        case let .menu(path): ToolCallPayload(name: "menu", argumentsJSON: "{\"path\":\"\(path)\"}")
        case let .ink(text): ToolCallPayload(name: "ink", argumentsJSON: "{\"command\":\"\(text)\"}")
        case let .paste(text): ToolCallPayload(name: "paste", argumentsJSON: "{\"text\":\"\(text)\"}")
        case .clearMarks: ToolCallPayload(name: "clear_annotations", argumentsJSON: "{}")
        case let .find(name): ToolCallPayload(name: "click", argumentsJSON: "{\"target\":{\"query\":\"\(name)\"}}")
        case let .scrollAt(x, y, dy): ToolCallPayload(name: "scroll", argumentsJSON: "{\"x\":\(x),\"y\":\(y),\"unit\":\"px\",\"delta_y\":\(dy)}")
        case .scroll: ToolCallPayload(name: "scroll", argumentsJSON: #"{"direction":"down","amount":3}"#)
        }
    }

    /// Finds the number that the page has given the control, as a planner does.
    func finding(in section: String) -> ScriptedCall {
        switch self {
        case let .turn(calls): return .turn(calls.map { $0.finding(in: section) })
        case let .page(operation, name, value):
            for line in section.split(separator: "\n") {
                let words = line.split(separator: " ", maxSplits: 1)
                if let number = words.first, number.contains(#/^[PT]\d/#), words.count == 2, words[1].contains("\"\(name)\"") { return .page(operation, String(number), value) }
            }
            return self
        case let .mac(operation, fields):
            guard let id = section.matches(of: #/ id: (\S+)/#).last.map({ String($0.1) }) else { return self }
            return .mac(operation, fields.mapValues { $0 == "$id" ? id : $0 })
        default: return self
        }
    }

    var payloads: [ToolCallPayload] {
        if case .nothing = self { return [] }
        if case let .turn(calls) = self { return calls.map(\.payload) }
        return [payload]
    }
}

private final class ScriptedPlanner: VisionPlannerClient {
    let calls: [ScriptedCall]
    let index = Mutex(0)
    let hints = Mutex([String]())
    let pictureNotes = Mutex([String]())
    let fileTexts = Mutex([String?]())
    let memorySections = Mutex([String?]())
    let onHint: @Sendable (String) -> Void
    init(_ calls: [ScriptedCall], onHint: @escaping @Sendable (String) -> Void) { self.calls = calls; self.onHint = onHint }

    /// The last call is repeated.
    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        hints.withLock { $0.append(request.recoveryHint ?? "") }
        fileTexts.withLock { $0.append(request.namedFileText) }
        memorySections.withLock { $0.append(request.learnedMemorySection) }
        if request.zoomedCropImageData != nil, let note = request.zoomedCropNote { pictureNotes.withLock { $0.append(note) } }
        onHint(request.recoveryHint ?? "")
        let call = index.withLock { index in defer { index += 1 }; return calls[min(index, calls.count - 1)] }.finding(in: request.learnedMemorySection ?? "")
        return PlannerResponse(toolCalls: call.payloads, assistantText: nil, modelUsed: "mock", latencyMs: 1)
    }

    func ping() async throws -> PingResult { PingResult(ok: true, provider: .deepseek, model: "mock", latencyMs: 1, message: "OK") }
}

/// Wants the same control clicked every time.
struct ClickingJudge: Decision2Judging {
    let id: Int
    func judgeStep(goal: String, elements: [UIElementSummary], windowContext: WindowContextSnapshot, previousAction: String?, screenshotJPEG: Data?) async throws -> Decision2StepVerdict {
        Decision2StepVerdict(targetAction: "el_\(id)", confidence: 1, isDestructiveOrExternal: 0, promptInjectionDetected: 0,
                             previousStepSucceeded: 1, clarityScore: 2, usage: Decision2Usage(inputTokens: 1, outputTokens: 1, costUSD: 0), latencyMs: 1)
    }
    func classifySpeech(transcript: String, isRunning: Bool, hasPendingConfirmation: Bool) async throws -> Decision2SpeechVerdict { throw CancellationError() }
}

struct CompletingJudge: Decision2Judging {
    private var usage: Decision2Usage { Decision2Usage(inputTokens: 1, outputTokens: 1, costUSD: 0) }
    func judgeStep(goal: String, elements: [UIElementSummary], windowContext: WindowContextSnapshot, previousAction: String?, screenshotJPEG: Data?) async throws -> Decision2StepVerdict {
        Decision2StepVerdict(targetAction: "step_complete", confidence: 1, isDestructiveOrExternal: 0, promptInjectionDetected: 0,
                             previousStepSucceeded: 1, clarityScore: 2, usage: usage, latencyMs: 1)
    }
    func classifySpeech(transcript: String, isRunning: Bool, hasPendingConfirmation: Bool) async throws -> Decision2SpeechVerdict { throw CancellationError() }
}

/// Something on the screen changes while the pointer is on its way.
actor SlowDriver: DesktopInputDriver {
    private let base = DryRunInputDriver()
    private let onTheWay: @Sendable () -> Void
    private(set) var pressed = 0
    init(_ onTheWay: @escaping @Sendable () -> Void) { self.onTheWay = onTheWay }
    func click(at point: CGPoint, button: MouseButton, clicks: Int) async throws {
        onTheWay()
        try ClickCheck.run()
        pressed += 1
    }
    func move(to point: CGPoint) async throws { try await base.move(to: point) }
    func holdMouse(button: MouseButton) async throws { try await base.holdMouse(button: button) }
    func releaseMouse(button: MouseButton) async throws { try await base.releaseMouse(button: button) }
    func drag(from start: CGPoint, to end: CGPoint) async throws { try await base.drag(from: start, to: end) }
    func scroll(at point: CGPoint?, deltaX: Double, deltaY: Double) async throws { try await base.scroll(at: point, deltaX: deltaX, deltaY: deltaY) }
    func typeText(_ text: String, submit: Bool) async throws { try await base.typeText(text, submit: submit) }
    func hotkey(_ keys: [String]) async throws { try await base.hotkey(keys) }
    func openApp(_ name: String) async throws { try await base.openApp(name) }
    func openURL(_ urlString: String) async throws { try await base.openURL(urlString) }
    func spotlight(_ query: String) async throws { try await base.spotlight(query) }
    func pasteText(_ text: String) async throws { try await base.pasteText(text) }
}

/// Each picture differs, as with a spinner or a video.
private actor MovingScreen: ScreenCapturing {
    private var count = 0
    func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame {
        count += 1
        let frame = try await SyntheticScreenCapture().capture(maxDimension: maxDimension, blackoutBundleIDs: blackoutBundleIDs)
        return CapturedFrame(geometry: frame.geometry, imageData: frame.imageData, mimeType: frame.mimeType, cgImage: frame.cgImage,
                             thumbnail16x16: [UInt8](repeating: count.isMultiple(of: 2) ? 0 : 255, count: frame.thumbnail16x16.count))
    }
}

struct ScriptedRun {
    var goal: String
    var app = "com.example.browser"
    var appAtStep: (@Sendable (Int) -> String)?
    var elements: [UIElementSummary] = []
    var elementsNow: (@Sendable () -> [UIElementSummary])?
    var page: @Sendable (Int) -> WindowText = { _ in WindowText() }
    var entries: [String]?
    var unsaved = false
    var draft: MailDraftFields?
    /// A window for a new message is in front, also when `draft` cannot be read. Nil when Mail does not answer.
    var isComposing: (@Sendable () -> Bool?)?
    var steer: String?
    var moreCorrections: [String] = []
    var movingScreen = false
    var escalates = false
    var usesShortcuts = false
    var reviewMode = ReviewMode.never
    var interactionMode = InteractionMode.act
    var maxSteps = 9
    /// What the person answers when Zeus asks.
    var allows = true
    var title = "Window"
    /// What the field with the keyboard shows, such as the last lines of a Terminal.
    var preview = ""
    var windowNow: (@Sendable () -> UInt32)?
    var inSight: [WindowContextSnapshot] = []
    var focusedRole = ""
    var behind: (@Sendable (CGPoint) -> WindowOwner?)?
    var offScreen: (@Sendable (CGPoint) -> Bool)?
    var asksPrivacy: (@Sendable (CGPoint) -> Bool)?
    var titleNow: (@Sendable () -> String)?
    var stills: VideoStills?
    var windowFrame: CGRect?
    var windowFrameNow: (@Sendable () -> CGRect?)?
    var displayNow: (@Sendable () -> DisplayGeometry?)?
    var pointer: CGPoint?
    var longestTask = TaskLimits.longestTask
    var dexterURL: String?
    /// Takes the place of the pictures of an empty screen.
    var screen: (any ScreenCapturing)?
    /// Where a control is after the page has scrolled to it.
    var revealed: @Sendable (UIElementSummary) -> CGPoint? = { _ in nil }
    var eventBox: (@Sendable (Int) -> CalendarEventBox?)?
    var installed: Set<String> = []
    var typesInSearch = false
    var unsavedApps: Set<String> = []
    var conversation: [ConversationTurn] = []
    var judge: (any Decision2Judging)?
    var driver: (any DesktopInputDriver)?
    var hit: (@Sendable (CGPoint) -> String?)?
    var onHint: @Sendable (String) -> Void = { _ in }
    var menu: [AppMenuCommand] = []
    var showsAFile = false
    var focusedLabelNow: (@Sendable () -> String)?
    var menuTitles: [UIElementSummary] = []
    var readsWholeMenu = true
    var openMenu: OpenMenu?
    /// Called with the session before it starts.
    var onSession: @Sendable (AgentSession) -> Void = { _ in }
    var menuNow: (@Sendable () -> [AppMenuCommand])?
    var pressesMenu: @Sendable (String) -> Bool = { _ in true }
    /// Set to let Zeus learn from this run and use what it learned.
    var memory: SelfLearningStore?
    var browser: (any BrowserLinking)?
    var frontPID: Int32 = 7
    var desk = NativeDesk([])
    var mandate: MissionMandate?
    var mandateStore: MandateStore?
    /// Called when Zeus asks the person.
    var onQuestion: @Sendable () -> Void = {}
    var spendCap = 0.0
    var isExecutor = false
    var modelResults: ModelResultStore?

    struct Outcome { let succeeded: Bool; let summary: String; let hints: [String]; let pictureNotes: [String]; let fileTexts: [String?]; let modelCalls: Int; let memorySections: [String?]; let clicks: Int; let escalations: Int; let operations: [String]; var outcome: TaskOutcome?; var events: [String] = []; var transcript: SessionTranscript? }

    func start(_ calls: [ScriptedCall]) async throws -> Outcome {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var config = ZeusConfig()
        config.interactionMode = interactionMode
        config.reviewMode = reviewMode
        config.selfLearningEnabled = memory != nil
        config.maxSteps = maxSteps
        (config.maxAutoSpendUSD, config.executorPolicyMode) = (spendCap, isExecutor)
        config.autoCleanupOpenedWindows = false
        config.preferBackgroundAXClicks = false
        config.fastCommandRoutingEnabled = usesShortcuts
        config.escalateModelOnStuck = escalates
        (config.enableDexterLocator, config.dexterServerURL) = (dexterURL != nil, dexterURL ?? "")
        let planner = ScriptedPlanner(calls, onHint: onHint), dry = DryRunInputDriver()
        let escalations = Mutex(0)
        let session = AgentSession(
            goal: goal, config: config, planner: planner,
            capturer: screen ?? (movingScreen ? MovingScreen() as any ScreenCapturing : SyntheticScreenCapture()), inputDriver: driver ?? dry,
            auditLogger: AuditLogger(logURL: root.appendingPathComponent("audit.jsonl")),
            contextProvider: { [self] _ in
                let step = planner.index.withLock { $0 }
                return AccessibilitySnapshot(windowContext: WindowContextSnapshot(
                    frontmostAppName: "App", frontmostBundleID: appAtStep?(step) ?? app, windowTitle: titleNow?() ?? title, focusedRole: focusedRole, focusedValuePreview: preview, focusedElementLabel: focusedLabelNow?() ?? "", frontmostPID: frontPID, windowNumber: windowNow?() ?? 9), elements: elementsNow?() ?? elements)
            }, ocrProvider: { _, _ in [] }, sessionsDirectory: root.appendingPathComponent("sessions"),
            learningStore: memory,
            appExistsProvider: { [installed] in installed.contains($0) }, mailDraftReader: { _ in draft }, composeWindowReader: { [isComposing] _ in isComposing.map { $0() } ?? (draft != nil) }, unsavedEditReader: { [unsavedApps] app, _ in unsaved || unsavedApps.contains(app) }, savedEntryReader: { _ in entries },
            windowTextReader: { _ in page(planner.index.withLock { $0 }) },
            windowBehindReader: { [behind] in behind?($1) }, offScreenReader: offScreen, pageRevealer: { [revealed] element, _ in revealed(element) }, privacyPromptReader: asksPrivacy, videoStillsMaker: { [stills] _ in stills }, windowFrameReader: { [windowFrame, windowFrameNow] _ in windowFrameNow?() ?? windowFrame }, displayReader: { [displayNow] in displayNow?() }, longestTask: longestTask,
            browserLink: browser ?? NoBrowserLink(), nativeDesk: desk, activeMandate: mandate, mandateStore: mandateStore, menuReader: { [menu, menuNow] _ in menuNow?() ?? menu }, wholeMenuReader: { [menu, menuNow, readsWholeMenu] _ in readsWholeMenu ? menuNow?() ?? menu : nil }, menuTitleReader: { [menuTitles] _ in menuTitles }, openMenuReader: { [openMenu] _ in openMenu }, menuPresser: { [pressesMenu] path, _ in pressesMenu(path) }, fileInFrontReader: { [showsAFile] _ in showsAFile },
            searchFieldReader: { [typesInSearch] _ in typesInSearch }, eventBoxReader: { [eventBox] in eventBox?(planner.index.withLock { $0 }) }, openWindowsReader: { [] }, windowsInSightReader: { [inSight] in inSight }, pointerReader: { [pointer] in pointer },
            closeButtonInspector: hit ?? { _ in elements.first?.title },
            confirmationHandler: { [allows, onQuestion] _ in onQuestion(); return allows }, screenLockChecker: { false }, keyboardFocusEnsurer: { _ in true },
            decision2Judge: judge, escalationPlannerProvider: { escalations.withLock { $0 += 1 }; return ("Stronger", planner) },
            modelResults: modelResults,
            conversationContext: conversation
        )
        onSession(session)
        if let steer { await session.steer(steer) }
        for correction in moreCorrections { await session.steer(correction) }
        async let outcome = session.run()
        var events: [String] = []
        for await event in session.events {
            switch event {
            case .paused: await session.resume()
            case let .outcome(outcome): events.append("outcome:\(outcome.status.rawValue)")
            case .completed: events.append("completed")
            case .stopped: events.append("stopped")
            case .failed: events.append("failed")
            default: break
            }
        }
        let (summary, succeeded) = switch await outcome {
        case let .success(text): (text, true)
        case let .failure(error): (error.localizedDescription, false)
        }
        return Outcome(succeeded: succeeded, summary: summary, hints: planner.hints.withLock { $0 }, pictureNotes: planner.pictureNotes.withLock { $0 }, fileTexts: planner.fileTexts.withLock { $0 }, modelCalls: planner.index.withLock { $0 }, memorySections: planner.memorySections.withLock { $0 },
                       clicks: await dry.recordedOperations.count { $0.hasPrefix("click") }, escalations: escalations.withLock { $0 }, operations: await dry.recordedOperations,
                       outcome: await session.lastOutcome, events: events, transcript: await session.lastTranscript)
    }
}
