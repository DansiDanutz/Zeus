import CoreGraphics
import Foundation
import os
import ZeusCore

public struct RemoteDesktopConnectionInfo: Sendable, Equatable {
    public let port: UInt16
    public let pairingCode: String
    public let playerURLString: String
    public let streamURLString: String
    public let codec: RemoteVideoCodec
    public let remoteScale: Int
    public let fps: Int
    public let allowLAN: Bool

    public init(
        port: UInt16,
        pairingCode: String,
        playerURLString: String,
        streamURLString: String,
        codec: RemoteVideoCodec,
        remoteScale: Int,
        fps: Int,
        allowLAN: Bool = false
    ) {
        self.port = port
        self.pairingCode = pairingCode
        self.playerURLString = playerURLString
        self.streamURLString = streamURLString
        self.codec = codec
        self.remoteScale = remoteScale
        self.fps = fps
        self.allowLAN = allowLAN
    }

    public func replacingPairingCode(_ code: String) -> RemoteDesktopConnectionInfo {
        RemoteDesktopConnectionInfo(
            port: port,
            pairingCode: code,
            playerURLString: playerURLString,
            streamURLString: streamURLString,
            codec: codec,
            remoteScale: remoteScale,
            fps: fps,
            allowLAN: allowLAN
        )
    }
}

public struct RemoteInputSafetyDecision: Sendable, Equatable {
    public let action: DesktopAction
    public let risk: RiskLevel
    public let verdict: SafetyVerdict
    public let shouldExecute: Bool

    public init(action: DesktopAction, risk: RiskLevel, verdict: SafetyVerdict, shouldExecute: Bool) {
        self.action = action
        self.risk = risk
        self.verdict = verdict
        self.shouldExecute = shouldExecute
    }
}

/// Maps normalized remote input events onto the local display via the same
/// CoreGraphics driver used by the desktop agent, gated by `SafetyGate`
/// (review mode + Guide/dry-run enforcement) and recorded in `AuditLogger`.
public final class RemoteDesktopInputDriver: @unchecked Sendable {
    public typealias InputHandler = @Sendable (RemoteInputEvent) async -> Bool

    private let geometryProvider: @Sendable () -> DisplayGeometry
    private let driver: any DesktopInputDriver
    private let contextProvider: @Sendable () -> WindowContextSnapshot
    private let actionLabelProvider: @Sendable (CGPoint) -> String?
    private let windowsInSight: @Sendable () -> [WindowContextSnapshot]
    private let transactionGate = RemoteInputTransactionGate()
    private let interactionMode: InteractionMode
    private let reviewMode: ReviewMode
    private let allowDestructiveInNeverMode: Bool
    private let executorPolicyMode: Bool
    private let maxAutoSpendUSD: Double
    private let privacyBlackoutBundleIDs: [String]
    private let incognitoShieldEnabled: Bool
    private let auditLogger: AuditLogger
    private let sessionID: String

    public init(
        geometryProvider: @escaping @Sendable () -> DisplayGeometry = { ScreenCaptureKitDriver.currentPrimaryGeometry() },
        driver: any DesktopInputDriver = CoreGraphicsInputDriver(),
        contextProvider: @escaping @Sendable () -> WindowContextSnapshot = { AccessibilityInspector.captureWindowContext() },
        actionLabelProvider: @escaping @Sendable (CGPoint) -> String? = { AccessibilityInspector.actionLabelAt(logicalPoint: $0) },
        windowsInSight: @escaping @Sendable () -> [WindowContextSnapshot] = { WindowOwner.windowsInSight() },
        interactionMode: InteractionMode = .act,
        reviewMode: ReviewMode = .safe,
        allowDestructiveInNeverMode: Bool = false,
        executorPolicyMode: Bool = false,
        maxAutoSpendUSD: Double = 0,
        privacyBlackoutBundleIDs: [String] = defaultPrivacyBlackoutBundleIDs,
        incognitoShieldEnabled: Bool = true,
        auditLogger: AuditLogger = AuditLogger(),
        sessionID: String = "remote"
    ) {
        self.geometryProvider = geometryProvider
        self.driver = driver
        self.contextProvider = contextProvider
        self.actionLabelProvider = actionLabelProvider
        self.windowsInSight = windowsInSight
        self.interactionMode = interactionMode
        self.reviewMode = reviewMode
        self.allowDestructiveInNeverMode = allowDestructiveInNeverMode
        self.executorPolicyMode = executorPolicyMode
        self.maxAutoSpendUSD = maxAutoSpendUSD
        self.privacyBlackoutBundleIDs = privacyBlackoutBundleIDs
        self.incognitoShieldEnabled = incognitoShieldEnabled
        self.auditLogger = auditLogger
        self.sessionID = sessionID
    }

