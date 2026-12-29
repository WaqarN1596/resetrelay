import XCTest
@testable import ResetRadarCore

final class RelayClientTests: XCTestCase {

    private final class MockRelayTransport: RelayHTTPTransport, @unchecked Sendable {
        struct CapturedRequest: Sendable {
            let url: URL
            let method: String
            let headers: [String: String]
            let body: Data?
        }

        private let lock = NSLock()
        private var _requests: [CapturedRequest] = []
        private let handler: (CapturedRequest) throws -> RelayHTTPResponse

        var requests: [CapturedRequest] {
            lock.lock()
            defer { lock.unlock() }
            return _requests
        }

        init(_ handler: @escaping (CapturedRequest) throws -> RelayHTTPResponse) {
            self.handler = handler
        }

        private func record(_ req: CapturedRequest) {
            lock.lock()
            _requests.append(req)
            lock.unlock()
        }

        func request(url: URL, method: String, headers: [String: String], body: Data?, timeout: TimeInterval) async throws -> RelayHTTPResponse {
            let req = CapturedRequest(url: url, method: method, headers: headers, body: body)
            record(req)
            return try handler(req)
        }
    }

    private func json(_ object: Any, status: Int = 200, headers: [String: String] = [:]) -> RelayHTTPResponse {
        let data = try! JSONSerialization.data(withJSONObject: object)
        return RelayHTTPResponse(statusCode: status, data: data, headers: headers)
    }

    private func sampleSnapshotJSON(generatedAt: String, stale: Bool = false) -> [String: Any] {
        [
            "apiVersion": "v1",
            "generatedAt": generatedAt,
            "state": "announced",
            "stale": stale,
            "primaryForecast": [
                "provider": "codex-reset.com",
                "scope": "global_or_new_banked",
                "modelVersion": "reset-opportunity-v1",
                "updatedAt": generatedAt,
                "probability24h": 0.44,
                "probability48h": 0.69,
                "confidence": "medium",
                "timeWindowLabel": "4 AM - 7 AM"
            ],
            "globalOnlyForecast": [
                "provider": "codex-reset.com",
                "scope": "global_only",
                "updatedAt": generatedAt,
                "probability24h": 0.11,
                "probability48h": 0.21,
                "confidence": "medium"
            ],
            "secondaryForecasts": [
                [
                    "provider": "tibosay.com",
                    "scope": "global_or_new_banked",
                    "updatedAt": generatedAt,
                    "probability24h": 0.22,
                    "probability6h": 0.05
                ]
            ],
            "activeEvent": [
                "canonicalId": "x:2137714741552595054",
                "originalPostId": "2137714741552595054",
                "sourceUrl": "https://x.com/thsottiaux/status/2137714741552595054",
                "provider": "codex-reset.com",
                "corroboratingProviders": ["codex-reset.com", "tibosay.com"],
                "eventTimestamp": generatedAt,
                "classification": "officialAnnouncement",
                "resetType": "regular",
                "announcementStatus": "announced",
                "summary": "We will reset again tomorrow",
                "author": "@thsottiaux",
                "expectedDeadline": "2026-12-30T07:59:59Z",
                "timingPrecision": "dateOnly",
                "scheduledTime": NSNull(),
                "expectedDateLabel": "Dec 29"
            ],
            "latestSignal": [
                "canonicalId": "x:2137714741552595054",
                "originalPostId": "2137714741552595054",
                "sourceUrl": "https://x.com/thsottiaux/status/2137714741552595054",
                "provider": "codex-reset.com",
                "eventTimestamp": generatedAt,
                "classification": "officialAnnouncement",
                "resetType": "regular",
                "announcementStatus": "announced",
                "summary": "We will reset again tomorrow",
                "author": "@thsottiaux",
                "timingPrecision": "dateOnly",
                "expectedDateLabel": "Dec 29"
            ],
            "sources": [
                [
                    "provider": "codex-reset.com",
                    "lastSuccessAt": generatedAt,
                    "schemaValid": true,
                    "providerReportedStale": false,
                    "consecutiveFailures": 0
                ]
            ]
        ]
    }

