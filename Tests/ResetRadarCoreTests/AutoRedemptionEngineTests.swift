import XCTest
@testable import ResetRadarCore

final class AutoRedemptionEngineTests: XCTestCase {

    private func makeFixture(
        now: Date = Date(),
        expiresIn: TimeInterval = 10 * 60,
        accountKey: String = "acct_authorized",
        creditID: String = "cred_opaque_1"
    ) -> (PersonalAccountSnapshot, UserPreferences) {
        let credit = BankedResetCredit(
            id: creditID,
            resetType: "codexRateLimits",
            status: .available,
            grantedAt: now.addingTimeInterval(-86400),
            expiresAt: now.addingTimeInterval(expiresIn)
        )
        let snap = PersonalAccountSnapshot(
            sampledAt: now,
            accountKey: accountKey,
            planType: "plus",
            availableBankedCreditCount: 1,
            bankedCredits: [credit],
            connectionState: .connected
        )
        var prefs = UserPreferences()
        prefs.personalIntegrationEnabled = true
        prefs.autoRedemptionEnabled = true
        prefs.autoRedemptionLeadTimeMinutes = 15
        prefs.autoRedemptionAuthorizedAccountKey = "acct_authorized"
        return (snap, prefs)
    }

    func testEligibleWhenAllSafetyGatesPass() {
        let now = Date()
        let (snap, prefs) = makeFixture(now: now, expiresIn: 10 * 60)

        let res = AutoRedemptionEngine.evaluateEligibility(
            firstSnapshot: snap,
            confirmationSnapshot: snap,
            preferences: prefs,
            ledger: [],
            now: now
        )
        guard case let .eligible(credit, key, _) = res else {
            return XCTFail("Expected eligible, got \(res)")
        }
        XCTAssertEqual(credit.id, "cred_opaque_1")
        XCTAssertEqual(key.count, 36) // RFC-4122 UUID shape
    }

    func testBlocksWhenDisabledOrUnauthorizedOrAccountSwitched() {
        let now = Date()
        let (snap, basePrefs) = makeFixture(now: now)

        var disabled = basePrefs
        disabled.autoRedemptionEnabled = false
        guard case .ineligible = AutoRedemptionEngine.evaluateEligibility(firstSnapshot: snap, confirmationSnapshot: snap, preferences: disabled, ledger: [], now: now) else {
            return XCTFail("Must block when disabled")
        }

        var unauth = basePrefs
        unauth.autoRedemptionAuthorizedAccountKey = nil
        guard case .ineligible = AutoRedemptionEngine.evaluateEligibility(firstSnapshot: snap, confirmationSnapshot: snap, preferences: unauth, ledger: [], now: now) else {
            return XCTFail("Must block without explicit account authorization")
        }

        let (otherSnap, _) = makeFixture(now: now, accountKey: "acct_other")
        guard case .ineligible = AutoRedemptionEngine.evaluateEligibility(firstSnapshot: otherSnap, confirmationSnapshot: otherSnap, preferences: basePrefs, ledger: [], now: now) else {
            return XCTFail("Must block when active account does not match authorized account")
        }
    }

    func testBlocksOutsideWindowExpiredCanceledAndDisagreeingSnapshots() {
        let now = Date()

        // Too early (60 min left, 15 min lead time)
        let (earlySnap, prefs) = makeFixture(now: now, expiresIn: 60 * 60)
        guard case .ineligible = AutoRedemptionEngine.evaluateEligibility(firstSnapshot: earlySnap, confirmationSnapshot: earlySnap, preferences: prefs, ledger: [], now: now) else {
            return XCTFail("Must block outside redemption window")
        }

        // Already expired
        let (expiredSnap, _) = makeFixture(now: now, expiresIn: -60)
        guard case .ineligible = AutoRedemptionEngine.evaluateEligibility(firstSnapshot: expiredSnap, confirmationSnapshot: expiredSnap, preferences: prefs, ledger: [], now: now) else {
            return XCTFail("Must block expired credit")
        }

        // Canceled
        let (dueSnap, basePrefs) = makeFixture(now: now, expiresIn: 10 * 60)
        var canceledPrefs = basePrefs
        canceledPrefs.canceledRedemptionCreditIDs.insert("cred_opaque_1")
        guard case .ineligible = AutoRedemptionEngine.evaluateEligibility(firstSnapshot: dueSnap, confirmationSnapshot: dueSnap, preferences: canceledPrefs, ledger: [], now: now) else {
            return XCTFail("Must block canceled credit")
        }

        // Two snapshots disagree on credit ID
        let (otherCreditSnap, _) = makeFixture(now: now, expiresIn: 10 * 60, creditID: "cred_different")
        guard case .ineligible = AutoRedemptionEngine.evaluateEligibility(firstSnapshot: otherCreditSnap, confirmationSnapshot: dueSnap, preferences: basePrefs, ledger: [], now: now) else {
            return XCTFail("Must block when two fresh snapshots disagree")
        }
    }

