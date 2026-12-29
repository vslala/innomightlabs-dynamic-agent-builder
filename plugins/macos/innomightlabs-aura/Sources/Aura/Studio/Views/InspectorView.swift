import AppKit
import SwiftUI

enum InspectorTab: String, CaseIterable {
    case activity = "Activity"
    case scripts = "Scripts"
    case segments = "Segments"
}

/// The right panel: what the agent is doing, what it wrote, and what it recorded.
struct InspectorView: View {
    @ObservedObject var session: ProjectSession
    @ObservedObject var log: ActivityLog

    var body: some View {
        VStack(spacing: 0) {
            Picker("Panel", selection: $session.tab) {
                ForEach(InspectorTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(AuraTheme.Space.sm)
            Divider()
            switch session.tab {
            case .activity: ActivityList(entries: log.entries)
            case .scripts: ScriptList(session: session)
            case .segments: SegmentList(session: session)
            }
        }
        .background(AuraTheme.surface)
    }
}

private struct PanelScroll<Content: View>: View {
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
                        ) { session.selectedScene = scene.id }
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
        .textSelection(.enabled)
        .padding(AuraTheme.Space.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AuraTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: AuraTheme.Radius.md))
        .overlay {
            RoundedRectangle(cornerRadius: AuraTheme.Radius.md)
                .stroke(isSelected ? AuraTheme.accent : .clear, lineWidth: 1)
        }
        .contextMenu { RevealButton(file: file) }
    }

    private func spoken(_ text: String) -> some View {
        Text("“\(text)”").font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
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
            Button { NSWorkspace.shared.open(file) } label: { Image(systemName: "play.fill") }
                .buttonStyle(.plain)
                .help("Play")
                .accessibilityLabel("Play take \(index + 1)")
        }
        .contextMenu { RevealButton(file: file) }
    }
}