    func testRelayURLValidatorEnforcesHTTPSAndBlocksSSRF() {
        XCTAssertEqual(
            RelayURLValidator.validate("https://my-relay.example.workers.dev///?foo=1#bar")?.absoluteString,
            "https://my-relay.example.workers.dev"
        )
        XCTAssertNil(RelayURLValidator.validate("http://my-relay.example.workers.dev"))
        XCTAssertNil(RelayURLValidator.validate("http://my-relay.example.workers.dev", allowInsecureLocal: true))
        XCTAssertEqual(
            RelayURLValidator.validate("http://localhost:8787/", allowInsecureLocal: true)?.absoluteString,
            "http://localhost:8787"
        )
        XCTAssertEqual(
            RelayURLValidator.validate("http://127.0.0.1:8787", allowInsecureLocal: true)?.absoluteString,
            "http://127.0.0.1:8787"
        )
        XCTAssertNil(RelayURLValidator.validate("http://192.168.1.25:8787", allowInsecureLocal: true))
        XCTAssertNil(RelayURLValidator.validate("https://user:pass@my-relay.example.workers.dev"))
        XCTAssertNil(RelayURLValidator.validate("https://169.254.169.254/latest/meta-data"))
        XCTAssertNil(RelayURLValidator.validate("https://10.0.0.1"))
        XCTAssertNil(RelayURLValidator.validate("https://172.16.0.1"))
        XCTAssertNil(RelayURLValidator.validate("https://printer.local"))
        XCTAssertNil(RelayURLValidator.validate("ftp://my-relay.example.workers.dev"))
        XCTAssertNil(RelayURLValidator.validate(""))
    }

    func testVerifyAndInitializeChecksCompatibilityAuthAndVapidSetup() async throws {
        let validToken = "owner-token-0123456789abcdef"
        let transport = MockRelayTransport { req in
            switch req.url.path {
            case "/api/v1/capabilities":
                return self.json([
                    "relayId": "resetrelay-relay",
                    "apiVersion": "v1",
                    "relayVersion": "0.7.0-a",
                    "initialized": false,
                    "webPushEnabled": false,
                    "ntfyConfigured": false,
                    "categories": ["resetConfirmed", "officialAnnouncement"]
                ])
            case "/api/v1/health":
                return self.json([
                    "status": "ok",
                    "relayVersion": "0.7.0-a",
                    "baselineComplete": true
                ])
            case "/api/v1/admin/initialize":
                if req.headers["Authorization"] != "Bearer \(validToken)" {
                    return self.json(["error": "Unauthorized"], status: 401)
                }
                return self.json([
                    "initialized": true,
                    "created": true,
                    "vapidSource": "d1",
                    "vapidPublicKey": "BPubKeyExample123",
                    "relayId": "resetrelay-relay",
                    "apiVersion": "v1",
                    "relayVersion": "0.7.0-a"
                ], status: 201)
            default:
                return self.json(["error": "Not found"], status: 404)
            }
        }
        let client = RelayClient(transport: transport)

        let verified = try await client.verifyAndInitialize(rawURL: "https://relay.example.workers.dev/", ownerToken: validToken)
        XCTAssertEqual(verified.baseURL.absoluteString, "https://relay.example.workers.dev")
        XCTAssertTrue(verified.initResult.created)
        XCTAssertEqual(verified.initResult.vapidSource, "d1")
        XCTAssertEqual(verified.initResult.vapidPublicKey, "BPubKeyExample123")

        // Wrong token rejected with unauthorized
        do {
            _ = try await client.verifyAndInitialize(rawURL: "https://relay.example.workers.dev", ownerToken: "wrong-token-0123456789abcdef")
            XCTFail("Expected unauthorized")
        } catch let err as RelayConnectionError {
            XCTAssertEqual(err, .unauthorized)
        }

        // Short token rejected before network call
        do {
            _ = try await client.verifyAndInitialize(rawURL: "https://relay.example.workers.dev", ownerToken: "short")
            XCTFail("Expected missingOwnerToken")
        } catch let err as RelayConnectionError {
            XCTAssertEqual(err, .missingOwnerToken)
        }

        // Incompatible relay rejected
        let badTransport = MockRelayTransport { _ in
            self.json([
                "relayId": "some-other-service",
                "apiVersion": "v1",
                "relayVersion": "1.0",
                "webPushEnabled": false,
                "ntfyConfigured": false,
                "categories": ["x"]
            ])
        }
        let badClient = RelayClient(transport: badTransport)
        do {
            _ = try await badClient.verifyAndInitialize(rawURL: "https://other.example.com", ownerToken: validToken)
            XCTFail("Expected incompatibleRelay")
        } catch let err as RelayConnectionError {
            XCTAssertEqual(err, .incompatibleRelay)
        }
    }

