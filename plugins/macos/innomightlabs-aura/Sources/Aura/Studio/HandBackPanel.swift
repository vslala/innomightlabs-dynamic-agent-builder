import AppKit
import SwiftUI

/// A small window that stays above the browser while the person has it, so handing it back is
/// one click from wherever they are.
@MainActor
final class HandBackPanel {
    private var panel: NSPanel?

    /// Shows the panel while the person has a window of their own, hides it for anything else, and
    /// calls their attention to whatever is waiting inside Aura.
    func follow(_ request: PersonRequest?) {
        guard case .takeOver(let handOver) = request, handOver.screen == nil else {
            panel?.close()
            panel = nil
            if request != nil { NSApp.requestUserAttention(.informationalRequest) }
            return
        }
        panel?.close()
        let view = NSHostingView(rootView: HandBackView(reason: handOver.reason, handBack: handOver.resume))
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: view.fittingSize),
            styleMask: [.titled, .nonactivatingPanel, .utilityWindow], backing: .buffered, defer: false)
        panel.title = "Aura is waiting for you"
        panel.contentView = view
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: screen.maxX - view.fittingSize.width - 24, y: screen.maxY - 24))
        }
        panel.orderFrontRegardless()
        self.panel = panel
    }
}

private struct HandBackView: View {
    let reason: String
    let handBack: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(reason).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            Text("Do it in the browser window. Aura cannot see what you type.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            Button("Hand Back to Aura", action: handBack)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        }
        .padding(16)
        .frame(width: 300, alignment: .leading)
    }
}
