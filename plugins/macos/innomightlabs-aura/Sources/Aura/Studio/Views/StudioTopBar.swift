import SwiftUI

/// The project's name, and what can be done to its video: record, add, undo and export.
struct StudioTopBar: View {
    @ObservedObject var model: StudioModel
    @ObservedObject var recorder: RecordingController
    @ObservedObject var session: ProjectSession

    @State private var title = ""
    @State private var choosingSources = false

    var body: some View {
        HStack(spacing: AuraTheme.Space.md) {
            TextField("Project name", text: $title)
                .textFieldStyle(.plain)
                .font(.system(size: 16, weight: .semibold))
                .frame(maxWidth: 420)
                .onSubmit { session.rename(title) }
            if session.importing {
                ProgressView().controlSize(.small)
                Text("Adding your recording…").font(.system(size: 12)).foregroundStyle(AuraTheme.textSecondary)
            }
            Spacer(minLength: AuraTheme.Space.md)
            record
            Menu("Add Recording") {
                ForEach(model.ownRecordings.prefix(15), id: \.id) { recording in
                    Button(ReviewViewModel.title(of: recording)) { session.addRecording(recording) }
                }
            }
            .fixedSize()
            .help("Add something you recorded before as a scene")
            if let review = session.review {
                VideoActions(review: review)
            }
        }
        .padding(.horizontal, AuraTheme.Space.md)
        .frame(height: 48)
        .background(AuraTheme.surface)
        .onAppear { title = session.project.title }
        .onChange(of: session.project.title) { _, new in title = new }
    }

    @ViewBuilder private var record: some View {
        switch recorder.state {
        case .idle:
            Button { choosingSources = true } label: { Label("Record", systemImage: "record.circle") }
                .help("Record yourself and add it as a scene")
                .popover(isPresented: $choosingSources, arrowEdge: .bottom) {
                    RecordingStartView { request in
                        choosingSources = false
                        Task { await model.record(request, into: session.project.id) }
                    }
                    .padding(12)
                    .frame(width: 300)
                }
        case .recording, .paused:
            Button { Task { await recorder.stop() } } label: { Label("Stop Recording", systemImage: "stop.circle.fill") }
                .tint(.red)
                .buttonStyle(.borderedProminent)
        case .starting, .stopping:
            ProgressView().controlSize(.small)
        }
    }
}

/// Undo, redo and export for the video on screen.
private struct VideoActions: View {
    @ObservedObject var review: ReviewViewModel

    var body: some View {
        if let store = review.store {
            History(review: review, store: store)
        }
        ExportButton(viewModel: review)
    }

    private struct History: View {
        let review: ReviewViewModel
        @ObservedObject var store: EditDocumentStore

        var body: some View {
            HStack(spacing: AuraTheme.Space.xs) {
                Button { store.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .disabled(!store.canUndo)
                    .help("Undo (⌘Z)")
                    .accessibilityLabel("Undo")
                Button { store.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                    .disabled(!store.canRedo)
                    .help("Redo (⇧⌘Z)")
                    .accessibilityLabel("Redo")
            }
            .buttonStyle(.plain)
        }
    }
}
