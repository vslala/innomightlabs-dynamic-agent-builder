import AVFoundation
import Foundation

/// Adds something the person recorded to a project, as a scene. The project gets a copy, so the
/// original is never edited.
@MainActor
struct RecordingImport {
    let store: ProjectStore
    let project: UUID
    let takes: TakeLibrary

    /// - Returns: the new scene's id.
    func add(_ source: SessionFolder, status: (String) -> Void) async throws -> String {
        status("Copying the recording")
        let folder = SessionFolder.make(date: Date(), suffix: SessionFolder.randomSuffix(), baseDirectory: takes.directory)
        try FileManager.default.copyItem(at: source.rootURL, to: folder.rootURL)

        let editor = try await takes.editor(folder.id)
        // The copy is named for its place in this project, not after the original.
        editor.review.store?.repair {
            $0.name = nil
            return true
        }
        status("Writing down what was said")
        try await transcribed(editor.review)

        let existing = store.scenes(project)
        var number = 1
        while existing.contains(where: { $0.id == "recording_\(number)" }) { number += 1 }
        var scene = VideoScene(id: "recording_\(number)", name: ReviewViewModel.title(of: source), order: existing.count + 1)
        try store.save(scene, in: project)

        status("Rendering the video")
        let file = scene.nextTakeFile
        let output = store.folder(of: scene, in: project).appendingPathComponent(file)
        try await editor.render(to: output)
        let duration = try await AVURLAsset(url: output).load(.duration).seconds
        scene.add(SceneTake(session: folder.id, file: file, duration: duration))
        try store.save(scene, in: project)
        return scene.id
    }

    /// A recording with a voice is only useful to the agent once its words are written down.
    private func transcribed(_ review: ReviewViewModel) async throws {
        guard review.probes.contains(where: { $0.kind == .microphone }) else { return }
        while review.transcript == nil {
            if case .failed = review.transcriptState { return }
            try await Task.sleep(for: .milliseconds(200))
        }
    }
}
