import SwiftUI
import ZeusBrain
import ZeusCore

/// Keeps track of the connected AI services. Switching never signs out of the others.
@MainActor
public final class ModelSwitcher: ObservableObject {
    @Published public private(set) var connections: [ModelConnection] = []
    @Published public private(set) var isChecking = false
    @Published public private(set) var signingIn: ProviderKind?
    @Published public var message: String?

    /// Owns this object. Whatever takes time keeps it alive.
    private unowned let controller: AppController
    private let finder: ModelConnectionFinder
    private var signInTask: Task<Void, Never>?
    private var checkAgain = false

    init(controller: AppController, finder: ModelConnectionFinder = ModelConnectionFinder()) {
        self.controller = controller
        self.finder = finder
    }

    public var current: (provider: ProviderKind, model: String) { (controller.config.provider, controller.config.model) }

    /// The services that can be chosen now, with the models that can see the screen.
    public var choices: [ModelConnection] {
        connections.filter(\.isUsable).map { connection in
            let visible = connection.models.filter { $0.supportsVision || controller.config.showNonVisionModels }
            return ModelConnection(provider: connection.provider, state: connection.state, models: visible)
        }.filter { !$0.models.isEmpty }
    }

    public func models(matching text: String) -> [ModelDescriptor] {
        let words = text.lowercased().split(separator: " ")
        guard !words.isEmpty else { return [] }
        return choices.flatMap(\.models).filter { model in
            let name = "\(model.id) \(model.displayName) \(model.provider.shortName)".lowercased()
            return words.allSatisfy { name.contains($0) }
        }
    }

    public func name(of model: String, from provider: ProviderKind) -> String {
        connections.first { $0.provider == provider }?.models.first { $0.id == model }?.displayName
            ?? ModelCatalog.models(for: provider, includeNonVision: true).first { $0.id == model }?.displayName ?? model
    }

    public func use(_ model: ModelDescriptor) { use(model.provider, model: model.id) }

    public func use(_ provider: ProviderKind, model: String? = nil) {
        controller.config = controller.config.using(provider, model: model ?? preferredModel(of: provider))
        controller.saveConfig()
        message = controller.isRunning ? "\(name(of: controller.config.model, from: provider)) starts with your next task." : nil
        Task { [controller] in await controller.refreshReadiness() }
        objectWillChange.send()
    }

    /// The one used last, otherwise the usual one if this account has it, otherwise the first that sees the screen.
    private func preferredModel(of provider: ProviderKind) -> String? {
        let connection = connections.first { $0.provider == provider }, models = connection?.models ?? []
        // Without a list from the service itself, nothing says that the last one is gone.
        if connection?.state != .connected, let last = controller.config.rememberedModels[provider.rawValue], !last.isEmpty { return last }
        let usable = models.filter(\.supportsVision)
        let wanted = [controller.config.rememberedModels[provider.rawValue], provider.defaultModel].compactMap { $0 }
        return wanted.first { id in models.contains { $0.id == id } } ?? (usable.first ?? models.first)?.id
    }

    public func check() async {
        // A second request while checking, for instance after a sign-in, must not be lost.
        guard !isChecking else { checkAgain = true; return }
        let controller = controller // Stays alive while the services answer.
        isChecking = true
        defer { isChecking = false }
        repeat {
            checkAgain = false
            let finder = finder, store = controller.keychainStore, config = controller.config
            await withTaskGroup(of: ModelConnection.self) { group in
                for provider in ModelConnectionFinder.providers {
                    group.addTask {
                        let key = provider.requiresAPIKey || provider == .freellmapi ? await store.resolveCredentialBounded(for: provider).apiKey : nil
                        return await finder.connection(to: provider, key: key, baseURL: config.baseURL(enteredFor: provider))
                    }
                }
                for await connection in group { put(connection) }
            }
        } while checkAgain
    }

    private func put(_ connection: ModelConnection) {
        let others = connections.filter { $0.provider != connection.provider }
        connections = ModelConnectionFinder.providers.compactMap { provider in
            provider == connection.provider ? connection : others.first { $0.provider == provider }
        }
    }

    public func signIn(to provider: ProviderKind) {
        guard signingIn == nil else { return }
        signingIn = provider
        message = "Sign in to \(provider.shortName) in the browser window that opens."
        signInTask = Task { [controller] in
            defer { withExtendedLifetime(controller) {} }
            await CLISignIn.run(for: provider)
            signingIn = nil
            guard !Task.isCancelled else { message = nil; return }
            await check()
            message = connections.first { $0.provider == provider }?.state == .connected
                ? "\(provider.shortName) is connected." : "\(provider.shortName) is not signed in yet. You can try again."
        }
    }

    public func cancelSignIn() { signInTask?.cancel() }

    /// Returns true when the key was saved. The key itself never appears in a message.
    public func save(key: String, for provider: ProviderKind) -> Bool {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { message = "Paste the key first."; return false }
        if let mismatch = APIKeyOwner.mismatch(key: key, provider: provider) { message = mismatch; return false }
        do { try controller.keychainStore.saveKey(key, for: provider) } catch { message = error.localizedDescription; return false }
        message = "The key is saved in your Mac's Keychain."
        Task { [controller] in await controller.modelSwitcher.check() }
        return true
    }

    public func removeKey(for provider: ProviderKind) {
        do { try controller.keychainStore.deleteKey(for: provider) } catch { message = error.localizedDescription; return }
        message = "The \(provider.shortName) key is removed from this Mac."
        Task { [controller] in await controller.modelSwitcher.check() }
    }
}

/// The list of connected models, for the command bar, the menu bar and the settings.
public struct ModelMenuItems: View {
    @ObservedObject var switcher: ModelSwitcher
    /// Longer lists can be searched in the settings.
    private static let limit = 40
    /// Opens the settings. Nil in the settings themselves.
    let onManage: (() -> Void)?

    public init(switcher: ModelSwitcher, onManage: (() -> Void)?) {
        self.switcher = switcher
        self.onManage = onManage
    }

    public var body: some View {
        let current = switcher.current
        ForEach(switcher.choices) { connection in
            Menu(connection.provider == current.provider ? "✓ \(connection.provider.shortName)" : connection.provider.shortName) {
                ForEach(connection.models.prefix(Self.limit)) { model in
                    Button {
                        switcher.use(model)
                    } label: {
                        if model.id == current.model, model.provider == current.provider { Label(model.displayName, systemImage: "checkmark") } else { Text(model.displayName) }
                    }
                }
                if connection.models.count > Self.limit {
                    if let onManage { Button("Search all \(connection.models.count) models…", action: onManage) } else { Text("Find the others with the search field") }
                }
            }
        }
        if switcher.choices.isEmpty { Text(switcher.isChecking ? "Looking for models…" : "No AI service is connected yet") }
        if let onManage {
            Divider()
            Button("Connect or manage models…", action: onManage)
        }
    }
}
