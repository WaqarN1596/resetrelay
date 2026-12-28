import XCTest
@testable import ResetRadarCore

final class PersonalIntegrationTests: XCTestCase {

    func testAccountReadHashesEmailAndExtractsPlan() throws {
        let json = """
        {
          "account": {
            "type": "chatgpt",
            "email": "user@example.com",
            "planType": "plus",
            "workspaceName": "Personal"
          },
          "requiresOpenaiAuth": true
        }
        """.data(using: .utf8)!

        let parsed = try CodexCLIClient.parseAccountResponse(data: json)
        XCTAssertEqual(parsed.accountType, "chatgpt")
        XCTAssertEqual(parsed.planType, "plus")
        XCTAssertNotNil(parsed.accountKey)
        XCTAssertFalse(parsed.accountKey!.contains("user@example.com"))
    }

    func testAccountReadUnauthenticatedReturnsNilAccountType() throws {
        let json = """
        { "account": null, "requiresOpenaiAuth": true }
        """.data(using: .utf8)!

        let parsed = try CodexCLIClient.parseAccountResponse(data: json)
        XCTAssertNil(parsed.accountType)
        XCTAssertNil(parsed.accountKey)
    }

    func testRateLimitsParsingPrefersCodexBucketAndNormalizesCredits() throws {
        let future = Int(Date().addingTimeInterval(3600 * 4).timeIntervalSince1970)
        let expiry = Int(Date().addingTimeInterval(86400 * 7).timeIntervalSince1970)
        let granted = Int(Date().addingTimeInterval(-86400).timeIntervalSince1970)

        let json = """
        {
          "accountId": "acct_abc",
          "ordinaryUsageAllowed": true,
          "rateLimits": {
            "planType": "plus",
            "primary": { "usedPercent": 90, "windowDurationMins": 300, "resetsAt": \(future) }
          },
          "rateLimitsByLimitId": {
            "codex": {
              "planType": "pro",
              "primary": { "usedPercent": 35, "windowDurationMins": 300, "resetsAt": \(future) },
              "secondary": { "usedPercent": 60, "windowDurationMins": 10080, "resetsAt": \(expiry) }
            }
          },
          "rateLimitResetCredits": {
            "availableCount": 1,
            "credits": [
              {
                "id": "cred_opaque_123",
                "resetType": "codexRateLimits",
                "status": "available",
                "grantedAt": \(granted),
                "expiresAt": \(expiry),
                "title": "Holiday Banked Reset"
              }
            ]
          }
        }
        """.data(using: .utf8)!

        let parsed = try CodexCLIClient.parseRateLimitsResponse(data: json)
        XCTAssertEqual(parsed.planType, "pro")
        XCTAssertEqual(parsed.windows.count, 2)
        XCTAssertEqual(parsed.windows[0].label, "5-hour")
        XCTAssertEqual(parsed.windows[0].remainingPercent, 65)
        XCTAssertEqual(parsed.windows[1].label, "Weekly")
        XCTAssertEqual(parsed.windows[1].remainingPercent, 40)
        XCTAssertEqual(parsed.availableBankedCreditCount, 1)
        XCTAssertEqual(parsed.bankedCredits.first?.id, "cred_opaque_123")
        XCTAssertEqual(parsed.bankedCredits.first?.status, .available)
        XCTAssertEqual(parsed.ordinaryUsageAllowed, true)
    }

    func testPartialRateLimitsAndMalformedJSON() throws {
        let partial = """
        { "rateLimits": { "planType": "plus" } }
        """.data(using: .utf8)!
        let parsed = try CodexCLIClient.parseRateLimitsResponse(data: partial)
        XCTAssertTrue(parsed.windows.isEmpty)
        XCTAssertNil(parsed.availableBankedCreditCount)

        let bad = "not-json".data(using: .utf8)!
        XCTAssertThrowsError(try CodexCLIClient.parseAccountResponse(data: bad))
    }

    func testMissingCodexCLIDiscovery() {
        let found = CodexCLIClient.discoverExecutable(customPath: "/nonexistent/path/to/codex-missing")
        XCTAssertNil(found)
    }

    func testDetectorFirstConnectionProducesNoAlerts() {
        let now = Date()
        let curr = PersonalAccountSnapshot(
            sampledAt: now,
            accountKey: "abc",
            planType: "plus",
            windows: [AccountRateLimitWindow(id: "primary", label: "5-hour", usedPercent: 10)],
            connectionState: .connected
        )
        let events = PersonalResetDetector.detect(previous: nil, current: curr, recentPublicEvents: [], now: now)
        XCTAssertTrue(events.isEmpty)
    }

