import Foundation
import Security

// MARK: - Relay Validation & Constants

public enum RelayURLValidator {
    private static let loopbackHosts: Set<String> = ["localhost", "127.0.0.1", "::1", "[::1]"]

    /// Validates and normalizes a user-owned ResetRelay relay base URL.
    /// Enforces HTTPS for remote hosts and blocks embedded credentials / private IPs (SSRF defense).
    public static func validate(_ raw: String, allowInsecureLocal: Bool = false) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let comps = URLComponents(string: trimmed),
              let scheme = comps.scheme?.lowercased(),
              let host = comps.host?.lowercased(), !host.isEmpty else {
            return nil
        }
        guard comps.user == nil && comps.password == nil else { return nil }
        let isLoopback = loopbackHosts.contains(host)
        if scheme == "https" {
            if isPrivateNonLoopbackHost(host) && !allowInsecureLocal { return nil }
        } else if scheme == "http" {
            guard allowInsecureLocal && isLoopback else { return nil }
        } else {
            return nil
        }

        var cleaned = comps
        cleaned.query = nil
        cleaned.fragment = nil
        while cleaned.path.hasSuffix("/") {
            cleaned.path.removeLast()
        }
        return cleaned.url
    }

    private static func isPrivateNonLoopbackHost(_ host: String) -> Bool {
        if host.hasPrefix("10.") || host.hasPrefix("192.168.") || host.hasPrefix("169.254.") || host.hasPrefix("0.") {
            return true
        }
        if host.hasPrefix("172.") {
            let parts = host.split(separator: ".")
            if parts.count >= 2, let second = Int(parts[1]), (16...31).contains(second) {
                return true
            }
        }
        return host.hasSuffix(".local") || host.hasSuffix(".internal")
    }
}

// MARK: - Relay DTOs & Domain Models

public struct RelayCapabilities: Codable, Equatable, Sendable {
    public let relayId: String?
    public let apiVersion: String
    public let relayVersion: String
    public let initialized: Bool?
    public let vapidSource: String?
    public let webPushEnabled: Bool
    public let vapidPublicKey: String?
    public let ntfyConfigured: Bool
    public let categories: [String]

    public var isCompatible: Bool {
        guard apiVersion == "v1" else { return false }
        if let rid = relayId, rid != "resetrelay-relay" { return false }
        return !categories.isEmpty
    }
}

public struct RelayHealthSource: Codable, Equatable, Sendable {
    public let provider: String
    public let lastSuccessAt: String?
    public let schemaValid: Bool
    public let providerReportedStale: Bool
    public let consecutiveFailures: Int
    public let fresh: Bool
}

public struct RelayHealth: Codable, Equatable, Sendable {
    public let status: String
    public let relayVersion: String
    public let baselineComplete: Bool?
    public let lastGeneratedAt: String?
    public let sources: [RelayHealthSource]?
}

public struct RelayInitResponse: Codable, Equatable, Sendable {
    public let initialized: Bool
    public let created: Bool
    public let vapidSource: String
    public let vapidPublicKey: String
    public let relayId: String?
    public let apiVersion: String
    public let relayVersion: String
}

public struct RelayDeviceRecord: Codable, Equatable, Identifiable, Sendable {
    public let deviceId: String
    public let label: String
    public let createdAt: String
    public let revokedAt: String?
    public var id: String { deviceId }
    public var isActive: Bool { revokedAt == nil }
}

public struct RelayPairingResult: Equatable, Sendable {
    public let pairingToken: String
    public let label: String
    public let expiresAt: Date
    public let pairingURL: URL

    public init(pairingToken: String, label: String, expiresAt: Date, baseURL: URL) {
        self.pairingToken = pairingToken
        self.label = label
        self.expiresAt = expiresAt
        // Put short-lived single-use pairing code in the URL HASH fragment so it is NEVER
        // sent to servers or logged in HTTP access logs. NEVER include OWNER_TOKEN here!
        var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        comps.fragment = "pair=\(pairingToken)"
        self.pairingURL = comps.url ?? baseURL
    }
}

