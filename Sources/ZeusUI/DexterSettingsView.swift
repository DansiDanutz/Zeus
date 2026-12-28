import SwiftUI
import ZeusDesktop

/// Settings for a Dexter server that the person runs. Off until it is turned on here.
struct DexterSettingsView: View {
    @Binding var isOn: Bool
    @Binding var address: String
    let save: () -> Void
    @StateObject private var check = DexterCheck()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $isOn) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Find things on the screen with a Dexter server")
                        .font(.system(size: 12.5, weight: .medium))
                    Text("When nothing else finds something, Zeus sends the picture of the screen to this address, without private apps. Zeus still checks every click itself.")
                        .font(.system(size: 11))
                        .foregroundStyle(ZeusTheme.textSecondary)
                }
            }
            .onChange(of: isOn) { _, _ in save() }
            if isOn {
                HStack {
                    TextField("ws://127.0.0.1:8765/ws", text: $address)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Address of the Dexter server")
                        .onChange(of: address) { _, _ in check.forget(); save() }
                    Button("Test") { check.run(address) }.disabled(address.isEmpty || check.isRunning)
                }
                if !check.message.isEmpty {
                    Text(check.message).font(.system(size: 11)).foregroundStyle(ZeusTheme.textSecondary)
                }
            }
        }
    }
}

@MainActor
private final class DexterCheck: ObservableObject {
    @Published private(set) var message = ""
    @Published private(set) var isRunning = false
    private var run = 0

    func forget() { (message, isRunning, run) = ("", false, run + 1) }

    /// Only says hello; no picture is sent.
    func run(_ address: String) {
        forget()
        isRunning = true
        let current = run
        Task {
            let result = await DexterMotorClient.probe(rawURL: address)
            guard current == run else { return }
            isRunning = false
            message = switch result {
            case let .success(text): text
            case let .failure(error): error.localizedDescription
            }
        }
    }
}