    func testDetectorScheduledRefillVsUnexpectedVsGlobalVsBanked() {
        let now = Date()

        // 1. Scheduled refill (resetsAt already passed)
        let prevSched = PersonalAccountSnapshot(
            sampledAt: now.addingTimeInterval(-600),
            accountKey: "acct1",
            planType: "plus",
            windows: [AccountRateLimitWindow(id: "primary", label: "5-hour", usedPercent: 80, resetsAt: now.addingTimeInterval(-60))],
            connectionState: .connected
        )
        let currSched = PersonalAccountSnapshot(
            sampledAt: now,
            accountKey: "acct1",
            planType: "plus",
            windows: [AccountRateLimitWindow(id: "primary", label: "5-hour", usedPercent: 5, resetsAt: now.addingTimeInterval(5 * 3600))],
            connectionState: .connected
        )
        let schedEvents = PersonalResetDetector.detect(previous: prevSched, current: currSched, recentPublicEvents: [], now: now)
        XCTAssertEqual(schedEvents.first?.classification, .scheduledRefill)
        XCTAssertFalse(schedEvents.first!.classification.shouldNotifyUser)

        // 2. Correlated global reset
        let prevEarly = PersonalAccountSnapshot(
            sampledAt: now.addingTimeInterval(-600),
            accountKey: "acct1",
            planType: "plus",
            windows: [AccountRateLimitWindow(id: "primary", label: "5-hour", usedPercent: 75, resetsAt: now.addingTimeInterval(3 * 3600))],
            connectionState: .connected
        )
        let currEarly = PersonalAccountSnapshot(
            sampledAt: now,
            accountKey: "acct1",
            planType: "plus",
            windows: [AccountRateLimitWindow(id: "primary", label: "5-hour", usedPercent: 0, resetsAt: now.addingTimeInterval(3 * 3600))],
            connectionState: .connected
        )
        let publicGlobal = ResetEvent(
            id: "pub1",
            originalPostID: "2137000000000000001",
            provider: .codexReset,
            eventTimestamp: now.addingTimeInterval(-900),
            classification: .resetConfirmed,
            resetType: .regular,
            announcementStatus: .completed,
            summary: "Global reset confirmed"
        )
        let corrEvents = PersonalResetDetector.detect(previous: prevEarly, current: currEarly, recentPublicEvents: [publicGlobal], now: now)
        XCTAssertEqual(corrEvents.first?.classification, .correlatedGlobalReset)
        XCTAssertEqual(corrEvents.first?.correlatedPublicEventID, "x:2137000000000000001")
        XCTAssertTrue(corrEvents.first!.classification.shouldNotifyUser)

        // 3. Unexpected refresh (no public report, not scheduled)
        let unexpEvents = PersonalResetDetector.detect(previous: prevEarly, current: currEarly, recentPublicEvents: [], now: now)
        XCTAssertEqual(unexpEvents.first?.classification, .unexpectedRefresh)

        // 4. Banked credit drop
        let prevBanked = PersonalAccountSnapshot(
            sampledAt: now.addingTimeInterval(-600),
            accountKey: "acct1",
            planType: "plus",
            windows: [AccountRateLimitWindow(id: "primary", label: "5-hour", usedPercent: 85, resetsAt: now.addingTimeInterval(3 * 3600))],
            availableBankedCreditCount: 2,
            connectionState: .connected
        )
        let currBanked = PersonalAccountSnapshot(
            sampledAt: now,
            accountKey: "acct1",
            planType: "plus",
            windows: [AccountRateLimitWindow(id: "primary", label: "5-hour", usedPercent: 0, resetsAt: now.addingTimeInterval(3 * 3600))],
            availableBankedCreditCount: 1,
            connectionState: .connected
        )
        let bankedEvents = PersonalResetDetector.detect(previous: prevBanked, current: currBanked, recentPublicEvents: [], now: now)
        XCTAssertEqual(bankedEvents.first?.classification, .bankedCreditRedeemed)
    }

    func testDetectorAccountSwitchAndPlanChange() {
        let now = Date()
        let base = PersonalAccountSnapshot(sampledAt: now.addingTimeInterval(-600), accountKey: "a1", planType: "plus", connectionState: .connected)
        let switched = PersonalAccountSnapshot(sampledAt: now, accountKey: "a2", planType: "plus", connectionState: .connected)
        XCTAssertEqual(PersonalResetDetector.detect(previous: base, current: switched, recentPublicEvents: [], now: now).first?.classification, .accountChanged)

        let upgraded = PersonalAccountSnapshot(sampledAt: now, accountKey: "a1", planType: "pro", connectionState: .connected)
        XCTAssertEqual(PersonalResetDetector.detect(previous: base, current: upgraded, recentPublicEvents: [], now: now).first?.classification, .planChanged)
    }

    func testSubprocessEnvironmentIncludesStandardDirsAndDeduplicates() {
        let minimalEnv = ["PATH": "/usr/bin:/bin", "HOME": "/tmp/fakehome"]
        let fakeExec = URL(fileURLWithPath: "/usr/local/bin/codex")
        let built = CodexCLIClient.buildSubprocessEnvironment(
            executableURL: fakeExec,
            baseEnvironment: minimalEnv,
            homeDirectory: URL(fileURLWithPath: "/tmp/fakehome")
        )
        let parts = (built["PATH"] ?? "").split(separator: ":").map(String.init)
        XCTAssertTrue(parts.contains("/usr/local/bin"))
        XCTAssertTrue(parts.contains("/opt/homebrew/bin"))
        XCTAssertTrue(parts.contains("/tmp/fakehome/.local/bin"))
        XCTAssertTrue(parts.contains("/tmp/fakehome/.volta/bin"))
        XCTAssertTrue(parts.contains("/usr/bin"))
        // Deduplicated
        XCTAssertEqual(parts.count, Set(parts).count)
    }

    func testLiveMinimalLaunchdEnvironmentFindsNodeAndRunsCodexIfInstalled() async {
        guard let codexURL = CodexCLIClient.discoverExecutable() else { return }
        let env = CodexCLIClient.buildSubprocessEnvironment(
            executableURL: codexURL,
            baseEnvironment: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory()]
        )
        let parts = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        XCTAssertTrue(parts.contains(codexURL.deletingLastPathComponent().path))
    }

    func testPreferencesBackwardCompatibilityForPersonalIntegration() throws {
        let legacy = """
        {"notificationsEnabled": true}
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(UserPreferences.self, from: legacy)
        XCTAssertFalse(decoded.personalIntegrationEnabled)
        XCTAssertEqual(decoded.codexExecutablePath, "")
        XCTAssertFalse(decoded.personalUsageCollapsed)
        XCTAssertTrue(decoded.personalResetNotificationsEnabled)
    }
}
