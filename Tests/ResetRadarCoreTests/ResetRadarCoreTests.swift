import XCTest
@testable import ResetRadarCore

final class ResetRadarCoreTests: XCTestCase {

    // MARK: - Normalization & Parsing

    func testLocalResetTimestampOmitsCurrentYearOnly() {
        var cal = Calendar.current
        cal.timeZone = .current
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 12, minute: 0))!
        let sameYear = cal.date(from: DateComponents(year: 2026, month: 12, day: 27, hour: 19, minute: 2))!
        let prevYear = cal.date(from: DateComponents(year: 2025, month: 12, day: 27, hour: 19, minute: 2))!

        let sameYearStr = DateParsing.localResetTimestampString(sameYear, relativeTo: now)
        let prevYearStr = DateParsing.localResetTimestampString(prevYear, relativeTo: now)

        XCTAssertFalse(sameYearStr.contains("2026"))
        XCTAssertTrue(prevYearStr.contains("2025"))
    }

    func testSignalDisplayStateAndSimplifiedTimestamps() {
        let now = Date()

        // Timestamp simplification
        XCTAssertEqual(DateParsing.signalRelativeString(from: now.addingTimeInterval(-30), relativeTo: now), "just now")
        XCTAssertEqual(DateParsing.signalRelativeString(from: now.addingTimeInterval(-14 * 60), relativeTo: now), "14m ago")
        XCTAssertEqual(DateParsing.signalRelativeString(from: now.addingTimeInterval(-(16 * 3600 + 2 * 60)), relativeTo: now), "16h ago")
        XCTAssertEqual(DateParsing.signalRelativeString(from: now.addingTimeInterval(-2 * 86400 - 3 * 3600), relativeTo: now), "2d ago")

        // Active states
        let hint = ResetSignal(id: "s1", timestamp: now.addingTimeInterval(-3600), text: "Reset hint", provider: .codexReset, classification: .officialHint)
        XCTAssertEqual(SignalDisplayState.resolve(signal: hint, now: now), SignalDisplayState(label: "Reset hint", tone: .purple))

        let announced = ResetSignal(id: "s2", timestamp: now.addingTimeInterval(-3600), text: "Scheduled", provider: .codexReset, classification: .officialAnnouncement, expectedDeadline: now.addingTimeInterval(3600))
        XCTAssertEqual(SignalDisplayState.resolve(signal: announced, now: now), SignalDisplayState(label: "Reset announced", tone: .blue))

        let rolling = ResetSignal(id: "s3", timestamp: now.addingTimeInterval(-600), text: "Rolling out", provider: .codexReset, classification: .resetPropagating)
        XCTAssertEqual(SignalDisplayState.resolve(signal: rolling, now: now), SignalDisplayState(label: "Rolling out", tone: .amber))

        let reported = ResetSignal(id: "s4", timestamp: now.addingTimeInterval(-3600), text: "Reset done", provider: .codexReset, classification: .resetConfirmed)
        XCTAssertEqual(SignalDisplayState.resolve(signal: reported, now: now), SignalDisplayState(label: "Reset reported", tone: .green))

        let banked = ResetSignal(id: "s5", timestamp: now.addingTimeInterval(-3600), text: "Banked online", provider: .codexReset, classification: .bankedResetAvailable)
        XCTAssertEqual(SignalDisplayState.resolve(signal: banked, now: now), SignalDisplayState(label: "Banked reset", tone: .orange))

        // Historical post (> 12h old reset) becomes Past reset (neutral)
        let oldReset = ResetSignal(id: "s6", timestamp: now.addingTimeInterval(-16 * 3600), text: "Earlier reset", provider: .codexReset, classification: .resetConfirmed)
        XCTAssertEqual(SignalDisplayState.resolve(signal: oldReset, now: now), SignalDisplayState(label: "Past reset", tone: .neutral))

        // Old announcement prior to last confirmed reset must not appear as active
        let confirmedEvent = ResetEvent(id: "c1", provider: .codexReset, eventTimestamp: now.addingTimeInterval(-1800), classification: .resetConfirmed, resetType: .regular, announcementStatus: .completed, summary: "Done")
        let priorAnnouncement = ResetSignal(id: "s7", timestamp: now.addingTimeInterval(-7200), text: "Tomorrow reset", provider: .codexReset, classification: .officialAnnouncement)
        XCTAssertEqual(SignalDisplayState.resolve(signal: priorAnnouncement, lastConfirmedReset: confirmedEvent, now: now), SignalDisplayState(label: "Past reset", tone: .neutral))
    }

    func testCodexResetDualForecastModelsDoNotMixFields() throws {
        let json = """
        {
          "mode": "model",
          "updated_at": "2026-12-28T15:54:49.230Z",
          "confidence": "medium",
          "confidence_note": "Top-level global note",
          "probabilities": {
            "raw_24h": 0.1069,
            "raw_48h": 0.2024,
            "rounded_24h": 11,
            "rounded_48h": 20,
            "range_24h": { "lower": 0.056, "upper": 0.194 }
          },
          "time_window": { "start_hour": 20, "end_hour": 23, "label": "8 PM - 11 PM", "timezone": "UTC" },
          "cadence": { "recent_median_days": 2.4 },
          "reset_outlook": {
            "version": "reset-opportunity-v1",
            "scope": "global_or_new_banked",
            "updated_at": "2026-12-28T15:54:49.230Z",
            "mode": "model",
            "confidence": "low",
            "probabilities": {
              "raw_24h": 0.2572,
              "raw_48h": 0.4482,
              "rounded_24h": 26,
              "rounded_48h": 45,
              "range_24h": { "lower": 0.108, "upper": 0.498 }
            },
            "time_window": { "start_hour": 4, "end_hour": 7, "label": "4 AM - 7 AM", "timezone": "UTC" },
            "pace": { "days": 4.12 }
          }
        }
        """.data(using: .utf8)!

        let parsed = try CodexResetProvider.parseForecast(data: json)
        let primary = try XCTUnwrap(parsed.forecast)
        let globalOnly = try XCTUnwrap(parsed.globalOnlyForecast)

        // Combined reset_outlook is primary
        XCTAssertEqual(primary.scope, .globalOrBanked)
        XCTAssertEqual(primary.modelVersion, "reset-opportunity-v1")
        XCTAssertEqual(primary.percent24h, 26)
        XCTAssertEqual(primary.percent48h, 45)
        XCTAssertEqual(primary.confidence, "low")
        XCTAssertEqual(primary.cadenceDays, 4.12)

        // Global-only preserved separately with zero field mixing
        XCTAssertEqual(globalOnly.scope, .globalOnly)
        XCTAssertEqual(globalOnly.percent24h, 11)
        XCTAssertEqual(globalOnly.percent48h, 20)
        XCTAssertEqual(globalOnly.confidence, "medium")
        XCTAssertEqual(globalOnly.cadenceDays, 2.4)
        XCTAssertNotEqual(primary.timeWindowLabel, globalOnly.timeWindowLabel)
    }

    func testCodexResetFallsBackToGlobalOnlyWhenOutlookMissing() throws {
        let json = """
        {
          "mode": "model",
          "updated_at": "2026-12-28T15:54:49.230Z",
          "confidence": "medium",
          "probabilities": { "rounded_24h": 11, "rounded_48h": 20 }
        }
        """.data(using: .utf8)!

        let parsed = try CodexResetProvider.parseForecast(data: json)
        XCTAssertEqual(parsed.forecast?.scope, .globalOnly)
        XCTAssertEqual(parsed.forecast?.percent24h, 11)
        XCTAssertEqual(parsed.forecast?.confidence, "medium")
    }

    func testSemanticEqualityDetectsGlobalOnlyForecastChange() {
        let now = Date()
        let p = ResetForecast(provider: .codexReset, scope: .globalOrBanked, updatedAt: now, probability24h: 0.26)
        let g1 = ResetForecast(provider: .codexReset, scope: .globalOnly, updatedAt: now, probability24h: 0.11)
        let g2 = ResetForecast(provider: .codexReset, scope: .globalOnly, updatedAt: now, probability24h: 0.18)
        let s1 = ResetSnapshot(generatedAt: now, state: .idle, primaryForecast: p, globalOnlyForecast: g1)
        let s2 = ResetSnapshot(generatedAt: now, state: .idle, primaryForecast: p, globalOnlyForecast: g2)
        XCTAssertFalse(s1.isSemanticallyEqual(to: s2))
    }

    func testCodexResetForecastParsing() throws {
        let json = """
        {
          "mode": "model",
          "updated_at": "2026-12-28T03:52:50.726Z",
          "confidence": "medium",
          "confidence_note": "Weighted sample",
          "probabilities": {
            "raw_24h": 0.1076,
            "raw_48h": 0.2036,
            "model_24h": 11,
            "model_48h": 20,
            "range_24h": { "lower": 0.056, "upper": 0.196 }
          },
          "time_window": { "label": "8 PM - 11 PM" },
          "cadence": { "recent_median_days": 2.4 },
          "latest_alert": {
            "id": "2136995950824673692",
            "kind": "reset",
            "state": "confirmed",
            "source_at": "2026-12-28T00:02:32.000Z",
            "observed_at": "2026-12-28T00:02:32.000Z",
            "summary": "Reset observed by operator.",
            "observation_message": "Codex reset confirmed",
            "url": "https://x.com/thsottiaux/status/2136995950824673692",
            "confirmation_source": "operator_observed"
          }
        }
        """.data(using: .utf8)!

        let parsed = try CodexResetProvider.parseForecast(data: json)
        XCTAssertEqual(parsed.forecast?.provider, .codexReset)
        XCTAssertEqual(parsed.forecast?.percent24h, 11)
        XCTAssertEqual(parsed.forecast?.percent48h, 20)
        XCTAssertEqual(parsed.forecast?.timeWindowLabel, "8 PM - 11 PM UTC")
        XCTAssertEqual(parsed.latestAlertEvent?.originalPostID, "2136995950824673692")
        XCTAssertEqual(parsed.latestAlertEvent?.classification, .resetConfirmed)
        XCTAssertEqual(parsed.latestAlertEvent?.evidenceQuality, .operatorObserved)
    }

    func testSchemaChangeDoesNotCrashOptionalFields() throws {
        let minimalJSON = """
        { "mode": "model", "updated_at": "2026-12-28T04:00:00Z", "unknown_new_field": 123 }
        """.data(using: .utf8)!

        let parsed = try CodexResetProvider.parseForecast(data: minimalJSON)
        XCTAssertNotNil(parsed.forecast)
        XCTAssertNil(parsed.forecast?.probability24h)
        XCTAssertNil(parsed.latestAlertEvent)
    }

    func testTiboSayStatusParsing() throws {
        let json = """
        {
          "data": {
            "latest_reset": {
              "id": "2137338978378641753",
              "reset_type": "regular",
              "status": "executed",
              "announced_at": "2026-12-28T00:04:56.000Z",
              "text": "At 4pm PST today, something was pressed.",
              "source": { "author": "thsottiaux", "url": "https://x.com/thsottiaux/status/2137338978378641753" }
            },
            "oracle": { "chance6h": 11, "chance24h": 19, "mode": "forecast", "reasoningEn": "3.8h since last reset" },
            "radar": [
              {
                "id": "9990000000000000001",
                "postedAt": "2026-12-28T02:00:00.000Z",
                "tweetText": "Better be on top of your token game",
                "aiCategory": "chatter",
                "resetHintScore": 5,
                "tweetUrl": "https://x.com/thsottiaux/status/9990000000000000001"
              }
            ],
            "official_status": { "description": "All Systems Operational" }
          }
        }
        """.data(using: .utf8)!

        let parsed = try TiboSayProvider.parseStatus(data: json)
        XCTAssertEqual(parsed.forecast?.percent24h, 19)
        XCTAssertEqual(parsed.forecast?.percent6h, 11)
        XCTAssertEqual(parsed.latestResetEvent?.classification, .resetConfirmed)
        XCTAssertEqual(parsed.signals.first?.classification, .unrelated)
        XCTAssertEqual(parsed.serviceStatusDescription, "All Systems Operational")
    }

    func testGPTResetsRSSParsing() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0"><channel>
          <title>GPT Resets</title>
          <item>
            <title>Holiday reset</title>
            <link>https://x.com/thsottiaux/status/2137338978378641753</link>
            <description>Global Codex reset completed</description>
            <pubDate>Mon, 28 Dec 2026 00:05:00 GMT</pubDate>
            <guid>abc123</guid>
          </item>
          <item>
            <title>Codex full reset</title>
            <link>https://gpt-resets.com/resets/2026-12-27</link>
            <description>Landed reset</description>
            <pubDate>Mon, 28 Dec 2026 00:04:56 GMT</pubDate>
            <guid>landed-codex-20261227T042500Z</guid>
          </item>
        </channel></rss>
        """.data(using: .utf8)!

        let events = GPTResetsRSSProvider.parseRSS(data: xml)
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(events[0].originalPostID, "2137338978378641753")
        XCTAssertEqual(events[0].resetType, .regular)
        // Prefers embedded GUID timestamp (Dec 27 04:25Z) over misleading pubDate (Dec 28 00:04Z)
        let expected = ISO8601DateFormatter().date(from: "2026-12-27T04:25:00Z")
        XCTAssertEqual(events[1].eventTimestamp, expected)
    }

    // MARK: - Classification

    func testClassificationDistinguishesCategories() {
        XCTAssertEqual(EventClassifier.classify(text: "Better be on top of your token game"), .unrelated)
        XCTAssertEqual(EventClassifier.classify(text: "Thinking about a holiday reset surprise soon"), .officialHint)
        XCTAssertEqual(EventClassifier.classify(text: "Tomorrow there is another reset. Lands by 4pm PST."), .officialAnnouncement)
        XCTAssertEqual(EventClassifier.classify(text: "Reset is rolling out, allow 10-15 minutes."), .resetPropagating)
        XCTAssertEqual(EventClassifier.classify(text: "Plus reset got a bit stuck, but done now."), .resetConfirmed)
        XCTAssertEqual(EventClassifier.classify(text: "Banked reset is online"), .bankedResetAvailable)
        XCTAssertEqual(EventClassifier.classify(text: "We are announcing a banked reset for eligible users"), .bankedResetAnnounced)
        XCTAssertEqual(EventClassifier.classify(text: "Permanent 2x rate limits starting today!"), .permanentLimitChange)
    }

    // MARK: - Deduplication & Disagreement

    func testDeduplicationMergesSameXPostAcrossProviders() {
        let now = Date()
        let e1 = ResetEvent(
            id: "cr-1",
            originalPostID: "2137338978378641753",
            sourceURL: "https://x.com/thsottiaux/status/2137338978378641753",
            provider: .codexReset,
            eventTimestamp: now,
            classification: .resetConfirmed,
            resetType: .regular,
            announcementStatus: .completed,
            summary: "Reset confirmed"
        )
        let e2 = ResetEvent(
            id: "ts-1",
            originalPostID: "2137338978378641753",
            sourceURL: "https://x.com/thsottiaux/status/2137338978378641753",
            provider: .tiboSay,
            eventTimestamp: now.addingTimeInterval(120),
            classification: .resetConfirmed,
            resetType: .regular,
            announcementStatus: .completed,
            summary: "Reset executed"
        )
        let result = EventDeduplicator.deduplicate([e1, e2])
        XCTAssertEqual(result.events.count, 1)
        XCTAssertEqual(Set(result.events[0].corroboratingProviders), Set([.codexReset, .tiboSay]))
        XCTAssertTrue(result.disagreements.isEmpty)
    }

    func testDeduplicationFlagsConflictingProviderStates() {
        let now = Date()
        let pending = ResetEvent(
            id: "cr-1",
            originalPostID: "2137338978378641753",
            provider: .codexReset,
            eventTimestamp: now,
            classification: .resetPropagating,
            resetType: .regular,
            announcementStatus: .propagating,
            summary: "Still rolling out"
        )
        let done = ResetEvent(
            id: "ts-1",
            originalPostID: "2137338978378641753",
            provider: .tiboSay,
            eventTimestamp: now,
            classification: .resetConfirmed,
            resetType: .regular,
            announcementStatus: .completed,
            summary: "Done"
        )
        let result = EventDeduplicator.deduplicate([pending, done])
        XCTAssertEqual(result.events.count, 1)
        XCTAssertEqual(result.disagreements.count, 1)
        XCTAssertEqual(result.events[0].classification, .resetConfirmed)
    }

    // MARK: - State Machine

    func testUnrelatedTweetDoesNotTriggerPurpleHintState() {
        let now = Date()
        let unrelated = ResetSignal(
            id: "sig-1",
            timestamp: now.addingTimeInterval(-60),
            text: "Nice weather in SF today",
            provider: .codexReset,
            classification: .unrelated
        )
        let out = ResetStateMachine.evaluate(
            StateEvaluationContext(now: now, signals: [unrelated])
        )
        XCTAssertEqual(out.state, .idle)
    }

    func testHintAnnouncedRolloutConfirmedBankedTransitions() {
        let now = Date()

        // Hint
        let hint = ResetSignal(
            id: "h1",
            timestamp: now.addingTimeInterval(-600),
            text: "Might do a reset surprise soon",
            provider: .codexReset,
            classification: .officialHint,
            announcementStatus: .hinted
        )
        XCTAssertEqual(
            ResetStateMachine.evaluate(StateEvaluationContext(now: now, signals: [hint])).state,
            .officialHint
        )

        // Scheduled future announcement
        let announced = ResetEvent(
            id: "a1",
            originalPostID: "111111111111",
            provider: .codexReset,
            eventTimestamp: now.addingTimeInterval(-300),
            classification: .officialAnnouncement,
            resetType: .regular,
            announcementStatus: .announced,
            summary: "Reset scheduled",
            expectedDeadline: now.addingTimeInterval(3600)
        )
        XCTAssertEqual(
            ResetStateMachine.evaluate(StateEvaluationContext(now: now, events: [announced], signals: [hint])).state,
            .announced
        )

        // Rollout
        let rollout = ResetEvent(
            id: "r1",
            originalPostID: "222222222222",
            provider: .codexReset,
            eventTimestamp: now.addingTimeInterval(-120),
            classification: .resetPropagating,
            resetType: .regular,
            announcementStatus: .propagating,
            summary: "Rolling out"
        )
        XCTAssertEqual(
            ResetStateMachine.evaluate(StateEvaluationContext(now: now, events: [announced, rollout])).state,
            .rollingOut
        )

        // Confirmed
        let confirmed = ResetEvent(
            id: "c1",
            originalPostID: "333333333333",
            provider: .codexReset,
            eventTimestamp: now.addingTimeInterval(-60),
            classification: .resetConfirmed,
            resetType: .regular,
            announcementStatus: .completed,
            summary: "Completed"
        )
        XCTAssertEqual(
            ResetStateMachine.evaluate(StateEvaluationContext(now: now, events: [rollout, confirmed])).state,
            .confirmed
        )

        // Banked
        let banked = ResetEvent(
            id: "b1",
            originalPostID: "444444444444",
            provider: .codexReset,
            eventTimestamp: now.addingTimeInterval(-60),
            classification: .bankedResetAvailable,
            resetType: .banked,
            announcementStatus: .completed,
            summary: "Banked online"
        )
        XCTAssertEqual(
            ResetStateMachine.evaluate(StateEvaluationContext(now: now, events: [banked])).state,
            .bankedAvailable
        )
    }

    func testHistoricalResetStaysIdleAndRetainsLastConfirmed() {
        let now = Date()
        let oldReset = ResetEvent(
            id: "old1",
            originalPostID: "555555555555",
            provider: .codexReset,
            eventTimestamp: now.addingTimeInterval(-5 * 86400),
            classification: .resetConfirmed,
            resetType: .regular,
            announcementStatus: .completed,
            summary: "Old reset"
        )
        let out = ResetStateMachine.evaluate(StateEvaluationContext(now: now, events: [oldReset]))
        XCTAssertEqual(out.state, .idle)
        XCTAssertEqual(out.lastConfirmedReset?.id, "old1")
    }

    func testForecastThresholdHysteresis() {
        let now = Date()
        let prefs = UserPreferences() // threshold = 80%

        // 81% enters highLikelihood
        let f81 = ResetForecast(provider: .codexReset, updatedAt: now, probability24h: 0.81)
        XCTAssertEqual(
            ResetStateMachine.evaluate(StateEvaluationContext(now: now, previousState: .idle, primaryForecast: f81, preferences: prefs)).state,
            .highLikelihood
        )

        // 78% stays highLikelihood when already in it (hysteresis margin = 5%)
        let f78 = ResetForecast(provider: .codexReset, updatedAt: now, probability24h: 0.78)
        XCTAssertEqual(
            ResetStateMachine.evaluate(StateEvaluationContext(now: now, previousState: .highLikelihood, primaryForecast: f78, preferences: prefs)).state,
            .highLikelihood
        )

        // 78% does NOT enter highLikelihood from idle
        XCTAssertEqual(
            ResetStateMachine.evaluate(StateEvaluationContext(now: now, previousState: .idle, primaryForecast: f78, preferences: prefs)).state,
            .idle
        )

        // 74% exits highLikelihood
        let f74 = ResetForecast(provider: .codexReset, updatedAt: now, probability24h: 0.74)
        XCTAssertEqual(
            ResetStateMachine.evaluate(StateEvaluationContext(now: now, previousState: .highLikelihood, primaryForecast: f74, preferences: prefs)).state,
            .idle
        )
    }

    func testAllProvidersOfflineProducesStaleState() {
        let now = Date()
        let out = ResetStateMachine.evaluate(
            StateEvaluationContext(now: now, allSourcesOfflineOrStale: true)
        )
        XCTAssertEqual(out.state, .stale)
    }

    // MARK: - Plan Filtering & Notifications

    func testSelectedPlanExclusionAndNotificationSuppression() {
        let now = Date()
        let proOnlyEvent = ResetEvent(
            id: "pro-1",
            originalPostID: "777777777777",
            provider: .codexReset,
            eventTimestamp: now.addingTimeInterval(-60),
            classification: .resetConfirmed,
            resetType: .regular,
            announcementStatus: .completed,
            summary: "Pro-only reset",
            applicablePlans: ["pro"]
        )

        var prefs = UserPreferences()
        prefs.selectedPlan = .plus

        let eval = ResetStateMachine.evaluate(
            StateEvaluationContext(now: now, events: [proOnlyEvent], preferences: prefs)
        )
        XCTAssertNotNil(eval.planExcludedWarning)

        let snap = ResetSnapshot(generatedAt: now, state: .confirmed, activeEvent: proOnlyEvent)
        let decision = NotificationPolicy.shouldNotify(
            state: .confirmed,
            activeEvent: proOnlyEvent,
            snapshot: snap,
            hasCompletedInitialSync: true,
            notifiedKeys: [],
            preferences: prefs
        )
        XCTAssertFalse(decision.notify)
    }

    func testInitialLaunchAndRestartNotificationSuppression() {
        let now = Date()
        let ev = ResetEvent(
            id: "n1",
            originalPostID: "888888888888",
            provider: .codexReset,
            eventTimestamp: now.addingTimeInterval(-60),
            classification: .resetConfirmed,
            resetType: .regular,
            announcementStatus: .completed,
            summary: "Completed"
        )
        let snap = ResetSnapshot(generatedAt: now, state: .confirmed, activeEvent: ev)
        let prefs = UserPreferences()

        // Initial launch must NOT notify
        let first = NotificationPolicy.shouldNotify(
            state: .confirmed, activeEvent: ev, snapshot: snap,
            hasCompletedInitialSync: false, notifiedKeys: [], preferences: prefs
        )
        XCTAssertFalse(first.notify)

        // Post-initial sync notifies once
        let second = NotificationPolicy.shouldNotify(
            state: .confirmed, activeEvent: ev, snapshot: snap,
            hasCompletedInitialSync: true, notifiedKeys: [], preferences: prefs
        )
        XCTAssertTrue(second.notify)
        let key = try! XCTUnwrap(second.dedupKey)

        // After restart with persisted key, must NOT notify again
        let third = NotificationPolicy.shouldNotify(
            state: .confirmed, activeEvent: ev, snapshot: snap,
            hasCompletedInitialSync: true, notifiedKeys: [key], preferences: prefs
        )
        XCTAssertFalse(third.notify)
    }

    func testAnnouncementVsLandingTimestampGapIsNotFlaggedAsDisagreement() {
        let now = Date()
        let oldTS = now.addingTimeInterval(-10 * 86400) // 10 days ago
        let e1 = ResetEvent(
            id: "old-cr",
            originalPostID: "666666666666",
            provider: .codexReset,
            eventTimestamp: oldTS,
            classification: .resetConfirmed,
            resetType: .regular,
            announcementStatus: .completed,
            summary: "Reset landed"
        )
        let e2 = ResetEvent(
            id: "old-ts",
            originalPostID: "666666666666",
            provider: .tiboSay,
            eventTimestamp: oldTS.addingTimeInterval(-23 * 3600),
            classification: .resetConfirmed,
            resetType: .regular,
            announcementStatus: .completed,
            summary: "Reset announced tomorrow"
        )
        let engine = ResetIntelligenceEngine()
        let snap = engine.buildSnapshot(
            results: [ProviderFetchResult(provider: .codexReset, fetchedAt: now, events: [e1, e2])],
            sourceStatuses: [SourceStatus(provider: .codexReset, state: .healthy, lastSuccessAt: now)],
            previousSnapshot: nil,
            acknowledgedEventIDs: [],
            preferences: UserPreferences(),
            now: now
        )
        XCTAssertTrue(snap.disagreements.isEmpty)
        XCTAssertNil(snap.events.first?.providerDisagreement)
    }

    func testIdleHeadlineAndMenuBarDisplayModeBackwardCompat() throws {
        XCTAssertEqual(ResetState.idle.headline, "Low reset likelihood")
        XCTAssertEqual(ResetState.confirmed.headline, "Reset reported")
        XCTAssertTrue(ResetState.idle.accessibilityLabel.hasPrefix("ResetRelay:"))

        // Legacy JSON without menuBarDisplayMode or phone notification fields
        let legacyJSON = """
        {"showPercentageInMenuBar": true, "highLikelihoodThresholdPercent": 85}
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(UserPreferences.self, from: legacyJSON)
        XCTAssertEqual(decoded.menuBarDisplayMode, .probability)
        XCTAssertEqual(decoded.highLikelihoodThresholdPercent, 85)
        XCTAssertFalse(decoded.phoneNotificationsEnabled)
        XCTAssertEqual(decoded.ntfyServerURL, "https://ntfy.sh")
        XCTAssertFalse(decoded.isPhoneNotificationEnabled(.confirmed))
    }

    func testUnseenResetPersistsIndependentlyOfHighlightTimer() {
        let now = Date()
        let reset = ResetEvent(
            id: "r-new",
            originalPostID: "999999999991",
            provider: .codexReset,
            eventTimestamp: now.addingTimeInterval(-6 * 3600), // older than 2h highlight
            classification: .resetConfirmed,
            resetType: .regular,
            announcementStatus: .completed,
            summary: "Completed 6h ago"
        )
        let engine = ResetIntelligenceEngine()
        let snap = engine.buildSnapshot(
            results: [ProviderFetchResult(provider: .codexReset, fetchedAt: now, events: [reset])],
            sourceStatuses: [SourceStatus(provider: .codexReset, state: .healthy, lastSuccessAt: now)],
            previousSnapshot: nil,
            acknowledgedEventIDs: [],
            lastSeenResetID: "x:111111111111", // older seen ID
            hasCompletedInitialSync: true,
            preferences: UserPreferences(),
            now: now
        )
        XCTAssertEqual(snap.state, .idle) // highlight already expired
        XCTAssertTrue(snap.hasUnseenReset) // unseen badge still active!
        XCTAssertEqual(snap.unseenResetID, "x:999999999991")
    }

    func testProviderReportedStaleOrInvalidSchemaMarksStaleState() {
        let now = Date()
        let engine = ResetIntelligenceEngine()
        let staleStatus = SourceStatus(
            provider: .codexReset,
            state: .degraded,
            lastSuccessAt: now,
            lastHTTPStatus: 200,
            providerReportedStale: true,
            schemaValid: true
        )
        let snap = engine.buildSnapshot(
            results: [],
            sourceStatuses: [staleStatus],
            previousSnapshot: nil,
            acknowledgedEventIDs: [],
            preferences: UserPreferences(),
            now: now
        )
        XCTAssertEqual(snap.state, .stale)
    }

    func testLightweightPollPreservesCachedHistory() {
        let now = Date()
        let cachedEvent = ResetEvent(
            id: "cached-1",
            originalPostID: "123123123123",
            provider: .codexReset,
            eventTimestamp: now.addingTimeInterval(-5 * 86400),
            classification: .resetConfirmed,
            resetType: .regular,
            announcementStatus: .completed,
            summary: "Earlier reset"
        )
        let prev = ResetSnapshot(generatedAt: now.addingTimeInterval(-180), state: .idle, events: [cachedEvent])
        let engine = ResetIntelligenceEngine()
        let lightweightResult = ProviderFetchResult(
            provider: .codexReset,
            fetchedAt: now,
            forecast: ResetForecast(provider: .codexReset, updatedAt: now, probability24h: 0.12),
            events: [], // history skipped
            fetchedFullHistory: false
        )
        let snap = engine.buildSnapshot(
            results: [lightweightResult],
            sourceStatuses: [SourceStatus(provider: .codexReset, state: .healthy, lastSuccessAt: now)],
            previousSnapshot: prev,
            acknowledgedEventIDs: [],
            preferences: UserPreferences(),
            now: now
        )
        XCTAssertEqual(snap.events.count, 1)
        XCTAssertEqual(snap.events.first?.id, "cached-1")
        XCTAssertEqual(snap.primaryForecast?.percent24h, 12)
    }

    func testSemanticEqualitySkipsIdenticalTimestampOnlyUpdates() {
        let t1 = Date()
        let t2 = t1.addingTimeInterval(60)
        let f = ResetForecast(provider: .codexReset, updatedAt: t1, probability24h: 0.15)
        let s1 = ResetSnapshot(generatedAt: t1, state: .idle, primaryForecast: f)
        let s2 = ResetSnapshot(generatedAt: t2, state: .idle, primaryForecast: f)
        XCTAssertTrue(s1.isSemanticallyEqual(to: s2))
    }

    func testSnapshotStorePersistenceRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = SnapshotStore(directory: tempDir)
        let sim = SimulationFixtures.snapshot(for: .confirmed)
        let state = PersistedRadarState(
            snapshot: sim,
            notifiedKeys: ["confirmed:x:2137338978378641753"],
            acknowledgedEventIDs: ["x:123"],
            hasCompletedInitialSync: true
        )
        store.save(state)
        let loaded = store.load()

        XCTAssertEqual(loaded.snapshot?.state, .confirmed)
        XCTAssertTrue(loaded.hasCompletedInitialSync)
        XCTAssertTrue(loaded.notifiedKeys.contains("confirmed:x:2137338978378641753"))
    }
}
