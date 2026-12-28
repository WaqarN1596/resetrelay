import Foundation

public enum BankedCreditLifecycleState: String, Codable, Equatable, Sendable {
    case available
    case expired
    case redeemed
    case redeeming
    case unavailable
    case unknown

    public var displayName: String {
        switch self {
        case .available: return "Available"
        case .expired: return "Expired"
        case .redeemed: return "Redeemed"
        case .redeeming: return "Redeeming"
        case .unavailable: return "Unavailable"
        case .unknown: return "Unknown"
        }
    }
}

public struct ClassifiedBankedCredit: Identifiable, Equatable, Sendable {
    public let credit: BankedResetCredit
    public let accountKey: String?
    public let lifecycleState: BankedCreditLifecycleState
    public let timeRemaining: TimeInterval?
    public let isEarliestExpiring: Bool

    public var id: String { credit.id }
}

public struct UsagePacingPlan: Equatable, Sendable {
    public let windowLabel: String
    public let remainingPercent: Int
    public let hoursUntilExpiry: Double
    public let requiredPercentPerHour: Double
    public let requiredPercentPerDay: Double
    public let scheduledRefillBeforeExpiry: Bool
    public let scheduledRefillAt: Date?
    public let summaryNote: String
}

public struct BankedResetSummary: Equatable, Sendable {
    public let hasKnownCreditData: Bool
    public let availableCount: Int?
    public let credits: [ClassifiedBankedCredit]
    public let mostUrgentAvailable: ClassifiedBankedCredit?
    public let pacingPlan: UsagePacingPlan?
    public let shouldDisplaySection: Bool
}

public enum ExpiryReminderInterval: Int, CaseIterable, Codable, Identifiable, Sendable {
    case twentyFourHours = 1440
    case sixHours = 360
    case oneHour = 60
    case fifteenMinutes = 15

    public var id: Int { rawValue }
    public var seconds: TimeInterval { TimeInterval(rawValue * 60) }

    public var displayName: String {
        switch self {
        case .twentyFourHours: return "24 hours before"
        case .sixHours: return "6 hours before"
        case .oneHour: return "1 hour before"
        case .fifteenMinutes: return "15 minutes before"
        }
    }

    public var shortLabel: String {
        switch self {
        case .twentyFourHours: return "24h"
        case .sixHours: return "6h"
        case .oneHour: return "1h"
        case .fifteenMinutes: return "15m"
        }
    }
}

public struct BankedExpiryReminderCandidate: Equatable, Sendable {
    public let dedupKey: String
    public let creditID: String
    public let accountKey: String
    public let interval: ExpiryReminderInterval
    public let expiresAt: Date
    public let title: String
    public let body: String
}

/// Strictly read-only banked reset analyzer, usage pacing calculator, and expiry reminder selector.
/// Reusable by V0.4 automatic redemption for eligibility, freshness, and identity checks.
public enum BankedResetManager {
    /// Maximum snapshot age allowed before credit data is considered stale for reminders.
    public static let maxFreshnessForReminders: TimeInterval = 30 * 60

    public static func summarize(
        snapshot: PersonalAccountSnapshot?,
        now: Date = Date()
    ) -> BankedResetSummary {
        guard let snapshot, snapshot.connectionState == .connected else {
            return BankedResetSummary(
                hasKnownCreditData: false,
                availableCount: nil,
                credits: [],
                mostUrgentAvailable: nil,
                pacingPlan: nil,
                shouldDisplaySection: false
            )
        }

        // Missing credit info must NOT be treated as zero available credits.
        let hasKnownData = snapshot.availableBankedCreditCount != nil || !snapshot.bankedCredits.isEmpty

        let classifiedRaw: [ClassifiedBankedCredit] = snapshot.bankedCredits.map { credit in
            let remaining = credit.expiresAt.map { $0.timeIntervalSince(now) }
            let state: BankedCreditLifecycleState
            switch credit.status {
            case .redeemed:
                state = .redeemed
            case .redeeming:
                state = .redeeming
            case .available:
                if let rem = remaining, rem <= 0 {
                    state = .expired
                } else {
                    state = .available
                }
            case .unknown:
                state = .unknown
            }
            return ClassifiedBankedCredit(
                credit: credit,
                accountKey: snapshot.accountKey,
                lifecycleState: state,
                timeRemaining: remaining,
                isEarliestExpiring: false
            )
        }

        // Sort available credits with earliest expiration first; non-expiring and others follow.
        let sorted = classifiedRaw.sorted { a, b in
            if a.lifecycleState == .available && b.lifecycleState != .available { return true }
            if a.lifecycleState != .available && b.lifecycleState == .available { return false }
            switch (a.credit.expiresAt, b.credit.expiresAt) {
            case let (da?, db?): return da < db
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.credit.grantedAt < b.credit.grantedAt
            }
        }

        let earliestID = sorted.first(where: { $0.lifecycleState == .available })?.id
        let finalized = sorted.map { item in
            ClassifiedBankedCredit(
                credit: item.credit,
                accountKey: item.accountKey,
                lifecycleState: item.lifecycleState,
                timeRemaining: item.timeRemaining,
                isEarliestExpiring: item.id == earliestID
            )
        }

        let mostUrgent = finalized.first(where: { $0.lifecycleState == .available })
        let pacing = mostUrgent.flatMap { computePacing(for: $0, windows: snapshot.windows, now: now) }

        let knownCount = snapshot.availableBankedCreditCount ?? finalized.filter { $0.lifecycleState == .available }.count
        let shouldShow = (knownCount > 0) || finalized.contains(where: { $0.lifecycleState == .available })

        return BankedResetSummary(
            hasKnownCreditData: hasKnownData,
            availableCount: hasKnownData ? knownCount : nil,
            credits: finalized,
            mostUrgentAvailable: mostUrgent,
            pacingPlan: pacing,
            shouldDisplaySection: shouldShow
        )
    }