public enum RelayConnectionError: Error, LocalizedError, Equatable {
    case invalidURL
    case missingOwnerToken
    case incompatibleRelay
    case unauthorized
    case staleSnapshot
    case invalidResponse
    case unexpectedRedirect(Int)
    case httpStatus(Int)
    case network(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Enter a valid HTTPS relay URL (e.g., https://your-relay.workers.dev)."
        case .missingOwnerToken:
            return "Enter your relay owner token (16+ characters)."
        case .incompatibleRelay:
            return "This URL did not respond as a compatible ResetRelay v1 relay."
        case .unauthorized:
            return "Owner token was rejected by the relay."
        case .staleSnapshot:
            return "Relay snapshot is stale; falling back to direct providers."
        case .invalidResponse:
            return "Relay returned an invalid or unexpected response."
        case .unexpectedRedirect(let code):
            return "Relay returned HTTP \(code) redirect. Credentials are never forwarded to redirects; verify your relay URL."
        case .httpStatus(let code):
            return "Relay returned HTTP \(code)."
        case .network(let msg):
            return "Unable to reach relay: \(msg)"
        }
    }
}

public struct RelayConnectionVerification: Equatable, Sendable {
    public let baseURL: URL
    public let capabilities: RelayCapabilities
    public let health: RelayHealth
    public let initResult: RelayInitResponse
}

public enum RelaySnapshotFetchOutcome: Sendable {
    case notModified
    case fresh(snapshot: ResetSnapshot, etag: String?)
    case staleOrUnavailable(reason: String)
}

// MARK: - Transport Abstraction (Mockable in Unit Tests)

public struct RelayHTTPResponse: Sendable {
    public let statusCode: Int
    public let data: Data
    public let headers: [String: String]

    public init(statusCode: Int, data: Data, headers: [String: String]) {
        self.statusCode = statusCode
        self.data = data
        self.headers = headers
    }

    public func headerValue(_ name: String) -> String? {
        let target = name.lowercased()
        if let exact = headers[target] { return exact }
        return headers.first { $0.key.lowercased() == target }?.value
    }
}

public protocol RelayHTTPTransport: Sendable {
    func request(url: URL, method: String, headers: [String: String], body: Data?, timeout: TimeInterval) async throws -> RelayHTTPResponse
}

/// Blocks all automatic HTTP redirects so owner/device Bearer tokens
/// can never be forwarded to an unintended host.
public final class RelayNoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    public override init() { super.init() }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

public enum RelayAlertPolicy {
    /// Suppresses Mac-originated public `ntfy` pushes ONLY when the relay is explicitly
    /// configured to handle them, currently reachable/healthy, and has at least one
    /// active public delivery channel (`ntfy` or Web Push) configured.
    public static func shouldSuppressLocalPublicNtfy(
        relayEnabled: Bool,
        relayHandlesPublicNtfy: Bool,
        relayReachable: Bool,
        relayNtfyConfigured: Bool,
        relayWebPushEnabled: Bool
    ) -> Bool {
        guard relayEnabled, relayHandlesPublicNtfy, relayReachable else { return false }
        return relayNtfyConfigured || relayWebPushEnabled
    }
}

/// Generates cryptographically strong, URL-safe random owner tokens using macOS CSPRNG.
public enum RelayOwnerTokenGenerator {
    public static func generate(byteCount: Int = 32) -> String {
        let clamped = max(24, min(byteCount, 64))
        var bytes = [UInt8](repeating: 0, count: clamped)
        let status = SecRandomCopyBytes(kSecRandomDefault, clamped, &bytes)
        if status == errSecSuccess {
            return Data(bytes).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        // Unreachable on healthy macOS; fail over to two UUIDs concatenated (never returns weak short tokens).
        return (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "").lowercased()
    }
}

/// Pure credential transition logic guaranteeing generating or regenerating a pending token
/// can never overwrite credentials belonging to an existing connected relay.
public struct RelayCredentialState: Equatable, Sendable {
    public var activeOwnerToken: String
    public var pendingOwnerToken: String
    public var isConnected: Bool

    public init(activeOwnerToken: String = "", pendingOwnerToken: String = "", isConnected: Bool = false) {
        self.activeOwnerToken = activeOwnerToken
        self.pendingOwnerToken = pendingOwnerToken
        self.isConnected = isConnected
    }

