import AppKit
import Foundation
import UserNotifications
import ResetRadarCore

@MainActor
final class NotificationManager: NSObject, UNUserNotificationCenterDelegate {
    static let openSourceActionID = "OPEN_SOURCE_URL"
    static let categoryID = "RESET_RADAR_EVENT"

    var onOpenPopoverRequested: (() -> Void)?

    private var isAuthorized = false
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

    func requestAuthorizationIfNeeded() {
        guard let center else { return }
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, _ in
            Task { @MainActor in
                self?.isAuthorized = granted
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
            options: []
        )
        center.setNotificationCategories([category])
    }

    func sendNotification(
        state: ResetState,
        snapshot: ResetSnapshot,
        sourceURL: String? = nil,
        isSimulated: Bool = false
    ) {
        guard let center else { return }
        let (title, body) = content(for: state, snapshot: snapshot, isSimulated: isSimulated)

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.categoryIdentifier = Self.categoryID
        if let sourceURL {
            content.userInfo = ["sourceURL": sourceURL]
        }

        let id = "reset-radar-\(state.rawValue)-\(UUID().uuidString)"
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        center.add(request, withCompletionHandler: nil)
    }

    func sendAutoRedemptionNotification(outcome: AutoRedemptionOutcome, message: String) {
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = "ResetRelay — \(outcome.displayName)"
        content.body = message
        content.sound = .default
        content.categoryIdentifier = Self.categoryID
        content.userInfo = ["sourceURL": "https://chatgpt.com/codex/settings/usage"]

        let request = UNNotificationRequest(
            identifier: "resetrelay-autoredeem-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        center.add(request, withCompletionHandler: nil)
    }

    func sendBankedExpiryNotification(candidate: BankedExpiryReminderCandidate) {
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = candidate.title
        content.body = candidate.body
        content.sound = .default
        content.categoryIdentifier = Self.categoryID
        content.userInfo = ["sourceURL": "https://chatgpt.com/codex/settings/usage"]

        let request = UNNotificationRequest(
            identifier: "resetrelay-\(candidate.dedupKey)",
            content: content,
            trigger: nil
        )
        center.add(request, withCompletionHandler: nil)
    }

    func sendPersonalResetNotification(event: PersonalResetEvent) {
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = "ResetRelay — \(event.classification.displayName)"
        content.body = event.summary
        content.sound = .default
        content.categoryIdentifier = Self.categoryID

        let request = UNNotificationRequest(
            identifier: "resetrelay-personal-\(event.id)",
            content: content,
            trigger: nil
        )
        center.add(request, withCompletionHandler: nil)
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
            return ("\(prefix)Reset Announced", "A Codex usage reset has been announced.")
        case .rollingOut:
            return ("\(prefix)Reset Rolling Out", "A Codex reset is currently rolling out.")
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

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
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
