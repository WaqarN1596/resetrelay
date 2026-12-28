import Foundation

/// Optional tertiary corroboration provider via RSS 2.0: https://gpt-resets.com/rss/resets.xml
public struct GPTResetsRSSProvider: ResetDataProvider {
    public let id: ProviderID = .gptResetsRSS
    public let capabilities: ProviderCapabilities = [.resetHistory]

    private let rssURL = URL(string: "https://gpt-resets.com/rss/resets.xml")!

    public init() {}

    public func fetch(using client: HTTPFetching, includeHistory: Bool = false, now: Date = Date()) async throws -> ProviderFetchResult {
        let resp = try await client.get(url: rssURL, timeout: 10)
        if resp.contentUnchanged {
            return ProviderFetchResult(
                provider: id,
                fetchedAt: now,
                httpStatus: resp.statusCode,
                usedCachedCopy: resp.fromNotModifiedCache,
                contentUnchanged: true,
                fetchedFullHistory: true
            )
        }
        let events = Self.parseRSS(data: resp.data, now: now)
        return ProviderFetchResult(
            provider: id,
            fetchedAt: now,
            forecast: nil,
            events: events,
            signals: [],
            httpStatus: resp.statusCode,
            usedCachedCopy: resp.fromNotModifiedCache,
            lastContentUpdatedAt: events.first?.eventTimestamp,
            schemaValid: !events.isEmpty,
            contentUnchanged: false,
            fetchedFullHistory: true
        )
    }

    public static func parseRSS(data: Data, now: Date = Date()) -> [ResetEvent] {
        let delegate = RSSParserDelegate(fetchedAt: now)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false // Security: disable external entities
        parser.parse()
        return delegate.events
    }
}

private final class RSSParserDelegate: NSObject, XMLParserDelegate {
    let fetchedAt: Date
    var events: [ResetEvent] = []

    private var inItem = false
    private var currentTag = ""
    private var titleBuf = ""
    private var linkBuf = ""
    private var descBuf = ""
    private var pubDateBuf = ""
    private var guidBuf = ""

    init(fetchedAt: Date) {
        self.fetchedAt = fetchedAt
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        currentTag = elementName.lowercased()
        if currentTag == "item" {
            inItem = true
            titleBuf = ""
            linkBuf = ""
            descBuf = ""
            pubDateBuf = ""
            guidBuf = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inItem else { return }
        switch currentTag {
        case "title": titleBuf += string
        case "link": linkBuf += string
        case "description": descBuf += string
        case "pubdate": pubDateBuf += string
        case "guid": guidBuf += string
        default: break
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        if elementName.lowercased() == "item" {
            inItem = false
            let summary = TextSanitizer.clean(descBuf.isEmpty ? titleBuf : descBuf)
            let urlStr = TextSanitizer.safeExternalURL(linkBuf)?.absoluteString
            let postID = TextSanitizer.extractXPostID(from: urlStr)
            let rawID = guidBuf.trimmingCharacters(in: .whitespacesAndNewlines)
            let ts = Self.extractTimestamp(fromGUID: rawID) ?? DateParsing.parseUTC(pubDateBuf) ?? fetchedAt
            let lower = (titleBuf + " " + descBuf).lowercased()
            let isBanked = lower.contains("banked")
            let id = "gr-\(rawID.isEmpty ? String(ts.timeIntervalSince1970) : rawID)"

            events.append(ResetEvent(
                id: id,
                originalPostID: postID,
                sourceURL: urlStr,
                provider: .gptResetsRSS,
                eventTimestamp: ts,
                fetchedAt: fetchedAt,
                classification: isBanked ? .bankedResetAvailable : .resetConfirmed,
                resetType: isBanked ? .banked : .regular,
                announcementStatus: .completed,
                evidenceQuality: .providerReported,
                summary: summary,
                author: "@thsottiaux"
            ))
        }
        currentTag = ""
    }

    /// Extracts UTC timestamp from guid formats like `landed-codex-20261227T042500Z`
    /// or `unannounced-codex-20261219T220000Z`, which are more accurate than RSS pubDate.
    private static func extractTimestamp(fromGUID guid: String) -> Date? {
        guard let range = guid.range(of: #"\d{8}T\d{6}Z"#, options: .regularExpression) else {
            return nil
        }
        return DateParsing.parseCompactUTC(String(guid[range]))
    }
}
