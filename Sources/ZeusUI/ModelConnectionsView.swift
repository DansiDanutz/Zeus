import AppKit
import SwiftUI
import ZeusBrain
import ZeusCore

/// Settings: which AI works for Zeus, and which services are connected.
struct ModelConnectionsView: View {
    @ObservedObject var switcher: ModelSwitcher
    @ObservedObject var controller: AppController
    @ObservedObject var uiState: SettingsUIState

    var body: some View {
        SettingsCard(title: "Zeus is using", subtitle: "Switch whenever you want. The other services stay connected.") {
            HStack(spacing: 12) {
                Image(systemName: "cpu").font(.system(size: 20)).foregroundStyle(ZeusTheme.electricGold).frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(switcher.name(of: controller.config.model, from: controller.config.provider))
                        .font(.system(size: 15, weight: .bold)).foregroundStyle(ZeusTheme.textPrimary).lineLimit(1)
                    Text(controller.config.provider.shortName).font(.system(size: 11.5)).foregroundStyle(ZeusTheme.textSecondary)
                }
                Spacer()
                Button(controller.isPinging ? "Testing…" : "Test") { Task { await controller.testProviderPing() } }.disabled(controller.isPinging)
                Menu("Switch model") { ModelMenuItems(switcher: switcher, onManage: nil) }.fixedSize()
            }
            if let result = controller.lastPingMessage {
                note(result, color: result.hasPrefix("Error:") ? ZeusTheme.warning : ZeusTheme.guide)
            }
            search
            note(controller.config.provider.privacyDisclosure(baseURL: controller.config.resolvedBaseURL()), color: ZeusTheme.textSecondary)
        }

