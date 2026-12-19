import Foundation
import ZeusCore

public struct FishVoiceChoice: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public struct FishVoiceLibrary: Codable, Sendable, Equatable {
    public let mine: [FishVoiceChoice]
    public let stock: [FishVoiceChoice]
    public let ownedAvailable: Bool

    public init(mine: [FishVoiceChoice], stock: [FishVoiceChoice], ownedAvailable: Bool) {
        self.mine = mine
        self.stock = stock
        self.ownedAvailable = ownedAvailable
    }
}

public struct FishAgentSession: Codable, Sendable, Equatable {
    public let agentID: String
    public let livekitURL: String
    public let sessionToken: String
    public let voiceID: String

    public init(agentID: String, livekitURL: String, sessionToken: String, voiceID: String) {
        self.agentID = agentID
        self.livekitURL = livekitURL
        self.sessionToken = sessionToken
        self.voiceID = voiceID
    }
}

public struct FishAgentVerification: Sendable, Equatable {
    public let live: Bool
    public let isPrivate: Bool
    public let duplex: Bool
    public let toolCount: Int
    public let allClientTools: Bool
    public let recordingDisabled: Bool
    public let voiceID: String

    public init(
        live: Bool,
        isPrivate: Bool,
        duplex: Bool,
        toolCount: Int,
        allClientTools: Bool,
        recordingDisabled: Bool,
        voiceID: String
    ) {
        self.live = live
        self.isPrivate = isPrivate
        self.duplex = duplex
        self.toolCount = toolCount
        self.allClientTools = allClientTools
        self.recordingDisabled = recordingDisabled
        self.voiceID = voiceID
    }

    public func isValid(expectedToolCount: Int = FishAgentClient.defaultClientToolSpecs.count) -> Bool {
        live && isPrivate && duplex && toolCount == expectedToolCount && allClientTools && recordingDisabled
    }
}

public enum FishAgentError: Error, LocalizedError, Sendable, Equatable {
    case missingAPIKey
    case invalidBaseURL(String)
    case invalidIdentifier(String)
    case untrustedTransportURL(String)
    case insecureAgentConfig(String)
    case voiceSelectionFailed(String)
    case httpError(Int, String)

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            "Fish Audio API key is required (set FISH_API_KEY or save it in Keychain)."
        case let .invalidBaseURL(raw):
            "Untrusted Fish Audio API base URL: \(raw)"
        case let .invalidIdentifier(raw):
            "Invalid Fish Audio identifier: \(raw)"
        case let .untrustedTransportURL(raw):
            "Refusing untrusted Fish Agent transport URL: \(raw)"
        case let .insecureAgentConfig(reason):
            "Fish Agent security check failed: \(reason)"
        case let .voiceSelectionFailed(reason):
            reason
        case let .httpError(code, msg):
            "Fish Audio API error (\(code)): \(msg)"
        }
    }
}