    /// Stores a newly generated token strictly in the pending slot.
    public mutating func setGeneratedPendingToken(_ newToken: String) {
        pendingOwnerToken = newToken
    }

    /// Token to use when verifying a relay connection.
    public func tokenForConnect(preferPending: Bool) -> String {
        if preferPending && !pendingOwnerToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return pendingOwnerToken
        }
        return activeOwnerToken
    }

    /// Promotes pending token to active ONLY after successful verification.
    public mutating func promotePendingAfterVerifiedConnect() {
        let trimmed = pendingOwnerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        activeOwnerToken = trimmed
        pendingOwnerToken = ""
        isConnected = true
    }
}

/// Adaptive first-launch onboarding steps, pure & unit-testable.
public enum OnboardingStep: String, CaseIterable, Identifiable, Codable, Sendable {
    case welcome
    case codex
    case macNotifications
    case phonePersonal
    case relayChoice
    case ownerToken
    case relayConnectPair
    case done

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .welcome: return "Welcome"
        case .codex: return "Connect Codex"
        case .macNotifications: return "Mac Notifications"
        case .phonePersonal: return "Personal Phone Alerts"
        case .relayChoice: return "Always-On Public Alerts"
        case .ownerToken: return "Owner Token"
        case .relayConnectPair: return "Connect & Pair Phone"
        case .done: return "All Set"
        }
    }

    public var linearIndex: Int {
        switch self {
        case .welcome: return 1
        case .codex: return 2
        case .macNotifications: return 3
        case .phonePersonal: return 4
        case .relayChoice: return 5
        case .ownerToken: return 6
        case .relayConnectPair: return 7
        case .done: return 8
        }
    }

    public var progressFraction: Double {
        Double(linearIndex) / Double(Self.allCases.count)
    }

    public var canSkipStep: Bool {
        switch self {
        case .codex, .macNotifications, .phonePersonal, .relayChoice, .ownerToken, .relayConnectPair:
            return true
        case .welcome, .done:
            return false
        }
    }

    public func nextStep(fromDeployPath: Bool = false) -> OnboardingStep {
        switch self {
        case .welcome: return .codex
        case .codex: return .macNotifications
        case .macNotifications: return .phonePersonal
        case .phonePersonal: return .relayChoice
        case .relayChoice: return fromDeployPath ? .ownerToken : .done
        case .ownerToken: return .relayConnectPair
        case .relayConnectPair: return .done
        case .done: return .done
        }
    }

    public func previousStep(cameFromDeploy: Bool = false) -> OnboardingStep {
        switch self {
        case .welcome: return .welcome
        case .codex: return .welcome
        case .macNotifications: return .codex
        case .phonePersonal: return .macNotifications
        case .relayChoice: return .phonePersonal
        case .ownerToken: return .relayChoice
        case .relayConnectPair: return cameFromDeploy ? .ownerToken : .relayChoice
        case .done: return .relayChoice
        }
    }

    public static func shouldAutoShow(
        hasSavedPreferences: Bool,
        hasCompletedInitialSync: Bool,
        preferences: UserPreferences
    ) -> Bool {
        if preferences.hasCompletedOnboarding { return false }
        // Existing upgraded installations already have saved prefs or initial sync completed.
        if hasSavedPreferences || hasCompletedInitialSync { return false }
        return true
    }

    public static func restore(from raw: String) -> OnboardingStep {
        OnboardingStep(rawValue: raw) ?? .welcome
    }
}

public struct URLSessionRelayTransport: RelayHTTPTransport {
    private let session: URLSession
    private let delegate = RelayNoRedirectDelegate()

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 10
            cfg.timeoutIntervalForResource = 15
            self.session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
        }
    }

    public func request(url: URL, method: String, headers: [String: String], body: Data?, timeout: TimeInterval) async throws -> RelayHTTPResponse {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        req.httpMethod = method
        req.httpBody = body
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw RelayConnectionError.invalidResponse
        }
        var lowerHeaders: [String: String] = [:]
        for (k, v) in http.allHeaderFields {
            lowerHeaders[String(describing: k).lowercased()] = String(describing: v)
        }
        return RelayHTTPResponse(statusCode: http.statusCode, data: data, headers: lowerHeaders)
    }
}