        SettingsCard(title: "Services", subtitle: "Zeus finds these by itself. Sign in or add a key once, and it stays connected.") {
            HStack {
                if let message = switcher.message { note(message, color: ZeusTheme.electricGold) }
                Spacer()
                if switcher.isChecking { ProgressView().controlSize(.small) }
                Button("Look again") { Task { await switcher.check() } }.controlSize(.small).disabled(switcher.isChecking)
            }
            ForEach(sorted) { connection in
                row(connection)
                if connection.id != sorted.last?.id { Divider().overlay(ZeusTheme.obsidianBorder) }
            }
        }
        .task { await switcher.check() }
    }

    private var sorted: [ModelConnection] {
        let all = ModelConnectionFinder.providers.compactMap { provider in switcher.connections.first { $0.provider == provider } }
        return all.filter { $0.state == .connected } + all.filter { $0.state != .connected }
    }

    @ViewBuilder private var search: some View {
        TextField("Find a model, for example “gemini flash”", text: $uiState.modelSearch).textFieldStyle(.roundedBorder)
        let found = switcher.models(matching: uiState.modelSearch)
        if !uiState.modelSearch.trimmingCharacters(in: .whitespaces).isEmpty {
            if found.isEmpty { note("No connected service has a model with this name.", color: ZeusTheme.textSecondary) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(found.enumerated()), id: \.offset) { _, model in
                        Button {
                            switcher.use(model)
                            uiState.modelSearch = ""
                        } label: {
                            HStack {
                                Text(model.displayName).foregroundStyle(ZeusTheme.textPrimary)
                                Spacer()
                                Text(model.provider.shortName).foregroundStyle(ZeusTheme.textSecondary)
                            }
                            .font(.system(size: 12)).padding(.vertical, 5).padding(.horizontal, 8).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(height: min(220, CGFloat(found.count) * 27))
        }
    }

    private func row(_ connection: ModelConnection) -> some View {
        let provider = connection.provider, isCurrent = provider == controller.config.provider
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Circle().fill(color(connection.state)).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text(provider.shortName).font(.system(size: 13, weight: .semibold)).foregroundStyle(ZeusTheme.textPrimary)
                    Text(status(connection)).font(.system(size: 11)).foregroundStyle(ZeusTheme.textSecondary)
                }
                Spacer()
                actions(connection, isCurrent: isCurrent)
            }
            if uiState.editingKeyFor == provider { keyEditor(provider) }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func actions(_ connection: ModelConnection, isCurrent: Bool) -> some View {
        let provider = connection.provider
        if switcher.signingIn == provider {
            ProgressView().controlSize(.small)
            Button("Cancel") { switcher.cancelSignIn() }.controlSize(.small)
        } else if connection.isUsable {
            if isCurrent {
                Text("In use").font(.system(size: 11, weight: .bold)).foregroundStyle(ZeusTheme.electricGold)
            } else {
                Button("Use") { switcher.use(provider) }.controlSize(.small)
            }
            if provider.requiresAPIKey { Button("Key…") { toggleEditor(provider) }.controlSize(.small) }
        } else {
            switch connection.state {
            case .needsSignIn:
                Button("Sign in") { switcher.signIn(to: provider) }.buttonStyle(.borderedProminent).tint(ZeusTheme.electricGold)
                    .foregroundStyle(ZeusTheme.obsidianNight).controlSize(.small).disabled(switcher.signingIn != nil)
            case .needsKey, .keyRefused:
                Button(connection.state == .needsKey ? "Add key" : "Replace key") { toggleEditor(provider) }.controlSize(.small)
            default:
                if let page = provider.setupPage { Button("Get \(provider.shortName)") { NSWorkspace.shared.open(page) }.controlSize(.small) }
            }
        }
    }

    private func toggleEditor(_ provider: ProviderKind) {
        uiState.editingKeyFor = uiState.editingKeyFor == provider ? nil : provider
        uiState.newKey = ""
        uiState.newAddress = controller.config.baseURL(enteredFor: provider) ?? ""
    }

    private func keyEditor(_ provider: ProviderKind) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if provider == .custom {
                TextField("Address, for example \(provider.defaultBaseURL)", text: $uiState.newAddress).textFieldStyle(.roundedBorder)
            }
            HStack(spacing: 8) {
                SecureField("Paste your \(provider.shortName) key", text: $uiState.newKey).textFieldStyle(.roundedBorder)
                Button("Save") {
                    if provider == .custom { controller.setBaseURL(uiState.newAddress, for: provider) }
                    if provider == .custom, uiState.newKey.isEmpty, switcher.connections.first(where: { $0.provider == provider })?.state != .needsKey {
                        // Only the address changed.
                        uiState.editingKeyFor = nil
                        Task { await switcher.check() }
                    } else if switcher.save(key: uiState.newKey, for: provider) {
                        uiState.editingKeyFor = nil
                    }
                    uiState.newKey = ""
                }
                Button("Remove") {
                    switcher.removeKey(for: provider)
                    uiState.editingKeyFor = nil
                    uiState.newKey = ""
                }
            }
            HStack {
                Text("Kept in your Mac's Keychain and only sent to \(provider.shortName).").font(.system(size: 11)).foregroundStyle(ZeusTheme.textSecondary)
                if let page = provider.setupPage { Button("Get a key…") { NSWorkspace.shared.open(page) }.buttonStyle(.link).font(.system(size: 11)) }
            }
        }
        .controlSize(.small)
        .padding(.leading, 18)
    }

    private func note(_ text: String, color: Color) -> some View {
        Text(text).font(.system(size: 11.5)).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }

    private func color(_ state: ModelConnection.State) -> Color {
        switch state {
        case .connected: ZeusTheme.guide
        case .keyRefused, .noAnswer, .unconfirmed: ZeusTheme.dryRun
        default: ZeusTheme.textMuted
        }
    }

    private func status(_ connection: ModelConnection) -> String {
        let count = connection.models.filter { $0.supportsVision || controller.config.showNonVisionModels }.count
        return switch connection.state {
        case .connected: count == 0 ? "Connected, but none of its models can see the screen" : "Connected · \(count) model\(count == 1 ? "" : "s")"
        case .needsSignIn: "Not signed in"
        case .needsKey: "Needs a key"
        case .keyRefused: "The key was refused"
        case .notRunning: "Not running on this Mac"
        case .notInstalled: "Not installed on this Mac"
        case .noAnswer: "No answer just now"
        case .unconfirmed: "Answered, but did not list its models. Check the address, or try it"
        }
    }
}

struct SettingsCard<Content: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(ZeusTheme.textPrimary)
                Text(subtitle).font(.system(size: 11.5)).foregroundStyle(ZeusTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(ZeusTheme.cardGlassFill))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(ZeusTheme.obsidianBorder, lineWidth: 1))
    }
}
