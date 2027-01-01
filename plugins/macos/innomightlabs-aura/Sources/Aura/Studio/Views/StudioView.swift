import SwiftUI

/// The studio: projects, the video, and the conversation and its panels across the top; the
/// editor's timeline across the bottom. The agent and the person work on the same video here.
struct StudioView: View {
    @ObservedObject var model: StudioModel
    let openSettings: (SettingsPage) -> Void

    var body: some View {
        Group {
            if let session = model.selected {
                ProjectWorkspace(model: model, session: session, openSettings: openSettings)
                    .id(session.project.id)
            } else {
                HSplitView {
                    ExplorerView(model: model, session: nil, openSettings: { openSettings(.agent) })
                        .frame(minWidth: 220, idealWidth: 260, maxWidth: 360)
                    ContentUnavailableView {
                        Label("Make a video", systemImage: "film.stack")
                    } description: {
                        Text("Create a project, then record yourself or say what you want the agent to show.")
                    } actions: {
                        Button("New Project") { model.createProject() }.buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .background(AuraTheme.background)
        .environment(\.colorScheme, .dark)
        .tint(AuraTheme.accent)
        .task { await model.checkAgent() }
    }
}

private struct ProjectWorkspace: View {
    @ObservedObject var model: StudioModel
    @ObservedObject var session: ProjectSession
    let openSettings: (SettingsPage) -> Void

    var body: some View {
        VStack(spacing: 0) {
            StudioTopBar(model: model, recorder: model.recorder, session: session)
            Divider()
            VSplitView {
                HSplitView {
                    // While it browses, the file list and the timeline make way for the page.
                    if !session.isBrowsing {
                        ExplorerView(model: model, session: session, openSettings: { openSettings(.agent) })
                            .frame(minWidth: 200, idealWidth: 240, maxWidth: 340)
                    }
                    PreviewPane(session: session, openSettings: openSettings)
                        .frame(minWidth: 420, idealWidth: 1600, maxWidth: .infinity)
                    InspectorView(studio: model, session: session, log: session.toolbox.log)
                        .frame(minWidth: 380, idealWidth: 420, maxWidth: 480)
                }
                .frame(minHeight: 300, idealHeight: 760, maxHeight: .infinity)

                if !session.isBrowsing {
                    TimelinePane(session: session)
                        .frame(minHeight: 240, idealHeight: 300, maxHeight: .infinity)
                }
            }
        }
        // Puts the whole video together as scenes are recorded, moved or removed.
        .task(id: session.scenes) { await session.syncTimeline() }
        .onAppear(perform: session.live.follow)
        .onDisappear(perform: session.live.stop)
    }
}
