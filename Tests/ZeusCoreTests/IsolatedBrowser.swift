import Foundation
@testable import ZeusDesktop

/// A browser of its own, without a window and with an empty profile. The person's browsers are not touched.
final class IsolatedBrowser {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let zeus = root.appendingPathComponent(".build/debug/zeus")

    /// The test build of Chromium that Playwright keeps on this Mac.
    static let program: URL? = {
        if let path = ProcessInfo.processInfo.environment["ZEUS_TEST_CHROMIUM"] { return URL(fileURLWithPath: path) }
        let cache = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/ms-playwright")
        let builds = ((try? FileManager.default.contentsOfDirectory(atPath: cache.path)) ?? []).filter { $0.hasPrefix("chromium-") }.sorted()
        return builds.reversed().map { cache.appendingPathComponent("\($0)/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }()

    static var isAvailable: Bool { program != nil && FileManager.default.isExecutableFile(atPath: zeus.path) }

    let folder: URL
    let link: BrowserLink
    private(set) var process = Process()
    var id: Int32 { process.processIdentifier }

    enum Failure: Error { case noConnection(String), noTab(String), noAnswer(BrowserAnswer) }

    init(_ address: String, link timeout: Duration = .seconds(12)) async throws {
        // Short, as the path of a socket may only have 103 characters.
        folder = URL(fileURLWithPath: "/tmp/zeus-browser-\(UUID().uuidString.prefix(8))")
        let manager = FileManager.default, profile = folder.appendingPathComponent("profile"), addOn = folder.appendingPathComponent("extension")
        try manager.createDirectory(at: profile, withIntermediateDirectories: true)
        try manager.copyItem(at: Self.root.appendingPathComponent("packaging/browser-extension"), to: addOn)
        // Nobody can click "Allow" here, so this copy may use the test pages from the start. The real one asks for each site.
        let manifest = addOn.appendingPathComponent("manifest.json")
        var fields = try JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any] ?? [:]
        fields["host_permissions"] = ["http://127.0.0.1/*"]
        try JSONSerialization.data(withJSONObject: fields).write(to: manifest)
        try BrowserSetup.install(in: profile, program: Self.zeus.path)
        let sockets = folder.appendingPathComponent("s")
        link = BrowserLink(folder: sockets, timeout: timeout)
        process.executableURL = Self.program
        process.arguments = ["--headless=new", "--user-data-dir=\(profile.path)", "--load-extension=\(addOn.path)", "--disable-extensions-except=\(addOn.path)", "--no-first-run",
                             "--no-default-browser-check", "--use-mock-keychain", "--password-store=basic", "--disable-background-networking", "--mute-audio", address]
        process.environment = ProcessInfo.processInfo.environment.merging(["ZEUS_BROWSER_SOCKETS": sockets.path]) { $1 }
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        for _ in 0..<150 {
            if link.browsers().contains(id) { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        close()
        throw Failure.noConnection(folder.path)
    }

    /// `waitUntilExit` can miss the end of a process and then waits for ever.
    func quit() {
        let id = process.processIdentifier
        process.terminate()
        for _ in 0..<100 where kill(id, 0) == 0 && process.isRunning { usleep(50_000) }
        if process.isRunning { kill(id, SIGKILL) }
    }

    func close() {
        quit()
        try? FileManager.default.removeItem(at: folder)
    }

    func ask(_ request: BrowserRequest) async -> BrowserAnswer { await link.ask(request, browser: id) }

    func tab(_ part: String) async throws -> BrowserTab {
        for _ in 0..<50 {
            if let tab = await ask(BrowserRequest(op: .tabs)).tabs?.first(where: { $0.url.hasSuffix(part) }) { return tab }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw Failure.noTab(part)
    }

    func read(_ tab: Int) async throws -> PageDocument {
        let answer = await ask(BrowserRequest(op: .read, tab: tab))
        guard let document = answer.documents?.first else { throw Failure.noAnswer(answer) }
        return document
    }

    func act(_ op: BrowserRequest.Operation, _ label: String, _ value: String? = nil, on document: PageDocument, tab: Int) async throws -> BrowserAnswer {
        guard let control = document.controls.first(where: { $0.label == label }) else { throw Failure.noTab("\(label) in \(document.controls.map(\.label))") }
        return await ask(BrowserRequest(op: op, tab: tab, frame: document.frame, document: document.document, element: control.element, signature: control.signature, value: value))
    }
}
