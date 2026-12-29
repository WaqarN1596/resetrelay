import XCTest
@testable import ResetRadarCore

final class ScheduledPhoneReminderTests: XCTestCase {

    private func basePrefs() -> UserPreferences {
        var p = UserPreferences()
        p.personalIntegrationEnabled = true
        p.phoneNotificationsEnabled = true
        p.phoneNotifyBankedExpiry = true
        p.bankedExpiryRemindersEnabled = true
        p.enabledExpiryReminderIntervals = [1440, 360, 60, 15]
        p.ntfyServerURL = "https://ntfy.sh"
        p.ntfyTopic = "resetrelay-testtopic1234"
        return p
    }

    func testRandomTopicAndOpaqueSequenceIDDoNotExposeIdentifiers() {
        let t1 = ScheduledPhoneReminderEngine.generateRandomTopic()
        let t2 = ScheduledPhoneReminderEngine.generateRandomTopic()
        XCTAssertNotEqual(t1, t2)
        XCTAssertTrue(t1.hasPrefix("resetrelay-"))

        let s1 = ScheduledPhoneReminderEngine.generateOpaqueSequenceID()
        let s2 = ScheduledPhoneReminderEngine.generateOpaqueSequenceID()
        XCTAssertNotEqual(s1, s2)
        XCTAssertTrue(s1.hasPrefix("rr-"))

        let key = ScheduledPhoneReminderEngine.localCreditKey(accountKey: "acct_secret", creditID: "cred_real_99")
        XCTAssertFalse(key.contains("acct_secret"))
        XCTAssertFalse(key.contains("cred_real_99"))
    }

    func testSubscriptionDeepLinkAndHTTPSEnforcement() {
        let link = ScheduledPhoneReminderEngine.subscriptionDeepLink(serverURL: "https://ntfy.sh", topic: "my-topic")
        XCTAssertEqual(link?.absoluteString, "ntfy://ntfy.sh/my-topic")

        let selfHosted = ScheduledPhoneReminderEngine.subscriptionDeepLink(serverURL: "https://ntfy.example.com:8443/", topic: "/my-topic/")
        XCTAssertEqual(selfHosted?.absoluteString, "ntfy://ntfy.example.com:8443/my-topic")

        XCTAssertTrue(ScheduledPhoneReminderEngine.isAllowedServerURL("https://ntfy.sh", allowInsecureLocal: false))
        XCTAssertFalse(ScheduledPhoneReminderEngine.isAllowedServerURL("http://ntfy.example.com", allowInsecureLocal: true))
        XCTAssertFalse(ScheduledPhoneReminderEngine.isAllowedServerURL("http://localhost:8080", allowInsecureLocal: false))
        XCTAssertTrue(ScheduledPhoneReminderEngine.isAllowedServerURL("http://localhost:8080", allowInsecureLocal: true))
        XCTAssertTrue(ScheduledPhoneReminderEngine.isAllowedServerURL("http://127.0.0.1:8080", allowInsecureLocal: true))
    }

    func testSchedulesWithinHorizonSkipsOutsideAndUsesHonestCopy() {
        let now = Date()
        // Credit expires in 80h -> 24h reminder is 56h away (inside 72h), 6h/1h/15m are > 72h away (outside!)
        let credit = BankedResetCredit(
            id: "c1",
            resetType: "codexRateLimits",
            status: .available,
            grantedAt: now.addingTimeInterval(-3600),
            expiresAt: now.addingTimeInterval(80 * 3600)
        )
        let snap = PersonalAccountSnapshot(
            sampledAt: now,
            accountKey: "acct1",
            availableBankedCreditCount: 1,
            bankedCredits: [credit],
            connectionState: .connected
        )
        let actions = ScheduledPhoneReminderEngine.planActions(
            snapshot: snap,
            existingRecords: [],
            preferences: basePrefs(),
            now: now
        )
        XCTAssertEqual(actions.count, 1)
        guard case let .schedule(rec, _, body) = actions[0] else {
            return XCTFail("Expected schedule action")
        }
        XCTAssertEqual(rec.intervalMinutes, 1440)
        XCTAssertTrue(body.contains("may expire"))
        XCTAssertTrue(body.contains("previously detected"))
        XCTAssertFalse(rec.sequenceID.contains("c1"))
    }