    public static let maxScrollDelta: Double = 5_000.0

    /// Rejects non-finite or oversized remote scroll deltas before they can reach
    /// CoreGraphics `Int32` conversion.
    public static func validatedScrollDeltas(deltaX: Double?, deltaY: Double?) -> (deltaX: Double, deltaY: Double)? {
        let dx = deltaX ?? 0
        let dy = deltaY ?? 0
        guard dx.isFinite, dy.isFinite, abs(dx) <= maxScrollDelta, abs(dy) <= maxScrollDelta else {
            return nil
        }
        return (deltaX: dx, deltaY: dy)
    }

    private static func clampedScrollDelta(_ raw: Double?) -> Double {
        guard let raw, raw.isFinite else { return 0 }
        return min(max(raw, -maxScrollDelta), maxScrollDelta)
    }

    public func handle(_ event: RemoteInputEvent) async -> Bool {
        await transactionGate.run { [self] in
            await handleTransaction(event)
        }
    }

    private func handleTransaction(_ event: RemoteInputEvent) async -> Bool {
        let geometry = geometryProvider()
        let point = Self.logicalPoint(for: event, geometry: geometry)
        var context = contextProvider()
        var targetLabel = event.kind == .move ? nil : point.flatMap(actionLabelProvider)
        let decision = Self.evaluateSafety(
            event: event,
            point: point,
            context: context,
            resolvedTargetLabel: targetLabel,
            interactionMode: interactionMode,
            reviewMode: reviewMode,
            allowDestructiveInNeverMode: allowDestructiveInNeverMode,
            executorPolicyMode: executorPolicyMode,
            maxAutoSpendUSD: maxAutoSpendUSD,
            privacyBlackoutBundleIDs: privacyBlackoutBundleIDs,
            incognitoShieldEnabled: incognitoShieldEnabled,
            windowsInSight: windowsInSight
        )
        let report = SafetyGate.reportingAction(decision.action, context: context)
        let start = ContinuousClock.now
        switch decision.verdict {
        case let .confirm(reason), let .block(reason):
            await record(
                event,
                action: report,
                risk: decision.risk,
                verdict: "blocked",
                durationMs: elapsedMs(since: start),
                note: reason
            )
            return false
        case let .dryRunPreview(reason):
            await record(
                event,
                action: report,
                risk: decision.risk,
                verdict: "dry_run",
                durationMs: elapsedMs(since: start),
                note: reason
            )
            return false
        case .allow:
            break
        }
        if event.kind != .move {
            // The focused app/control can change while AX lookup and policy evaluation run.
            // Re-evaluate immediately before dispatch against the final point and current context.
            let originalContext = context
            let originalLabel = targetLabel
            context = contextProvider()
            targetLabel = point.flatMap(actionLabelProvider)
            let finalDecision = Self.evaluateSafety(
                event: event,
                point: point,
                context: context,
                resolvedTargetLabel: targetLabel,
                interactionMode: interactionMode,
                reviewMode: reviewMode,
                allowDestructiveInNeverMode: allowDestructiveInNeverMode,
                executorPolicyMode: executorPolicyMode,
                maxAutoSpendUSD: maxAutoSpendUSD,
                privacyBlackoutBundleIDs: privacyBlackoutBundleIDs,
                incognitoShieldEnabled: incognitoShieldEnabled,
                windowsInSight: windowsInSight
            )
            guard !Task.isCancelled, finalDecision.shouldExecute,
                  SafetyGate.targetIsStable(action: decision.action, expected: originalContext, current: context,
                                            originalLabel: originalLabel, currentLabel: targetLabel) else {
                await record(event, action: SafetyGate.reportingAction(finalDecision.action, context: context),
                             risk: finalDecision.risk, verdict: "blocked", durationMs: elapsedMs(since: start),
                             note: "Desktop context changed before dispatch")
                return false
            }
        } else if Task.isCancelled {
            return false
        }
        do {
            switch event.kind {
            case .move:
                if let point { try await driver.move(to: point) }
            case .click:
                if let point { try await driver.click(at: point, button: .left, clicks: 1) }
            case .rightClick:
                if let point { try await driver.click(at: point, button: .right, clicks: 1) }
            case .doubleClick:
                if let point { try await driver.click(at: point, button: .left, clicks: 2) }
            case .scroll:
                guard let deltas = Self.validatedScrollDeltas(deltaX: event.deltaX, deltaY: event.deltaY) else {
                    await record(
                        event,
                        action: report,
                        risk: decision.risk,
                        verdict: "blocked",
                        durationMs: elapsedMs(since: start),
                        note: "Scroll delta out of valid range (±\(Int(Self.maxScrollDelta)))"
                    )
                    return false
                }
                try await driver.scroll(at: point, deltaX: deltas.deltaX, deltaY: deltas.deltaY)
            case .type:
                if let text = event.text, !text.isEmpty {
                    try await driver.typeText(text, submit: false)
                }
            case .key:
                if let key = event.key, !key.isEmpty {
                    let parts = Self.keyParts(key)
                    if !parts.isEmpty { try await driver.hotkey(parts) }
                }
            case .down, .up:
                break
            }
            await record(
                event,
                action: report,
                risk: decision.risk,
                verdict: "executed",
                durationMs: elapsedMs(since: start),
                note: ""
            )
            return true
        } catch {
            await record(
                event,
                action: report,
                risk: decision.risk,
                verdict: "failed",
                durationMs: elapsedMs(since: start),
                note: error.localizedDescription
            )
            return false
        }
    }

