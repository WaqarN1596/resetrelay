import Foundation

public struct StateEvaluationContext: Sendable {
    public let now: Date
    public let previousState: ResetState
    public let previousHighlightedEventID: String?
    public let previousHighlightExpiresAt: Date?
    public let acknowledgedEventIDs: Set<String>
    public let allSourcesOfflineOrStale: Bool
    public let primaryForecast: ResetForecast?
    public let events: [ResetEvent]
    public let signals: [ResetSignal]
    public let preferences: UserPreferences

    public init(
        now: Date = Date(),
        previousState: ResetState = .idle,
        previousHighlightedEventID: String? = nil,
        previousHighlightExpiresAt: Date? = nil,
        acknowledgedEventIDs: Set<String> = [],
        allSourcesOfflineOrStale: Bool = false,
        primaryForecast: ResetForecast? = nil,
        events: [ResetEvent] = [],
        signals: [ResetSignal] = [],
        preferences: UserPreferences = UserPreferences()
    ) {
        self.now = now
        self.previousState = previousState
        self.previousHighlightedEventID = previousHighlightedEventID
        self.previousHighlightExpiresAt = previousHighlightExpiresAt
        self.acknowledgedEventIDs = acknowledgedEventIDs
        self.allSourcesOfflineOrStale = allSourcesOfflineOrStale
        self.primaryForecast = primaryForecast
        self.events = events
        self.signals = signals
        self.preferences = preferences
    }
}

public struct StateEvaluationOutput: Sendable {
    public let state: ResetState
    public let activeEvent: ResetEvent?
    public let latestRelevantSignal: ResetSignal?
    public let lastConfirmedReset: ResetEvent?
    public let highlightedEventID: String?
    public let highlightExpiresAt: Date?
    public let planExcludedWarning: String?
}

/// Deterministic state machine translating normalized events, signals, forecasts,
/// and provider health into a single unambiguous menu bar state.
public enum ResetStateMachine {
    private static let recentHintWindow: TimeInterval = 18 * 3600       // 18h
    private static let recentAnnouncementWindow: TimeInterval = 36 * 3600 // 36h
    private static let recentRolloutWindow: TimeInterval = 4 * 3600     // 4h
    private static let hysteresisMarginPercent: Int = 5

