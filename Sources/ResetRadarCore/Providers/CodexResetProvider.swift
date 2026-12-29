import Foundation

/// Primary data provider: https://codex-reset.com/
/// Requires visible attribution ("Data: codex-reset.com"), identifying User-Agent,
/// and polling no more than once every 60 seconds.
public struct CodexResetProvider: ResetDataProvider {
    public let id: ProviderID = .codexReset
    public let capabilities: ProviderCapabilities = [.forecast, .resetHistory, .announcements, .serviceStatus]

    private let forecastURL = URL(string: "https://codex-reset.com/api/forecast")!
    private let timelineURL = URL(string: "https://codex-reset.com/api/timeline")!
    private let feedURL = URL(string: "https://codex-reset.com/api/feed")!

    public init() {}

    public func fetch(using client: HTTPFetching, includeHistory: Bool = false, now: Date = Date()) async throws -> ProviderFetchResult {
        async let forecastReq = client.get(url: forecastURL, timeout: 12)
        async let feedReq = client.get(url: feedURL, timeout: 12)
        async let timelineReq: HTTPFetchResponse? = includeHistory ? (try? client.get(url: timelineURL, timeout: 12)) : nil

        let forecastResp = try await forecastReq
        let feedResp = try? await feedReq
        let timelineResp = await timelineReq

        let bothUnchanged = forecastResp.contentUnchanged
            && (feedResp?.contentUnchanged ?? true)
            && (!includeHistory || (timelineResp?.contentUnchanged ?? true))

        if bothUnchanged {
            return ProviderFetchResult(
                provider: id,
                fetchedAt: now,
                httpStatus: forecastResp.statusCode,
                usedCachedCopy: forecastResp.fromNotModifiedCache,
                contentUnchanged: true,
                fetchedFullHistory: includeHistory
            )
        }

        let parsedForecast = try Self.parseForecast(data: forecastResp.data, now: now)
        let timelineEvents = (try? timelineResp.flatMap { try Self.parseTimeline(data: $0.data, now: now) }) ?? []
        let feedOutput = try? feedResp.flatMap { try Self.parseFeedWithMeta(data: $0.data, now: now) }
        let feedSignals = feedOutput?.signals ?? []
        let feedStale = feedOutput?.stale ?? false

        var allEvents = timelineEvents
        if let alertEvent = parsedForecast.latestAlertEvent {
            if !allEvents.contains(where: { $0.canonicalIdentity == alertEvent.canonicalIdentity }) {
                allEvents.insert(alertEvent, at: 0)
            }
        }
        if let officialEvent = parsedForecast.officialSignalEvent {
            if !allEvents.contains(where: { $0.canonicalIdentity == officialEvent.canonicalIdentity }) {
                allEvents.insert(officialEvent, at: 0)
            }
        }

        var mergedSignals = feedSignals
        if let officialSig = parsedForecast.officialSignal,
           !mergedSignals.contains(where: { $0.canonicalIdentity == officialSig.canonicalIdentity }) {
            mergedSignals.insert(officialSig, at: 0)
        }

        let checkedAt = DateParsing.parseUTC(forecastResp.headers["x-published-checked-at"]) ?? parsedForecast.forecast?.updatedAt
        let forecastIsValid = parsedForecast.forecast != nil

        return ProviderFetchResult(
            provider: id,
            fetchedAt: now,
            forecast: parsedForecast.forecast,
            globalOnlyForecast: parsedForecast.globalOnlyForecast,
            events: allEvents,
            signals: mergedSignals,
            serviceStatusDescription: nil,
            httpStatus: forecastResp.statusCode,
            usedCachedCopy: forecastResp.fromNotModifiedCache,
            providerReportedStale: feedStale,
            lastContentUpdatedAt: checkedAt,
            schemaValid: forecastIsValid,
            contentUnchanged: false,
            fetchedFullHistory: includeHistory && timelineResp != nil
        )
    }

    // MARK: - Parsers (public static for unit tests)

    public struct ForecastParseOutput: Sendable {
        /// Primary forecast displayed by default: prefers `reset_outlook` (global or new banked reset),
        /// matching codex-reset.com's website. Falls back cleanly to top-level global-only model if absent.
        public let forecast: ResetForecast?
        /// Preserved top-level global-only reset forecast (strictly separate fields, never mixed).
        public let globalOnlyForecast: ResetForecast?
        public let latestAlertEvent: ResetEvent?
        public let officialSignalEvent: ResetEvent?
        public let officialSignal: ResetSignal?
    }