// MARK: - Relay Client

public struct RelayClient: Sendable {
    public static let deployToCloudflareURL = URL(
        string: "https://deploy.workers.cloudflare.com/?url=https://github.com/WaqarN1596/resetrelay/tree/main/relay"
    )!
    public static let maxFreshAgeSeconds: TimeInterval = 20 * 60

    private let transport: RelayHTTPTransport
    private let userAgent: String

    public init(
        transport: RelayHTTPTransport = URLSessionRelayTransport(),
        userAgent: String = "ResetRelay-Mac/0.7.0-a (+https://github.com/WaqarN1596/resetrelay)"
    ) {
        self.transport = transport
        self.userAgent = userAgent
    }

    /// Verifies relay identity, API v1 compatibility, health, and owner token —
    /// and initializes per-deployment VAPID keys if not yet configured.
    public func verifyAndInitialize(rawURL: String, ownerToken: String, allowInsecureLocal: Bool = false) async throws -> RelayConnectionVerification {
        guard let baseURL = RelayURLValidator.validate(rawURL, allowInsecureLocal: allowInsecureLocal) else {
            throw RelayConnectionError.invalidURL
        }
        let token = ownerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.count >= 16 else {
            throw RelayConnectionError.missingOwnerToken
        }

        // 1. Identity & API compatibility check
        let capResp = try await perform(url: baseURL.appendingPathComponent("api/v1/capabilities"), method: "GET")
        if (300...399).contains(capResp.statusCode) { throw RelayConnectionError.unexpectedRedirect(capResp.statusCode) }
        guard capResp.statusCode == 200,
              let caps = try? JSONDecoder().decode(RelayCapabilities.self, from: capResp.data),
              caps.isCompatible else {
            throw RelayConnectionError.incompatibleRelay
        }

        // 2. Health check
        let healthResp = try await perform(url: baseURL.appendingPathComponent("api/v1/health"), method: "GET")
        if (300...399).contains(healthResp.statusCode) { throw RelayConnectionError.unexpectedRedirect(healthResp.statusCode) }
        guard healthResp.statusCode == 200,
              let health = try? JSONDecoder().decode(RelayHealth.self, from: healthResp.data) else {
            throw RelayConnectionError.incompatibleRelay
        }

        // 3. Owner-authenticated initialize (proves OWNER_TOKEN & generates unique VAPID keys if absent)
        let initResp = try await perform(
            url: baseURL.appendingPathComponent("api/v1/admin/initialize"),
            method: "POST",
            bearerToken: token
        )
        if (300...399).contains(initResp.statusCode) { throw RelayConnectionError.unexpectedRedirect(initResp.statusCode) }
        if initResp.statusCode == 401 || initResp.statusCode == 403 {
            throw RelayConnectionError.unauthorized
        }
        guard initResp.statusCode == 200 || initResp.statusCode == 201,
              let initPayload = try? JSONDecoder().decode(RelayInitResponse.self, from: initResp.data),
              initPayload.initialized else {
            throw RelayConnectionError.httpStatus(initResp.statusCode)
        }

        return RelayConnectionVerification(
            baseURL: baseURL,
            capabilities: caps,
            health: health,
            initResult: initPayload
        )
    }

    public func fetchSnapshot(rawURL: String, etag: String?, allowInsecureLocal: Bool = false, now: Date = Date()) async -> RelaySnapshotFetchOutcome {
        guard let baseURL = RelayURLValidator.validate(rawURL, allowInsecureLocal: allowInsecureLocal) else {
            return .staleOrUnavailable(reason: "Invalid relay URL")
        }
        var headers: [String: String] = ["Accept": "application/json"]
        if let etag, !etag.isEmpty {
            headers["If-None-Match"] = etag
        }
        do {
            let resp = try await perform(
                url: baseURL.appendingPathComponent("api/v1/snapshot"),
                method: "GET",
                extraHeaders: headers
            )
            if resp.statusCode == 304 {
                return .notModified
            }
            guard resp.statusCode == 200 else {
                return .staleOrUnavailable(reason: "Relay HTTP \(resp.statusCode)")
            }
            guard let mapped = RelaySnapshotMapper.map(data: resp.data, now: now) else {
                return .staleOrUnavailable(reason: "Invalid relay snapshot schema")
            }
            if mapped.isStale || now.timeIntervalSince(mapped.snapshot.generatedAt) > Self.maxFreshAgeSeconds {
                return .staleOrUnavailable(reason: "Relay snapshot stale")
            }
            return .fresh(snapshot: mapped.snapshot, etag: resp.headerValue("etag"))
        } catch {
            return .staleOrUnavailable(reason: error.localizedDescription)
        }
    }

