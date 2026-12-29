import SwiftUI
import ResetRadarCore

struct SettingsView: View {
    @ObservedObject var controller: RadarController
    @ObservedObject private var notifications: NotificationManager

    init(controller: RadarController) {
        self.controller = controller
        self._notifications = ObservedObject(wrappedValue: controller.notifications)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // 1. General
                groupSection("General") {
                    Toggle("Launch at login", isOn: binding(\.launchAtLogin))
                        .font(.caption)

                    Picker("Menu bar display", selection: binding(\.menuBarDisplayMode)) {
                        ForEach(MenuBarDisplayMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .font(.caption)

                    Picker("Subscription plan", selection: binding(\.selectedPlan)) {
                        ForEach(SubscriptionPlan.allCases) { plan in
                            Text(plan.displayName).tag(plan)
                        }
                    }
                    .font(.caption)
                }

                Divider()

                // 2. Monitoring
                groupSection("Monitoring") {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("High-likelihood threshold")
                            Spacer()
                            Text("\(controller.preferences.highLikelihoodThresholdPercent)%")
                                .monospacedDigit()
                                .foregroundColor(.secondary)
                        }
                        .font(.caption)
                        Slider(
                            value: Binding(
                                get: { Double(controller.preferences.highLikelihoodThresholdPercent) },
                                set: { controller.preferences.highLikelihoodThresholdPercent = Int($0.rounded()) }
                            ),
                            in: 50...95,
                            step: 5
                        )
                    }

                    Picker("Idle refresh", selection: binding(\.idlePollIntervalSeconds)) {
                        Text("Every 2 min").tag(TimeInterval(120))
                        Text("Every 3 min").tag(TimeInterval(180))
                        Text("Every 5 min").tag(TimeInterval(300))
                    }
                    .font(.caption)

                    Picker("Confirmed highlight", selection: binding(\.confirmedHighlightMinutes)) {
                        Text("30 minutes").tag(30)
                        Text("2 hours").tag(120)
                        Text("6 hours").tag(360)
                        Text("24 hours").tag(1440)
                    }
                    .font(.caption)
                }

                Divider()

                // 3. Notifications
                groupSection("Notifications") {
                    Toggle("Enable notifications", isOn: binding(\.notificationsEnabled))
                        .font(.caption)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("macOS permission:")
                                .foregroundColor(.secondary)
                            Text(notifications.authorizationStatusLabel)
                                .foregroundColor(notifications.isAuthorized ? .green : .red)
                            Spacer()
                            if notifications.isAuthorized {
                                Text(notifications.alertStyleLabel)
                                    .foregroundColor(notifications.alertStyle == .alert ? .green : .orange)
                            }
                        }
                        .font(.caption2)

                        if notifications.authorizationStatus == .denied {
                            Text("Notifications are blocked in macOS System Settings. Enable them for ResetRelay to receive reset alerts.")
                                .font(.caption2)
                                .foregroundColor(.red)
                                .fixedSize(horizontal: false, vertical: true)
                        } else if notifications.isAuthorized && notifications.alertStyle != .alert {
                            Text("Tip: Switch ResetRelay from Banners to Alerts in System Settings so important resets stay on screen until you dismiss them.")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        if let status = notifications.lastSubmissionStatus {
                            Text(status)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let err = notifications.lastDeliveryError {
                            Text("Last error: \(err)")
                                .font(.caption2)
                                .foregroundColor(.red)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        HStack(spacing: 6) {
                            Button("Send Test") {
                                controller.sendTestNativeNotification()
                            }
                            .controlSize(.small)

                            Button("Notification Settings…") {
                                notifications.openSystemNotificationSettings()
                            }
                            .controlSize(.small)
                        }
                        .padding(.top, 2)
                    }
                    .padding(7)
                    .background(Color.secondary.opacity(0.08))
                    .cornerRadius(6)
                    .onAppear { notifications.refreshSettings() }

                    if controller.preferences.notificationsEnabled {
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
                            .font(.caption)
                            .padding(.leading, 8)
                        }
                    }
                }

                Divider()

                // 4. Personal Codex Integration (Optional, read-only)
                groupSection("Personal Codex Integration") {
                    Toggle("Enable local Codex CLI monitoring", isOn: binding(\.personalIntegrationEnabled))
                        .font(.caption)

                    if controller.preferences.personalIntegrationEnabled {
                        let p = controller.personalSnapshot
                        VStack(alignment: .leading, spacing: 3) {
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
                            if let ver = p.cliVersion {
                                Text("CLI: \(ver)")
                                    .foregroundColor(.secondary)
                            }
                            if let err = p.errorMessage {
                                Text(err)
                                    .foregroundColor(.red)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .font(.caption2)

                        TextField("Custom codex path (optional, blank = auto)", text: binding(\.codexExecutablePath))
                            .textFieldStyle(.roundedBorder)
                            .font(.caption)

                        Toggle("Notify on verified personal resets", isOn: binding(\.personalResetNotificationsEnabled))
                            .font(.caption)

                        Toggle("Banked reset expiration reminders", isOn: binding(\.bankedExpiryRemindersEnabled))
                            .font(.caption)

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
                                    .controlSize(.mini)
                                    .tint(isOn ? .orange : .secondary)
                                }
                            }
                            .padding(.leading, 8)
                        }

                        Divider()
                            .padding(.vertical, 2)

                        Text("Automatic Redemption (Opt-in)")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.orange)

                        Toggle(
                            "Auto-redeem expiring banked resets",
                            isOn: Binding(
                                get: { controller.preferences.autoRedemptionEnabled },
                                set: { controller.authorizeAndEnableAutoRedemption($0) }
                            )
                        )
                        .font(.caption)
                        .disabled(p.connectionState != .connected && !controller.preferences.autoRedemptionEnabled)

                        if controller.preferences.autoRedemptionEnabled {
                            Picker("Redeem before expiry", selection: binding(\.autoRedemptionLeadTimeMinutes)) {
                                ForEach(AutoRedemptionEngine.allowedLeadTimesMinutes, id: \.self) { mins in
                                    Text("\(mins) min before").tag(mins)
                                }
                            }
                            .font(.caption)

                            Toggle("Notify on redemption outcomes", isOn: binding(\.autoRedemptionNotificationsEnabled))
                                .font(.caption)

                            Text("Redeeming a banked reset is irreversible and may replace remaining quota. Requires your Mac to be awake and online; cannot be guaranteed during sleep or outages.")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text("Optional safety net that redeems an expiring banked reset for the currently connected account only.")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        if let lastRecord = controller.redemptionLedger.first {
                            Text("Last outcome: \(lastRecord.status.rawValue.capitalized) — \(lastRecord.outcomeMessage ?? "")")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .lineLimit(2)
                        }

                        HStack(spacing: 8) {
                            Button(controller.isRefreshingPersonal ? "Checking…" : "Reconnect / Refresh") {
                                controller.refreshPersonalAccount(force: true)
                            }
                            .controlSize(.small)
                            .disabled(controller.isRefreshingPersonal)

                            Button("Clear Local Data") {
                                controller.clearPersonalAccountData()
                            }
                            .controlSize(.small)
                        }

                        Text("Account monitoring is read-only via local `codex app-server`. Only explicitly authorized automatic redemption can consume an expiring banked reset credit. Never reads browser cookies, extracts tokens, or sends account data to public providers.")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }

                Divider()

                // 5. Phone Notifications (Guided ntfy setup + QR code)
                groupSection("Phone Notifications") {
                    Toggle("Enable personal phone notifications", isOn: binding(\.phoneNotificationsEnabled))
                        .font(.caption)

                    if controller.preferences.phoneNotificationsEnabled {
                        Text("1. Install the free ntfy app on iPhone or Android.\n2. Generate a private topic and scan the QR code.\n3. Tap Send Test to confirm delivery.")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        HStack(spacing: 8) {
                            TextField("Unlisted topic (keep private)", text: binding(\.ntfyTopic))
                                .textFieldStyle(.roundedBorder)
                                .font(.caption)
                            Button("Generate") {
                                controller.generateRandomNtfyTopic()
                            }
                            .controlSize(.small)
                            .help("Generate a random unlisted topic name (not an authenticated private topic)")
                        }

                        if !controller.preferences.ntfyTopic.isEmpty,
                           let deepLink = ScheduledPhoneReminderEngine.subscriptionDeepLink(
                               serverURL: controller.preferences.ntfyServerURL,
                               topic: controller.preferences.ntfyTopic
                           ),
                           let qr = QRCodeGenerator.image(for: deepLink.absoluteString, dimension: 120) {
                            HStack(alignment: .top, spacing: 10) {
                                Image(nsImage: qr)
                                    .interpolation(.none)
                                    .resizable()
                                    .frame(width: 96, height: 96)
                                    .background(Color.white)
                                    .cornerRadius(6)
                                    .accessibilityLabel("Subscription QR code for ntfy")

                                VStack(alignment: .leading, spacing: 5) {
                                    Button("Copy Link") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(deepLink.absoluteString, forType: .string)
                                    }
                                    .controlSize(.small)

                                    Button("Send Test") {
                                        controller.sendTestPhoneNotification()
                                    }
                                    .controlSize(.small)

                                    Button("Disconnect") {
                                        controller.disconnectPhoneNotifications()
                                    }
                                    .controlSize(.small)
                                    .foregroundColor(.red)
                                }
                            }
                        } else {
                            HStack(spacing: 8) {
                                Button("Send Test") {
                                    controller.sendTestPhoneNotification()
                                }
                                .controlSize(.small)
                                Button("Disconnect") {
                                    controller.disconnectPhoneNotifications()
                                }
                                .controlSize(.small)
                            }
                        }

                        if let status = controller.phoneTestStatus {
                            Text(status)
                                .font(.caption2)
                                .foregroundColor(status.hasPrefix("Failed") ? .red : .secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Text("Alerts sent to phone:")
                            .font(.caption2.weight(.medium))
                            .foregroundColor(.secondary)
                        Toggle("Verified personal resets", isOn: binding(\.phoneNotifyPersonalResets))
                            .font(.caption)
                            .padding(.leading, 8)
                        Toggle("Banked reset expiry reminders (advance-scheduled)", isOn: binding(\.phoneNotifyBankedExpiry))
                            .font(.caption)
                            .padding(.leading, 8)
                        Toggle("Automatic redemption outcomes", isOn: binding(\.phoneNotifyAutoRedemption))
                            .font(.caption)
                            .padding(.leading, 8)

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
                            .font(.caption)
                            .padding(.leading, 8)
                        }

                        DisclosureGroup("Advanced (custom server & token)") {
                            VStack(alignment: .leading, spacing: 6) {
                                TextField("Server URL (HTTPS)", text: binding(\.ntfyServerURL))
                                    .textFieldStyle(.roundedBorder)
                                    .font(.caption)
                                SecureField("Optional Bearer token (Keychain)", text: $controller.ntfyBearerToken)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.caption)
                                Toggle("Allow HTTP for localhost only (dev)", isOn: binding(\.allowInsecureLocalNtfy))
                                    .font(.caption2)
                            }
                            .padding(.top, 4)
                        }
                        .font(.caption2)

                        Text("Privacy: An unlisted topic on ntfy.sh is not equivalent to an authenticated private topic. Bearer tokens are stored in Keychain and never included in QR codes. Live personal alerts require your Mac awake and online; pre-scheduled expiry reminders can arrive while asleep. Always-on public alerts are available via Self-Hosted Relay & Mobile below.")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("Optional personal phone alerts via ntfy. Live alerts need your Mac awake; pre-scheduled expiry reminders can arrive while asleep.")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Divider()

                // 6. Self-Hosted Relay & Mobile (Optional, user-owned Cloudflare Worker)
                groupSection("Self-Hosted Relay & Mobile") {
                    Text("Host your own Cloudflare Worker + Mobile PWA for always-on public alerts even when your Mac is off. No ResetRelay server or account is used.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 8) {
                        Link(destination: RelayClient.deployToCloudflareURL) {
                            Label("Deploy to Cloudflare", systemImage: "cloud.fill")
                        }
                        .controlSize(.small)
                        Link("Guide ↗", destination: URL(string: "https://github.com/WaqarN1596/resetrelay/blob/main/relay/README.md")!)
                            .font(.caption2)
                    }

                    TextField("Relay URL (https://your-relay.workers.dev)", text: binding(\.relayURL))
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)

                    SecureField("Owner token (stored in Keychain)", text: $controller.relayOwnerToken)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)

                    DisclosureGroup("Local dev option") {
                        Toggle("Allow HTTP for localhost only", isOn: binding(\.allowInsecureLocalRelay))
                            .font(.caption2)
                    }
                    .font(.caption2)

                    HStack(spacing: 8) {
                        Button(controller.relayIsWorking ? "Working…" : (controller.relayConnected ? "Re-verify" : "Connect Relay")) {
                            controller.connectRelay()
                        }
                        .controlSize(.small)
                        .disabled(controller.relayIsWorking)

                        if controller.preferences.relayEnabled || !controller.relayOwnerToken.isEmpty {
                            Button("Disconnect") {
                                controller.disconnectRelay()
                            }
                            .controlSize(.small)
                            .foregroundColor(.red)
                        }
                    }

                    if let msg = controller.relayStatusMessage {
                        Text(msg)
                            .font(.caption2)
                            .foregroundColor(controller.relayConnected ? .green : .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if controller.preferences.relayEnabled {
                        Toggle("Use relay cache (direct fallback if stale)", isOn: binding(\.relayUseCachedSnapshots))
                            .font(.caption)
                        Toggle("Relay handles public ntfy alerts", isOn: binding(\.relayHandlesPublicNtfy))
                            .font(.caption)

                        HStack(spacing: 8) {
                            Button("Connect Phone") {
                                controller.createPhonePairingCode(label: "Phone")
                            }
                            .controlSize(.small)
                            .disabled(controller.relayIsWorking)

                            Button("Refresh Devices") {
                                controller.refreshRelayDevices()
                            }
                            .controlSize(.small)
                        }

                        if let pairing = controller.relayPairingResult,
                           let qr = QRCodeGenerator.image(for: pairing.pairingURL.absoluteString, dimension: 120) {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(alignment: .top, spacing: 10) {
                                    Image(nsImage: qr)
                                        .interpolation(.none)
                                        .resizable()
                                        .frame(width: 96, height: 96)
                                        .background(Color.white)
                                        .cornerRadius(6)
                                        .accessibilityLabel("Phone pairing QR code")

                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("Single-use code (10 min)")
                                            .font(.caption2.weight(.semibold))
                                        Text("Never contains your owner token. On iOS, install to Home Screen before redeeming.")
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                        HStack(spacing: 6) {
                                            Button("Copy Code") {
                                                NSPasteboard.general.clearContents()
                                                NSPasteboard.general.setString(pairing.pairingToken, forType: .string)
                                            }
                                            .controlSize(.mini)
                                            Button("Hide") {
                                                controller.clearPairingCode()
                                            }
                                            .controlSize(.mini)
                                        }
                                    }
                                }
                            }
                            .padding(6)
                            .background(Color.secondary.opacity(0.08))
                            .cornerRadius(6)
                        }

                        let activeDevices = controller.relayDevices.filter(\.isActive)
                        if !activeDevices.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Connected devices (\(activeDevices.count))")
                                    .font(.caption2.weight(.medium))
                                    .foregroundColor(.secondary)
                                ForEach(activeDevices) { dev in
                                    HStack {
                                        Text(dev.label)
                                            .font(.caption2)
                                        Spacer()
                                        Button("Revoke") {
                                            controller.revokeRelayDevice(dev.deviceId)
                                        }
                                        .font(.caption2)
                                        .buttonStyle(.link)
                                        .foregroundColor(.red)
                                    }
                                }
                            }
                        }
                    }
                }

                Divider()

                // 7. Advanced / Data Providers
                groupSection("Advanced / Data Providers") {
                    ForEach(ProviderID.allCases) { pid in
                        let status = controller.snapshot.sourceStatuses.first(where: { $0.provider == pid })
                        HStack(spacing: 8) {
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
                                    .font(.caption.weight(.medium))
                                if let status {
                                    Text(statusDetail(status))
                                        .font(.caption2)
                                        .foregroundColor(status.state == .offline ? .red : .secondary)
                                }
                            }
                            Spacer()
                            Circle()
                                .fill(healthColor(status?.state ?? .disabled))
                                .frame(width: 7, height: 7)
                        }
                    }
                    Link("Data attribution: codex-reset.com", destination: URL(string: "https://codex-reset.com/")!)
                        .font(.caption2)
                        .padding(.top, 2)
                }

                #if DEBUG
                Divider()

                groupSection("Simulation (Debug Only)") {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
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
            .padding(12)
        }
        .frame(height: 360)
    }

    private func groupSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(.secondary)
                .textCase(.uppercase)
            content()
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
