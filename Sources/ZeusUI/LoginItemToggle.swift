import AppKit
import Combine
import SwiftUI
import ZeusDesktop

/// What macOS says about opening Zeus at login. macOS keeps the choice, and the person can change it in System Settings.
@MainActor
final class LoginItemState: ObservableObject {
    @Published private(set) var status: LoginItem.Status
    @Published private(set) var failure: String?
    private let read: () -> LoginItem.Status
    private let write: (Bool) throws -> Void

    init(read: @escaping () -> LoginItem.Status = { LoginItem.status }, write: @escaping (Bool) throws -> Void = LoginItem.set) {
        self.read = read
        self.write = write
        status = read()
    }

    /// Also on while macOS waits for approval, so that the request can be withdrawn here.
    var isOn: Bool { status != .off }

    var hint: String? { failure ?? (status == .needsApproval ? "Allow Zeus under Login Items in System Settings." : nil) }

    func refresh() { status = read() }

    func change(to on: Bool) {
        do {
            try write(on)
            failure = nil
        } catch {
            failure = "This could not be changed: \(error.localizedDescription)"
        }
        refresh()
    }
}

struct LoginItemToggle: View {
    @StateObject private var state = LoginItemState()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Open Zeus at Login", isOn: Binding(get: { state.isOn }, set: { state.change(to: $0) }))
                .font(.system(size: 12.5, weight: .medium))
            if let hint = state.hint {
                Text(hint).font(.system(size: 11)).foregroundStyle(ZeusTheme.textSecondary)
                Button("Open Login Items") { LoginItem.openSystemSettings() }.controlSize(.small)
            }
        }
        .onAppear { state.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in state.refresh() }
    }
}
