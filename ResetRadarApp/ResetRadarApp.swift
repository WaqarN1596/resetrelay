import SwiftUI

@main
struct ResetRadarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // Pure menu bar utility; no main window.
        Settings {
            EmptyView()
        }
    }
}
