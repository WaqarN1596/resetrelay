import Foundation

// MARK: - Provider & Capabilities

public enum ProviderID: String, Codable, CaseIterable, Identifiable, Sendable {
    case codexReset = "codex-reset.com"
    case tiboSay = "tibosay.com"
    case codexResets = "codex-resets.com"
    case gptResetsRSS = "gpt-resets.com"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .codexReset: return "codex-reset.com"
        case .tiboSay: return "tibosay.com"
        case .codexResets: return "codex-resets.com"
        case .gptResetsRSS: return "gpt-resets.com (RSS)"
        }
    }

    public var websiteURL: URL {
        switch self {
        case .codexReset: return URL(string: "https://codex-reset.com/")!
        case .tiboSay: return URL(string: "https://tibosay.com/")!
        case .codexResets: return URL(string: "https://codex-resets.com/")!
        case .gptResetsRSS: return URL(string: "https://gpt-resets.com/")!
        }
    }

    /// Strict minimum polling interval in seconds honoring documented provider limits.
    public var minimumPollInterval: TimeInterval {
        switch self {
        case .codexReset: return 60
        case .tiboSay: return 180
        case .codexResets: return 180
        case .gptResetsRSS: return 300
        }
    }

    public var isPrimary: Bool {
        self == .codexReset
    }
}

public struct ProviderCapabilities: OptionSet, Codable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let resetHistory = ProviderCapabilities(rawValue: 1 << 0)
    public static let announcements = ProviderCapabilities(rawValue: 1 << 1)
    public static let forecast = ProviderCapabilities(rawValue: 1 << 2)
    public static let serviceStatus = ProviderCapabilities(rawValue: 1 << 3)
}

// MARK: - Classification & Reset Types

public enum EventClassification: String, Codable, CaseIterable, Sendable {
    case speculativeForecast
    case communityReport
    case officialHint
    case officialAnnouncement
    case resetInitiated
    case resetPropagating
    case resetConfirmed
    case bankedResetAnnounced
    case bankedResetAvailable
    case permanentLimitChange
    case unrelated

    public var displayName: String {
        switch self {
        case .speculativeForecast: return "Forecast"
        case .communityReport: return "Community report"
        case .officialHint: return "Official hint"
        case .officialAnnouncement: return "Official announcement"
        case .resetInitiated: return "Reset initiated"
        case .resetPropagating: return "Reset rolling out"
        case .resetConfirmed: return "Reset reported"
        case .bankedResetAnnounced: return "Banked reset announced"
        case .bankedResetAvailable: return "Banked reset available"
        case .permanentLimitChange: return "Permanent limit change"
        case .unrelated: return "Unrelated"
        }
    }

    public var isResetRelevant: Bool {
        self != .unrelated && self != .speculativeForecast
    }

    public var severityRank: Int {
        switch self {
        case .unrelated: return 0
        case .speculativeForecast: return 1
        case .communityReport: return 2
        case .permanentLimitChange: return 2
        case .officialHint: return 3
        case .officialAnnouncement: return 4
        case .bankedResetAnnounced: return 5
        case .bankedResetAvailable: return 5
        case .resetInitiated: return 6
        case .resetPropagating: return 7
        case .resetConfirmed: return 8
        }
    }
}

public enum ResetType: String, Codable, CaseIterable, Sendable {
    case regular
    case banked
    case limitChange
    case unknown

    public var displayName: String {
        switch self {
        case .regular: return "Regular reset"
        case .banked: return "Banked reset"
        case .limitChange: return "Limit change"
        case .unknown: return "Unknown"
        }
    }
}

public enum AnnouncementStatus: String, Codable, Sendable {
    case hinted
    case announced
    case initiated
    case propagating
    case completed
    case expired
    case none
}

public enum EvidenceQuality: String, Codable, Sendable {
    case primaryOfficial = "primary_official"
    case operatorObserved = "operator_observed"
    case providerReported = "provider_reported"
    case community = "community"
    case speculative = "speculative"

    public var displayName: String {
        switch self {
        case .primaryOfficial: return "Primary X post"
        case .operatorObserved: return "Operator observed"
        case .providerReported: return "Provider reported"
        case .community: return "Community signal"
        case .speculative: return "Forecast model"
        }
    }
}

