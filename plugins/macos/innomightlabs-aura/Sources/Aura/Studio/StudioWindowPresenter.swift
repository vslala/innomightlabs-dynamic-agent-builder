import AppKit
import SwiftUI

/// The app's main window: opened at launch, filling the screen.
@MainActor
final class StudioWindowPresenter {
    private var window: NSWindow?
    private(set) lazy var model = StudioModel(takes: takes, recorder: recorder)
    private let takes: TakeLibrary
    private let recorder: RecordingController
    private let settings: SettingsWindowPresenter

    init(takes: TakeLibrary, recorder: RecordingController, settings: SettingsWindowPresenter) {
        self.takes = takes
        self.recorder = recorder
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
            window.minSize = NSSize(width: 1100, height: 720)
            window.isReleasedWhenClosed = false
            let content = NSHostingView(rootView: StudioView(model: model, openSettings: { [settings] in settings.open($0) }))
            // The window decides its size, not the SwiftUI content.
            content.sizingOptions = []
            window.contentView = content
            self.window = window
            // The editor's keys and scrolling. Kept for the app's life, like the window.
            _ = EditorInput.installKeyMonitor(window: window) { [model] in model.selected?.review }
            _ = EditorInput.installScrollMonitor(window: window) { [model] in model.selected?.review }
            model.onRecordingStarted = { [weak window] in window?.miniaturize(nil) }
            window.setFrame(screen, display: true)
        }
        window?.deminiaturize(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Shows a recording in the window, as its project.
    func open(recording folder: SessionFolder) {
        open()
        model.open(recording: folder)
    }

    /// The person finished recording something.
    func recorded(_ folder: SessionFolder) {
        open()
        model.recorded(folder)
    }

    /// Ends the agents and browsers before the app quits.
    func shutdown() async {
        if window != nil { await model.shutdown() }
    }
}
