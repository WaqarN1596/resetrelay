import Foundation

/// Secondary lightweight corroboration provider: https://codex-resets.com/
public struct CodexResetsProvider: ResetDataProvider {
    public let id: ProviderID = .codexResets
    public let capabilities: ProviderCapabilities = [.resetHistory, .announcements]

    private let statusURL = URL(string: "https://codex-resets.com/api/v1/status")!
    private let resetsURL = URL(string: "https://codex-resets.com/api/v1/resets")!

    public init() {}

    public func fetch(using client: HTTPFetching, includeHistory: Bool = false, now: Date = Date()) async throws -> ProviderFetchResult {
        async let statusReq = client.get(url: statusURL, timeout: 10)
        async let resetsReq: HTTPFetchResponse? = includeHistory ? (try? client.get(url: resetsURL, timeout: 10)) : nil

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

        var events: [ResetEvent] = []
        let parsedStatus = try Self.parseStatus(data: statusResp.data, now: now)
        events.append(contentsOf: parsedStatus)
        if let resetsResp, let parsedResets = try? Self.parseResets(data: resetsResp.data, now: now) {
            for ev in parsedResets where !events.contains(where: { $0.canonicalIdentity == ev.canonicalIdentity }) {
                events.append(ev)
            }
        }

        return ProviderFetchResult(
            provider: id,
            fetchedAt: now,
            forecast: nil,
            events: events,
            signals: [],
            httpStatus: statusResp.statusCode,
            usedCachedCopy: statusResp.fromNotModifiedCache,
            lastContentUpdatedAt: events.first?.eventTimestamp,
            schemaValid: !parsedStatus.isEmpty,
            contentUnchanged: false,
            fetchedFullHistory: includeHistory && resetsResp != nil
        )
    }

    public static func parseStatus(data: Data, now: Date = Date()) throws -> [ResetEvent] {
        let dto = try JSONDecoder().decode(CRSStatusEnvelopeDTO.self, from: data)
        var results: [ResetEvent] = []
        if let latest = dto.data?.latest_reset.flatMap({ mapItem($0, isScheduled: false, now: now) }) {
            results.append(latest)
        }
        if let scheduled = dto.data?.scheduled_reset.flatMap({ mapItem($0, isScheduled: true, now: now) }) {
            results.append(scheduled)
        }
        return results
    }

    public static func parseResets(data: Data, now: Date = Date()) throws -> [ResetEvent] {
        let dto = try JSONDecoder().decode(CRSResetsEnvelopeDTO.self, from: data)
        return (dto.data ?? []).compactMap { mapItem($0, isScheduled: false, now: now) }
    }

    private static func mapItem(_ item: CRSResetDTO, isScheduled: Bool, now: Date) -> ResetEvent? {
        guard let id = item.id,
              let ts = DateParsing.parseUTC(item.announced_at) else {
            return nil
        }
        let isBanked = (item.reset_type ?? "").lowercased().contains("bank")
        let summary = TextSanitizer.clean(item.text ?? "Reset reported by codex-resets.com")
        let urlStr = TextSanitizer.safeExternalURL(item.source?.url)?.absoluteString
        let postID = TextSanitizer.extractXPostID(from: urlStr) ?? (id.allSatisfy(\.isNumber) ? id : nil)

        let classification: EventClassification
        let annStatus: AnnouncementStatus
        if isScheduled {
            classification = isBanked ? .bankedResetAnnounced : .officialAnnouncement
            annStatus = .announced
        } else {
            classification = isBanked ? .bankedResetAvailable : .resetConfirmed
            annStatus = .completed
        }

        return ResetEvent(
            id: "crs-\(id)",
            originalPostID: postID,
            sourceURL: urlStr,
            provider: .codexResets,
            eventTimestamp: ts,
            fetchedAt: now,
            classification: classification,
            resetType: isBanked ? .banked : .regular,
            announcementStatus: annStatus,
            evidenceQuality: urlStr != nil ? .primaryOfficial : .providerReported,
            summary: summary,
            author: item.source?.author.map { $0.hasPrefix("@") ? $0 : "@\($0)" } ?? "@thsottiaux"
        )
    }
}

private struct CRSStatusEnvelopeDTO: Decodable {
    let data: CRSStatusDataDTO?
}

private struct CRSStatusDataDTO: Decodable {
    let latest_reset: CRSResetDTO?
    let scheduled_reset: CRSResetDTO?
}

private struct CRSResetsEnvelopeDTO: Decodable {
    let data: [CRSResetDTO]?
}

private struct CRSResetDTO: Decodable {
    let id: String?
    let reset_type: String?
    let announced_at: String?
    let text: String?
    let source: CRSSourceDTO?

    struct CRSSourceDTO: Decodable {
        let author: String?
        let url: String?
    }
}
