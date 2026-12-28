import Foundation

public struct HTTPFetchResponse: Sendable {
    public let data: Data
    public let statusCode: Int
    public let headers: [String: String]
    public let fromNotModifiedCache: Bool
    public let contentUnchanged: Bool
}

public enum HTTPClientError: Error, LocalizedError, Sendable {
    case invalidResponse
    case httpStatus(Int, retryAfter: TimeInterval?)
    case rateLimited(retryAfter: TimeInterval)
    case network(String)
    case invalidSchema(String)

    public var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "Invalid HTTP response"
        case .httpStatus(let code, _):
            return "HTTP \(code)"
        case .rateLimited(let after):
            return "Rate limited (retry after \(Int(after))s)"
        case .network(let msg):
            return msg
        case .invalidSchema(let msg):
            return "Schema error: \(msg)"
        }
    }
}

public protocol HTTPFetching: Sendable {
    func get(url: URL, timeout: TimeInterval) async throws -> HTTPFetchResponse
}

/// Lightweight single-URLSession actor supporting identifying User-Agent, ETag /
/// Last-Modified conditional requests, Retry-After handling, bounded in-memory cache,
/// and content-hash unchanged detection so callers skip redundant JSON decoding.
public actor URLSessionHTTPClient: HTTPFetching {
    public static let userAgent = "ResetRelay/0.1.0 (+https://github.com/WaqarN1596/resetrelay; macOS menu bar utility)"

    private struct CacheEntry {
        let data: Data
        let hash: Int
        let headers: [String: String]
        let etag: String?
        let lastModified: String?
    }

    private let session: URLSession
    private var cache: [URL: CacheEntry] = [:]
    private let maxCachedEntries = 16

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 12
            config.timeoutIntervalForResource = 18
            config.httpMaximumConnectionsPerHost = 2
            config.waitsForConnectivity = false
            config.httpAdditionalHeaders = [
                "User-Agent": Self.userAgent,
                "Accept": "application/json, application/rss+xml, application/xml;q=0.9, */*;q=0.5"
            ]
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.session = URLSession(configuration: config)
        }
    }

    public func get(url: URL, timeout: TimeInterval = 12) async throws -> HTTPFetchResponse {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "GET"
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        if let cached = cache[url] {
            if let etag = cached.etag {
                request.setValue(etag, forHTTPHeaderField: "If-None-Match")
            }
            if let lastModified = cached.lastModified {
                request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
            }
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw HTTPClientError.network(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw HTTPClientError.invalidResponse
        }

        var normalizedHeaders: [String: String] = [:]
        for (k, v) in http.allHeaderFields {
            normalizedHeaders[String(describing: k).lowercased()] = String(describing: v)
        }

        if http.statusCode == 304, let cached = cache[url] {
            return HTTPFetchResponse(
                data: cached.data,
                statusCode: 304,
                headers: normalizedHeaders.merging(cached.headers) { new, _ in new },
                fromNotModifiedCache: true,
                contentUnchanged: true
            )
        }

        if http.statusCode == 429 || http.statusCode == 503 {
            let retryAfter = parseRetryAfter(normalizedHeaders["retry-after"])
            if http.statusCode == 429 {
                throw HTTPClientError.rateLimited(retryAfter: retryAfter ?? 60)
            }
            throw HTTPClientError.httpStatus(http.statusCode, retryAfter: retryAfter)
        }

        guard (200...299).contains(http.statusCode) else {
            throw HTTPClientError.httpStatus(http.statusCode, retryAfter: nil)
        }

        let newHash = Self.fnv1aHash(data)
        let unchanged = (cache[url]?.hash == newHash)

        // Bound cache size
        if cache.count >= maxCachedEntries, cache[url] == nil, let oldestKey = cache.keys.first {
            cache.removeValue(forKey: oldestKey)
        }

        cache[url] = CacheEntry(
            data: data,
            hash: newHash,
            headers: normalizedHeaders,
            etag: normalizedHeaders["etag"],
            lastModified: normalizedHeaders["last-modified"]
        )

        return HTTPFetchResponse(
            data: data,
            statusCode: http.statusCode,
            headers: normalizedHeaders,
            fromNotModifiedCache: false,
            contentUnchanged: unchanged
        )
    }

    private func parseRetryAfter(_ header: String?) -> TimeInterval? {
        guard let raw = header?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if let seconds = TimeInterval(raw), seconds >= 0 {
            return min(seconds, 3600)
        }
        if let date = DateParsing.parseUTC(raw) {
            return max(0, min(date.timeIntervalSinceNow, 3600))
        }
        return nil
    }

    private static func fnv1aHash(_ data: Data) -> Int {
        var hash: UInt64 = 14695981039346656037
        for byte in data {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return Int(truncatingIfNeeded: hash)
    }
}