    public static func parseForecast(data: Data, now: Date = Date()) throws -> ForecastParseOutput {
        let dto = try JSONDecoder().decode(CRForecastDTO.self, from: data)

        // 1. Top-level global-only model (strictly its own fields)
        let topUpdatedAt = DateParsing.parseUTC(dto.updated_at) ?? now
        let topP24: Double? = dto.probabilities?.rounded_24h.map { $0 / 100.0 }
            ?? dto.probabilities?.raw_24h
            ?? dto.probabilities?.model_24h.map { $0 / 100.0 }
        let topP48: Double? = dto.probabilities?.rounded_48h.map { $0 / 100.0 }
            ?? dto.probabilities?.raw_48h
            ?? dto.probabilities?.model_48h.map { $0 / 100.0 }
        let topWindow: String?
        if let start = dto.time_window?.start_hour, let end = dto.time_window?.end_hour {
            topWindow = DateParsing.localWindowFromUTCHours(startHourUTC: start, endHourUTC: end)
        } else {
            topWindow = dto.time_window?.label.map { "\($0) UTC" }
        }
        let globalOnly = ResetForecast(
            provider: .codexReset,
            scope: .globalOnly,
            modelVersion: "global-only",
            updatedAt: topUpdatedAt,
            probability24h: topP24,
            probability48h: topP48,
            probability6h: nil,
            lower24h: dto.probabilities?.range_24h?.lower,
            upper24h: dto.probabilities?.range_24h?.upper,
            confidence: dto.confidence,
            mode: dto.mode,
            methodologyNote: dto.confidence_note,
            timeWindowLabel: topWindow,
            cadenceDays: dto.cadence?.recent_median_days
        )

        // 2. Combined `reset_outlook` model (global or new banked reset — matches codex-reset.com website)
        var combined: ResetForecast?
        if let ro = dto.reset_outlook, ro.probabilities != nil {
            let roUpdatedAt = DateParsing.parseUTC(ro.updated_at) ?? topUpdatedAt
            let roP24: Double? = ro.probabilities?.rounded_24h.map { $0 / 100.0 }
                ?? ro.probabilities?.raw_24h
                ?? ro.probabilities?.model_24h.map { $0 / 100.0 }
            let roP48: Double? = ro.probabilities?.rounded_48h.map { $0 / 100.0 }
                ?? ro.probabilities?.raw_48h
                ?? ro.probabilities?.model_48h.map { $0 / 100.0 }
            let roWindow: String?
            if let start = ro.time_window?.start_hour, let end = ro.time_window?.end_hour {
                roWindow = DateParsing.localWindowFromUTCHours(startHourUTC: start, endHourUTC: end)
            } else {
                roWindow = ro.time_window?.label.map { "\($0) UTC" }
            }
            let scope: ForecastScope = (ro.scope == "global_or_new_banked" || ro.scope == nil) ? .globalOrBanked : .globalOnly
            combined = ResetForecast(
                provider: .codexReset,
                scope: scope,
                modelVersion: ro.version,
                updatedAt: roUpdatedAt,
                probability24h: roP24,
                probability48h: roP48,
                probability6h: nil,
                lower24h: ro.probabilities?.range_24h?.lower,
                upper24h: ro.probabilities?.range_24h?.upper,
                confidence: ro.confidence,
                mode: ro.mode,
                methodologyNote: "Combined global or new banked reset outlook (codex-reset.com)",
                timeWindowLabel: roWindow,
                cadenceDays: ro.pace?.days
            )
        }

        let primary = combined ?? globalOnly

        var alertEvent: ResetEvent?
        if let alert = dto.latest_alert,
           let eventID = alert.id,
           let ts = DateParsing.parseUTC(alert.observed_at ?? alert.confirmed_at ?? alert.source_at) {
            let stateLower = (alert.state ?? "").lowercased()
            let kindLower = (alert.kind ?? "").lowercased()
            let isBanked = kindLower.contains("bank") || kindLower.contains("credit")

            let classification: EventClassification
            let annStatus: AnnouncementStatus
            if isBanked {
                classification = stateLower.contains("confirm") || stateLower.contains("avail") ? .bankedResetAvailable : .bankedResetAnnounced
                annStatus = stateLower.contains("confirm") ? .completed : .announced
            } else if stateLower.contains("confirm") {
                classification = .resetConfirmed
                annStatus = .completed
            } else if stateLower.contains("roll") || stateLower.contains("propagat") {
                classification = .resetPropagating
                annStatus = .propagating
            } else if stateLower.contains("initiat") {
                classification = .resetInitiated
                annStatus = .initiated
            } else if stateLower.contains("announc") || stateLower.contains("official") {
                classification = .officialAnnouncement
                annStatus = .announced
            } else if stateLower.contains("watch") || stateLower.contains("hint") || stateLower.contains("tease") {
                classification = .officialHint
                annStatus = .hinted
            } else {
                classification = .communityReport
                annStatus = .none
            }

            let evidence: EvidenceQuality
            switch (alert.confirmation_source ?? "").lowercased() {
            case "operator_observed": evidence = .operatorObserved
            case "official", "x_post": evidence = .primaryOfficial
            default: evidence = .providerReported
            }

            let summary = TextSanitizer.clean(alert.observation_message ?? alert.summary ?? "Reset event reported")
            let urlStr = TextSanitizer.safeExternalURL(alert.confirmation_url ?? alert.url)?.absoluteString
            let postID = TextSanitizer.extractXPostID(from: alert.url) ?? (eventID.allSatisfy(\.isNumber) ? eventID : nil)

            alertEvent = ResetEvent(
                id: "cr-alert-\(eventID)",
                originalPostID: postID,
                sourceURL: urlStr,
                provider: .codexReset,
                eventTimestamp: ts,
                fetchedAt: now,
                classification: classification,
                resetType: isBanked ? .banked : .regular,
                announcementStatus: annStatus,
                evidenceQuality: evidence,
                summary: summary,
                author: "@thsottiaux"
            )
        }

        // 3. Official signal inside /api/forecast (authoritative active announcement/hint,
        // prevents inconsistency when /api/feed or /api/timeline lags behind /api/forecast)
        var officialSignalEvent: ResetEvent?
        var officialSignal: ResetSignal?
        if let sig = dto.official_signal,
           let sigID = sig.tweet_id,
           let sigTS = DateParsing.parseUTC(sig.at) {
            let summary = TextSanitizer.clean(sig.summary ?? "")
            let urlStr = TextSanitizer.safeExternalURL(sig.url)?.absoluteString
            let postID = TextSanitizer.extractXPostID(from: sig.url) ?? (sigID.allSatisfy(\.isNumber) ? sigID : nil)
            let sigType = (sig.signal_type ?? "").lowercased()
            let classification: EventClassification
            let annStatus: AnnouncementStatus
            if sigType.contains("commitment") || sigType.contains("announc") || sigType.contains("scheduled") {
                classification = .officialAnnouncement
                annStatus = .announced
            } else {
                let classified = EventClassifier.classify(text: summary, fallbackHint: true)
                classification = classified == .unrelated ? .officialHint : classified
                annStatus = classification == .officialAnnouncement ? .announced : .hinted
            }
            let providerDeadline = DateParsing.parseUTC(sig.window?.target_at ?? sig.window?.end_at)
            let timing = AnnouncementTimingResolver.resolve(
                text: summary,
                postTimestamp: sigTS,
                providerDeadline: providerDeadline,
                providerTimeZoneID: sig.window?.time_zone,
                providerWindowLabel: sig.window?.label
            )
            let dk: DeadlineKind? = timing.precision == .exactTime ? .exactTime : (timing.precision == .approximateWindow ? .estimatedWindow : (timing.expirationDeadline != nil ? .deadline : nil))

            officialSignalEvent = ResetEvent(
                id: "cr-official-\(sigID)",
                originalPostID: postID,
                sourceURL: urlStr,
                provider: .codexReset,
                eventTimestamp: sigTS,
                fetchedAt: now,
                classification: classification,
                resetType: .regular,
                announcementStatus: annStatus,
                evidenceQuality: .primaryOfficial,
                summary: summary,
                author: "@thsottiaux",
                expectedDeadline: timing.expirationDeadline,
                deadlineKind: dk,
                timingPrecision: timing.precision,
                scheduledTime: timing.scheduledAt,
                expectedDateLabel: timing.expectedDateLabel,
                expectedWindowLabel: timing.expectedWindowLabel
            )
            officialSignal = ResetSignal(
                id: "cr-official-sig-\(sigID)",
                originalPostID: postID,
                author: "@thsottiaux",
                timestamp: sigTS,
                text: summary,
                sourceURL: urlStr,
                provider: .codexReset,
                classification: classification,
                announcementStatus: annStatus,
                expectedDeadline: timing.expirationDeadline,
                timingPrecision: timing.precision,
                scheduledTime: timing.scheduledAt,
                expectedDateLabel: timing.expectedDateLabel,
                expectedWindowLabel: timing.expectedWindowLabel
            )
        }

        return ForecastParseOutput(
            forecast: primary,
            globalOnlyForecast: globalOnly,
            latestAlertEvent: alertEvent,
            officialSignalEvent: officialSignalEvent,
            officialSignal: officialSignal
        )
    }

