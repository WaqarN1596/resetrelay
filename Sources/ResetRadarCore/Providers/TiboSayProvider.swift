import Foundation

/// Secondary data provider: https://tibosay.com/
/// Provides independent `oracle` forecast (6h/24h), Tibo `radar` posts with AI classification,
/// reset history, and OpenAI service status mirror.
public struct TiboSayProvider: ResetDataProvider {
    public let id: ProviderID = .tiboSay
    public let capabilities: ProviderCapabilities = [.forecast, .resetHistory, .announcements, .serviceStatus]

    private let statusURL = URL(string: "https://tibosay.com/api/codex/v1/status")!
    private let resetsURL = URL(string: "https://tibosay.com/api/codex/v1/resets")!

    public init() {}

    public func fetch(using client: HTTPFetching, includeHistory: Bool = false, now: Date = Date()) async throws -> ProviderFetchResult {
        async let statusReq = client.get(url: statusURL, timeout: 12)
        async let resetsReq: HTTPFetchResponse? = includeHistory ? (try? client.get(url: resetsURL, timeout: 12)) : nil

        let statusResp = try await statusReq
        let resetsResp = await resetsReq

        if statusResp.contentUnchanged && (!includeHistory || (resetsResp?.contentUnchanged ?? true)) {
            return ProviderFetchResult(
                provider: id,
                fetchedAt: now,
                httpStatus: statusResp.statusCode,
                usedCachedCopy: statusResp.fromNotModifiedCache,
                contentUnchanged: true,
                fetchedFullHistory: includeHistory
            )
        }

        let statusOutput = try Self.parseStatus(data: statusResp.data, now: now)
        let historyEvents = (try? resetsResp.flatMap { try Self.parseResets(data: $0.data, now: now) }) ?? []

        var allEvents = historyEvents
        if let latest = statusOutput.latestResetEvent,
           !allEvents.contains(where: { $0.canonicalIdentity == latest.canonicalIdentity }) {
            allEvents.insert(latest, at: 0)
        }
        if let scheduled = statusOutput.scheduledResetEvent,
           !allEvents.contains(where: { $0.canonicalIdentity == scheduled.canonicalIdentity }) {
            allEvents.insert(scheduled, at: 0)
        }

        return ProviderFetchResult(
            provider: id,
            fetchedAt: now,
            forecast: statusOutput.forecast,
            events: allEvents,
            signals: statusOutput.signals,
            serviceStatusDescription: statusOutput.serviceStatusDescription,
            hasActiveIncident: statusOutput.hasActiveIncident,
            activeIncidentSummary: statusOutput.activeIncidentSummary,
            httpStatus: statusResp.statusCode,
            usedCachedCopy: statusResp.fromNotModifiedCache,
            lastContentUpdatedAt: statusOutput.forecast?.updatedAt,
            schemaValid: statusOutput.forecast != nil || statusOutput.latestResetEvent != nil,
            contentUnchanged: false,
            fetchedFullHistory: includeHistory && resetsResp != nil
        )
    }

    public struct StatusParseOutput: Sendable {
        public let forecast: ResetForecast?
        public let latestResetEvent: ResetEvent?
        public let scheduledResetEvent: ResetEvent?
        public let signals: [ResetSignal]
        public let serviceStatusDescription: String?
        public let hasActiveIncident: Bool
        public let activeIncidentSummary: String?
    }

