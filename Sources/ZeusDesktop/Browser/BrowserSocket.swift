import Darwin
import Foundation

/// A socket in a folder only this user can open. The browser's host waits there, and Zeus comes to it.
enum BrowserSocket {
    enum Failure: LocalizedError {
        case system(String, Int32), pathTooLong, folderNotPrivate

        var errorDescription: String? {
            switch self {
            case let .system(what, code): "\(what): \(String(cString: strerror(code)))"
            case .pathTooLong: "The folder for the browser connection has too long a path."
            case .folderNotPrivate: "The folder for the browser connection is open to other users."
            }
        }
    }

    static var defaultFolder: URL {
        if let folder = ProcessInfo.processInfo.environment["ZEUS_BROWSER_SOCKETS"], !folder.isEmpty { return URL(fileURLWithPath: folder) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Zeus/browser")
    }

    /// "<browser>-<host>.sock": the process of the browser tells which window the page belongs to.
    static func name(browser: Int32, host: Int32) -> String { "\(browser)-\(host).sock" }

    static func processes(in name: String) -> (browser: Int32, host: Int32)? {
        guard let match = name.wholeMatch(of: #/(\d+)-(\d+)\.sock/#), let browser = Int32(match.1), let host = Int32(match.2) else { return nil }
        return (browser, host)
    }

    static func prepare(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        guard isPrivate(folder) else { throw Failure.folderNotPrivate }
    }

    static func isPrivate(_ folder: URL) -> Bool {
        var info = stat()
        return lstat(folder.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR && info.st_uid == getuid() && info.st_mode & 0o077 == 0
    }

    private static func withAddress<Result>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Result) throws -> Result {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw Failure.pathTooLong }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    private static func make() throws -> Int32 {
        let handle = socket(AF_UNIX, SOCK_STREAM, 0)
        guard handle >= 0 else { throw Failure.system("socket", errno) }
        var isOn: Int32 = 1
        setsockopt(handle, SOL_SOCKET, SO_NOSIGPIPE, &isOn, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(handle, F_SETFD, FD_CLOEXEC)
        return handle
    }

    static func listen(at path: String) throws -> Int32 {
        let handle = try make()
        unlink(path)
        let bound = try withAddress(path) { bind(handle, $0, $1) }
        guard bound == 0, chmod(path, 0o600) == 0, Darwin.listen(handle, 64) == 0 else {
            let code = errno
            close(handle)
            throw Failure.system("listen", code)
        }
        return handle
    }

    /// Tries again while the other side is busy, as nothing was sent yet.
    static func connect(to path: String) throws -> Int32 {
        for _ in 0..<5 {
            do { return try connectOnce(to: path) } catch Failure.system(_, ECONNREFUSED) { usleep(20_000) }
        }
        return try connectOnce(to: path)
    }

    private static func connectOnce(to path: String) throws -> Int32 {
        let handle = try make()
        let joined = try withAddress(path) { Darwin.connect(handle, $0, $1) }
        guard joined == 0, isSameUser(handle) else {
            let code = errno
            close(handle)
            throw Failure.system("connect", code)
        }
        return handle
    }

    static func setSendTimeout(_ handle: Int32, seconds: Int = 5) {
        var timeout = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(handle, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    static func isSameUser(_ handle: Int32) -> Bool {
        var user = uid_t(), group = gid_t()
        return getpeereid(handle, &user, &group) == 0 && user == getuid()
    }

    /// False when the other side is gone.
    static func write(_ data: Data, to handle: Int32) -> Bool {
        data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let count = Darwin.write(handle, bytes.baseAddress! + sent, bytes.count - sent)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return false }
                sent += count
            }
            return true
        }
    }

    /// Nil when the other side is gone.
    static func read(from handle: Int32) -> Data? {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = Darwin.read(handle, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            return count > 0 ? Data(buffer.prefix(count)) : nil
        }
    }
}