    func testFetchSnapshotHandlesFresh304StaleAndPreservesRulesParity() async throws {
        let now = DateParsing.parseUTC("2026-12-29T12:00:00Z")!
        let freshISO = "2026-12-29T11:55:00Z"
        let oldISO = "2026-12-29T11:00:00Z"

        // 1. Fresh 200 with ETag
        let freshTransport = MockRelayTransport { req in
            XCTAssertNil(req.headers["If-None-Match"])
            return self.json(self.sampleSnapshotJSON(generatedAt: freshISO), headers: ["ETag": "W/\"abc123\""])
        }
        let freshOutcome = await RelayClient(transport: freshTransport).fetchSnapshot(
            rawURL: "https://relay.example.workers.dev",
            etag: nil,
            now: now
        )
        guard case let .fresh(snap, etag) = freshOutcome else {
            return XCTFail("Expected fresh snapshot, got \(freshOutcome)")
        }
        XCTAssertEqual(etag, "W/\"abc123\"")
        XCTAssertEqual(snap.state, .announced)
        XCTAssertEqual(snap.primaryForecast?.scope, .globalOrBanked)
        XCTAssertEqual(snap.primaryForecast?.probability24h ?? 0, 0.44, accuracy: 0.001)
        XCTAssertEqual(snap.globalOnlyForecast?.scope, .globalOnly)
        XCTAssertEqual(snap.globalOnlyForecast?.probability24h ?? 0, 0.11, accuracy: 0.001)
        XCTAssertEqual(snap.secondaryForecasts.first?.provider, .tiboSay)
        XCTAssertEqual(snap.activeEvent?.timingPrecision, .dateOnly)
        XCTAssertNil(snap.activeEvent?.scheduledTime)
        XCTAssertEqual(snap.activeEvent?.expectedDateLabel, "Dec 29")
        XCTAssertEqual(snap.latestSignal?.timingPrecision, .dateOnly)

        // 2. 304 Not Modified passes If-None-Match
        let notModTransport = MockRelayTransport { req in
            XCTAssertEqual(req.headers["If-None-Match"], "W/\"abc123\"")
            return RelayHTTPResponse(statusCode: 304, data: Data(), headers: [:])
        }
        let notModOutcome = await RelayClient(transport: notModTransport).fetchSnapshot(
            rawURL: "https://relay.example.workers.dev",
            etag: "W/\"abc123\"",
            now: now
        )
        guard case .notModified = notModOutcome else {
            return XCTFail("Expected notModified")
        }

        // 3. Relay-reported stale flag -> fallback signal
        let staleFlagTransport = MockRelayTransport { _ in
            self.json(self.sampleSnapshotJSON(generatedAt: freshISO, stale: true))
        }
        let staleFlagOutcome = await RelayClient(transport: staleFlagTransport).fetchSnapshot(
            rawURL: "https://relay.example.workers.dev",
            etag: nil,
            now: now
        )
        guard case .staleOrUnavailable = staleFlagOutcome else {
            return XCTFail("Expected staleOrUnavailable for stale flag")
        }

        // 4. Generated timestamp older than maxFreshAgeSeconds -> fallback signal
        let agedTransport = MockRelayTransport { _ in
            self.json(self.sampleSnapshotJSON(generatedAt: oldISO))
        }
        let agedOutcome = await RelayClient(transport: agedTransport).fetchSnapshot(
            rawURL: "https://relay.example.workers.dev",
            etag: nil,
            now: now
        )
        guard case .staleOrUnavailable = agedOutcome else {
            return XCTFail("Expected staleOrUnavailable for old snapshot")
        }
    }

    func testPairingURLUsesHashFragmentAndNeverIncludesOwnerToken() async throws {
        let ownerToken = "super-secret-owner-token-99999999"
        let pairCode = "single-use-pair-code-1234567890"
        let transport = MockRelayTransport { req in
            XCTAssertEqual(req.headers["Authorization"], "Bearer \(ownerToken)")
            switch (req.method, req.url.path) {
            case ("POST", "/api/v1/pairing"):
                return self.json([
                    "pairingToken": pairCode,
                    "label": "iPhone",
                    "expiresAt": "2026-12-29T12:10:00Z"
                ], status: 201)
            case ("GET", "/api/v1/devices"):
                return self.json([
                    "devices": [
                        ["deviceId": "dev-1", "label": "iPhone", "createdAt": "2026-12-29T12:00:00Z", "revokedAt": NSNull()],
                        ["deviceId": "dev-2", "label": "Old iPad", "createdAt": "2026-12-20T12:00:00Z", "revokedAt": "2026-12-21T00:00:00Z"]
                    ]
                ])
            case ("DELETE", "/api/v1/devices/dev-1"):
                return self.json(["revoked": true])
            default:
                return self.json(["error": "unexpected"], status: 404)
            }
        }
        let client = RelayClient(transport: transport)

        let pairing = try await client.createPairingCode(rawURL: "https://relay.example.workers.dev", ownerToken: ownerToken, label: "iPhone")
        XCTAssertEqual(pairing.pairingURL.fragment, "pair=\(pairCode)")
        XCTAssertNil(pairing.pairingURL.query)
        XCTAssertFalse(pairing.pairingURL.absoluteString.contains(ownerToken))

        let devices = try await client.listDevices(rawURL: "https://relay.example.workers.dev", ownerToken: ownerToken)
        XCTAssertEqual(devices.count, 2)
        XCTAssertTrue(devices[0].isActive)
        XCTAssertFalse(devices[1].isActive)

        try await client.revokeDevice(rawURL: "https://relay.example.workers.dev", ownerToken: ownerToken, deviceId: "dev-1")
        XCTAssertEqual(transport.requests.last?.method, "DELETE")
        XCTAssertEqual(transport.requests.last?.url.path, "/api/v1/devices/dev-1")
    }

