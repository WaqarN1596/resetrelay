import Foundation

public struct DeduplicationResult: Sendable {
    public let events: [ResetEvent]
    public let disagreements: [String]
}

public enum EventDeduplicator {
    /// Deduplicates events reported by multiple providers so the same underlying X post
    /// or event cluster counts as a single piece of evidence with corroborating providers.
    public static func deduplicate(_ input: [ResetEvent]) -> DeduplicationResult {
        var clusters: [[ResetEvent]] = []

        // Sort newest first, preferring higher severity and primary provider
        let sorted = input.sorted { lhs, rhs in
            if abs(lhs.eventTimestamp.timeIntervalSince(rhs.eventTimestamp)) > 1 {
                return lhs.eventTimestamp > rhs.eventTimestamp
            }
            if lhs.provider.isPrimary != rhs.provider.isPrimary {
                return lhs.provider.isPrimary
            }
            return lhs.classification.severityRank > rhs.classification.severityRank
        }

        for event in sorted {
            if let idx = clusters.firstIndex(where: { group in
                group.contains(where: { isSameUnderlyingEvent($0, event) })
            }) {
                clusters[idx].append(event)
            } else {
                clusters.append([event])
            }
        }

        var mergedEvents: [ResetEvent] = []
        var disagreements: [String] = []

        for group in clusters {
            let merged = mergeCluster(group, disagreements: &disagreements)
            mergedEvents.append(merged)
        }

        mergedEvents.sort { $0.eventTimestamp > $1.eventTimestamp }
        return DeduplicationResult(events: mergedEvents, disagreements: disagreements)
    }

    private static func isSameUnderlyingEvent(_ a: ResetEvent, _ b: ResetEvent) -> Bool {
        // 1. Match by canonical X post ID
        if let idA = a.originalPostID, let idB = b.originalPostID, !idA.isEmpty, idA == idB {
            return true
        }
        // 2. Match by canonical normalized URL (only if within 36h to guard against recycled daily pages)
        if let urlA = a.sourceURL?.lowercased(), let urlB = b.sourceURL?.lowercased(),
           !urlA.isEmpty, urlA == urlB,
           abs(a.eventTimestamp.timeIntervalSince(b.eventTimestamp)) <= 36 * 3600 {
            return true
        }
        // 3. Tight time-window clustering for same reset type across different providers
        // (e.g. operator observation at 00:02Z vs announcement tweet at 00:05Z)
        if a.provider != b.provider && a.resetType == b.resetType {
            let delta = abs(a.eventTimestamp.timeIntervalSince(b.eventTimestamp))
            if delta <= 30 * 60 { // 30 minutes
                return true
            }
        }
        return false
    }

