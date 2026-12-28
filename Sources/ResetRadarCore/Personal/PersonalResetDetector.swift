import Foundation

/// Pure, deterministic detector that compares successive PersonalAccountSnapshots
/// and correlates quota drops against scheduled refill times, banked credit changes,
/// and recent public global reset reports.
public enum PersonalResetDetector {
    /// Minimum drop in usedPercent required to treat a change as a meaningful refresh.
    private static let meaningfulDropThreshold = 5
    /// Time window for correlating a personal quota drop with a public reset event.
    private static let publicCorrelationWindow: TimeInterval = 6 * 3600

    public static func detect(
        previous: PersonalAccountSnapshot?,
        current: PersonalAccountSnapshot,
        recentPublicEvents: [ResetEvent],
        now: Date = Date()
    ) -> [PersonalResetEvent] {
        // First connection or either snapshot not connected: never emit false reset alerts.
        guard let previous,
              previous.connectionState == .connected,
              current.connectionState == .connected else {
            return []
        }

        // Account switched
        if let prevKey = previous.accountKey, let currKey = current.accountKey, prevKey != currKey {
            return [
                PersonalResetEvent(
                    id: "acct-change-\(Int(now.timeIntervalSince1970))",
                    detectedAt: now,
                    classification: .accountChanged,
                    summary: "Signed-in Codex account changed; baseline reset."
                )
            ]
        }

        // Subscription plan changed
        if let prevPlan = previous.planType, let currPlan = current.planType, prevPlan != currPlan {
            return [
                PersonalResetEvent(
                    id: "plan-change-\(Int(now.timeIntervalSince1970))",
                    detectedAt: now,
                    classification: .planChanged,
                    summary: "Subscription plan changed from \(prevPlan) to \(currPlan)."
                )
            ]
        }

        var events: [PersonalResetEvent] = []
        let bankedDropped: Bool = {
            guard let prevCount = previous.availableBankedCreditCount,
                  let currCount = current.availableBankedCreditCount else { return false }
            return currCount < prevCount
        }()

        let recentGlobalReset = recentPublicEvents
            .filter { $0.resetType == .regular && ($0.classification == .resetConfirmed || $0.classification == .resetPropagating) }
            .sorted { $0.eventTimestamp > $1.eventTimestamp }
            .first(where: { abs(now.timeIntervalSince($0.eventTimestamp)) <= publicCorrelationWindow })

        let prevByID = Dictionary(uniqueKeysWithValues: previous.windows.map { ($0.id, $0) })

        for window in current.windows {
            guard let prevWindow = prevByID[window.id] else { continue }
            let drop = prevWindow.usedPercent - window.usedPercent
            guard drop >= meaningfulDropThreshold else { continue }

            // Check whether this drop matches the window's normal scheduled refill
            let reachedScheduledReset: Bool = {
                if let prevReset = prevWindow.resetsAt, now >= prevReset.addingTimeInterval(-120) {
                    return true
                }
                if let prevReset = prevWindow.resetsAt, let currReset = window.resetsAt {
                    return currReset.timeIntervalSince(prevReset) > 600
                }
                return false
            }()

            let classification: PersonalResetClassification
            let summary: String
            var correlatedID: String?

            if reachedScheduledReset {
                classification = .scheduledRefill
                summary = "\(window.label) window refilled on schedule (\(prevWindow.remainingPercent)% → \(window.remainingPercent)% remaining)."
            } else if bankedDropped {
                classification = .bankedCreditRedeemed
                summary = "\(window.label) allowance refreshed after a banked reset count drop (\(prevWindow.remainingPercent)% → \(window.remainingPercent)% remaining)."
            } else if let global = recentGlobalReset {
                classification = .correlatedGlobalReset
                correlatedID = global.canonicalIdentity
                summary = "\(window.label) allowance refreshed (\(prevWindow.remainingPercent)% → \(window.remainingPercent)% remaining), matching a recent reported global reset."
            } else if drop >= 15 {
                classification = .unexpectedRefresh
                summary = "\(window.label) allowance refreshed early (\(prevWindow.remainingPercent)% → \(window.remainingPercent)% remaining) with no matching public report."
            } else {
                classification = .ambiguousChange
                summary = "\(window.label) usage changed (\(prevWindow.remainingPercent)% → \(window.remainingPercent)% remaining)."
            }

            events.append(
                PersonalResetEvent(
                    id: "win-\(window.id)-\(Int(now.timeIntervalSince1970))",
                    detectedAt: now,
                    classification: classification,
                    windowLabel: window.label,
                    previousUsedPercent: prevWindow.usedPercent,
                    newUsedPercent: window.usedPercent,
                    summary: summary,
                    correlatedPublicEventID: correlatedID
                )
            )
        }

        return events
    }
}
