import SwiftUI

/// The studio: projects down the side, the selected project's conversation beside them.
struct StudioView: View {
    @ObservedObject var model: StudioModel
    let openRecording: (SessionFolder) -> Void
    let openSettings: () -> Void

    @State private var deleting: StudioProject?

    var body: some View {
        NavigationSplitView {
            List(selection: $model.selectedID) {
                Section("Projects") {
                    ForEach(model.projects) { project in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(project.title).lineLimit(1)
                            Text(project.updatedAt, format: .relative(presentation: .named))
                                .font(.caption).foregroundStyle(AuraTheme.textSecondary)
                        }
                        .tag(project.id)
                        .contextMenu { Button("Delete Project…", role: .destructive) { deleting = project } }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 340)
            .safeAreaInset(edge: .top) {
                Button { model.createProject() } label: {
                    Label("New Project", systemImage: "plus").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut("n")
                .padding(AuraTheme.Space.sm)
            }
            .safeAreaInset(edge: .bottom) {
                Button(action: openSettings) {
                    Label("Settings and Voice", systemImage: "gearshape").frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .padding(AuraTheme.Space.md)
            }
        } detail: {
            if let session = model.selected {
                ProjectChatView(studio: model, session: session, openRecording: openRecording)
                    .id(session.project.id)
            } else {
                ContentUnavailableView {
                    Label("Make a video", systemImage: "film.stack")
                } description: {
                    Text("Create a project, say what you want to show, and the agent explores, records and narrates it.")
                } actions: {
                    Button("New Project") { model.createProject() }.buttonStyle(.borderedProminent)
                }
            }
        }
        .background(AuraTheme.background)
        .environment(\.colorScheme, .dark)
        .tint(AuraTheme.accent)
        .task { await model.checkAgent() }
        .confirmationDialog("Delete “\(deleting?.title ?? "")”?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        )) {
            Button("Delete", role: .destructive) {
                if let deleting { model.delete(deleting.id) }
                deleting = nil
            }
        } message: {
            Text("The conversation, its videos and browser sign-ins are removed. Recordings stay in Movies/Aura.")
        }
    }
}
