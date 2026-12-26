import Combine
import SwiftUI
import ZeusDesktop

@MainActor
final class LoginItemState: ObservableObject {
    @Published private(set) var isOn = LoginItem.isOn
    @Published private(set) var problem: String?

    func refresh() { isOn = LoginItem.isOn }

    func change(to on: Bool) {
        do {
            try LoginItem.set(on)
            problem = on && LoginItem.needsApproval ? "Allow Zeus under Login Items in System Settings." : nil
        } catch {
            problem = "This could not be changed: \(error.localizedDescription)"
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
            if let problem = state.problem {
                Text(problem).font(.system(size: 11)).foregroundStyle(ZeusTheme.textSecondary)
                Button("Open Login Items") { LoginItem.openSystemSettings() }.controlSize(.small)
            }
        }
        .onAppear { state.refresh() }
    }
}
