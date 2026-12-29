import AppKit
import SwiftUI
import ResetRadarCore

private enum PopoverTab: Hashable {
    case radar
    case history
    case settings
}

struct PopoverView: View {
    @ObservedObject var controller: RadarController
    @State private var tab: PopoverTab = .radar
    @State private var showDetails = false
    @State private var showForecastInfo = false

    private let codexUsageURL = URL(string: "https://chatgpt.com/codex/settings/usage")!
    private let codexResetAttributionURL = URL(string: "https://codex-reset.com/")!

    var body: some View {
        VStack(spacing: 0) {
            if tab != .radar {
                HStack(spacing: 8) {
                    Button {
                        tab = .radar
                    } label: {
                        Label("Back", systemImage: "chevron.left")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Text(tab == .history ? "Reset History" : "Settings")
                        .font(.headline)

                    Spacer()

                    Color.clear.frame(width: 44, height: 1)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                Divider()
            }

            switch tab {
            case .radar:
                radarMainContent
            case .history:
                HistoryView(events: controller.snapshot.events)
                    .onAppear { controller.refreshHistoryOnDemand() }
            case .settings:
                SettingsView(controller: controller)
            }
        }
        .frame(width: 332)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Main Compact Radar View

    private var radarMainContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            #if DEBUG
            if controller.isSimulating {
                HStack(spacing: 6) {
                    Image(systemName: "ladybug.fill")
                        .font(.caption2)
                    Text("Simulation mode")
                        .font(.caption2.weight(.medium))
                    Spacer()
                    Button("Exit") {
                        controller.exitSimulation()
                    }
                    .font(.caption2.weight(.semibold))
                    .buttonStyle(.link)
                }
                .foregroundColor(.orange)
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(Color.orange.opacity(0.12))
                Divider()
            }
            #endif

            VStack(alignment: .leading, spacing: 9) {
                statusHeader

                if controller.snapshot.hasActiveServiceIncident,
                   let incident = controller.snapshot.activeIncidentSummary {
                    warningBanner("Service incident: \(incident)", icon: "bolt.trianglebadge.exclamationmark")
                }

                if let planWarning = controller.snapshot.planExcludedWarning {
                    warningBanner(planWarning, icon: "person.crop.circle.badge.exclamationmark")
                }

                ForEach(controller.snapshot.disagreements, id: \.self) { note in
                    warningBanner(note, icon: "exclamationmark.triangle")
                }

                Divider()
                forecastSection

                if let signal = controller.snapshot.latestSignal, signal.classification.isResetRelevant {
                    Divider()
                    latestSignalSection(signal)
                } else if let active = controller.snapshot.activeEvent,
                          controller.snapshot.state == .announced || controller.snapshot.state == .rollingOut {
                    Divider()
                    activeEventSection(active)
                }

                if let last = controller.snapshot.lastConfirmedReset {
                    Divider()
                    lastResetSection(last)
                }

                if controller.preferences.personalIntegrationEnabled {
                    Divider()
                    personalUsageSection

                    let bankedSummary = BankedResetManager.summarize(snapshot: controller.personalSnapshot)
                    if bankedSummary.shouldDisplaySection {
                        Divider()
                        bankedResetsSection(bankedSummary)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()
            footerBar
        }
    }

    // MARK: - Status Header

    private var statusHeader: some View {
        let state = controller.snapshot.state
        let tint = Color(nsColor: RadarIconRenderer.color(for: state))
        let activeTiming = controller.snapshot.activeEvent?.resolvedTiming()
        let headlineText: String = {
            if let activeTiming, state == .announced || state == .rollingOut {
                return activeTiming.headline(for: state)
            }
            return state.headline
        }()

        return HStack(alignment: .center, spacing: 8) {
            Image(nsImage: RadarIconRenderer.image(for: state, size: 22))
                .frame(width: 22, height: 22)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(headlineText)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(.primary)

                    if controller.snapshot.hasUnseenReset {
                        Text("NEW")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(Color.green)
                            .cornerRadius(3)
                    }
                }

                if let active = controller.snapshot.activeEvent {
                    if state == .announced, let sub = activeTiming?.subtitle() {
                        Text(sub)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    } else if let expiry = active.bankedExpiration, expiry > Date() {
                        Text("Expires \(DateParsing.localDateTimeString(expiry))")
                            .font(.caption2)
                            .foregroundColor(.orange)
                    } else {
                        Text("\(active.evidenceQuality.displayName) · \(DateParsing.relativeString(from: active.eventTimestamp))")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                } else if state == .highLikelihood, let pct = controller.snapshot.primaryForecast?.percent24h {
                    Text("\(pct)% est. within 24h (threshold \(controller.preferences.highLikelihoodThresholdPercent)%)")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }

            Spacer()

            if state == .confirmed || state == .bankedAvailable || controller.snapshot.hasUnseenReset {
                Button("Got it") {
                    controller.acknowledgeCurrentHighlight()
                }
                .controlSize(.mini)
                .tint(tint)
            }
        }
    }

    private func warningBanner(_ text: String, icon: String) -> some View {
        HStack(alignment: .top, spacing: 5) {
            Image(systemName: icon)
                .font(.caption2)
                .foregroundColor(.orange)
            Text(text)
                .font(.caption2)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.09))
        .cornerRadius(5)
    }

    // MARK: - Forecast Section

    private var forecastSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Reset Forecast")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(.secondary)
                .textCase(.uppercase)

            if let primary = controller.snapshot.primaryForecast, let pct24 = primary.percent24h {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("\(pct24)%")
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text("within 24h")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    if let pct48 = primary.percent48h {
                        Text("\(pct48)% · 48h")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .monospacedDigit()
                    }
                }

                ProgressView(value: Double(pct24), total: 100)
                    .tint(pct24 >= controller.preferences.highLikelihoodThresholdPercent ? .orange : .accentColor)

                HStack(spacing: 6) {
                    if let conf = primary.confidence {
                        Text("\(conf.capitalized) confidence")
                    } else {
                        Text(primary.scope.displayName)
                    }
                    Spacer()
                    if let sec = controller.snapshot.secondaryForecasts.first, let sec24 = sec.percent24h {
                        Text("TiboSay · \(sec24)%")
                            .monospacedDigit()
                            .help("TiboSay independent 24h estimate: \(sec24)%")
                    }
                    Button {
                        showForecastInfo.toggle()
                    } label: {
                        Image(systemName: "info.circle")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Forecast details and attribution")
                    .help("Forecast details, scope, historical peak, and sources")
                    .popover(isPresented: $showForecastInfo, arrowEdge: .bottom) {
                        forecastInfoPopover(primary)
                    }
                }
                .font(.caption2)
                .foregroundColor(.secondary)
            } else {
                Text("Forecast unavailable")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
    }

    private func forecastInfoPopover(_ primary: ResetForecast) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Forecast Details")
                .font(.caption.weight(.semibold))

            VStack(alignment: .leading, spacing: 3) {
                Text("Scope: \(primary.scope == .globalOrBanked ? "Global or new banked reset" : "Global only (fallback)")")
                if let g = controller.snapshot.globalOnlyForecast,
                   let g24 = g.percent24h,
                   primary.scope == .globalOrBanked {
                    let g48 = g.percent48h.map { " / \($0)% (48h)" } ?? ""
                    let gConf = g.confidence.map { " · \($0)" } ?? ""
                    Text("Global-only model: \(g24)% (24h)\(g48)\(gConf)")
                }
                if let window = primary.timeWindowLabel {
                    Text("Historical peak: \(window)")
                }
                if let sec = controller.snapshot.secondaryForecasts.first, let sec24 = sec.percent24h {
                    let sec6 = sec.percent6h.map { " / \($0)% (6h)" } ?? ""
                    Text("TiboSay estimate: \(sec24)% (24h)\(sec6)")
                }
            }
            .font(.caption2)
            .foregroundColor(.secondary)

            Text("Model estimates are not guaranteed schedules or demonstrated accuracy rates. Historical peak reflects past reset timing.")
                .font(.caption2)
                .foregroundColor(.secondary.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)

            Divider()

            HStack(spacing: 10) {
                Link("Data: codex-reset.com", destination: codexResetAttributionURL)
                Link("tibosay.com", destination: URL(string: "https://tibosay.com/")!)
            }
            .font(.caption2)
        }
        .padding(10)
        .frame(width: 260)
    }

    // MARK: - Latest Tibo Signal

    private func latestSignalSection(_ signal: ResetSignal) -> some View {
        let badge = SignalDisplayState.resolve(
            signal: signal,
            lastConfirmedReset: controller.snapshot.lastConfirmedReset
        )
        let badgeColor = signalToneColor(badge.tone)

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                HStack(spacing: 5) {
                    Text("Latest Tibo Signal")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.secondary)
                        .textCase(.uppercase)
                    if controller.snapshot.hasUnseenReset {
                        Circle()
                            .fill(badgeColor)
                            .frame(width: 5.5, height: 5.5)
                            .accessibilityLabel("New unseen signal")
                    }
                }
                Spacer()
                Text(badge.label)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(badge.tone == .neutral ? .secondary : badgeColor)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(badgeColor.opacity(badge.tone == .neutral ? 0.14 : 0.16))
                    .cornerRadius(4.5)
            }

