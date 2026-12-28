import Foundation

/// Slot validation shared by `PageCommand`, CLI, and Keychain vault storage.
/// Only slot names pass through the planner — secret values stay strictly local.
public enum BlindVaultSlot {
    public static func isValid(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.wholeMatch(of: #/[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}/#) != nil
    }
}

public protocol BlindVaultReading: Sendable {
    func value(forSlot slot: String) -> String?
    func availableSlots() -> [String]
}

/// Keychain-backed blind vault. Slot *names* are indexed in a 0600 JSON file so listing
/// never triggers Keychain prompts; secret *values* live only in macOS Keychain.
public final class KeychainBlindVault: BlindVaultReading, @unchecked Sendable {
    public static let defaultService = "dev.danslab.zeus.vault"

    private let keychain: KeychainStore
    private let indexURL: URL
    private let lock = NSLock()

    public init(service: String = KeychainBlindVault.defaultService, indexURL: URL? = nil) {
        self.keychain = KeychainStore(service: service)
        if let indexURL {
            self.indexURL = indexURL
        } else {
            let support = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/Zeus", isDirectory: true)
            self.indexURL = support.appendingPathComponent("vault-slots.json")
        }
    }

    public func value(forSlot slot: String) -> String? {
        guard BlindVaultSlot.isValid(slot) else { return nil }
        return keychain.loadSecret(account: slot, allowInteractiveUI: false)
    }

    public func availableSlots() -> [String] {
        lock.withLock {
            readIndex().sorted()
        }
    }

    public func set(slot: String, value: String) throws {
        guard BlindVaultSlot.isValid(slot) else {
            throw KeychainError.emptyCredential
        }
        try keychain.saveSecret(value, account: slot)
        try lock.withLock {
            var slots = readIndex()
            slots.insert(slot)
            try writeIndex(slots)
        }
    }

    public func delete(slot: String) throws {
        guard BlindVaultSlot.isValid(slot) else { return }
        try keychain.deleteSecret(account: slot)
        try lock.withLock {
            var slots = readIndex()
            slots.remove(slot)
            try writeIndex(slots)
        }
    }

    private func readIndex() -> Set<String> {
        guard let data = try? Data(contentsOf: indexURL),
              let names = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return Set(names.filter(BlindVaultSlot.isValid))
    }

    private func writeIndex(_ slots: Set<String>) throws {
        let dir = indexURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(slots.sorted())
        try data.write(to: indexURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: indexURL.path)
    }
}

/// Deterministic in-memory vault for tests.
public final class InMemoryBlindVault: BlindVaultReading, @unchecked Sendable {
    private let lock = NSLock()
    private var secrets: [String: String]

    public init(_ secrets: [String: String] = [:]) {
        self.secrets = secrets.filter { BlindVaultSlot.isValid($0.key) && !$0.value.isEmpty }
    }

    public func value(forSlot slot: String) -> String? {
        guard BlindVaultSlot.isValid(slot) else { return nil }
        return lock.withLock { secrets[slot] }
    }

    public func availableSlots() -> [String] {
        lock.withLock { secrets.keys.sorted() }
    }
}