    func testDeduplicatesUnchangedUpdatesOnExpiryShiftAndCancelsWhenRedeemedOrDisabled() {
        let now = Date()
        let exp = now.addingTimeInterval(2 * 3600)
        let credit = BankedResetCredit(id: "c1", resetType: "codexRateLimits", status: .available, grantedAt: now.addingTimeInterval(-3600), expiresAt: exp)
        let snap = PersonalAccountSnapshot(sampledAt: now, accountKey: "acct1", availableBankedCreditCount: 1, bankedCredits: [credit], connectionState: .connected)
        var prefs = basePrefs()
        prefs.enabledExpiryReminderIntervals = [60]

        let first = ScheduledPhoneReminderEngine.planActions(snapshot: snap, existingRecords: [], preferences: prefs, now: now)
        XCTAssertEqual(first.count, 1)
        guard case let .schedule(rec, _, _) = first[0] else { return XCTFail() }

        // Duplicate poll with unchanged expiry -> NO actions
        let second = ScheduledPhoneReminderEngine.planActions(snapshot: snap, existingRecords: [rec], preferences: prefs, now: now)
        XCTAssertTrue(second.isEmpty)

        // Expiry shifts by 10 minutes -> .update action reusing same sequenceID
        let shiftedCredit = BankedResetCredit(id: "c1", resetType: "codexRateLimits", status: .available, grantedAt: now.addingTimeInterval(-3600), expiresAt: exp.addingTimeInterval(600))
        let shiftedSnap = PersonalAccountSnapshot(sampledAt: now, accountKey: "acct1", availableBankedCreditCount: 1, bankedCredits: [shiftedCredit], connectionState: .connected)
        let third = ScheduledPhoneReminderEngine.planActions(snapshot: shiftedSnap, existingRecords: [rec], preferences: prefs, now: now)
        guard case let .update(updatedRec, _, _) = third.first else { return XCTFail("Expected update action") }
        XCTAssertEqual(updatedRec.sequenceID, rec.sequenceID)

        // Credit redeemed -> .cancel action
        let emptySnap = PersonalAccountSnapshot(sampledAt: now, accountKey: "acct1", availableBankedCreditCount: 0, bankedCredits: [], connectionState: .connected)
        let cancelRedeemed = ScheduledPhoneReminderEngine.planActions(snapshot: emptySnap, existingRecords: [rec], preferences: prefs, now: now)
        guard case .cancel = cancelRedeemed.first else { return XCTFail("Expected cancel action when credit disappears") }

        // Transient offline snapshot -> does NOT cancel queued reminders!
        let offlineSnap = PersonalAccountSnapshot(sampledAt: now, accountKey: "acct1", connectionState: .error)
        let offlineActions = ScheduledPhoneReminderEngine.planActions(snapshot: offlineSnap, existingRecords: [rec], preferences: prefs, now: now)
        XCTAssertTrue(offlineActions.isEmpty)

        // Phone notifications disabled -> .cancel action
        var disabledPrefs = prefs
        disabledPrefs.phoneNotificationsEnabled = false
        let cancelDisabled = ScheduledPhoneReminderEngine.planActions(snapshot: snap, existingRecords: [rec], preferences: disabledPrefs, now: now)
        guard case .cancel = cancelDisabled.first else { return XCTFail("Expected cancel when phone notifications disabled") }

        // Account switched -> cancels previous account's reminder & schedules new account's
        let acct2Snap = PersonalAccountSnapshot(sampledAt: now, accountKey: "acct2", availableBankedCreditCount: 1, bankedCredits: [credit], connectionState: .connected)
        let switchActions = ScheduledPhoneReminderEngine.planActions(snapshot: acct2Snap, existingRecords: [rec], preferences: prefs, now: now)
        XCTAssertEqual(switchActions.count, 2)
    }

    func testStaleSnapshotDoesNotScheduleOrCancelReminders() {
        let now = Date()
        let exp = now.addingTimeInterval(2 * 3600)
        let rec = ScheduledPhoneReminderRecord(
            localCreditKey: "abc",
            intervalMinutes: 60,
            sequenceID: "rr-1122334455667788",
            scheduledDeliveryAt: now.addingTimeInterval(3600),
            expiresAt: exp,
            serverURL: "https://ntfy.sh",
            topic: "resetrelay-testtopic1234",
            status: .scheduled,
            lastUpdatedAt: now
        )
        let stale = PersonalAccountSnapshot(sampledAt: now.addingTimeInterval(-3600), accountKey: "acct1", availableBankedCreditCount: 0, bankedCredits: [], connectionState: .connected)
        let actions = ScheduledPhoneReminderEngine.planActions(snapshot: stale, existingRecords: [rec], preferences: basePrefs(), now: now)
        XCTAssertTrue(actions.isEmpty)
    }

    func testPreferencesAndPersistenceBackwardCompatibilityForV06A() throws {
        let decodedPrefs = try JSONDecoder().decode(UserPreferences.self, from: "{}".data(using: .utf8)!)
        XCTAssertTrue(decodedPrefs.phoneNotifyPersonalResets)
        XCTAssertTrue(decodedPrefs.phoneNotifyAutoRedemption)
        XCTAssertTrue(decodedPrefs.phoneNotifyBankedExpiry)
        XCTAssertFalse(decodedPrefs.allowInsecureLocalNtfy)

        let decodedState = try JSONDecoder().decode(PersistedRadarState.self, from: "{}".data(using: .utf8)!)
        XCTAssertTrue(decodedState.scheduledPhoneReminders.isEmpty)
    }
}
