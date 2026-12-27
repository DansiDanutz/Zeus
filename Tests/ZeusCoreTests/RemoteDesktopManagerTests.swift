import Foundation
import Testing
import ZeusCore
@testable import ZeusDesktop
@testable import ZeusUI

@MainActor
struct RemoteDesktopManagerTests {
    private final class Session: ManagedRemoteDesktopSession {
        var onPairingCodeChanged: (@Sendable (String) -> Void)?
        var code = "123456"
        var stops = 0
        var failure: NSError?
        var waitForStart: (() async -> Void)?

        func start() async throws -> RemoteDesktopConnectionInfo {
            await waitForStart?()
            if let failure { throw failure }
            return RemoteDesktopConnectionInfo(
                port: 8790, pairingCode: code, playerURLString: "http://localhost/",
                streamURLString: "ws://localhost/stream", codec: .jpeg, remoteScale: 1280, fps: 12
            )
        }

        func stop() { stops += 1 }

        func status() -> RemoteDesktopServer.Status {
            .init(isRunning: true, port: 8790, connectedClients: 1, pairedClients: 1,
                  pairingCode: code, lastError: nil, allowsLAN: false)
        }
    }

    private var enabled: ZeusConfig {
        var config = ZeusConfig()
        config.remoteDesktop.enabled = true
        config.interactionMode = .act
        config.reviewMode = .safe
        return config
    }

    @Test func deduplicatesPendingAndRunningStartsAndTracksPrivacy() async {
        var sessions: [Session] = []
        let manager = RemoteDesktopManager(dependencies: .init(prepare: { _ in }, makeSession: { _ in
            let session = Session()
            sessions.append(session)
            return session
        }))
        var config = enabled
        let first = manager.sync(config: config)
        #expect(manager.sync(config: config) == nil)
        await first?.value
        #expect(manager.sync(config: config) == nil)
        #expect(sessions.count == 1)
        config.privacyBlackoutBundleIDs.append("org.example.private")
        await manager.sync(config: config)?.value
        #expect(sessions.count == 2)
        #expect(sessions.first?.stops == 1)
        config.remoteDesktop.enabled = false
        manager.sync(config: config)
        #expect(sessions.last?.stops == 1)
        #expect(manager.info == nil && manager.status == nil)
    }

    @Test(arguments: [true, false])
    func lateStartCannotReplaceRestartOrUndoStop(restart: Bool) async {
        let old = Session()
        let current = Session()
        current.code = "654321"
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        old.waitForStart = {
            started.continuation.yield()
            for await _ in release.stream { break }
        }
        let manager = RemoteDesktopManager(dependencies: .init(prepare: { _ in }, makeSession: {
            $0.remote.port == 8790 ? old : current
        }))
        var config = enabled
        config.remoteDesktop.port = 8790
        let pending = manager.sync(config: config)
        for await _ in started.stream { break }
        if restart {
            config.remoteDesktop.port += 1
            await manager.sync(config: config)?.value
        } else {
            manager.stop()
        }
        release.continuation.finish()
        await pending?.value
        // Once while it starts, and again in case the start got through all the same.
        #expect(old.stops == 2)
        #expect(manager.info?.pairingCode == (restart ? current.code : nil))
        #expect(manager.status == (restart ? current.status() : nil))
        #expect(manager.error == nil)
    }

    @Test func guideAndDryRunAreViewOnly() async {
        var permissions: [Bool] = []
        let manager = RemoteDesktopManager(dependencies: .init(prepare: { _ in }, makeSession: {
            permissions.append($0.remote.allowRemoteInput)
            return Session()
        }))
        var config = enabled
        config.remoteDesktop.allowRemoteInput = true
        config.interactionMode = .guide
        await manager.sync(config: config)?.value
        config.interactionMode = .act
        config.reviewMode = .dryRun
        await manager.sync(config: config)?.value
        config.reviewMode = .safe
        await manager.sync(config: config)?.value
        config.remoteDesktop.allowRemoteInput = false
        await manager.sync(config: config)?.value
        #expect(permissions == [false, false, true, false])
    }

    @Test func publishesFailureRetryRotationRefreshAndStop() async {
        let session = Session()
        session.failure = NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "busy"])
        let manager = RemoteDesktopManager(dependencies: .init(prepare: { _ in }, makeSession: { _ in session }))
        var info: RemoteDesktopConnectionInfo?
        var status: RemoteDesktopServer.Status?
        var error: String?
        manager.onStateChange = { info = $0.info; status = $0.status; error = $0.error }
        await manager.sync(config: enabled)?.value
        #expect(error == "busy" && info == nil && status == nil)
        session.failure = nil
        await manager.sync(config: enabled)?.value
        #expect(error == nil && info?.pairingCode == session.code && status == session.status())
        session.code = "222222"
        session.onPairingCodeChanged?(session.code)
        for _ in 0..<100 where info?.pairingCode != session.code { await Task.yield() }
        #expect(info?.pairingCode == session.code && status == session.status())
        session.code = "333333"
        manager.refreshStatus()
        #expect(info?.pairingCode == session.code && status == session.status())
        manager.stop()
        #expect(info == nil && status == nil && error == nil)
    }
}
