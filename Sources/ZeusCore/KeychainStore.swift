import Foundation
import Security

public enum KeychainError: Error, LocalizedError, Sendable {
    case encodingFailed
    case osStatus(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .encodingFailed:
            return "Unable to encode credential string as UTF-8."
        case let .osStatus(status):
            if let message = SecCopyErrorMessageString(status, nil) as String? {
                return "Keychain error (\(status)): \(message)"
            }
            return "Keychain error (\(status))."
        }
    }
}

public struct ResolvedCredential: Sendable, Equatable {
    public let apiKey: String?
    public let source: String

    public init(apiKey: String?, source: String) {
        self.apiKey = apiKey
        self.source = source
    }

    public var isPresent: Bool {
        if let key = apiKey {
            return !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return false
    }
}

public final class KeychainStore: @unchecked Sendable {
    public static let defaultService = "dev.danslab.zeus.api-keys"
    private let service: String

    public init(service: String = KeychainStore.defaultService) {
        self.service = service
    }

    public func saveKey(_ apiKey: String, for provider: ProviderKind) throws {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8) else {
            throw KeychainError.encodingFailed
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
        ]

        let attributesToUpdate: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlocked,
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributesToUpdate as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus != errSecItemNotFound {
            throw KeychainError.osStatus(updateStatus)
        }

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw KeychainError.osStatus(addStatus)
        }
    }

    public func loadKey(for provider: ProviderKind) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8)?
                  .trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        return value
    }

    public func deleteKey(for provider: ProviderKind) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.osStatus(status)
        }
    }

    public func resolveCredential(
        for provider: ProviderKind,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        allowKeychain: Bool = true
    ) -> ResolvedCredential {
        if !provider.requiresAPIKey {
            let source: String
            switch provider {
            case .ollama: source = "local-ollama"
            case .chatgptCLI, .claudeCodeCLI: source = "cli-subscription"
            default: source = "offline-demo"
            }
            return ResolvedCredential(apiKey: provider == .ollama ? "ollama" : nil, source: source)
        }
        if allowKeychain, let keychainVal = loadKey(for: provider) {
            return ResolvedCredential(apiKey: keychainVal, source: "keychain")
        }
        if let envName = provider.envVarName,
           let envVal = environment[envName]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envVal.isEmpty {
            return ResolvedCredential(apiKey: envVal, source: "env:\(envName)")
        }
        if provider == .gemini,
           let googleVal = environment["GOOGLE_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !googleVal.isEmpty {
            return ResolvedCredential(apiKey: googleVal, source: "env:GOOGLE_API_KEY")
        }
        if provider == .freellmapi, let localKey = Self.loadOpenCodeFreeLLMKey() {
            return ResolvedCredential(apiKey: localKey, source: "opencode-config")
        }
        return ResolvedCredential(apiKey: nil, source: "missing")
    }

    private static func loadOpenCodeFreeLLMKey() -> String? {
        let path = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/opencode/opencode.json")
        guard let data = try? Data(contentsOf: path),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let providers = json["provider"] as? [String: Any],
              let freellm = providers["freellm"] as? [String: Any],
              let options = freellm["options"] as? [String: Any],
              let key = options["apiKey"] as? String else {
            return nil
        }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public func saveSecret(_ secret: String, account: String) throws {
        let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8) else {
            throw KeychainError.encodingFailed
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]

        let attributesToUpdate: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlocked,
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributesToUpdate as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus != errSecItemNotFound {
            throw KeychainError.osStatus(updateStatus)
        }

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw KeychainError.osStatus(addStatus)
        }
    }

    public func loadSecret(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8)?
                  .trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        return value
    }

    public func deleteSecret(account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.osStatus(status)
        }
    }

    public func resolveFishAudioAPIKey(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        allowKeychain: Bool = true
    ) -> ResolvedCredential {
        for envName in ["FISH_API_KEY", "FISH_AUDIO_API_KEY"] {
            if let envVal = environment[envName]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !envVal.isEmpty {
                return ResolvedCredential(apiKey: envVal, source: "env:\(envName)")
            }
        }
        if allowKeychain, let keychainVal = loadSecret(account: "fish_audio") {
            return ResolvedCredential(apiKey: keychainVal, source: "keychain")
        }
        return ResolvedCredential(apiKey: nil, source: "missing")
    }

    public func resolveGoogleDecisionKey(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        allowKeychain: Bool = true
    ) -> ResolvedCredential {
        resolveCredential(for: .gemini, environment: environment, allowKeychain: allowKeychain)
    }
}