public enum SubscriptionPlan: String, Codable, CaseIterable, Identifiable, Sendable {
    case any = "any"
    case plus = "plus"
    case pro = "pro"
    case team = "team"
    case enterprise = "enterprise"
    case work = "chatgpt_work"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .any: return "All plans / Unspecified"
        case .plus: return "ChatGPT Plus"
        case .pro: return "ChatGPT Pro"
        case .team: return "ChatGPT Team"
        case .enterprise: return "Enterprise"
        case .work: return "ChatGPT Work"
        }
    }

    /// Maps an account `planType` reported by `codex app-server` to a matching filter plan.
    /// Returns nil for unrecognized values so existing semantics are never guessed.
    public static func infer(fromAccountPlanType raw: String?) -> SubscriptionPlan? {
        guard let normalized = raw?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines), !normalized.isEmpty else {
            return nil
        }
        if normalized.contains("enterprise") { return .enterprise }
        if normalized.contains("team") { return .team }
        if normalized.contains("pro") { return .pro }
        if normalized.contains("plus") { return .plus }
        if normalized.contains("work") { return .work }
        return nil
    }

    public func matches(eventPlans: [String]) -> Bool {
        if self == .any || eventPlans.isEmpty { return true }
        let normalized = Set(eventPlans.map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) })
        if normalized.contains("global") || normalized.contains("all") || normalized.contains("codex") {
            return true
        }
        return normalized.contains(rawValue.lowercased())
    }
}

// MARK: - Core Domain Models

public struct ResetEvent: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let originalPostID: String?
    public let sourceURL: String?
    public let provider: ProviderID
    public var corroboratingProviders: [ProviderID]
    public let eventTimestamp: Date
    public let fetchedAt: Date
    public let classification: EventClassification
    public let resetType: ResetType
    public let announcementStatus: AnnouncementStatus
    public let evidenceQuality: EvidenceQuality
    public let summary: String
    public let author: String?
    public let applicablePlans: [String]
    public let excludedPlans: [String]
    public let expectedDeadline: Date?
    public let deadlineKind: DeadlineKind?
    public let timingPrecision: TimingPrecision?
    public let scheduledTime: Date?
    public let expectedDateLabel: String?
    public let expectedWindowLabel: String?
    public let bankedExpiration: Date?
    public let providerDisagreement: String?

    public init(
        id: String,
        originalPostID: String? = nil,
        sourceURL: String? = nil,
        provider: ProviderID,
        corroboratingProviders: [ProviderID] = [],
        eventTimestamp: Date,
        fetchedAt: Date = Date(),
        classification: EventClassification,
        resetType: ResetType,
        announcementStatus: AnnouncementStatus,
        evidenceQuality: EvidenceQuality = .providerReported,
        summary: String,
        author: String? = "@thsottiaux",
        applicablePlans: [String] = [],
        excludedPlans: [String] = [],
        expectedDeadline: Date? = nil,
        deadlineKind: DeadlineKind? = nil,
        timingPrecision: TimingPrecision? = nil,
        scheduledTime: Date? = nil,
        expectedDateLabel: String? = nil,
        expectedWindowLabel: String? = nil,
        bankedExpiration: Date? = nil,
        providerDisagreement: String? = nil
    ) {
        self.id = id
        self.originalPostID = originalPostID
        self.sourceURL = sourceURL
        self.provider = provider
        self.corroboratingProviders = corroboratingProviders.isEmpty ? [provider] : corroboratingProviders
        self.eventTimestamp = eventTimestamp
        self.fetchedAt = fetchedAt
        self.classification = classification
        self.resetType = resetType
        self.announcementStatus = announcementStatus
        self.evidenceQuality = evidenceQuality
        self.summary = summary
        self.author = author
        self.applicablePlans = applicablePlans
        self.excludedPlans = excludedPlans
        self.expectedDeadline = expectedDeadline
        self.deadlineKind = deadlineKind ?? (expectedDeadline != nil ? .deadline : nil)
        self.timingPrecision = timingPrecision
        self.scheduledTime = scheduledTime
        self.expectedDateLabel = expectedDateLabel
        self.expectedWindowLabel = expectedWindowLabel
        self.bankedExpiration = bankedExpiration
        self.providerDisagreement = providerDisagreement
    }

    /// Resolves honest announcement timing for display/menu bar, falling back to text+postTimestamp
    /// resolution for legacy cached events that predate `timingPrecision`.
    public func resolvedTiming() -> AnnouncementTiming {
        if let precision = timingPrecision {
            return AnnouncementTiming(
                precision: precision,
                scheduledAt: precision == .exactTime ? scheduledTime : nil,
                expectedDate: nil,
                expectedDateLabel: expectedDateLabel,
                expectedWindowLabel: expectedWindowLabel,
                expirationDeadline: expectedDeadline
            )
        }
        return AnnouncementTimingResolver.resolve(
            text: summary,
            postTimestamp: eventTimestamp,
            providerDeadline: expectedDeadline
        )
    }

    /// True if this event explicitly excludes the given plan.
    public func explicitlyExcludes(plan: SubscriptionPlan) -> Bool {
        guard plan != .any else { return false }
        let excludedSet = Set(excludedPlans.map { $0.lowercased() })
        if excludedSet.contains(plan.rawValue.lowercased()) {
            return true
        }
        // If applicablePlans lists specific plans (not global/all/codex) and omits the user's plan:
        if !applicablePlans.isEmpty && !plan.matches(eventPlans: applicablePlans) {
            return true
        }
        return false
    }

    /// Stable key for deduplicating notifications and tracking identity across restarts.
    public var canonicalIdentity: String {
        if let postID = originalPostID, !postID.isEmpty {
            return "x:\(postID)"
        }
        if let url = sourceURL, let extracted = TextSanitizer.extractXPostID(from: url) {
            return "x:\(extracted)"
        }
        let bucket = Int(eventTimestamp.timeIntervalSince1970 / 3600)
        return "\(resetType.rawValue):\(bucket)"
    }
}

