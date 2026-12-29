import AppKit
import Foundation
import UserNotifications
import ResetRadarCore

struct NotificationDeliveryResult: Equatable, Sendable {
    let submitted: Bool
    let errorMessage: String?
    let authorizationDenied: Bool
}

@MainActor
final class NotificationManager: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let openSourceActionID = "OPEN_SOURCE_URL"
    static let categoryID = "RESET_RADAR_EVENT"

    @Published private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    @Published private(set) var alertStyle: UNAlertStyle = .none
    @Published private(set) var lastSubmissionStatus: String?
    @Published private(set) var lastDeliveryError: String?
    @Published private(set) var lastSubmittedAt: Date?

    var onOpenPopoverRequested: (() -> Void)?
    var onAuthorizationBecameAvailable: (() -> Void)?

    private let center: UNUserNotificationCenter?

    override init() {
        // UNUserNotificationCenter crashes if accessed outside a valid app bundle (e.g. unit test host)
        if Bundle.main.bundleURL.pathExtension == "app" {
            self.center = UNUserNotificationCenter.current()
        } else {
            self.center = nil
        }
        super.init()
        configureCategories()
    }

    var isAuthorized: Bool {
        authorizationStatus == .authorized || authorizationStatus == .provisional
    }

    var authorizationStatusLabel: String {
        switch authorizationStatus {
        case .authorized: return "Authorized"
        case .provisional: return "Provisional"
        case .denied: return "Denied"
        case .notDetermined: return "Not determined"
        @unknown default: return "Unknown"
        }
    }

    var alertStyleLabel: String {
        switch alertStyle {
        case .alert: return "Alerts (persistent)"
        case .banner: return "Banners (auto-dismiss)"
        case .none: return "None"
        @unknown default: return "Unknown"
        }
    }

    func requestAuthorizationIfNeeded() {
        guard let center else {
            lastDeliveryError = "Notifications require running from a signed .app bundle."
            return
        }
        center.delegate = self
        center.getNotificationSettings { [weak self] settings in
            Task { @MainActor in
                guard let self else { return }
                let wasAuthorized = self.isAuthorized
                self.authorizationStatus = settings.authorizationStatus
                self.alertStyle = settings.alertStyle
                if settings.authorizationStatus == .notDetermined {
                    center.requestAuthorization(options: [.alert, .sound, .badge]) { [weak self] granted, error in
                        Task { @MainActor in
                            guard let self else { return }
                            if let error {
                                self.lastDeliveryError = Self.sanitizeError(error)
                            }
                            self.refreshSettings()
                            if granted && !wasAuthorized {
                                self.onAuthorizationBecameAvailable?()
                            }
                        }
                    }
                } else if self.isAuthorized && !wasAuthorized {
                    self.onAuthorizationBecameAvailable?()
                }
            }
        }
    }

    func refreshSettings() {
        guard let center else { return }
        center.getNotificationSettings { [weak self] settings in
            Task { @MainActor in
                guard let self else { return }
                let wasAuthorized = self.isAuthorized
                self.authorizationStatus = settings.authorizationStatus
                self.alertStyle = settings.alertStyle
                if self.isAuthorized && !wasAuthorized {
                    self.onAuthorizationBecameAvailable?()
                }
            }
        }
    }

    func openSystemNotificationSettings() {
        // Opens macOS System Settings -> Notifications pane
        let urls = [
            "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(Bundle.main.bundleIdentifier ?? "com.resetradar.app")",
            "x-apple.systempreferences:com.apple.Notifications-Settings.extension",
            "x-apple.systempreferences:com.apple.preference.notifications"
        ]
        for raw in urls {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    private func configureCategories() {
        guard let center else { return }
        let openAction = UNNotificationAction(
            identifier: Self.openSourceActionID,
            title: "Open Source",
            options: [.foreground]
        )
        let category = UNNotificationCategory(
            identifier: Self.categoryID,
            actions: [openAction],
            intentIdentifiers: [],
            options: [.customDismissAction]
        )
        center.setNotificationCategories([category])
    }

    @discardableResult
    func sendNotification(
        state: ResetState,
        snapshot: ResetSnapshot,
        sourceURL: String? = nil,
        isSimulated: Bool = false,
        identifier: String? = nil
    ) async -> NotificationDeliveryResult {
        let (title, body) = content(for: state, snapshot: snapshot, isSimulated: isSimulated)
        let timeSensitive = state == .announced || state == .rollingOut || state == .confirmed || state == .bankedAvailable
        let id = identifier ?? "resetrelay-\(state.rawValue)-\(UUID().uuidString)"
        return await submit(id: id, title: title, body: body, sourceURL: sourceURL, timeSensitive: timeSensitive)
    }

    @discardableResult
    func sendTestNotification() async -> NotificationDeliveryResult {
        await submit(
            id: "resetrelay-test-\(UUID().uuidString)",
            title: "ResetRelay — Test Notification",
            body: "Submitted to macOS. To keep important alerts on screen until dismissed, select Alerts style in System Settings → Notifications.",
            sourceURL: nil,
            timeSensitive: true
        )
    }

    @discardableResult
    func sendAutoRedemptionNotification(outcome: AutoRedemptionOutcome, message: String) async -> NotificationDeliveryResult {
        await submit(
            id: "resetrelay-autoredeem-\(UUID().uuidString)",
            title: "ResetRelay — \(outcome.displayName)",
            body: message,
            sourceURL: "https://chatgpt.com/codex/settings/usage",
            timeSensitive: true
        )
    }

    @discardableResult
    func sendBankedExpiryNotification(candidate: BankedExpiryReminderCandidate) async -> NotificationDeliveryResult {
        await submit(
            id: "resetrelay-\(candidate.dedupKey)",
            title: candidate.title,
            body: candidate.body,
            sourceURL: "https://chatgpt.com/codex/settings/usage",
            timeSensitive: true
        )
    }

    @discardableResult
    func sendPersonalResetNotification(event: PersonalResetEvent) async -> NotificationDeliveryResult {
        await submit(
            id: "resetrelay-personal-\(event.id)",
            title: "ResetRelay — \(event.classification.displayName)",
            body: event.summary,
            sourceURL: nil,
            timeSensitive: true
        )
    }

    private func submit(
        id: String,
        title: String,
        body: String,
        sourceURL: String?,
        timeSensitive: Bool
    ) async -> NotificationDeliveryResult {
        guard let center else {
            let msg = "Notifications unavailable outside a signed .app bundle."
            lastDeliveryError = msg
            lastSubmissionStatus = "Not submitted"
            return NotificationDeliveryResult(submitted: false, errorMessage: msg, authorizationDenied: false)
        }

        let settings = await center.notificationSettings()
        authorizationStatus = settings.authorizationStatus
        alertStyle = settings.alertStyle

        guard isAuthorized else {
            let msg = settings.authorizationStatus == .denied
                ? "Notification permission denied in System Settings."
                : "Notifications are not yet authorized."
            lastDeliveryError = msg
            lastSubmissionStatus = "Blocked (not authorized)"
            return NotificationDeliveryResult(submitted: false, errorMessage: msg, authorizationDenied: true)
        }

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.categoryIdentifier = Self.categoryID
        if timeSensitive {
            content.interruptionLevel = .timeSensitive
        }
        if let sourceURL {
            content.userInfo = ["sourceURL": sourceURL]
        }

        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        let addError: Error? = await withCheckedContinuation { continuation in
            center.add(request) { error in
                continuation.resume(returning: error)
            }
        }

        if let addError {
            let sanitized = Self.sanitizeError(addError)
            lastDeliveryError = sanitized
            lastSubmissionStatus = "Submission failed"
            return NotificationDeliveryResult(submitted: false, errorMessage: sanitized, authorizationDenied: false)
        }

        lastDeliveryError = nil
        lastSubmittedAt = Date()
        lastSubmissionStatus = "Submitted to macOS (visible delivery depends on Focus & Alert Style)."
        return NotificationDeliveryResult(submitted: true, errorMessage: nil, authorizationDenied: false)
    }

    func notificationContent(for state: ResetState, snapshot: ResetSnapshot, isSimulated: Bool = false) -> (title: String, body: String) {
        let prefix = isSimulated ? "[Simulated] " : ""
        switch state {
        case .highLikelihood:
            let pct = snapshot.primaryForecast?.percent24h ?? 80
            let scope = snapshot.primaryForecast?.scope == .globalOrBanked ? "global or banked reset" : "global reset"
            return ("\(prefix)High Reset Likelihood", "Estimated \(scope) likelihood has reached \(pct)% within the next 24 hours.")
        case .officialHint:
            return ("\(prefix)Potential Reset Hint", "Tibo posted a potential Codex reset hint.")
        case .announced:
            if let active = snapshot.activeEvent {
                let timing = active.resolvedTiming()
                if let sub = timing.subtitle() {
                    let head = timing.precision == .exactTime ? "Reset Scheduled" : "Reset Announced"
                    return ("\(prefix)\(head)", "\(sub) — \(active.summary)")
                }
            }
            return ("\(prefix)Reset Announced", "A Codex usage reset has been announced.")
        case .rollingOut:
            return ("\(prefix)Reset Rolling Out", "A Codex reset rollout is in progress.")
        case .confirmed:
            return ("\(prefix)Reset Reported", "A new Codex usage reset has been reported by trackers.")
        case .bankedAvailable:
            return ("\(prefix)Banked Reset", "A new banked Codex reset has been announced or made available.")
        case .idle, .stale:
            return ("\(prefix)ResetRelay", state.headline)
        }
    }

    private func content(for state: ResetState, snapshot: ResetSnapshot, isSimulated: Bool) -> (String, String) {
        let c = notificationContent(for: state, snapshot: snapshot, isSimulated: isSimulated)
        return (c.title, c.body)
    }

    private static func sanitizeError(_ error: Error) -> String {
        let text = error.localizedDescription.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.count > 160 ? String(text.prefix(160)) + "…" : text
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let urlString = response.notification.request.content.userInfo["sourceURL"] as? String
        Task { @MainActor in
            if response.actionIdentifier == Self.openSourceActionID,
               let urlString,
               let url = TextSanitizer.safeExternalURL(urlString) {
                NSWorkspace.shared.open(url)
            } else {
                self.onOpenPopoverRequested?()
            }
        }
        completionHandler()
    }
}