    private static func mergeCluster(_ group: [ResetEvent], disagreements: inout [String]) -> ResetEvent {
        // Prefer primary provider, then highest evidence quality, then highest classification severity
        let ordered = group.sorted { a, b in
            if a.provider.isPrimary != b.provider.isPrimary {
                return a.provider.isPrimary
            }
            if a.classification.severityRank != b.classification.severityRank {
                return a.classification.severityRank > b.classification.severityRank
            }
            return a.eventTimestamp > b.eventTimestamp
        }

        let base = ordered[0]
        var providers: [ProviderID] = []
        var plans: Set<String> = Set(base.applicablePlans)
        var excluded: Set<String> = Set(base.excludedPlans)
        var bestClassification = base.classification
        var bestStatus = base.announcementStatus
        var bestDeadline = base.expectedDeadline
        var bestDeadlineKind = base.deadlineKind
        var bestPrecision = base.timingPrecision
        var bestScheduledTime = base.scheduledTime
        var bestDateLabel = base.expectedDateLabel
        var bestWindowLabel = base.expectedWindowLabel
        var bestExpiration = base.bankedExpiration
        var bestSummary = base.summary
        var bestURL = base.sourceURL
        var bestPostID = base.originalPostID

        var classificationsSeen: Set<EventClassification> = []

        func precisionRank(_ p: TimingPrecision?) -> Int {
            switch p {
            case .exactTime: return 3
            case .approximateWindow: return 2
            case .dateOnly: return 1
            case .unspecified, .none: return 0
            }
        }

        for item in ordered {
            if !providers.contains(item.provider) {
                providers.append(item.provider)
            }
            plans.formUnion(item.applicablePlans)
            excluded.formUnion(item.excludedPlans)
            classificationsSeen.insert(item.classification)

            if item.classification.severityRank > bestClassification.severityRank {
                bestClassification = item.classification
                bestStatus = item.announcementStatus
            }
            if bestDeadline == nil { bestDeadline = item.expectedDeadline }
            if bestDeadlineKind == nil { bestDeadlineKind = item.deadlineKind }
            if precisionRank(item.timingPrecision) > precisionRank(bestPrecision) {
                bestPrecision = item.timingPrecision
                bestScheduledTime = item.scheduledTime
                bestDateLabel = item.expectedDateLabel
                bestWindowLabel = item.expectedWindowLabel
                bestDeadlineKind = item.deadlineKind
            } else if bestDateLabel == nil && item.expectedDateLabel != nil {
                bestDateLabel = item.expectedDateLabel
            }
            if bestExpiration == nil { bestExpiration = item.bankedExpiration }
            if bestSummary.isEmpty && !item.summary.isEmpty { bestSummary = item.summary }
            if bestURL == nil { bestURL = item.sourceURL }
            if bestPostID == nil { bestPostID = item.originalPostID }
        }

        var localDisagreement: String?
        let hasCompleted = classificationsSeen.contains(.resetConfirmed) || classificationsSeen.contains(.bankedResetAvailable)
        let hasPending = classificationsSeen.contains(.officialAnnouncement) || classificationsSeen.contains(.resetPropagating)
        if hasCompleted && hasPending && providers.count > 1 {
            let msg = "Providers disagree on status for \(DateParsing.localDateTimeString(base.eventTimestamp)) event (reported both pending and completed)."
            localDisagreement = msg
            disagreements.append(msg)
        }

        return ResetEvent(
            id: base.id,
            originalPostID: bestPostID,
            sourceURL: bestURL,
            provider: base.provider,
            corroboratingProviders: providers,
            eventTimestamp: base.eventTimestamp,
            fetchedAt: base.fetchedAt,
            classification: bestClassification,
            resetType: base.resetType,
            announcementStatus: bestStatus,
            evidenceQuality: base.evidenceQuality,
            summary: bestSummary,
            author: base.author,
            applicablePlans: Array(plans).sorted(),
            excludedPlans: Array(excluded).sorted(),
            expectedDeadline: bestDeadline,
            deadlineKind: bestDeadlineKind,
            timingPrecision: bestPrecision,
            scheduledTime: bestScheduledTime,
            expectedDateLabel: bestDateLabel,
            expectedWindowLabel: bestWindowLabel,
            bankedExpiration: bestExpiration,
            providerDisagreement: localDisagreement
        )
    }

    public static func deduplicateSignals(_ signals: [ResetSignal]) -> [ResetSignal] {
        var seen: Set<String> = []
        var result: [ResetSignal] = []
        let sorted = signals.sorted { a, b in
            if a.timestamp != b.timestamp { return a.timestamp > b.timestamp }
            if a.provider.isPrimary != b.provider.isPrimary { return a.provider.isPrimary }
            let aHasTiming = a.timingPrecision != nil
            let bHasTiming = b.timingPrecision != nil
            if aHasTiming != bHasTiming { return aHasTiming }
            return false
        }
        for signal in sorted {
            let key: String
            if let postID = signal.originalPostID, !postID.isEmpty {
                key = "x:\(postID)"
            } else if let url = signal.sourceURL, let extracted = TextSanitizer.extractXPostID(from: url) {
                key = "x:\(extracted)"
            } else {
                key = "s:\(signal.timestamp.timeIntervalSince1970):\(signal.text.prefix(40))"
            }
            if seen.insert(key).inserted {
                result.append(signal)
            }
        }
        return result
    }
}
