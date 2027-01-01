import SwiftUI

/// The agent's browser inside Aura, framed as a browser: what is being done and where, the tab, the
/// address, and the page. The person watches it while the agent works, and uses it when they take
/// control.
struct BrowserPanel: View {
    @ObservedObject var session: ProjectSession
    @ObservedObject var live: LiveBrowser

    var body: some View {
        if case .takeOver(let handOver) = session.toolbox.request {
            Controlled(screen: handOver.screen, handOver: handOver, title: live.page?.title)
        } else {
            BrowserWindowFrame(
                status: session.toolbox.activity ?? (session.isWorking ? "Working" : "Open"),
                title: live.page?.title ?? "", address: live.page?.url
            ) {
                if session.isWorking {
                    Button { Task { await session.stop() } } label: { Label("Stop", systemImage: "stop.circle") }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.red)
                }
                Button("Take Control") { session.takeOver() }
                    .buttonStyle(.borderedProminent)
                    .disabled(session.toolbox.isBusy || session.toolbox.request != nil)
                    .help("Use this page yourself, then hand it back. The agent cannot look meanwhile.")
                Button { session.showsBrowser = false } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help("Back to the video")
                    .accessibilityLabel("Close the browser view")
            } page: {
                if let picture = live.picture {
                    Image(nsImage: picture).resizable().interpolation(.high).scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Color.clear
                }
            }
        }
    }

    /// While the person has it. The site's name is read from the browser, because what they type
    /// goes to it.
    private struct Controlled: View {
        @ObservedObject var screen: BrowserScreen
        let handOver: HandOver
        let title: String?

        var body: some View {
            BrowserWindowFrame(
                status: "You have the browser", title: title ?? screen.host, address: screen.address,
                send: { screen.send($0) },
                note: "\(handOver.reason) What you type goes to this site. It is not saved or shown to the agent."
            ) {
                if let name = handOver.windowName {
                    Button("Show in \(name)", action: handOver.showWindow)
                        .help("For a passkey prompt, which shows in the browser's own window")
                }
                Button("Hand Back to Aura", action: handOver.resume).buttonStyle(.borderedProminent)
            } page: {
                BrowserSurface(screen: screen)
            }
        }
    }
}

private struct BrowserWindowFrame<Actions: View, Page: View>: View {
    let status: String
    let title: String
    let address: URL?
    /// Set while the person has the page, which is when the buttons do anything.
    var send: ((BrowserInput) -> Void)? = nil
    var note: String? = nil
    @ViewBuilder let actions: Actions
    @ViewBuilder let page: Page

    var body: some View {
        VStack(spacing: 0) {
            header
            tab
            toolbar
            page.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.black.opacity(0.35))
        }
        .background(AuraTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: AuraTheme.Radius.lg))
        .overlay(RoundedRectangle(cornerRadius: AuraTheme.Radius.lg)
            .stroke(send == nil ? AuraTheme.surfaceElevated : AuraTheme.accent, lineWidth: 1))
        .padding(AuraTheme.Space.sm)
    }

    private var header: some View {
        HStack(spacing: AuraTheme.Space.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text(status).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(note ?? [send == nil ? "Aura's agent" : nil, address?.host()].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 11))
                    .foregroundStyle(AuraTheme.textSecondary)
                    .lineLimit(2)
            }
            Spacer(minLength: AuraTheme.Space.md)
            actions
        }
        .padding(AuraTheme.Space.md)
    }

    private var tab: some View {
        HStack {
            Label(title.isEmpty ? "New tab" : title, systemImage: "globe")
                .font(.system(size: 12))
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .frame(maxWidth: 260, alignment: .leading)
                .background(AuraTheme.surfaceElevated, in: UnevenRoundedRectangle(topLeadingRadius: 8, topTrailingRadius: 8))
            Spacer()
        }
        .padding(.horizontal, AuraTheme.Space.sm)
    }

    private var toolbar: some View {
        HStack(spacing: AuraTheme.Space.md) {
            button("chevron.left", "Back", .back)
            button("chevron.right", "Forward", .forward)
            button("arrow.clockwise", "Reload", .reload)
            HStack(spacing: 6) {
                Image(systemName: address?.scheme == "https" ? "lock.fill" : "globe")
                    .foregroundStyle(AuraTheme.textTertiary)
                Text(shownAddress).lineLimit(1).truncationMode(.tail).textSelection(.enabled)
                Spacer(minLength: 0)
            }
            .font(.system(size: 12))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(AuraTheme.background, in: Capsule())
        }
        .padding(AuraTheme.Space.sm)
        .background(AuraTheme.surfaceElevated)
    }

    private func button(_ symbol: String, _ name: String, _ input: BrowserInput) -> some View {
        Button { send?(input) } label: { Image(systemName: symbol) }
            .buttonStyle(.borderless)
            .disabled(send == nil)
            .help(send == nil ? "Take control to use these" : name)
            .accessibilityLabel(name)
    }

    /// Without the scheme, as a browser shows it.
    private var shownAddress: String {
        guard let address, let host = address.host() else { return "" }
        let path = address.path()
        return host + (path == "/" ? "" : path)
    }
}
