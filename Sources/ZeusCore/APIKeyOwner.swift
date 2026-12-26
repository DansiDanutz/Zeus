import Foundation

/// Some companies start their API keys in a way of their own. That shows when a key is about to be saved for another service,
/// which would then be sent the key.
public enum APIKeyOwner {
    private static let prefixes: [(String, ProviderKind)] = [
        ("sk-ant-", .anthropic), ("sk-or-", .openrouter), ("sk-proj-", .openai), ("sk-svcacct-", .openai), ("AIza", .gemini),
    ]
    /// These pass requests on to other services, so they may be given any key.
    private static let acceptAnyKey: Set<ProviderKind> = [.custom, .freellmapi]

    /// What to tell the person when `key` clearly belongs to another service than `provider`, otherwise nil.
    public static func mismatch(key: String, provider: ProviderKind) -> String? {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !acceptAnyKey.contains(provider), let owner = prefixes.first(where: { key.hasPrefix($0.0) })?.1, owner != provider else { return nil }
        return "Not saved: this is a key from \(owner.displayName), not \(provider.displayName). Choose \(owner.displayName) first, then save it."
    }
}
