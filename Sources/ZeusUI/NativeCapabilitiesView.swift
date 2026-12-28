import SwiftUI
import ZeusDesktop

/// What Zeus does directly through macOS, and what it leaves alone.
@MainActor
final class NativeCapabilitiesState: ObservableObject {
    @Published private(set) var rows: [NativeStatus]
    private let desk: NativeDesk

    init(desk: NativeDesk = .standard) {
        self.desk = desk
        rows = desk.status()
    }

    func refresh() { rows = desk.status() }
}

struct NativeCapabilitiesView: View {
    @StateObject private var state = NativeCapabilitiesState()

    var body: some View {
        SettingsCard(title: "Without opening a window", subtitle: "Zeus does these directly, checks the result, and leaves your mouse and keyboard to you.") {
            ForEach(state.rows) { row in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(row.name).font(.system(size: 12.5, weight: .medium)).foregroundStyle(ZeusTheme.textPrimary)
                        Spacer()
                        Text(row.state).font(.system(size: 11)).foregroundStyle(row.isReady ? ZeusTheme.textSecondary : ZeusTheme.warning)
                            .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                    }
                    Text(row.support).font(.system(size: 11)).foregroundStyle(ZeusTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            Button("Check again") { state.refresh() }.controlSize(.small)
        }
    }
}