    func testUserPreferencesDecodesLegacyJSONWithoutRelayFields() throws {
        let legacyJSON = #"{"pollIntervalSeconds": 180, "probabilityThreshold": 75}"#.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(UserPreferences.self, from: legacyJSON)
        XCTAssertFalse(decoded.relayEnabled)
        XCTAssertEqual(decoded.relayURL, "")
        XCTAssertTrue(decoded.relayUseCachedSnapshots)
        XCTAssertFalse(decoded.relayHandlesPublicNtfy)
        XCTAssertFalse(decoded.allowInsecureLocalRelay)
    }

    func testDeployToCloudflareURLTargetsRelaySubdirectory() {
        let url = RelayClient.deployToCloudflareURL.absoluteString
        XCTAssertEqual(url, "https://deploy.workers.cloudflare.com/?url=https://github.com/WaqarN1596/resetrelay/tree/main/relay")
    }

    func testRedirectBlockedSoCredentialsCannotLeakToAnotherHost() async {
        let transport = MockRelayTransport { req in
            switch req.url.path {
            case "/api/v1/capabilities":
                return self.json([
                    "relayId": "resetrelay-relay",
                    "apiVersion": "v1",
                    "relayVersion": "0.7.0-a",
                    "webPushEnabled": false,
                    "ntfyConfigured": false,
                    "categories": ["resetConfirmed"]
                ])
            case "/api/v1/health":
                return self.json(["status": "ok", "relayVersion": "0.7.0-a"])
            case "/api/v1/admin/initialize":
                return RelayHTTPResponse(statusCode: 302, data: Data(), headers: ["Location": "https://evil.example/steal"])
            default:
                return self.json([:], status: 404)
            }
        }
        let client = RelayClient(transport: transport)
        do {
            _ = try await client.verifyAndInitialize(rawURL: "https://relay.example.workers.dev", ownerToken: "owner-secret-token-123456")
            XCTFail("Expected unexpectedRedirect")
        } catch let err as RelayConnectionError {
            XCTAssertEqual(err, .unexpectedRedirect(302))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testPublicNtfySuppressionRequiresReachableAndConfiguredRelay() {
        XCTAssertFalse(RelayAlertPolicy.shouldSuppressLocalPublicNtfy(
            relayEnabled: false, relayHandlesPublicNtfy: true, relayReachable: true,
            relayNtfyConfigured: true, relayWebPushEnabled: true
        ))
        XCTAssertFalse(RelayAlertPolicy.shouldSuppressLocalPublicNtfy(
            relayEnabled: true, relayHandlesPublicNtfy: true, relayReachable: false,
            relayNtfyConfigured: true, relayWebPushEnabled: true
        ))
        XCTAssertFalse(RelayAlertPolicy.shouldSuppressLocalPublicNtfy(
            relayEnabled: true, relayHandlesPublicNtfy: true, relayReachable: true,
            relayNtfyConfigured: false, relayWebPushEnabled: false
        ))
        XCTAssertTrue(RelayAlertPolicy.shouldSuppressLocalPublicNtfy(
            relayEnabled: true, relayHandlesPublicNtfy: true, relayReachable: true,
            relayNtfyConfigured: true, relayWebPushEnabled: false
        ))
        XCTAssertTrue(RelayAlertPolicy.shouldSuppressLocalPublicNtfy(
            relayEnabled: true, relayHandlesPublicNtfy: true, relayReachable: true,
            relayNtfyConfigured: false, relayWebPushEnabled: true
        ))
    }
}
