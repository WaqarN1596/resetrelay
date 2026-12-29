import AppKit
import SwiftUI
import ResetRadarCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private let controller = RadarController()
    private var onboardingWindowController: OnboardingWindowController?
    private var settingsWindowController: SettingsWindowController?
    private var wakeObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory) // Menu bar utility, no Dock icon

        // Status bar item
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = RadarIconRenderer.image(for: controller.snapshot.state)
            button.imagePosition = .imageLeading
            button.action = #selector(togglePopover(_:))
            button.target = self
            button.setAccessibilityLabel(controller.snapshot.state.accessibilityLabel)
        }

        // Popover hosting SwiftUI view
        let contentView = PopoverView(controller: controller)
        popover = NSPopover()
        popover.contentSize = NSSize(width: 332, height: 340)
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = NSHostingController(rootView: contentView)

        controller.onStateUpdated = { [weak self] snapshot in
            self?.updateStatusItem(for: snapshot)
        }
        controller.notifications.onOpenPopoverRequested = { [weak self] in
            self?.showPopover()
        }
        controller.onOpenOnboardingRequested = { [weak self] step in
            guard let self else { return }
            self.popover.performClose(nil)
            if self.onboardingWindowController == nil {
                self.onboardingWindowController = OnboardingWindowController(controller: self.controller)
            }
            self.onboardingWindowController?.show(at: step)
        }
        controller.onOpenSettingsRequested = { [weak self] in
            guard let self else { return }
            self.popover.performClose(nil)
            if self.settingsWindowController == nil {
                self.settingsWindowController = SettingsWindowController(controller: self.controller)
            }
            self.settingsWindowController?.show()
        }

        // Wake observer: trigger eligible refresh immediately after Mac wakes from sleep
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.controller.handleSystemWake()
            }
        }

        controller.start()

        // Show native onboarding window automatically only for brand-new installs.
        if controller.shouldAutoShowOnboarding {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.controller.requestOpenOnboarding()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.stop()
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
    }

    private func updateStatusItem(for snapshot: ResetSnapshot) {
        guard let button = statusItem.button else { return }
        button.image = RadarIconRenderer.image(for: snapshot.state)
        button.setAccessibilityLabel(snapshot.state.accessibilityLabel)
        button.toolTip = tooltipText(for: snapshot)

        let label = menuBarLabel(for: snapshot, mode: controller.preferences.menuBarDisplayMode)
        if let label, !label.isEmpty {
            button.title = " \(label)"
            button.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        } else {
            button.title = ""
        }
    }

    private func menuBarLabel(for snapshot: ResetSnapshot, mode: MenuBarDisplayMode) -> String? {
        switch mode {
        case .iconOnly:
            return snapshot.hasUnseenReset ? "•" : nil
        case .probability:
            guard let pct = snapshot.primaryForecast?.percent24h else { return nil }
            return "\(pct)%"
        case .timeSinceLastReset:
            guard let last = snapshot.lastConfirmedReset else { return nil }
            return DateParsing.compactDuration(Date().timeIntervalSince(last.eventTimestamp))
        case .automatic:
            if snapshot.hasUnseenReset { return "New" }
            switch snapshot.state {
            case .confirmed: return "Reset"
            case .rollingOut: return "Rolling out"
            case .announced:
                if let active = snapshot.activeEvent {
                    return active.resolvedTiming().menuBarLabel()
                }
                return "Soon"
            case .bankedAvailable: return "Bank"
            case .highLikelihood:
                return snapshot.primaryForecast?.percent24h.map { "\($0)%" }
            case .idle, .officialHint, .stale:
                return nil
            }
        }
    }

    private func tooltipText(for snapshot: ResetSnapshot) -> String {
        let headline: String
        if let active = snapshot.activeEvent, snapshot.state == .announced || snapshot.state == .rollingOut {
            headline = active.resolvedTiming().headline(for: snapshot.state)
        } else {
            headline = snapshot.state.headline
        }
        var lines: [String] = ["ResetRelay — \(headline)"]
        if let active = snapshot.activeEvent, snapshot.state == .announced,
           let sub = active.resolvedTiming().subtitle() {
            lines.append(sub)
        }
        if let pct = snapshot.primaryForecast?.percent24h {
            let scope = snapshot.primaryForecast?.scope.displayName ?? "Global"
            lines.append("24h forecast: \(pct)% (\(scope), codex-reset.com)")
        }
        if let last = snapshot.lastConfirmedReset {
            lines.append("Last reset: \(DateParsing.relativeString(from: last.eventTimestamp))")
        }
        if snapshot.hasUnseenReset {
            lines.append("Unseen reset reported — click to view")
        }
        return lines.joined(separator: "\n")
    }

    @objc private func togglePopover(_ sender: Any?) {
        if popover.isShown {
            popover.performClose(sender)
        } else {
            showPopover()
        }
    }

    private func showPopover() {
        guard let button = statusItem.button else { return }
        controller.notifications.refreshSettings()
        updateStatusItem(for: controller.snapshot)
        NSApp.activate(ignoringOtherApps: true)
        if !popover.isShown {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }
}
