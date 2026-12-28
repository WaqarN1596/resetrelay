import Foundation

/// Development-only fixtures reproducing every menu bar visual state and notification type.
public enum SimulationFixtures {
    public static func snapshot(for state: ResetState, now: Date = Date()) -> ResetSnapshot {
        let baseConfirmed = ResetEvent(
            id: "sim-last-confirmed",
            originalPostID: "2137338978378641753",
            sourceURL: "https://x.com/thsottiaux/status/2137338978378641753",
            provider: .codexReset,
            corroboratingProviders: [.codexReset, .tiboSay, .codexResets],
            eventTimestamp: now.addingTimeInterval(state == .confirmed ? -600 : -4 * 86400),
            fetchedAt: now,
            classification: .resetConfirmed,
            resetType: .regular,
            announcementStatus: .completed,
            evidenceQuality: .operatorObserved,
            summary: "Codex usage limits reset reported across trackers. (Simulated)",
            author: "@thsottiaux"
        )

        let bankedEvent = ResetEvent(
            id: "sim-banked",
            originalPostID: "2125853628250599730",
            sourceURL: "https://x.com/thsottiaux/status/2125853628250599730",
            provider: .codexReset,
            corroboratingProviders: [.codexReset, .codexResets],
            eventTimestamp: now.addingTimeInterval(-1200),
            fetchedAt: now,
            classification: .bankedResetAvailable,
            resetType: .banked,
            announcementStatus: .completed,
            evidenceQuality: .primaryOfficial,
            summary: "Banked reset is online for eligible accounts. (Simulated)",
            author: "@thsottiaux"
        )

        let announcedEvent = ResetEvent(
            id: "sim-announced",
            originalPostID: "2139990000000000001",
            sourceURL: "https://x.com/thsottiaux/status/2139990000000000001",
            provider: .codexReset,
            corroboratingProviders: [.codexReset, .tiboSay],
            eventTimestamp: now.addingTimeInterval(-900),
            fetchedAt: now,
            classification: .officialAnnouncement,
            resetType: .regular,
            announcementStatus: .announced,
            evidenceQuality: .primaryOfficial,
            summary: "Holiday reset scheduled later today — lands by 4 PM PST. (Simulated)",
            author: "@thsottiaux",
            expectedDeadline: now.addingTimeInterval(3 * 3600)
        )

        let rolloutEvent = ResetEvent(
            id: "sim-rollout",
            originalPostID: "2139990000000000002",
            sourceURL: "https://x.com/thsottiaux/status/2139990000000000002",
            provider: .codexReset,
            corroboratingProviders: [.codexReset],
            eventTimestamp: now.addingTimeInterval(-300),
            fetchedAt: now,
            classification: .resetPropagating,
            resetType: .regular,
            announcementStatus: .propagating,
            evidenceQuality: .primaryOfficial,
            summary: "Reset button pressed — allow 10–15 minutes to propagate globally. (Simulated)",
            author: "@thsottiaux"
        )

        let hintSignal = ResetSignal(
            id: "sim-hint-sig",
            originalPostID: "2139990000000000003",
            author: "@thsottiaux",
            timestamp: now.addingTimeInterval(-600),
            text: "Might have a holiday reset surprise cooking soon. (Simulated)",
            sourceURL: "https://x.com/thsottiaux/status/2139990000000000003",
            provider: .codexReset,
            classification: .officialHint,
            announcementStatus: .hinted
        )

        let forecast24h: Double = (state == .highLikelihood) ? 0.84 : (state == .stale ? 0.14 : 0.18)
        let primaryForecast = ResetForecast(
            provider: .codexReset,
            updatedAt: state == .stale ? now.addingTimeInterval(-7200) : now,
            probability24h: forecast24h,
            probability48h: state == .highLikelihood ? 0.92 : 0.34,
            lower24h: max(0, forecast24h - 0.08),
            upper24h: min(1, forecast24h + 0.08),
            confidence: "medium",
            mode: "model",
            methodologyNote: "Simulated forecast payload",
            timeWindowLabel: "8 PM - 11 PM UTC",
            cadenceDays: 3.8
        )

        let secondaryForecast = ResetForecast(
            provider: .tiboSay,
            updatedAt: now,
            probability24h: state == .highLikelihood ? 0.79 : 0.22,
            probability6h: state == .highLikelihood ? 0.45 : 0.09,
            mode: "forecast",
            methodologyNote: "Simulated TiboSay oracle estimate"
        )

        let statuses = ProviderID.allCases.map { pid in
            SourceStatus(
                provider: pid,
                state: state == .stale ? .offline : .healthy,
                lastAttemptAt: now,
                lastSuccessAt: state == .stale ? now.addingTimeInterval(-7200) : now,
                lastHTTPStatus: state == .stale ? nil : 200,
                lastError: state == .stale ? "Simulated network outage" : nil
            )
        }

        var active: ResetEvent?
        var signal: ResetSignal?
        switch state {
        case .officialHint:
            signal = hintSignal
            active = ResetEvent(
                id: hintSignal.id,
                originalPostID: hintSignal.originalPostID,
                sourceURL: hintSignal.sourceURL,
                provider: .codexReset,
                eventTimestamp: hintSignal.timestamp,
                classification: .officialHint,
                resetType: .regular,
                announcementStatus: .hinted,
                evidenceQuality: .primaryOfficial,
                summary: hintSignal.text
            )
        case .announced:
            active = announcedEvent
        case .rollingOut:
            active = rolloutEvent
        case .confirmed:
            active = baseConfirmed
        case .bankedAvailable:
            active = bankedEvent
        default:
            active = nil
        }

        return ResetSnapshot(
            generatedAt: now,
            state: state,
            activeEvent: active,
            latestSignal: signal,
            lastConfirmedReset: baseConfirmed,
            primaryForecast: primaryForecast,
            secondaryForecasts: [secondaryForecast],
            events: [baseConfirmed, bankedEvent, announcedEvent],
            sourceStatuses: statuses,
            disagreements: [],
            isSimulated: true,
            highlightedEventID: active?.canonicalIdentity,
            highlightExpiresAt: now.addingTimeInterval(3600),
            serviceStatusDescription: state == .stale ? "Offline (Simulated)" : "All Systems Operational"
        )
    }
}
