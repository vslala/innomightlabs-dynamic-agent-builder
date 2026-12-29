import AppKit

/// Owns the windows, which outlive every view, and opens the studio when the app starts.
@MainActor
final class AuraAppDelegate: NSObject, NSApplicationDelegate {
    let reviewWindows = ReviewWindowPresenter()
    let settingsWindow = SettingsWindowPresenter()
    private(set) lazy var studio = StudioWindowPresenter(recordings: reviewWindows, settings: settingsWindow)

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A test run hosts the app; it must not open windows or start agents.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        studio.open()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        studio.open()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            await studio.shutdown()
            reviewWindows.takes.flush()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