    public static func evaluateSafety(
        event: RemoteInputEvent,
        point: CGPoint?,
        context: WindowContextSnapshot,
        resolvedTargetLabel: String? = nil,
        interactionMode: InteractionMode,
        reviewMode: ReviewMode,
        allowDestructiveInNeverMode: Bool,
        executorPolicyMode: Bool = false,
        maxAutoSpendUSD: Double = 0,
        privacyBlackoutBundleIDs: [String] = defaultPrivacyBlackoutBundleIDs,
        incognitoShieldEnabled: Bool = true,
        windowsInSight: () -> [WindowContextSnapshot] = { WindowOwner.windowsInSight() }
    ) -> RemoteInputSafetyDecision {
        let action = desktopAction(for: event, point: point)
        if event.kind != .move,
           interactionMode != .guide,
           reviewMode != .dryRun,
           SafetyGate.isProtectedWindow(
               context,
               blackoutBundleIDs: privacyBlackoutBundleIDs,
               incognitoShieldEnabled: incognitoShieldEnabled
           ) {
            return RemoteInputSafetyDecision(
                action: action,
                risk: .destructive,
                verdict: .block(reason: "Protected app is in front — remote input is blocked."),
                shouldExecute: false
            )
        }
        if interactionMode != .guide, reviewMode != .dryRun,
           WindowOwner.screenshotShowsProtected(action, blackoutBundleIDs: privacyBlackoutBundleIDs, incognitoShieldEnabled: incognitoShieldEnabled, windows: windowsInSight) {
            return RemoteInputSafetyDecision(action: action, risk: .destructive, verdict: .block(reason: WindowOwner.screenshotRefusal), shouldExecute: false)
        }
        let riskAction: DesktopAction
        if event.kind == .key, context.isSecureTextFieldFocused || context.focusedRole == "AXSecureTextField" {
            riskAction = .typeText(text: event.key ?? "", submit: false)
        } else {
            riskAction = action
        }
        let risk = SafetyGate.classifyRisk(action: riskAction, context: context, resolvedTargetLabel: resolvedTargetLabel)
        // Pointer motion is never worth a confirmation prompt in `.always` mode,
        // but Guide and dry-run still gate it.
        let effectiveReview: ReviewMode = event.kind == .move && reviewMode == .always ? .safe : reviewMode
        let verdict = SafetyGate.evaluate(
            action: riskAction,
            context: context,
            interactionMode: interactionMode,
            reviewMode: effectiveReview,
            resolvedTargetLabel: resolvedTargetLabel,
            sessionApprovedElevated: false,
            allowDestructiveInNeverMode: allowDestructiveInNeverMode,
            executorPolicyMode: executorPolicyMode,
            maxAutoSpendUSD: maxAutoSpendUSD
        )
        let shouldExecute: Bool
        switch verdict {
        case .allow:
            shouldExecute = true
        case .confirm, .block, .dryRunPreview:
            shouldExecute = false
        }
        return RemoteInputSafetyDecision(action: action, risk: risk, verdict: verdict, shouldExecute: shouldExecute)
    }