    public static func evaluate(_ ctx: StateEvaluationContext) -> StateEvaluationOutput {
        let now = ctx.now
        let highlightDuration = TimeInterval(max(15, ctx.preferences.confirmedHighlightMinutes) * 60)

        let lastConfirmed = ctx.events
            .filter { $0.classification == .resetConfirmed && $0.resetType == .regular }
            .sorted { $0.eventTimestamp > $1.eventTimestamp }
            .first

        let latestSignal = ctx.signals
            .filter { $0.classification.isResetRelevant }
            .sorted { $0.timestamp > $1.timestamp }
            .first

        // If all providers are offline or stale, surface stale state (while still keeping lastConfirmed!)
        if ctx.allSourcesOfflineOrStale {
            return StateEvaluationOutput(
                state: .stale,
                activeEvent: nil,
                latestRelevantSignal: latestSignal,
                lastConfirmedReset: lastConfirmed,
                highlightedEventID: ctx.previousHighlightedEventID,
                highlightExpiresAt: ctx.previousHighlightExpiresAt,
                planExcludedWarning: nil
            )
        }

        // Priority 1: Active rollout / propagating event (most recent within 4h, newer than last confirmed)
        if let rolloutEvent = ctx.events.first(where: {
            ($0.classification == .resetPropagating || $0.classification == .resetInitiated)
            && now.timeIntervalSince($0.eventTimestamp) <= recentRolloutWindow
            && ($0.eventTimestamp >= (lastConfirmed?.eventTimestamp ?? .distantPast))
        }) {
            return output(
                state: .rollingOut,
                event: rolloutEvent,
                signal: latestSignal,
                lastConfirmed: lastConfirmed,
                highlightID: rolloutEvent.canonicalIdentity,
                expiresAt: now.addingTimeInterval(recentRolloutWindow),
                plan: ctx.preferences.selectedPlan
            )
        }

        // Priority 2: Newly confirmed reset within highlight window (not acknowledged)
        if let confirmed = lastConfirmed {
            let identity = confirmed.canonicalIdentity
            let age = now.timeIntervalSince(confirmed.eventTimestamp)
            let isUnacknowledged = !ctx.acknowledgedEventIDs.contains(identity)
            if age >= -300 && age <= highlightDuration && isUnacknowledged {
                let expiresAt = confirmed.eventTimestamp.addingTimeInterval(highlightDuration)
                return output(
                    state: .confirmed,
                    event: confirmed,
                    signal: latestSignal,
                    lastConfirmed: lastConfirmed,
                    highlightID: identity,
                    expiresAt: expiresAt,
                    plan: ctx.preferences.selectedPlan
                )
            }
        }

        // Priority 3: New banked reset announced/available within highlight window (not acknowledged)
        if let banked = ctx.events.first(where: {
            ($0.classification == .bankedResetAnnounced || $0.classification == .bankedResetAvailable)
            && now.timeIntervalSince($0.eventTimestamp) <= max(highlightDuration, 12 * 3600)
            && !ctx.acknowledgedEventIDs.contains($0.canonicalIdentity)
        }) {
            return output(
                state: .bankedAvailable,
                event: banked,
                signal: latestSignal,
                lastConfirmed: lastConfirmed,
                highlightID: banked.canonicalIdentity,
                expiresAt: banked.eventTimestamp.addingTimeInterval(max(highlightDuration, 12 * 3600)),
                plan: ctx.preferences.selectedPlan
            )
        }

        // Priority 4: Official future announcement (deadline in future, or announced within 36h AND newer than last confirmed)
        if let announcedEvent = ctx.events.first(where: { ev in
            guard ev.classification == .officialAnnouncement else { return false }
            if let deadline = ev.expectedDeadline, deadline > now { return true }
            let age = now.timeIntervalSince(ev.eventTimestamp)
            let newerThanLastConfirmed = ev.eventTimestamp > (lastConfirmed?.eventTimestamp ?? .distantPast)
            return age <= recentAnnouncementWindow && newerThanLastConfirmed
        }) {
            return output(
                state: .announced,
                event: announcedEvent,
                signal: latestSignal,
                lastConfirmed: lastConfirmed,
                highlightID: announcedEvent.canonicalIdentity,
                expiresAt: announcedEvent.expectedDeadline ?? announcedEvent.eventTimestamp.addingTimeInterval(recentAnnouncementWindow),
                plan: ctx.preferences.selectedPlan
            )
        }

        // Priority 5: Official hint/teaser newer than last confirmed reset and within 18h
        if let hintSignal = latestSignal,
           hintSignal.classification == .officialHint,
           now.timeIntervalSince(hintSignal.timestamp) <= recentHintWindow,
           hintSignal.timestamp > (lastConfirmed?.eventTimestamp ?? .distantPast) {
            let synthetic = ResetEvent(
                id: hintSignal.id,
                originalPostID: hintSignal.originalPostID,
                sourceURL: hintSignal.sourceURL,
                provider: hintSignal.provider,
                eventTimestamp: hintSignal.timestamp,
                fetchedAt: now,
                classification: .officialHint,
                resetType: .regular,
                announcementStatus: .hinted,
                evidenceQuality: .primaryOfficial,
                summary: hintSignal.text,
                author: hintSignal.author
            )
            return output(
                state: .officialHint,
                event: synthetic,
                signal: hintSignal,
                lastConfirmed: lastConfirmed,
                highlightID: synthetic.canonicalIdentity,
                expiresAt: hintSignal.timestamp.addingTimeInterval(recentHintWindow),
                plan: ctx.preferences.selectedPlan
            )
        }

        // Priority 6: High forecast likelihood with hysteresis
        if let forecast = ctx.primaryForecast, let pct = forecast.percent24h {
            let threshold = ctx.preferences.highLikelihoodThresholdPercent
            let entered = pct >= threshold
            let stayedAboveExit = ctx.previousState == .highLikelihood && pct >= max(0, threshold - hysteresisMarginPercent)
            if entered || stayedAboveExit {
                return StateEvaluationOutput(
                    state: .highLikelihood,
                    activeEvent: nil,
                    latestRelevantSignal: latestSignal,
                    lastConfirmedReset: lastConfirmed,
                    highlightedEventID: nil,
                    highlightExpiresAt: nil,
                    planExcludedWarning: nil
                )
            }
        }

        return StateEvaluationOutput(
            state: .idle,
            activeEvent: nil,
            latestRelevantSignal: latestSignal,
            lastConfirmedReset: lastConfirmed,
            highlightedEventID: nil,
            highlightExpiresAt: nil,
            planExcludedWarning: nil
        )
    }

    private static func output(
        state: ResetState,
        event: ResetEvent,
        signal: ResetSignal?,
        lastConfirmed: ResetEvent?,
        highlightID: String?,
        expiresAt: Date?,
        plan: SubscriptionPlan
    ) -> StateEvaluationOutput {
        let excludedWarning: String?
        if event.explicitlyExcludes(plan: plan) {
            let listed = event.applicablePlans.isEmpty ? "other plans" : event.applicablePlans.joined(separator: ", ")
            excludedWarning = "This event may not apply to \(plan.displayName) (listed for: \(listed))."
        } else {
            excludedWarning = nil
        }

        return StateEvaluationOutput(
            state: state,
            activeEvent: event,
            latestRelevantSignal: signal,
            lastConfirmedReset: lastConfirmed,
            highlightedEventID: highlightID,
            highlightExpiresAt: expiresAt,
            planExcludedWarning: excludedWarning
        )
    }
}
