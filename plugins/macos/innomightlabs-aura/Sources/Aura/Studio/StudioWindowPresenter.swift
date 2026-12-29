import AppKit
import SwiftUI

/// The app's main window: opened at launch, filling the screen.
@MainActor
final class StudioWindowPresenter {
    private var window: NSWindow?
    private lazy var model = StudioModel(takes: recordings.takes) { [recordings] in recordings.open($0) }
    private let recordings: ReviewWindowPresenter
    private let settings: SettingsWindowPresenter

    init(recordings: ReviewWindowPresenter, settings: SettingsWindowPresenter) {
        self.recordings = recordings
        self.settings = settings
    }

    func open() {
        if window == nil {
            let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let window = NSWindow(
                contentRect: screen,
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "Aura Studio"
            window.appearance = NSAppearance(named: .darkAqua)
            window.minSize = NSSize(width: 900, height: 600)
            window.isReleasedWhenClosed = false
            let content = NSHostingView(rootView: StudioView(model: model, openSettings: { [settings] in settings.open() }))
            // The window decides its size, not the SwiftUI content.
            content.sizingOptions = []
            window.contentView = content
            self.window = window
            // The embedded timeline takes the same keys and scrolling as a review window's. Kept for
            // the app's life, like the window.
            _ = ReviewWindowPresenter.installKeyMonitor(window: window) { [model] in model.selected?.shownReview }
            _ = ReviewWindowPresenter.installScrollMonitor(window: window) { [model] in model.selected?.shownReview }
            window.setFrame(screen, display: true)
            window.makeKeyAndOrderFront(nil)
        } else {
            window?.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Ends the agents and browsers before the app quits.
    func shutdown() async {
        if window != nil { await model.shutdown() }
    }
}
