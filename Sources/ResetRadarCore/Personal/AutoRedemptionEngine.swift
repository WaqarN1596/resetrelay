import CryptoKit
import Foundation

public enum AutoRedemptionOutcome: String, Codable, Equatable, Sendable {
    case reset
    case alreadyRedeemed
    case nothingToReset
    case noCredit
    case uncertain
    case failed
    case canceled

    public var isTerminal: Bool {
        switch self {
        case .reset, .alreadyRedeemed, .noCredit, .canceled:
            return true
        case .nothingToReset, .uncertain, .failed:
            return false
        }
    }

    public var displayName: String {
        switch self {
        case .reset: return "Redeemed"
        case .alreadyRedeemed: return "Already redeemed"
        case .nothingToReset: return "Nothing to reset"
        case .noCredit: return "No credit available"
        case .uncertain: return "Uncertain — reconciling"
        case .failed: return "Failed"
        case .canceled: return "Canceled"
        }
    }
}

public enum AutoRedemptionRecordStatus: String, Codable, Equatable, Sendable {
    case pending
    case completed
    case nothingToReset
    case noCredit
    case uncertain
    case failed
    case canceled

    public var isTerminal: Bool {
        switch self {
        case .completed, .noCredit, .canceled:
            return true
        case .pending, .nothingToReset, .uncertain, .failed:
            return false
        }
    }
}

public struct AutoRedemptionRecord: Codable, Identifiable, Equatable, Sendable {
    public let idempotencyKey: String
    public var id: String { idempotencyKey }
    public let creditID: String
    public let accountKey: String
    public let expiresAt: Date
    public let resetType: String
    public var status: AutoRedemptionRecordStatus
    public let attemptedAt: Date
    public var completedAt: Date?
    public var outcomeMessage: String?

    public init(
        idempotencyKey: String,
        creditID: String,
        accountKey: String,
        expiresAt: Date,
        resetType: String,
        status: AutoRedemptionRecordStatus,
        attemptedAt: Date = Date(),
        completedAt: Date? = nil,
        outcomeMessage: String? = nil
    ) {
        self.idempotencyKey = idempotencyKey
        self.creditID = creditID
        self.accountKey = accountKey
        self.expiresAt = expiresAt
        self.resetType = resetType
        self.status = status
        self.attemptedAt = attemptedAt
        self.completedAt = completedAt
        self.outcomeMessage = outcomeMessage
    }
}

public enum AutoRedemptionEligibility: Equatable, Sendable {
    case eligible(credit: ClassifiedBankedCredit, idempotencyKey: String, triggerAt: Date)
    case ineligible(reason: String)
}

public protocol AutoRedemptionExecuting: Sendable {
    func consumeResetCredit(
        creditID: String,
        idempotencyKey: String,
        expectedAccountKey: String,
        customExecutablePath: String?
    ) async -> (outcome: AutoRedemptionOutcome, message: String)
}

/// Pure safety-gate engine for optional, explicitly authorized automatic banked reset redemption.
public enum AutoRedemptionEngine {
    public static let allowedLeadTimesMinutes: [Int] = [5, 10, 15, 30, 60]
    public static let maxFreshnessSeconds: TimeInterval = 10 * 60
    public static let maxLeadTimeSeconds: TimeInterval = 60 * 60

    /// Deterministic RFC-4122-shaped UUID derived from backend credit identity, expiry, and account.
    /// Guarantees retries after ambiguous outcomes reuse the exact same logical attempt.
    public static func deterministicIdempotencyKey(accountKey: String, creditID: String, expiresAt: Date) -> String {
        let unix = Int(expiresAt.timeIntervalSince1970.rounded())
        let raw = "resetrelay|\(accountKey)|\(creditID)|\(unix)"
        let bytes = Array(SHA256.hash(data: Data(raw.utf8)).prefix(16))
        var b = bytes
        b[6] = (b[6] & 0x0F) | 0x40 // version 4 shape
        b[8] = (b[8] & 0x3F) | 0x80 // RFC-4122 variant
        let hex = b.map { String(format: "%02x", $0) }.joined()
        let p1 = hex.prefix(8)
        let p2 = hex.dropFirst(8).prefix(4)
        let p3 = hex.dropFirst(12).prefix(4)
        let p4 = hex.dropFirst(16).prefix(4)
        let p5 = hex.dropFirst(20).prefix(12)
        return "\(p1)-\(p2)-\(p3)-\(p4)-\(p5)"
    }

