import AppKit
import Foundation
import Combine
import ServiceManagement
import ResetRadarCore

@MainActor
final class RadarController: ObservableObject {
    @Published private(set) var snapshot: ResetSnapshot
    @Published private(set) var personalSnapshot: PersonalAccountSnapshot
    @Published private(set) var personalResetEvents: [PersonalResetEvent]
    @Published private(set) var redemptionLedger: [AutoRedemptionRecord]
    @Published private(set) var isRefreshingPersonal: Bool = false
    @Published private(set) var isRedeemingBankedCredit: Bool = false
    @Published private(set) var isRefreshing: Bool = false
    @Published var preferences: UserPreferences {
        didSet {
            savePreferences()
            if oldValue.launchAtLogin != preferences.launchAtLogin {
                updateLaunchAtLogin(preferences.launchAtLogin)
            }
            if oldValue.menuBarDisplayMode != preferences.menuBarDisplayMode {
                onStateUpdated?(snapshot)
            }
            if oldValue.personalIntegrationEnabled != preferences.personalIntegrationEnabled {
                if preferences.personalIntegrationEnabled {
                    refreshPersonalAccount(force: true)
                } else {
                    personalTask?.cancel()
                    personalTask = nil
                    redemptionDeadlineTimer?.invalidate()
                    redemptionDeadlineTimer = nil
                    personalSnapshot = PersonalAccountSnapshot(connectionState: .disabled)
                }
            }
            if oldValue.autoRedemptionLeadTimeMinutes != preferences.autoRedemptionLeadTimeMinutes {
                scheduleRedemptionDeadlineTimer(for: personalSnapshot)
            }
            if oldValue.phoneNotificationsEnabled != preferences.phoneNotificationsEnabled ||
               oldValue.phoneNotifyBankedExpiry != preferences.phoneNotifyBankedExpiry ||
               oldValue.bankedExpiryRemindersEnabled != preferences.bankedExpiryRemindersEnabled ||
               oldValue.enabledExpiryReminderIntervals != preferences.enabledExpiryReminderIntervals ||
               oldValue.ntfyServerURL != preferences.ntfyServerURL ||
               oldValue.ntfyTopic != preferences.ntfyTopic ||
               oldValue.canceledRedemptionCreditIDs != preferences.canceledRedemptionCreditIDs ||
               oldValue.personalIntegrationEnabled != preferences.personalIntegrationEnabled {
                reconcileScheduledPhoneReminders(for: personalSnapshot)
            }
            if !isSimulating && oldValue.idlePollIntervalSeconds != preferences.idlePollIntervalSeconds {
                rescheduleTimer()
            }
        }
    }
    @Published private(set) var isSimulating: Bool = false
    @Published var ntfyBearerToken: String = "" {
        didSet {
            if !isPreviewInstance { KeychainStore.saveToken(ntfyBearerToken) }
        }
    }
    @Published var relayOwnerToken: String = "" {
        didSet {
            if !isPreviewInstance { KeychainStore.saveToken(relayOwnerToken, account: "relayOwnerToken") }
        }
    }
    /// Separate Keychain slot for in-progress Cloudflare setup so generating/regenerating
    /// a token never overwrites an already-connected relay's credentials.
    @Published var pendingRelayOwnerToken: String = "" {
        didSet {
            if !isPreviewInstance { KeychainStore.saveToken(pendingRelayOwnerToken, account: "relayPendingOwnerToken") }
        }
    }
    @Published private(set) var relayConnected: Bool = false
    @Published private(set) var relayStatusMessage: String?
    @Published private(set) var relayIsWorking: Bool = false
    @Published private(set) var relayDevices: [RelayDeviceRecord] = []
    @Published private(set) var relayPairingResult: RelayPairingResult?
    @Published private(set) var relayNtfyConfigured: Bool = false
    @Published private(set) var relayWebPushEnabled: Bool = false
    @Published private(set) var phoneTestStatus: String?

    var onStateUpdated: ((ResetSnapshot) -> Void)?
    var onOpenOnboardingRequested: ((OnboardingStep?) -> Void)?
    var onOpenSettingsRequested: (() -> Void)?
    let shouldAutoShowOnboarding: Bool
    let isIsolatedTestProfile: Bool
    let activeTestProfileName: String?
    private let userDefaults: UserDefaults
    private var isPreviewInstance: Bool = false

    private let httpClient: HTTPFetching
    private let relayClient: RelayClient
    private let personalClient: PersonalCodexFetching
    private let redemptionExecutor: AutoRedemptionExecuting
    private let providers: [ResetDataProvider]
    private let engine = ResetIntelligenceEngine()
    private let store: SnapshotStore
    let notifications = NotificationManager()

    private var persisted: PersistedRadarState
    private var providerStatuses: [ProviderID: SourceStatus] = [:]
    private var lastProviderFetchAttempt: [ProviderID: Date] = [:]
    private var lastProviderResults: [ProviderID: ProviderFetchResult] = [:]
    private var lastRelayETag: String?
    private var lastRelaySnapshot: ResetSnapshot?
    private var lastFullHistoryFetchAt: Date?
    private var lastPersonalFetchAt: Date?
    private var pollTimer: Timer?
    private var redemptionDeadlineTimer: Timer?
    private var countdownTimer: Timer?
    private var wakeRetryTimer: Timer?
    private var wakeRetryAttempt: Int = 0
    private var failedNotificationCooldowns: [String: Date] = [:]
    private var activeTask: Task<Void, Never>?
    private var personalTask: Task<Void, Never>?

    private static let prefsKey = "ResetRadar.UserPreferences.v1"
    private static let maxStoredKeys = 500
    private static let historyRefreshInterval: TimeInterval = 30 * 60 // 30 min