public enum ForecastScope: String, Codable, Sendable {
    case globalOrBanked = "global_or_new_banked"
    case globalOnly = "global_only"
    case providerEstimate = "provider_estimate"

    public var displayName: String {
        switch self {
        case .globalOrBanked: return "Global or banked"
        case .globalOnly: return "Global only"
        case .providerEstimate: return "Independent estimate"
        }
    }
}

public struct ResetForecast: Codable, Equatable, Sendable {
    public let provider: ProviderID
    public let scope: ForecastScope
    public let modelVersion: String?
    public let updatedAt: Date
    public let probability24h: Double?     // 0.0 ... 1.0
    public let probability48h: Double?     // 0.0 ... 1.0
    public let probability6h: Double?      // 0.0 ... 1.0 (e.g. TiboSay oracle)
    public let lower24h: Double?
    public let upper24h: Double?
    public let confidence: String?         // "low", "medium", "high"
    public let mode: String?               // "model", "forecast", "scheduled", etc.
    public let methodologyNote: String?
    public let timeWindowLabel: String?
    public let cadenceDays: Double?

    public init(
        provider: ProviderID,
        scope: ForecastScope = .globalOnly,
        modelVersion: String? = nil,
        updatedAt: Date,
        probability24h: Double?,
        probability48h: Double? = nil,
        probability6h: Double? = nil,
        lower24h: Double? = nil,
        upper24h: Double? = nil,
        confidence: String? = nil,
        mode: String? = nil,
        methodologyNote: String? = nil,
        timeWindowLabel: String? = nil,
        cadenceDays: Double? = nil
    ) {
        self.provider = provider
        self.scope = scope
        self.modelVersion = modelVersion
        self.updatedAt = updatedAt
        self.probability24h = probability24h.map { min(1, max(0, $0)) }
        self.probability48h = probability48h.map { min(1, max(0, $0)) }
        self.probability6h = probability6h.map { min(1, max(0, $0)) }
        self.lower24h = lower24h.map { min(1, max(0, $0)) }
        self.upper24h = upper24h.map { min(1, max(0, $0)) }
        self.confidence = confidence
        self.mode = mode
        self.methodologyNote = methodologyNote
        self.timeWindowLabel = timeWindowLabel
        self.cadenceDays = cadenceDays
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = try c.decode(ProviderID.self, forKey: .provider)
        scope = try c.decodeIfPresent(ForecastScope.self, forKey: .scope) ?? (provider == .tiboSay ? .providerEstimate : .globalOnly)
        modelVersion = try c.decodeIfPresent(String.self, forKey: .modelVersion)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        probability24h = try c.decodeIfPresent(Double.self, forKey: .probability24h)
        probability48h = try c.decodeIfPresent(Double.self, forKey: .probability48h)
        probability6h = try c.decodeIfPresent(Double.self, forKey: .probability6h)
        lower24h = try c.decodeIfPresent(Double.self, forKey: .lower24h)
        upper24h = try c.decodeIfPresent(Double.self, forKey: .upper24h)
        confidence = try c.decodeIfPresent(String.self, forKey: .confidence)
        mode = try c.decodeIfPresent(String.self, forKey: .mode)
        methodologyNote = try c.decodeIfPresent(String.self, forKey: .methodologyNote)
        timeWindowLabel = try c.decodeIfPresent(String.self, forKey: .timeWindowLabel)
        cadenceDays = try c.decodeIfPresent(Double.self, forKey: .cadenceDays)
    }