    public func createPairingCode(rawURL: String, ownerToken: String, label: String = "Phone", allowInsecureLocal: Bool = false) async throws -> RelayPairingResult {
        guard let baseURL = RelayURLValidator.validate(rawURL, allowInsecureLocal: allowInsecureLocal) else {
            throw RelayConnectionError.invalidURL
        }
        let body = try JSONSerialization.data(withJSONObject: ["label": TextSanitizer.clean(label, maxLength: 60)])
        let resp = try await perform(
            url: baseURL.appendingPathComponent("api/v1/pairing"),
            method: "POST",
            bearerToken: ownerToken,
            body: body
        )
        if (300...399).contains(resp.statusCode) { throw RelayConnectionError.unexpectedRedirect(resp.statusCode) }
        if resp.statusCode == 401 || resp.statusCode == 403 { throw RelayConnectionError.unauthorized }
        guard resp.statusCode == 201 else { throw RelayConnectionError.httpStatus(resp.statusCode) }
        struct DTO: Decodable { let pairingToken: String; let label: String; let expiresAt: String }
        let dto = try JSONDecoder().decode(DTO.self, from: resp.data)
        let expiry = DateParsing.parseUTC(dto.expiresAt) ?? Date().addingTimeInterval(600)
        return RelayPairingResult(pairingToken: dto.pairingToken, label: dto.label, expiresAt: expiry, baseURL: baseURL)
    }

    public func listDevices(rawURL: String, ownerToken: String, allowInsecureLocal: Bool = false) async throws -> [RelayDeviceRecord] {
        guard let baseURL = RelayURLValidator.validate(rawURL, allowInsecureLocal: allowInsecureLocal) else {
            throw RelayConnectionError.invalidURL
        }
        let resp = try await perform(
            url: baseURL.appendingPathComponent("api/v1/devices"),
            method: "GET",
            bearerToken: ownerToken
        )
        if (300...399).contains(resp.statusCode) { throw RelayConnectionError.unexpectedRedirect(resp.statusCode) }
        if resp.statusCode == 401 || resp.statusCode == 403 { throw RelayConnectionError.unauthorized }
        guard resp.statusCode == 200 else { throw RelayConnectionError.httpStatus(resp.statusCode) }
        struct DTO: Decodable { let devices: [RelayDeviceRecord] }
        return try JSONDecoder().decode(DTO.self, from: resp.data).devices
    }

    public func revokeDevice(rawURL: String, ownerToken: String, deviceId: String, allowInsecureLocal: Bool = false) async throws {
        guard let baseURL = RelayURLValidator.validate(rawURL, allowInsecureLocal: allowInsecureLocal) else {
            throw RelayConnectionError.invalidURL
        }
        let encoded = deviceId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? deviceId
        let resp = try await perform(
            url: baseURL.appendingPathComponent("api/v1/devices/\(encoded)"),
            method: "DELETE",
            bearerToken: ownerToken
        )
        if (300...399).contains(resp.statusCode) { throw RelayConnectionError.unexpectedRedirect(resp.statusCode) }
        if resp.statusCode == 401 || resp.statusCode == 403 { throw RelayConnectionError.unauthorized }
        guard resp.statusCode == 200 else { throw RelayConnectionError.httpStatus(resp.statusCode) }
    }

