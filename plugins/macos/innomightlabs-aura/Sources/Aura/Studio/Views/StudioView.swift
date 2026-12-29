import SwiftUI

/// The studio: project explorer, conversation and the agent's work across the top, and the video
/// being made across the bottom.
struct StudioView: View {
    @ObservedObject var model: StudioModel
    let openSettings: () -> Void

    var body: some View {
        Group {
            if let session = model.selected {
                ProjectWorkspace(model: model, session: session, openSettings: openSettings)
                    .id(session.project.id)
            } else {
                HSplitView {
                    ExplorerView(model: model, session: nil, openSettings: openSettings)
                        .frame(minWidth: 220, idealWidth: 260, maxWidth: 360)
                    ContentUnavailableView {
                        Label("Make a video", systemImage: "film.stack")
                    } description: {
                        Text("Create a project, say what you want to show, and the agent explores, records and narrates it.")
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
    let openSettings: () -> Void

    var body: some View {
        VSplitView {
            HSplitView {
                ExplorerView(model: model, session: session, openSettings: openSettings)
                    .frame(minWidth: 220, idealWidth: 270, maxWidth: 380)
                ProjectChatView(studio: model, session: session)
                    .frame(minWidth: 420, idealWidth: 1600, maxWidth: .infinity)
                InspectorView(session: session, log: session.toolbox.log)
                    .frame(minWidth: 320, idealWidth: 440, maxWidth: 640)
            }
            .frame(minHeight: 260, idealHeight: 760, maxHeight: .infinity)

            EditorPane(session: session)
                .frame(minHeight: 300, idealHeight: 520, maxHeight: .infinity)
        }
    }
}