    public var percent24h: Int? {
        probability24h.map { Int(($0 * 100).rounded()) }
    }

    public var percent48h: Int? {
        probability48h.map { Int(($0 * 100).rounded()) }
    }

    public var percent6h: Int? {
        probability6h.map { Int(($0 * 100).rounded()) }
    }
}

public enum SignalTone: String, Sendable, Equatable {
    case purple   // Reset hint
    case blue     // Reset announced
    case amber    // Rolling out
    case green    // Recent reset reported
    case orange   // Banked reset
    case neutral  // Past reset / fallback
}

public struct SignalDisplayState: Equatable, Sendable {
    public let label: String
    public let tone: SignalTone

    public init(label: String, tone: SignalTone) {
        self.label = label
        self.tone = tone
    }

    /// Maps a signal deterministically to a badge label and color tone using structured
    /// classifications and timestamps. Historical posts never appear as active announcements.
    public static func resolve(
        signal: ResetSignal,
        lastConfirmedReset: ResetEvent? = nil,
        now: Date = Date()
    ) -> SignalDisplayState {
        let age = now.timeIntervalSince(signal.timestamp)
        let lastConfirmedTS = lastConfirmedReset?.eventTimestamp ?? .distantPast
        let isBeforeLastConfirmed = signal.timestamp < lastConfirmedTS.addingTimeInterval(-60)

        switch signal.classification {
        case .bankedResetAnnounced, .bankedResetAvailable:
            if age <= 24 * 3600 {
                return SignalDisplayState(label: "Banked reset", tone: .orange)
            }
            return SignalDisplayState(label: "Past reset", tone: .neutral)

        case .resetInitiated, .resetPropagating:
            if age <= 4 * 3600 && !isBeforeLastConfirmed {
                return SignalDisplayState(label: "Rolling out", tone: .amber)
            }
            return SignalDisplayState(label: "Past reset", tone: .neutral)

        case .officialAnnouncement:
            let hasFutureDeadline = (signal.expectedDeadline ?? .distantPast) > now
            let futureScheduled = (signal.scheduledTime ?? .distantPast) > now
            if futureScheduled || hasFutureDeadline || (age <= 36 * 3600 && !isBeforeLastConfirmed) {
                return SignalDisplayState(label: "Reset announced", tone: .blue)
            }
            return SignalDisplayState(label: "Past reset", tone: .neutral)

        case .officialHint:
            if age <= 18 * 3600 && !isBeforeLastConfirmed {
                return SignalDisplayState(label: "Reset hint", tone: .purple)
            }
            return SignalDisplayState(label: "Past reset", tone: .neutral)

        case .resetConfirmed:
            if age <= 12 * 3600 {
                return SignalDisplayState(label: "Reset reported", tone: .green)
            }
            return SignalDisplayState(label: "Past reset", tone: .neutral)

        case .permanentLimitChange:
            return SignalDisplayState(label: "Limit change", tone: .neutral)

        case .communityReport:
            return SignalDisplayState(label: "Community report", tone: .neutral)

        case .speculativeForecast, .unrelated:
            return SignalDisplayState(label: "Past reset", tone: .neutral)
        }
    }
}

