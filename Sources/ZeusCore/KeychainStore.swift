import Foundation
import LocalAuthentication
import os
import Security

public enum KeychainError: Error, LocalizedError, Sendable {
    case emptyCredential
    case encodingFailed
    case osStatus(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .emptyCredential: return "Enter a non-empty credential."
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
    private let cacheLock = NSLock()
    private var cachedKeys: [ProviderKind: String] = [:]
    private var cachedSecrets: [String: String] = [:]

    public init(service: String = KeychainStore.defaultService) {
        self.service = service
    }

    public func clearCache() {
        cacheLock.withLock {
            cachedKeys.removeAll()
            cachedSecrets.removeAll()
        }
    }

    public func saveKey(_ apiKey: String, for provider: ProviderKind) throws {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw KeychainError.emptyCredential }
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
            cacheLock.withLock { cachedKeys[provider] = trimmed }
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
        cacheLock.withLock { cachedKeys[provider] = trimmed }
    }

    public func loadKey(for provider: ProviderKind, allowInteractiveUI: Bool = true) -> String? {
        if let cached = cacheLock.withLock({ cachedKeys[provider] }) {
            return cached
        }
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        if !allowInteractiveUI {
            let ctx = LAContext()
            ctx.interactionNotAllowed = true
            query[kSecUseAuthenticationContext as String] = ctx
        }
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8)?
                  .trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        cacheLock.withLock { cachedKeys[provider] = value }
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
        _ = cacheLock.withLock { cachedKeys.removeValue(forKey: provider) }
    }

    public func resolveCredential(
        for provider: ProviderKind,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        allowKeychain: Bool = true,
        allowInteractiveUI: Bool = true
    ) -> ResolvedCredential {
        if provider == .freellmapi {
            if allowKeychain, let keychainVal = loadKey(for: .freellmapi, allowInteractiveUI: false) {
                return ResolvedCredential(apiKey: keychainVal, source: "keychain")
            }
            for envName in ["FREELMAPI_API_KEY", "FREELLMAPI_API_KEY"] {
                if let envVal = environment[envName]?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !envVal.isEmpty {
                    return ResolvedCredential(apiKey: envVal, source: "env:\(envName)")
                }
            }
            if let localKey = Self.loadOpenCodeProviderKey(providerName: "freellm", environment: environment) {
                return ResolvedCredential(apiKey: localKey, source: "opencode-config")
            }
            if allowKeychain, allowInteractiveUI, let keychainVal = loadKey(for: .freellmapi, allowInteractiveUI: true) {
                return ResolvedCredential(apiKey: keychainVal, source: "keychain")
            }
            return ResolvedCredential(apiKey: nil, source: "local-freellmapi")
        }
        if !provider.requiresAPIKey {
            let source: String
            switch provider {
            case .ollama: source = "local-ollama"
            case .lmstudio: source = "local-lmstudio"
            case .chatgptCLI, .claudeCodeCLI: source = "cli-subscription"
            default: source = "offline-demo"
            }
            let localKey: String? = switch provider {
            case .ollama: "ollama"
            case .lmstudio: "lm-studio"
            default: nil
            }
            return ResolvedCredential(apiKey: localKey, source: source)
        }
        if allowKeychain, let keychainVal = loadKey(for: provider, allowInteractiveUI: false) {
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
        let openCodeProviderName: String?
        switch provider {
        case .venice: openCodeProviderName = "venice"
        case .openrouter: openCodeProviderName = "openrouter"
        default: openCodeProviderName = nil
        }
        if let name = openCodeProviderName,
           let localKey = Self.loadOpenCodeProviderKey(providerName: name, environment: environment) {
            return ResolvedCredential(apiKey: localKey, source: "opencode-config")
        }
        if allowKeychain, allowInteractiveUI, let keychainVal = loadKey(for: provider, allowInteractiveUI: true) {
            return ResolvedCredential(apiKey: keychainVal, source: "keychain")
        }
        return ResolvedCredential(apiKey: nil, source: "missing")
    }

    public static func resolveOpenCodeSecretValue(
        _ raw: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("{file:") && trimmed.hasSuffix("}") {
            let start = trimmed.index(trimmed.startIndex, offsetBy: 6)
            let end = trimmed.index(before: trimmed.endIndex)
            let rawPath = String(trimmed[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawPath.isEmpty else { return nil }
            let expandedPath: String
            if rawPath.hasPrefix("~/") {
                expandedPath = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent(String(rawPath.dropFirst(2))).path
            } else {
                expandedPath = rawPath
            }
            let resolvedURL = URL(fileURLWithPath: expandedPath).resolvingSymlinksInPath()
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: resolvedURL.path),
                  let fileSize = attrs[.size] as? Int,
                  fileSize <= 8192,
                  let data = try? Data(contentsOf: resolvedURL),
                  let text = String(data: data, encoding: .utf8)?
                      .trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else {
                return nil
            }
            return text
        }
        if trimmed.hasPrefix("{env:") && trimmed.hasSuffix("}") {
            let start = trimmed.index(trimmed.startIndex, offsetBy: 5)
            let end = trimmed.index(before: trimmed.endIndex)
            let envName = String(trimmed[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !envName.isEmpty,
                  let envVal = environment[envName]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !envVal.isEmpty else {
                return nil
            }
            return envVal
        }
        return trimmed
    }

    private static func loadOpenCodeProviderKey(
        providerName: String,
        environment: [String: String]
    ) -> String? {
        let path = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/opencode/opencode.json")
        guard let data = try? Data(contentsOf: path),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let providers = json["provider"] as? [String: Any],
              let entry = providers[providerName] as? [String: Any],
              let options = entry["options"] as? [String: Any],
              let key = options["apiKey"] as? String else {
            return nil
        }
        return resolveOpenCodeSecretValue(key, environment: environment)
    }

    public func saveSecret(_ secret: String, account: String) throws {
        let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw KeychainError.emptyCredential }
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
            cacheLock.withLock { cachedSecrets[account] = trimmed }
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
        cacheLock.withLock { cachedSecrets[account] = trimmed }
    }

    public func loadSecret(account: String, allowInteractiveUI: Bool = true) -> String? {
        if let cached = cacheLock.withLock({ cachedSecrets[account] }) {
            return cached
        }
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        if !allowInteractiveUI {
            let ctx = LAContext()
            ctx.interactionNotAllowed = true
            query[kSecUseAuthenticationContext as String] = ctx
        }
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8)?
                  .trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        cacheLock.withLock { cachedSecrets[account] = value }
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
        _ = cacheLock.withLock { cachedSecrets.removeValue(forKey: account) }
    }

    public func resolveFishAudioAPIKey(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        allowKeychain: Bool = true,
        allowInteractiveUI: Bool = true
    ) -> ResolvedCredential {
        if allowKeychain, let keychainVal = loadSecret(account: "fish_audio", allowInteractiveUI: false) {
            return ResolvedCredential(apiKey: keychainVal, source: "keychain")
        }
        for envName in ["FISH_API_KEY", "FISH_AUDIO_API_KEY"] {
            if let envVal = environment[envName]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !envVal.isEmpty {
                return ResolvedCredential(apiKey: envVal, source: "env:\(envName)")
            }
        }
        if allowKeychain, allowInteractiveUI, let keychainVal = loadSecret(account: "fish_audio", allowInteractiveUI: true) {
            return ResolvedCredential(apiKey: keychainVal, source: "keychain")
        }
        return ResolvedCredential(apiKey: nil, source: "missing")
    }

    public func resolveGoogleDecisionKey(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        allowKeychain: Bool = true,
        allowInteractiveUI: Bool = true
    ) -> ResolvedCredential {
        resolveCredential(
            for: .gemini,
            environment: environment,
            allowKeychain: allowKeychain,
            allowInteractiveUI: allowInteractiveUI
        )
    }

    /// Bounded async credential resolution preventing ad-hoc builds from stalling on `securityd`.
    public func resolveCredentialBounded(
        for provider: ProviderKind,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        allowKeychain: Bool = true,
        timeoutSeconds: Double = 1.5
    ) async -> ResolvedCredential {
        if !allowKeychain {
            return resolveCredential(
                for: provider,
                environment: environment,
                allowKeychain: false,
                allowInteractiveUI: false
            )
        }
        return await Self.runBounded(
            timeoutSeconds: timeoutSeconds,
            operation: { [self] in
                self.resolveCredential(
                    for: provider,
                    environment: environment,
                    allowKeychain: true,
                    allowInteractiveUI: false
                )
            },
            fallback: { [self] in
                self.resolveCredential(
                    for: provider,
                    environment: environment,
                    allowKeychain: false,
                    allowInteractiveUI: false
                )
            }
        )
    }

    /// Bounded async Fish Audio API key lookup preventing stalls on `securityd`.
    public func resolveFishAudioAPIKeyBounded(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        allowKeychain: Bool = true,
        timeoutSeconds: Double = 1.5
    ) async -> ResolvedCredential {
        if !allowKeychain {
            return resolveFishAudioAPIKey(
                environment: environment,
                allowKeychain: false,
                allowInteractiveUI: false
            )
        }
        return await Self.runBounded(
            timeoutSeconds: timeoutSeconds,
            operation: { [self] in
                self.resolveFishAudioAPIKey(
                    environment: environment,
                    allowKeychain: true,
                    allowInteractiveUI: false
                )
            },
            fallback: { [self] in
                self.resolveFishAudioAPIKey(
                    environment: environment,
                    allowKeychain: false,
                    allowInteractiveUI: false
                )
            }
        )
    }

    static func runBounded(
        timeoutSeconds: Double,
        operation: @escaping @Sendable () -> ResolvedCredential,
        fallback: @escaping @Sendable () -> ResolvedCredential
    ) async -> ResolvedCredential {
        let clampedTimeout = max(0.05, timeoutSeconds)
        return await withCheckedContinuation { continuation in
            let finished = OSAllocatedUnfairLock(initialState: false)
            DispatchQueue.global(qos: .utility).async {
                let resolved = operation()
                let shouldResume = finished.withLock { done -> Bool in
                    guard !done else { return false }
                    done = true
                    return true
                }
                if shouldResume {
                    continuation.resume(returning: resolved)
                }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + clampedTimeout) {
                let shouldResume = finished.withLock { done -> Bool in
                    guard !done else { return false }
                    done = true
                    return true
                }
                if shouldResume {
                    let fb = fallback()
                    continuation.resume(
                        returning: fb.isPresent ? fb : ResolvedCredential(apiKey: nil, source: "keychain-timeout")
                    )
                }
            }
        }
    }
}