    private func perform(
        url: URL,
        method: String,
        bearerToken: String? = nil,
        extraHeaders: [String: String] = [:],
        body: Data? = nil
    ) async throws -> RelayHTTPResponse {
        var headers = extraHeaders
        headers["User-Agent"] = userAgent
        if body != nil {
            headers["Content-Type"] = "application/json"
        }
        if let token = bearerToken?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty {
            headers["Authorization"] = "Bearer \(token)"
        }
        do {
            return try await transport.request(url: url, method: method, headers: headers, body: body, timeout: 10)
        } catch let e as RelayConnectionError {
            throw e
        } catch {
            throw RelayConnectionError.network(error.localizedDescription)
        }
    }
}

// MARK: - Relay Snapshot Mapper (Preserves RULES.md Parity)

public enum RelaySnapshotMapper {
    private struct DTO: Decodable {
        let apiVersion: String
        let generatedAt: String
        let state: String
        let stale: Bool
        let primaryForecast: ForecastDTO?
        let globalOnlyForecast: ForecastDTO?
        let secondaryForecasts: [ForecastDTO]?
        let activeEvent: EventDTO?
        let latestSignal: EventDTO?
        let lastConfirmedReset: EventDTO?
        let disagreements: [String]?
        let sources: [SourceDTO]?
    }

    private struct ForecastDTO: Decodable {
        let provider: String
        let scope: String
        let modelVersion: String?
        let updatedAt: String
        let probability24h: Double?
        let probability48h: Double?
        let probability6h: Double?
        let confidence: String?
        let timeWindowLabel: String?
    }

    private struct EventDTO: Decodable {
        let canonicalId: String
        let originalPostId: String?
        let sourceUrl: String?
        let provider: String
        let corroboratingProviders: [String]?
        let eventTimestamp: String
        let fetchedAt: String?
        let classification: String
        let resetType: String
        let announcementStatus: String?
        let summary: String
        let author: String?
        let expectedDeadline: String?
        let timingPrecision: String?
        let scheduledTime: String?
        let expectedDateLabel: String?
        let expectedWindowLabel: String?
        let bankedExpiration: String?
        let disagreement: String?
    }

    private struct SourceDTO: Decodable {
        let provider: String
        let lastSuccessAt: String?
        let lastAttemptAt: String?
        let lastContentUpdatedAt: String?
        let lastHttpStatus: Int?
        let lastError: String?
        let consecutiveFailures: Int?
        let providerReportedStale: Bool?
        let schemaValid: Bool?
    }

