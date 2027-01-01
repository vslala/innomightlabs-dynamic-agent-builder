import AppKit
import SwiftUI

struct BrowserSurface: NSViewRepresentable {
    @ObservedObject var screen: BrowserScreen

    func makeNSView(context: Context) -> BrowserSurfaceView { BrowserSurfaceView() }

    func updateNSView(_ view: BrowserSurfaceView, context: Context) {
        view.send = { [weak screen] in screen?.send($0) }
        view.picture = screen.picture
        if let ask = screen.ask {
            // Menus and panels run their own event loop, which a view update must not be inside.
            Task { @MainActor in
                guard screen.ask == ask else { return }
                screen.asked()
                view.put(ask)
            }
        }
    }
}

/// Draws the page's picture and turns what the person does on it into browser input.
final class BrowserSurfaceView: NSView {
    var send: (BrowserInput) -> Void = { _ in }
    var picture: NSImage? { didSet { needsDisplay = true } }
    private var movedAt: TimeInterval = 0

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let picture else { return }
        picture.draw(in: Self.fit(picture.size, in: bounds), from: .zero, operation: .sourceOver, fraction: 1,
                     respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
    }

    /// As large as fits, keeping its shape, in the middle.
    static func fit(_ size: CGSize, in bounds: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return .zero }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(x: bounds.midX - fitted.width / 2, y: bounds.midY - fitted.height / 2,
                      width: fitted.width, height: fitted.height)
    }

    /// Where the event is on the page, as fractions of it, kept on the page for a drag that left it.
    private func position(of event: NSEvent) -> CGPoint? {
        guard let picture else { return nil }
        let frame = Self.fit(picture.size, in: bounds)
        guard frame.width > 0, frame.height > 0 else { return nil }
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: min(max((point.x - frame.minX) / frame.width, 0), 1),
                       y: min(max((point.y - frame.minY) / frame.height, 0), 1))
    }

    private func pointer(_ kind: BrowserInput.Kind, _ event: NSEvent, right: Bool = false) {
        guard let point = position(of: event) else { return }
        send(.pointer(kind, at: point, right: right, clicks: kind == .move ? 1 : event.clickCount))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        pointer(.down, event)
    }
    override func mouseUp(with event: NSEvent) { pointer(.up, event) }
    override func rightMouseDown(with event: NSEvent) { pointer(.down, event, right: true) }
    override func rightMouseUp(with event: NSEvent) { pointer(.up, event, right: true) }
    override func mouseDragged(with event: NSEvent) { moved(event) }
    override func mouseMoved(with event: NSEvent) { moved(event) }

    /// Often enough for hovering and dragging, without queueing every point.
    private func moved(_ event: NSEvent) {
        guard event.timestamp - movedAt > 0.03 else { return }
        movedAt = event.timestamp
        pointer(.move, event)
    }

    override func scrollWheel(with event: NSEvent) {
        guard let point = position(of: event) else { return }
        // A mouse wheel counts lines, a trackpad points.
        let step: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 40
        send(.wheel(at: point, by: CGSize(width: -event.scrollingDeltaX * step, height: -event.scrollingDeltaY * step)))
    }

    override func keyDown(with event: NSEvent) {
        guard let input = Self.input(
            keyCode: event.keyCode, characters: event.charactersIgnoringModifiers, typed: event.characters,
            modifiers: event.modifierFlags
        ) else { return super.keyDown(with: event) }
        send(input)
    }

    /// Shows here what the browser would have opened a window of its own for.
    func put(_ ask: BrowserAsk) {
        switch ask {
        case .choose(let options, let selected, let point):
            let menu = NSMenu()
            menu.autoenablesItems = false
            for (index, title) in options.enumerated() {
                let item = NSMenuItem(title: title, action: #selector(chose), keyEquivalent: "")
                item.target = self
                item.tag = index
                item.state = index == selected ? .on : .off
                menu.addItem(item)
            }
            let frame = Self.fit(picture?.size ?? bounds.size, in: bounds)
            menu.popUp(positioning: nil, at: CGPoint(x: frame.minX + point.x * frame.width,
                                                     y: frame.minY + point.y * frame.height), in: self)
        case .files(let multiple):
            let panel = NSOpenPanel()
            panel.allowsMultipleSelection = multiple
            panel.message = "Choose what to give this page."
            if panel.runModal() == .OK { send(.files(panel.urls)) }
        }
    }

    @objc private func chose(_ item: NSMenuItem) { send(.choose(item.tag)) }

    // The Edit menu takes these before they arrive as keys.
    @objc func paste(_ sender: Any?) {
        if let text = NSPasteboard.general.string(forType: .string) { send(.paste(text)) }
    }
    override func selectAll(_ sender: Any?) { send(.key("Meta+a")) }
    @objc func undo(_ sender: Any?) { send(.key("Meta+z")) }
    @objc func redo(_ sender: Any?) { send(.key("Meta+Shift+z")) }

    private static let namedKeys: [UInt16: String] = [
        36: "Enter", 76: "Enter", 48: "Tab", 53: "Escape", 51: "Backspace", 117: "Delete",
        123: "ArrowLeft", 124: "ArrowRight", 125: "ArrowDown", 126: "ArrowUp",
        115: "Home", 119: "End", 116: "PageUp", 121: "PageDown",
    ]

    /// Nil for keys that are Aura's or the system's, such as ⌘W and ⌘Q.
    static func input(
        keyCode: UInt16, characters: String?, typed: String?, modifiers: NSEvent.ModifierFlags
    ) -> BrowserInput? {
        let held = [(NSEvent.ModifierFlags.control, "Control"), (.option, "Alt"), (.shift, "Shift"), (.command, "Meta")]
            .filter { modifiers.contains($0.0) }.map(\.1)
        if let name = namedKeys[keyCode] { return .key((held + [name]).joined(separator: "+")) }
        if modifiers.contains(.command) {
            guard let letter = characters?.lowercased(), ["a", "z"].contains(letter) else { return nil }
            return .key((held + [letter]).joined(separator: "+"))
        }
        // Control chords and function keys are not text. What Option makes, such as @ or €, is.
        guard !modifiers.contains(.control), let typed, !typed.isEmpty,
              !typed.unicodeScalars.contains(where: { $0.value < 32 || (0xF700...0xF8FF).contains($0.value) })
        else { return nil }
        return .type(typed)
    }
}
