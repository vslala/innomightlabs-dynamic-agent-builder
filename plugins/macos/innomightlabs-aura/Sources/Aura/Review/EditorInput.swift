import AppKit

/// The window-wide keys and scrolling of the editor, which SwiftUI cannot take well.
@MainActor
enum EditorInput {
    /// One local key monitor for the whole window, consulting `ReviewKeyCommand`.
    ///
    /// Preferred over `.keyboardShortcut` on buttons, which this window cannot host well: it
    /// has no `commands` scene to put a menu in, a shortcut on a conditionally-shown button
    /// does not exist while that button is hidden, and a window-wide unmodified shortcut is
    /// resolved ahead of the field editor — so the agent panel's text field could not reliably
    /// receive a space.
    ///
    /// Scoped to one window, and it asks the first responder whether a text field is editing
    /// before treating a bare keystroke as a command.
    static func installKeyMonitor(window: NSWindow, viewModel: @escaping @MainActor () -> ReviewViewModel?) -> Any? {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // A page the person is using inside Aura gets every key, Escape and Undo included.
            guard event.window === window, !(window.firstResponder is BrowserSurfaceView) else { return event }

            let focus: ReviewKeyCommand.Focus = isEditingText(in: window) ? .textInput : .timeline
            var modifiers: ReviewKeyCommand.Modifiers = []
            if event.modifierFlags.contains(.command) { modifiers.insert(.command) }
            if event.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
            if event.modifierFlags.contains(.option) { modifiers.insert(.option) }
            if event.modifierFlags.contains(.control) { modifiers.insert(.control) }

            guard let command = ReviewKeyCommand.resolve(
                characters: (event.charactersIgnoringModifiers ?? "").lowercased(),
                keyCode: event.keyCode,
                modifiers: modifiers,
                focus: focus
            ) else { return event }

            // Unhandled commands fall through, so a keystroke is never silently eaten.
            return MainActor.assumeIsolated { viewModel()?.perform(command) ?? false } ? nil : event
        }
    }

    /// Routes two-finger horizontal scrolling over the timeline to panning.
    ///
    /// A monitor rather than an `NSView` in the hierarchy: a view can only receive
    /// `scrollWheel` if it is hit-testable, and a hit-testable overlay across the lanes would
    /// swallow the clicks and drags the timeline depends on. This is the same approach the
    /// keyboard already takes, for the same reason.
    static func installScrollMonitor(window: NSWindow, viewModel: @escaping @MainActor () -> ReviewViewModel?) -> Any? {
        NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            guard event.window === window else { return event }

            // Horizontal only. A vertical scroll over the timeline is not ours — and
            // requiring the horizontal component to dominate stops a slightly-off vertical
            // gesture from nudging the view sideways.
            let horizontal = event.scrollingDeltaX
            guard abs(horizontal) > abs(event.scrollingDeltaY) else { return event }

            // Precise deltas are already in points; a legacy mouse wheel reports lines, which
            // need scaling to feel like the same gesture.
            let points = event.hasPreciseScrollingDeltas ? horizontal : horizontal * 16

            // The decision crosses the isolation boundary as a Bool: `NSEvent` is not
            // `Sendable`, so it cannot be returned out of `assumeIsolated`.
            let handled = MainActor.assumeIsolated {
                guard let viewModel = viewModel(), viewModel.isPointerOverTimeline else { return false }
                return viewModel.panViewport(byScrollPoints: points)
            }

            // Unhandled scrolls fall through, so a gesture is never silently eaten.
            return handled ? nil : event
        }
    }

    private static func isEditingText(in window: NSWindow) -> Bool {
        guard let responder = window.firstResponder else { return false }
        if let textView = responder as? NSTextView { return textView.isEditable }
        return responder is NSTextField
    }
}
