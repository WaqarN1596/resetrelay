import XCTest
@testable import ResetRadarCore

final class StatusTimingNotificationTests: XCTestCase {
    private let iso = ISO8601DateFormatter()

    private func date(_ s: String) -> Date {
        iso.date(from: s)!
    }

    // MARK: - 1. Status Aggregation & Consistency

    func testAnnouncementSignalPreventsLowLikelihoodInconsistency() {
        // Exact reported scenario:
        // Primary forecast: 44% (24h) / 69% (48h), TiboSay: 95%,
        // Latest Tibo signal: "We will reset again tomorrow" (in signals ONLY, before events sync)
        let postTS = date("2026-12-29T00:58:05Z")
        let now = date("2026-12-29T04:00:00Z")
        let primaryForecast = ResetForecast(
            provider: .codexReset,
            scope: .globalOrBanked,
            updatedAt: now,
            probability24h: 0.44,
            probability48h: 0.69,
            confidence: "medium"
        )
        let tiboForecast = ResetForecast(
            provider: .tiboSay,
            scope: .providerEstimate,
            updatedAt: now,
            probability24h: 0.95
        )
        let signal = ResetSignal(
            id: "ts-radar-2137714741552595054",
            originalPostID: "2137714741552595054",
            timestamp: postTS,
            text: "We will reset again tomorrow",
            sourceURL: "https://x.com/thsottiaux/status/2137714741552595054",
            provider: .tiboSay,
            classification: .officialAnnouncement,
            announcementStatus: .announced
        )
        let prevReset = ResetEvent(
            id: "cr-2137685978311720999",
            originalPostID: "2137685978311720999",
            provider: .codexReset,
            eventTimestamp: date("2026-12-28T23:32:02Z"),
            classification: .resetConfirmed,
            resetType: .regular,
            announcementStatus: .completed,
            summary: "Ship a reset by 4pm PST"
        )

        let engine = ResetIntelligenceEngine()
        let snap = engine.buildSnapshot(
            results: [
                ProviderFetchResult(provider: .codexReset, forecast: primaryForecast, events: [prevReset]),
                ProviderFetchResult(provider: .tiboSay, forecast: tiboForecast, signals: [signal])
            ],
            sourceStatuses: [
                SourceStatus(provider: .codexReset, state: .healthy, lastSuccessAt: now),
                SourceStatus(provider: .tiboSay, state: .healthy, lastSuccessAt: now)
            ],
            previousSnapshot: nil,
            acknowledgedEventIDs: ["x:2137685978311720999"],
            lastSeenResetID: "x:2137685978311720999",
            hasCompletedInitialSync: true,
            preferences: UserPreferences(),
            now: now
        )

        XCTAssertEqual(snap.state, .announced, "Active official announcement must override 44%/69% forecast")
        XCTAssertEqual(snap.primaryForecast?.percent24h, 44)
        XCTAssertEqual(snap.primaryForecast?.percent48h, 69)
        XCTAssertEqual(snap.secondaryForecasts.first?.percent24h, 95)
        let timing = snap.activeEvent?.resolvedTiming()
        XCTAssertEqual(timing?.precision, .dateOnly)
        XCTAssertEqual(timing?.expectedDateLabel, "Dec 29")
        XCTAssertNil(timing?.scheduledAt, "Must never manufacture a scheduled countdown from midnight")
        XCTAssertEqual(timing?.subtitle(now: now), "Expected Dec 29 · Exact time unknown")
        XCTAssertEqual(timing?.menuBarLabel(now: now), "Soon")
    }

    func testCodexResetOfficialSignalParsedFromForecastJSON() throws {
        let json = """
        {
          "mode": "announced",
          "updated_at": "2026-12-29T04:24:49Z",
          "probabilities": { "rounded_24h": 11, "rounded_48h": 21 },
          "reset_outlook": {
            "scope": "global_or_new_banked",
            "probabilities": { "rounded_24h": 44, "rounded_48h": 69 },
            "confidence": "medium"
          },
          "official_signal": {
            "tweet_id": "2137714741552595054",
            "summary": "We will reset again tomorrow",
            "at": "2026-12-29T00:58:05Z",
            "url": "https://x.com/thsottiaux/status/2137714741552595054",
            "signal_type": "dated_commitment",
            "window": {
              "label": "end of Tuesday",
              "end_at": "2026-12-30T07:59:59Z",
              "time_zone": "America/Los_Angeles",
              "target_kind": "deadline",
              "target_at": "2026-12-30T07:59:59Z"
            }
          }
        }
        """.data(using: .utf8)!

        let parsed = try CodexResetProvider.parseForecast(data: json, now: date("2026-12-29T04:25:00Z"))
        let ev = try XCTUnwrap(parsed.officialSignalEvent)
        XCTAssertEqual(ev.classification, .officialAnnouncement)
        XCTAssertEqual(ev.timingPrecision, .dateOnly)
        XCTAssertNil(ev.scheduledTime)
        XCTAssertEqual(ev.expectedDateLabel, "Dec 29")
        XCTAssertNotNil(ev.expectedDeadline, "Internal expiration deadline preserved")
    }

