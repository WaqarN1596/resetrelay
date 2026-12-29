import Foundation

public struct ResetIntelligenceEngine {
    public init() {}

    public func buildSnapshot(
        results: [ProviderFetchResult],
        sourceStatuses: [SourceStatus],
        previousSnapshot: ResetSnapshot?,
        acknowledgedEventIDs: Set<String>,
        lastSeenResetID: String? = nil,
        hasCompletedInitialSync: Bool = true,
        preferences: UserPreferences,
        now: Date = Date()
    ) -> ResetSnapshot {
        let fetchedEvents = results.flatMap(\.events)
        let allSignals = results.flatMap(\.signals)

        // When routine polls skip full history endpoints, merge new events with cached history
        // so history is never accidentally wiped out.
        let combinedEvents: [ResetEvent]
        if let prevEvents = previousSnapshot?.events, !prevEvents.isEmpty {
            combinedEvents = fetchedEvents + prevEvents
        } else {
            combinedEvents = fetchedEvents
        }

        let dedup = EventDeduplicator.deduplicate(combinedEvents)
        // Always merge newly fetched signals with previous latestSignal so a partial provider
        // refresh never drops a newer authoritative signal (or lets an older one override a newer one).
        let candidateSignals = allSignals + (previousSnapshot?.latestSignal.map { [$0] } ?? [])
        let dedupSignals = EventDeduplicator.deduplicateSignals(candidateSignals)

        // Primary forecast comes strictly from codex-reset.com (preferring reset_outlook), never blindly averaged.
        let crResult = results.first(where: { $0.provider == .codexReset && $0.forecast != nil })
        let primaryForecast = crResult?.forecast ?? previousSnapshot?.primaryForecast
        let globalOnlyForecast = crResult?.globalOnlyForecast ?? previousSnapshot?.globalOnlyForecast
        let fetchedSecondary = results
            .filter { $0.provider != .codexReset }
            .compactMap(\.forecast)

        let enabledStatuses = sourceStatuses.filter { preferences.isProviderEnabled($0.provider) }
        let staleCutoff = TimeInterval(max(900, Int(preferences.idlePollIntervalSeconds) * 5))
        let hasFreshHealthySource = enabledStatuses.contains { status in
            guard status.state != .offline && status.state != .disabled && status.schemaValid else { return false }
            guard !status.providerReportedStale else { return false }
            guard let lastSuccess = status.lastSuccessAt else { return false }
            return now.timeIntervalSince(lastSuccess) <= staleCutoff
        }
        let allStale = !enabledStatuses.isEmpty && !hasFreshHealthySource

        let effectiveEvents = dedup.events.isEmpty ? (previousSnapshot?.events ?? []) : dedup.events
        let effectivePrimaryForecast = primaryForecast
        let effectiveSecondaryForecasts = fetchedSecondary.isEmpty ? (previousSnapshot?.secondaryForecasts ?? []) : fetchedSecondary

        let evaluation = ResetStateMachine.evaluate(
            StateEvaluationContext(
                now: now,
                previousState: previousSnapshot?.state ?? .idle,
                previousHighlightedEventID: previousSnapshot?.highlightedEventID,
                previousHighlightExpiresAt: previousSnapshot?.highlightExpiresAt,
                acknowledgedEventIDs: acknowledgedEventIDs,
                allSourcesOfflineOrStale: allStale,
                primaryForecast: effectivePrimaryForecast,
                events: effectiveEvents,
                signals: dedupSignals,
                preferences: preferences
            )
        )

        // Only surface status-conflict disagreements on the main popover for recent events (<= 48h).
        let recentDisagreements = dedup.events
            .filter { now.timeIntervalSince($0.eventTimestamp) <= 48 * 3600 }
            .compactMap(\.providerDisagreement)

        let statusResult = results.first(where: { $0.serviceStatusDescription != nil })
        let serviceDesc = statusResult?.serviceStatusDescription ?? previousSnapshot?.serviceStatusDescription
        let hasIncident = results.contains(where: \.hasActiveIncident)
        let incidentSummary = results.first(where: { $0.activeIncidentSummary != nil })?.activeIncidentSummary

        // Unseen reset indicator persists until acknowledged, independently of the highlight timer.
        let latestResetID = evaluation.lastConfirmedReset?.canonicalIdentity
        let hasUnseen: Bool
        if hasCompletedInitialSync, let latestResetID, let lastSeenResetID, latestResetID != lastSeenResetID {
            hasUnseen = true
        } else if let prevUnseen = previousSnapshot?.hasUnseenReset, prevUnseen, previousSnapshot?.unseenResetID != lastSeenResetID {
            hasUnseen = true
        } else {
            hasUnseen = false
        }

        return ResetSnapshot(
            generatedAt: now,
            state: evaluation.state,
            activeEvent: evaluation.activeEvent,
            latestSignal: evaluation.latestRelevantSignal ?? previousSnapshot?.latestSignal,
            lastConfirmedReset: evaluation.lastConfirmedReset ?? previousSnapshot?.lastConfirmedReset,
            primaryForecast: effectivePrimaryForecast,
            globalOnlyForecast: globalOnlyForecast,
            secondaryForecasts: effectiveSecondaryForecasts,
            events: Array(effectiveEvents.prefix(100)),
            sourceStatuses: sourceStatuses,
            disagreements: Array(recentDisagreements.prefix(2)),
            isSimulated: false,
            highlightedEventID: evaluation.highlightedEventID,
            highlightExpiresAt: evaluation.highlightExpiresAt,
            planExcludedWarning: evaluation.planExcludedWarning,
            serviceStatusDescription: serviceDesc,
            hasActiveServiceIncident: hasIncident,
            activeIncidentSummary: incidentSummary,
            hasUnseenReset: hasUnseen,
            unseenResetID: hasUnseen ? (latestResetID ?? previousSnapshot?.unseenResetID) : nil
        )
    }
}
