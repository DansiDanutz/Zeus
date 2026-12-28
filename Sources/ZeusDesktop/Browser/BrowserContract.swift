import Foundation

/// What Zeus and the browser extension say to each other. The same words are used for every browser.
public enum BrowserContract {
    public static let version = 1
    public static let hostName = "dev.danslab.zeus.browser"
    /// Fixed by the key in the extension's manifest.
    public static let extensionID = "jakjffmnemfncbfhdpgphdealbplghbd"
    public static let extensionOrigin = "chrome-extension://\(extensionID)/"
    /// A browser takes at most this much from a native host.
    static let maxToBrowser = 1_000_000
    static let maxFromBrowser = 8_000_000
}

public struct BrowserRequest: Codable, Sendable, Equatable {
    public enum Operation: String, Codable, Sendable {
        case status, tabs, read, fill, fillVault = "fill_vault", select, check, click, scroll, cancel

        /// Once such a request is on its way, a lost answer means that nobody knows whether it was carried out.
        public var changesPage: Bool { [.fill, .fillVault, .select, .check, .click].contains(self) }
    }

    public var v = BrowserContract.version
    public let id: String
    public let op: Operation
    public var tab: Int?
    public var frame: Int?
    public var document: String?
    public var element: Int?
    public var signature: String?
    public var value: String?
    /// The request to cancel.
    public var target: String?

    public init(id: String = UUID().uuidString, op: Operation, tab: Int? = nil, frame: Int? = nil, document: String? = nil,
                element: Int? = nil, signature: String? = nil, value: String? = nil, target: String? = nil) {
        (self.id, self.op, self.tab, self.frame, self.document) = (id, op, tab, frame, document)
        (self.element, self.signature, self.value, self.target) = (element, signature, value, target)
    }
}

public struct BrowserTab: Codable, Sendable, Equatable {
    public let tab: Int
    public let title: String
    public let url: String
    public let isActive: Bool
    public let isFront: Bool

    public init(tab: Int, title: String, url: String, isActive: Bool, isFront: Bool) {
        (self.tab, self.title, self.url, self.isActive, self.isFront) = (tab, title, url, isActive, isFront)
    }
}

public struct PageControl: Codable, Sendable, Equatable {
    public let element: Int
    public let signature: String
    public let kind: String
    public let label: String
    public let value: String
    public var group: String?
    public var disabled: Bool?
    public var required: Bool?
    /// A password, code or card number: neither read nor filled in.
    public var protected: Bool?
    /// Suggested blind-vault slot category (e.g. `card.number`, `card.cvv`, `otp`, `password`).
    public var vaultHint: String?
    /// Behind an open dialog.
    public var covered: Bool?
    public var problem: String?
    public var options: [String]?

    public init(element: Int, signature: String, kind: String, label: String, value: String) {
        (self.element, self.signature, self.kind, self.label, self.value) = (element, signature, kind, label, value)
    }
}

public struct PageDocument: Codable, Sendable, Equatable {
    /// New each time the page loads, so that an old number never reaches a new page.
    public let document: String
    public let title: String
    public let url: String
    public let frame: Int
    public let controls: [PageControl]
    public let texts: [String]
    public var isCut: Bool?
    public var dialog: String?
    public var isLoading: Bool?

    public init(document: String, title: String, url: String, frame: Int, controls: [PageControl], texts: [String]) {
        (self.document, self.title, self.url, self.frame, self.controls, self.texts) = (document, title, url, frame, controls, texts)
    }
}

public struct BrowserAnswer: Codable, Sendable, Equatable {
    public var id: String?
    public let ok: Bool
    public var code: String?
    public var message: String?
    /// The change may have reached the page, although the answer is no success.
    public var sent: Bool?
    public var value: String?
    public var problem: String?
    public var moved: Int?
    public var tabs: [BrowserTab]?
    public var sites: [String]?
    public var allSites: Bool?
    public var tab: Int?
    public var title: String?
    public var documents: [PageDocument]?
    public var unreadableFrames: Int?
    /// Tabs that the click opened.
    public var opened: [Int]?
    public var isOpen: Bool?

    public init(id: String? = nil, ok: Bool, code: String? = nil, message: String? = nil, sent: Bool? = nil) {
        (self.id, self.ok, self.code, self.message, self.sent) = (id, ok, code, message, sent)
    }
}

/// The browser's framing: the length in four bytes, then the JSON.
enum NativeFrame {
    enum Failure: Error { case tooLong(Int) }

    static func encode(_ body: Data) -> Data {
        var length = UInt32(body.count)
        return Data(bytes: &length, count: 4) + body
    }

    /// Takes the first whole message out of the buffer. Nil when more has to arrive first.
    static func take(from buffer: inout Data, limit: Int) throws -> Data? {
        guard buffer.count >= 4 else { return nil }
        let length = Int(buffer.prefix(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
        guard length <= limit else { throw Failure.tooLong(length) }
        guard buffer.count >= 4 + length else { return nil }
        let body = Data(buffer.dropFirst(4).prefix(length))
        buffer = Data(buffer.dropFirst(4 + length))
        return body
    }
}
