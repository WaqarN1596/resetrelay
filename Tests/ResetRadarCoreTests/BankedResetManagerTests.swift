import XCTest
@testable import ResetRadarCore

final class BankedResetManagerTests: XCTestCase {

    func testNoAvailableCreditsHidesSection() {
        let now = Date()
        let snap = PersonalAccountSnapshot(
            sampledAt: now,
            accountKey: "acct1",
            availableBankedCreditCount: 0,
            bankedCredits: [],
            connectionState: .connected
        )
        let summary = BankedResetManager.summarize(snapshot: snap, now: now)
        XCTAssertTrue(summary.hasKnownCreditData)
        XCTAssertEqual(summary.availableCount, 0)
        XCTAssertFalse(summary.shouldDisplaySection)
    }

    func testMissingCreditInfoIsNotTreatedAsZero() {
        let now = Date()
        let snap = PersonalAccountSnapshot(
            sampledAt: now,
            accountKey: "acct1",
            availableBankedCreditCount: nil,
            bankedCredits: [],
            connectionState: .connected
        )
        let summary = BankedResetManager.summarize(snapshot: snap, now: now)
        XCTAssertFalse(summary.hasKnownCreditData)
        XCTAssertNil(summary.availableCount)
        XCTAssertFalse(summary.shouldDisplaySection)
    }

    func testMultipleCreditsSortedByEarliestExpirationAndLifecycleClassified() {
        let now = Date()
        let cLater = BankedResetCredit(id: "later", resetType: "codexRateLimits", status: .available, grantedAt: now.addingTimeInterval(-86400), expiresAt: now.addingTimeInterval(72 * 3600))
        let cSoon = BankedResetCredit(id: "soon", resetType: "codexRateLimits", status: .available, grantedAt: now.addingTimeInterval(-86400), expiresAt: now.addingTimeInterval(12 * 3600))
        let cExpired = BankedResetCredit(id: "exp", resetType: "codexRateLimits", status: .available, grantedAt: now.addingTimeInterval(-86400 * 10), expiresAt: now.addingTimeInterval(-60))
        let cRedeemed = BankedResetCredit(id: "red", resetType: "codexRateLimits", status: .redeemed, grantedAt: now.addingTimeInterval(-86400 * 5), expiresAt: now.addingTimeInterval(3600))

        let snap = PersonalAccountSnapshot(
            sampledAt: now,
            accountKey: "acct1",
            availableBankedCreditCount: 2,
            bankedCredits: [cLater, cExpired, cRedeemed, cSoon],
            connectionState: .connected
        )
        let summary = BankedResetManager.summarize(snapshot: snap, now: now)
        XCTAssertTrue(summary.shouldDisplaySection)
        XCTAssertEqual(summary.mostUrgentAvailable?.id, "soon")
        XCTAssertTrue(summary.mostUrgentAvailable?.isEarliestExpiring ?? false)
        XCTAssertEqual(summary.credits.first(where: { $0.id == "exp" })?.lifecycleState, .expired)
        XCTAssertEqual(summary.credits.first(where: { $0.id == "red" })?.lifecycleState, .redeemed)
    }

    func testUsagePacingCalculationExample() throws {
        let now = Date()
        let expiresAt = now.addingTimeInterval(18.5 * 3600)
        let credit = BankedResetCredit(id: "c1", resetType: "codexRateLimits", status: .available, grantedAt: now.addingTimeInterval(-86400), expiresAt: expiresAt)
        let weekly = AccountRateLimitWindow(id: "secondary", label: "Weekly", usedPercent: 65, windowDurationMins: 10080, resetsAt: now.addingTimeInterval(5 * 86400))

        let snap = PersonalAccountSnapshot(
            sampledAt: now,
            accountKey: "acct1",
            windows: [weekly],
            availableBankedCreditCount: 1,
            bankedCredits: [credit],
            connectionState: .connected
        )
        let summary = BankedResetManager.summarize(snapshot: snap, now: now)
        let pacing = try XCTUnwrap(summary.pacingPlan)
        XCTAssertEqual(pacing.remainingPercent, 35)
        XCTAssertEqual(pacing.requiredPercentPerHour, 35.0 / 18.5, accuracy: 0.01)
        XCTAssertFalse(pacing.scheduledRefillBeforeExpiry)
        XCTAssertTrue(pacing.summaryNote.contains("1.89"))
    }

