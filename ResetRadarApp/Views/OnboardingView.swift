import AppKit
import SwiftUI
import ResetRadarCore

struct OnboardingView: View {
    @ObservedObject var controller: RadarController
    @ObservedObject private var notifications: NotificationManager
    let onClose: () -> Void

    @State private var step: OnboardingStep
    @State private var cameFromDeploy: Bool = false
    @State private var codexChecked: Bool = false
    @State private var codexFound: Bool = false
    @State private var codexVersion: String?
    @State private var revealOwnerToken: Bool = false
    @State private var copiedTokenFeedback: Bool = false
    @State private var copiedPairFeedback: Bool = false

    init(controller: RadarController, initialStep: OnboardingStep? = nil, onClose: @escaping () -> Void) {
        self.controller = controller
        self._notifications = ObservedObject(wrappedValue: controller.notifications)
        self.onClose = onClose
        let initial = initialStep ?? OnboardingStep.restore(from: controller.preferences.onboardingCurrentStep)
        self._step = State(initialValue: initial)
        self._cameFromDeploy = State(initialValue: initial == .ownerToken || initial == .relayConnectPair)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            ScrollView {
                stepContent
                    .padding(.horizontal, 28)
                    .padding(.vertical, 20)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            footerNav
        }
        .frame(width: 580, height: 520)
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: step) { newStep in
            controller.setOnboardingStep(newStep)
            if newStep == .codex && !codexChecked {
                runCodexDetection()
            } else if newStep == .macNotifications {
                notifications.refreshSettings()
            } else if newStep == .ownerToken && controller.pendingRelayOwnerToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                controller.generatePendingRelayOwnerToken()
            }
        }
        .onAppear {
            if step == .codex && !codexChecked {
                runCodexDetection()
            } else if step == .macNotifications {
                notifications.refreshSettings()
            }
        }
    }

    // MARK: - Header & Progress

    private var headerBar: some View {
        HStack(spacing: 12) {
            if let icon = NSApp.applicationIconImage {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 34, height: 34)
                    .cornerRadius(8)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(step.title)
                    .font(.headline)
                Text("Step \(step.linearIndex) of \(OnboardingStep.allCases.count)")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            ProgressView(value: step.progressFraction)
                .frame(width: 140)
                .accessibilityLabel("Onboarding progress")
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
    }

    // MARK: - Step Content

    @ViewBuilder
    private var stepContent: some View {
        switch step {
        case .welcome:
            welcomeStep
        case .codex:
            codexStep
        case .macNotifications:
            macNotificationsStep
        case .phonePersonal:
            phonePersonalStep
        case .relayChoice:
            relayChoiceStep
        case .ownerToken:
            ownerTokenStep
        case .relayConnectPair:
            relayConnectPairStep
        case .done:
            doneStep
        }
    }

    private var welcomeStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                if let icon = NSApp.applicationIconImage {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 58, height: 58)
                        .cornerRadius(13)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("Welcome to ResetRelay")
                        .font(.title2.weight(.semibold))
                    Text("A lightweight, open-source macOS menu bar utility for Codex resets. No ResetRelay account required.")
                        .font(.callout)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                featureRow(icon: "dot.radiowaves.left.and.right", title: "Public reset monitoring", detail: "Aggregates forecasts, Tibo signals, and reported global resets automatically.")
                featureRow(icon: "bell.badge", title: "Native macOS notifications", detail: "Alerts you when an official announcement, rollout, or reset appears.")
                featureRow(icon: "gauge", title: "Optional personal Codex integration", detail: "Local-only monitoring of your 5-hour/weekly allowance and banked resets.")
                featureRow(icon: "iphone", title: "Optional mobile notifications", detail: "Personal alerts via ntfy or always-on public alerts via your own Cloudflare relay.")
            }
            .padding(14)
            .background(Color.secondary.opacity(0.08))
            .cornerRadius(10)

            Text("Every feature beyond basic public monitoring is optional. You can skip setup now and configure anything later in Settings.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var codexStep: some View {
        let p = controller.personalSnapshot
        return VStack(alignment: .leading, spacing: 14) {
            Text("Monitor your own Codex allowance, verify personal resets, and track expiring banked resets — all strictly local using your existing Codex CLI.")
                .font(.callout)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 8) {
                statusRow("Codex CLI", value: !codexChecked ? "Checking…" : (codexFound ? "Detected" : "Not found"), color: codexFound ? .green : .orange)
                if let version = codexVersion {
                    statusRow("CLI version", value: version, color: .secondary)
                }
                statusRow("Account status", value: controller.preferences.personalIntegrationEnabled ? p.connectionState.displayName : "Not connected", color: p.connectionState == .connected ? .green : .secondary)
                if let err = p.errorMessage, controller.preferences.personalIntegrationEnabled {
                    Text(err)
                        .font(.caption)
                        .foregroundColor(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(12)
            .background(Color.secondary.opacity(0.08))
            .cornerRadius(10)

            HStack(spacing: 10) {
                Button(controller.isRefreshingPersonal ? "Connecting…" : (p.connectionState == .connected ? "Refresh Account" : "Connect Codex")) {
                    controller.preferences.personalIntegrationEnabled = true
                    controller.refreshPersonalAccount(force: true)
                }
                .buttonStyle(.borderedProminent)
                .disabled(controller.isRefreshingPersonal || (!codexFound && controller.preferences.codexExecutablePath.isEmpty))

                Button("Re-check CLI") {
                    runCodexDetection()
                }
            }

            if codexChecked && !codexFound {
                Text("Install the Codex CLI (or set a custom path later in Settings → Codex) to enable personal usage monitoring.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Text("Privacy & safety: Your Codex credentials stay on your Mac — ResetRelay never reads browser cookies or uploads personal usage. Automatic banked-reset redemption stays disabled during onboarding and requires a separate explicit opt-in in Settings.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var macNotificationsStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Enable native macOS notifications so ResetRelay can alert you right when an official reset announcement, rollout, or reported reset arrives.")
                .font(.callout)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 8) {
                statusRow("Permission", value: notifications.authorizationStatusLabel, color: notifications.isAuthorized ? .green : (notifications.authorizationStatus == .denied ? .red : .orange))
                if notifications.isAuthorized {
                    statusRow("Alert style", value: notifications.alertStyleLabel, color: notifications.alertStyle == .alert ? .green : .orange)
                }
                if let status = notifications.lastSubmissionStatus {
                    Text(status)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                if let err = notifications.lastDeliveryError {
                    Text(err)
                        .font(.caption)
                        .foregroundColor(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(12)
            .background(Color.secondary.opacity(0.08))
            .cornerRadius(10)

            HStack(spacing: 10) {
                if !notifications.isAuthorized && notifications.authorizationStatus != .denied {
                    Button("Enable Notifications") {
                        controller.preferences.notificationsEnabled = true
                        notifications.requestAuthorizationIfNeeded()
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button("Send Test") {
                    controller.sendTestNativeNotification()
                }
                Button("System Settings…") {
                    notifications.openSystemNotificationSettings()
                }
            }

            if notifications.authorizationStatus == .denied {
                Text("Notifications are currently blocked in macOS System Settings. Open System Settings → Notifications → ResetRelay to allow them.")
                    .font(.caption)
                    .foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("Tip: Persistent **Alerts** stay on screen until dismissed; temporary **Banners** auto-dismiss after a few seconds.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var phonePersonalStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Get personal Codex alerts (verified resets, banked reset expiry reminders, and optional public alerts) on your iPhone or Android using the free **ntfy** app — no backend required.")
                .font(.callout)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Toggle("Enable personal phone notifications (ntfy)", isOn: binding(\.phoneNotificationsEnabled))

            if controller.preferences.phoneNotificationsEnabled {
                HStack(spacing: 8) {
                    Text("Topic:")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    TextField("Random unlisted topic", text: binding(\.ntfyTopic))
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                    Button("Generate") {
                        controller.generateRandomNtfyTopic()
                    }
                    .controlSize(.small)
                }

                if !controller.preferences.ntfyTopic.isEmpty,
                   let deepLink = ScheduledPhoneReminderEngine.subscriptionDeepLink(
                       serverURL: controller.preferences.ntfyServerURL,
                       topic: controller.preferences.ntfyTopic
                   ),
                   let qr = QRCodeGenerator.image(for: deepLink.absoluteString, dimension: 120) {
                    HStack(alignment: .top, spacing: 14) {
                        Image(nsImage: qr)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 96, height: 96)
                            .background(Color.white)
                            .cornerRadius(8)
                            .accessibilityLabel("ntfy topic QR code")

                        VStack(alignment: .leading, spacing: 6) {
                            Text("1. Install ntfy on iPhone or Android.\n2. Scan this QR code to subscribe.\n3. Tap Send Test to verify delivery.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 8) {
                                Button("Copy Link") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(deepLink.absoluteString, forType: .string)
                                }
                                .controlSize(.small)
                                Button("Send Test") {
                                    controller.sendTestPhoneNotification()
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                }

                if let status = controller.phoneTestStatus {
                    Text(status)
                        .font(.caption)
                        .foregroundColor(status.hasPrefix("Failed") ? .red : .secondary)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Verified personal resets", isOn: binding(\.phoneNotifyPersonalResets)).font(.caption)
                    Toggle("Banked reset expiry reminders (advance-scheduled)", isOn: binding(\.phoneNotifyBankedExpiry)).font(.caption)
                    Toggle("Automatic redemption outcomes", isOn: binding(\.phoneNotifyAutoRedemption)).font(.caption)
                }

                DisclosureGroup("Advanced (custom server & token)") {
                    VStack(alignment: .leading, spacing: 6) {
                        TextField("Server URL (HTTPS)", text: binding(\.ntfyServerURL)).textFieldStyle(.roundedBorder).font(.caption)
                        SecureField("Optional Bearer token (Keychain)", text: $controller.ntfyBearerToken).textFieldStyle(.roundedBorder).font(.caption)
                    }
                    .padding(.top, 4)
                }
                .font(.caption)
            }

            Text("Live personal alerts require your Mac to be awake and online. Pre-scheduled banked-reset expiry reminders can arrive independently even while your Mac is asleep.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var relayChoiceStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Want public reset notifications on your phone **even when your Mac is off or asleep**? Deploy your own private Cloudflare Worker relay and mobile web app.")
                .font(.callout)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 8) {
                featureRow(icon: "cloud", title: "100% user-owned", detail: "Runs inside your own free Cloudflare account — ResetRelay maintainers run no servers.")
                featureRow(icon: "lock.shield", title: "Public alerts only", detail: "Your personal Codex credentials, usage, and banked resets never leave your Mac.")
                featureRow(icon: "dollarsign.circle", title: "Designed for Cloudflare Free", detail: "No custom domain or paid plan required for normal personal usage.")
            }
            .padding(12)
            .background(Color.secondary.opacity(0.08))
            .cornerRadius(10)

            VStack(spacing: 8) {
                Button {
                    cameFromDeploy = true
                    step = .ownerToken
                } label: {
                    Label("Deploy to Cloudflare (New Relay)", systemImage: "cloud.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button {
                    cameFromDeploy = false
                    step = .relayConnectPair
                } label: {
                    Text("Connect an Existing Relay")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large)
            }

            Text("Completely optional — ResetRelay Mac works standalone forever if you skip this.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    private var ownerTokenStep: some View {
        let tokenValue = controller.pendingRelayOwnerToken.isEmpty ? controller.relayOwnerToken : controller.pendingRelayOwnerToken
        return VStack(alignment: .leading, spacing: 13) {
            Text("ResetRelay generated a unique random **Owner Token** locally and stored it in a separate pending macOS Keychain slot. Paste this exact value into `OWNER_TOKEN` during Cloudflare deployment.")
                .font(.callout)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if controller.relayConnected {
                Text("Your existing connected relay's credentials are safe — generating or regenerating a pending token will not replace them until a new relay verifies successfully.")
                    .font(.caption)
                    .foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    if revealOwnerToken {
                        Text(tokenValue)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .lineLimit(2)
                    } else {
                        Text(String(repeating: "•", count: min(32, max(16, tokenValue.count))))
                            .font(.system(.caption, design: .monospaced))
                    }
                    Spacer()
                    Button(revealOwnerToken ? "Hide" : "Reveal") {
                        revealOwnerToken.toggle()
                    }
                    .controlSize(.small)
                }

                HStack(spacing: 8) {
                    Button(copiedTokenFeedback ? "Copied!" : "Copy Token") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(tokenValue, forType: .string)
                        copiedTokenFeedback = true
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button("Regenerate") {
                        controller.generatePendingRelayOwnerToken()
                        copiedTokenFeedback = false
                    }
                    .controlSize(.small)
                }
            }
            .padding(12)
            .background(Color.secondary.opacity(0.08))
            .cornerRadius(10)

            VStack(alignment: .leading, spacing: 6) {
                Text("1. Click **Open Deploy to Cloudflare** below (your browser opens).")
                Text("2. Sign in to Cloudflare Free and authorize cloning `relay/` to your GitHub account.")
                Text("3. When prompted for **`OWNER_TOKEN`**, paste the token you copied above.")
                Text("4. Leave `VAPID_*` fields blank — your relay auto-generates unique keys on first connect.")
                Text("5. Return here (your progress and pending Keychain token are saved!) and click **Continue**.")
            }
            .font(.caption)
            .foregroundColor(.secondary)

            Link(destination: RelayClient.deployToCloudflareURL) {
                Label("Open Deploy to Cloudflare ↗", systemImage: "safari")
            }
            .controlSize(.regular)
        }
    }

    private var relayConnectPairStep: some View {
        let usingPending = !controller.pendingRelayOwnerToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 12) {
            Text("Enter your deployed `workers.dev` HTTPS URL to verify your relay, initialize Web Push keys, and optionally pair your phone.")
                .font(.callout)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 8) {
                TextField("Relay URL (https://your-relay.workers.dev)", text: binding(\.relayURL))
                    .textFieldStyle(.roundedBorder)
                SecureField(usingPending ? "Pending owner token loaded from Keychain" : "Owner token (stored in Keychain)", text: usingPending ? $controller.pendingRelayOwnerToken : $controller.relayOwnerToken)
                    .textFieldStyle(.roundedBorder)

                HStack(spacing: 8) {
                    Button(controller.relayIsWorking ? "Verifying…" : (controller.relayConnected && !usingPending ? "Re-verify Relay" : "Connect Relay")) {
                        controller.connectRelay(usePendingToken: usingPending)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(controller.relayIsWorking)

                    if controller.relayConnected {
                        Button("Pair Phone") {
                            controller.createPhonePairingCode(label: "Phone")
                        }
                        .disabled(controller.relayIsWorking)
                    }
                }

                if let msg = controller.relayStatusMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundColor(controller.relayConnected ? .green : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(12)
            .background(Color.secondary.opacity(0.08))
            .cornerRadius(10)

            if let pairing = controller.relayPairingResult,
               let qr = QRCodeGenerator.image(for: pairing.pairingURL.absoluteString, dimension: 120) {
                HStack(alignment: .top, spacing: 12) {
                    Image(nsImage: qr)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 96, height: 96)
                        .background(Color.white)
                        .cornerRadius(8)
                        .accessibilityLabel("Phone pairing QR code")

                    VStack(alignment: .leading, spacing: 5) {
                        Text("Single-use code (expires in 10 min)")
                            .font(.caption.weight(.semibold))
                        Text("On iPhone: open in Safari, Add to Home Screen, then paste the code inside the installed app so it isn't consumed early.")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(copiedPairFeedback ? "Code Copied!" : "Copy Pairing Code") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(pairing.pairingToken, forType: .string)
                            copiedPairFeedback = true
                        }
                        .controlSize(.small)
                    }
                }
                .padding(10)
                .background(Color.secondary.opacity(0.08))
                .cornerRadius(10)
            }
        }
    }

    private var doneStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("ResetRelay is ready to run quietly in your menu bar.")
                .font(.title3.weight(.semibold))

            VStack(alignment: .leading, spacing: 8) {
                statusRow("Public reset monitoring", value: "Active", color: .green)
                statusRow("Mac notifications", value: notifications.isAuthorized ? "Authorized" : "Off / Not authorized", color: notifications.isAuthorized ? .green : .secondary)
                statusRow("Personal Codex integration", value: controller.preferences.personalIntegrationEnabled ? controller.personalSnapshot.connectionState.displayName : "Off (optional)", color: controller.preferences.personalIntegrationEnabled ? .green : .secondary)
                statusRow("Personal phone alerts (ntfy)", value: controller.preferences.phoneNotificationsEnabled && !controller.preferences.ntfyTopic.isEmpty ? "Configured" : "Off (optional)", color: controller.preferences.phoneNotificationsEnabled ? .green : .secondary)
                statusRow("Self-hosted Cloudflare relay", value: controller.relayConnected ? "Connected" : "Off (optional)", color: controller.relayConnected ? .green : .secondary)
            }
            .padding(12)
            .background(Color.secondary.opacity(0.08))
            .cornerRadius(10)

            Toggle("Launch ResetRelay at login", isOn: binding(\.launchAtLogin))
                .padding(.top, 2)

            Text("You can reopen this guide anytime from **Settings → General → Open Setup Guide…** Click the radar icon in your menu bar to view live status.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Footer Navigation

    private var footerNav: some View {
        HStack(spacing: 10) {
            if step == .welcome {
                Button("Quick Start (Skip Setup)") {
                    controller.skipOnboarding()
                    onClose()
                }
            } else {
                Button("Back") {
                    step = step.previousStep(cameFromDeploy: cameFromDeploy)
                }
            }

            Spacer()

            if step.canSkipStep {
                Button(step == .relayChoice ? "Skip for now" : "Skip") {
                    if step == .relayChoice {
                        step = .done
                    } else {
                        step = step.nextStep(fromDeployPath: false)
                    }
                }
            }

            if step == .done {
                Button("Finish") {
                    controller.completeOnboarding()
                    onClose()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            } else {
                Button(step == .welcome ? "Get Started" : "Continue") {
                    step = step.nextStep(fromDeployPath: cameFromDeploy)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
    }

    // MARK: - Helpers

    private func runCodexDetection() {
        Task { @MainActor in
            let result = await controller.detectCodexCLIStatus()
            codexFound = result.found
            codexVersion = result.version
            codexChecked = true
        }
    }

    private func featureRow(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundColor(.accentColor)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout.weight(.medium))
                Text(detail)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func statusRow(_ label: String, value: String, color: Color) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundColor(.secondary)
            Spacer()
            Text(value)
                .font(.caption.weight(.medium))
                .foregroundColor(color)
        }
    }

    private func binding<T>(_ keyPath: WritableKeyPath<UserPreferences, T>) -> Binding<T> {
        Binding(
            get: { controller.preferences[keyPath: keyPath] },
            set: { controller.preferences[keyPath: keyPath] = $0 }
        )
    }
}
