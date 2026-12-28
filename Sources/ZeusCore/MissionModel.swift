import Foundation

/// Lifecycle phases for persistent multi-day Zeus missions.
public enum MissionPhase: String, Codable, Sendable, CaseIterable {
    case searching
    case shortlisted
    case negotiating
    case awaitingReply = "awaiting_reply"
    case readyToClose = "ready_to_close"
    case completed
    case paused
    case failed
    case cancelled

    public var isTerminal: Bool {
        switch self {
        case .completed, .failed, .cancelled: true
        default: false
        }
    }

    public var isActive: Bool {
        !isTerminal && self != .paused
    }
}

public struct MissionEvent: Codable, Sendable, Equatable {
    public let timestamp: Date
    public let phase: MissionPhase
    public let kind: String
    public let summary: String

    public init(timestamp: Date = Date(), phase: MissionPhase, kind: String, summary: String) {
        self.timestamp = timestamp
        self.phase = phase
        self.kind = kind
        self.summary = summary
    }
}

public struct MissionRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var goal: String
    public var mandateID: String?
    public var phase: MissionPhase
    public var watchMailQuery: String?
    public var watchMailSender: String?
    public var lastSeenMailIDs: [String]
    public var notes: String
    public var candidatesJSON: String
    public var sessionsRun: Int
    public var createdAt: Date
    public var updatedAt: Date
    public var nextCheckAt: Date?
    public var history: [MissionEvent]

    public init(
        id: String = UUID().uuidString,
        title: String,
        goal: String,
        mandateID: String? = nil,
        phase: MissionPhase = .searching,
        watchMailQuery: String? = nil,
        watchMailSender: String? = nil,
        lastSeenMailIDs: [String] = [],
        notes: String = "",
        candidatesJSON: String = "[]",
        sessionsRun: Int = 0,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        nextCheckAt: Date? = nil,
        history: [MissionEvent] = []
    ) {
        self.id = id
        self.title = title
        self.goal = goal
        self.mandateID = mandateID
        self.phase = phase
        self.watchMailQuery = watchMailQuery
        self.watchMailSender = watchMailSender
        self.lastSeenMailIDs = lastSeenMailIDs
        self.notes = notes
        self.candidatesJSON = candidatesJSON
        self.sessionsRun = sessionsRun
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.nextCheckAt = nextCheckAt
        self.history = history
    }
}

public struct MissionStepOutcome: Sendable, Equatable {
    public var nextPhase: MissionPhase
    public var summary: String
    public var notes: String?
    public var candidatesJSON: String?
    public var spendRecorded: Double
    public var nextCheckAfterSeconds: Double?
    public var watchMailQuery: String?
    public var watchMailSender: String?
    /// Somebody else is waited for now, so what was looked for before no longer counts.
    public var replacesWatch: Bool
    /// The session did not get to its end; the mission tries again later.
    public var isFailure: Bool
    /// Another task came first, so nothing was done yet.
    public var wasPutOff: Bool
    /// It was stopped or ended with a question, so nobody knows whether it got to the replies.
    public var wasInterrupted: Bool

    /// The replies it was given may still be unanswered.
    public var leavesReplies: Bool { isFailure || wasPutOff || wasInterrupted }

    public init(
        nextPhase: MissionPhase,
        summary: String,
        notes: String? = nil,
        candidatesJSON: String? = nil,
        spendRecorded: Double = 0,
        nextCheckAfterSeconds: Double? = nil,
        watchMailQuery: String? = nil,
        watchMailSender: String? = nil,
        replacesWatch: Bool = false,
        isFailure: Bool = false,
        wasPutOff: Bool = false,
        wasInterrupted: Bool = false
    ) {
        self.nextPhase = nextPhase
        self.summary = summary
        self.notes = notes
        self.candidatesJSON = candidatesJSON
        self.spendRecorded = max(0, spendRecorded)
        self.nextCheckAfterSeconds = nextCheckAfterSeconds
        self.watchMailQuery = watchMailQuery
        self.watchMailSender = watchMailSender
        self.replacesWatch = replacesWatch
        self.isFailure = isFailure
        self.wasPutOff = wasPutOff
        self.wasInterrupted = wasInterrupted
    }
}

public struct MissionTickResult: Codable, Sendable, Equatable {
    public let missionID: String
    public let previousPhase: MissionPhase
    public let newPhase: MissionPhase
    public let ranSession: Bool
    public let newMailCount: Int
    public let summary: String

    public init(
        missionID: String,
        previousPhase: MissionPhase,
        newPhase: MissionPhase,
        ranSession: Bool,
        newMailCount: Int,
        summary: String
    ) {
        self.missionID = missionID
        self.previousPhase = previousPhase
        self.newPhase = newPhase
        self.ranSession = ranSession
        self.newMailCount = newMailCount
        self.summary = summary
    }
}
