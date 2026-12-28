import Darwin
import Foundation

/// Started by the browser for the extension. Passes messages between the extension and Zeus, and understands none of them but the number.
public final class BrowserHost: @unchecked Sendable {
    /// The browser names the extension that calls. Any other one is refused.
    public static func isCalledByBrowser(_ arguments: [String]) -> Bool { arguments.first?.hasPrefix("chrome-extension://") == true }

    public static func run(arguments: [String], folder: URL? = nil) -> Int32 {
        guard arguments.first == BrowserContract.extensionOrigin else { return 1 }
        signal(SIGPIPE, SIG_IGN)
        do {
            try BrowserHost(folder: folder ?? BrowserSocket.defaultFolder, browser: getppid()).serve()
            return 0
        } catch {
            FileHandle.standardError.write(Data("Zeus browser host: \(error.localizedDescription)\n".utf8))
            return 1
        }
    }

    private let path: String
    private let folder: URL
    private let input: Int32, output: Int32
    private let lock = NSLock()
    private let outputLock = NSLock()
    /// Which side waits for which answer.
    private var waiting: [String: Int32] = [:]
    private var clients: Set<Int32> = []
    private var clientWriteLocks: [Int32: NSLock] = [:]

    init(folder: URL, browser: Int32, host: Int32 = getpid(), input: Int32 = STDIN_FILENO, output: Int32 = STDOUT_FILENO) {
        self.folder = folder
        path = folder.appendingPathComponent(BrowserSocket.name(browser: browser, host: host)).path
        (self.input, self.output) = (input, output)
    }

    /// Returns when the browser closes the connection.
    func serve() throws {
        try BrowserSocket.prepare(folder)
        let listener = try BrowserSocket.listen(at: path)
        defer {
            unlink(path)
            close(listener)
            lock.withLock { clients.forEach { shutdown($0, SHUT_RDWR) } }
        }
        Thread.detachNewThread { [self] in
            while true {
                let client = accept(listener, nil, nil)
                if client < 0 {
                    if errno == EINTR || errno == ECONNABORTED { continue }
                    return
                }
                guard BrowserSocket.isSameUser(client) else { close(client); continue }
                var isOn: Int32 = 1
                setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &isOn, socklen_t(MemoryLayout<Int32>.size))
                BrowserSocket.setSendTimeout(client, seconds: 5)
                lock.withLock {
                    _ = clients.insert(client)
                    clientWriteLocks[client] = NSLock()
                }
                Thread.detachNewThread { self.listenToZeus(client) }
            }
        }
        var buffer = Data()
        while let data = BrowserSocket.read(from: input) {
            buffer += data
            while let body = try NativeFrame.take(from: &buffer, limit: BrowserContract.maxFromBrowser) { answer(body) }
        }
    }

    private func answer(_ body: Data) {
        guard let id = Self.number(of: body) else { return }
        let target: (client: Int32, writeLock: NSLock)? = lock.withLock {
            guard let client = waiting.removeValue(forKey: id),
                  clients.contains(client),
                  let writeLock = clientWriteLocks[client] else { return nil }
            return (client, writeLock)
        }
        guard let target else { return }
        target.writeLock.withLock {
            _ = BrowserSocket.write(NativeFrame.encode(body), to: target.client)
        }
    }

    private func listenToZeus(_ client: Int32) {
        var buffer = Data()
        reading: while let data = BrowserSocket.read(from: client) {
            buffer += data
            while true {
                let body: Data?
                do { body = try NativeFrame.take(from: &buffer, limit: BrowserContract.maxToBrowser) } catch { break reading }
                guard let body else { break }
                guard let id = Self.number(of: body) else { break reading }
                lock.withLock { waiting[id] = client }
                guard outputLock.withLock({ BrowserSocket.write(NativeFrame.encode(body), to: output) }) else { break reading }
            }
        }
        let removedWriteLock = lock.withLock { () -> NSLock? in
            clients.remove(client)
            waiting = waiting.filter { $0.value != client }
            return clientWriteLocks.removeValue(forKey: client)
        }
        shutdown(client, SHUT_RDWR)
        // Wait for any in-flight answer write on this client before reusing its descriptor.
        removedWriteLock?.withLock {}
        close(client)
    }

    private struct Numbered: Decodable { let id: String }

    private static func number(of body: Data) -> String? { (try? JSONDecoder().decode(Numbered.self, from: body))?.id }
}