    func testPartialAsyncProviderRefreshRetainsAuthoritativeSignal() {
        let now = date("2026-12-29T04:00:00Z")
        let signal = ResetSignal(
            id: "s1",
            originalPostID: "2137714741552595054",
            timestamp: date("2026-12-29T00:58:05Z"),
            text: "We will reset again tomorrow",
            provider: .tiboSay,
            classification: .officialAnnouncement,
            announcementStatus: .announced,
            timingPrecision: .dateOnly,
            expectedDateLabel: "Dec 29"
        )
        let previous = ResetSnapshot(
            generatedAt: now.addingTimeInterval(-120),
            state: .announced,
            latestSignal: signal,
            primaryForecast: ResetForecast(provider: .codexReset, scope: .globalOrBanked, updatedAt: now, probability24h: 0.44)
        )
        // Secondary refresh returns empty signals (e.g. codex-resets.com updated alone)
        let engine = ResetIntelligenceEngine()
        let next = engine.buildSnapshot(
            results: [ProviderFetchResult(provider: .codexResets)],
            sourceStatuses: [SourceStatus(provider: .codexResets, state: .healthy, lastSuccessAt: now)],
            previousSnapshot: previous,
            acknowledgedEventIDs: [],
            preferences: UserPreferences(),
            now: now
        )
        XCTAssertEqual(next.state, .announced)
        XCTAssertEqual(next.latestSignal?.originalPostID, "2137714741552595054")
    }

    func testExpiredAndFulfilledAnnouncementsDoNotStayActive() {
        let postTS = date("2026-12-27T20:00:00Z")
        let announcement = ResetEvent(
            id: "ann-1",
            originalPostID: "1111111111111111",
            provider: .codexReset,
            eventTimestamp: postTS,
            classification: .officialAnnouncement,
            resetType: .regular,
            announcementStatus: .announced,
            summary: "We will reset again tomorrow",
            expectedDeadline: date("2026-12-29T07:59:59Z"),
            timingPrecision: .dateOnly,
            expectedDateLabel: "Dec 28"
        )
        // Case A: Fulfilled by newer confirmed reset
        let confirmed = ResetEvent(
            id: "conf-1",
            originalPostID: "2222222222222222",
            provider: .codexReset,
            eventTimestamp: date("2026-12-28T23:30:00Z"),
            classification: .resetConfirmed,
            resetType: .regular,
            announcementStatus: .completed,
            summary: "Reset done"
        )
        let fulfilledState = ResetStateMachine.evaluate(StateEvaluationContext(
            now: date("2026-12-29T04:00:00Z"),
            acknowledgedEventIDs: ["x:2222222222222222"],
            events: [confirmed, announcement]
        ))
        XCTAssertEqual(fulfilledState.state, .idle)

        // Case B: Expired past end-of-day PT with no confirmation
        let expiredState = ResetStateMachine.evaluate(StateEvaluationContext(
            now: date("2026-12-29T10:00:00Z"),
            events: [announcement]
        ))
        XCTAssertEqual(expiredState.state, .idle)
    }

    // MARK: - 2. Countdown & Announcement Timing Rules

    func testDateOnlyRelativeTomorrowAnchoredToPostTimestampNotNow() {
        // Posted Dec 28 at 4:58 PM PST (2026-12-29T00:58:05Z) -> "tomorrow" MUST be Dec 29 even when viewed on Dec 29!
        let postTS = date("2026-12-29T00:58:05Z")
        let timing = AnnouncementTimingResolver.resolve(
            text: "We will reset again tomorrow",
            postTimestamp: postTS,
            providerDeadline: date("2026-12-30T08:00:00Z"),
            providerTimeZoneID: "America/Los_Angeles",
            providerWindowLabel: "By 12:00 AM PT"
        )
        XCTAssertEqual(timing.precision, .dateOnly)
        XCTAssertNil(timing.scheduledAt)
        XCTAssertEqual(timing.expectedDateLabel, "Dec 29")
        XCTAssertEqual(timing.menuBarLabel(now: date("2026-12-29T18:00:00Z")), "Soon")
        XCTAssertEqual(timing.subtitle(now: date("2026-12-29T18:00:00Z")), "Expected Dec 29 · Exact time unknown")
    }

    func testExactScheduledTimeProducesCountdownAndPastDueNeverImpliesReset() {
        // Posted Dec 28 at 4:00 PM PST -> "Reset tomorrow at 4 PM PT" = 2026-12-30T00:00:00Z
        let postTS = date("2026-12-29T00:00:00Z")
        let timing = AnnouncementTimingResolver.resolve(
            text: "Reset tomorrow at 4 PM PT",
            postTimestamp: postTS
        )
        XCTAssertEqual(timing.precision, .exactTime)
        XCTAssertEqual(timing.scheduledAt, date("2026-12-30T00:00:00Z"))
        let before = date("2026-12-29T20:00:00Z")
        XCTAssertEqual(timing.headline(for: .announced, now: before), "Reset scheduled")
        XCTAssertEqual(timing.menuBarLabel(now: before), "4h")
        XCTAssertFalse(timing.hasPassedUnconfirmed(now: before))

        // After scheduled time without confirmation
        let after = date("2026-12-30T00:10:00Z")
        XCTAssertTrue(timing.hasPassedUnconfirmed(now: after))
        XCTAssertEqual(timing.headline(for: .announced, now: after), "Reset scheduled time passed")
        XCTAssertEqual(timing.menuBarLabel(now: after), "Due")
        XCTAssertTrue(timing.subtitle(now: after)?.contains("awaiting confirmation") == true)
    }

