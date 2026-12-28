import AppKit
import SwiftUI
import ZeusDesktop

/// Which browsers let Zeus work inside their pages.
@MainActor
final class BrowserConnectionsState: ObservableObject {
    struct Row: Identifiable, Equatable {
        let id: String
        let name: String
        let status: String
        let isSetUp: Bool
    }

    @Published private(set) var rows: [Row] = []
    @Published private(set) var failure: String?
    private let setup: BrowserSetup
    private let link: any BrowserLinking
    let program: String
    let extensionFolder: URL

    init(setup: BrowserSetup = BrowserSetup(), link: any BrowserLinking = BrowserLink(), app: URL = Bundle.main.bundleURL) {
        (self.setup, self.link) = (setup, link)
        program = app.appendingPathComponent("Contents/Helpers/zeus").path
        extensionFolder = app.appendingPathComponent("Contents/Resources/browser-extension")
    }

    func refresh() async {
        var sites: [String: [String]] = [:]
        for browser in link.browsers() {
            sites[link.bundleID(of: browser).lowercased(), default: []] += await link.ask(BrowserRequest(op: .status), browser: browser).sites ?? []
        }
        rows = setup.present().map { browser in
            let state = setup.state(for: browser), allowed = sites[browser.bundleID.lowercased()]
            let status = switch state {
            case .notSetUp: "Not set up"
            case .unreadable: "Another program uses this connection"
            case .programGone: "Zeus was moved. Set it up again."
            case .setUp: allowed.map { $0.isEmpty ? "Connected. No site is allowed yet." : "Connected. \($0.count) site\($0.count == 1 ? "" : "s") allowed." }
                ?? "Set up. Add the extension and restart the browser."
            }
            var isSetUp = false
            if case .setUp = state { isSetUp = true }
            return Row(id: browser.bundleID, name: browser.name, status: status, isSetUp: isSetUp)
        }
    }

    func change(_ row: Row) async {
        guard let browser = BrowserSetup.browsers.first(where: { $0.bundleID == row.id }) else { return }
        do {
            if row.isSetUp { try setup.uninstall(for: browser) } else { try setup.install(for: browser, program: program) }
            failure = nil
        } catch { failure = error.localizedDescription }
        await refresh()
    }
}

struct BrowserConnectionsView: View {
    @StateObject private var state = BrowserConnectionsState()

    var body: some View {
        SettingsCard(title: "Web pages", subtitle: "Zeus can fill in and press things inside a page while you work in another window. You allow each site yourself.") {
            if state.rows.isEmpty { note("No supported browser was found. In Safari, Zeus uses the screen.") }
            ForEach(state.rows) { row in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.name).font(.system(size: 12.5, weight: .medium)).foregroundStyle(ZeusTheme.textPrimary)
                        note(row.status)
                    }
                    Spacer()
                    Button(row.isSetUp ? "Remove" : "Set up") { Task { await state.change(row) } }
                        .controlSize(.small).accessibilityLabel("\(row.isSetUp ? "Remove" : "Set up") \(row.name)")
                }
            }
            if let failure = state.failure { Text(failure).font(.system(size: 11)).foregroundStyle(ZeusTheme.warning) }
            if state.rows.contains(where: \.isSetUp) {
                note("Then open the browser's extensions page, switch on Developer mode and drag the extension folder onto it. On each site, click the Zeus icon and “Allow Zeus on this site”.")
                HStack {
                    Button("Show the extension folder") { NSWorkspace.shared.activateFileViewerSelecting([state.extensionFolder]) }.controlSize(.small)
                    Button("Check again") { Task { await state.refresh() } }.controlSize(.small)
                }
            }
        }
        .task { await state.refresh() }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(ZeusTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
    }
}