    public static func desktopAction(for event: RemoteInputEvent, point: CGPoint?) -> DesktopAction {
        let target = ActionTarget.point(PointSpec(x: Double(point?.x ?? 0), y: Double(point?.y ?? 0), unit: .pixels))
        switch event.kind {
        case .move:
            return .move(target: target)
        case .click:
            return .click(target: target, button: .left, clicks: 1)
        case .rightClick:
            return .click(target: target, button: .right, clicks: 1)
        case .doubleClick:
            return .doubleClick(target: target)
        case .scroll:
            return .scroll(
                target: point == nil ? nil : target,
                deltaX: clampedScrollDelta(event.deltaX),
                deltaY: clampedScrollDelta(event.deltaY)
            )
        case .type:
            return .typeText(text: event.text ?? "", submit: false)
        case .key:
            return .hotkey(keys: keyParts(event.key ?? ""))
        case .down:
            return .holdMouse(button: .left)
        case .up:
            return .releaseMouse(button: .left)
        }
    }

    private static func logicalPoint(for event: RemoteInputEvent, geometry: DisplayGeometry) -> CGPoint? {
        guard let x = event.x, let y = event.y else { return nil }
        return CGPoint(
            x: geometry.logicalOriginX + x * max(1, geometry.logicalWidth),
            y: geometry.logicalOriginY + y * max(1, geometry.logicalHeight)
        )
    }

    private static func keyParts(_ keyString: String) -> [String] {
        keyString
            .split(separator: "+")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
    }

    private func record(
        _ event: RemoteInputEvent,
        action: DesktopAction,
        risk: RiskLevel,
        verdict: String,
        durationMs: Int,
        note: String
    ) async {
        guard event.kind != .move else { return }
        await auditLogger.append(
            sessionID: sessionID,
            step: 0,
            action: action.summary,
            risk: risk,
            verdict: verdict,
            durationMs: durationMs,
            note: note
        )
    }

    private func elapsedMs(since start: ContinuousClock.Instant) -> Int {
        let d = start.duration(to: .now)
        return max(1, Int(d.components.seconds * 1000) + Int(d.components.attoseconds / 1_000_000_000_000_000))
    }
}