public enum FishVoiceSelector {
    public static func parseVoiceSwitchRequest(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let pattern = #"(?i)^(?:(?:okay|please|(?:can|could|would) you)[, ]+)*(?:(?:switch|change|set) (?:your |the )?(?:fish(?: audio)?(?:['’]s)? )?(?:speaking |output )?voices?(?: (?:back )?to (.{1,140}?))?|(?:switch(?: back)? to|use|go back to) (my (?:cloned? voice|clone|own voice|voice)|(?:the|your) cloned? voice|(?:the|my) voice (?:that )?i(?:'ve| have)? cloned|(?:the |your )?(?:account default|default voice|original voice)))(?: as (?:your|the) default(?: voice)?)?(?: locally| in zeus| through fish audio)?[.!?]*$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) else {
            return nil
        }
        for groupIndex in [1, 2] {
            let range = match.range(at: groupIndex)
            if range.location != NSNotFound, let swiftRange = Range(range, in: trimmed) {
                return String(trimmed[swiftRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return ""
    }

    public static func isDefaultVoiceQuery(_ query: String) -> Bool {
        var lower = normalize(query)
        if lower.hasPrefix("the ") { lower = String(lower.dropFirst(4)) }
        else if lower.hasPrefix("your ") { lower = String(lower.dropFirst(5)) }
        return ["account default", "default", "default voice", "original voice"].contains(lower)
    }

    public static func selectVoice(from library: FishVoiceLibrary, query: String) throws -> String {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if isDefaultVoiceQuery(trimmed) {
            return ""
        }
        if FishAgentClient.isValidVoiceModelID(trimmed) {
            return trimmed.lowercased()
        }
        let norm = normalize(trimmed)
        let cloneAliases: Set<String> = [
            "my voice", "my own voice", "my clone", "my clone voice",
            "my cloned voice", "the clone voice", "the cloned voice", "your clone voice",
        ]
        if cloneAliases.contains(norm) {
            guard library.ownedAvailable else {
                throw FishAgentError.voiceSelectionFailed("Your Fish Audio cloned voices are unavailable.")
            }
            guard library.mine.count == 1 else {
                if library.mine.isEmpty {
                    throw FishAgentError.voiceSelectionFailed("No trained Fish Audio cloned voice was found on your account.")
                }
                throw FishAgentError.voiceSelectionFailed("More than one Fish Audio cloned voice exists; specify its exact name or 32-char ID.")
            }
            return library.mine[0].id
        }
        let allChoices = library.mine + library.stock
        let matches = allChoices.filter { normalize($0.name) == norm }
        guard let first = matches.first else {
            throw FishAgentError.voiceSelectionFailed("Choose a Fish voice by its exact name or 32-character hex voice ID.")
        }
        guard matches.allSatisfy({ $0.id == first.id }) else {
            throw FishAgentError.voiceSelectionFailed("More than one Fish voice shares that name; specify its 32-character hex ID.")
        }
        return first.id
    }

    public static func parseVoiceChoices(from data: Data) throws -> [FishVoiceChoice] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["items"] as? [[String: Any]] else {
            throw FishAgentError.httpError(502, "Fish voice catalog response was malformed.")
        }
        var seen = Set<String>()
        var choices: [FishVoiceChoice] = []
        for item in items {
            guard (item["type"] as? String) == "tts",
                  (item["state"] as? String) == "trained",
                  (item["dmca_taken_down"] as? Bool) != true,
                  let rawID = item["_id"] as? String,
                  FishAgentClient.isValidVoiceModelID(rawID),
                  let rawName = item["title"] as? String else {
                continue
            }
            let cleanedScalars = rawName.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars
                .filter { !CharacterSet.controlCharacters.contains($0) }
            let cleanName = String(String.UnicodeScalarView(cleanedScalars)).prefix(100)
            let id = rawID.lowercased()
            if !cleanName.isEmpty && seen.insert(id).inserted {
                choices.append(FishVoiceChoice(id: id, name: String(cleanName)))
            }
        }
        return choices
    }

    private static func normalize(_ text: String) -> String {
        text.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .joined(separator: " ")
    }
}

/// Client for Fish Audio Live 3 private full-duplex agents (`https://api.fish.audio/v1/agent`)
/// and the Fish voice model catalog (`https://api.fish.audio/model`), mirroring Hover's
/// strict private-agent, zero-recording, client-tools-only, and TLS transport checks.
public struct FishAgentClient: Sendable {
    public static let defaultAgentAPIBase = "https://api.fish.audio/v1/agent"
    public static let defaultModelsAPIBase = "https://api.fish.audio/model"
    public static let officialAuthorID = "d8b0991f96b44e489422ca2ddf0bd31d"
    public static let defaultAgentName = "Zeus Private"
    public static let defaultAgentDescription = "Private desktop voice bridge for Zeus. Client tools only. Version 1."

    public static var defaultClientToolSpecs: [[String: Any]] {
        [
            clientToolSpec(name: "zeus_act", description: "Execute a desktop action or workflow request in Zeus."),
            clientToolSpec(name: "zeus_guide", description: "Annotate or highlight UI elements on screen without clicking."),
            clientToolSpec(name: "zeus_memory_save", description: "Save a durable user preference or reminder in Zeus memory."),
            clientToolSpec(name: "zeus_memory_recall", description: "Recall saved facts or reminders from Zeus memory."),
            clientToolSpec(name: "zeus_stop", description: "Stop the active Zeus task immediately."),
            clientToolSpec(name: "zeus_status", description: "Check the current status of Zeus."),
        ]
    }

    public let agentAPIBase: String
    public let modelsAPIBase: String
    private let session: URLSession

    public init(
        agentAPIBase: String = FishAgentClient.defaultAgentAPIBase,
        modelsAPIBase: String = FishAgentClient.defaultModelsAPIBase,
        session: URLSession = .shared
    ) {
        self.agentAPIBase = agentAPIBase.hasSuffix("/") ? String(agentAPIBase.dropLast()) : agentAPIBase
        self.modelsAPIBase = modelsAPIBase.hasSuffix("/") ? String(modelsAPIBase.dropLast()) : modelsAPIBase
        self.session = session
    }

    public static func validID(_ s: String) -> Bool {
        guard !s.isEmpty, s.count < 130 else { return false }
        return s.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || v == 45 || v == 95
        }
    }

    public static func isValidVoiceModelID(_ id: String) -> Bool {
        guard id.count == 32 else { return false }
        return id.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 48 && v <= 57) || (v >= 65 && v <= 70) || (v >= 97 && v <= 102)
        }
    }

    public static func validateTransportURL(_ raw: String) throws -> URL {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "wss",
              url.user == nil,
              url.password == nil,
              let host = url.host?.lowercased(),
              host.hasSuffix(".livekit.cloud") || host.hasSuffix(".fish.audio") || host == "fish.audio" else {
            throw FishAgentError.untrustedTransportURL(raw)
        }
        return url
    }

    public static func validateBaseURL(_ raw: String) throws -> URL {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(),
              url.user == nil,
              url.password == nil else {
            throw FishAgentError.invalidBaseURL(raw)
        }
        if scheme == "https" && (host == "api.fish.audio" || host.hasSuffix(".fish.audio")) {
            return url
        }
        if scheme == "http" && host == "127.0.0.1" && url.port != nil {
            return url
        }
        throw FishAgentError.invalidBaseURL(raw)
    }

    public static func makePrivateAgentPayload(
        name: String = defaultAgentName,
        description: String = defaultAgentDescription,
        voiceID: String,
        toolIDs: [String],
        systemPrompt: String,
        speakingLanguage: String = "en"
    ) -> [String: Any] {
        [
            "name": name,
            "description": description,
            "public_enabled": false,
            "config": [
                "voice": [
                    "engine": "live3",
                    "voice_id": voiceID,
                    "speaking_language": speakingLanguage,
                ],
                "conversation": [
                    "record_audio": false,
                    "echo_guard": ["web_voice": false],
                    "response_wait_ms": 450,
                    "speculative_response": true,
                    "interruptible": true,
                    "backchannel": ["enabled": true, "strength": 3],
                ],
                "prompt": [
                    "first_message_mode": "off",
                    "system_prompt": systemPrompt,
                ],
                "tools": [
                    "tool_ids": toolIDs,
                ],
            ],
        ]
    }

    public func fetchVoiceLibrary(apiKey: String) async throws -> FishVoiceLibrary {
        let key = try validatedKey(apiKey)
        let base = try Self.validateBaseURL(modelsAPIBase)

        async let mineResult: Result<[FishVoiceChoice], Error> = {
            do {
                var comps = URLComponents(url: base, resolvingAgainstBaseURL: false)!
                comps.queryItems = [
                    URLQueryItem(name: "self", value: "true"),
                    URLQueryItem(name: "page_size", value: "100"),
                ]
                let data = try await sendGET(url: comps.url!, apiKey: key)
                return .success(try FishVoiceSelector.parseVoiceChoices(from: data))
            } catch {
                return .failure(error)
            }
        }()

        async let stockResult: Result<[FishVoiceChoice], Error> = {
            do {
                var comps = URLComponents(url: base, resolvingAgainstBaseURL: false)!
                comps.queryItems = [
                    URLQueryItem(name: "author_id", value: Self.officialAuthorID),
                    URLQueryItem(name: "language", value: "en"),
                    URLQueryItem(name: "sort_by", value: "score"),
                    URLQueryItem(name: "page_size", value: "15"),
                ]
                let data = try await sendGET(url: comps.url!, apiKey: key)
                return .success(try FishVoiceSelector.parseVoiceChoices(from: data))
            } catch {
                return .failure(error)
            }
        }()

        let (mine, stock) = await (mineResult, stockResult)
        let ownedChoices: [FishVoiceChoice]
        let ownedOK: Bool
        switch mine {
        case let .success(items):
            ownedChoices = items
            ownedOK = true
        case .failure:
            ownedChoices = []
            ownedOK = false
        }
        let stockChoices = (try? stock.get()) ?? []
        return FishVoiceLibrary(mine: ownedChoices, stock: stockChoices, ownedAvailable: ownedOK)
    }

    public func verifyAgent(
        apiKey: String,
        agentID: String,
        expectedToolCount: Int = defaultClientToolSpecs.count
    ) async throws -> FishAgentVerification {
        let key = try validatedKey(apiKey)
        guard Self.validID(agentID) else { throw FishAgentError.invalidIdentifier(agentID) }
        let base = try Self.validateBaseURL(agentAPIBase)

        let infoData = try await sendGET(url: base.appendingPathComponent("agents/\(agentID)"), apiKey: key)
        let cfgData = try await sendGET(url: base.appendingPathComponent("agents/\(agentID)/config"), apiKey: key)
        let toolsData = try await sendGET(url: base.appendingPathComponent("tools"), apiKey: key)

        let info = (try? JSONSerialization.jsonObject(with: infoData) as? [String: Any]) ?? [:]
        let cfg = (try? JSONSerialization.jsonObject(with: cfgData) as? [String: Any]) ?? [:]
        let toolsJSON = (try? JSONSerialization.jsonObject(with: toolsData) as? [String: Any]) ?? [:]

        let innerCfg = (cfg["config"] as? [String: Any]) ?? cfg
        let voice = (innerCfg["voice"] as? [String: Any]) ?? [:]
        let conversation = (innerCfg["conversation"] as? [String: Any]) ?? [:]
        let toolIDs = ((innerCfg["tools"] as? [String: Any])?["tool_ids"] as? [String]) ?? []
        let libraryTools = (toolsJSON["tools"] as? [[String: Any]]) ?? []

        let requiredNames = Self.defaultClientToolSpecs.compactMap { $0["name"] as? String }
        let allClientMatch = toolIDs.count == expectedToolCount && requiredNames.prefix(expectedToolCount).allSatisfy { reqName in
            libraryTools.contains { item in
                (item["name"] as? String) == reqName
                    && (item["tool_type"] as? String) == "client"
                    && (item["tool_id"] as? String).map { Self.validID($0) && toolIDs.contains($0) } == true
            }
        }

        return FishAgentVerification(
            live: (info["publication_state"] as? String) == "live",
            isPrivate: (info["public_enabled"] as? Bool) == false,
            duplex: (voice["engine"] as? String) == "live3",
            toolCount: toolIDs.count,
            allClientTools: allClientMatch,
            recordingDisabled: (conversation["record_audio"] as? Bool) == false,
            voiceID: (voice["voice_id"] as? String) ?? ""
        )
    }

    public func setupPrivateAgent(
        apiKey: String,
        voiceID: String = "clara",
        systemPrompt: String
    ) async throws -> String {
        let key = try validatedKey(apiKey)
        let resolvedVoice = voiceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "clara" : voiceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.validID(resolvedVoice) else { throw FishAgentError.invalidIdentifier(resolvedVoice) }
        let base = try Self.validateBaseURL(agentAPIBase)

        let listData = try await sendGET(url: base.appendingPathComponent("agents"), apiKey: key)
        let agentsJSON = (try? JSONSerialization.jsonObject(with: listData) as? [String: Any]) ?? [:]
        if let agents = agentsJSON["agents"] as? [[String: Any]] {
            for agent in agents {
                guard (agent["name"] as? String) == Self.defaultAgentName,
                      (agent["description"] as? String) == Self.defaultAgentDescription,
                      (agent["public_enabled"] as? Bool) == false,
                      let existingID = agent["agent_id"] as? String,
                      Self.validID(existingID) else {
                    continue
                }
                if let check = try? await verifyAgent(apiKey: key, agentID: existingID),
                   check.isPrivate && check.duplex && check.allClientTools && check.recordingDisabled && check.voiceID == resolvedVoice {
                    if !check.live {
                        _ = try await sendJSON(
                            method: "POST",
                            url: base.appendingPathComponent("agents/\(existingID)/publish"),
                            apiKey: key,
                            body: nil
                        )
                    }
                    return existingID
                }
            }
        }

        let toolsData = try await sendGET(url: base.appendingPathComponent("tools"), apiKey: key)
        let library = ((try? JSONSerialization.jsonObject(with: toolsData) as? [String: Any])?["tools"] as? [[String: Any]]) ?? []
        var toolIDs: [String] = []
        for spec in Self.defaultClientToolSpecs {
            let name = spec["name"] as? String ?? ""
            let desc = spec["description"] as? String ?? ""
            if let prior = library.first(where: {
                ($0["name"] as? String) == name && ($0["tool_type"] as? String) == "client" && ($0["description"] as? String) == desc
            }), let priorID = prior["tool_id"] as? String, Self.validID(priorID) {
                toolIDs.append(priorID)
            } else {
                let created = try await sendJSON(method: "POST", url: base.appendingPathComponent("tools"), apiKey: key, body: spec)
                let obj = (try? JSONSerialization.jsonObject(with: created) as? [String: Any]) ?? [:]
                guard let newID = obj["tool_id"] as? String, Self.validID(newID) else {
                    throw FishAgentError.httpError(502, "Missing tool_id creating Fish client tool \(name).")
                }
                toolIDs.append(newID)
            }
        }

        let payload = Self.makePrivateAgentPayload(voiceID: resolvedVoice, toolIDs: toolIDs, systemPrompt: systemPrompt)
        let createdData = try await sendJSON(method: "POST", url: base.appendingPathComponent("agents"), apiKey: key, body: payload)
        let created = (try? JSONSerialization.jsonObject(with: createdData) as? [String: Any]) ?? [:]
        guard (created["public_enabled"] as? Bool) == false else {
            throw FishAgentError.insecureAgentConfig("Created Fish Agent is not private; setup halted.")
        }
        guard let agentID = created["agent_id"] as? String, Self.validID(agentID) else {
            throw FishAgentError.httpError(502, "Missing valid agent_id from Fish Agent API.")
        }
        _ = try await sendJSON(method: "POST", url: base.appendingPathComponent("agents/\(agentID)/publish"), apiKey: key, body: nil)
        let readback = try await verifyAgent(apiKey: key, agentID: agentID)
        guard readback.isValid() else {
            throw FishAgentError.insecureAgentConfig("Published Fish Agent failed private/live3/zero-recording verification.")
        }
        return agentID
    }

    public func createSession(
        apiKey: String,
        agentID: String,
        voiceID: String = "",
        systemPrompt: String
    ) async throws -> FishAgentSession {
        let key = try validatedKey(apiKey)
        guard Self.validID(agentID) else { throw FishAgentError.invalidIdentifier(agentID) }
        let check = try await verifyAgent(apiKey: key, agentID: agentID)
        guard check.isValid() else {
            throw FishAgentError.insecureAgentConfig("Agent must be private, live, live3 duplex, client-tools-only, and have record_audio=false.")
        }
        var overrides: [String: Any] = ["system_prompt": systemPrompt]
        let trimmedVoice = voiceID.trimmingCharacters(in: .whitespacesAndNewlines)
        if Self.isValidVoiceModelID(trimmedVoice) {
            overrides["voice_id"] = trimmedVoice.lowercased()
        }
        let body: [String: Any] = [
            "agent_id": agentID,
            "record_audio": false,
            "overrides": overrides,
        ]
        let base = try Self.validateBaseURL(agentAPIBase)
        let data = try await sendJSON(method: "POST", url: base.appendingPathComponent("sessions"), apiKey: key, body: body)
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        guard let livekitRaw = json["livekit_url"] as? String else {
            throw FishAgentError.untrustedTransportURL("missing")
        }
        let validURL = try Self.validateTransportURL(livekitRaw)
        guard let token = json["session_token"] as? String, !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw FishAgentError.httpError(502, "Missing session_token in Fish Agent session response.")
        }
        return FishAgentSession(
            agentID: agentID,
            livekitURL: validURL.absoluteString,
            sessionToken: token,
            voiceID: trimmedVoice.isEmpty ? check.voiceID : trimmedVoice
        )
    }

    // MARK: - Helpers

    private func validatedKey(_ apiKey: String) throws -> String {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw FishAgentError.missingAPIKey }
        return trimmed
    }

    private func sendGET(url: URL, apiKey: String) async throws -> Data {
        try await sendJSON(method: "GET", url: url, apiKey: apiKey, body: nil)
    }

    private func sendJSON(method: String, url: URL, apiKey: String, body: [String: Any]?) async throws -> Data {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 12
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let bodyText = String(data: data.prefix(512), encoding: .utf8) ?? ""
            throw FishAgentError.httpError(status, bodyText)
        }
        return data
    }

    private static func clientToolSpec(name: String, description: String) -> [String: Any] {
        [
            "name": name,
            "tool_type": "client",
            "description": description,
            "parameters": [
                "type": "object",
                "properties": [
                    "input": ["type": "string", "description": "User request or argument payload."],
                ],
                "required": ["input"],
            ],
        ]
    }
}