public struct ResetSignal: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let originalPostID: String?
    public let author: String
    public let timestamp: Date
    public let text: String
    public let sourceURL: String?
    public let provider: ProviderID
    public let classification: EventClassification
    public let announcementStatus: AnnouncementStatus
    public let expectedDeadline: Date?
    public let timingPrecision: TimingPrecision?
    public let scheduledTime: Date?
    public let expectedDateLabel: String?
    public let expectedWindowLabel: String?

    public init(
        id: String,
        originalPostID: String? = nil,
        author: String = "@thsottiaux",
        timestamp: Date,
        text: String,
        sourceURL: String? = nil,
        provider: ProviderID,
        classification: EventClassification,
        announcementStatus: AnnouncementStatus = .none,
        expectedDeadline: Date? = nil,
        timingPrecision: TimingPrecision? = nil,
        scheduledTime: Date? = nil,
        expectedDateLabel: String? = nil,
        expectedWindowLabel: String? = nil
    ) {
        self.id = id
        self.originalPostID = originalPostID
        self.author = author
        self.timestamp = timestamp
        self.text = text
        self.sourceURL = sourceURL
        self.provider = provider
        self.classification = classification
        self.announcementStatus = announcementStatus
        self.expectedDeadline = expectedDeadline
        self.timingPrecision = timingPrecision
        self.scheduledTime = scheduledTime
        self.expectedDateLabel = expectedDateLabel
        self.expectedWindowLabel = expectedWindowLabel
    }

    public var canonicalIdentity: String {
        if let postID = originalPostID, !postID.isEmpty {
            return "x:\(postID)"
        }
        if let url = sourceURL, let extracted = TextSanitizer.extractXPostID(from: url) {
            return "x:\(extracted)"
        }
        let bucket = Int(timestamp.timeIntervalSince1970 / 3600)
        return "signal:\(bucket)"
    }
}

public enum ProviderHealthState: String, Codable, Sendable {
    case healthy
    case degraded
    case offline
    case disabled
}

public struct SourceStatus: Codable, Identifiable, Equatable, Sendable {
    public let provider: ProviderID
    public var id: ProviderID { provider }
    public var state: ProviderHealthState
    public var lastAttemptAt: Date?
    public var lastSuccessAt: Date?
    public var lastContentUpdatedAt: Date?
    public var lastHTTPStatus: Int?
    public var lastError: String?
    public var consecutiveFailures: Int
    public var retryAfterUntil: Date?
    public var usedCachedCopy: Bool
    public var providerReportedStale: Bool
    public var schemaValid: Bool

    public init(
        provider: ProviderID,
        state: ProviderHealthState = .healthy,
        lastAttemptAt: Date? = nil,
        lastSuccessAt: Date? = nil,
        lastContentUpdatedAt: Date? = nil,
        lastHTTPStatus: Int? = nil,
        lastError: String? = nil,
        consecutiveFailures: Int = 0,
        retryAfterUntil: Date? = nil,
        usedCachedCopy: Bool = false,
        providerReportedStale: Bool = false,
        schemaValid: Bool = true
    ) {
        self.provider = provider
        self.state = state
        self.lastAttemptAt = lastAttemptAt
        self.lastSuccessAt = lastSuccessAt
        self.lastContentUpdatedAt = lastContentUpdatedAt
        self.lastHTTPStatus = lastHTTPStatus
        self.lastError = lastError
        self.consecutiveFailures = consecutiveFailures
        self.retryAfterUntil = retryAfterUntil
        self.usedCachedCopy = usedCachedCopy
        self.providerReportedStale = providerReportedStale
        self.schemaValid = schemaValid
    }
}

// MARK: - Radar Visual & Machine State

public enum MenuBarDisplayMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case iconOnly
    case probability
    case timeSinceLastReset
    case automatic

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .iconOnly: return "Icon only"
        case .probability: return "Probability %"
        case .timeSinceLastReset: return "Time since reset"
        case .automatic: return "Automatic"
        }
    }
}

public enum DeadlineKind: String, Codable, Sendable {
    case exactTime
    case deadline
    case estimatedWindow

    public var label: String {
        switch self {
        case .exactTime: return "Scheduled"
        case .deadline: return "Deadline"
        case .estimatedWindow: return "Est. window"
        }
    }
}

public enum ResetState: String, Codable, CaseIterable, Sendable {
    case idle
    case highLikelihood
    case officialHint
    case announced
    case rollingOut
    case confirmed
    case bankedAvailable
    case stale

    public var headline: String {
        switch self {
        case .idle: return "Low reset likelihood"
        case .highLikelihood: return "High reset likelihood"
        case .officialHint: return "Tibo hinted at a reset"
        case .announced: return "Reset officially announced"
        case .rollingOut: return "Reset rolling out"
        case .confirmed: return "Reset reported"
        case .bankedAvailable: return "Banked reset available"
        case .stale: return "Data stale or offline"
        }
    }

    public var accessibilityLabel: String {
        switch self {
        case .idle: return "ResetRelay: Idle, low reset likelihood"
        case .highLikelihood: return "ResetRelay: High reset likelihood"
        case .officialHint: return "ResetRelay: Official hint from Tibo"
        case .announced: return "ResetRelay: Reset officially announced"
        case .rollingOut: return "ResetRelay: Reset currently rolling out"
        case .confirmed: return "ResetRelay: New reset reported"
        case .bankedAvailable: return "ResetRelay: Banked reset available"
        case .stale: return "ResetRelay: Offline or stale data"
        }
    }

