import AppKit
import Combine
import SwiftUI

enum InspectorTab: String, CaseIterable {
    case chat = "Chat"
    case transcript = "Transcript"
    case activity = "Activity"
    case live = "Live"
    case scripts = "Scripts"
    case segments = "Segments"
    case library = "Library"
}

/// The right panel: the conversation, the video's words, and what the agent is doing.
struct InspectorView: View {
    @ObservedObject var studio: StudioModel
    @ObservedObject var session: ProjectSession
    @ObservedObject var log: ActivityLog

    var body: some View {
        VStack(spacing: 0) {
            tabs
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(AuraTheme.surface)
        // Something that waits for the person is in the chat.
        .onChange(of: session.toolbox.request == nil) { _, none in if !none { session.tab = .chat } }
        .onChange(of: session.permission == nil) { _, none in if !none { session.tab = .chat } }
        .onReceive(session.review?.panelRequests.eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()) { panel in
            session.tab = panel == .chat ? .chat : .transcript
        }
    }

    @ViewBuilder private var content: some View {
        switch session.tab {
        case .chat: ProjectChatView(studio: studio, session: session)
        case .transcript:
            if let review = session.review {
                WhenReady(review: review) { TranscriptPanelView(viewModel: review) }
                    .id(ObjectIdentifier(review))
            } else {
                Text("What is said in the video appears here.")
                    .font(.system(size: 12))
                    .foregroundStyle(AuraTheme.textTertiary)
            }
        case .activity: ActivityList(entries: log.entries)
        case .live: LiveBrowserView(session: session)
        case .scripts: ScriptList(session: session)
        case .segments: SegmentList(session: session)
        case .library: LibraryView(session: session)
        }
    }

    private var tabs: some View {
        HStack(spacing: 0) {
            ForEach(InspectorTab.allCases, id: \.self) { tab in
                let isActive = session.tab == tab
                Button { session.tab = tab } label: {
                    VStack(spacing: 6) {
                        Text(tab.rawValue)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                            .foregroundStyle(isActive ? AuraTheme.textPrimary : AuraTheme.textSecondary)
                        Rectangle().fill(isActive ? AuraTheme.accent : .clear).frame(height: 2)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isActive ? .isSelected : [])
            }
        }
        .padding(.horizontal, AuraTheme.Space.xs)
        .padding(.top, AuraTheme.Space.sm)
    }
}

/// What the agent's browser shows right now, without a window taking over the screen.
private struct LiveBrowserView: View {
    @ObservedObject var session: ProjectSession
    @AppStorage(BrowserWindow.preference) private var showsWindow = false
    @State private var picture: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: AuraTheme.Space.md) {
            ZStack {
                RoundedRectangle(cornerRadius: AuraTheme.Radius.md).fill(AuraTheme.surfaceElevated)
                if let picture {
                    Image(nsImage: picture).resizable().interpolation(.high).scaledToFit()
                } else {
                    Text("The agent's browser appears here while it explores and records.")
                        .font(.system(size: 12))
                        .foregroundStyle(AuraTheme.textTertiary)
                        .multilineTextAlignment(.center)
                        .padding(AuraTheme.Space.md)
                }
            }
            .aspectRatio(16.0 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: AuraTheme.Radius.md))
            if let activity = session.toolbox.activity {
                Text(activity).font(.system(size: 12)).foregroundStyle(AuraTheme.textSecondary)
            }
            Toggle("Show the browser window while exploring", isOn: $showsWindow)
                .font(.system(size: 12))
                .toggleStyle(.switch)
            Text("Recording always happens out of sight, at 4K.")
                .font(.system(size: 11))
                .foregroundStyle(AuraTheme.textTertiary)
            Spacer(minLength: 0)
        }
        .padding(AuraTheme.Space.md)
        .onChange(of: showsWindow) { _, _ in session.browserPreferenceChanged() }
        .task(id: session.project.id) { await follow(session.store.liveView(session.project.id)) }
    }

    /// The browser replaces one file as it goes.
    private func follow(_ file: URL) async {
        var seen: Date?
        while !Task.isCancelled {
            let changed = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
            if changed != seen {
                seen = changed
                picture = changed == nil ? nil : NSImage(contentsOf: file) ?? picture
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
    }
}

struct PanelScroll<Content: View>: View {
    let isEmpty: Bool
    let emptyMessage: String
    @ViewBuilder let content: Content

    var body: some View {
        if isEmpty {
            Text(emptyMessage)
                .font(.system(size: 12))
                .foregroundStyle(AuraTheme.textTertiary)
                .multilineTextAlignment(.center)
                .padding(AuraTheme.Space.lg)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: AuraTheme.Space.md) { content }
                    .padding(AuraTheme.Space.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

private struct ActivityList: View {
    let entries: [AgentActivity]

    var body: some View {
        ScrollViewReader { proxy in
            PanelScroll(isEmpty: entries.isEmpty, emptyMessage: "Everything the agent does appears here as it happens.") {
                ForEach(entries) { entry in
                    ActivityRow(entry: entry).id(entry.id)
                }
            }
            .onChange(of: entries.last) { _, last in proxy.scrollTo(last?.id, anchor: .bottom) }
            .onAppear { proxy.scrollTo(entries.last?.id, anchor: .bottom) }
        }
    }
}

private struct ActivityRow: View {
    let entry: AgentActivity

    var body: some View {
        HStack(alignment: .top, spacing: AuraTheme.Space.sm) {
            Group {
                switch entry.status {
                case .running: ProgressView().controlSize(.mini)
                case .done: Image(systemName: "checkmark.circle").foregroundStyle(AuraTheme.textSecondary)
                case .failed: Image(systemName: "xmark.circle").foregroundStyle(.orange)
                }
            }
            .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title).font(.system(size: 12, weight: .medium))
                if !entry.detail.isEmpty {
                    Text(entry.detail).font(.system(size: 11)).foregroundStyle(AuraTheme.textSecondary).lineLimit(2)
                }
                if entry.status == .failed, let result = entry.result {
                    Text(result).font(.system(size: 11)).foregroundStyle(.orange).textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
            Text(entry.time, format: .dateTime.hour().minute().second())
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(AuraTheme.textTertiary)
        }
    }
}

private struct ScriptList: View {
    @ObservedObject var session: ProjectSession

    var body: some View {
        ScrollViewReader { proxy in
            PanelScroll(isEmpty: session.scenes.isEmpty, emptyMessage: "The agent writes a script for each scene.") {
                ForEach(session.scenes) { scene in
                    if let script = session.store.script(of: scene, in: session.project.id) {
                        SceneScriptCard(
                            number: scene.order, script: script,
                            file: session.store.scriptURL(of: scene, in: session.project.id),
                            isSelected: scene.id == session.selectedScene
                        ) { session.jump(to: scene) }
                        .id(scene.id)
                    } else if let animation = session.store.animation(of: scene, in: session.project.id) {
                        AnimationScriptCard(
                            text: animation.markdown(number: scene.order),
                            file: session.store.scriptURL(of: scene, in: session.project.id),
                            isSelected: scene.id == session.selectedScene
                        ) { session.jump(to: scene) }
                        .id(scene.id)
                    }
                }
            }
            .onChange(of: session.selectedScene) { _, scene in proxy.scrollTo(scene, anchor: .top) }
            .onAppear { proxy.scrollTo(session.selectedScene, anchor: .top) }
        }
    }
}

private struct SceneScriptCard: View {
    let number: Int
    let script: SceneScript
    let file: URL
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AuraTheme.Space.sm) {
            Button(action: select) {
                Text("Scene \(number) · \(script.name)").font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(.plain)
            if let intro = script.intro { spoken(intro) }
            ForEach(Array(script.steps.enumerated()), id: \.offset) { index, step in
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(index + 1). \(SceneScript.describe(step))")
                        .font(.system(size: 11))
                        .foregroundStyle(AuraTheme.textSecondary)
                    if let say = step.say { spoken(say) }
                }
            }
            if let outro = script.outro { spoken(outro) }
        }
        .scriptCard(isSelected: isSelected, file: file)
    }

    private func spoken(_ text: String) -> some View {
        Text("“\(text)”").font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
    }
}

/// An animated scene's script: its cast, action and lines, as written out for reading.
private struct AnimationScriptCard: View {
    let text: String
    let file: URL
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            Text(text).font(.system(size: 11)).multilineTextAlignment(.leading)
        }
        .buttonStyle(.plain)
        .scriptCard(isSelected: isSelected, file: file)
    }
}

