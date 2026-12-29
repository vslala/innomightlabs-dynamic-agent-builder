import AgentKit
import SwiftUI

struct ProjectChatView: View {
    @ObservedObject var studio: StudioModel
    @ObservedObject var session: ProjectSession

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
                        ChatRow(item: item).id(item.id)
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
        case .notice(let text):
            Label(text, systemImage: "exclamationmark.circle")
                .font(.system(size: 12))
                .foregroundStyle(.orange)
        }
    }
}
