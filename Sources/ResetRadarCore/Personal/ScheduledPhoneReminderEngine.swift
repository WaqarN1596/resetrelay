import CryptoKit
import Foundation
import Security

public enum ScheduledPhoneReminderStatus: String, Codable, Equatable, Sendable {
    case scheduled
    case canceled
    case uncertain
    case delivered
    case failed
}

/// Persisted record mapping a local credit/interval to an opaque random ntfy Sequence ID.
/// `localCreditKey` is a SHA-256 hash kept strictly local and never transmitted to ntfy.
public struct ScheduledPhoneReminderRecord: Codable, Identifiable, Equatable, Sendable {
    public let id: String                 // "\(localCreditKey):\(intervalMinutes)"
    public let localCreditKey: String     // SHA-256(accountKey|creditID) — NEVER sent remotely
    public let intervalMinutes: Int
    public let sequenceID: String         // Opaque random ID sent as X-Sequence-ID
    public var scheduledDeliveryAt: Date
    public var expiresAt: Date
    public let serverURL: String
    public let topic: String
    public var status: ScheduledPhoneReminderStatus
    public var lastUpdatedAt: Date

    public init(
        localCreditKey: String,
        intervalMinutes: Int,
        sequenceID: String,
        scheduledDeliveryAt: Date,
        expiresAt: Date,
        serverURL: String,
        topic: String,
        status: ScheduledPhoneReminderStatus,
        lastUpdatedAt: Date = Date()
    ) {
        self.id = "\(localCreditKey):\(intervalMinutes)"
        self.localCreditKey = localCreditKey
        self.intervalMinutes = intervalMinutes
        self.sequenceID = sequenceID
        self.scheduledDeliveryAt = scheduledDeliveryAt
        self.expiresAt = expiresAt
        self.serverURL = serverURL
        self.topic = topic
        self.status = status
        self.lastUpdatedAt = lastUpdatedAt
    }
}

public enum PhoneReminderAction: Equatable, Sendable {
    case schedule(record: ScheduledPhoneReminderRecord, title: String, body: String)
    case update(record: ScheduledPhoneReminderRecord, title: String, body: String)
    case cancel(record: ScheduledPhoneReminderRecord)
}

/// Pure reconciliation planner for advance-scheduled ntfy banked-reset expiry reminders.
public enum ScheduledPhoneReminderEngine {
    /// Official ntfy default delayed-delivery horizon: 10 seconds minimum, 3 days (72h) maximum.
    public static let minDelaySeconds: TimeInterval = 10
    public static let maxDelaySeconds: TimeInterval = 72 * 3600

    /// Generates a cryptographically random opaque topic ID (never derives from account identity).
    public static func generateRandomTopic(prefix: String = "resetrelay") -> String {
        "\(prefix)-\(randomHex(byteCount: 8))"
    }

    /// Generates a cryptographically random opaque ntfy Sequence ID.
    public static func generateOpaqueSequenceID() -> String {
        "rr-\(randomHex(byteCount: 8))"
    }