    public static func computePacing(
        for credit: ClassifiedBankedCredit,
        windows: [AccountRateLimitWindow],
        now: Date = Date()
    ) -> UsagePacingPlan? {
        guard credit.lifecycleState == .available,
              let expiresAt = credit.credit.expiresAt else {
            return nil
        }
        let secondsRemaining = expiresAt.timeIntervalSince(now)
        guard secondsRemaining > 0 else { return nil }

        // Prefer the longest applicable window (typically Weekly) for banked reset pacing.
        guard let targetWindow = windows
            .sorted(by: { ($0.windowDurationMins ?? 0) > ($1.windowDurationMins ?? 0) })
            .first else {
            return nil
        }

        let remainingPct = targetWindow.remainingPercent
        let hoursRemaining = secondsRemaining / 3600.0
        let daysRemaining = max(hoursRemaining / 24.0, 1.0 / 24.0)
        let perHour = Double(remainingPct) / hoursRemaining
        let perDay = Double(remainingPct) / daysRemaining

        let refillBeforeExpiry: Bool
        if let resetsAt = targetWindow.resetsAt {
            refillBeforeExpiry = resetsAt > now && resetsAt < expiresAt
        } else {
            refillBeforeExpiry = false
        }

        let note: String
        if remainingPct == 0 {
            note = "\(targetWindow.label) allowance is already exhausted before expiry."
        } else if refillBeforeExpiry, let resetsAt = targetWindow.resetsAt {
            note = "Normal \(targetWindow.label.lowercased()) refill (\(DateParsing.relativeString(from: resetsAt, relativeTo: now))) happens before this credit expires."
        } else if hoursRemaining >= 48 {
            note = String(format: "~%.1f pts/day across remaining %@ allowance before expiry (planning estimate).", perDay, targetWindow.label.lowercased())
        } else {
            note = String(format: "~%.2f pts/hr across remaining %@ allowance before expiry (planning estimate).", perHour, targetWindow.label.lowercased())
        }

        return UsagePacingPlan(
            windowLabel: targetWindow.label,
            remainingPercent: remainingPct,
            hoursUntilExpiry: hoursRemaining,
            requiredPercentPerHour: perHour,
            requiredPercentPerDay: perDay,
            scheduledRefillBeforeExpiry: refillBeforeExpiry,
            scheduledRefillAt: targetWindow.resetsAt,
            summaryNote: note
        )
    }

    /// Returns at most one most-urgent due reminder per available credit so waking from sleep
    /// never floods the user with multiple outdated reminders at once.
    public static func selectDueReminders(
        snapshot: PersonalAccountSnapshot?,
        enabledIntervalsMinutes: Set<Int>,
        alreadySentKeys: Set<String>,
        now: Date = Date()
    ) -> [BankedExpiryReminderCandidate] {
        guard let snapshot,
              snapshot.connectionState == .connected,
              let accountKey = snapshot.accountKey,
              !accountKey.isEmpty,
              now.timeIntervalSince(snapshot.sampledAt) <= maxFreshnessForReminders else {
            return []
        }

        let enabledIntervals = ExpiryReminderInterval.allCases
            .filter { enabledIntervalsMinutes.contains($0.rawValue) }
            .sorted(by: { $0.seconds < $1.seconds }) // smallest (most urgent) first

        guard !enabledIntervals.isEmpty else { return [] }

        let summary = summarize(snapshot: snapshot, now: now)
        var candidates: [BankedExpiryReminderCandidate] = []

        for item in summary.credits where item.lifecycleState == .available {
            guard let expiresAt = item.credit.expiresAt else { continue }
            let remaining = expiresAt.timeIntervalSince(now)
            guard remaining > 0 else { continue }

            // Pick the single most urgent threshold that has been crossed and not yet sent.
            if let crossed = enabledIntervals.first(where: { remaining <= $0.seconds }) {
                let key = "banked-expiry:\(accountKey):\(item.credit.id):\(crossed.rawValue)"
                if !alreadySentKeys.contains(key) {
                    let expiryText = DateParsing.localResetTimestampString(expiresAt, relativeTo: now)
                    candidates.append(BankedExpiryReminderCandidate(
                        dedupKey: key,
                        creditID: item.credit.id,
                        accountKey: accountKey,
                        interval: crossed,
                        expiresAt: expiresAt,
                        title: "ResetRelay — Banked Reset Expiring Soon",
                        body: "A banked reset expires in \(DateParsing.compactDuration(remaining)) (\(expiryText))."
                    ))
                }
            }
        }

        return candidates
    }
}
