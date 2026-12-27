import CryptoKit
import Darwin
import Foundation
import os

public struct SemanticVersion: Comparable, Sendable, Equatable, Hashable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = max(0, major)
        self.minor = max(0, minor)
        self.patch = max(0, patch)
    }

    public init?(_ raw: String) {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("v") || cleaned.hasPrefix("V") {
            cleaned.removeFirst()
        }
        if let plusIdx = cleaned.firstIndex(of: "+") {
            cleaned = String(cleaned[..<plusIdx])
        }
        if let dashIdx = cleaned.firstIndex(of: "-") {
            cleaned = String(cleaned[..<dashIdx])
        }
        let parts = cleaned.split(separator: ".")
        guard (2...3).contains(parts.count),
              let maj = Int(parts[0]), maj >= 0,
              let min = Int(parts[1]), min >= 0 else {
            return nil
        }
        let pat: Int
        if parts.count == 3 {
            guard let parsedPatch = Int(parts[2]), parsedPatch >= 0 else { return nil }
            pat = parsedPatch
        } else {
            pat = 0
        }
        self.major = maj
        self.minor = min
        self.patch = pat
    }

    public var description: String {
        "\(major).\(minor).\(patch)"
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

public struct UpdateReleaseInfo: Codable, Sendable, Equatable {
    public let tagName: String
    public let version: String
    public let releaseURL: URL
    public let downloadURL: URL
    public let checksumURL: URL
    public let releaseNotes: String
    public let publishedAtISO8601: String?

    public init(
        tagName: String,
        version: String,
        releaseURL: URL,
        downloadURL: URL,
        checksumURL: URL,
        releaseNotes: String,
        publishedAtISO8601: String?
    ) {
        self.tagName = tagName
        self.version = version
        self.releaseURL = releaseURL
        self.downloadURL = downloadURL
        self.checksumURL = checksumURL
        self.releaseNotes = releaseNotes
        self.publishedAtISO8601 = publishedAtISO8601
    }
}

public enum UpdateCheckStatus: Sendable, Equatable {
    case idle
    case checking
    case upToDate(current: String, latest: String)
    case updateAvailable(UpdateReleaseInfo)
    case downloading(version: String)
    case verifying(version: String)
    case installing(version: String)
    case installedReadyToRelaunch(version: String, bundlePath: String)
    case failed(String)

    public var blocksUpdateCheck: Bool {
        switch self {
        case .checking, .downloading, .verifying, .installing, .installedReadyToRelaunch:
            return true
        case .idle, .upToDate, .updateAvailable, .failed:
            return false
        }
    }

    public var summaryText: String {
        switch self {
        case .idle:
            return "Ready (v\(zeusVersion))"
        case .checking:
            return "Checking GitHub Releases for updates…"
        case let .upToDate(current, latest):
            return "Up to date (v\(current) · latest v\(latest))"
        case let .updateAvailable(info):
            return "Update v\(info.version) available (signed & Apple Notarized)"
        case let .downloading(version):
            return "Downloading Zeus v\(version)…"
        case let .verifying(version):
            return "Verifying SHA-256, Developer ID & Notarization for v\(version)…"
        case let .installing(version):
            return "Staging & installing Zeus v\(version)…"
        case let .installedReadyToRelaunch(version, _):
            return "Zeus v\(version) installed — relaunch to activate."
        case let .failed(reason):
            return "Update check failed: \(reason)"
        }
    }
}

public enum ZeusUpdaterError: Error, LocalizedError, Sendable, Equatable {
    case invalidURL(String)
    case untrustedHost(String)
    case httpStatus(Int)
    case missingReleaseAssets
    case checksumMismatch(expected: String, actual: String)
    case verificationFailed(String)
    case installFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidURL(raw):
            "Invalid update URL: \(raw)"
        case let .untrustedHost(host):
            "Untrusted update host rejected: \(host)"
        case let .httpStatus(code):
            "Update server returned HTTP \(code)."
        case .missingReleaseAssets:
            "Latest release is missing Zeus macOS zip or .sha256 checksum asset."
        case let .checksumMismatch(expected, actual):
            "SHA-256 checksum mismatch (expected \(expected), got \(actual))."
        case let .verificationFailed(reason):
            "Signature/Notarization verification failed: \(reason)"
        case let .installFailed(reason):
            "Update installation failed: \(reason)"
        }
    }
}

