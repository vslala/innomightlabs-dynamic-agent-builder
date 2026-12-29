import AppKit
import AVFoundation
import SwiftUI

/// The bottom of the studio: the preview beside the timeline, for one scene or for the whole video.
struct EditorPane: View {
    @ObservedObject var session: ProjectSession

    var body: some View {
        VStack(spacing: 0) {
            sceneStrip
            Divider()
            if session.scenes.isEmpty {
                placeholder("The video appears here as the agent records its scenes.")
            } else if let scene = session.shownScene {
                if let take = scene.take, let review = session.takes.review(take.session) {
                    EmbeddedEditor(review: review).id(take.session)
                } else {
                    placeholder(scene.take == nil ? "This scene has not been recorded yet." : "Its recording is missing.")
                }
            } else {
                whole
            }
        }
        .background(AuraTheme.background)
    }

    /// The whole video in the editor: the same recording "Open in Editor" shows.
    @ViewBuilder private var whole: some View {
        Group {
            if let recording = session.wholeRecording, let review = session.takes.review(recording) {
                EmbeddedEditor(review: review).id(recording)
            } else if let problem = session.timelineProblem {
                placeholder(problem)
            } else {
                placeholder(session.scenes.contains { $0.take != nil } ? "Putting the scenes together…" : "No scene has been recorded yet.")
            }
        }
        .task(id: session.scenes) { await session.syncTimeline() }
    }

    private var sceneStrip: some View {
        HStack(spacing: AuraTheme.Space.sm) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    chip("Whole video", isSelected: session.selectedScene == nil) { session.selectedScene = nil }
                    ForEach(session.scenes) { scene in
                        chip("\(scene.order). \(scene.name)", isSelected: session.selectedScene == scene.id) {
                            session.selectedScene = scene.id
                        }
                    }
                }
            }
            if session.exporting || session.importing { ProgressView().controlSize(.small) }
            Menu("Add Recording") {
                ForEach(session.recordingsToAdd, id: \.id) { recording in
                    Button(ReviewViewModel.title(of: recording)) { session.addRecording(recording) }
                }
            }
            .fixedSize()
            .disabled(session.importing || session.isWorking || session.toolbox.isBusy)
            .help("Add something you recorded as a scene")
            Button("Open in Editor") { session.openInEditor(session.shownScene) }
                .disabled(session.shownScene.map { $0.take == nil } ?? !session.scenes.contains { $0.take != nil })
            Button("Export Video") { session.export() }
                .buttonStyle(.borderedProminent)
                .disabled(session.exporting || session.toolbox.isBusy || !session.scenes.contains { $0.take != nil })
        }
        .padding(.horizontal, AuraTheme.Space.md)
        .padding(.vertical, 6)
        .background(AuraTheme.surface)
    }

    private func chip(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(isSelected ? AuraTheme.accentFill() : AuraTheme.surfaceElevated, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func placeholder(_ message: String) -> some View {
        Text(message)
            .font(.system(size: 13))
            .foregroundStyle(AuraTheme.textTertiary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The editor's own preview, transport and timeline on one recording.
private struct EmbeddedEditor: View {
    @ObservedObject var review: ReviewViewModel

    var body: some View {
        Group {
            switch review.state {
            case .loading:
                ProgressView("Opening…").frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message):
                Text(message).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .ready:
                HSplitView {
                    VStack(spacing: 0) {
                        PreviewStageView(viewModel: review)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: AuraTheme.Radius.lg))
                        PreviewScrubBar(viewModel: review).padding(.horizontal, AuraTheme.Space.xs)
                        PreviewControlsView(viewModel: review) { NSApp.keyWindow?.toggleFullScreen(nil) }
                    }
                    .padding(AuraTheme.Space.sm)
                    .frame(minWidth: 380, idealWidth: 760, maxWidth: .infinity)

                    ScrollView(.vertical) {
                        TimelineView(viewModel: review).frame(minHeight: 230)
                    }
                    .frame(minWidth: 560, idealWidth: 1500, maxWidth: .infinity, maxHeight: .infinity)
                    .background(AuraTheme.surface)
                }
                .reviewFeedback(review)
            }
        }
        .onDisappear { review.pause() }
    }
}
