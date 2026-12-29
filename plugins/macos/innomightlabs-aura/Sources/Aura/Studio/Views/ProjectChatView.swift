import AgentKit
import SwiftUI

struct ProjectChatView: View {
    @ObservedObject var studio: StudioModel
    @ObservedObject var session: ProjectSession

    @State private var draft = ""
    @State private var title = ""
    @State private var choosingFiles = false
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
        .dropDestination(for: URL.self) { files, _ in
            session.attach(files)
            return true
        }
        .fileImporter(isPresented: $choosingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let files) = result { session.attach(files) }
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
                        Group {
                            if case .questions(let asked) = item.content {
                                QuestionCard(
                                    asked: asked,
                                    draft: Binding(get: { session.drafts[item.id] ?? [:] }, set: { session.drafts[item.id] = $0 }),
                                    isWaiting: session.isWorking
                                ) { session.answerQuestions(item.id, $0) }
                            } else {
                                ChatRow(item: item) { session.openInEditor() }
                            }
                        }
                        .id(item.id)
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
            innomightlabs.com. Sign in and show agents, automations and leads.” Attach PDFs or documents \
            with the paperclip, or drag them here.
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
                    Text("Finish it in the browser window, then continue.").foregroundStyle(AuraTheme.textSecondary)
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
            messageBar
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

    private func send() {
        guard !session.isWorking else { return }
        session.send(draft)
        draft = ""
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

private struct ChatRow: View {
    let item: ChatItem
    let openInEditor: () -> Void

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
        case .editorLink:
            Button(action: openInEditor) {
                Label("Open the video in the editor", systemImage: "timeline.selection")
            }
            .buttonStyle(.link)
        case .notice(let text):
            Label(text, systemImage: "exclamationmark.circle")
                .font(.system(size: 12))
                .foregroundStyle(.orange)
        }
    }
}
