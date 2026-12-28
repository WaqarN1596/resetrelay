import Foundation

public enum AccountConnectionState: String, Codable, Equatable, Sendable {
    case disabled
    case connecting
    case connected
    case cliNotFound
    case unauthenticated
    case incompatibleProtocol
    case error

    public var displayName: String {
        switch self {
        case .disabled: return "Disabled"
        case .connecting: return "Connecting…"
        case .connected: return "Connected"
        case .cliNotFound: return "Codex CLI not found"
        case .unauthenticated: return "Not signed in"
        case .incompatibleProtocol: return "Incompatible CLI version"
        case .error: return "Connection error"
        }
    }
}

public struct AccountRateLimitWindow: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let usedPercent: Int
    public let windowDurationMins: Int?
    public let resetsAt: Date?

    public var remainingPercent: Int {
        max(0, min(100, 100 - usedPercent))
    }

    public init(
        id: String,
        label: String,
        usedPercent: Int,
        windowDurationMins: Int? = nil,
        resetsAt: Date? = nil
    ) {
        self.id = id
        self.label = label
        self.usedPercent = max(0, min(100, usedPercent))
        self.windowDurationMins = windowDurationMins
        self.resetsAt = resetsAt
    }
}

public enum BankedCreditStatus: String, Codable, Equatable, Sendable {
    case available
    case redeeming
    case redeemed
    case unknown
}

public struct BankedResetCredit: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let resetType: String
    public let status: BankedCreditStatus
    public let grantedAt: Date
    public let expiresAt: Date?
    public let title: String?
    public let description: String?

    public init(
        id: String,
        resetType: String,
        status: BankedCreditStatus,
        grantedAt: Date,
        expiresAt: Date? = nil,
        title: String? = nil,
        description: String? = nil
    ) {
        self.id = id
        self.resetType = resetType
        self.status = status
        self.grantedAt = grantedAt
        self.expiresAt = expiresAt
        self.title = title
        self.description = description
    }
}

public struct PersonalAccountSnapshot: Codable, Equatable, Sendable {
    public let sampledAt: Date
    /// Opaque SHA-256 hash of account identity (never stores or displays raw email).
    public let accountKey: String?
    public let accountType: String?
    public let planType: String?
    public let windows: [AccountRateLimitWindow]
    public let availableBankedCreditCount: Int?
    public let bankedCredits: [BankedResetCredit]
    public let ordinaryUsageAllowed: Bool?
    public let cliVersion: String?
    public let connectionState: AccountConnectionState
    public let errorMessage: String?

    public init(
        sampledAt: Date = Date(),
        accountKey: String? = nil,
        accountType: String? = nil,
        planType: String? = nil,
        windows: [AccountRateLimitWindow] = [],
        availableBankedCreditCount: Int? = nil,
        bankedCredits: [BankedResetCredit] = [],
        ordinaryUsageAllowed: Bool? = nil,
        cliVersion: String? = nil,
        connectionState: AccountConnectionState = .disabled,
        errorMessage: String? = nil
    ) {
        self.sampledAt = sampledAt
        self.accountKey = accountKey
        self.accountType = accountType
        self.planType = planType
        self.windows = windows
        self.availableBankedCreditCount = availableBankedCreditCount
        self.bankedCredits = bankedCredits
        self.ordinaryUsageAllowed = ordinaryUsageAllowed
        self.cliVersion = cliVersion
        self.connectionState = connectionState
        self.errorMessage = errorMessage
    }

    public func isSemanticallyEqual(to other: PersonalAccountSnapshot) -> Bool {
        accountKey == other.accountKey &&
        planType == other.planType &&
        windows == other.windows &&
        availableBankedCreditCount == other.availableBankedCreditCount &&
        bankedCredits == other.bankedCredits &&
        ordinaryUsageAllowed == other.ordinaryUsageAllowed &&
        connectionState == other.connectionState &&
        errorMessage == other.errorMessage
    }
}

public enum PersonalResetClassification: String, Codable, Equatable, Sendable {
    case scheduledRefill
    case unexpectedRefresh
    case correlatedGlobalReset
    case bankedCreditRedeemed
    case accountChanged
    case planChanged
    case ambiguousChange

    public var displayName: String {
        switch self {
        case .scheduledRefill: return "Scheduled refill"
        case .unexpectedRefresh: return "Unexpected quota refresh"
        case .correlatedGlobalReset: return "Correlated with global reset"
        case .bankedCreditRedeemed: return "Banked reset redeemed"
        case .accountChanged: return "Account changed"
        case .planChanged: return "Plan changed"
        case .ambiguousChange: return "Usage changed"
        }
    }

    public var shouldNotifyUser: Bool {
        switch self {
        case .correlatedGlobalReset, .unexpectedRefresh, .bankedCreditRedeemed:
            return true
        default:
            return false
        }
    }
}

public struct PersonalResetEvent: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let detectedAt: Date
    public let classification: PersonalResetClassification
    public let windowLabel: String?
    public let previousUsedPercent: Int?
    public let newUsedPercent: Int?
    public let summary: String
    public let correlatedPublicEventID: String?

    public init(
        id: String,
        detectedAt: Date = Date(),
        classification: PersonalResetClassification,
        windowLabel: String? = nil,
        previousUsedPercent: Int? = nil,
        newUsedPercent: Int? = nil,
        summary: String,
        correlatedPublicEventID: String? = nil
    ) {
        self.id = id
        self.detectedAt = detectedAt
        self.classification = classification
        self.windowLabel = windowLabel
        self.previousUsedPercent = previousUsedPercent
        self.newUsedPercent = newUsedPercent
        self.summary = summary
        self.correlatedPublicEventID = correlatedPublicEventID
    }
}
