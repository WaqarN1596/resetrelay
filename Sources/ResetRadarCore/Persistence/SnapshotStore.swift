import Foundation

public struct PersistedRadarState: Codable, Sendable {
    public var snapshot: ResetSnapshot?
    public var personalSnapshot: PersonalAccountSnapshot?
    public var personalResetEvents: [PersonalResetEvent]
    public var notifiedKeys: Set<String>
    public var sentExpiryReminderKeys: Set<String>
    public var scheduledPhoneReminders: [ScheduledPhoneReminderRecord]
    public var redemptionLedger: [AutoRedemptionRecord]
    public var acknowledgedEventIDs: Set<String>
    public var lastSeenResetID: String?
    public var hasCompletedInitialSync: Bool

    public init(
        snapshot: ResetSnapshot? = nil,
        personalSnapshot: PersonalAccountSnapshot? = nil,
        personalResetEvents: [PersonalResetEvent] = [],
        notifiedKeys: Set<String> = [],
        sentExpiryReminderKeys: Set<String> = [],
        scheduledPhoneReminders: [ScheduledPhoneReminderRecord] = [],
        redemptionLedger: [AutoRedemptionRecord] = [],
        acknowledgedEventIDs: Set<String> = [],
        lastSeenResetID: String? = nil,
        hasCompletedInitialSync: Bool = false
    ) {
        self.snapshot = snapshot
        self.personalSnapshot = personalSnapshot
        self.personalResetEvents = personalResetEvents
        self.notifiedKeys = notifiedKeys
        self.sentExpiryReminderKeys = sentExpiryReminderKeys
        self.scheduledPhoneReminders = scheduledPhoneReminders
        self.redemptionLedger = redemptionLedger
        self.acknowledgedEventIDs = acknowledgedEventIDs
        self.lastSeenResetID = lastSeenResetID
        self.hasCompletedInitialSync = hasCompletedInitialSync
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        snapshot = try c.decodeIfPresent(ResetSnapshot.self, forKey: .snapshot)
        personalSnapshot = try c.decodeIfPresent(PersonalAccountSnapshot.self, forKey: .personalSnapshot)
        personalResetEvents = try c.decodeIfPresent([PersonalResetEvent].self, forKey: .personalResetEvents) ?? []
        notifiedKeys = try c.decodeIfPresent(Set<String>.self, forKey: .notifiedKeys) ?? []
        sentExpiryReminderKeys = try c.decodeIfPresent(Set<String>.self, forKey: .sentExpiryReminderKeys) ?? []
        scheduledPhoneReminders = try c.decodeIfPresent([ScheduledPhoneReminderRecord].self, forKey: .scheduledPhoneReminders) ?? []
        redemptionLedger = try c.decodeIfPresent([AutoRedemptionRecord].self, forKey: .redemptionLedger) ?? []
        acknowledgedEventIDs = try c.decodeIfPresent(Set<String>.self, forKey: .acknowledgedEventIDs) ?? []
        lastSeenResetID = try c.decodeIfPresent(String.self, forKey: .lastSeenResetID)
        hasCompletedInitialSync = try c.decodeIfPresent(Bool.self, forKey: .hasCompletedInitialSync) ?? false
    }
}

/// Atomic local JSON persistence stored inside Application Support (no cloud, no account).
public final class SnapshotStore: Sendable {
    private let fileURL: URL

    public init(directory: URL? = nil, filename: String = "radar_state.json") {
        let baseDir: URL
        if let directory {
            baseDir = directory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            baseDir = appSupport.appendingPathComponent("ResetRadar", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        self.fileURL = baseDir.appendingPathComponent(filename)
    }

    public func load() -> PersistedRadarState {
        guard let data = try? Data(contentsOf: fileURL) else {
            return PersistedRadarState()
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(PersistedRadarState.self, from: data)) ?? PersistedRadarState()
    }

    public func save(_ state: PersistedRadarState) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(state) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

/// Pure notification-suppression helper shared by app & unit tests.
public enum NotificationPolicy {
    public static func maxNotificationAge(for state: ResetState) -> TimeInterval? {
        switch state {
        case .confirmed: return 24 * 3600
        case .rollingOut: return 6 * 3600
        case .announced, .bankedAvailable: return 36 * 3600
        case .officialHint: return 18 * 3600
        case .highLikelihood, .idle, .stale: return nil
        }
    }

    public static func shouldNotify(
        state: ResetState,
        activeEvent: ResetEvent?,
        snapshot: ResetSnapshot,
        hasCompletedInitialSync: Bool,
        notifiedKeys: Set<String>,
        preferences: UserPreferences,
        now: Date? = nil
    ) -> (notify: Bool, dedupKey: String?) {
        // Never notify on initial launch historical backfill
        guard hasCompletedInitialSync else { return (false, nil) }
        guard let category = state.notificationCategory else { return (false, nil) }
        guard preferences.isNotificationEnabled(category) else { return (false, nil) }

        // Avoid flooding users with outdated historical events on wake or restart,
        // while always delivering legitimate missed resets/announcements within the window.
        let referenceNow = now ?? snapshot.generatedAt
        if let event = activeEvent, let maxAge = maxNotificationAge(for: state) {
            if referenceNow.timeIntervalSince(event.eventTimestamp) > maxAge {
                return (false, nil)
            }
        }

        // Suppress alert if event explicitly excludes the user's selected plan
        if let event = activeEvent, event.explicitlyExcludes(plan: preferences.selectedPlan) {
            return (false, nil)
        }

        let key: String
        if let event = activeEvent {
            key = "\(state.rawValue):\(event.canonicalIdentity)"
        } else if state == .highLikelihood {
            // Rate-limit high-likelihood notifications to once per UTC day bucket
            let dayBucket = Int(snapshot.generatedAt.timeIntervalSince1970 / 86400)
            key = "highLikelihood:\(dayBucket)"
        } else {
            return (false, nil)
        }

        if notifiedKeys.contains(key) {
            return (false, nil)
        }
        return (true, key)
    }
}