    public static func parseTimeline(data: Data, now: Date = Date()) throws -> [ResetEvent] {
        let dto = try JSONDecoder().decode(CRTimelineDTO.self, from: data)
        return (dto.events ?? []).compactMap { ev in
            guard let id = ev.id,
                  let ts = DateParsing.parseUTC(ev.observed_at ?? ev.effective_at ?? ev.announced_at ?? ev.date) else {
                return nil
            }
            let summary = TextSanitizer.clean(ev.summary ?? ev.text ?? "")
            let urlStr = TextSanitizer.safeExternalURL(ev.url)?.absoluteString
            let postID = TextSanitizer.extractXPostID(from: ev.url) ?? (id.allSatisfy(\.isNumber) ? id : nil)

            let group = (ev.group ?? "").lowercased()
            let kind = (ev.reset_kind ?? "").lowercased()
            let type = (ev.type ?? "").lowercased()
            let tags = Set((ev.reason_tags ?? []).map { $0.lowercased() })
            let confirmed = ev.confirmed ?? false
            let annState = (ev.announcement_state ?? "").lowercased()

            let resetType: ResetType
            let classification: EventClassification
            let annStatus: AnnouncementStatus

            if group == "credits" || type == "credits" || kind == "banked" || tags.contains("banked") {
                resetType = .banked
                let bankedState = (ev.banked_state ?? "").lowercased()
                if bankedState == "online" || bankedState == "available" || confirmed {
                    classification = .bankedResetAvailable
                    annStatus = .completed
                } else {
                    classification = .bankedResetAnnounced
                    annStatus = .announced
                }
            } else if group == "limit" || type == "limit" || type == "policy" {
                resetType = .limitChange
                classification = .permanentLimitChange
                annStatus = .none
            } else {
                resetType = .regular
                if confirmed || (ev.observation_result ?? "").lowercased() == "confirmed" {
                    classification = .resetConfirmed
                    annStatus = .completed
                } else if annState == "announced" {
                    classification = .officialAnnouncement
                    annStatus = .announced
                } else {
                    classification = EventClassifier.classify(text: summary, fallbackHint: false)
                    annStatus = classification == .resetConfirmed ? .completed : (classification == .officialAnnouncement ? .announced : .none)
                }
            }

            let evidence: EvidenceQuality
            switch (ev.source ?? "").lowercased() {
            case "operator-observed": evidence = .operatorObserved
            case "official", "live": evidence = .primaryOfficial
            default: evidence = .providerReported
            }

            let audience = (ev.audience ?? []).map { $0.lowercased() }.filter { $0 != "codex" }

            return ResetEvent(
                id: "cr-\(id)",
                originalPostID: postID,
                sourceURL: urlStr,
                provider: .codexReset,
                eventTimestamp: ts,
                fetchedAt: now,
                classification: classification,
                resetType: resetType,
                announcementStatus: annStatus,
                evidenceQuality: evidence,
                summary: summary,
                author: "@thsottiaux",
                applicablePlans: audience
            )
        }
    }

