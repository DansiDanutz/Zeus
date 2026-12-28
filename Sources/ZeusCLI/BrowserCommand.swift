import Foundation
import ZeusDesktop

/// `zeus browser …`: sets up, checks and removes the connection to the browser extension.
enum BrowserCommand {
    static func run(args: [String], program: String, extensionFolder: String) async -> Int32 {
        let setup = BrowserSetup()
        switch args.first ?? "status" {
        case "install":
            let allSites = args.dropFirst().contains("--all-sites")
            let only = args.dropFirst().first { !$0.hasPrefix("--") }
            return install(setup, only: only, allSites: allSites, program: program, extensionFolder: extensionFolder)
        case "uninstall": return uninstall(setup)
        case "status": return await status(setup, extensionFolder: extensionFolder)
        case "tabs": return await tabs()
        default:
            fputs("Usage: zeus browser [status | install [browser name] [--all-sites] | tabs | uninstall]\n", stderr)
            return 2
        }
    }

    private static func install(_ setup: BrowserSetup, only name: String?, allSites: Bool, program: String, extensionFolder: String) -> Int32 {
        let browsers = setup.present().filter { name.map($0.name.lowercased().contains) ?? true }
        guard !browsers.isEmpty else {
            fputs("No supported browser was found. Supported: \(BrowserSetup.browsers.map(\.name).joined(separator: ", ")).\n", stderr)
            return 1
        }
        var code: Int32 = 0
        for browser in browsers {
            do {
                try setup.install(for: browser, program: program)
                print("\(browser.name): Zeus is set up.")
            } catch {
                fputs("\(browser.name): \(error.localizedDescription)\n", stderr)
                code = 1
            }
        }
        var folderToLoad = extensionFolder
        if allSites {
            do {
                folderToLoad = try BrowserSetup.prepareAllSitesExtensionCopy(from: URL(fileURLWithPath: extensionFolder)).path
                print("Prepared all-sites extension copy at \(folderToLoad)")
            } catch {
                fputs("Could not prepare all-sites extension copy: \(error.localizedDescription)\n", stderr)
                code = 1
            }
        }
        print("""

        Two steps are left, and only you can do them:
        1. In the browser, open the extensions page, switch on Developer mode, choose "Load unpacked" and select
           \(folderToLoad)
        2. \(allSites ? "Reload the extension to grant access on all websites (you can revoke it anytime in the popup)." : "On each site that Zeus may use, click the Zeus icon and then \"Allow Zeus on this site\" (or \"Allow Zeus on ALL websites\").")
        """)
        return code
    }

    private static func uninstall(_ setup: BrowserSetup) -> Int32 {
        var code: Int32 = 0
        for browser in BrowserSetup.browsers {
            do {
                if try setup.uninstall(for: browser) { print("\(browser.name): Zeus is no longer set up.") }
            } catch {
                fputs("\(browser.name): \(error.localizedDescription)\n", stderr)
                code = 1
            }
        }
        print("To remove the extension as well, click Remove on the browser's extensions page.")
        return code
    }

    private static func status(_ setup: BrowserSetup, extensionFolder: String) async -> Int32 {
        for browser in setup.present() {
            switch setup.state(for: browser) {
            case .notSetUp: print("\(browser.name): not set up. Run: zeus browser install")
            case let .setUp(program): print("\(browser.name): set up (\(program))")
            case let .programGone(program): print("\(browser.name): Zeus is no longer at \(program). Run: zeus browser install")
            case .unreadable: print("\(browser.name): the setup file belongs to something else")
            }
        }
        print("Safari: not supported yet. Zeus uses the screen there.")
        let link = BrowserLink(), connected = link.browsers()
        guard !connected.isEmpty else {
            print("Connected: none. The extension is not loaded, or the browser is closed. Its folder is \(extensionFolder)")
            return 1
        }
        for browser in connected {
            let answer = await link.ask(BrowserRequest(op: .status), browser: browser)
            let sites = answer.sites ?? []
            print("Connected: \(link.bundleID(of: browser)) (process \(browser)): "
                + (answer.ok ? sites.isEmpty ? "no site allowed yet" : "allowed on \(sites.joined(separator: ", "))" : answer.message ?? "no answer"))
        }
        return 0
    }

    private static func tabs() async -> Int32 {
        let link = BrowserLink()
        for browser in link.browsers() {
            for tab in await link.ask(BrowserRequest(op: .tabs), browser: browser).tabs ?? [] {
                print("\(link.bundleID(of: browser))\t\(tab.tab)\t\(tab.isFront ? "front" : tab.isActive ? "shown" : "behind")\t\(tab.title)\t\(tab.url)")
            }
        }
        return 0
    }
}