/// Self-updater backed by GitHub Releases with strict HTTPS host pinning, SHA-256 digest
/// verification, Apple Developer ID Team ID pinning, and Gatekeeper (`spctl`) validation.
public final class ZeusUpdater: @unchecked Sendable {
    public static let defaultRepository = "DansiDanutz/Zeus"
    public static let defaultExpectedTeamIdentifier = "3RUJZ24Y76"
    public static let trustedHosts: Set<String> = [
        "api.github.com",
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
        "github-releases.githubusercontent.com",
    ]

    public let repository: String
    public let expectedTeamIdentifier: String
    public let apiURL: URL
    private let session: URLSession

    public init(
        repository: String = ZeusUpdater.defaultRepository,
        expectedTeamIdentifier: String = ZeusUpdater.defaultExpectedTeamIdentifier,
        apiURL: URL? = nil,
        session: URLSession = .shared
    ) {
        self.repository = repository
        self.expectedTeamIdentifier = expectedTeamIdentifier
        self.apiURL = apiURL ?? URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
        self.session = session
    }

    public static func isTrustedHTTPSURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              trustedHosts.contains(host) else {
            return false
        }
        return true
    }

    public static func parseExpectedSHA256(from text: String) -> String? {
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let token = trimmed.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
            if token.count == 64 && token.allSatisfy(\.isHexDigit) {
                return token.lowercased()
            }
        }
        return nil
    }

    public static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1_048_576) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func parseTeamIdentifier(from codesignOutput: String) -> String? {
        for rawLine in codesignOutput.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("TeamIdentifier=") else { continue }
            let value = String(trimmed.dropFirst("TeamIdentifier=".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if value.isEmpty || value.caseInsensitiveCompare("not set") == .orderedSame {
                return nil
            }
            return value
        }
        return nil
    }

    public func checkForUpdate(currentVersion: String = zeusVersion) async throws -> UpdateCheckStatus {
        guard Self.isTrustedHTTPSURL(apiURL) else {
            throw ZeusUpdaterError.untrustedHost(apiURL.host ?? apiURL.absoluteString)
        }

        var request = URLRequest(url: apiURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Zeus/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15

        let (data, response) = try await performTrustedDataRequest(request)
        if let http = response as? HTTPURLResponse {
            guard (200...299).contains(http.statusCode) else {
                throw ZeusUpdaterError.httpStatus(http.statusCode)
            }
            if let finalURL = http.url, !Self.isTrustedHTTPSURL(finalURL) {
                throw ZeusUpdaterError.untrustedHost(finalURL.host ?? finalURL.absoluteString)
            }
        }

        let payload = try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
        if payload.draft == true || payload.prerelease == true {
            return .upToDate(current: currentVersion, latest: currentVersion)
        }

        guard let latestSemVer = SemanticVersion(payload.tagName) else {
            throw ZeusUpdaterError.missingReleaseAssets
        }

        guard let zipAsset = payload.assets.first(where: { asset in
            asset.name.hasPrefix("Zeus-") && asset.name.lowercased().hasSuffix("-macos-arm64.zip")
        }),
        let checksumAsset = payload.assets.first(where: { asset in
            asset.name == "\(zipAsset.name).sha256"
        }) else {
            throw ZeusUpdaterError.missingReleaseAssets
        }

        guard let downloadURL = URL(string: zipAsset.browserDownloadURL),
              let checksumURL = URL(string: checksumAsset.browserDownloadURL),
              let releaseURL = URL(string: payload.htmlURL) else {
            throw ZeusUpdaterError.invalidURL(zipAsset.browserDownloadURL)
        }
        guard Self.isTrustedHTTPSURL(downloadURL) else {
            throw ZeusUpdaterError.untrustedHost(downloadURL.host ?? downloadURL.absoluteString)
        }
        guard Self.isTrustedHTTPSURL(checksumURL) else {
            throw ZeusUpdaterError.untrustedHost(checksumURL.host ?? checksumURL.absoluteString)
        }
        guard Self.isTrustedHTTPSURL(releaseURL) else {
            throw ZeusUpdaterError.untrustedHost(releaseURL.host ?? releaseURL.absoluteString)
        }

        let info = UpdateReleaseInfo(
            tagName: payload.tagName,
            version: latestSemVer.description,
            releaseURL: releaseURL,
            downloadURL: downloadURL,
            checksumURL: checksumURL,
            releaseNotes: payload.body ?? "",
            publishedAtISO8601: payload.publishedAt
        )

        if let currentSemVer = SemanticVersion(currentVersion), latestSemVer <= currentSemVer {
            return .upToDate(current: currentSemVer.description, latest: latestSemVer.description)
        }
        return .updateAvailable(info)
    }

    public func downloadVerifyAndInstall(
        _ release: UpdateReleaseInfo,
        targetBundleURL: URL,
        onProgress: (@Sendable (UpdateCheckStatus) -> Void)? = nil
    ) async throws -> URL {
        guard Self.isTrustedHTTPSURL(release.downloadURL) else {
            throw ZeusUpdaterError.untrustedHost(release.downloadURL.host ?? release.downloadURL.absoluteString)
        }
        guard Self.isTrustedHTTPSURL(release.checksumURL) else {
            throw ZeusUpdaterError.untrustedHost(release.checksumURL.host ?? release.checksumURL.absoluteString)
        }

        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("zeus-update-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(
            at: tempRoot,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        defer { try? fm.removeItem(at: tempRoot) }

        onProgress?(.downloading(version: release.version))

        let checksumData = try await fetchTrustedBytes(from: release.checksumURL, userAgentVersion: release.version)
        guard let checksumText = String(data: checksumData, encoding: .utf8),
              let expectedDigest = Self.parseExpectedSHA256(from: checksumText) else {
            throw ZeusUpdaterError.verificationFailed("Could not parse expected SHA-256 digest.")
        }

        let zipURL = tempRoot.appendingPathComponent("Zeus-\(release.version).zip")
        try await downloadTrustedFile(from: release.downloadURL, to: zipURL, userAgentVersion: release.version)

        onProgress?(.verifying(version: release.version))

        let actualDigest = try Self.sha256Hex(of: zipURL)
        guard actualDigest == expectedDigest else {
            throw ZeusUpdaterError.checksumMismatch(expected: expectedDigest, actual: actualDigest)
        }

        let extractDir = tempRoot.appendingPathComponent("extracted", isDirectory: true)
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
        let unzipRes = try runProcess("/usr/bin/ditto", ["-x", "-k", zipURL.path, extractDir.path])
        guard unzipRes.status == 0 else {
            throw ZeusUpdaterError.verificationFailed("Extraction failed: \(unzipRes.stderr)")
        }

        let extractedApp = extractDir.appendingPathComponent("Zeus.app", isDirectory: true)
        guard fm.fileExists(atPath: extractedApp.path) else {
            throw ZeusUpdaterError.verificationFailed("Archive did not contain Zeus.app.")
        }

        let verifyRes = try runProcess("/usr/bin/codesign", ["--verify", "--deep", "--strict", extractedApp.path])
        guard verifyRes.status == 0 else {
            throw ZeusUpdaterError.verificationFailed("codesign verification failed: \(verifyRes.stderr)")
        }

        let infoRes = try runProcess("/usr/bin/codesign", ["-dvv", extractedApp.path])
        guard infoRes.status == 0,
              let teamID = Self.parseTeamIdentifier(from: infoRes.stderr),
              teamID == expectedTeamIdentifier else {
            let found = Self.parseTeamIdentifier(from: infoRes.stderr) ?? "none"
            throw ZeusUpdaterError.verificationFailed("Unexpected Developer TeamIdentifier '\(found)' (expected '\(expectedTeamIdentifier)').")
        }

        let spctlRes = try runProcess("/usr/sbin/spctl", ["-a", "-vvv", "-t", "exec", extractedApp.path])
        guard spctlRes.status == 0 else {
            throw ZeusUpdaterError.verificationFailed("Gatekeeper/notarization check failed: \(spctlRes.stderr)")
        }

        let verifiedVersion = try Self.verifyBundleVersion(at: extractedApp, expectedVersion: release.version)
        try Self.verifyBundleIdentity(at: extractedApp, expectedBundleID: zeusBundleIdentifier)

        onProgress?(.installing(version: release.version))

        let resolvedTarget = targetBundleURL.resolvingSymlinksInPath()
        let installParent = resolvedTarget.deletingLastPathComponent()
        try fm.createDirectory(at: installParent, withIntermediateDirectories: true)

        let stagingURL = installParent.appendingPathComponent(".Zeus.app.update-staging.\(UUID().uuidString)", isDirectory: true)
        defer {
            try? fm.removeItem(at: stagingURL)
        }

        let stageRes = try runProcess("/usr/bin/ditto", [extractedApp.path, stagingURL.path])
        guard stageRes.status == 0 else {
            throw ZeusUpdaterError.installFailed("Staging copy failed: \(stageRes.stderr)")
        }

        let stageVerify = try runProcess("/usr/bin/codesign", ["--verify", "--deep", "--strict", stagingURL.path])
        guard stageVerify.status == 0 else {
            throw ZeusUpdaterError.installFailed("Staged bundle signature verification failed.")
        }

        return try Self.installStagedBundle(from: stagingURL, to: resolvedTarget, expectedVersion: verifiedVersion)
    }

    public static func readBundleIdentifier(at bundleURL: URL) -> String? {
        let plistURL = bundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let bundleID = plist["CFBundleIdentifier"] as? String else {
            return nil
        }
        return bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func verifyBundleIdentity(at bundleURL: URL, expectedBundleID: String = zeusBundleIdentifier) throws {
        guard let actualID = readBundleIdentifier(at: bundleURL), !actualID.isEmpty else {
            throw ZeusUpdaterError.verificationFailed("Extracted bundle is missing CFBundleIdentifier.")
        }
        guard actualID == expectedBundleID else {
            throw ZeusUpdaterError.verificationFailed(
                "Extracted bundle identifier '\(actualID)' does not match expected '\(expectedBundleID)'."
            )
        }
    }

    public static func readBundleShortVersion(at bundleURL: URL) -> String? {
        let plistURL = bundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let shortVersion = plist["CFBundleShortVersionString"] as? String else {
            return nil
        }
        return shortVersion.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @discardableResult
    public static func verifyBundleVersion(at bundleURL: URL, expectedVersion: String) throws -> SemanticVersion {
        guard let expectedSemVer = SemanticVersion(expectedVersion) else {
            throw ZeusUpdaterError.verificationFailed("Invalid expected release version '\(expectedVersion)'.")
        }
        guard let rawActual = readBundleShortVersion(at: bundleURL),
              let actualSemVer = SemanticVersion(rawActual) else {
            throw ZeusUpdaterError.verificationFailed("Extracted bundle is missing a valid CFBundleShortVersionString.")
        }
        guard actualSemVer == expectedSemVer else {
            throw ZeusUpdaterError.verificationFailed(
                "Extracted bundle version '\(actualSemVer)' does not match advertised release '\(expectedSemVer)'."
            )
        }
        return actualSemVer
    }

    @discardableResult
    public static func installStagedBundle(
        from stagingURL: URL,
        to targetBundleURL: URL,
        expectedVersion: SemanticVersion? = nil
    ) throws -> URL {
        let fm = FileManager.default
        let resolvedTarget = targetBundleURL.resolvingSymlinksInPath()
        let installParent = resolvedTarget.deletingLastPathComponent()
        try fm.createDirectory(at: installParent, withIntermediateDirectories: true)

        let lockURL = installParent.appendingPathComponent(".Zeus.app.update.lock")
        let lockFD = open(lockURL.path, O_CREAT | O_RDWR, 0o600)
        guard lockFD >= 0 else {
            throw ZeusUpdaterError.installFailed("Could not open update install lock at \(lockURL.path).")
        }
        defer {
            _ = flock(lockFD, LOCK_UN)
            close(lockFD)
        }
        guard flock(lockFD, LOCK_EX) == 0 else {
            throw ZeusUpdaterError.installFailed("Could not acquire update install lock at \(lockURL.path).")
        }

        if let expectedVersion,
           fm.fileExists(atPath: resolvedTarget.path),
           let existingRaw = readBundleShortVersion(at: resolvedTarget),
           let existingSemVer = SemanticVersion(existingRaw),
           expectedVersion <= existingSemVer {
            throw ZeusUpdaterError.installFailed(
                "Refusing update to v\(expectedVersion): target already has v\(existingSemVer) installed."
            )
        }

        if fm.fileExists(atPath: resolvedTarget.path) {
            let backupName = ".Zeus.app.update-backup.\(UUID().uuidString)"
            do {
                _ = try fm.replaceItemAt(
                    resolvedTarget,
                    withItemAt: stagingURL,
                    backupItemName: backupName,
                    options: [.usingNewMetadataOnly]
                )
            } catch {
                throw ZeusUpdaterError.installFailed(error.localizedDescription)
            }
            let backupURL = installParent.appendingPathComponent(backupName, isDirectory: true)
            if fm.fileExists(atPath: backupURL.path) {
                try? fm.removeItem(at: backupURL)
            }
        } else {
            do {
                try fm.moveItem(at: stagingURL, to: resolvedTarget)
            } catch {
                throw ZeusUpdaterError.installFailed(error.localizedDescription)
            }
        }

        return resolvedTarget
    }

    // MARK: - Private Network & Subprocess Helpers

    private func performTrustedDataRequest(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let delegate = TrustedRedirectDelegate()
        do {
            let result = try await session.data(for: request, delegate: delegate)
            if let rejected = delegate.rejectedUntrustedHost {
                throw ZeusUpdaterError.untrustedHost(rejected)
            }
            return result
        } catch {
            if let rejected = delegate.rejectedUntrustedHost {
                throw ZeusUpdaterError.untrustedHost(rejected)
            }
            throw error
        }
    }

    private func performTrustedDownloadRequest(_ request: URLRequest) async throws -> (URL, URLResponse) {
        let delegate = TrustedRedirectDelegate()
        do {
            let result = try await session.download(for: request, delegate: delegate)
            if let rejected = delegate.rejectedUntrustedHost {
                throw ZeusUpdaterError.untrustedHost(rejected)
            }
            return result
        } catch {
            if let rejected = delegate.rejectedUntrustedHost {
                throw ZeusUpdaterError.untrustedHost(rejected)
            }
            throw error
        }
    }

    private func fetchTrustedBytes(from url: URL, userAgentVersion: String) async throws -> Data {
        var req = URLRequest(url: url)
        req.setValue("Zeus/\(userAgentVersion)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 20
        let (data, response) = try await performTrustedDataRequest(req)
        if let http = response as? HTTPURLResponse {
            guard (200...299).contains(http.statusCode) else {
                throw ZeusUpdaterError.httpStatus(http.statusCode)
            }
            if let finalURL = http.url, !Self.isTrustedHTTPSURL(finalURL) {
                throw ZeusUpdaterError.untrustedHost(finalURL.host ?? finalURL.absoluteString)
            }
        }
        return data
    }

    private func downloadTrustedFile(from url: URL, to destination: URL, userAgentVersion: String) async throws {
        var req = URLRequest(url: url)
        req.setValue("Zeus/\(userAgentVersion)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 120
        let (tempURL, response) = try await performTrustedDownloadRequest(req)
        if let http = response as? HTTPURLResponse {
            guard (200...299).contains(http.statusCode) else {
                throw ZeusUpdaterError.httpStatus(http.statusCode)
            }
            if let finalURL = http.url, !Self.isTrustedHTTPSURL(finalURL) {
                throw ZeusUpdaterError.untrustedHost(finalURL.host ?? finalURL.absoluteString)
            }
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: tempURL, to: destination)
    }

    private func runProcess(_ executable: String, _ arguments: [String]) throws -> (status: Int32, stdout: String, stderr: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        let outBox = OSAllocatedUnfairLock(initialState: Data())
        let errBox = OSAllocatedUnfairLock(initialState: Data())
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            outBox.withLock { $0 = data }
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = errPipe.fileHandleForReading.readDataToEndOfFile()
            errBox.withLock { $0 = data }
            group.leave()
        }
        group.wait()
        proc.waitUntilExit()
        let finalOut = outBox.withLock { $0 }
        let finalErr = errBox.withLock { $0 }
        return (
            proc.terminationStatus,
            String(data: finalOut, encoding: .utf8) ?? "",
            String(data: finalErr, encoding: .utf8) ?? ""
        )
    }
}

private struct GitHubReleasePayload: Decodable {
    let tagName: String
    let htmlURL: String
    let body: String?
    let draft: Bool?
    let prerelease: Bool?
    let publishedAt: String?
    let assets: [GitHubAsset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case htmlURL = "html_url"
        case body
        case draft
        case prerelease
        case publishedAt = "published_at"
        case assets
    }

    struct GitHubAsset: Decodable {
        let name: String
        let browserDownloadURL: String

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
        }
    }
}

private final class TrustedRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var _rejectedUntrustedHost: String?

    var rejectedUntrustedHost: String? {
        lock.withLock { _rejectedUntrustedHost }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let destURL = request.url, ZeusUpdater.isTrustedHTTPSURL(destURL) else {
            let label = request.url?.host ?? request.url?.absoluteString ?? "unknown"
            lock.withLock {
                if _rejectedUntrustedHost == nil {
                    _rejectedUntrustedHost = label
                }
            }
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}