    public struct FeedParseOutput: Sendable {
        public let signals: [ResetSignal]
        public let stale: Bool
    }

    public static func parseFeed(data: Data, now: Date = Date()) throws -> [ResetSignal] {
        try parseFeedWithMeta(data: data, now: now).signals
    }

    public static func parseFeedWithMeta(data: Data, now: Date = Date()) throws -> FeedParseOutput {
        let dto = try JSONDecoder().decode(CRFeedDTO.self, from: data)
        let signals: [ResetSignal] = (dto.tweets ?? []).compactMap { tweet in
            guard let id = tweet.id,
                  let ts = DateParsing.parseUTC(tweet.at ?? tweet.declared_at ?? tweet.inferred_at) else {
                return nil
            }
            let text = TextSanitizer.clean(tweet.text)
            let kind = (tweet.kind ?? "").lowercased()
            let lane = (tweet.tibo_lane ?? "").lowercased()
            let explicitClaim = tweet.explicit_reset_claim ?? false

            let classification: EventClassification
            if kind == "other" && !explicitClaim && lane != "reset_related" {
                classification = .unrelated
            } else if kind == "limits" {
                classification = .permanentLimitChange
            } else if kind == "signal" || kind == "candidate" || explicitClaim || lane == "reset_related" {
                classification = EventClassifier.classify(text: text, fallbackHint: kind == "signal" || explicitClaim)
            } else {
                classification = EventClassifier.classify(text: text, fallbackHint: false)
            }

            let annStatus: AnnouncementStatus
            switch classification {
            case .officialHint: annStatus = .hinted
            case .officialAnnouncement: annStatus = .announced
            case .resetInitiated: annStatus = .initiated
            case .resetPropagating: annStatus = .propagating
            case .resetConfirmed: annStatus = .completed
            case .bankedResetAnnounced, .bankedResetAvailable: annStatus = .announced
            default: annStatus = .none
            }

            let urlStr = TextSanitizer.safeExternalURL(tweet.url)?.absoluteString
            let postID = TextSanitizer.extractXPostID(from: tweet.url) ?? (id.allSatisfy(\.isNumber) ? id : nil)

            return ResetSignal(
                id: "cr-tweet-\(id)",
                originalPostID: postID,
                author: "@thsottiaux",
                timestamp: ts,
                text: text,
                sourceURL: urlStr,
                provider: .codexReset,
                classification: classification,
                announcementStatus: annStatus
            )
        }
        return FeedParseOutput(signals: signals, stale: dto.stale ?? false)
    }
}

