import AppKit
import Combine
import ZeusCore
import ZeusDesktop

@MainActor
protocol ManagedRemoteDesktopSession: AnyObject, Sendable {
    var onPairingCodeChanged: (@Sendable (String) -> Void)? { get set }
    func start() async throws -> RemoteDesktopConnectionInfo
    func stop()
    func status() -> RemoteDesktopServer.Status
}

extension RemoteDesktopSession: ManagedRemoteDesktopSession {}

@MainActor
final class RemoteDesktopManager {
    struct Settings: Equatable, Sendable {
        let remote: RemoteDesktopConfiguration
        let interactionMode: InteractionMode
        let reviewMode: ReviewMode
        let allowDestructiveInNeverMode: Bool
        let executorPolicyMode: Bool
        let maxAutoSpendUSD: Double
        let blackout: [String]
        let incognito: Bool

        init(_ config: ZeusConfig) {
            var remote = config.remoteDesktop.effective
            if config.interactionMode == .guide || config.reviewMode == .dryRun {
                remote.allowRemoteInput = false
            }
            self.remote = remote
            interactionMode = config.interactionMode
            reviewMode = config.reviewMode
            allowDestructiveInNeverMode = config.allowDestructiveInNeverMode
            executorPolicyMode = config.executorPolicyMode
            maxAutoSpendUSD = config.maxAutoSpendUSD
            blackout = config.privacyBlackoutBundleIDs
            incognito = config.incognitoShieldEnabled
        }
    }

    struct Dependencies {
        var prepare: @MainActor (Settings) async -> Void
        var makeSession: @MainActor (Settings) -> any ManagedRemoteDesktopSession

        static func live(stream: LiveScreenStream) -> Self {
            Self(prepare: { settings in
                try? await stream.start(
                    maxDimension: max(1280, settings.remote.remoteScale),
                    blackoutBundleIDs: settings.blackout,
                    frameRate: max(12, settings.remote.fps),
                    compressionQuality: 0.7,
                    incognitoShieldEnabled: settings.incognito
                )
            }, makeSession: { settings in
                RemoteDesktopSession(
                    configuration: settings.remote,
                    capturer: stream,
                    inputDriver: RemoteDesktopInputDriver(
                        geometryProvider: { ScreenCaptureKitDriver.currentPrimaryGeometry() },
                        contextProvider: { AccessibilityInspector.captureWindowContext() },
                        interactionMode: settings.interactionMode,
                        reviewMode: settings.reviewMode,
                        allowDestructiveInNeverMode: settings.allowDestructiveInNeverMode,
                        executorPolicyMode: settings.executorPolicyMode,
                        maxAutoSpendUSD: settings.maxAutoSpendUSD,
                        privacyBlackoutBundleIDs: settings.blackout,
                        incognitoShieldEnabled: settings.incognito,
                        auditLogger: AuditLogger(),
                        sessionID: "remote"
                    ),
                    pairingCode: .generate(),
                    blackoutBundleIDs: settings.blackout,
                    incognitoShieldEnabled: settings.incognito
                )
            })
        }
    }

    private let dependencies: Dependencies
    private var remoteDesktopSession: (any ManagedRemoteDesktopSession)?
    private var startingSession: (any ManagedRemoteDesktopSession)?
    private var remoteDesktopConfigSignature: Settings?
    private var remoteDesktopGeneration: UInt64 = 0
    private var terminationObserver: AnyCancellable?

    private(set) var info: RemoteDesktopConnectionInfo?
    private(set) var status: RemoteDesktopServer.Status?
    private(set) var error: String?
    var onStateChange: (RemoteDesktopManager) -> Void = { _ in }
    var log: (String) -> Void = { _ in }

    init(dependencies: Dependencies) {
        self.dependencies = dependencies
    }

    func observeTermination() {
        terminationObserver = NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.stop() }
            }
    }

    @discardableResult
    func sync(config: ZeusConfig) -> Task<Void, Never>? {
        let settings = Settings(config)
        guard settings.remote.enabled else {
            stop()
            return nil
        }
        // Reserve the signature during startup too, before either suspension point.
        guard remoteDesktopConfigSignature != settings else { return nil }
        stop()
        remoteDesktopConfigSignature = settings
        error = nil
        let generation = remoteDesktopGeneration
        onStateChange(self)
        return Task { [weak self] in
            guard let self, self.remoteDesktopGeneration == generation else { return }
            await self.dependencies.prepare(settings)
            guard self.remoteDesktopGeneration == generation else { return }
            let session = self.dependencies.makeSession(settings)
            session.onPairingCodeChanged = { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.remoteDesktopGeneration == generation else { return }
                    self.refreshStatus()
                    self.log("Remote desktop pairing code rotated")
                }
            }
            self.startingSession = session
            defer { if self.startingSession === session { self.startingSession = nil } }
            do {
                let info = try await session.start()
                guard self.remoteDesktopGeneration == generation else {
                    session.stop()
                    return
                }
                self.remoteDesktopSession = session
                self.info = info
                self.refreshStatus()
                self.log("Remote desktop ready at \(info.playerURLString)")
            } catch {
                session.stop()
                guard self.remoteDesktopGeneration == generation else { return }
                self.remoteDesktopConfigSignature = nil
                self.error = error.localizedDescription
                self.onStateChange(self)
            }
        }
    }

    func stop() {
        remoteDesktopGeneration &+= 1
        startingSession?.stop()
        startingSession = nil
        remoteDesktopSession?.stop()
        remoteDesktopSession = nil
        remoteDesktopConfigSignature = nil
        info = nil
        status = nil
        onStateChange(self)
    }

    func refreshStatus() {
        guard let session = remoteDesktopSession else { return }
        let current = session.status()
        status = current
        if let info, info.pairingCode != current.pairingCode {
            self.info = info.replacingPairingCode(current.pairingCode)
        }
        onStateChange(self)
    }
}