private extension View {
    func scriptCard(isSelected: Bool, file: URL) -> some View {
        textSelection(.enabled)
            .padding(AuraTheme.Space.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AuraTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: AuraTheme.Radius.md))
            .overlay {
                RoundedRectangle(cornerRadius: AuraTheme.Radius.md)
                    .stroke(isSelected ? AuraTheme.accent : .clear, lineWidth: 1)
            }
            .contextMenu { RevealButton(file: file) }
    }
}

private struct SegmentList: View {
    @ObservedObject var session: ProjectSession

    var body: some View {
        PanelScroll(isEmpty: session.scenes.allSatisfy(\.takes.isEmpty), emptyMessage: "Each scene's recordings are kept here.") {
            ForEach(session.scenes) { scene in
                VStack(alignment: .leading, spacing: 6) {
                    Text("Scene \(scene.order) · \(scene.name)").font(.system(size: 13, weight: .semibold))
                    ForEach(Array(scene.takes.enumerated()), id: \.offset) { index, take in
                        row(scene: scene, index: index, take: take)
                    }
                }
            }
        }
    }

    private func row(scene: VideoScene, index: Int, take: SceneTake) -> some View {
        let file = session.store.video(of: take, scene: scene, in: session.project.id)
        return HStack(spacing: AuraTheme.Space.sm) {
            Button { session.choose(take: index, of: scene) } label: {
                Image(systemName: scene.chosen == index ? "largecircle.fill.circle" : "circle")
            }
            .buttonStyle(.plain)
            .disabled(session.toolbox.isBusy)
            .help("Use this take in the video")
            .accessibilityLabel("Use take \(index + 1)")
            VStack(alignment: .leading, spacing: 1) {
                Text("Take \(index + 1) · \(TimeFormatting.timecode(take.duration))").font(.system(size: 12))
                Text(take.createdAt, format: .relative(presentation: .named))
                    .font(.system(size: 10))
                    .foregroundStyle(AuraTheme.textTertiary)
            }
            Spacer(minLength: 0)
            if let file {
                Button { NSWorkspace.shared.open(file) } label: { Image(systemName: "play.fill") }
                    .buttonStyle(.plain)
                    .help("Play")
                    .accessibilityLabel("Play take \(index + 1)")
            }
        }
        .contextMenu { if let file { RevealButton(file: file) } }
    }
}
