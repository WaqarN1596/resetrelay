import AppKit
import SwiftUI
import ResetRadarCore

@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private let controller: RadarController
    private var window: NSWindow?

    init(controller: RadarController) {
        self.controller = controller
        super.init()
    }

    func show(at initialStep: OnboardingStep? = nil) {
        if let existing = window {
            if let initialStep {
                existing.contentViewController = NSHostingController(
                    rootView: OnboardingView(
                        controller: controller,
                        initialStep: initialStep,
                        onClose: { [weak self] in self?.close() }
                    )
                )
            }
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let hosting = NSHostingController(
            rootView: OnboardingView(
                controller: controller,
                initialStep: initialStep,
                onClose: { [weak self] in self?.close() }
            )
        )

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 580, height: 520),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = "Welcome to ResetRelay"
        win.contentViewController = hosting
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.setContentSize(NSSize(width: 580, height: 520))
        win.center()

        self.window = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.orderOut(nil)
        window = nil
    }

    func windowWillClose(_ notification: Notification) {
        // Release view hierarchy & keep menu bar utility running.
        window = nil
    }
}
