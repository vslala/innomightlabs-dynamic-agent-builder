import AgentKit
import SwiftUI

struct ProjectChatView: View {
    @ObservedObject var studio: StudioModel
    @ObservedObject var session: ProjectSession

    @State private var draft = ""
    @StateObject private var voice = VoiceInstructionRecorder()
    @State private var choosingFiles = false
    @FocusState private var composing: Bool

    private func takeMention() {
        guard let words = session.mentioned else { return }
        session.mentioned = nil
        draft = draft.isEmpty ? "Use \(words). " : "\(draft.trimmingCharacters(in: .whitespaces)) Use \(words). "
        composing = true
    }

    var body: some View {
        VStack(spacing: 0) {
            SetupBanner(studio: studio, engine: studio.engine)
            transcript
            pending
            composer
        }
        .dropDestination(for: URL.self) { files, _ in
            session.attach(files)
            return true
        }
        .fileImporter(isPresented: $choosingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let files) = result { session.attach(files) }
        }
        .onAppear { composing = true }
        .onAppear(perform: takeMention)
        .onChange(of: session.mentioned) { takeMention() }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: AuraTheme.Space.md) {
                    if session.items.isEmpty { intro }
                    ForEach(session.items) { item in
                        Group {
                            if case .questions(let asked) = item.content {
                                QuestionCard(
                                    asked: asked,
                                    draft: Binding(get: { session.drafts[item.id] ?? [:] }, set: { session.drafts[item.id] = $0 }),
                                    isWaiting: session.isWorking
                                ) { session.answerQuestions(item.id, $0) }
                            } else {
                                ChatRow(item: item)
                            }
                        }
                        .id(item.id)
                    }
                    if session.browserIsOpen { BrowserChatCard(session: session, live: session.live) }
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
            innomightlabs.com. Sign in and show agents, automations and leads.” Attach PDFs or documents \
            with the paperclip, or drag them here. You can also press Record to add your own take, \
            then ask for changes to it.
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
            if let request = session.toolbox.request {
                PersonRequestCard(request: request)
            }
        }
        .frame(maxWidth: 860)
        .padding(.horizontal, AuraTheme.Space.lg)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: AuraTheme.Space.xs) {
            if !session.attaching.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(session.attaching, id: \.self) { name in
                            FileChip(name: name) { session.removeAttachment(name) }
                        }
                    }
                }
            }
            if let problem = session.attachProblem {
                Text(problem).font(.system(size: 12)).foregroundStyle(.orange)
            }
            if let review = session.review { QuickActions(session: session, review: review) }
            messageBar
            HStack {
                Label(studio.agentName, systemImage: "sparkles")
                Spacer()
                voiceStatus
            }
            .font(.system(size: 11))
            .foregroundStyle(AuraTheme.textTertiary)
        }
        .frame(maxWidth: 860)
        .padding(AuraTheme.Space.md)
        .frame(maxWidth: .infinity)
    }

    private var messageBar: some View {
        HStack(alignment: .bottom, spacing: AuraTheme.Space.sm) {
            Button { choosingFiles = true } label: {
                Image(systemName: "paperclip").font(.system(size: 18)).frame(width: 30, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Attach PDFs and documents")
            .accessibilityLabel("Attach files")
            TextField("Describe the video, or ask for a change", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...8)
                .focused($composing)
                .onSubmit(send)
                .padding(AuraTheme.Space.md)
                .background(AuraTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: AuraTheme.Radius.lg))
            dictate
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
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && session.attaching.isEmpty)
                .accessibilityLabel("Send")
            }
        }
    }

    private var dictate: some View {
        Button {
            if voice.state == .listening {
                Task {
                    if let text = await voice.finish() { draft = draft.isEmpty ? text : draft + " " + text }
                }
            } else {
                voice.start()
            }
        } label: {
            Image(systemName: voice.state == .listening ? "mic.fill" : "mic")
                .font(.system(size: 16))
                .foregroundStyle(voice.state == .listening ? ReviewPalette.cut : AuraTheme.textSecondary)
                .frame(width: 28, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(voice.state == .transcribing)
        .help(voice.state == .listening ? "Stop dictating" : "Dictate a message")
        .accessibilityLabel("Dictate")
    }

    @ViewBuilder private var voiceStatus: some View {
        switch voice.state {
        case .listening: Text("Listening… click the mic when you're done.")
        case .transcribing: Text("Transcribing…")
        case .failed(let reason): Text(reason).foregroundStyle(ReviewPalette.cut)
        case .idle: EmptyView()
        }
    }

    private func send() {
        guard !session.isWorking else { return }
        session.send(draft)
        draft = ""
    }
}

/// The one-click edits: the cleanups Aura does itself, and requests it passes to the agent.
private struct QuickActions: View {
    @ObservedObject var session: ProjectSession
    @ObservedObject var review: ReviewViewModel

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(StudioAction.allCases) { action in
                    Button { review.perform(action) } label: {
                        Label(action.title, systemImage: action.symbol)
                            .font(.system(size: 11))
                            .padding(.horizontal, AuraTheme.Space.sm)
                            .padding(.vertical, 5)
                            .background(AuraTheme.surfaceElevated, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(isDisabled(action))
                    .help(action.subtitle)
                }
            }
        }
    }

    private func isDisabled(_ action: StudioAction) -> Bool {
        switch action.kind {
        case .local: false
        case .agent: session.isWorking
        case .unavailable: true
        }
    }
}

