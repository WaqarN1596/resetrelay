import AppKit
import SwiftUI
import ResetRadarCore

enum SettingsCategory: String, CaseIterable, Identifiable {
    case general = "General"
    case notifications = "Notifications"
    case codex = "Codex"
    case relay = "Relay & Mobile"
    case sources = "Sources"
    case about = "About"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .general: return "gearshape"
        case .notifications: return "bell.badge"
        case .codex: return "gauge"
        case .relay: return "cloud"
        case .sources: return "dot.radiowaves.left.and.right"
        case .about: return "info.circle"
        }
    }
}

struct SettingsView: View {
    @ObservedObject var controller: RadarController
    @ObservedObject private var notifications: NotificationManager
    @State private var selectedCategory: SettingsCategory
    @State private var copiedTokenFeedback = false
    @State private var revealPendingToken = false

    init(controller: RadarController, initialCategory: SettingsCategory = .general) {
        self.controller = controller
        self._notifications = ObservedObject(wrappedValue: controller.notifications)
        self._selectedCategory = State(initialValue: initialCategory)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 176)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(selectedCategory.rawValue)
                        .font(.title3.weight(.semibold))

                    switch selectedCategory {
                    case .general:
                        generalSection
                    case .notifications:
                        notificationsSection
                    case .codex:
                        codexSection
                    case .relay:
                        relaySection
                    case .sources:
                        sourcesSection
                    case .about:
                        aboutSection
                    }
                }
                .padding(22)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: 600, minHeight: 420)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Sidebar Navigation

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(SettingsCategory.allCases) { category in
                let active = selectedCategory == category
                Button {
                    selectedCategory = category
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: category.symbolName)
                            .frame(width: 16)
                            .foregroundColor(active ? .accentColor : .secondary)
                        Text(category.rawValue)
                            .font(.system(size: 12.5, weight: active ? .semibold : .regular))
                            .foregroundColor(active ? .primary : .secondary)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6.5)
                    .background(active ? Color.accentColor.opacity(0.14) : Color.clear)
                    .cornerRadius(6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(category.rawValue) settings")
                .accessibilityAddTraits(active ? [.isSelected] : [])
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 16)
    }

    // MARK: - 1. General

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            groupCard("Startup & Menu Bar") {
                Toggle("Launch ResetRelay at login", isOn: binding(\.launchAtLogin))

                Picker("Menu bar display", selection: binding(\.menuBarDisplayMode)) {
                    ForEach(MenuBarDisplayMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                Picker("Subscription plan", selection: Binding(
                    get: { controller.preferences.selectedPlan },
                    set: { newPlan in
                        controller.preferences.selectedPlan = newPlan
                        controller.preferences.subscriptionPlanManuallySet = true
                    }
                )) {
                    ForEach(SubscriptionPlan.allCases) { plan in
                        Text(plan.displayName).tag(plan)
                    }
                }

                if controller.personalSnapshot.connectionState == .connected,
                   let inferred = SubscriptionPlan.infer(fromAccountPlanType: controller.personalSnapshot.planType) {
                    HStack(spacing: 8) {
                        Text(controller.preferences.subscriptionPlanManuallySet
                             ? "Manual override active (Codex reported \(inferred.displayName))."
                             : "Auto-selected from connected Codex account (\(inferred.displayName)).")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        if controller.preferences.subscriptionPlanManuallySet {
                            Button("Use Detected") {
                                controller.preferences.subscriptionPlanManuallySet = false
                                controller.preferences.selectedPlan = inferred
                            }
                            .font(.caption2)
                            .buttonStyle(.link)
                        }
                    }
                }
            }

            groupCard("Monitoring") {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("High-likelihood threshold")
                        Spacer()
                        Text("\(controller.preferences.highLikelihoodThresholdPercent)%")
                            .monospacedDigit()
                            .foregroundColor(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(controller.preferences.highLikelihoodThresholdPercent) },
                            set: { controller.preferences.highLikelihoodThresholdPercent = Int($0.rounded()) }
                        ),
                        in: 50...95,
                        step: 5
                    )
                }

                Picker("Idle refresh interval", selection: binding(\.idlePollIntervalSeconds)) {
                    Text("Every 2 minutes").tag(TimeInterval(120))
                    Text("Every 3 minutes").tag(TimeInterval(180))
                    Text("Every 5 minutes").tag(TimeInterval(300))
                }

                Picker("Confirmed highlight duration", selection: binding(\.confirmedHighlightMinutes)) {
                    Text("30 minutes").tag(30)
                    Text("2 hours").tag(120)
                    Text("6 hours").tag(360)
                    Text("24 hours").tag(1440)
                }
            }

            groupCard("Setup Guide") {
                HStack(spacing: 12) {
                    Text("Re-run guided onboarding anytime. Your existing configured integrations and history will be preserved.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Open Setup Guide…") {
                        controller.requestOpenOnboarding()
                    }
                }
            }
        }
    }

    // MARK: - 2. Notifications (Mac + Personal ntfy)

    private var notificationsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            groupCard("macOS Notifications") {
                Toggle("Enable native macOS notifications", isOn: binding(\.notificationsEnabled))

                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("Permission:")
                            .foregroundColor(.secondary)
                        Text(notifications.authorizationStatusLabel)
                            .foregroundColor(notifications.isAuthorized ? .green : .red)
                        Spacer()
                        if notifications.isAuthorized {
                            Text(notifications.alertStyleLabel)
                                .foregroundColor(notifications.alertStyle == .alert ? .green : .orange)
                        }
                    }
                    .font(.caption)

                    if notifications.authorizationStatus == .denied {
                        Text("Notifications are blocked in macOS System Settings. Enable them for ResetRelay to receive reset alerts.")
                            .font(.caption)
                            .foregroundColor(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if notifications.isAuthorized && notifications.alertStyle != .alert {
                        Text("Tip: Switch ResetRelay from Banners to Alerts in System Settings so important resets stay on screen until you dismiss them.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if let status = notifications.lastSubmissionStatus {
                        Text(status)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let err = notifications.lastDeliveryError {
                        Text("Last error: \(err)")
                            .font(.caption)
                            .foregroundColor(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: 8) {
                        Button("Send Test") {
                            controller.sendTestNativeNotification()
                        }
                        Button("System Settings…") {
                            notifications.openSystemNotificationSettings()
                        }
                    }
                    .padding(.top, 2)
                }
                .onAppear { notifications.refreshSettings() }

                if controller.preferences.notificationsEnabled {
                    Divider()
                    ForEach(NotificationCategory.allCases) { cat in
                        Toggle(cat.displayName, isOn: Binding(
                            get: { controller.preferences.enabledNotificationCategories.contains(cat) },
                            set: { enabled in
                                if enabled {
                                    controller.preferences.enabledNotificationCategories.insert(cat)
                                } else {
                                    controller.preferences.enabledNotificationCategories.remove(cat)
                                }
                            }
                        ))
                        .font(.callout)
                    }
                }
            }

            groupCard("Personal Phone Alerts (ntfy)") {
                Toggle("Enable personal phone notifications", isOn: binding(\.phoneNotificationsEnabled))

                if controller.preferences.phoneNotificationsEnabled {
                    Text("Install the free ntfy app on iPhone or Android, generate an unlisted topic, scan the QR code, and tap Send Test.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 8) {
                        TextField("Unlisted topic (keep private)", text: binding(\.ntfyTopic))
                            .textFieldStyle(.roundedBorder)
                        Button("Generate") {
                            controller.generateRandomNtfyTopic()
                        }
                        .help("Generate a random unlisted topic name (not an authenticated private topic)")
                    }

                    if !controller.preferences.ntfyTopic.isEmpty,
                       let deepLink = ScheduledPhoneReminderEngine.subscriptionDeepLink(
                           serverURL: controller.preferences.ntfyServerURL,
                           topic: controller.preferences.ntfyTopic
                       ),
                       let qr = QRCodeGenerator.image(for: deepLink.absoluteString, dimension: 120) {
                        HStack(alignment: .top, spacing: 12) {
                            Image(nsImage: qr)
                                .interpolation(.none)
                                .resizable()
                                .frame(width: 96, height: 96)
                                .background(Color.white)
                                .cornerRadius(6)
                                .accessibilityLabel("Subscription QR code for ntfy")

                            VStack(alignment: .leading, spacing: 6) {
                                Button("Copy Link") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(deepLink.absoluteString, forType: .string)
                                }
                                Button("Send Test") {
                                    controller.sendTestPhoneNotification()
                                }
                                Button("Disconnect") {
                                    controller.disconnectPhoneNotifications()
                                }
                                .foregroundColor(.red)
                            }
                        }
                    } else {
                        HStack(spacing: 8) {
                            Button("Send Test") {
                                controller.sendTestPhoneNotification()
                            }
                            Button("Disconnect") {
                                controller.disconnectPhoneNotifications()
                            }
                        }
                    }

                    if let status = controller.phoneTestStatus {
                        Text(status)
                            .font(.caption)
                            .foregroundColor(status.hasPrefix("Failed") ? .red : .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Divider()
                    Text("Alerts sent to phone")
                        .font(.caption.weight(.medium))
                        .foregroundColor(.secondary)
                    Toggle("Verified personal resets", isOn: binding(\.phoneNotifyPersonalResets))
                    Toggle("Banked reset expiry reminders (advance-scheduled)", isOn: binding(\.phoneNotifyBankedExpiry))
                    Toggle("Automatic redemption outcomes", isOn: binding(\.phoneNotifyAutoRedemption))

                    ForEach(NotificationCategory.allCases) { cat in
                        Toggle(cat.displayName, isOn: Binding(
                            get: { controller.preferences.phoneNotificationCategories.contains(cat) },
                            set: { enabled in
                                if enabled {
                                    controller.preferences.phoneNotificationCategories.insert(cat)
                                } else {
                                    controller.preferences.phoneNotificationCategories.remove(cat)
                                }
                            }
                        ))
                    }

                    DisclosureGroup("Advanced (custom server & token)") {
                        VStack(alignment: .leading, spacing: 8) {
                            TextField("Server URL (HTTPS)", text: binding(\.ntfyServerURL))
                                .textFieldStyle(.roundedBorder)
                            SecureField("Optional Bearer token (Keychain)", text: $controller.ntfyBearerToken)
                                .textFieldStyle(.roundedBorder)
                            Toggle("Allow HTTP for localhost only (dev)", isOn: binding(\.allowInsecureLocalNtfy))
                        }
                        .padding(.top, 6)
                    }
                    .font(.caption)

                    Text("Privacy: An unlisted topic on ntfy.sh is not equivalent to an authenticated private topic. Bearer tokens stay in Keychain and are never in QR codes. Live alerts need your Mac awake; pre-scheduled reminders can arrive while asleep.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Live alerts need your Mac awake; pre-scheduled expiry reminders can arrive while asleep. For always-on public alerts, see Relay & Mobile.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: - 3. Codex

    private var codexSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            groupCard("Local Codex CLI Integration") {
                Toggle("Enable local Codex CLI monitoring", isOn: binding(\.personalIntegrationEnabled))

                if controller.preferences.personalIntegrationEnabled {
                    let p = controller.personalSnapshot
                    HStack {
                        Text("Status:")
                            .foregroundColor(.secondary)
                        Text(p.connectionState.displayName)
                            .foregroundColor(p.connectionState == .connected ? .green : .orange)
                        Spacer()
                        if let plan = p.planType {
                            Text(plan.capitalized)
                                .foregroundColor(.secondary)
                        }
                    }
                    .font(.caption)

                    if let ver = p.cliVersion {
                        Text("CLI: \(ver)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    if let err = p.errorMessage {
                        Text(err)
                            .font(.caption)
                            .foregroundColor(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    TextField("Custom codex path (optional, blank = auto)", text: binding(\.codexExecutablePath))
                        .textFieldStyle(.roundedBorder)

                    Toggle("Notify on verified personal resets", isOn: binding(\.personalResetNotificationsEnabled))
                    Toggle("Banked reset expiration reminders", isOn: binding(\.bankedExpiryRemindersEnabled))

                    if controller.preferences.bankedExpiryRemindersEnabled {
                        HStack(spacing: 8) {
                            ForEach(ExpiryReminderInterval.allCases) { interval in
                                let isOn = controller.preferences.enabledExpiryReminderIntervals.contains(interval.rawValue)
                                Button(interval.shortLabel) {
                                    if isOn {
                                        controller.preferences.enabledExpiryReminderIntervals.remove(interval.rawValue)
                                    } else {
                                        controller.preferences.enabledExpiryReminderIntervals.insert(interval.rawValue)
                                    }
                                }
                                .controlSize(.small)
                                .tint(isOn ? .orange : .secondary)
                            }
                        }
                    }

                    HStack(spacing: 10) {
                        Button(controller.isRefreshingPersonal ? "Checking…" : "Reconnect / Refresh") {
                            controller.refreshPersonalAccount(force: true)
                        }
                        .disabled(controller.isRefreshingPersonal)

                        Button("Clear Local Data") {
                            controller.clearPersonalAccountData()
                        }
                    }

                    Text("Account monitoring is read-only via local `codex app-server`. Never reads browser cookies, extracts tokens, or sends account data to public providers or relays.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Optional local-only monitoring for your 5-hour/weekly quota, verified personal resets, and banked reset expiration reminders.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if controller.preferences.personalIntegrationEnabled {
                let p = controller.personalSnapshot
                groupCard("Automatic Redemption (Opt-in)") {
                    Toggle(
                        "Auto-redeem expiring banked resets",
                        isOn: Binding(
                            get: { controller.preferences.autoRedemptionEnabled },
                            set: { controller.authorizeAndEnableAutoRedemption($0) }
                        )
                    )
                    .disabled(controller.isIsolatedTestProfile || (p.connectionState != .connected && !controller.preferences.autoRedemptionEnabled))

                    if controller.isIsolatedTestProfile {
                        Text("Disabled in isolated test profile so real banked reset credits cannot be consumed.")
                            .font(.caption)
                            .foregroundColor(.orange)
                    }

                    if controller.preferences.autoRedemptionEnabled {
                        Picker("Redeem before expiry", selection: binding(\.autoRedemptionLeadTimeMinutes)) {
                            ForEach(AutoRedemptionEngine.allowedLeadTimesMinutes, id: \.self) { mins in
                                Text("\(mins) min before").tag(mins)
                            }
                        }
                        Toggle("Notify on redemption outcomes", isOn: binding(\.autoRedemptionNotificationsEnabled))
                        Text("Redeeming a banked reset is irreversible and may replace remaining quota. Requires your Mac to be awake and online; cannot be guaranteed during sleep or outages.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("Optional safety net that redeems an expiring banked reset for the currently connected account only. Separate explicit authorization is required.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if let lastRecord = controller.redemptionLedger.first {
                        Text("Last outcome: \(lastRecord.status.rawValue.capitalized) — \(lastRecord.outcomeMessage ?? "")")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(2)
                    }
                }
            }
        }
    }

    // MARK: - 4. Relay & Mobile

    private var relaySection: some View {
        VStack(alignment: .leading, spacing: 14) {
            groupCard("Self-Hosted Cloudflare Relay") {
                Text("Host your own Cloudflare Worker + Mobile PWA for always-on public alerts even when your Mac is off. No ResetRelay server or account is used.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    Button {
                        controller.requestOpenOnboarding(at: .relayChoice)
                    } label: {
                        Label("Guided Relay Setup…", systemImage: "wand.and.stars")
                    }
                    .buttonStyle(.borderedProminent)
                    Link(destination: RelayClient.deployToCloudflareURL) {
                        Label("Deploy to Cloudflare ↗", systemImage: "cloud.fill")
                    }
                    Link("Guide ↗", destination: URL(string: "https://github.com/WaqarN1596/resetrelay/blob/main/relay/README.md")!)
                        .font(.caption)
                }

                TextField("Relay URL (https://your-relay.workers.dev)", text: binding(\.relayURL))
                    .textFieldStyle(.roundedBorder)

                SecureField("Active owner token (stored in Keychain)", text: $controller.relayOwnerToken)
                    .textFieldStyle(.roundedBorder)

                HStack(spacing: 8) {
                    Button(controller.relayIsWorking ? "Working…" : (controller.relayConnected ? "Re-verify" : "Connect Relay")) {
                        controller.connectRelay(usePendingToken: false)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(controller.relayIsWorking)

                    Button("Generate Pending Token") {
                        controller.generatePendingRelayOwnerToken()
                        copiedTokenFeedback = false
                    }
                    .help("Creates a new token in a separate pending Keychain slot without replacing your connected relay's token.")

                    if controller.preferences.relayEnabled || !controller.relayOwnerToken.isEmpty {
                        Button("Disconnect") {
                            controller.disconnectRelay()
                        }
                        .foregroundColor(.red)
                    }
                }

                if !controller.pendingRelayOwnerToken.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Pending setup token (does not replace active relay until verified)")
                            .font(.caption.weight(.medium))
                            .foregroundColor(.orange)
                        HStack(spacing: 8) {
                            Text(revealPendingToken ? controller.pendingRelayOwnerToken : String(repeating: "•", count: 20))
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                                .lineLimit(1)
                            Spacer()
                            Button(revealPendingToken ? "Hide" : "Reveal") {
                                revealPendingToken.toggle()
                            }
                            .controlSize(.small)
                            Button(copiedTokenFeedback ? "Copied!" : "Copy") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(controller.pendingRelayOwnerToken, forType: .string)
                                copiedTokenFeedback = true
                            }
                            .controlSize(.small)
                            Button("Connect with Pending") {
                                controller.connectRelay(usePendingToken: true)
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(8)
                    .background(Color.orange.opacity(0.08))
                    .cornerRadius(6)
                }

                DisclosureGroup("Local dev option") {
                    Toggle("Allow HTTP for localhost only", isOn: binding(\.allowInsecureLocalRelay))
                        .padding(.top, 4)
                }
                .font(.caption)

                if let msg = controller.relayStatusMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundColor(controller.relayConnected ? .green : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if controller.preferences.relayEnabled {
                groupCard("Caching & Mobile Pairing") {
                    Toggle("Use relay cache (direct fallback if stale)", isOn: binding(\.relayUseCachedSnapshots))
                    Toggle("Relay handles public ntfy alerts", isOn: binding(\.relayHandlesPublicNtfy))

                    HStack(spacing: 8) {
                        Button("Connect Phone") {
                            controller.createPhonePairingCode(label: "Phone")
                        }
                        .disabled(controller.relayIsWorking)

                        Button("Refresh Devices") {
                            controller.refreshRelayDevices()
                        }
                    }

                    if let pairing = controller.relayPairingResult,
                       let qr = QRCodeGenerator.image(for: pairing.pairingURL.absoluteString, dimension: 120) {
                        HStack(alignment: .top, spacing: 12) {
                            Image(nsImage: qr)
                                .interpolation(.none)
                                .resizable()
                                .frame(width: 96, height: 96)
                                .background(Color.white)
                                .cornerRadius(6)
                                .accessibilityLabel("Phone pairing QR code")

                            VStack(alignment: .leading, spacing: 5) {
                                Text("Single-use code (10 min)")
                                    .font(.caption.weight(.semibold))
                                Text("Never contains your owner token. On iOS, install to Home Screen before redeeming.")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                HStack(spacing: 8) {
                                    Button("Copy Code") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(pairing.pairingToken, forType: .string)
                                    }
                                    .controlSize(.small)
                                    Button("Hide") {
                                        controller.clearPairingCode()
                                    }
                                    .controlSize(.small)
                                }
                            }
                        }
                    }

                    let activeDevices = controller.relayDevices.filter(\.isActive)
                    if !activeDevices.isEmpty {
                        Divider()
                        Text("Connected devices (\(activeDevices.count))")
                            .font(.caption.weight(.medium))
                            .foregroundColor(.secondary)
                        ForEach(activeDevices) { dev in
                            HStack {
                                Text(dev.label)
                                    .font(.caption)
                                Spacer()
                                Button("Revoke") {
                                    controller.revokeRelayDevice(dev.deviceId)
                                }
                                .font(.caption)
                                .buttonStyle(.link)
                                .foregroundColor(.red)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - 5. Sources

    private var sourcesSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            groupCard("Public Data Providers") {
                ForEach(ProviderID.allCases) { pid in
                    let status = controller.snapshot.sourceStatuses.first(where: { $0.provider == pid })
                    HStack(spacing: 10) {
                        Toggle("", isOn: Binding(
                            get: { controller.preferences.isProviderEnabled(pid) },
                            set: { enabled in
                                if enabled {
                                    controller.preferences.enabledProviders.insert(pid)
                                } else {
                                    controller.preferences.enabledProviders.remove(pid)
                                }
                            }
                        ))
                        .labelsHidden()

                        VStack(alignment: .leading, spacing: 1) {
                            Text(pid.displayName)
                                .font(.callout.weight(.medium))
                            if let status {
                                Text(statusDetail(status))
                                    .font(.caption)
                                    .foregroundColor(status.state == .offline ? .red : .secondary)
                            }
                        }
                        Spacer()
                        Circle()
                            .fill(healthColor(status?.state ?? .disabled))
                            .frame(width: 8, height: 8)
                    }
                }
                Link("Data attribution: codex-reset.com ↗", destination: URL(string: "https://codex-reset.com/")!)
                    .font(.caption)
                    .padding(.top, 2)
            }

            #if DEBUG
            groupCard("Simulation (Debug Only)") {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                    ForEach(ResetState.allCases, id: \.self) { state in
                        Button(state.rawValue) {
                            controller.simulate(state, notify: true)
                        }
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                    }
                }
                if controller.isSimulating {
                    Button("Exit Simulation") {
                        controller.exitSimulation()
                    }
                    .controlSize(.small)
                    .tint(.orange)
                }
            }
            #endif
        }
    }

    // MARK: - 6. About

    private var aboutSection: some View {
        let appVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.7.0"
        let buildNumber = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "7002"
        return VStack(alignment: .leading, spacing: 14) {
            groupCard("ResetRelay") {
                HStack(spacing: 14) {
                    if let icon = NSApp.applicationIconImage {
                        Image(nsImage: icon)
                            .resizable()
                            .frame(width: 52, height: 52)
                            .cornerRadius(11)
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("ResetRelay")
                            .font(.title3.weight(.semibold))
                        Text("Version \(appVersion) (Build \(buildNumber)) · MIT License")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Text("Lightweight, native macOS menu bar utility for Codex resets.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }

            groupCard("Project & Notices") {
                Text("Independent open-source community project. Not affiliated with, endorsed by, or sponsored by OpenAI.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Text("Local-first: ResetRelay operates no developer-hosted servers or analytics. Optional ntfy and self-hosted Cloudflare relay integrations are opt-in.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 14) {
                    Link("GitHub Repository ↗", destination: URL(string: "https://github.com/WaqarN1596/resetrelay")!)
                    Link("Data: codex-reset.com ↗", destination: URL(string: "https://codex-reset.com/")!)
                    Link("Privacy ↗", destination: URL(string: "https://github.com/WaqarN1596/resetrelay/blob/main/PRIVACY.md")!)
                    Link("Security ↗", destination: URL(string: "https://github.com/WaqarN1596/resetrelay/blob/main/SECURITY.md")!)
                }
                .font(.caption)
            }
        }
    }

    // MARK: - Helpers

    private func groupCard<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.secondary)
                .textCase(.uppercase)
            VStack(alignment: .leading, spacing: 8) {
                content()
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.07))
            .cornerRadius(8)
        }
    }

    private func binding<T>(_ keyPath: WritableKeyPath<UserPreferences, T>) -> Binding<T> {
        Binding(
            get: { controller.preferences[keyPath: keyPath] },
            set: { controller.preferences[keyPath: keyPath] = $0 }
        )
    }

    private func healthColor(_ state: ProviderHealthState) -> Color {
        switch state {
        case .healthy: return .green
        case .degraded: return .orange
        case .offline: return .red
        case .disabled: return .secondary.opacity(0.4)
        }
    }

    private func statusDetail(_ status: SourceStatus) -> String {
        if status.state == .disabled { return "Disabled" }
        if !status.schemaValid { return "Invalid schema" }
        if status.providerReportedStale { return "Provider reported stale" }
        if let err = status.lastError { return err }
        if let last = status.lastSuccessAt {
            let code = status.lastHTTPStatus.map { "HTTP \($0)" } ?? "OK"
            return "\(code) · \(DateParsing.relativeString(from: last))"
        }
        return "Pending first check"
    }
}