    public static func parseStatus(data: Data, now: Date = Date()) throws -> StatusParseOutput {
        let dto = try JSONDecoder().decode(TSStatusEnvelopeDTO.self, from: data)
        let d = dto.data

        var forecast: ResetForecast?
        if let oracle = d?.oracle {
            let updatedAt = DateParsing.parseUTC(oracle.updatedAt ?? dto.meta?.generated_at) ?? now
            forecast = ResetForecast(
                provider: .tiboSay,
                scope: .providerEstimate,
                updatedAt: updatedAt,
                probability24h: oracle.chance24h.map { $0 / 100.0 },
                probability48h: nil,
                probability6h: oracle.chance6h.map { $0 / 100.0 },
                confidence: nil,
                mode: oracle.mode,
                methodologyNote: oracle.reasoningEn,
                cadenceDays: d?.stats?.avg_interval_days
            )
        }

        let latestEvent = d?.latest_reset.flatMap { mapResetDTO($0, now: now) }
        let scheduledEvent = d?.scheduled_reset.flatMap { mapResetDTO($0, forceScheduled: true, now: now) }

        let signals: [ResetSignal] = (d?.radar ?? []).compactMap { item in
            guard let id = item.id,
                  let ts = DateParsing.parseUTC(item.postedAt) else {
                return nil
            }
            let text = TextSanitizer.clean(item.tweetText ?? item.aiSummaryEn ?? "")
            let category = (item.aiCategory ?? "").lowercased()
            let classification: EventClassification
            let annStatus: AnnouncementStatus
            switch category {
            case "regular_reset":
                classification = .resetConfirmed
                annStatus = .completed
            case "banked_reset":
                classification = .bankedResetAvailable
                annStatus = .completed
            case "scheduled_reset":
                classification = .officialAnnouncement
                annStatus = .announced
            case "reset_hint":
                classification = .officialHint
                annStatus = .hinted
            case "chatter":
                classification = .unrelated
                annStatus = .none
            default:
                classification = EventClassifier.classify(text: text, fallbackHint: (item.resetHintScore ?? 0) >= 65)
                annStatus = classification == .officialHint ? .hinted : .none
            }

            let urlStr = TextSanitizer.safeExternalURL(item.tweetUrl)?.absoluteString
            let postID = TextSanitizer.extractXPostID(from: item.tweetUrl) ?? (id.allSatisfy(\.isNumber) ? id : nil)
            let deadline = DateParsing.parseUTC(item.scheduledForUtc)
            let timing = AnnouncementTimingResolver.resolve(
                text: text,
                postTimestamp: ts,
                providerDeadline: deadline
            )

            return ResetSignal(
                id: "ts-radar-\(id)",
                originalPostID: postID,
                author: "@thsottiaux",
                timestamp: ts,
                text: text,
                sourceURL: urlStr,
                provider: .tiboSay,
                classification: classification,
                announcementStatus: annStatus,
                expectedDeadline: timing.expirationDeadline,
                timingPrecision: timing.precision,
                scheduledTime: timing.scheduledAt,
                expectedDateLabel: timing.expectedDateLabel,
                expectedWindowLabel: timing.expectedWindowLabel
            )
        }

        let indicator = (d?.official_status?.indicator ?? "none").lowercased()
        let stateStr = (d?.official_status?.state ?? "operational").lowercased()
        let incidentCount = d?.official_status?.activeIncidents?.count ?? 0
        let hasIncident = incidentCount > 0 || (indicator != "none" && !indicator.isEmpty) || (stateStr != "operational" && !stateStr.isEmpty)
        let incidentSummary: String? = hasIncident ? (d?.official_status?.description ?? "OpenAI Codex service incident reported") : nil

        return StatusParseOutput(
            forecast: forecast,
            latestResetEvent: latestEvent,
            scheduledResetEvent: scheduledEvent,
            signals: signals,
            serviceStatusDescription: d?.official_status?.description,
            hasActiveIncident: hasIncident,
            activeIncidentSummary: incidentSummary
        )
    }

    public static func parseResets(data: Data, now: Date = Date()) throws -> [ResetEvent] {
        let dto = try JSONDecoder().decode(TSResetsEnvelopeDTO.self, from: data)
        return (dto.data ?? []).compactMap { mapResetDTO($0, now: now) }
    }

