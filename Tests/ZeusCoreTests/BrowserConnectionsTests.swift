import Foundation
import Testing
@testable import ZeusDesktop
@testable import ZeusUI

/// What Settings says about the browsers.
@MainActor
struct BrowserConnectionsTests {
    private struct Sites: BrowserLinking {
        let sites: [String]?
        func browsers() -> [Int32] { sites == nil ? [] : [1] }
        func ask(_ request: BrowserRequest, browser: Int32) async -> BrowserAnswer {
            var answer = BrowserAnswer(ok: true)
            answer.sites = sites
            return answer
        }
        func bundleID(of browser: Int32) -> String { "com.google.Chrome" }
    }

    private func place() throws -> (support: URL, app: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-connections-\(UUID().uuidString)")
        let helpers = root.appendingPathComponent("Zeus.app/Contents/Helpers")
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Google/Chrome"), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: helpers.appendingPathComponent("zeus").path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        return (root, root.appendingPathComponent("Zeus.app"))
    }

    @Test func `a browser is set up, counted and removed from Settings`() async throws {
        let (support, app) = try place()
        defer { try? FileManager.default.removeItem(at: support) }
        let setup = BrowserSetup(support: support)
        let state = BrowserConnectionsState(setup: setup, link: NoBrowserLink(), app: app)

        await state.refresh()
        #expect(state.rows.map(\.name) == ["Google Chrome"])
        #expect(state.rows.first?.status == "Not set up")

        await state.change(try #require(state.rows.first))
        #expect(state.failure == nil)
        #expect(state.rows.first?.status == "Set up. Add the extension and restart the browser.")
        #expect(setup.state(for: BrowserSetup.browsers[0]) == .setUp(program: state.program))

        await state.change(try #require(state.rows.first))
        #expect(state.rows.first?.isSetUp == false)
        #expect(setup.state(for: BrowserSetup.browsers[0]) == .notSetUp)
    }

    @Test(arguments: [([], "Connected. No site is allowed yet."), (["a"], "Connected. 1 site allowed."), (["a", "b"], "Connected. 2 sites allowed.")])
    func `allowed sites are counted`(sites: [String], expected: String) async throws {
        let (support, app) = try place()
        defer { try? FileManager.default.removeItem(at: support) }
        let setup = BrowserSetup(support: support)
        try setup.install(for: BrowserSetup.browsers[0], program: app.appendingPathComponent("Contents/Helpers/zeus").path)
        let state = BrowserConnectionsState(setup: setup, link: Sites(sites: sites), app: app)
        await state.refresh()
        #expect(state.rows.first?.status == expected)
    }

    @Test func `a missing program is reported and nothing is written`() async throws {
        let (support, _) = try place()
        defer { try? FileManager.default.removeItem(at: support) }
        let state = BrowserConnectionsState(setup: BrowserSetup(support: support), link: NoBrowserLink(), app: support.appendingPathComponent("Gone.app"))
        await state.refresh()
        await state.change(try #require(state.rows.first))
        #expect(state.failure?.contains("not found") == true)
        #expect(state.rows.first?.isSetUp == false)
    }
}
