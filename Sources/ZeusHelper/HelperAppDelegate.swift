import AppKit
import Foundation
import Security
import ZeusCore

@MainActor
final class HelperAppDelegate: NSObject, NSApplicationDelegate {
    private let service = HelperService()
    private var listener: NSXPCListener?
    private var listenerDelegate: HelperListenerDelegate?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let delegate = HelperListenerDelegate(service: service)
        let listener = NSXPCListener(machServiceName: ZeusHelperConstants.machServiceName)
        listener.delegate = delegate
        listener.resume()
        listenerDelegate = delegate
        self.listener = listener
        service.restoreLastSessionHotkeys()
    }

    func applicationWillTerminate(_ notification: Notification) {
        listener?.invalidate()
        listener = nil
        service.shutdown()
    }
}

final class HelperListenerDelegate: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    private let service: HelperService
    private let requirement: String

    init(service: HelperService) {
        self.service = service
        self.requirement = ZeusHelperConstants.clientCodeSigningRequirement(
            teamIdentifier: Self.ownTeamIdentifier()
        )
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        // Only same-Team Zeus binaries (app, CLI, helper) may drive the helper.
        newConnection.setCodeSigningRequirement(requirement)
        newConnection.exportedInterface = NSXPCInterface(with: ZeusHelperXPCProtocol.self)
        newConnection.exportedObject = service
        newConnection.resume()
        return true
    }

    private static func ownTeamIdentifier() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(
            staticCode,
            SecCSFlags(rawValue: kSecCSSigningInformation),
            &information
        ) == errSecSuccess,
        let dictionary = information as? [String: Any] else {
            return nil
        }
        return dictionary[kSecCodeInfoTeamIdentifier as String] as? String
    }
}