    func testDeterministicIdempotencyAndLedgerDeduplication() {
        let now = Date()
        let (snap, prefs) = makeFixture(now: now, expiresIn: 10 * 60)
        let expiresAt = snap.bankedCredits[0].expiresAt!
        let key1 = AutoRedemptionEngine.deterministicIdempotencyKey(accountKey: "acct_authorized", creditID: "cred_opaque_1", expiresAt: expiresAt)
        let key2 = AutoRedemptionEngine.deterministicIdempotencyKey(accountKey: "acct_authorized", creditID: "cred_opaque_1", expiresAt: expiresAt)
        XCTAssertEqual(key1, key2)

        let terminalRecord = AutoRedemptionRecord(
            idempotencyKey: key1,
            creditID: "cred_opaque_1",
            accountKey: "acct_authorized",
            expiresAt: expiresAt,
            resetType: "codexRateLimits",
            status: .completed,
            attemptedAt: now
        )
        guard case .ineligible = AutoRedemptionEngine.evaluateEligibility(firstSnapshot: snap, confirmationSnapshot: snap, preferences: prefs, ledger: [terminalRecord], now: now) else {
            return XCTFail("Must block duplicate redemption after terminal outcome")
        }

        // Uncertain outcome preserves eligibility for safe reconciliation using the SAME key
        var uncertainRecord = terminalRecord
        uncertainRecord.status = .uncertain
        guard case let .eligible(_, reusedKey, _) = AutoRedemptionEngine.evaluateEligibility(firstSnapshot: snap, confirmationSnapshot: snap, preferences: prefs, ledger: [uncertainRecord], now: now) else {
            return XCTFail("Uncertain state should allow safe reconciliation")
        }
        XCTAssertEqual(reusedKey, key1)
    }

    func testConsumeOutcomeParserFailsClosedOnUnknownOutcome() throws {
        XCTAssertEqual(try CodexCLIClient.parseConsumeOutcome(data: #"{"outcome":"reset"}"#.data(using: .utf8)!), .reset)
        XCTAssertEqual(try CodexCLIClient.parseConsumeOutcome(data: #"{"outcome":"alreadyRedeemed"}"#.data(using: .utf8)!), .alreadyRedeemed)
        XCTAssertEqual(try CodexCLIClient.parseConsumeOutcome(data: #"{"outcome":"nothingToReset"}"#.data(using: .utf8)!), .nothingToReset)
        XCTAssertEqual(try CodexCLIClient.parseConsumeOutcome(data: #"{"outcome":"noCredit"}"#.data(using: .utf8)!), .noCredit)
        XCTAssertThrowsError(try CodexCLIClient.parseConsumeOutcome(data: #"{"outcome":"unexpectedNewStatus"}"#.data(using: .utf8)!))
    }

    func testPendingRecordAfterCrashReusesExactSameIdempotencyKey() {
        let now = Date()
        let (snap, prefs) = makeFixture(now: now, expiresIn: 4 * 60)
        let expiresAt = snap.bankedCredits[0].expiresAt!
        let key = AutoRedemptionEngine.deterministicIdempotencyKey(
            accountKey: "acct_authorized",
            creditID: "cred_opaque_1",
            expiresAt: expiresAt
        )
        let pendingAfterCrash = AutoRedemptionRecord(
            idempotencyKey: key,
            creditID: "cred_opaque_1",
            accountKey: "acct_authorized",
            expiresAt: expiresAt,
            resetType: "codexRateLimits",
            status: .pending,
            attemptedAt: now.addingTimeInterval(-90)
        )
        guard case let .eligible(_, reusedKey, _) = AutoRedemptionEngine.evaluateEligibility(
            firstSnapshot: snap,
            confirmationSnapshot: snap,
            preferences: prefs,
            ledger: [pendingAfterCrash],
            now: now
        ) else {
            return XCTFail("Pending record after crash must reconcile with same deterministic key")
        }
        XCTAssertEqual(reusedKey, key)
    }

    func testDiagnosticSanitizationRedactsEmailAndTokens() {
        let dirty = "auth failed for alice@example.com with Bearer abcDEF123456 and sk-1234567890abcdef"
        let clean = CodexCLIClient.sanitizeDiagnostic(dirty)
        XCTAssertFalse(clean.contains("alice@example.com"))
        XCTAssertFalse(clean.contains("abcDEF123456"))
        XCTAssertFalse(clean.contains("sk-1234567890abcdef"))
        XCTAssertTrue(clean.contains("[redacted-email]"))
        XCTAssertTrue(clean.contains("Bearer [redacted]"))
        XCTAssertTrue(clean.contains("[redacted-token]"))
    }

    func testLeadTimeSchedulingAcrossAllOptions() {
        let exp = Date(timeIntervalSince1970: 2_000_000_000)
        for mins in AutoRedemptionEngine.allowedLeadTimesMinutes {
            let trigger = AutoRedemptionEngine.scheduledRedemptionTime(expiresAt: exp, leadTimeMinutes: mins)
            XCTAssertEqual(exp.timeIntervalSince(trigger), TimeInterval(mins * 60), accuracy: 0.01)
        }
    }

    func testAutoRedemptionPreferencesBackwardCompatibility() throws {
        let decoded = try JSONDecoder().decode(UserPreferences.self, from: "{}".data(using: .utf8)!)
        XCTAssertFalse(decoded.autoRedemptionEnabled)
        XCTAssertEqual(decoded.autoRedemptionLeadTimeMinutes, 15)
        XCTAssertNil(decoded.autoRedemptionAuthorizedAccountKey)
        XCTAssertTrue(decoded.canceledRedemptionCreditIDs.isEmpty)
    }
}