    init() {
        let envProfile = ProcessInfo.processInfo.environment["RESETRELAY_TEST_PROFILE"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        let profileName = (envProfile?.isEmpty == false) ? envProfile : nil
        self.activeTestProfileName = profileName
        self.isIsolatedTestProfile = profileName != nil

        let defaults: UserDefaults
        if let profileName {
            defaults = UserDefaults(suiteName: "com.resetradar.app.test.\(profileName)") ?? .standard
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            let testDir = appSupport.appendingPathComponent("ResetRadarTestProfiles/\(profileName)", isDirectory: true)
            self.store = SnapshotStore(directory: testDir)
        } else {
            defaults = .standard
            self.store = SnapshotStore()
        }
        self.userDefaults = defaults

        let hasSavedPrefs = defaults.data(forKey: Self.prefsKey) != nil
        let loadedPrefs = Self.loadPreferences(from: defaults)
        self.preferences = loadedPrefs
        let loadedState = self.store.load()
        self.persisted = loadedState
        self.shouldAutoShowOnboarding = OnboardingStep.shouldAutoShow(
            hasSavedPreferences: hasSavedPrefs,
            hasCompletedInitialSync: loadedState.hasCompletedInitialSync,
            preferences: loadedPrefs
        )
        self.snapshot = loadedState.snapshot ?? ResetSnapshot(state: .idle)
        self.personalSnapshot = loadedPrefs.personalIntegrationEnabled
            ? (loadedState.personalSnapshot ?? PersonalAccountSnapshot(connectionState: .connecting))
            : PersonalAccountSnapshot(connectionState: .disabled)
        self.personalResetEvents = loadedState.personalResetEvents
        self.redemptionLedger = loadedState.redemptionLedger
        self.ntfyBearerToken = KeychainStore.loadToken()
        self.relayOwnerToken = KeychainStore.loadToken(account: "relayOwnerToken")
        self.pendingRelayOwnerToken = KeychainStore.loadToken(account: "relayPendingOwnerToken")

        self.httpClient = URLSessionHTTPClient()
        self.relayClient = RelayClient()
        let cliClient = CodexCLIClient()
        self.personalClient = cliClient
        self.redemptionExecutor = cliClient
        self.providers = [
            CodexResetProvider(),
            TiboSayProvider(),
            CodexResetsProvider(),
            GPTResetsRSSProvider()
        ]

        for pid in ProviderID.allCases {
            if let existing = loadedState.snapshot?.sourceStatuses.first(where: { $0.provider == pid }) {
                providerStatuses[pid] = existing
            } else {
                providerStatuses[pid] = SourceStatus(
                    provider: pid,
                    state: loadedPrefs.isProviderEnabled(pid) ? .healthy : .disabled
                )
            }
        }
    }

    #if DEBUG
    /// Lightweight in-memory initializer for SwiftUI previews and sanitized screenshot rendering.
    /// Does not read/write UserDefaults, Keychain, or disk caches.
    init(
        snapshotForPreview: ResetSnapshot,
        personalForPreview: PersonalAccountSnapshot,
        personalEnabled: Bool
    ) {
        var previewPrefs = UserPreferences()
        previewPrefs.personalIntegrationEnabled = personalEnabled
        previewPrefs.bankedExpiryRemindersEnabled = true
        self.isPreviewInstance = true
        self.isIsolatedTestProfile = false
        self.activeTestProfileName = nil
        self.userDefaults = .standard
        self.store = SnapshotStore()
        self.preferences = previewPrefs
        self.persisted = PersistedRadarState()
        self.shouldAutoShowOnboarding = false
        self.snapshot = snapshotForPreview
        self.personalSnapshot = personalForPreview
        self.personalResetEvents = []
        self.redemptionLedger = []
        self.httpClient = URLSessionHTTPClient()
        self.relayClient = RelayClient()
        let cliClient = CodexCLIClient()
        self.personalClient = cliClient
        self.redemptionExecutor = cliClient
        self.providers = []
    }
    #endif

    func start() {
        notifications.onAuthorizationBecameAvailable = { [weak self] in
            Task { @MainActor in
                self?.failedNotificationCooldowns.removeAll()
                await self?.deliverPublicNotificationIfEligible(for: self?.snapshot)
            }
        }
        notifications.requestAuthorizationIfNeeded()
        onStateUpdated?(snapshot)
        updateCountdownTimerIfNeeded()
        scheduleRefresh(includeHistory: true)
        if preferences.personalIntegrationEnabled {
            refreshPersonalAccount(force: false)
        }
        rescheduleTimer()
    }

    func stop() {
        pollTimer?.invalidate()
        pollTimer = nil
        redemptionDeadlineTimer?.invalidate()
        redemptionDeadlineTimer = nil
        countdownTimer?.invalidate()
        countdownTimer = nil
        wakeRetryTimer?.invalidate()
        wakeRetryTimer = nil
        activeTask?.cancel()
        personalTask?.cancel()
    }

    func handleSystemWake() {
        guard !isSimulating else { return }
        notifications.refreshSettings()
        wakeRetryTimer?.invalidate()
        wakeRetryTimer = nil
        wakeRetryAttempt = 0
        // Clear transient offline wake backoffs (keep HTTP 429 rate-limit windows intact)
        let now = Date()
        for pid in ProviderID.allCases {
            if let status = providerStatuses[pid], status.lastHTTPStatus != 429 {
                var cleared = status
                cleared.retryAfterUntil = nil
                providerStatuses[pid] = cleared
            }
            if let last = lastProviderFetchAttempt[pid], now.timeIntervalSince(last) >= pid.minimumPollInterval {
                lastProviderFetchAttempt[pid] = nil
            }
        }
        scheduleRefresh(includeHistory: false, isWakeRecovery: true)
        if preferences.personalIntegrationEnabled {
            refreshPersonalAccount(force: false)
        }
        rescheduleTimer()
    }

    func sendTestNativeNotification() {
        Task { @MainActor in
            _ = await notifications.sendTestNotification()
        }
    }

    func manualRefresh() {
        isSimulating = false
        scheduleRefresh(includeHistory: false)
        if preferences.personalIntegrationEnabled {
            refreshPersonalAccount(force: true)
        }
    }

    func refreshPersonalAccount(force: Bool = false) {
        guard preferences.personalIntegrationEnabled else { return }
        guard personalTask == nil else { return }
        let now = Date()
        let activeInterval: TimeInterval = (snapshot.state == .announced || snapshot.state == .rollingOut || snapshot.state == .confirmed) ? 120 : preferences.personalPollIntervalSeconds
        if !force, let last = lastPersonalFetchAt, now.timeIntervalSince(last) < max(60, activeInterval) {
            return
        }

        isRefreshingPersonal = true
        lastPersonalFetchAt = now
        let customPath = preferences.codexExecutablePath.isEmpty ? nil : preferences.codexExecutablePath
        let client = self.personalClient
        let prevSnap = self.persisted.personalSnapshot
        let publicEvents = self.snapshot.events

        personalTask = Task { [weak self] in
            let nextSnap = await Task.detached(priority: .utility) {
                await client.fetchPersonalSnapshot(customExecutablePath: customPath, now: now)
            }.value

            guard let self, !Task.isCancelled else { return }
            defer {
                self.isRefreshingPersonal = false
                self.personalTask = nil
            }
            guard self.preferences.personalIntegrationEnabled else { return }

            let detected = PersonalResetDetector.detect(
                previous: prevSnap,
                current: nextSnap,
                recentPublicEvents: publicEvents,
                now: now
            )

            var changed = !self.personalSnapshot.isSemanticallyEqual(to: nextSnap)
            self.personalSnapshot = nextSnap

            // Auto-select subscription plan from connected Codex account unless user explicitly overrode it.
            if nextSnap.connectionState == .connected,
               !self.preferences.subscriptionPlanManuallySet,
               let inferred = SubscriptionPlan.infer(fromAccountPlanType: nextSnap.planType),
               self.preferences.selectedPlan != inferred {
                self.preferences.selectedPlan = inferred
            }

            if !detected.isEmpty {
                for ev in detected {
                    self.personalResetEvents.insert(ev, at: 0)
                    if self.preferences.personalResetNotificationsEnabled && ev.classification.shouldNotifyUser {
                        let key = "personal:\(ev.id)"
                        if !self.persisted.notifiedKeys.contains(key) && self.canAttemptNotification(key: key) {
                            let res = await self.notifications.sendPersonalResetNotification(event: ev)
                            if res.submitted {
                                self.persisted.notifiedKeys.insert(key)
                                self.failedNotificationCooldowns.removeValue(forKey: key)
                            } else {
                                self.recordNotificationFailure(key: key)
                            }
                            if self.preferences.phoneNotificationsEnabled && self.preferences.phoneNotifyPersonalResets {
                                let server = self.preferences.ntfyServerURL
                                let topic = self.preferences.ntfyTopic
                                let token = self.ntfyBearerToken.isEmpty ? nil : self.ntfyBearerToken
                                let allowLocal = self.preferences.allowInsecureLocalNtfy
                                Task.detached(priority: .utility) {
                                    _ = await PhoneNotificationSender.send(
                                        serverURL: server,
                                        topic: topic,
                                        bearerToken: token,
                                        title: "ResetRelay — \(ev.classification.displayName)",
                                        message: ev.summary,
                                        clickURL: "https://chatgpt.com/codex/settings/usage",
                                        allowInsecureLocal: allowLocal
                                    )
                                }
                            }
                        }
                    }
                }
                if self.personalResetEvents.count > 50 {
                    self.personalResetEvents = Array(self.personalResetEvents.prefix(50))
                }
                changed = true
            }

            // Evaluate banked reset expiration reminders (native always; phone skipped if already advance-scheduled!)
            if self.preferences.bankedExpiryRemindersEnabled {
                let dueReminders = BankedResetManager.selectDueReminders(
                    snapshot: nextSnap,
                    enabledIntervalsMinutes: self.preferences.enabledExpiryReminderIntervals,
                    alreadySentKeys: self.persisted.sentExpiryReminderKeys,
                    now: now
                )
                for candidate in dueReminders {
                    if self.canAttemptNotification(key: candidate.dedupKey) {
                        let res = await self.notifications.sendBankedExpiryNotification(candidate: candidate)
                        if res.submitted {
                            self.persisted.sentExpiryReminderKeys.insert(candidate.dedupKey)
                            self.failedNotificationCooldowns.removeValue(forKey: candidate.dedupKey)
                            changed = true
                        } else {
                            self.recordNotificationFailure(key: candidate.dedupKey)
                        }
                    }

                    let creditKey = ScheduledPhoneReminderEngine.localCreditKey(
                        accountKey: candidate.accountKey,
                        creditID: candidate.creditID
                    )
                    let alreadyScheduledRemotely = self.persisted.scheduledPhoneReminders.contains {
                        $0.id == "\(creditKey):\(candidate.interval.rawValue)" && $0.status == .scheduled
                    }

                    if self.preferences.phoneNotificationsEnabled &&
                       self.preferences.phoneNotifyBankedExpiry &&
                       !alreadyScheduledRemotely {
                        let server = self.preferences.ntfyServerURL
                        let topic = self.preferences.ntfyTopic
                        let token = self.ntfyBearerToken.isEmpty ? nil : self.ntfyBearerToken
                        let allowLocal = self.preferences.allowInsecureLocalNtfy
                        Task.detached(priority: .utility) {
                            _ = await PhoneNotificationSender.send(
                                serverURL: server,
                                topic: topic,
                                bearerToken: token,
                                title: candidate.title,
                                message: candidate.body,
                                clickURL: "https://chatgpt.com/codex/settings/usage",
                                allowInsecureLocal: allowLocal
                            )
                        }
                    }
                }
            }

            // Reconcile advance-scheduled ntfy banked-expiry reminders (no extra polling!)
            self.reconcileScheduledPhoneReminders(for: nextSnap)

            if changed {
                self.persisted.personalSnapshot = nextSnap
                self.persisted.personalResetEvents = self.personalResetEvents
                self.trimPersistedKeys()
                self.store.save(self.persisted)
            }

            // Schedule a one-shot deadline timer independent of ordinary polling intervals
            // so short lead times (such as 5 minutes) are never missed.
            self.scheduleRedemptionDeadlineTimer(for: nextSnap)

            // Evaluate optional, explicitly authorized automatic banked reset redemption.
            await self.evaluateAutoRedemptionIfNeeded(firstSnapshot: prevSnap, latestSnapshot: nextSnap)
        }
    }

    func authorizeAndEnableAutoRedemption(_ enabled: Bool) {
        if enabled {
            // Hard safety lock: isolated test profiles can NEVER consume real banked reset credits.
            guard !isIsolatedTestProfile else {
                preferences.autoRedemptionEnabled = false
                return
            }
            guard personalSnapshot.connectionState == .connected,
                  let key = personalSnapshot.accountKey, !key.isEmpty else {
                return
            }
            preferences.autoRedemptionAuthorizedAccountKey = key
            preferences.autoRedemptionEnabled = true
            scheduleRedemptionDeadlineTimer(for: personalSnapshot)
        } else {
            preferences.autoRedemptionEnabled = false
            redemptionDeadlineTimer?.invalidate()
            redemptionDeadlineTimer = nil
        }
    }

    func cancelAutoRedemption(for creditID: String) {
        preferences.canceledRedemptionCreditIDs.insert(creditID)
        scheduleRedemptionDeadlineTimer(for: personalSnapshot)
    }

    private func scheduleRedemptionDeadlineTimer(for snapshot: PersonalAccountSnapshot) {
        redemptionDeadlineTimer?.invalidate()
        redemptionDeadlineTimer = nil

        guard preferences.personalIntegrationEnabled,
              preferences.autoRedemptionEnabled,
              snapshot.connectionState == .connected,
              snapshot.accountKey == preferences.autoRedemptionAuthorizedAccountKey else {
            return
        }

        let now = Date()
        let summary = BankedResetManager.summarize(snapshot: snapshot, now: now)
        let eligible = summary.credits.first { item in
            item.lifecycleState == .available &&
            item.credit.resetType == "codexRateLimits" &&
            !preferences.canceledRedemptionCreditIDs.contains(item.credit.id) &&
            item.credit.expiresAt != nil
        }
        guard let target = eligible, let expiresAt = target.credit.expiresAt else { return }

        let triggerAt = AutoRedemptionEngine.scheduledRedemptionTime(
            expiresAt: expiresAt,
            leadTimeMinutes: preferences.autoRedemptionLeadTimeMinutes
        )
        let delay = max(1.0, triggerAt.timeIntervalSince(now))
        guard delay <= 7 * 86400 else { return } // re-evaluated naturally on future polls

        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.refreshPersonalAccount(force: true)
            }
        }
        timer.tolerance = min(5.0, delay * 0.05)
        RunLoop.main.add(timer, forMode: .common)
        redemptionDeadlineTimer = timer
    }

    private func evaluateAutoRedemptionIfNeeded(
        firstSnapshot: PersonalAccountSnapshot?,
        latestSnapshot: PersonalAccountSnapshot
    ) async {
        guard !isIsolatedTestProfile else { return }
        guard !isRedeemingBankedCredit else { return }
        guard preferences.personalIntegrationEnabled,
              preferences.autoRedemptionEnabled else { return }

        let now = Date()
        // Quick pre-check before spawning a second fresh confirmation snapshot
        let preCheck = AutoRedemptionEngine.evaluateEligibility(
            firstSnapshot: firstSnapshot,
            confirmationSnapshot: latestSnapshot,
            preferences: preferences,
            ledger: redemptionLedger,
            now: now
        )
        guard case .eligible = preCheck else { return }

        isRedeemingBankedCredit = true
        defer { isRedeemingBankedCredit = false }

        // Fresh second confirmation snapshot inside the redemption path
        let customPath = preferences.codexExecutablePath.isEmpty ? nil : preferences.codexExecutablePath
        let client = self.personalClient
        let confirmSnap = await Task.detached(priority: .utility) {
            await client.fetchPersonalSnapshot(customExecutablePath: customPath, now: Date())
        }.value

        // Re-check authorization, cancellation, and two-snapshot agreement immediately before write
        let finalCheck = AutoRedemptionEngine.evaluateEligibility(
            firstSnapshot: latestSnapshot,
            confirmationSnapshot: confirmSnap,
            preferences: preferences,
            ledger: redemptionLedger,
            now: Date()
        )
        guard case let .eligible(credit, idempotencyKey, _) = finalCheck,
              let accountKey = confirmSnap.accountKey,
              preferences.personalIntegrationEnabled,
              preferences.autoRedemptionEnabled,
              preferences.autoRedemptionAuthorizedAccountKey == accountKey,
              !preferences.canceledRedemptionCreditIDs.contains(credit.credit.id),
              let exp = credit.credit.expiresAt,
              Date() < exp else { return }

        // Persist durable pending ledger entry BEFORE sending the RPC write
        var record = AutoRedemptionRecord(
            idempotencyKey: idempotencyKey,
            creditID: credit.credit.id,
            accountKey: accountKey,
            expiresAt: exp,
            resetType: credit.credit.resetType,
            status: .pending,
            attemptedAt: Date(),
            outcomeMessage: "Redemption attempt started."
        )
        upsertLedgerRecord(record)

        let executor = self.redemptionExecutor
        let result = await Task.detached(priority: .utility) {
            await executor.consumeResetCredit(
                creditID: credit.credit.id,
                idempotencyKey: idempotencyKey,
                expectedAccountKey: accountKey,
                customExecutablePath: customPath
            )
        }.value

        record.status = AutoRedemptionEngine.mapOutcomeToStatus(result.outcome)
        record.completedAt = result.outcome.isTerminal ? Date() : nil
        record.outcomeMessage = result.message
        upsertLedgerRecord(record)

        if preferences.autoRedemptionNotificationsEnabled {
            _ = await notifications.sendAutoRedemptionNotification(outcome: result.outcome, message: result.message)
        }
        if preferences.phoneNotificationsEnabled && preferences.phoneNotifyAutoRedemption {
            let server = preferences.ntfyServerURL
            let topic = preferences.ntfyTopic
            let token = ntfyBearerToken.isEmpty ? nil : ntfyBearerToken
            let allowLocal = preferences.allowInsecureLocalNtfy
            Task.detached(priority: .utility) {
                _ = await PhoneNotificationSender.send(
                    serverURL: server,
                    topic: topic,
                    bearerToken: token,
                    title: "ResetRelay — \(result.outcome.displayName)",
                    message: result.message,
                    clickURL: "https://chatgpt.com/codex/settings/usage",
                    allowInsecureLocal: allowLocal
                )
            }
        }

        // Reconcile against fresh account state after attempting redemption
        let postSnap = await Task.detached(priority: .utility) {
            await client.fetchPersonalSnapshot(customExecutablePath: customPath, now: Date())
        }.value
        personalSnapshot = postSnap
        persisted.personalSnapshot = postSnap
        store.save(persisted)

        // Schedule next deadline if additional eligible credits remain (sequential processing)
        scheduleRedemptionDeadlineTimer(for: postSnap)
    }

    private func upsertLedgerRecord(_ record: AutoRedemptionRecord) {
        if let idx = redemptionLedger.firstIndex(where: { $0.idempotencyKey == record.idempotencyKey }) {
            redemptionLedger[idx] = record
        } else {
            redemptionLedger.insert(record, at: 0)
        }
        if redemptionLedger.count > 50 {
            redemptionLedger = Array(redemptionLedger.prefix(50))
        }
        persisted.redemptionLedger = redemptionLedger
        store.save(persisted)
    }

    func clearPersonalAccountData() {
        personalTask?.cancel()
        personalTask = nil
        redemptionDeadlineTimer?.invalidate()
        redemptionDeadlineTimer = nil
        personalResetEvents = []
        persisted.personalSnapshot = nil
        persisted.personalResetEvents = []
        // Revoke auto-redemption authorization, but PRESERVE redemptionLedger &
        // canceledRedemptionCreditIDs so clearing cached data can never cause a duplicate redemption.
        preferences.autoRedemptionEnabled = false
        preferences.autoRedemptionAuthorizedAccountKey = nil
        lastPersonalFetchAt = nil
        personalSnapshot = preferences.personalIntegrationEnabled
            ? PersonalAccountSnapshot(connectionState: .connecting)
            : PersonalAccountSnapshot(connectionState: .disabled)
        store.save(persisted)
    }

    func refreshHistoryOnDemand() {
        guard !isSimulating else { return }
        let stale = lastFullHistoryFetchAt.map { Date().timeIntervalSince($0) > 120 } ?? true
        if stale {
            scheduleRefresh(includeHistory: true)
        }
    }

    func acknowledgeCurrentHighlight() {
        var changed = false
        if let id = snapshot.highlightedEventID {
            persisted.acknowledgedEventIDs.insert(id)
            snapshot.state = (snapshot.primaryForecast?.percent24h ?? 0) >= preferences.highLikelihoodThresholdPercent ? .highLikelihood : .idle
            changed = true
        }
        if snapshot.hasUnseenReset, let latestID = snapshot.lastConfirmedReset?.canonicalIdentity ?? snapshot.unseenResetID {
            persisted.lastSeenResetID = latestID
            snapshot.hasUnseenReset = false
            snapshot.unseenResetID = nil
            changed = true
        }
        if changed {
            trimPersistedKeys()
            persisted.snapshot = snapshot
            store.save(persisted)
            onStateUpdated?(snapshot)
        }
    }

    func markResetSeen() {
        guard snapshot.hasUnseenReset else { return }
        if let latestID = snapshot.lastConfirmedReset?.canonicalIdentity ?? snapshot.unseenResetID {
            persisted.lastSeenResetID = latestID
        }
        snapshot.hasUnseenReset = false
        snapshot.unseenResetID = nil
        persisted.snapshot = snapshot
        store.save(persisted)
        onStateUpdated?(snapshot)
    }

    func generateRandomNtfyTopic() {
        preferences.ntfyTopic = ScheduledPhoneReminderEngine.generateRandomTopic()
        phoneTestStatus = nil
    }

    func disconnectPhoneNotifications() {
        preferences.phoneNotificationsEnabled = false
        reconcileScheduledPhoneReminders(for: personalSnapshot)
        phoneTestStatus = "Disconnected. Queued reminders canceled."
    }

    func sendTestPhoneNotification() {
        let server = preferences.ntfyServerURL
        let topic = preferences.ntfyTopic.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !topic.isEmpty else {
            phoneTestStatus = "Generate or enter a topic first."
            return
        }
        let token = ntfyBearerToken
        let allowLocal = preferences.allowInsecureLocalNtfy
        phoneTestStatus = "Sending…"
        Task { @MainActor in
            let result = await PhoneNotificationSender.send(
                serverURL: server,
                topic: topic,
                bearerToken: token.isEmpty ? nil : token,
                title: "ResetRelay — Test Notification",
                message: "If you see this on your phone, ntfy delivery is working.",
                allowInsecureLocal: allowLocal
            )
            switch result {
            case .success:
                phoneTestStatus = "Accepted by server. Confirm it appears on your phone."
            case .failure(let err):
                phoneTestStatus = "Failed: \(err.localizedDescription)"
            }
        }
    }

    private func reconcileScheduledPhoneReminders(for snapshot: PersonalAccountSnapshot) {
        let actions = ScheduledPhoneReminderEngine.planActions(
            snapshot: snapshot,
            existingRecords: persisted.scheduledPhoneReminders,
            preferences: preferences,
            now: Date()
        )
        guard !actions.isEmpty else { return }

        let token = ntfyBearerToken.isEmpty ? nil : ntfyBearerToken
        let allowLocal = preferences.allowInsecureLocalNtfy
        let currentHost = URL(string: preferences.ntfyServerURL)?.host?.lowercased()

        Task.detached(priority: .utility) { [weak self] in
            var updates: [ScheduledPhoneReminderRecord] = []
            for action in actions {
                switch action {
                case let .schedule(record, title, body), let .update(record, title, body):
                    let res = await PhoneNotificationSender.send(
                        serverURL: record.serverURL,
                        topic: record.topic,
                        bearerToken: token,
                        title: title,
                        message: body,
                        clickURL: "https://chatgpt.com/codex/settings/usage",
                        sequenceID: record.sequenceID,
                        deliverAt: record.scheduledDeliveryAt,
                        allowInsecureLocal: allowLocal
                    )
                    var finalRec = record
                    switch res {
                    case .success:
                        finalRec.status = .scheduled
                    case .failure(let err):
                        if case PhoneNotificationSender.DeliveryError.unsupportedDelay = err {
                            finalRec.status = .failed
                        } else {
                            finalRec.status = .uncertain
                        }
                    }
                    finalRec.lastUpdatedAt = Date()
                    updates.append(finalRec)

                case let .cancel(record):
                    let originalHost = URL(string: record.serverURL)?.host?.lowercased()
                    // Only forward Bearer token to the same host it was configured for.
                    let scopedToken = (originalHost != nil && originalHost == currentHost) ? token : nil
                    let res = await PhoneNotificationSender.cancel(
                        serverURL: record.serverURL,
                        topic: record.topic,
                        sequenceID: record.sequenceID,
                        bearerToken: scopedToken,
                        allowInsecureLocal: allowLocal
                    )
                    var finalRec = record
                    if case .success = res {
                        finalRec.status = .canceled
                    } else {
                        finalRec.status = .uncertain
                    }
                    finalRec.lastUpdatedAt = Date()
                    updates.append(finalRec)
                }
            }

            await MainActor.run {
                guard let self else { return }
                for rec in updates {
                    if let idx = self.persisted.scheduledPhoneReminders.firstIndex(where: { $0.id == rec.id }) {
                        self.persisted.scheduledPhoneReminders[idx] = rec
                    } else {
                        self.persisted.scheduledPhoneReminders.insert(rec, at: 0)
                    }
                }
                if self.persisted.scheduledPhoneReminders.count > 50 {
                    self.persisted.scheduledPhoneReminders = Array(self.persisted.scheduledPhoneReminders.prefix(50))
                }
                self.store.save(self.persisted)
            }
        }
    }

    #if DEBUG
    // MARK: - Simulation Mode (Debug builds only)

    func simulate(_ state: ResetState, notify: Bool = true) {
        isSimulating = true
        let sim = SimulationFixtures.snapshot(for: state)
        snapshot = sim
        onStateUpdated?(sim)
        if notify, state.notificationCategory != nil {
            Task { @MainActor in
                _ = await notifications.sendNotification(
                    state: state,
                    snapshot: sim,
                    sourceURL: sim.activeEvent?.sourceURL,
                    isSimulated: true
                )
            }
        }
    }

    func exitSimulation() {
        isSimulating = false
        snapshot = persisted.snapshot ?? ResetSnapshot(state: .idle)
        onStateUpdated?(snapshot)
        scheduleRefresh(includeHistory: false)
    }
    #endif

    // MARK: - Coordinated Adaptive Polling (with timer tolerance)

    private func rescheduleTimer() {
        pollTimer?.invalidate()
        let interval = currentPollInterval()
        let jitter = Double.random(in: 0...10)
        let timer = Timer(timeInterval: interval + jitter, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.scheduleRefresh(includeHistory: false)
                self?.refreshPersonalAccount(force: false)
            }
        }
        // Coalesce wakeups on Intel Macs to reduce energy impact.
        timer.tolerance = interval >= 120 ? 25 : 10
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func currentPollInterval() -> TimeInterval {
        switch snapshot.state {
        case .highLikelihood, .officialHint, .announced, .rollingOut:
            return max(60, preferences.activePollIntervalSeconds)
        default:
            return max(60, preferences.idlePollIntervalSeconds)
        }
    }

    private func scheduleRefresh(includeHistory: Bool, isWakeRecovery: Bool = false) {
        guard !isSimulating else { return }
        guard activeTask == nil else { return } // prevent overlapping cycles

        activeTask = Task { [weak self] in
            await self?.performRefresh(requestHistory: includeHistory, isWakeRecovery: isWakeRecovery)
            await MainActor.run {
                self?.activeTask = nil
            }
        }
    }

    private func canAttemptNotification(key: String, now: Date = Date()) -> Bool {
        if let until = failedNotificationCooldowns[key], until > now {
            return false
        }
        return true
    }

    private func recordNotificationFailure(key: String, now: Date = Date()) {
        // Keep eligibility intact for future recovery while avoiding spam every poll cycle
        failedNotificationCooldowns[key] = now.addingTimeInterval(300)
    }

    private func deliverPublicNotificationIfEligible(for target: ResetSnapshot?, now: Date = Date()) async -> Bool {
        guard let target else { return false }
        let decision = NotificationPolicy.shouldNotify(
            state: target.state,
            activeEvent: target.activeEvent,
            snapshot: target,
            hasCompletedInitialSync: persisted.hasCompletedInitialSync,
            notifiedKeys: persisted.notifiedKeys,
            preferences: preferences,
            now: now
        )
        guard decision.notify, let key = decision.dedupKey else { return false }
        guard canAttemptNotification(key: key, now: now) else { return false }

        let result = await notifications.sendNotification(
            state: target.state,
            snapshot: target,
            sourceURL: target.activeEvent?.sourceURL,
            identifier: "resetrelay-\(key)"
        )
        if result.submitted {
            persisted.notifiedKeys.insert(key)
            failedNotificationCooldowns.removeValue(forKey: key)
            trimPersistedKeys()
            store.save(persisted)
        } else {
            recordNotificationFailure(key: key, now: now)
        }

        // Prevent duplicate public ntfy alerts ONLY when the user's self-hosted relay
        // is reachable AND configured to deliver public alerts (ntfy or Web Push).
        let relaySuppressesPublicNtfy = RelayAlertPolicy.shouldSuppressLocalPublicNtfy(
            relayEnabled: preferences.relayEnabled,
            relayHandlesPublicNtfy: preferences.relayHandlesPublicNtfy,
            relayReachable: relayConnected,
            relayNtfyConfigured: relayNtfyConfigured,
            relayWebPushEnabled: relayWebPushEnabled
        )
        if !relaySuppressesPublicNtfy,
           let cat = target.state.notificationCategory,
           preferences.isPhoneNotificationEnabled(cat) {
            let copy = notifications.notificationContent(for: target.state, snapshot: target)
            let server = preferences.ntfyServerURL
            let topic = preferences.ntfyTopic
            let token = ntfyBearerToken
            let clickURL = target.activeEvent?.sourceURL
            let allowLocal = preferences.allowInsecureLocalNtfy
            Task.detached(priority: .utility) {
                _ = await PhoneNotificationSender.send(
                    serverURL: server,
                    topic: topic,
                    bearerToken: token.isEmpty ? nil : token,
                    title: copy.title,
                    message: copy.body,
                    clickURL: clickURL,
                    allowInsecureLocal: allowLocal
                )
            }
        }
        return result.submitted
    }

    private func updateCountdownTimerIfNeeded() {
        countdownTimer?.invalidate()
        countdownTimer = nil
        guard snapshot.state == .announced,
              let active = snapshot.activeEvent else { return }
        let timing = active.resolvedTiming()
        guard timing.precision == .exactTime,
              let target = timing.scheduledAt,
              target > Date() else { return }

        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.onStateUpdated?(self.snapshot)
                if Date() >= target {
                    self.countdownTimer?.invalidate()
                    self.countdownTimer = nil
                }
            }
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        countdownTimer = timer
    }

    private func performRefresh(requestHistory: Bool, isWakeRecovery: Bool = false) async {
        isRefreshing = true
        defer { isRefreshing = false }

        let now = Date()

        // Optional: consume cached public snapshot from user's own Cloudflare relay
        // to avoid duplicate upstream polling. Falls back seamlessly to direct providers
        // if unavailable, stale, or invalid.
        if preferences.relayEnabled && preferences.relayUseCachedSnapshots && !preferences.relayURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !requestHistory {
            let outcome = await relayClient.fetchSnapshot(
                rawURL: preferences.relayURL,
                etag: lastRelayETag,
                allowInsecureLocal: preferences.allowInsecureLocalRelay,
                now: now
            )
            switch outcome {
            case .notModified:
                relayConnected = true
                if let cachedRelaySnap = lastRelaySnapshot {
                    _ = await deliverPublicNotificationIfEligible(for: cachedRelaySnap, now: now)
                }
                updateCountdownTimerIfNeeded()
                return
            case let .fresh(relaySnap, etag):
                relayConnected = true
                lastRelayETag = etag
                lastRelaySnapshot = relaySnap
                relayStatusMessage = "Using fresh cached snapshot from relay"
                let previousState = snapshot.state
                let submittedNotif = await deliverPublicNotificationIfEligible(for: relaySnap, now: now)
                var shouldPersist = submittedNotif
                if !persisted.hasCompletedInitialSync {
                    persisted.hasCompletedInitialSync = true
                    if let latestID = relaySnap.lastConfirmedReset?.canonicalIdentity {
                        persisted.lastSeenResetID = latestID
                    }
                    shouldPersist = true
                }
                if !snapshot.isSemanticallyEqual(to: relaySnap) {
                    snapshot = relaySnap
                    onStateUpdated?(relaySnap)
                    shouldPersist = true
                } else {
                    snapshot.sourceStatuses = relaySnap.sourceStatuses
                }
                if shouldPersist {
                    trimPersistedKeys()
                    persisted.snapshot = relaySnap
                    store.save(persisted)
                }
                updateCountdownTimerIfNeeded()
                if previousState != relaySnap.state {
                    rescheduleTimer()
                }
                return
            case let .staleOrUnavailable(reason):
                relayConnected = false
                relayStatusMessage = "Relay unavailable (\(reason)) — using direct providers."
            }
        }

        let shouldFetchHistory = requestHistory
            || !persisted.hasCompletedInitialSync
            || (lastFullHistoryFetchAt.map { now.timeIntervalSince($0) >= Self.historyRefreshInterval } ?? true)

        let eligibleProviders = providers.filter { provider in
            guard preferences.isProviderEnabled(provider.id) else {
                providerStatuses[provider.id]?.state = .disabled
                return false
            }
            if let retryUntil = providerStatuses[provider.id]?.retryAfterUntil, retryUntil > now {
                return false
            }
            if let lastAttempt = lastProviderFetchAttempt[provider.id] {
                if now.timeIntervalSince(lastAttempt) < provider.id.minimumPollInterval {
                    return false
                }
            }
            return true
        }

        guard !eligibleProviders.isEmpty else { return }

        let client = self.httpClient
        // Perform all network I/O and JSON/XML parsing off the main actor.
        let outcomes: [(ProviderID, Result<ProviderFetchResult, Error>)] = await Task.detached(priority: .utility) {
            await withTaskGroup(of: (ProviderID, Result<ProviderFetchResult, Error>).self) { group in
                for provider in eligibleProviders {
                    group.addTask {
                        do {
                            let res = try await provider.fetch(using: client, includeHistory: shouldFetchHistory, now: now)
                            return (provider.id, .success(res))
                        } catch {
                            return (provider.id, .failure(error))
                        }
                    }
                }
                var collected: [(ProviderID, Result<ProviderFetchResult, Error>)] = []
                for await pair in group {
                    collected.append(pair)
                }
                return collected
            }
        }.value

        var anyContentChanged = false
        var anyFullHistoryFetched = false
        var anySucceeded = false

        for (pid, outcome) in outcomes {
            lastProviderFetchAttempt[pid] = now
            var status = providerStatuses[pid] ?? SourceStatus(provider: pid)
            status.lastAttemptAt = now

            switch outcome {
            case .success(let res):
                anySucceeded = true
                if !res.contentUnchanged {
                    lastProviderResults[pid] = res
                    anyContentChanged = true
                }
                if res.fetchedFullHistory {
                    anyFullHistoryFetched = true
                }
                status.lastSuccessAt = now
                status.lastHTTPStatus = res.httpStatus
                status.lastError = nil
                status.consecutiveFailures = 0
                status.retryAfterUntil = nil
                status.usedCachedCopy = res.usedCachedCopy
                if !res.contentUnchanged {
                    status.providerReportedStale = res.providerReportedStale
                    status.schemaValid = res.schemaValid
                    if let updated = res.lastContentUpdatedAt {
                        status.lastContentUpdatedAt = updated
                    }
                }
                if !status.schemaValid || status.providerReportedStale {
                    status.state = .degraded
                } else {
                    status.state = .healthy
                }
            case .failure(let err):
                anyContentChanged = true
                status.consecutiveFailures += 1
                status.lastError = err.localizedDescription
                let backoff: TimeInterval
                if case let HTTPClientError.rateLimited(retryAfter) = err {
                    backoff = max(retryAfter, pid.minimumPollInterval)
                } else if case let HTTPClientError.httpStatus(_, retryAfter?) = err {
                    backoff = max(retryAfter, pid.minimumPollInterval)
                } else {
                    let exp = min(pow(2.0, Double(status.consecutiveFailures)), 16.0)
                    backoff = min(exp * 60.0, 900.0)
                }
                status.retryAfterUntil = now.addingTimeInterval(backoff)
                status.state = status.consecutiveFailures >= 2 ? .offline : .degraded
            }
            providerStatuses[pid] = status
        }

        if anyFullHistoryFetched {
            lastFullHistoryFetchAt = now
        }

        // Handle wake without immediate internet connection: schedule up to 2 short
        // bounded retries (20s, 60s) rather than waiting an entire idle interval.
        if isWakeRecovery && !anySucceeded && wakeRetryAttempt < 2 {
            let delay: TimeInterval = wakeRetryAttempt == 0 ? 20 : 60
            wakeRetryAttempt += 1
            wakeRetryTimer?.invalidate()
            let retryTimer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    for pid in ProviderID.allCases where self.providerStatuses[pid]?.lastHTTPStatus != 429 {
                        self.providerStatuses[pid]?.retryAfterUntil = nil
                        self.lastProviderFetchAttempt[pid] = nil
                    }
                    self.scheduleRefresh(includeHistory: false, isWakeRecovery: true)
                }
            }
            retryTimer.tolerance = 5
            RunLoop.main.add(retryTimer, forMode: .common)
            wakeRetryTimer = retryTimer
        } else if anySucceeded {
            wakeRetryAttempt = 0
            wakeRetryTimer?.invalidate()
            wakeRetryTimer = nil
        }

        let allStatuses = ProviderID.allCases.compactMap { providerStatuses[$0] }

        // Skip engine recomputation and disk write if every response was unchanged & healthy
        // (unless we still have an eligible unnotified event waiting for retry/recovery).
        if !anyContentChanged && persisted.hasCompletedInitialSync {
            snapshot.sourceStatuses = allStatuses
            _ = await deliverPublicNotificationIfEligible(for: snapshot, now: now)
            updateCountdownTimerIfNeeded()
            return
        }

        let resultsToAggregate = ProviderID.allCases
            .filter { preferences.isProviderEnabled($0) }
            .compactMap { lastProviderResults[$0] }

        let previousState = snapshot.state
        let previousSnap = persisted.snapshot
        let ackIDs = persisted.acknowledgedEventIDs
        let seenID = persisted.lastSeenResetID
        let hadInitialSync = persisted.hasCompletedInitialSync
        let prefs = preferences
        let eng = engine

        let newSnapshot = await Task.detached(priority: .utility) {
            eng.buildSnapshot(
                results: resultsToAggregate,
                sourceStatuses: allStatuses,
                previousSnapshot: previousSnap,
                acknowledgedEventIDs: ackIDs,
                lastSeenResetID: seenID,
                hasCompletedInitialSync: hadInitialSync,
                preferences: prefs,
                now: now
            )
        }.value

        let submittedNotif = await deliverPublicNotificationIfEligible(for: newSnapshot, now: now)
        var shouldPersist = submittedNotif

        if !persisted.hasCompletedInitialSync && !resultsToAggregate.isEmpty {
            persisted.hasCompletedInitialSync = true
            if let latestID = newSnapshot.lastConfirmedReset?.canonicalIdentity {
                persisted.lastSeenResetID = latestID
            }
            shouldPersist = true
        }

        let semanticallyChanged = !snapshot.isSemanticallyEqual(to: newSnapshot)
        if semanticallyChanged {
            snapshot = newSnapshot
            onStateUpdated?(newSnapshot)
            shouldPersist = true
        } else {
            snapshot.sourceStatuses = allStatuses
        }

        if shouldPersist {
            trimPersistedKeys()
            persisted.snapshot = newSnapshot
            store.save(persisted)
        }

        updateCountdownTimerIfNeeded()

        if previousState != newSnapshot.state {
            rescheduleTimer()
        }
    }

    // MARK: - Self-Hosted Relay Connection & Secure Phone Pairing (Reusable by V0.7-B Onboarding)

    func connectRelay(rawURLOverride: String? = nil, usePendingToken: Bool = false) {
        let url = (rawURLOverride ?? preferences.relayURL).trimmingCharacters(in: .whitespacesAndNewlines)
        var credState = RelayCredentialState(
            activeOwnerToken: relayOwnerToken,
            pendingOwnerToken: pendingRelayOwnerToken,
            isConnected: relayConnected
        )
        let token = credState.tokenForConnect(preferPending: usePendingToken).trimmingCharacters(in: .whitespacesAndNewlines)
        let allowLocal = preferences.allowInsecureLocalRelay
        relayIsWorking = true
        relayStatusMessage = "Verifying relay…"
        let client = self.relayClient
        Task { @MainActor in
            defer { self.relayIsWorking = false }
            do {
                let verified = try await client.verifyAndInitialize(rawURL: url, ownerToken: token, allowInsecureLocal: allowLocal)
                self.preferences.relayURL = verified.baseURL.absoluteString
                self.preferences.relayEnabled = true
                if usePendingToken && !self.pendingRelayOwnerToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    credState.promotePendingAfterVerifiedConnect()
                    self.relayOwnerToken = credState.activeOwnerToken
                    self.pendingRelayOwnerToken = ""
                }
                self.relayConnected = true
                self.relayNtfyConfigured = verified.capabilities.ntfyConfigured
                self.relayWebPushEnabled = verified.capabilities.webPushEnabled || verified.initResult.initialized
                self.lastRelayETag = nil
                self.relayStatusMessage = "Connected (v\(verified.capabilities.relayVersion) · VAPID: \(verified.initResult.vapidSource))"
                await self.refreshRelayDevicesAsync()
            } catch {
                // Keep existing active relay connection/credentials untouched on failed setup attempt.
                if !usePendingToken {
                    self.relayConnected = false
                }
                self.relayStatusMessage = error.localizedDescription
            }
        }
    }

    func disconnectRelay() {
        preferences.relayEnabled = false
        preferences.relayHandlesPublicNtfy = false
        relayConnected = false
        relayNtfyConfigured = false
        relayWebPushEnabled = false
        relayOwnerToken = ""
        relayDevices = []
        relayPairingResult = nil
        lastRelayETag = nil
        lastRelaySnapshot = nil
        relayStatusMessage = "Disconnected. Direct provider monitoring remains active."
    }

    func refreshRelayDevices() {
        Task { @MainActor in
            await refreshRelayDevicesAsync()
        }
    }

    private func refreshRelayDevicesAsync() async {
        guard !preferences.relayURL.isEmpty, !relayOwnerToken.isEmpty else { return }
        do {
            relayDevices = try await relayClient.listDevices(
                rawURL: preferences.relayURL,
                ownerToken: relayOwnerToken,
                allowInsecureLocal: preferences.allowInsecureLocalRelay
            )
        } catch {
            relayStatusMessage = error.localizedDescription
        }
    }

    func createPhonePairingCode(label: String = "Phone") {
        let url = preferences.relayURL
        let token = relayOwnerToken
        let allowLocal = preferences.allowInsecureLocalRelay
        relayIsWorking = true
        let client = self.relayClient
        Task { @MainActor in
            defer { self.relayIsWorking = false }
            do {
                let result = try await client.createPairingCode(rawURL: url, ownerToken: token, label: label, allowInsecureLocal: allowLocal)
                self.relayPairingResult = result
                self.relayStatusMessage = "Pairing code generated (single-use, expires in 10 min)."
            } catch {
                self.relayStatusMessage = error.localizedDescription
            }
        }
    }

    func clearPairingCode() {
        relayPairingResult = nil
    }

    func revokeRelayDevice(_ deviceID: String) {
        let url = preferences.relayURL
        let token = relayOwnerToken
        let allowLocal = preferences.allowInsecureLocalRelay
        let client = self.relayClient
        Task { @MainActor in
            do {
                try await client.revokeDevice(rawURL: url, ownerToken: token, deviceId: deviceID, allowInsecureLocal: allowLocal)
                await self.refreshRelayDevicesAsync()
                self.relayStatusMessage = "Device revoked."
            } catch {
                self.relayStatusMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Onboarding Helpers (Reusable by Settings & Onboarding Window)

    func requestOpenOnboarding(at step: OnboardingStep? = nil) {
        onOpenOnboardingRequested?(step)
    }

    func requestOpenSettings() {
        onOpenSettingsRequested?()
    }

    func setOnboardingStep(_ step: OnboardingStep) {
        preferences.onboardingCurrentStep = step.rawValue
    }

    func completeOnboarding() {
        preferences.hasCompletedOnboarding = true
        preferences.onboardingCurrentStep = ""
    }

    func skipOnboarding() {
        preferences.hasCompletedOnboarding = true
        preferences.onboardingCurrentStep = ""
    }

    /// Generates a new cryptographically secure token into the isolated pending slot
    /// so any existing connected relay's Keychain credential stays untouched.
    @discardableResult
    func generatePendingRelayOwnerToken() -> String {
        var cred = RelayCredentialState(
            activeOwnerToken: relayOwnerToken,
            pendingOwnerToken: pendingRelayOwnerToken,
            isConnected: relayConnected
        )
        let generated = RelayOwnerTokenGenerator.generate(byteCount: 32)
        cred.setGeneratedPendingToken(generated)
        pendingRelayOwnerToken = cred.pendingOwnerToken
        return generated
    }

    func detectCodexCLIStatus() async -> (found: Bool, version: String?, path: String?) {
        let customPath = preferences.codexExecutablePath
        return await Task.detached(priority: .utility) {
            guard let url = CodexCLIClient.discoverExecutable(customPath: customPath) else {
                return (false, nil, nil)
            }
            let version = CodexCLIClient.detectCLIVersion(executableURL: url)
            return (true, version, url.path)
        }.value
    }

    private func trimPersistedKeys() {
        if persisted.notifiedKeys.count > Self.maxStoredKeys {
            persisted.notifiedKeys = Set(persisted.notifiedKeys.prefix(Self.maxStoredKeys))
        }
        if persisted.sentExpiryReminderKeys.count > Self.maxStoredKeys {
            persisted.sentExpiryReminderKeys = Set(persisted.sentExpiryReminderKeys.prefix(Self.maxStoredKeys))
        }
        if persisted.acknowledgedEventIDs.count > Self.maxStoredKeys {
            persisted.acknowledgedEventIDs = Set(persisted.acknowledgedEventIDs.prefix(Self.maxStoredKeys))
        }
    }

    // MARK: - Preferences & Launch at Login

    private static func loadPreferences(from defaults: UserDefaults = .standard) -> UserPreferences {
        guard let data = defaults.data(forKey: prefsKey),
              let prefs = try? JSONDecoder().decode(UserPreferences.self, from: data) else {
            return UserPreferences()
        }
        return prefs
    }

    private func savePreferences() {
        guard !isPreviewInstance else { return }
        if let data = try? JSONEncoder().encode(preferences) {
            userDefaults.set(data, forKey: Self.prefsKey)
        }
    }

    private func updateLaunchAtLogin(_ enabled: Bool) {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        if #available(macOS 13.0, *) {
            do {
                if enabled {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                // Non-fatal in unsigned dev builds
            }
        }
    }
}
