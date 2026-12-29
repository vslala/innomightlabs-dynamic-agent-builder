import AVFoundation
import Foundation

/// A project's whole video: its scenes' chosen takes, in order. The agent's export tool, the
/// Export button and the all-scenes preview go through here.
@MainActor
struct ProjectVideo {
    let store: ProjectStore
    let project: UUID
    let takes: TakeLibrary

    /// The rendered video of each scene that has been recorded.
    func files() -> [(VideoScene, URL)] {
        store.scenes(project).compactMap { scene in
            scene.take.map { (scene, store.video(of: $0, scene: scene, in: project)) }
        }
    }

    /// Renders again any take edited since it was last rendered.
    func renderOutdated(status: (String) -> Void) async throws {
        for scene in store.scenes(project) {
            guard let take = scene.take, take.isOutdated == true else { continue }
            status("Rendering \(scene.name)")
            let editor = try await takes.editor(take.session)
            let output = store.video(of: take, scene: scene, in: project)
            // Cleared first, so an edit made while this renders marks it outdated again.
            try update(scene.id) { $0.isOutdated = false }
            do {
                try await editor.render(to: output)
            } catch {
                try update(scene.id) { $0.isOutdated = true }
                throw error
            }
            let duration = try await AVURLAsset(url: output).load(.duration).seconds
            try update(scene.id) {
                $0.duration = duration
                $0.renderedAt = Date()
            }
        }
    }

    func export(status: (String) -> Void) async throws -> URL {
        try await renderOutdated(status: status)
        status("Joining the scenes")
        let folder = store.exports(project)
        let output = folder.appendingPathComponent("video-\(store.exportedVideos(project).count + 1).mp4")
        try await VideoStitcher.export(files().map(\.1), to: output)
        return output
    }

    private func update(_ sceneID: String, _ change: (inout SceneTake) -> Void) throws {
        guard var scene = store.scenes(project).first(where: { $0.id == sceneID }),
              let index = scene.chosen, scene.takes.indices.contains(index) else { return }
        change(&scene.takes[index])
        try store.save(scene, in: project)
    }
}

extension SessionFolder {
    /// A recording in Movies/Aura, by its folder name.
    static func recorded(_ id: String) throws -> SessionFolder {
        guard let folder = existingSessions().first(where: { $0.id == id }) else {
            throw TakeError.unreadable("the recording \(id) is no longer in Movies/Aura")
        }
        return folder
    }
}