    public var notificationCategory: NotificationCategory? {
        switch self {
        case .idle, .stale: return nil
        case .highLikelihood: return .highLikelihood
        case .officialHint: return .officialHint
        case .announced: return .officialAnnouncement
        case .rollingOut: return .rollingOut
        case .confirmed: return .confirmed
        case .bankedAvailable: return .bankedReset
        }
    }
}

public enum NotificationCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case highLikelihood
    case officialHint
    case officialAnnouncement
    case rollingOut
    case confirmed
    case bankedReset

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .highLikelihood: return "High likelihood (≥ threshold)"
        case .officialHint: return "Official hint or teaser"
        case .officialAnnouncement: return "Official announcement"
        case .rollingOut: return "Reset rolling out"
        case .confirmed: return "Reset reported"
        case .bankedReset: return "Banked reset"
        }
    }
}

// MARK: - Snapshot & Preferences

public struct ResetSnapshot: Codable, Equatable, Sendable {
    public var generatedAt: Date
    public var state: ResetState
    public var activeEvent: ResetEvent?
    public var latestSignal: ResetSignal?
    public var lastConfirmedReset: ResetEvent?
    public var primaryForecast: ResetForecast?
    public var globalOnlyForecast: ResetForecast?
    public var secondaryForecasts: [ResetForecast]
    public var events: [ResetEvent]
    public var sourceStatuses: [SourceStatus]
    public var disagreements: [String]
    public var isSimulated: Bool
    public var highlightedEventID: String?
    public var highlightExpiresAt: Date?
    public var planExcludedWarning: String?
    public var serviceStatusDescription: String?
    public var hasActiveServiceIncident: Bool
    public var activeIncidentSummary: String?
    public var hasUnseenReset: Bool
    public var unseenResetID: String?

    public init(
        generatedAt: Date = Date(),
        state: ResetState = .idle,
        activeEvent: ResetEvent? = nil,
        latestSignal: ResetSignal? = nil,
        lastConfirmedReset: ResetEvent? = nil,
        primaryForecast: ResetForecast? = nil,
        globalOnlyForecast: ResetForecast? = nil,
        secondaryForecasts: [ResetForecast] = [],
        events: [ResetEvent] = [],
        sourceStatuses: [SourceStatus] = [],
        disagreements: [String] = [],
        isSimulated: Bool = false,
        highlightedEventID: String? = nil,
        highlightExpiresAt: Date? = nil,
        planExcludedWarning: String? = nil,
        serviceStatusDescription: String? = nil,
        hasActiveServiceIncident: Bool = false,
        activeIncidentSummary: String? = nil,
        hasUnseenReset: Bool = false,
        unseenResetID: String? = nil
    ) {
        self.generatedAt = generatedAt
        self.state = state
        self.activeEvent = activeEvent
        self.latestSignal = latestSignal
        self.lastConfirmedReset = lastConfirmedReset
        self.primaryForecast = primaryForecast
        self.globalOnlyForecast = globalOnlyForecast
        self.secondaryForecasts = secondaryForecasts
        self.events = events
        self.sourceStatuses = sourceStatuses
        self.disagreements = disagreements
        self.isSimulated = isSimulated
        self.highlightedEventID = highlightedEventID
        self.highlightExpiresAt = highlightExpiresAt
        self.planExcludedWarning = planExcludedWarning
        self.serviceStatusDescription = serviceStatusDescription
        self.hasActiveServiceIncident = hasActiveServiceIncident
        self.activeIncidentSummary = activeIncidentSummary
        self.hasUnseenReset = hasUnseenReset
        self.unseenResetID = unseenResetID
    }

    /// Returns true if everything user-visible matches, allowing SwiftUI to skip redundant publishes.
    public func isSemanticallyEqual(to other: ResetSnapshot) -> Bool {
        state == other.state &&
        activeEvent == other.activeEvent &&
        latestSignal == other.latestSignal &&
        lastConfirmedReset == other.lastConfirmedReset &&
        primaryForecast == other.primaryForecast &&
        globalOnlyForecast == other.globalOnlyForecast &&
        secondaryForecasts == other.secondaryForecasts &&
        disagreements == other.disagreements &&
        hasActiveServiceIncident == other.hasActiveServiceIncident &&
        activeIncidentSummary == other.activeIncidentSummary &&
        hasUnseenReset == other.hasUnseenReset &&
        unseenResetID == other.unseenResetID &&
        planExcludedWarning == other.planExcludedWarning &&
        isSimulated == other.isSimulated &&
        events.count == other.events.count
    }
}