    func testApproximateWindowAndRollingOutLabels() {
        let postTS = date("2026-12-29T16:00:00Z")
        let timing = AnnouncementTimingResolver.resolve(
            text: "Reset sometime this afternoon",
            postTimestamp: postTS
        )
        XCTAssertEqual(timing.precision, .approximateWindow)
        XCTAssertNil(timing.scheduledAt)
        XCTAssertEqual(timing.menuBarLabel(now: postTS), "Soon")
        XCTAssertEqual(timing.subtitle(now: postTS), "Expected Dec 29, this afternoon · Approx.")

        let rolling = AnnouncementTiming(precision: .unspecified)
        XCTAssertEqual(rolling.headline(for: .rollingOut, now: postTS), "Reset rollout in progress")
    }

    func testSyntheticMidnightDeadlineRejectedAsExactTime() {
        XCTAssertTrue(AnnouncementTimingResolver.isSyntheticEndOfDay(date("2026-12-30T08:00:00Z"), providerWindowLabel: "By 12:00 AM PT"))
        XCTAssertTrue(AnnouncementTimingResolver.isSyntheticEndOfDay(date("2026-12-30T07:59:59Z"), providerWindowLabel: "end of Tuesday"))
        XCTAssertFalse(AnnouncementTimingResolver.isSyntheticEndOfDay(date("2026-12-30T00:00:00Z"))) // 4 PM PST
    }

    // MARK: - 3. Notification Policy & Sleep/Wake Missed Event Recovery

    func testMissedResetDuringSleepIsNotifiedOnWakeButOldHistoryIsSuppressed() {
        let wakeNow = date("2026-12-29T08:00:00Z")
        let recentReset = ResetEvent(
            id: "r-recent",
            originalPostID: "3333333333333333",
            provider: .codexReset,
            eventTimestamp: wakeNow.addingTimeInterval(-6 * 3600), // happened 6h ago while asleep
            classification: .resetConfirmed,
            resetType: .regular,
            announcementStatus: .completed,
            summary: "Global reset completed overnight"
        )
        let snapRecent = ResetSnapshot(generatedAt: wakeNow, state: .confirmed, activeEvent: recentReset)
        let d1 = NotificationPolicy.shouldNotify(
            state: .confirmed,
            activeEvent: recentReset,
            snapshot: snapRecent,
            hasCompletedInitialSync: true,
            notifiedKeys: [],
            preferences: UserPreferences(),
            now: wakeNow
        )
        XCTAssertTrue(d1.notify, "Missed reset from 6h ago during sleep must notify on wake")
        XCTAssertEqual(d1.dedupKey, "confirmed:x:3333333333333333")

        // Duplicate blocked after confirmed delivery
        let dDup = NotificationPolicy.shouldNotify(
            state: .confirmed,
            activeEvent: recentReset,
            snapshot: snapRecent,
            hasCompletedInitialSync: true,
            notifiedKeys: ["confirmed:x:3333333333333333"],
            preferences: UserPreferences(),
            now: wakeNow
        )
        XCTAssertFalse(dDup.notify)

        // Old historical reset (> 24h) suppressed on wake/restart
        let oldReset = ResetEvent(
            id: "r-old",
            originalPostID: "4444444444444444",
            provider: .codexReset,
            eventTimestamp: wakeNow.addingTimeInterval(-30 * 3600),
            classification: .resetConfirmed,
            resetType: .regular,
            announcementStatus: .completed,
            summary: "Yesterday's old reset"
        )
        let dOld = NotificationPolicy.shouldNotify(
            state: .confirmed,
            activeEvent: oldReset,
            snapshot: ResetSnapshot(generatedAt: wakeNow, state: .confirmed, activeEvent: oldReset),
            hasCompletedInitialSync: true,
            notifiedKeys: [],
            preferences: UserPreferences(),
            now: wakeNow
        )
        XCTAssertFalse(dOld.notify, "Old historical resets must not flood users after wake")
    }

    func testPersistedNotifiedKeysSurviveRestart() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("resetrelay-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SnapshotStore(directory: dir)
        var state = PersistedRadarState()
        state.hasCompletedInitialSync = true
        state.notifiedKeys.insert("announced:x:2137714741552595054")
        store.save(state)
        let loaded = store.load()
        XCTAssertTrue(loaded.hasCompletedInitialSync)
        XCTAssertTrue(loaded.notifiedKeys.contains("announced:x:2137714741552595054"))
    }
}
