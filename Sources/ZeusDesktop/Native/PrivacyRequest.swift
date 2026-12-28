import Foundation
import Security

/// macOS ends a program that asks for private data without saying why, and never asks for one that is signed without
/// the right to it. So both are looked up before anybody is asked.
enum PrivacyRequest {
    /// Why this program cannot ask. Nil when it can.
    static func missing(usage key: String, entitlement: String?) -> String? {
        guard Bundle.main.object(forInfoDictionaryKey: key) is String else { return "this program cannot ask for the permission. Use the Zeus app." }
        guard let entitlement, isHardened, !hasEntitlement(entitlement) else { return nil }
        return "this build of Zeus is signed without \(entitlement)."
    }

    private static func hasEntitlement(_ name: String) -> Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return SecTaskCopyValueForEntitlement(task, name as CFString, nil) as? Bool ?? false
    }

    private static var isHardened: Bool {
        var code: SecCode?, still: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code, SecCodeCopyStaticCode(code, [], &still) == errSecSuccess, let still,
              SecCodeCopySigningInformation(still, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let flags = (info as? [String: Any])?[kSecCodeInfoFlags as String] as? UInt32 else { return false }
        return flags & 0x10000 != 0
    }
}