public struct UserPreferences: Codable, Equatable, Sendable {
    public var launchAtLogin: Bool = false
    public var notificationsEnabled: Bool = true
    public var enabledNotificationCategories: Set<NotificationCategory> = Set(NotificationCategory.allCases)
    public var highLikelihoodThresholdPercent: Int = 80
    public var showPercentageInMenuBar: Bool = false
    public var menuBarDisplayMode: MenuBarDisplayMode = .iconOnly
    public var idlePollIntervalSeconds: TimeInterval = 180          // 3 min
    public var activePollIntervalSeconds: TimeInterval = 60         // 1 min (respects provider limit)
    public var confirmedHighlightMinutes: Int = 120                 // 2 hours
    public var enabledProviders: Set<ProviderID> = Set(ProviderID.allCases)
    public var selectedPlan: SubscriptionPlan = .any
    /// Tracks whether the user explicitly overrode the subscription plan filter.
    public var subscriptionPlanManuallySet: Bool = false
    public var phoneNotificationsEnabled: Bool = false
    public var ntfyServerURL: String = "https://ntfy.sh"
    public var ntfyTopic: String = ""
    public var phoneNotificationCategories: Set<NotificationCategory> = Set(NotificationCategory.allCases)
    public var personalIntegrationEnabled: Bool = false
    public var codexExecutablePath: String = ""
    public var personalUsageCollapsed: Bool = false
    public var personalResetNotificationsEnabled: Bool = true
    public var personalPollIntervalSeconds: TimeInterval = 600
    public var bankedResetsExpanded: Bool = false
    public var bankedExpiryRemindersEnabled: Bool = true
    public var enabledExpiryReminderIntervals: Set<Int> = [1440, 360, 60, 15]
    public var autoRedemptionEnabled: Bool = false
    public var autoRedemptionLeadTimeMinutes: Int = 15
    public var autoRedemptionAuthorizedAccountKey: String? = nil
    public var autoRedemptionNotificationsEnabled: Bool = true
    public var canceledRedemptionCreditIDs: Set<String> = []
    public var phoneNotifyPersonalResets: Bool = true
    public var phoneNotifyAutoRedemption: Bool = true
    public var phoneNotifyBankedExpiry: Bool = true
    public var allowInsecureLocalNtfy: Bool = false
    public var relayEnabled: Bool = false
    public var relayURL: String = ""
    public var relayUseCachedSnapshots: Bool = true
    public var relayHandlesPublicNtfy: Bool = false
    public var allowInsecureLocalRelay: Bool = false
    /// Defaults to `false` for brand-new installs. Decodes absent keys as `true` so
    /// existing users upgrading from earlier versions are never forced into onboarding.
    public var hasCompletedOnboarding: Bool = false
    /// Persists the active onboarding step so progress survives browser switches.
    public var onboardingCurrentStep: String = ""

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
        notificationsEnabled = try c.decodeIfPresent(Bool.self, forKey: .notificationsEnabled) ?? true
        enabledNotificationCategories = try c.decodeIfPresent(Set<NotificationCategory>.self, forKey: .enabledNotificationCategories) ?? Set(NotificationCategory.allCases)
        highLikelihoodThresholdPercent = try c.decodeIfPresent(Int.self, forKey: .highLikelihoodThresholdPercent) ?? 80
        let legacyShowPct = try c.decodeIfPresent(Bool.self, forKey: .showPercentageInMenuBar) ?? false
        showPercentageInMenuBar = legacyShowPct
        menuBarDisplayMode = try c.decodeIfPresent(MenuBarDisplayMode.self, forKey: .menuBarDisplayMode) ?? (legacyShowPct ? .probability : .iconOnly)
        idlePollIntervalSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .idlePollIntervalSeconds) ?? 180
        activePollIntervalSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .activePollIntervalSeconds) ?? 60
        confirmedHighlightMinutes = try c.decodeIfPresent(Int.self, forKey: .confirmedHighlightMinutes) ?? 120
        enabledProviders = try c.decodeIfPresent(Set<ProviderID>.self, forKey: .enabledProviders) ?? Set(ProviderID.allCases)
        selectedPlan = try c.decodeIfPresent(SubscriptionPlan.self, forKey: .selectedPlan) ?? .any
        subscriptionPlanManuallySet = try c.decodeIfPresent(Bool.self, forKey: .subscriptionPlanManuallySet) ?? (selectedPlan != .any)
        phoneNotificationsEnabled = try c.decodeIfPresent(Bool.self, forKey: .phoneNotificationsEnabled) ?? false
        ntfyServerURL = try c.decodeIfPresent(String.self, forKey: .ntfyServerURL) ?? "https://ntfy.sh"
        ntfyTopic = try c.decodeIfPresent(String.self, forKey: .ntfyTopic) ?? ""
        phoneNotificationCategories = try c.decodeIfPresent(Set<NotificationCategory>.self, forKey: .phoneNotificationCategories) ?? Set(NotificationCategory.allCases)
        personalIntegrationEnabled = try c.decodeIfPresent(Bool.self, forKey: .personalIntegrationEnabled) ?? false
        codexExecutablePath = try c.decodeIfPresent(String.self, forKey: .codexExecutablePath) ?? ""
        personalUsageCollapsed = try c.decodeIfPresent(Bool.self, forKey: .personalUsageCollapsed) ?? false
        personalResetNotificationsEnabled = try c.decodeIfPresent(Bool.self, forKey: .personalResetNotificationsEnabled) ?? true
        personalPollIntervalSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .personalPollIntervalSeconds) ?? 600
        bankedResetsExpanded = try c.decodeIfPresent(Bool.self, forKey: .bankedResetsExpanded) ?? false
        bankedExpiryRemindersEnabled = try c.decodeIfPresent(Bool.self, forKey: .bankedExpiryRemindersEnabled) ?? true
        enabledExpiryReminderIntervals = try c.decodeIfPresent(Set<Int>.self, forKey: .enabledExpiryReminderIntervals) ?? [1440, 360, 60, 15]
        autoRedemptionEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoRedemptionEnabled) ?? false
        autoRedemptionLeadTimeMinutes = try c.decodeIfPresent(Int.self, forKey: .autoRedemptionLeadTimeMinutes) ?? 15
        autoRedemptionAuthorizedAccountKey = try c.decodeIfPresent(String.self, forKey: .autoRedemptionAuthorizedAccountKey)
        autoRedemptionNotificationsEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoRedemptionNotificationsEnabled) ?? true
        canceledRedemptionCreditIDs = try c.decodeIfPresent(Set<String>.self, forKey: .canceledRedemptionCreditIDs) ?? []
        phoneNotifyPersonalResets = try c.decodeIfPresent(Bool.self, forKey: .phoneNotifyPersonalResets) ?? true
        phoneNotifyAutoRedemption = try c.decodeIfPresent(Bool.self, forKey: .phoneNotifyAutoRedemption) ?? true
        phoneNotifyBankedExpiry = try c.decodeIfPresent(Bool.self, forKey: .phoneNotifyBankedExpiry) ?? true
        allowInsecureLocalNtfy = try c.decodeIfPresent(Bool.self, forKey: .allowInsecureLocalNtfy) ?? false
        relayEnabled = try c.decodeIfPresent(Bool.self, forKey: .relayEnabled) ?? false
        relayURL = try c.decodeIfPresent(String.self, forKey: .relayURL) ?? ""
        relayUseCachedSnapshots = try c.decodeIfPresent(Bool.self, forKey: .relayUseCachedSnapshots) ?? true
        relayHandlesPublicNtfy = try c.decodeIfPresent(Bool.self, forKey: .relayHandlesPublicNtfy) ?? false
        allowInsecureLocalRelay = try c.decodeIfPresent(Bool.self, forKey: .allowInsecureLocalRelay) ?? false
        hasCompletedOnboarding = try c.decodeIfPresent(Bool.self, forKey: .hasCompletedOnboarding) ?? true
        onboardingCurrentStep = try c.decodeIfPresent(String.self, forKey: .onboardingCurrentStep) ?? ""
    }

    public func isProviderEnabled(_ id: ProviderID) -> Bool {
        enabledProviders.contains(id)
    }

    public func isNotificationEnabled(_ category: NotificationCategory) -> Bool {
        notificationsEnabled && enabledNotificationCategories.contains(category)
    }

    public func isPhoneNotificationEnabled(_ category: NotificationCategory) -> Bool {
        phoneNotificationsEnabled && !ntfyTopic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && phoneNotificationCategories.contains(category)
    }
}