/// A file in the conversation, or waiting to be sent.
private struct FileChip: View {
    let name: String
    var remove: (() -> Void)?

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "doc.fill").foregroundStyle(AuraTheme.textSecondary)
            Text(name).lineLimit(1).truncationMode(.middle)
            if let remove {
                Button(action: remove) { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(name)")
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, AuraTheme.Space.sm)
        .padding(.vertical, 6)
        .background(AuraTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: AuraTheme.Radius.md))
    }
}

/// The agent's browser in the conversation: a small picture of it, and the way to it.
private struct BrowserChatCard: View {
    @ObservedObject var session: ProjectSession
    @ObservedObject var live: LiveBrowser

    var body: some View {
        VStack(alignment: .leading, spacing: AuraTheme.Space.sm) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Browser").font(.system(size: 13, weight: .semibold))
                    Text(live.page?.url.host() ?? "Open").font(.system(size: 11)).foregroundStyle(AuraTheme.textSecondary)
                }
            } icon: {
                Image(systemName: "globe")
            }
            if let picture = live.picture {
                Image(nsImage: picture).resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: AuraTheme.Radius.md))
            }
            if !session.isBrowsing {
                Button { session.showsBrowser = true } label: { Text("Open Browser").frame(maxWidth: .infinity) }
            }
        }
        .padding(AuraTheme.Space.md)
        .frame(maxWidth: 280, alignment: .leading)
        .background(AuraTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: AuraTheme.Radius.md))
    }
}

private struct ChatRow: View {
    let item: ChatItem

    var body: some View {
        switch item.content {
        case .user(let text):
            Text(text)
                .textSelection(.enabled)
                .padding(AuraTheme.Space.md)
                .background(AuraTheme.accentFill(), in: RoundedRectangle(cornerRadius: AuraTheme.Radius.lg))
                .frame(maxWidth: .infinity, alignment: .trailing)
        case .agent(let text):
            MarkdownText(markdown: text)
        case .thought(let text):
            MarkdownText(markdown: text)
                .font(.system(size: 12))
                .foregroundStyle(AuraTheme.textTertiary)
        case .attached(let files):
            VStack(alignment: .trailing, spacing: 4) {
                ForEach(files, id: \.self) { FileChip(name: $0) }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        // Drawn by the transcript, which can send the answers.
        case .questions:
            EmptyView()
        case .notice(let text):
            Label(text, systemImage: "exclamationmark.circle")
                .font(.system(size: 12))
                .foregroundStyle(.orange)
        case .signedIn(let host):
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Signed in to \(host)").font(.system(size: 13, weight: .semibold))
                    Text("With the sign-in in your Keychain. The agent never saw it.")
                        .font(.system(size: 11)).foregroundStyle(AuraTheme.textSecondary)
                }
            } icon: {
                Image(systemName: "checkmark.shield.fill").foregroundStyle(.green)
            }
            .padding(AuraTheme.Space.md)
            .background(AuraTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: AuraTheme.Radius.md))
        }
    }
}