private actor RemoteInputTransactionGate {
    private var locked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func run<T: Sendable>(_ operation: @Sendable () async -> T) async -> T {
        await acquire()
        defer { release() }
        return await operation()
    }

    private func acquire() async {
        guard locked else {
            locked = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty {
            locked = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}

/// Owns the remote-desktop server, screen capture pump and input driver.
public final class RemoteDesktopSession: @unchecked Sendable {
    public let configuration: RemoteDesktopConfiguration
    public let pairingCode: RemotePairingCode

    private let capturer: ScreenCapturing
    private let inputDriver: RemoteDesktopInputDriver
    private let server: RemoteDesktopServer
    private let blackoutBundleIDs: [String]
    private let incognitoShieldEnabled: Bool
    private let lock = NSLock()
    private var streamTask: Task<Void, Never>?
    private var forceKeyFrame = false
    private let log = Logger(subsystem: "com.danslab.zeus", category: "remote-desktop")

    public init(
        configuration: RemoteDesktopConfiguration,
        capturer: ScreenCapturing,
        inputDriver: RemoteDesktopInputDriver = RemoteDesktopInputDriver(),
        pairingCode: RemotePairingCode = .generate(),
        sessionName: String = "Zeus on this Mac",
        blackoutBundleIDs: [String] = [],
        incognitoShieldEnabled: Bool = true
    ) {
        let effective = configuration.effective
        self.configuration = effective
        self.pairingCode = pairingCode
        self.capturer = capturer
        self.inputDriver = inputDriver
        self.blackoutBundleIDs = blackoutBundleIDs
        self.incognitoShieldEnabled = incognitoShieldEnabled
        self.server = RemoteDesktopServer(configuration: effective, pairingCode: pairingCode, sessionName: sessionName)
        self.server.onInput = { event in
            await inputDriver.handle(event)
        }
        self.server.onKeyframeRequest = { [weak self] in
            self?.lock.withLock { self?.forceKeyFrame = true }
        }
    }

    public var isRunning: Bool {
        server.status().isRunning
    }

    public func status() -> RemoteDesktopServer.Status {
        server.status()
    }

    /// Fired when the server rotates the pairing code (TTL expiry or lockout).
    public var onPairingCodeChanged: (@Sendable (String) -> Void)? {
        didSet { server.onPairingCodeChanged = onPairingCodeChanged }
    }

    public func start() async throws -> RemoteDesktopConnectionInfo {
        let endpoint = try await server.start()
        let status = server.status()
        let port = status.port != 0 ? status.port : endpoint.port
        let info = RemoteDesktopConnectionInfo(
            port: port,
            pairingCode: status.pairingCode,
            playerURLString: "http://127.0.0.1:\(port)/",
            streamURLString: "ws://127.0.0.1:\(port)/stream",
            codec: configuration.codec,
            remoteScale: configuration.remoteScale,
            fps: configuration.fps,
            allowLAN: configuration.allowLAN
        )
        _ = endpoint
        lock.withLock {
            streamTask?.cancel()
            streamTask = Task.detached(priority: .userInitiated) { [weak self] in
                await self?.runStreamLoop()
            }
        }
        return info
    }

    public func stop() {
        lock.withLock {
            streamTask?.cancel()
            streamTask = nil
        }
        server.stop()
    }

    /// Captures one frame and broadcasts it. Exposed for deterministic tests.
    public func broadcastSingleFrame(maxDimension: Int? = nil) async {
        let scale = maxDimension ?? configuration.remoteScale
        guard let frame = try? await capturer.capture(
            maxDimension: scale,
            blackoutBundleIDs: blackoutBundleIDs,
            incognitoShieldEnabled: incognitoShieldEnabled
        ) else { return }
        await encodeAndBroadcast(frame: frame)
    }

    private func runStreamLoop() async {
        let intervalMs = Int(max(16, (1000.0 / Double(max(1, configuration.fps))).rounded()))
        var encoder: RemoteVideoEncoder?
        var encoderWidth = 0
        var encoderHeight = 0
        var announcedCodec: RemoteVideoCodec?
        var frameIndex: UInt64 = 0

        while !Task.isCancelled {
            let paired = server.status().pairedClients
            if paired == 0 {
                try? await Task.sleep(for: .milliseconds(120))
                continue
            }
            guard let frame = try? await capturer.capture(
                maxDimension: configuration.remoteScale,
                blackoutBundleIDs: blackoutBundleIDs,
                incognitoShieldEnabled: incognitoShieldEnabled
            ) else {
                try? await Task.sleep(for: .milliseconds(intervalMs))
                continue
            }
            let sourceW = frame.cgImage?.width ?? frame.geometry.imageWidth
            let sourceH = frame.cgImage?.height ?? frame.geometry.imageHeight
            let size = RemoteDesktopConfiguration.outputSize(
                sourceWidth: sourceW,
                sourceHeight: sourceH,
                remoteScale: configuration.remoteScale
            )

            var encodedFrame: RemoteEncodedVideoFrame?
            if configuration.codec != .jpeg, let cgImage = frame.cgImage {
                if encoder == nil || encoderWidth != size.width || encoderHeight != size.height {
                    encoder = RemoteVideoEncoder(
                        codec: configuration.codec,
                        width: size.width,
                        height: size.height,
                        fps: configuration.fps
                    )
                    encoderWidth = size.width
                    encoderHeight = size.height
                    announcedCodec = nil
                }
                let force = lock.withLock { () -> Bool in
                    let value = forceKeyFrame
                    forceKeyFrame = false
                    return value
                }
                let timestamp = UInt32(truncatingIfNeeded: Int((Date().timeIntervalSince1970 * 1000).rounded()))
                if let encoder {
                    encodedFrame = await encoder.encode(
                        image: cgImage,
                        timestampMs: timestamp,
                        forceKeyframe: force || frameIndex % UInt64(max(1, configuration.fps * 2)) == 0
                    )
                }
            }

            if let encodedFrame {
                if let description = encodedFrame.parameterSetDescription, announcedCodec != encodedFrame.codec {
                    let config = Self.videoConfigMessage(
                        codec: encodedFrame.codec,
                        width: encodedFrame.width,
                        height: encodedFrame.height,
                        description: description
                    )
                    server.updateVideoConfig(config)
                    announcedCodec = encodedFrame.codec
                }
                let packet = RemoteVideoFramePacket(
                    codec: encodedFrame.codec,
                    width: encodedFrame.width,
                    height: encodedFrame.height,
                    timestampMs: encodedFrame.timestampMs,
                    isKeyframe: encodedFrame.isKeyframe,
                    payload: encodedFrame.payload
                )
                server.broadcast(frame: packet)
            } else if let cgImage = frame.cgImage {
                let target = RemoteFrameImageEncoder.resized(cgImage, width: size.width, height: size.height) ?? cgImage
                if let jpeg = RemoteFrameImageEncoder.jpegData(from: target, quality: 0.7) {
                    if announcedCodec != .jpeg {
                        let config = Self.videoConfigMessage(
                            codec: .jpeg,
                            width: size.width,
                            height: size.height,
                            description: nil
                        )
                        server.updateVideoConfig(config)
                        announcedCodec = .jpeg
                    }
                    let timestamp = UInt32(truncatingIfNeeded: Int((Date().timeIntervalSince1970 * 1000).rounded()))
                    let packet = RemoteVideoFramePacket(
                        codec: .jpeg,
                        width: size.width,
                        height: size.height,
                        timestampMs: timestamp,
                        isKeyframe: true,
                        payload: jpeg
                    )
                    server.broadcast(frame: packet)
                }
            }
            frameIndex &+= 1
            try? await Task.sleep(for: .milliseconds(intervalMs))
        }
    }

    private func encodeAndBroadcast(frame: CapturedFrame) async {
        guard let cgImage = frame.cgImage else { return }
        let size = RemoteDesktopConfiguration.outputSize(
            sourceWidth: cgImage.width,
            sourceHeight: cgImage.height,
            remoteScale: configuration.remoteScale
        )
        let config = Self.videoConfigMessage(codec: .jpeg, width: size.width, height: size.height, description: nil)
        server.updateVideoConfig(config)
        let target = RemoteFrameImageEncoder.resized(cgImage, width: size.width, height: size.height) ?? cgImage
        guard let jpeg = RemoteFrameImageEncoder.jpegData(from: target, quality: 0.7) else { return }
        let timestamp = UInt32(truncatingIfNeeded: Int((Date().timeIntervalSince1970 * 1000).rounded()))
        server.broadcast(frame: RemoteVideoFramePacket(
            codec: .jpeg,
            width: size.width,
            height: size.height,
            timestampMs: timestamp,
            isKeyframe: true,
            payload: jpeg
        ))
    }

    private static func videoConfigMessage(
        codec: RemoteVideoCodec,
        width: Int,
        height: Int,
        description: Data?
    ) -> RemoteServerMessage {
        var codecString: String?
        if let description {
            switch codec {
            case .h264:
                if description.count >= 4 {
                    let profile = String(format: "%02x", description[1])
                    let compat = String(format: "%02x", description[2])
                    let level = String(format: "%02x", description[3])
                    codecString = "avc1.\(profile)\(compat)\(level)"
                }
            case .hevc:
                if description.count >= 13 {
                    let tier = (description[1] & 0x20) != 0 ? "H" : "L"
                    codecString = "hev1.1.6.\(tier)\(description[12]).B0"
                }
            case .jpeg:
                break
            }
        }
        return RemoteServerMessage(
            kind: .videoConfig,
            codec: codec,
            width: width,
            height: height,
            descriptionBase64: description?.base64EncodedString(),
            codecString: codecString
        )
    }
}
