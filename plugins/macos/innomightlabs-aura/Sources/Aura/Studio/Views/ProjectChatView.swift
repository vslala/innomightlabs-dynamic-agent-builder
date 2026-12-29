import AgentKit
import AVKit
import SwiftUI

struct ProjectChatView: View {
    @ObservedObject var studio: StudioModel
    @ObservedObject var session: ProjectSession
    let openRecording: (SessionFolder) -> Void

    @State private var draft = ""
    @State private var title = ""
    @FocusState private var composing: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            SetupBanner(studio: studio, engine: studio.engine)
            transcript
            pending
            composer
        }
        .onAppear {
            title = session.project.title
            composing = true
        }
        .onChange(of: session.project.title) { _, new in title = new }
    }

    private var header: some View {
        HStack {
            TextField("Project name", text: $title)
                .textFieldStyle(.plain)
                .font(.system(size: 17, weight: .semibold))
                .onSubmit { session.rename(title) }
            Spacer()
            Label(studio.agentName, systemImage: "sparkles")
                .font(.system(size: 12))
                .foregroundStyle(AuraTheme.textSecondary)
        }
        .padding(AuraTheme.Space.md)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: AuraTheme.Space.md) {
                    if session.items.isEmpty { intro }
                    ForEach(session.items) { item in
                        ChatRow(item: item, openRecording: openRecording).id(item.id)
                    }
                    if session.isWorking {
                        HStack(spacing: AuraTheme.Space.sm) {
                            ProgressView().controlSize(.small)
                            Text(session.toolbox.activity ?? "Thinking…")
                                .font(.system(size: 12))
                                .foregroundStyle(AuraTheme.textSecondary)
                        }
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .frame(maxWidth: 860, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(AuraTheme.Space.lg)
            }
            .onChange(of: session.items) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
            .onAppear { proxy.scrollTo("end", anchor: .bottom) }
        }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: AuraTheme.Space.sm) {
            Text("What should the video show?").font(.system(size: 22, weight: .semibold))
            Text("""
            Name a website and what matters about it. For example: “Make a one minute tour of \
            innomightlabs.com. Sign in and show agents, automations and leads.”
            """)
            .foregroundStyle(AuraTheme.textSecondary)
        }
        .padding(.top, AuraTheme.Space.lg)
    }

    @ViewBuilder private var pending: some View {
        VStack(spacing: AuraTheme.Space.sm) {
            if let permission = session.permission {
                PermissionCard(agent: studio.agentName, request: permission, answer: session.answer)
            }
            switch session.toolbox.request {
            case .signIn(let host, let submit):
                SignInCard(host: host, submit: submit).id(host)
            case .takeOver(let reason, let resume):
                CardFrame {
                    Text(reason).fixedSize(horizontal: false, vertical: true)
                    Button("Continue", action: resume).buttonStyle(.borderedProminent)
                }
            case nil:
                EmptyView()
            }
        }
        .frame(maxWidth: 860)
        .padding(.horizontal, AuraTheme.Space.lg)
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: AuraTheme.Space.sm) {
            TextField("Describe the video, or ask for a change", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...8)
                .focused($composing)
                .onSubmit(send)
                .padding(AuraTheme.Space.md)
                .background(AuraTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: AuraTheme.Radius.lg))
            if session.isWorking {
                Button { Task { await session.stop() } } label: {
                    Image(systemName: "stop.circle.fill").font(.system(size: 30))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Stop")
            } else {
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 30))
                }
                .buttonStyle(.plain)
                .foregroundStyle(AuraTheme.accent)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("Send")
            }
        }
        .frame(maxWidth: 860)
        .padding(AuraTheme.Space.md)
        .frame(maxWidth: .infinity)
    }

    private func send() {
        guard !session.isWorking else { return }
        session.send(draft)
        draft = ""
    }
}

private struct ChatRow: View {
    let item: ChatItem
    let openRecording: (SessionFolder) -> Void

    var body: some View {
        switch item.content {
        case .user(let text):
            Text(text)
                .textSelection(.enabled)
                .padding(AuraTheme.Space.md)
                .background(AuraTheme.accentFill(), in: RoundedRectangle(cornerRadius: AuraTheme.Radius.lg))
                .frame(maxWidth: .infinity, alignment: .trailing)
        case .agent(let text):
            Text((try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                 ?? AttributedString(text))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        case .activity(_, let title, let status):
            Label(Self.label(title), systemImage: Self.symbol(status))
                .font(.system(size: 12))
                .foregroundStyle(AuraTheme.textSecondary)
        case .video(let file, let take, let title):
            VideoCard(file: URL(fileURLWithPath: file), take: take, title: title, openRecording: openRecording)
        case .notice(let text):
            Label(text, systemImage: "exclamationmark.circle")
                .font(.system(size: 12))
                .foregroundStyle(.orange)
        }
    }

    /// The agent names a tool call "aura: browser_click"; people read what it is doing.
    private static func label(_ title: String) -> String {
        let names = [
            "browser_open": "Opening a page", "browser_look": "Looking at the page", "browser_click": "Clicking",
            "browser_type": "Typing", "browser_press": "Pressing a key", "browser_scroll": "Scrolling",
            "browser_sign_in": "Signing in", "browser_sign_out": "Signing out", "record_video": "Recording the video",
            "get_storyboard": "Reading the storyboard", "video_timeline": "Reading the timeline",
            "video_edit": "Editing the video", "job_status": "Waiting for it to finish",
        ]
        return names.first { title.contains($0.key) }?.value ?? title
    }

    private static func symbol(_ status: String) -> String {
        switch status {
        case "completed": "checkmark.circle"
        case "failed": "xmark.circle"
        default: "circle.dotted"
        }
    }
}

private struct VideoCard: View {
    let file: URL
    let take: String
    let title: String
    let openRecording: (SessionFolder) -> Void

    @State private var player: AVPlayer?

    var body: some View {
        VStack(alignment: .leading, spacing: AuraTheme.Space.sm) {
            Text(title).font(.system(size: 14, weight: .semibold))
            if FileManager.default.fileExists(atPath: file.path) {
                PlayerView(player: player)
                    .aspectRatio(16.0 / 9, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: AuraTheme.Radius.md))
                    .onAppear { if player == nil { player = AVPlayer(url: file) } }
                    .onDisappear { player?.pause() }
                HStack {
                    Button("Open in Editor") {
                        if let folder = SessionFolder.existingSessions().first(where: { $0.id == take }) {
                            openRecording(folder)
                        }
                    }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                }
            } else {
                Text("This video was moved or deleted.").foregroundStyle(AuraTheme.textSecondary)
            }
        }
    }
}

/// AVKit's own view. SwiftUI's `VideoPlayer` aborts at run time building its class metadata
/// unless the AVKit framework is linked just so.
private struct PlayerView: NSViewRepresentable {
    let player: AVPlayer?

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        view.player = player
    }
}