    func testScheduledRefillBeforeExpiryExplainsImplication() throws {
        let now = Date()
        let credit = BankedResetCredit(id: "c1", resetType: "codexRateLimits", status: .available, grantedAt: now.addingTimeInterval(-86400), expiresAt: now.addingTimeInterval(48 * 3600))
        let weekly = AccountRateLimitWindow(id: "secondary", label: "Weekly", usedPercent: 50, windowDurationMins: 10080, resetsAt: now.addingTimeInterval(12 * 3600))

        let snap = PersonalAccountSnapshot(
            sampledAt: now,
            accountKey: "acct1",
            windows: [weekly],
            availableBankedCreditCount: 1,
            bankedCredits: [credit],
            connectionState: .connected
        )
        let pacing = try XCTUnwrap(BankedResetManager.summarize(snapshot: snap, now: now).pacingPlan)
        XCTAssertTrue(pacing.scheduledRefillBeforeExpiry)
        XCTAssertTrue(pacing.summaryNote.lowercased().contains("refill"))
    }

    func testZeroRemainingAllowanceHandledGracefully() throws {
        let now = Date()
        let credit = BankedResetCredit(id: "c1", resetType: "codexRateLimits", status: .available, grantedAt: now.addingTimeInterval(-86400), expiresAt: now.addingTimeInterval(10 * 3600))
        let weekly = AccountRateLimitWindow(id: "secondary", label: "Weekly", usedPercent: 100, windowDurationMins: 10080)
        let snap = PersonalAccountSnapshot(sampledAt: now, accountKey: "acct1", windows: [weekly], availableBankedCreditCount: 1, bankedCredits: [credit], connectionState: .connected)
        let pacing = try XCTUnwrap(BankedResetManager.summarize(snapshot: snap, now: now).pacingPlan)
        XCTAssertEqual(pacing.remainingPercent, 0)
        XCTAssertTrue(pacing.summaryNote.lowercased().contains("exhausted"))
    }

    func testReminderSelectsMostUrgentOnlyDedupsAndRespectsStalenessAndAccount() {
        let now = Date()
        let credit = BankedResetCredit(id: "c1", resetType: "codexRateLimits", status: .available, grantedAt: now.addingTimeInterval(-86400), expiresAt: now.addingTimeInterval(45 * 60))
        let snap = PersonalAccountSnapshot(sampledAt: now, accountKey: "acctA", availableBankedCreditCount: 1, bankedCredits: [credit], connectionState: .connected)

        // Crossing 24h, 6h, and 1h simultaneously (e.g. after sleep) emits ONLY the 1h (most urgent) reminder
        let due = BankedResetManager.selectDueReminders(snapshot: snap, enabledIntervalsMinutes: [1440, 360, 60, 15], alreadySentKeys: [], now: now)
        XCTAssertEqual(due.count, 1)
        XCTAssertEqual(due[0].interval, .oneHour)

        // Deduplicated on subsequent poll / restart
        let again = BankedResetManager.selectDueReminders(snapshot: snap, enabledIntervalsMinutes: [1440, 360, 60, 15], alreadySentKeys: [due[0].dedupKey], now: now)
        XCTAssertTrue(again.isEmpty)

        // Different account produces independent reminder key
        let snapB = PersonalAccountSnapshot(sampledAt: now, accountKey: "acctB", availableBankedCreditCount: 1, bankedCredits: [credit], connectionState: .connected)
        let dueB = BankedResetManager.selectDueReminders(snapshot: snapB, enabledIntervalsMinutes: [1440, 360, 60, 15], alreadySentKeys: [due[0].dedupKey], now: now)
        XCTAssertEqual(dueB.count, 1)

        // Stale snapshot (> 30m old) suppresses reminders
        let staleSnap = PersonalAccountSnapshot(sampledAt: now.addingTimeInterval(-3600), accountKey: "acctA", availableBankedCreditCount: 1, bankedCredits: [credit], connectionState: .connected)
        let staleDue = BankedResetManager.selectDueReminders(snapshot: staleSnap, enabledIntervalsMinutes: [1440, 360, 60, 15], alreadySentKeys: [], now: now)
        XCTAssertTrue(staleDue.isEmpty)
    }

    func testDisabledIntegrationHidesBankedSectionAndSuppressesReminders() {
        let now = Date()
        let disabled = PersonalAccountSnapshot(sampledAt: now, connectionState: .disabled)
        XCTAssertFalse(BankedResetManager.summarize(snapshot: disabled, now: now).shouldDisplaySection)
        XCTAssertTrue(BankedResetManager.selectDueReminders(snapshot: disabled, enabledIntervalsMinutes: [1440, 360, 60, 15], alreadySentKeys: [], now: now).isEmpty)
    }

    func testBankedPreferencesBackwardCompatibility() throws {
        let legacy = "{}".data(using: .utf8)!
        let decoded = try JSONDecoder().decode(UserPreferences.self, from: legacy)
        XCTAssertFalse(decoded.bankedResetsExpanded)
        XCTAssertTrue(decoded.bankedExpiryRemindersEnabled)
        XCTAssertEqual(decoded.enabledExpiryReminderIntervals, [1440, 360, 60, 15])
    }
}