    public static func map(data: Data, now: Date = Date()) -> (snapshot: ResetSnapshot, isStale: Bool)? {
        guard let dto = try? JSONDecoder().decode(DTO.self, from: data),
              dto.apiVersion == "v1",
              let genDate = DateParsing.parseUTC(dto.generatedAt),
              let state = ResetState(rawValue: dto.state) else {
            return nil
        }

        let mapForecast: (ForecastDTO) -> ResetForecast = { f in
            ResetForecast(
                provider: ProviderID(rawValue: f.provider) ?? .codexReset,
                scope: ForecastScope(rawValue: f.scope) ?? .globalOrBanked,
                modelVersion: f.modelVersion,
                updatedAt: DateParsing.parseUTC(f.updatedAt) ?? genDate,
                probability24h: f.probability24h,
                probability48h: f.probability48h,
                probability6h: f.probability6h,
                confidence: f.confidence,
                timeWindowLabel: f.timeWindowLabel
            )
        }

        let mapEvent: (EventDTO) -> ResetEvent = { e in
            let pid = ProviderID(rawValue: e.provider) ?? .codexReset
            let corrob = (e.corroboratingProviders ?? []).compactMap(ProviderID.init(rawValue:))
            let precision = e.timingPrecision.flatMap(TimingPrecision.init(rawValue:))
            let dk: DeadlineKind? = precision == .exactTime ? .exactTime : (precision == .approximateWindow ? .estimatedWindow : (e.expectedDeadline != nil ? .deadline : nil))
            return ResetEvent(
                id: "relay-\(e.canonicalId)",
                originalPostID: e.originalPostId,
                sourceURL: TextSanitizer.safeExternalURL(e.sourceUrl)?.absoluteString,
                provider: pid,
                corroboratingProviders: corrob.isEmpty ? [pid] : corrob,
                eventTimestamp: DateParsing.parseUTC(e.eventTimestamp) ?? genDate,
                fetchedAt: e.fetchedAt.flatMap(DateParsing.parseUTC) ?? now,
                classification: EventClassification(rawValue: e.classification) ?? .communityReport,
                resetType: ResetType(rawValue: e.resetType) ?? .unknown,
                announcementStatus: e.announcementStatus.flatMap(AnnouncementStatus.init(rawValue:)) ?? .none,
                evidenceQuality: .providerReported,
                summary: TextSanitizer.clean(e.summary),
                author: e.author ?? "@thsottiaux",
                expectedDeadline: e.expectedDeadline.flatMap(DateParsing.parseUTC),
                deadlineKind: dk,
                timingPrecision: precision,
                scheduledTime: e.scheduledTime.flatMap(DateParsing.parseUTC),
                expectedDateLabel: e.expectedDateLabel,
                expectedWindowLabel: e.expectedWindowLabel,
                bankedExpiration: e.bankedExpiration.flatMap(DateParsing.parseUTC),
                providerDisagreement: e.disagreement
            )
        }

        let mappedSignal: ResetSignal? = dto.latestSignal.map { s in
            ResetSignal(
                id: "relay-sig-\(s.canonicalId)",
                originalPostID: s.originalPostId,
                author: s.author ?? "@thsottiaux",
                timestamp: DateParsing.parseUTC(s.eventTimestamp) ?? genDate,
                text: TextSanitizer.clean(s.summary),
                sourceURL: TextSanitizer.safeExternalURL(s.sourceUrl)?.absoluteString,
                provider: ProviderID(rawValue: s.provider) ?? .codexReset,
                classification: EventClassification(rawValue: s.classification) ?? .communityReport,
                announcementStatus: s.announcementStatus.flatMap(AnnouncementStatus.init(rawValue:)) ?? .none,
                expectedDeadline: s.expectedDeadline.flatMap(DateParsing.parseUTC),
                timingPrecision: s.timingPrecision.flatMap(TimingPrecision.init(rawValue:)),
                scheduledTime: s.scheduledTime.flatMap(DateParsing.parseUTC),
                expectedDateLabel: s.expectedDateLabel,
                expectedWindowLabel: s.expectedWindowLabel
            )
        }

        let statuses: [SourceStatus] = (dto.sources ?? []).compactMap { s in
            guard let pid = ProviderID(rawValue: s.provider) else { return nil }
            let fails = s.consecutiveFailures ?? 0
            let healthy = (s.schemaValid ?? true) && !(s.providerReportedStale ?? false) && fails == 0
            return SourceStatus(
                provider: pid,
                state: healthy ? .healthy : (fails >= 2 ? .offline : .degraded),
                lastAttemptAt: s.lastAttemptAt.flatMap(DateParsing.parseUTC),
                lastSuccessAt: s.lastSuccessAt.flatMap(DateParsing.parseUTC),
                lastContentUpdatedAt: s.lastContentUpdatedAt.flatMap(DateParsing.parseUTC),
                lastHTTPStatus: s.lastHttpStatus,
                lastError: s.lastError,
                consecutiveFailures: fails,
                providerReportedStale: s.providerReportedStale ?? false,
                schemaValid: s.schemaValid ?? true
            )
        }

        let snap = ResetSnapshot(
            generatedAt: genDate,
            state: state,
            activeEvent: dto.activeEvent.map(mapEvent),
            latestSignal: mappedSignal,
            lastConfirmedReset: dto.lastConfirmedReset.map(mapEvent),
            primaryForecast: dto.primaryForecast.map(mapForecast),
            globalOnlyForecast: dto.globalOnlyForecast.map(mapForecast),
            secondaryForecasts: (dto.secondaryForecasts ?? []).map(mapForecast),
            events: [dto.activeEvent, dto.lastConfirmedReset].compactMap { $0 }.map(mapEvent),
            sourceStatuses: statuses,
            disagreements: dto.disagreements ?? [],
            isSimulated: false
        )
        return (snap, dto.stale)
    }
}
