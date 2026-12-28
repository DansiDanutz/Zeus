import AppKit
import Foundation

/// Zeus's side of the connection to the browsers that have the extension.
public protocol BrowserLinking: Sendable {
    /// The browsers that are connected, by the process that owns their windows.
    func browsers() -> [Int32]
    func ask(_ request: BrowserRequest, browser: Int32) async -> BrowserAnswer
    func bundleID(of browser: Int32) -> String
}

extension BrowserLinking {
    public func bundleID(of browser: Int32) -> String { NSRunningApplication(processIdentifier: browser)?.bundleIdentifier ?? "" }
}

public struct BrowserLink: BrowserLinking {
    private let folder: URL
    /// The extension gives up on a page earlier, so that this only ends a connection that is broken.
    private let timeout: Duration

    public init(folder: URL? = nil, timeout: Duration = .seconds(12)) {
        self.folder = folder ?? BrowserSocket.defaultFolder
        self.timeout = timeout
    }

    public func browsers() -> [Int32] { Set(sockets().map(\.browser)).sorted() }

    private func sockets() -> [(browser: Int32, path: String)] {
        guard BrowserSocket.isPrivate(folder), let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [] }
        return names.sorted().compactMap { name in
            guard let processes = BrowserSocket.processes(in: name) else { return nil }
            let path = folder.appendingPathComponent(name).path
            // Left behind by a host that was ended by force.
            guard kill(processes.host, 0) == 0 else { unlink(path); return nil }
            return (processes.browser, path)
        }
    }

    public func ask(_ request: BrowserRequest, browser: Int32) async -> BrowserAnswer {
        let paths = sockets().filter { $0.browser == browser }.map(\.path)
        guard let first = paths.first else { return BrowserAnswer(ok: false, code: "not_connected", message: "The browser extension is not connected.") }
        guard paths.count > 1 else { return await ask(request, path: first) }
        // Several profiles of one browser: numbers of tabs are unique across them, and each profile knows only its own.
        var last = BrowserAnswer(ok: false, code: "tab_gone", message: "The tab was closed.")
        var tabs: [BrowserTab] = [], sites: Set<String> = [], isAnswered = false
        for path in paths {
            let answer = await ask(request, path: path)
            switch request.op {
            case .tabs, .status:
                guard answer.ok else { continue }
                isAnswered = true
                tabs += answer.tabs ?? []
                sites.formUnion(answer.sites ?? [])
            default:
                // Only a profile that does not have the tab leaves it to the next one.
                guard answer.code == "tab_gone" else { return answer }
                last = answer
            }
        }
        guard isAnswered else { return last }
        var all = BrowserAnswer(ok: true)
        (all.tabs, all.sites) = (request.op == .tabs ? tabs : nil, request.op == .status ? sites.sorted() : nil)
        return all
    }

    private func ask(_ request: BrowserRequest, path: String) async -> BrowserAnswer {
        let exchange = Exchange(request: request, path: path, timeout: timeout)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // Blocking reads do not belong on the threads that Swift shares.
                Thread.detachNewThread { continuation.resume(returning: exchange.run()) }
            }
        } onCancel: { exchange.cancel() }
    }
}

/// One question and its answer. Never repeated: a second attempt could do the same thing twice.
private final class Exchange: @unchecked Sendable {
    private let request: BrowserRequest
    private let path: String
    private let timeout: Duration
    private let lock = NSLock()
    private var isCancelled = false
    private var isSent = false
    private var handle: Int32?

    init(request: BrowserRequest, path: String, timeout: Duration) { (self.request, self.path, self.timeout) = (request, path, timeout) }

    private func lost(_ code: String, _ message: String) -> BrowserAnswer {
        BrowserAnswer(id: request.id, ok: false, code: code, message: message, sent: lock.withLock { isSent } && request.op.changesPage)
    }

    func cancel() {
        lock.withLock {
            isCancelled = true
            guard let handle else { return }
            if isSent, let body = try? JSONEncoder().encode(BrowserRequest(op: .cancel, target: request.id)) {
                _ = BrowserSocket.write(NativeFrame.encode(body), to: handle)
            }
            shutdown(handle, SHUT_RDWR)
        }
    }

    func run() -> BrowserAnswer {
        guard let body = try? JSONEncoder().encode(request), body.count < BrowserContract.maxToBrowser else { return lost("too_long", "That is too much for the browser at once.") }
        let socket: Int32
        do { socket = try BrowserSocket.connect(to: path) } catch { return lost("not_connected", error.localizedDescription) }
        defer {
            lock.withLock { handle = nil }
            close(socket)
        }
        let seconds = timeout / .seconds(1)
        var limit = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - seconds.rounded(.down)) * 1_000_000))
        setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        let isBegun = lock.withLock {
            guard !isCancelled else { return false }
            handle = socket
            // From here on nobody can tell whether it arrives.
            isSent = true
            return BrowserSocket.write(NativeFrame.encode(body), to: socket)
        }
        guard isBegun else { return lock.withLock({ isCancelled }) && !lock.withLock({ isSent }) ? lost("cancelled", "Cancelled before anything was done.") : lost("connection_lost", "The connection to the browser was lost.") }
        var buffer = Data()
        while let data = BrowserSocket.read(from: socket) {
            buffer += data
            do {
                while let body = try NativeFrame.take(from: &buffer, limit: BrowserContract.maxFromBrowser) {
                    guard let answer = try? JSONDecoder().decode(BrowserAnswer.self, from: body) else { return lost("unreadable_answer", "The browser's answer could not be read.") }
                    if answer.id == request.id { return answer }
                }
            } catch { return lost("unreadable_answer", "The browser's answer was too long.") }
        }
        return lock.withLock({ isCancelled }) ? lost("cancelled", "Cancelled while the browser was working.") : lost("connection_lost", "The browser did not answer.")
    }
}

/// For runs that must not reach any browser, such as a rehearsal.
public struct NoBrowserLink: BrowserLinking {
    public init() {}
    public func browsers() -> [Int32] { [] }
    public func ask(_ request: BrowserRequest, browser: Int32) async -> BrowserAnswer { BrowserAnswer(ok: false, code: "not_connected") }
}