    public static func scheduledRedemptionTime(expiresAt: Date, leadTimeMinutes: Int) -> Date {
        let clampedLead = min(max(leadTimeMinutes, 5), 60)
        return expiresAt.addingTimeInterval(-TimeInterval(clampedLead * 60))
    }

    /// Evaluates every mandatory safety gate before authorizing an automatic redemption.
    public static func evaluateEligibility(
        firstSnapshot: PersonalAccountSnapshot?,
        confirmationSnapshot: PersonalAccountSnapshot?,
        preferences: UserPreferences,
        ledger: [AutoRedemptionRecord],
        now: Date = Date()
    ) -> AutoRedemptionEligibility {
        // Gate 1 & 2: Explicit opt-in + personal integration enabled
        guard preferences.personalIntegrationEnabled else {
            return .ineligible(reason: "Personal integration is disabled.")
        }
        guard preferences.autoRedemptionEnabled else {
            return .ineligible(reason: "Automatic redemption is disabled.")
        }

        // Gate 3: Fresh connected snapshot matching explicitly authorized account
        guard let snap = confirmationSnapshot, snap.connectionState == .connected else {
            return .ineligible(reason: "No connected account snapshot available.")
        }
        guard let accountKey = snap.accountKey, !accountKey.isEmpty else {
            return .ineligible(reason: "Missing account identity.")
        }
        guard let authorizedKey = preferences.autoRedemptionAuthorizedAccountKey,
              !authorizedKey.isEmpty,
              authorizedKey == accountKey else {
            return .ineligible(reason: "Active account is not authorized for automatic redemption.")
        }
        guard now.timeIntervalSince(snap.sampledAt) <= maxFreshnessSeconds else {
            return .ineligible(reason: "Account snapshot is stale.")
        }

        // Gate 4: Earliest expiring available codexRateLimits credit with opaque non-empty ID & expiry
        let summary = BankedResetManager.summarize(snapshot: snap, now: now)
        guard let target = summary.mostUrgentAvailable,
              !target.credit.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              target.credit.resetType == "codexRateLimits",
              let expiresAt = target.credit.expiresAt else {
            return .ineligible(reason: "No eligible expiring banked credit found.")
        }

        // Gate 5: Not expired and within authorized [expiresAt - leadTime, expiresAt) window
        let remaining = expiresAt.timeIntervalSince(now)
        guard remaining > 0 else {
            return .ineligible(reason: "Credit has already expired.")
        }
        let clampedLead = min(max(preferences.autoRedemptionLeadTimeMinutes, 5), 60)
        let leadSeconds = min(TimeInterval(clampedLead * 60), maxLeadTimeSeconds)
        let triggerAt = expiresAt.addingTimeInterval(-leadSeconds)
        guard now >= triggerAt else {
            return .ineligible(reason: "Outside authorized redemption window.")
        }

        // Gate 6: User has not canceled this specific credit
        if preferences.canceledRedemptionCreditIDs.contains(target.credit.id) {
            return .ineligible(reason: "Redemption for this credit was canceled.")
        }

        // Gate 7: Two-snapshot identity agreement (credit ID, expiry, resetType, available status)
        guard let first = firstSnapshot,
              first.connectionState == .connected,
              first.accountKey == accountKey,
              let matchingInFirst = first.bankedCredits.first(where: {
                  $0.id == target.credit.id &&
                  $0.status == .available &&
                  $0.resetType == target.credit.resetType &&
                  $0.expiresAt == expiresAt
              }) else {
            return .ineligible(reason: "Two fresh snapshots did not agree on the target credit.")
        }
        _ = matchingInFirst

        // Gate 8: Ledger check — no terminal outcome for this deterministic idempotency key
        let idempotencyKey = deterministicIdempotencyKey(
            accountKey: accountKey,
            creditID: target.credit.id,
            expiresAt: expiresAt
        )
        if let existing = ledger.first(where: { $0.idempotencyKey == idempotencyKey }), existing.status.isTerminal {
            return .ineligible(reason: "Credit already reached terminal state (\(existing.status.rawValue)).")
        }

        return .eligible(credit: target, idempotencyKey: idempotencyKey, triggerAt: triggerAt)
    }

    public static func mapOutcomeToStatus(_ outcome: AutoRedemptionOutcome) -> AutoRedemptionRecordStatus {
        switch outcome {
        case .reset, .alreadyRedeemed: return .completed
        case .nothingToReset: return .nothingToReset
        case .noCredit: return .noCredit
        case .uncertain: return .uncertain
        case .failed: return .failed
        case .canceled: return .canceled
        }
    }
}