// MARK: - DTOs

private struct CRForecastDTO: Decodable {
    let mode: String?
    let updated_at: String?
    let confidence: String?
    let confidence_note: String?
    let probabilities: ProbabilitiesDTO?
    let time_window: TimeWindowDTO?
    let cadence: CadenceDTO?
    let latest_alert: LatestAlertDTO?
    let official_signal: OfficialSignalDTO?
    let reset_outlook: ResetOutlookDTO?

    struct OfficialSignalDTO: Decodable {
        let tweet_id: String?
        let summary: String?
        let at: String?
        let url: String?
        let kind: String?
        let signal_type: String?
        let window: OfficialWindowDTO?
    }

    struct OfficialWindowDTO: Decodable {
        let label: String?
        let start_at: String?
        let end_at: String?
        let time_zone: String?
        let target_kind: String?
        let target_at: String?
    }

    struct ProbabilitiesDTO: Decodable {
        let raw_24h: Double?
        let raw_48h: Double?
        let rounded_24h: Double?
        let rounded_48h: Double?
        let model_24h: Double?
        let model_48h: Double?
        let range_24h: RangeDTO?
    }

    struct ResetOutlookDTO: Decodable {
        let version: String?
        let scope: String?
        let updated_at: String?
        let mode: String?
        let confidence: String?
        let probabilities: ProbabilitiesDTO?
        let time_window: TimeWindowDTO?
        let pace: PaceDTO?
    }

    struct PaceDTO: Decodable {
        let days: Double?
    }

    struct RangeDTO: Decodable {
        let lower: Double?
        let upper: Double?
    }

    struct TimeWindowDTO: Decodable {
        let start_hour: Int?
        let end_hour: Int?
        let label: String?
    }

    struct CadenceDTO: Decodable {
        let recent_median_days: Double?
    }

    struct LatestAlertDTO: Decodable {
        let id: String?
        let kind: String?
        let state: String?
        let source_at: String?
        let observed_at: String?
        let confirmed_at: String?
        let summary: String?
        let observation_message: String?
        let url: String?
        let confirmation_url: String?
        let confirmation_source: String?
    }
}

private struct CRTimelineDTO: Decodable {
    let events: [TimelineEventDTO]?

    struct TimelineEventDTO: Decodable {
        let id: String?
        let date: String?
        let type: String?
        let group: String?
        let summary: String?
        let text: String?
        let url: String?
        let announced_at: String?
        let effective_at: String?
        let observed_at: String?
        let confirmed: Bool?
        let reset_kind: String?
        let banked_state: String?
        let announcement_state: String?
        let observation_result: String?
        let source: String?
        let audience: [String]?
        let reason_tags: [String]?
    }
}

private struct CRFeedDTO: Decodable {
    let stale: Bool?
    let tweets: [TweetDTO]?

    struct TweetDTO: Decodable {
        let id: String?
        let url: String?
        let text: String?
        let at: String?
        let declared_at: String?
        let inferred_at: String?
        let kind: String?
        let tibo_lane: String?
        let explicit_reset_claim: Bool?
    }
}
