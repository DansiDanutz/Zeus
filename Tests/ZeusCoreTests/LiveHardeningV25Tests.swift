import CoreGraphics
import Foundation
import os
import Testing
@testable import ZeusBrain
import ZeusCore
import ZeusDesktop

struct LiveHardeningV25Tests {
    @Test func videoBudgets() throws {
        let gemini = try GeminiLiveMultimodalClient(apiKey: "test")
        let openAI = try OpenAIRealtimeMultimodalClient(apiKey: "test")
        #expect(gemini.maxVideoFPS == 2)
        #expect(openAI.maxVideoFPS == 1)
        #expect(openAI.keepImages == 3)
    }

    @Test func warmTransport() throws {
        var config = ZeusConfig()
        config.provider = .ollama
        config.fallbackChain = [.init(provider: .lmstudio, model: "test")]
        let primary = try #require(ProviderFactory.makeClient(config: config) as? OpenAICompatibleClient)
        let escalation = try #require(ProviderFactory.buildEscalatedClient(from: config)?.client as? OpenAICompatibleClient)
        let direct = try #require(ProviderFactory.buildSingleClient(
            provider: .openai, model: "test", baseURL: "https://example.invalid", apiKey: nil
        ) as? OpenAICompatibleClient)
        for client in [primary, escalation, direct] {
            #expect(client.session === WarmHTTPTransport.shared)
        }
    }

    @Test func warmCommandsStreamOnce() {
        let decoder = ClaudeCodeCLIClient.WarmCommands()
        #expect(decoder.ingest("hotkey cmd+").isEmpty)
        #expect(decoder.ingest("a\nglide stop\nhang") == [.hotkey(keys: ["cmd", "a"]), .glideScroll(direction: "down", speed: "stop")])
        #expect(decoder.hasEmitted)
        #expect(decoder.ingest("up").isEmpty)
        #expect(decoder.finish(fallback: "hotkey cmd+a\nglide stop\nhangup") == [.hangup])
        let completeOnly = ClaudeCodeCLIClient.WarmCommands()
        #expect(completeOnly.finish(fallback: "hangup") == [.hangup])
    }

    @Test(arguments: ["Stop.", "  CANCEL! ", "Never mind…"])
    func spokenStopWithPunctuation(_ phrase: String) async throws {
        let live = Fixture()
        let coordinator = live.coordinator()
        try await coordinator.start()
        live.stream.continuation.yield(.inputTranscript(phrase))
        try await waitUntil { live.log.withLock { $0.contains("hangup") } }
        #expect(await live.driver.textInputs == 0)
    }

    @Test func checkFiltersBlackout() async throws {
        let live = Fixture()
        live.context.withLock { $0 = WindowContextSnapshot(
            frontmostAppName: "Secret", frontmostBundleID: "com.example.private", focusedRole: "PrivateRole"
        ) }
        let coordinator = live.coordinator()
        try await coordinator.start()
        let reply = try await live.run([], name: "check")
        await coordinator.stop()
        #expect(reply["state"] as? String == "frontmost=, focused=, elements=0")
    }

    @Test(arguments: ["batch", "barge-in"])
    func cancelsInFlight(_ id: String) async throws {
        let live = Fixture()
        await live.driver.setBehavior(.suspend)
        let coordinator = live.coordinator()
        try await coordinator.start()
        live.emit(["click 10 20", "click 30 40"])
        try await waitUntil { await live.driver.clicks == 1 }
        live.stream.continuation.yield(.toolCancelled(ids: [id]))
        let reply = try await live.response()
        try await waitUntil { await live.driver.releases > 0 }
        #expect(await live.driver.clicks == 1)
        #expect(await live.driver.cancelled)
        #expect(live.log.withLock { $0.contains("stop 0.0") })
        #expect(reply["ok"] as? Bool == false)
        #expect(reply["executed"] as? Int == 0)
        await coordinator.stop()
    }

    @Test func reportsErrorAndSkipsNoOps() async throws {
        let live = Fixture()
        await live.driver.setBehavior(.fail)
        let coordinator = live.coordinator()
        try await coordinator.start()
        let reply = try await live.run(["screenshot", "move 10 20", "click 30 40", "click 50 60"])
        await coordinator.stop()
        #expect(reply["ok"] as? Bool == false)
        #expect(reply["executed"] as? Int == 1)
        #expect(reply["error"] as? String == failureMessage)
        #expect(await live.driver.clicks == 1)
    }

    @Test(arguments: ["click", "double", "right"])
    func closeButtonRequiresApproval(_ verb: String) async throws {
        let live = Fixture()
        let coordinator = live.coordinator(close: "AXCloseButton")
        try await coordinator.start()
        let reply = try await live.run(["\(verb) 20 30"])
        await coordinator.stop()
        #expect(reply["blocked"] as? Bool == true)
        #expect(await live.driver.clicks == 0)
    }

    @Test(arguments: [true, false])
    func interactiveConfirmation(_ approve: Bool) async throws {
        let live = Fixture()
        let coordinator = live.coordinator(close: "AXCloseButton", approve: approve)
        try await coordinator.start()
        let reply = try await live.run(["click 20 30"])
        await coordinator.stop()
        #expect(live.log.withLock { $0 } == ["confirm", "stop 0.0"])
        #expect(reply["ok"] as? Bool == approve)
        #expect(await live.driver.clicks == (approve ? 1 : 0))
    }

    @Test(arguments: [#"type "secret""#, #"paste "secret""#])
    func rechecksFocus(_ line: String) async throws {
        let live = Fixture()
        let context = live.context
        await live.driver.onClick {
            context.withLock { $0 = WindowContextSnapshot(focusedRole: "AXSecureTextField") }
        }
        let coordinator = live.coordinator(approve: false)
        try await coordinator.start()
        let reply = try await live.run(["click 20 30", line])
        await coordinator.stop()
        #expect(reply["blocked"] as? Bool == true)
        #expect(reply["executed"] as? Int == 1)
        #expect(live.log.withLock { $0 } == ["confirm", "stop 0.0"])
        #expect(await live.driver.textInputs == 0)
    }

    @Test func blackoutKeepsSecureGuardAndRedactsAudit() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("live-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let live = Fixture()
        live.context.withLock { $0 = WindowContextSnapshot(
            frontmostAppName: "HiddenApp", frontmostBundleID: "com.example.private", focusedRole: "AXSecureTextField"
        ) }
        let coordinator = live.coordinator(auditLogger: AuditLogger(logURL: url))
        try await coordinator.start()
        let reply = try await live.run([#"paste "secret-value""#])
        await coordinator.stop()
        #expect(reply["blocked"] as? Bool == true)
        #expect(await live.driver.textInputs == 0)
        let data = try Data(contentsOf: url)
        let record = try JSONDecoder().decode(AuditEntry.self, from: data)
        #expect(record.verdict == "blocked")
        #expect(record.risk == RiskLevel.destructive.rawValue)
        #expect(!String(decoding: data, as: UTF8.self).contains("secret-value"))
        #expect(!String(decoding: data, as: UTF8.self).contains("HiddenApp"))
    }

    @Test func abortsOnMutation() async throws {
        let live = Fixture()
        let capture = live.capture
        await live.driver.onClick { capture.changed.withLock { $0 = true } }
        let coordinator = live.coordinator()
        try await coordinator.start()
        let reply = try await live.run(["click 20 30", "click 10 10"])
        await coordinator.stop()
        #expect(reply["ok"] as? Bool == false)
        #expect(reply["executed"] as? Int == 1)
        #expect((reply["error"] as? String)?.contains("mutation") == true)
        #expect(await live.driver.clicks == 1)
    }

    @Test func callbacksAndHangup() async throws {
        let live = Fixture()
        let coordinator = live.coordinator()
        try await coordinator.start()
        let reply = try await live.run(["glide up fast", "hangup", "click 20 30"])
        try await waitUntil { live.disconnected.withLock { $0 } }
        #expect(live.log.withLock { $0 } == ["up 160.0", "hangup", "stop 0.0"])
        #expect(reply["executed"] as? Int == 2)
        #expect(await live.driver.clicks == 0)
    }

    @Test func sayAndClearSkipCaptureAndAX() async throws {
        struct ThrowingCapture: ScreenCapturing {
            func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame {
                throw URLError(.cannotLoadFromNetwork)
            }
        }
        let snapshotCalls = OSAllocatedUnfairLock(initialState: 0)
        let captions = OSAllocatedUnfairLock(initialState: [String]())
        let clears = OSAllocatedUnfairLock(initialState: 0)
        let live = Fixture()
        var config = ZeusConfig()
        config.interactionMode = .act
        let coordinator = LiveMultimodalCoordinator(
            backend: live,
            capturer: ThrowingCapture(),
            inputDriver: live.driver,
            config: config,
            onCaption: { txt in captions.withLock { $0.append(txt) } },
            onClearAnnotations: { clears.withLock { $0 += 1 } },
            snapshotProvider: { _ in
                snapshotCalls.withLock { $0 += 1 }
                return AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: [])
            },
            closeButtonInspector: { _ in nil }
        )
        try await coordinator.start()

        live.reply.withLock { $0 = nil }
        live.stream.continuation.yield(.toolCall(.init(id: "s1", name: "say", text: "Hello live")))
        let sayReply = try await live.response()
        #expect(sayReply["ok"] as? Bool == true)

        live.reply.withLock { $0 = nil }
        live.stream.continuation.yield(.toolCall(.init(id: "c1", name: "clear")))
        let clearReply = try await live.response()
        #expect(clearReply["ok"] as? Bool == true)

        live.reply.withLock { $0 = nil }
        live.stream.continuation.yield(.toolCall(.init(id: "u1", name: "nonexistent")))
        let unknownReply = try await live.response()
        #expect(unknownReply["ok"] as? Bool == false)
        #expect(unknownReply["error"] as? String == "unknown_tool")

        await coordinator.stop()
        #expect(snapshotCalls.withLock { $0 } == 0)
        #expect(captions.withLock { $0 } == ["Hello live"])
        #expect(clears.withLock { $0 } == 1)
    }

    // Audit 2026-12-20 H7: a click by coordinates or element number is checked against the
    // label of the element under it, exactly like a click by text.
    @Test(arguments: ["click 500 500", "click #1", "double 500 500", "right 500 500", "click 500 500 x3"])
    func destructiveLabelUnderPointerNeedsConfirmation(_ line: String) async throws {
        let live = Fixture()
        live.elements.withLock { $0 = [deleteButton] }
        let coordinator = live.coordinator(approve: false)
        try await coordinator.start()
        let reply = try await live.run([line])
        await coordinator.stop()
        #expect(reply["ok"] as? Bool == false)
        #expect(reply["blocked"] as? Bool == true)
        #expect(reply["executed"] as? Int == 0)
        #expect(live.log.withLock { $0 }.first == "confirm")
        #expect(await live.driver.clicks == 0)
    }

    @Test func harmlessLabelUnderPointerStillClicksWithoutPrompt() async throws {
        let live = Fixture()
        live.elements.withLock { $0 = [deleteButton] }
        let coordinator = live.coordinator(approve: false)
        try await coordinator.start()
        // (20, 30) on the 0...1000 grid is outside the Delete button.
        let reply = try await live.run(["click 20 30"])
        await coordinator.stop()
        #expect(reply["ok"] as? Bool == true)
        #expect(reply["executed"] as? Int == 1)
        #expect(!live.log.withLock { $0 }.contains("confirm"))
        #expect(await live.driver.clicks == 1)
    }

    // Audit 2026-12-20 H8: a step that cannot be read or located ends the batch, so later
    // steps are never typed into whatever happens to have focus.
    @Test(arguments: [
        ["clikc 20 30", #"type "hello""#],
        ["click 20 30", "click 5000 5000", #"type "hello""#],
        [#"click "No Such Button""#, #"type "hello""#],
        ["click #42", #"type "hello""#],
    ])
    func unreadableOrUnresolvedStepStopsBatch(_ lines: [String]) async throws {
        let live = Fixture()
        let coordinator = live.coordinator()
        try await coordinator.start()
        let reply = try await live.run(lines)
        await coordinator.stop()
        let failedStep = lines.count - 1
        #expect(reply["ok"] as? Bool == false)
        #expect(reply["executed"] as? Int == failedStep - 1)
        #expect((reply["error"] as? String)?.contains("step \(failedStep)") == true)
        #expect(await live.driver.textInputs == 0)
    }

    // A target named by harmless words can still resolve onto a destructive control.
    @Test func harmlessWordsThatLandOnADestructiveControlNeedConfirmation() async throws {
        let live = Fixture()
        live.elements.withLock { $0 = [deleteButton] }
        let coordinator = live.coordinator(approve: false)
        try await coordinator.start()
        let reply = try await live.run([#"click "All""#])
        await coordinator.stop()
        #expect(reply["ok"] as? Bool == false)
        #expect(reply["blocked"] as? Bool == true)
        #expect(live.log.withLock { $0 }.first == "confirm")
        #expect(await live.driver.clicks == 0)
    }

    // `requestStop()` is what the emergency stop calls before the actor gets to run `stop()`.
    @Test func requestStopRefusesWorkWithoutWaitingForTheActor() async throws {
        let live = Fixture()
        let coordinator = live.coordinator()
        try await coordinator.start()
        coordinator.requestStop()
        live.emit(["click 20 30"])
        try await Task.sleep(for: .milliseconds(150))
        #expect(await live.driver.clicks == 0)
        await coordinator.stop()
        #expect(await live.driver.clicks == 0)
    }

    @Test func blankLinesInABatchAreIgnored() async throws {
        let live = Fixture()
        let coordinator = live.coordinator()
        try await coordinator.start()
        let reply = try await live.run(["", "click 20 30", "   "])
        await coordinator.stop()
        #expect(reply["ok"] as? Bool == true)
        #expect(reply["executed"] as? Int == 1)
    }
}

/// A 40x20 pt button centred on the 160x100 pt test frame, i.e. at (500, 500) on the grid.
private let deleteButton = UIElementSummary(
    elementID: 1, role: "AXButton", title: "Delete All", frameX: 60, frameY: 40,
    frameWidth: 40, frameHeight: 20, normalizedCenterX: 500, normalizedCenterY: 500
)

/// How long `waitUntil` may wait. The suite runs in parallel and a small CI runner can stall the
/// concurrency pool for several seconds, so this is generous; only a failing test waits this long.
private let waitPatience: Duration = .seconds(30)

private func waitUntil(_ predicate: () async -> Bool) async throws {
    let deadline = ContinuousClock.now + waitPatience
    while !(await predicate()) {
        guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
        try await Task.sleep(for: .milliseconds(5))
    }
}

private let failureMessage = "driver \"failed\"\nsecond line"

private actor LiveDriver: DesktopInputDriver {
    enum Behavior { case normal, suspend, fail }
    private var behavior = Behavior.normal
    private var clicked: (@Sendable () -> Void)?
    private(set) var clicks = 0
    private(set) var releases = 0
    private(set) var textInputs = 0
    private(set) var cancelled = false
    func setBehavior(_ value: Behavior) { behavior = value }
    func onClick(_ action: @escaping @Sendable () -> Void) { clicked = action }
    func click(at point: CGPoint, button: MouseButton, clicks: Int) async throws {
        self.clicks += 1
        clicked?()
        switch behavior {
        case .normal: break
        case .fail: throw NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: failureMessage])
        case .suspend:
            do { try await Task.sleep(for: .seconds(10)) }
            catch { cancelled = Task.isCancelled; throw error }
        }
    }
    func releaseAllHeld() async { releases += 1 }
    func typeText(_ text: String, submit: Bool) async throws { textInputs += 1 }
    func pasteText(_ text: String) async throws { textInputs += 1 }
    func move(to point: CGPoint) async throws {}
    func holdMouse(button: MouseButton) async throws {}
    func releaseMouse(button: MouseButton) async throws {}
    func drag(from start: CGPoint, to end: CGPoint) async throws {}
    func drawPath(_ points: [CGPoint]) async throws {}
    func scroll(at point: CGPoint?, deltaX: Double, deltaY: Double) async throws {}
    func hotkey(_ keys: [String]) async throws {}
    func openApp(_ name: String) async throws {}
    func openURL(_ urlString: String) async throws {}
}

private final class LiveCapture: ScreenCapturing {
    let changed = OSAllocatedUnfairLock(initialState: false)
    func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame {
        let ctx = try #require(CGContext(data: nil, width: 160, height: 100, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        ctx.setFillColor(gray: changed.withLock { $0 } ? 1 : 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 160, height: 100))
        let geom = DisplayGeometry(displayID: 1, logicalOriginX: 0, logicalOriginY: 0, logicalWidth: 160,
            logicalHeight: 100, backingScaleFactor: 1, imageWidth: 160, imageHeight: 100)
        return CapturedFrame(geometry: geom, imageData: Data(), mimeType: "image/jpeg",
            cgImage: ctx.makeImage(), thumbnail16x16: Array(repeating: 0, count: 256))
    }
}

private final class Fixture: LiveMultimodalBackend {
    let backendName = "live-test"
    let maxVideoFPS = 1.0
    let audioSampleRate = 16_000
    let stream = AsyncStream<LiveMultimodalEvent>.makeStream()
    var events: AsyncStream<LiveMultimodalEvent> { stream.stream }
    let driver = LiveDriver()
    let capture = LiveCapture()
    let context = OSAllocatedUnfairLock(initialState: WindowContextSnapshot())
    let elements = OSAllocatedUnfairLock(initialState: [UIElementSummary]())
    let log = OSAllocatedUnfairLock(initialState: [String]())
    let disconnected = OSAllocatedUnfairLock(initialState: false)
    let reply = OSAllocatedUnfairLock<String?>(initialState: nil)

    func coordinator(close: String? = nil, approve: Bool? = nil, auditLogger: AuditLogger? = nil) -> LiveMultimodalCoordinator {
        var config = ZeusConfig()
        config.interactionMode = .act
        config.reviewMode = .safe
        config.privacyBlackoutBundleIDs = ["com.example.private"]
        var confirm: (@Sendable (DesktopAction, String) async -> Bool)?
        if let approve {
            confirm = { [log] _, _ in log.withLock { $0.append("confirm") }; return approve }
        }
        return LiveMultimodalCoordinator(
            backend: self, capturer: capture, inputDriver: driver, config: config,
            snapshotProvider: { [context, elements] _ in
                AccessibilitySnapshot(windowContext: context.withLock { $0 }, elements: elements.withLock { $0 })
            },
            closeButtonInspector: { _ in close }, taskArbiter: ConcurrentTaskArbiter(),
            auditLogger: auditLogger, onConfirmationRequest: confirm,
            onHangup: { [log] in log.withLock { $0.append("hangup") } },
            onGlideScroll: { [log] direction, speed in log.withLock { $0.append("\(direction) \(speed)") } }
        )
    }

    func emit(_ lines: [String], name: String = "act") {
        stream.continuation.yield(.toolCall(.init(id: "batch", name: name, lines: lines)))
    }
    func run(_ lines: [String], name: String = "act") async throws -> [String: Any] {
        emit(lines, name: name)
        return try await response()
    }
    func response() async throws -> [String: Any] {
        try await waitUntil { self.reply.withLock { $0 != nil } }
        let json = try #require(reply.withLock { $0 })
        return try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }
    func sendToolResponse(callID: String, name: String, responseJSON: String) async {
        reply.withLock { $0 = responseJSON }
    }
    func disconnect() async {
        disconnected.withLock { $0 = true }
        stream.continuation.finish()
    }
    func connect(interactionMode: InteractionMode, speakAudio: Bool) async throws {}
    func sendAudioPCM16(_ pcmData: Data, sampleRate: Int) async {}
    func sendVideoFrame(_ jpegData: Data) async {}
    func sendText(_ text: String) async {}
}