    public static func localCreditKey(accountKey: String, creditID: String) -> String {
        let digest = SHA256.hash(data: Data("\(accountKey)|\(creditID)".utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Builds an `ntfy://host/topic` deep link for QR codes and mobile app subscription.
    /// Never embeds authentication tokens or secrets.
    public static func subscriptionDeepLink(serverURL: String, topic: String) -> URL? {
        let cleanServer = serverURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let cleanTopic = topic.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !cleanTopic.isEmpty,
              let parsed = URL(string: cleanServer),
              let host = parsed.host, !host.isEmpty else {
            return nil
        }
        let portPart = parsed.port.map { ":\($0)" } ?? ""
        return URL(string: "ntfy://\(host)\(portPart)/\(cleanTopic)")
    }

    /// Validates that a remote ntfy server uses HTTPS. Plain HTTP is allowed only for loopback
    /// hosts when the user explicitly enables the local development exception.
    public static func isAllowedServerURL(_ raw: String, allowInsecureLocal: Bool) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(), !host.isEmpty else {
            return false
        }
        if scheme == "https" { return true }
        if scheme == "http" && allowInsecureLocal {
            return host == "localhost" || host == "127.0.0.1" || host == "::1"
        }
        return false
    }

    public static func reminderCopy(interval: ExpiryReminderInterval) -> (title: String, body: String) {
        let span: String
        switch interval {
        case .twentyFourHours: span = "24 hours"
        case .sixHours: span = "6 hours"
        case .oneHour: span = "one hour"
        case .fifteenMinutes: span = "15 minutes"
        }
        return (
            title: "ResetRelay — Banked Reset Reminder",
            body: "A previously detected banked Codex reset may expire in \(span). Check your Codex usage."
        )
    }

    /// Reconciles currently available banked credits against persisted scheduled reminder records.
    public static func planActions(
        snapshot: PersonalAccountSnapshot?,
        existingRecords: [ScheduledPhoneReminderRecord],
        preferences: UserPreferences,
        now: Date = Date()
    ) -> [PhoneReminderAction] {
        var actions: [PhoneReminderAction] = []
        let activeScheduled = existingRecords.filter { $0.status == .scheduled || $0.status == .uncertain }

        let featureEnabled = preferences.personalIntegrationEnabled
            && preferences.phoneNotificationsEnabled
            && preferences.phoneNotifyBankedExpiry
            && preferences.bankedExpiryRemindersEnabled
            && !preferences.ntfyTopic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && isAllowedServerURL(preferences.ntfyServerURL, allowInsecureLocal: preferences.allowInsecureLocalNtfy)

        let cleanServer = preferences.ntfyServerURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let cleanTopic = preferences.ntfyTopic.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        // If disabled or server/topic changed, cancel all previously scheduled reminders.
        guard featureEnabled else {
            for rec in activeScheduled {
                actions.append(.cancel(record: rec))
            }
            return actions
        }

        guard let snapshot, snapshot.connectionState == .connected,
              let accountKey = snapshot.accountKey, !accountKey.isEmpty else {
            // Do NOT blindly cancel on transient offline/error states — preserve queued reminders.
            return []
        }

        // Ignore stale snapshots when deciding cancellations or new schedules.
        if now.timeIntervalSince(snapshot.sampledAt) > BankedResetManager.maxFreshnessForReminders {
            return []
        }

        let summary = BankedResetManager.summarize(snapshot: snapshot, now: now)
        let intervals = ExpiryReminderInterval.allCases.filter {
            preferences.enabledExpiryReminderIntervals.contains($0.rawValue)
        }

        var desiredIDs: Set<String> = []
        let existingByID = Dictionary(uniqueKeysWithValues: existingRecords.map { ($0.id, $0) })

        for item in summary.credits where item.lifecycleState == .available {
            guard let expiresAt = item.credit.expiresAt,
                  !preferences.canceledRedemptionCreditIDs.contains(item.credit.id) else {
                continue
            }
            let creditKey = localCreditKey(accountKey: accountKey, creditID: item.credit.id)

            for interval in intervals {
                let deliverAt = expiresAt.addingTimeInterval(-interval.seconds)
                let delay = deliverAt.timeIntervalSince(now)
                guard delay >= minDelaySeconds, delay <= maxDelaySeconds else { continue }

                let recordID = "\(creditKey):\(interval.rawValue)"
                desiredIDs.insert(recordID)
                let copy = reminderCopy(interval: interval)

                if let existing = existingByID[recordID],
                   existing.serverURL == cleanServer,
                   existing.topic == cleanTopic {
                    if existing.status == .scheduled {
                        // Replace only if expiration shifted meaningfully (> 60s)
                        if abs(existing.expiresAt.timeIntervalSince(expiresAt)) > 60 {
                            var updated = existing
                            updated.expiresAt = expiresAt
                            updated.scheduledDeliveryAt = deliverAt
                            updated.lastUpdatedAt = now
                            actions.append(.update(record: updated, title: copy.title, body: copy.body))
                        }
                    } else if existing.status == .failed || existing.status == .uncertain {
                        var retry = existing
                        retry.expiresAt = expiresAt
                        retry.scheduledDeliveryAt = deliverAt
                        retry.lastUpdatedAt = now
                        actions.append(.update(record: retry, title: copy.title, body: copy.body))
                    }
                    // Already .canceled or .delivered -> do not re-schedule
                } else {
                    let rec = ScheduledPhoneReminderRecord(
                        localCreditKey: creditKey,
                        intervalMinutes: interval.rawValue,
                        sequenceID: generateOpaqueSequenceID(),
                        scheduledDeliveryAt: deliverAt,
                        expiresAt: expiresAt,
                        serverURL: cleanServer,
                        topic: cleanTopic,
                        status: .scheduled,
                        lastUpdatedAt: now
                    )
                    actions.append(.schedule(record: rec, title: copy.title, body: copy.body))
                }
            }
        }

        // Cancel any previously scheduled reminders that are no longer desired (redeemed, canceled,
        // account switched, server/topic changed, or interval disabled).
        for rec in activeScheduled {
            let deliveryStillInFuture = rec.scheduledDeliveryAt > now.addingTimeInterval(5)
            let targetChanged = rec.serverURL != cleanServer || rec.topic != cleanTopic
            if !desiredIDs.contains(rec.id) && (deliveryStillInFuture || targetChanged) {
                actions.append(.cancel(record: rec))
            }
        }

        return actions
    }

    private static func randomHex(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}
