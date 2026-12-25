import AppKit
import SwiftUI

/// Opens the one settings window. AppKit for the reason `ReviewWindowPresenter` is: the menu
/// that asks for it is gone by the time the window is up.
@MainActor
final class SettingsWindowPresenter {
    private var window: NSWindow?

    func open() {
        // A closed window is rebuilt, so each opening shows the agents' current state.
        if window?.isVisible != true {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 700, height: 460),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "Aura Settings"
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = NSHostingView(rootView: SettingsView())
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
