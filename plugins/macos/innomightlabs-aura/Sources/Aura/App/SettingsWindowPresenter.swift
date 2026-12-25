import AppKit
import SwiftUI

/// Opens the one settings window. AppKit for the reason `ReviewWindowPresenter` is: the menu
/// that asks for it is gone by the time the window is up.
@MainActor
final class SettingsWindowPresenter: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private lazy var voice = VoiceStudioViewModel(engine: .voiceStudio())

    func open() {
        // A closed window is rebuilt, so each opening shows the agents' current state.
        if window?.isVisible != true {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 760, height: 640),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "Aura Settings"
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = NSHostingView(rootView: SettingsView(voice: voice))
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            self.window = window
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Closing a window does not make its views disappear, so the microphone is let go here.
    func windowWillClose(_ notification: Notification) {
        voice.leave()
    }
}
