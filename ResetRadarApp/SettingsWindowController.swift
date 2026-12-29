import AppKit
import SwiftUI
import ResetRadarCore

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let controller: RadarController
    private var window: NSWindow?

    init(controller: RadarController) {
        self.controller = controller
        super.init()
    }

    func show() {
        if let existing = window {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let hosting = NSHostingController(rootView: SettingsView(controller: controller))
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 660, height: 500),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "ResetRelay Settings"
        win.minSize = NSSize(width: 600, height: 420)
        win.contentViewController = hosting
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.setContentSize(NSSize(width: 660, height: 500))
        win.center()

        self.window = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        // Release view hierarchy & keep menu bar utility lightweight.
        window = nil
    }
}