    private static func mapResetDTO(_ item: TSResetDTO, forceScheduled: Bool = false, now: Date) -> ResetEvent? {
        guard let id = item.id,
              let ts = DateParsing.parseUTC(item.announced_at) else {
            return nil
        }
        let typeLower = (item.reset_type ?? "").lowercased()
        let isBanked = typeLower.contains("bank")
        let statusLower = (item.status ?? "").lowercased()
        let scheduledFor = DateParsing.parseUTC(item.scheduled_for)

        let classification: EventClassification
        let annStatus: AnnouncementStatus
        if forceScheduled || statusLower == "scheduled" || statusLower == "announced" {
            classification = isBanked ? .bankedResetAnnounced : .officialAnnouncement
            annStatus = .announced
        } else if statusLower == "rolling_out" || statusLower == "propagating" {
            classification = .resetPropagating
            annStatus = .propagating
        } else {
            classification = isBanked ? .bankedResetAvailable : .resetConfirmed
            annStatus = .completed
        }

        let summary = TextSanitizer.clean(item.text ?? "Reset reported by tibosay.com")
        let urlStr = TextSanitizer.safeExternalURL(item.source?.url)?.absoluteString
        let postID = TextSanitizer.extractXPostID(from: urlStr) ?? (id.allSatisfy(\.isNumber) ? id : nil)
        let timing = AnnouncementTimingResolver.resolve(
            text: summary,
            postTimestamp: ts,
            providerDeadline: scheduledFor
        )
        let dk: DeadlineKind? = timing.precision == .exactTime ? .exactTime : (timing.precision == .approximateWindow ? .estimatedWindow : (timing.expirationDeadline != nil ? .deadline : nil))

        return ResetEvent(
            id: "ts-\(id)",
            originalPostID: postID,
            sourceURL: urlStr,
            provider: .tiboSay,
            eventTimestamp: ts,
            fetchedAt: now,
            classification: classification,
            resetType: isBanked ? .banked : .regular,
            announcementStatus: annStatus,
            evidenceQuality: urlStr != nil ? .primaryOfficial : .providerReported,
            summary: summary,
            author: item.source?.author.map { $0.hasPrefix("@") ? $0 : "@\($0)" } ?? "@thsottiaux",
            expectedDeadline: timing.expirationDeadline,
            deadlineKind: dk,
            timingPrecision: timing.precision,
            scheduledTime: timing.scheduledAt,
            expectedDateLabel: timing.expectedDateLabel,
            expectedWindowLabel: timing.expectedWindowLabel
        )
    }
}

private struct TSStatusEnvelopeDTO: Decodable {
    let data: TSStatusDataDTO?
    let meta: TSMetaDTO?
}

private struct TSMetaDTO: Decodable {
    let generated_at: String?
}

private struct TSStatusDataDTO: Decodable {
    let latest_reset: TSResetDTO?
    let scheduled_reset: TSResetDTO?
    let stats: TSStatsDTO?
    let oracle: TSOracleDTO?
    let radar: [TSRadarItemDTO]?
    let official_status: TSOfficialStatusDTO?
}

private struct TSStatsDTO: Decodable {
    let avg_interval_days: Double?
}

private struct TSOracleDTO: Decodable {
    let chance6h: Double?
    let chance24h: Double?
    let mode: String?
    let reasoningEn: String?
    let updatedAt: String?
}

private struct TSRadarItemDTO: Decodable {
    let id: String?
    let postedAt: String?
    let scheduledForUtc: String?
    let tweetText: String?
    let aiSummaryEn: String?
    let tweetUrl: String?
    let aiCategory: String?
    let resetHintScore: Double?
}

private struct TSOfficialStatusDTO: Decodable {
    let state: String?
    let indicator: String?
    let description: String?
    let activeIncidents: [TSIncidentDTO]?

    struct TSIncidentDTO: Decodable {
        let name: String?
    }
}

private struct TSResetsEnvelopeDTO: Decodable {
    let data: [TSResetDTO]?
}

private struct TSResetDTO: Decodable {
    let id: String?
    let reset_type: String?
    let status: String?
    let announced_at: String?
    let scheduled_for: String?
    let text: String?
    let source: TSSourceDTO?

    struct TSSourceDTO: Decodable {
        let author: String?
        let url: String?
    }
}