            Text(signal.text)
                .font(.system(size: 13))
                .lineSpacing(2.5)
                .foregroundColor(.primary)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                Text("\(signal.author) · \(DateParsing.signalRelativeString(from: signal.timestamp))")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Spacer()
                if let urlStr = signal.sourceURL, let url = TextSanitizer.safeExternalURL(urlStr) {
                    Link(destination: url) {
                        HStack(spacing: 2.5) {
                            Text("View post")
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 8.5, weight: .semibold))
                        }
                        .font(.caption2.weight(.medium))
                    }
                }
            }
        }
    }

    private func signalToneColor(_ tone: SignalTone) -> Color {
        switch tone {
        case .purple: return .purple
        case .blue: return .blue
        case .amber: return Color(nsColor: .systemOrange.blended(withFraction: 0.45, of: .systemYellow) ?? .systemYellow)
        case .green: return .green
        case .orange: return .orange
        case .neutral: return .secondary
        }
    }

    private func activeEventSection(_ event: ResetEvent) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Active Event")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(.secondary)
                    .textCase(.uppercase)
                Spacer()
                Text(event.classification.displayName)
                    .font(.system(size: 9.5, weight: .medium))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Color.accentColor.opacity(0.15))
                    .cornerRadius(4)
            }

            Text(event.summary)
                .font(.caption)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Text(DateParsing.localDateTimeString(event.eventTimestamp))
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Spacer()
                if let urlStr = event.sourceURL, let url = TextSanitizer.safeExternalURL(urlStr) {
                    Link("Source", destination: url)
                        .font(.caption2)
                }
            }
        }
    }

    // MARK: - Last Reported Reset

    private func lastResetSection(_ event: ResetEvent) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("Last Reported Reset")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(.secondary)
                    .textCase(.uppercase)
                Spacer()
                if let urlStr = event.sourceURL, let url = TextSanitizer.safeExternalURL(urlStr) {
                    Link(destination: url) {
                        HStack(spacing: 2.5) {
                            Text("Source")
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 8.5, weight: .semibold))
                        }
                        .font(.caption2.weight(.medium))
                    }
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(DateParsing.relativeString(from: event.eventTimestamp))
                    .font(.system(size: 15, weight: .semibold))
                Text("· \(event.resetType.displayName)")
                    .font(.caption2)
                    .foregroundColor(event.resetType == .banked ? .orange : .secondary)
                Spacer()
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        showDetails.toggle()
                    }
                } label: {
                    Image(systemName: showDetails ? "chevron.up" : "info.circle")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .help("Show corroboration & methodology notes")
                .accessibilityLabel("Show reset details and source information")
            }

            Text(DateParsing.localResetTimestampString(event.eventTimestamp))
                .font(.caption2)
                .foregroundColor(.secondary)

            if showDetails {
                VStack(alignment: .leading, spacing: 2) {
                    if let globalOnly = controller.snapshot.globalOnlyForecast,
                       let g24 = globalOnly.percent24h,
                       controller.snapshot.primaryForecast?.scope == .globalOrBanked {
                        let g48 = globalOnly.percent48h.map { " / \($0)% (48h)" } ?? ""
                        let conf = globalOnly.confidence.map { " · \($0)" } ?? ""
                        Text("Global-only model: \(g24)% (24h)\(g48)\(conf)")
                    }
                    if event.corroboratingProviders.count > 1 {
                        Text("Reported by \(event.corroboratingProviders.map(\.displayName).joined(separator: ", "))")
                    }
                    Text("Plans: \(event.applicablePlans.isEmpty ? "Unspecified" : event.applicablePlans.joined(separator: ", "))")
                    Text("Public tracker report — personal account quota is not verified.")
                }
                .font(.caption2)
                .foregroundColor(.secondary)
                .padding(.top, 3)
            }
        }
    }

    // MARK: - Optional Personal Codex Usage Section

    private var personalUsageSection: some View {
        let p = controller.personalSnapshot
        let collapsed = controller.preferences.personalUsageCollapsed

        return VStack(alignment: .leading, spacing: 5) {
            Button {
                controller.preferences.personalUsageCollapsed.toggle()
            } label: {
                HStack(spacing: 5) {
                    Text("Your Codex Usage")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.secondary)
                        .textCase(.uppercase)

                    Circle()
                        .fill(p.connectionState == .connected ? Color.green : (p.connectionState == .connecting ? Color.orange : Color.secondary))
                        .frame(width: 5.5, height: 5.5)

                    Spacer()

                    if p.connectionState == .connected, let plan = p.planType {
                        Text(plan.capitalized)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }

                    Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundColor(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Toggle Your Codex Usage section")

            if !collapsed {
                if p.connectionState == .connected {
                    if p.windows.isEmpty {
                        Text("No rate-limit windows reported.")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(p.windows) { w in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(w.label)
                                        .font(.caption2.weight(.medium))
                                    Spacer()
                                    Text("\(w.remainingPercent)% left")
                                        .font(.caption2)
                                        .monospacedDigit()
                                        .foregroundColor(w.remainingPercent <= 15 ? .red : (w.remainingPercent <= 30 ? .orange : .secondary))
                                    if let resetsAt = w.resetsAt, resetsAt > Date() {
                                        Text("· \(DateParsing.relativeString(from: resetsAt))")
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                    }
                                }
                                ProgressView(value: Double(w.remainingPercent), total: 100)
                                    .tint(w.remainingPercent <= 15 ? .red : (w.remainingPercent <= 30 ? .orange : .accentColor))
                            }
                        }
                    }

                    if let latestPersonal = controller.personalResetEvents.first {
                        Text("Last check: \(latestPersonal.classification.displayName)")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                } else {
                    Text(p.errorMessage ?? p.connectionState.displayName)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: - Conditional Banked Resets Section

    private func bankedResetsSection(_ summary: BankedResetSummary) -> some View {
        let expanded = controller.preferences.bankedResetsExpanded

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Button {
                    controller.preferences.bankedResetsExpanded.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Text("Banked Resets")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(.orange)
                            .textCase(.uppercase)

                        if let count = summary.availableCount {
                            Text("\(count)")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundColor(.orange)
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1)
                                .background(Color.orange.opacity(0.16))
                                .cornerRadius(3.5)
                        }

                        if summary.credits.count > 1 {
                            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundColor(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Toggle Banked Resets details")

                Spacer()

                Link(destination: codexUsageURL) {
                    HStack(spacing: 2) {
                        Text("Manage")
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 8, weight: .semibold))
                    }
                    .font(.caption2.weight(.medium))
                }
                .help("Open Codex usage dashboard")
            }

            if let urgent = summary.mostUrgentAvailable {
                HStack(alignment: .firstTextBaseline) {
                    if let exp = urgent.credit.expiresAt {
                        Text("Expires \(DateParsing.relativeString(from: exp))")
                            .font(.caption.weight(.medium))
                            .foregroundColor(.orange)
                        Spacer()
                        Text(DateParsing.localResetTimestampString(exp))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    } else {
                        Text(urgent.credit.title ?? "Available banked reset")
                            .font(.caption.weight(.medium))
                        Spacer()
                        Text("No expiration")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
            }

            if let pacing = summary.pacingPlan {
                Text(pacing.summaryNote)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if expanded && summary.credits.count > 1 {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(summary.credits.dropFirst()) { item in
                        HStack {
                            Text(item.credit.title ?? item.credit.resetType)
                                .font(.caption2)
                            Spacer()
                            Text(item.lifecycleState.displayName)
                                .font(.caption2)
                                .foregroundColor(item.lifecycleState == .available ? .orange : .secondary)
                            if let exp = item.credit.expiresAt {
                                Text("· \(DateParsing.localResetTimestampString(exp))")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }
                .padding(.top, 2)
            }

            if controller.preferences.autoRedemptionEnabled, let urgent = summary.mostUrgentAvailable, let exp = urgent.credit.expiresAt {
                let isCanceled = controller.preferences.canceledRedemptionCreditIDs.contains(urgent.credit.id)
                let triggerAt = AutoRedemptionEngine.scheduledRedemptionTime(
                    expiresAt: exp,
                    leadTimeMinutes: controller.preferences.autoRedemptionLeadTimeMinutes
                )
                HStack(spacing: 6) {
                    if isCanceled {
                        Text("Auto-redeem canceled for this credit")
                            .foregroundColor(.secondary)
                    } else if triggerAt > Date() {
                        Text("Auto-redeem: \(DateParsing.localResetTimestampString(triggerAt))")
                            .foregroundColor(.orange)
                    } else {
                        Text("Auto-redeem window active")
                            .foregroundColor(.orange)
                    }
                    Spacer()
                    if !isCanceled {
                        Button("Cancel") {
                            controller.cancelAutoRedemption(for: urgent.credit.id)
                        }
                        .font(.system(size: 9.5, weight: .medium))
                        .buttonStyle(.link)
                    }
                }
                .font(.system(size: 9.5))
            } else if controller.preferences.bankedExpiryRemindersEnabled {
                Text("Expiry reminders active")
                    .font(.system(size: 9.5))
                    .foregroundColor(.secondary.opacity(0.85))
            }

            if let lastRecord = controller.redemptionLedger.first {
                Text("Last auto-redeem: \(lastRecord.status.rawValue.capitalized)")
                    .font(.system(size: 9.5))
                    .foregroundColor(.secondary)
            }
        }
    }

    // MARK: - Compact Footer

    private var footerBar: some View {
        HStack(spacing: 8) {
            healthDot
            VStack(alignment: .leading, spacing: 0) {
                Text(lastSyncText)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .help(serviceTooltip)
                Link("Data: codex-reset.com", destination: codexResetAttributionURL)
                    .font(.system(size: 9))
                    .foregroundColor(.secondary.opacity(0.8))
                    .help("Required source attribution — open codex-reset.com")
                    .accessibilityLabel("Data from codex-reset.com")
            }

            Spacer()

            Link(destination: codexUsageURL) {
                Image(systemName: "gauge")
                    .font(.caption)
            }
            .help("Open Codex usage dashboard")
            .accessibilityLabel("Open Codex usage dashboard")

            Button {
                controller.manualRefresh()
            } label: {
                if controller.isRefreshing {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 12, height: 12)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption)
                }
            }
            .buttonStyle(.plain)
            .help("Refresh now")
            .accessibilityLabel("Refresh now")
            .disabled(controller.isRefreshing)

            Button {
                tab = .history
            } label: {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.caption)
            }
            .buttonStyle(.plain)
            .help("Reset history")
            .accessibilityLabel("Open reset history")

            Button {
                tab = .settings
            } label: {
                Image(systemName: "gearshape")
                    .font(.caption)
            }
            .buttonStyle(.plain)
            .help("Settings")
            .accessibilityLabel("Open settings")

            Button {
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "power")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
            .help("Quit ResetRelay")
            .accessibilityLabel("Quit ResetRelay")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var healthDot: some View {
        let enabled = controller.snapshot.sourceStatuses.filter { $0.state != .disabled }
        let healthyCount = enabled.filter { $0.state == .healthy }.count
        let color: Color = healthyCount == 0 ? .red : (healthyCount < enabled.count ? .orange : .green)
        return Circle()
            .fill(color)
            .frame(width: 6, height: 6)
            .help("\(healthyCount)/\(enabled.count) providers healthy")
            .accessibilityLabel("\(healthyCount) of \(enabled.count) providers healthy")
    }

    private var lastSyncText: String {
        let healthy = controller.snapshot.sourceStatuses.compactMap(\.lastSuccessAt).max()
        guard let last = healthy else { return "Syncing…" }
        return "Updated \(DateParsing.relativeString(from: last))"
    }

    private var serviceTooltip: String {
        let svc = controller.snapshot.serviceStatusDescription ?? "Operational"
        return "OpenAI Codex status: \(svc)"
    }
}
