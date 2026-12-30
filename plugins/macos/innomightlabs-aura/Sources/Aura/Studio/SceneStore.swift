import AgentKit
import Foundation

/// One recording of a scene, rendered.
struct SceneTake: Codable, Equatable, Sendable {
    /// The recording it came from, in Movies/Aura, which edits change.
    var session: String
    /// The rendered video, relative to the scene's folder. Nil for the person's own recording,
    /// which is only rendered as part of the whole video.
    var file: String?
    /// The person's recording this is a copy of.
    var source: String?
    /// Changed by hand in the editor, which re-recording would lose.
    var handEdited: Bool?
    var duration: TimeInterval
    var createdAt = Date()
    /// What this take was recorded from, with any speech rewritten since.
    var script: SceneScript?
    /// The same for an animated scene, naming the asset versions it was drawn with.
    var animation: JSONValue?
}

/// One part of the video, recorded on its own so it can be redone without the rest.
struct VideoScene: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    /// 1-based place in the video.
    var order: Int
    var takes: [SceneTake] = []
    /// The take the video uses.
    var chosen: Int?

    var take: SceneTake? { chosen.flatMap { takes.indices.contains($0) ? takes[$0] : nil } }

    var folderName: String { String(format: "scene_%02d_%@", order, id) }
    var nextTakeFile: String { "videos/take-\(takes.count + 1).mp4" }

    mutating func add(_ take: SceneTake) {
        takes.append(take)
        chosen = takes.count - 1
    }
}

/// `project/scenes/scene_01_name/{scripts,videos}`, with a `scene.json` in each.
extension ProjectStore {
    func scenesFolder(_ project: UUID) -> URL { folder(project).appendingPathComponent("scenes", isDirectory: true) }
    /// Whole videos, all scenes joined.
    func exports(_ project: UUID) -> URL { folder(project).appendingPathComponent("videos", isDirectory: true) }

    func exportedVideos(_ project: UUID) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: exports(project), includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "mp4" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    func folder(of scene: VideoScene, in project: UUID) -> URL {
        scenesFolder(project).appendingPathComponent(scene.folderName, isDirectory: true)
    }

    func video(of take: SceneTake, scene: VideoScene, in project: UUID) -> URL? {
        take.file.map { folder(of: scene, in: project).appendingPathComponent($0) }
    }

    func scriptURL(of scene: VideoScene, in project: UUID) -> URL {
        folder(of: scene, in: project).appendingPathComponent("scripts/script.md")
    }

    func scenes(_ project: UUID) -> [VideoScene] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: scenesFolder(project), includingPropertiesForKeys: nil)) ?? []
        return folders
            .compactMap { try? Data(contentsOf: $0.appendingPathComponent("scene.json")) }
            .compactMap { try? JSONDecoder().decode(VideoScene.self, from: $0) }
            .sorted { $0.order < $1.order }
    }

    /// Writes the scene, moving its folder when its place or name changed.
    func save(_ scene: VideoScene, in project: UUID) throws {
        let target = folder(of: scene, in: project)
        if let current = scenes(project).first(where: { $0.id == scene.id }), current.folderName != scene.folderName {
            try FileManager.default.moveItem(at: folder(of: current, in: project), to: target)
        }
        try write(scene, in: project)
    }

    private func write(_ scene: VideoScene, in project: UUID) throws {
        let target = folder(of: scene, in: project)
        for sub in ["scripts", "videos"] {
            try FileManager.default.createDirectory(at: target.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        try JSONEncoder().encode(scene).write(to: target.appendingPathComponent("scene.json"), options: .atomic)
    }

    func delete(_ scene: VideoScene, in project: UUID) throws {
        try FileManager.default.removeItem(at: folder(of: scene, in: project))
        try renumber(scenes(project), in: project)
    }

    /// - Parameter ids: every scene, in the new order.
    func reorder(_ ids: [String], in project: UUID) throws {
        let current = scenes(project)
        guard Set(ids) == Set(current.map(\.id)), ids.count == current.count else {
            throw StoryboardError.invalid("Give every scene id once: \(current.map(\.id).joined(separator: ", ")).")
        }
        try renumber(ids.compactMap { id in current.first { $0.id == id } }, in: project)
    }

    func saveScript(_ script: SceneScript, of scene: VideoScene, in project: UUID) throws {
        let folder = folder(of: scene, in: project).appendingPathComponent("scripts", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(script).write(to: folder.appendingPathComponent("script.json"), options: .atomic)
        try Data(script.markdown(number: scene.order).utf8)
            .write(to: folder.appendingPathComponent("script.md"), options: .atomic)
    }

    func script(of scene: VideoScene, in project: UUID) -> SceneScript? {
        let url = folder(of: scene, in: project).appendingPathComponent("scripts/script.json")
        return (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(SceneScript.self, from: $0) }
    }

    func saveScript(animation script: StageScript, of scene: VideoScene, in project: UUID) throws {
        let folder = folder(of: scene, in: project).appendingPathComponent("scripts", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(script.json).write(to: folder.appendingPathComponent("animation.json"), options: .atomic)
        try Data(script.markdown(number: scene.order).utf8)
            .write(to: folder.appendingPathComponent("script.md"), options: .atomic)
    }

    func animation(of scene: VideoScene, in project: UUID) -> StageScript? {
        let url = folder(of: scene, in: project).appendingPathComponent("scripts/animation.json")
        guard let data = try? Data(contentsOf: url),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data) else { return nil }
        return try? StageScript(value)
    }

    private func renumber(_ ordered: [VideoScene], in project: UUID) throws {
        // Moved aside first, so two scenes swapping places never want the same folder.
        var moving: [(VideoScene, URL)] = []
        for (index, scene) in ordered.enumerated() where scene.order != index + 1 {
            let aside = scenesFolder(project).appendingPathComponent("moving-\(scene.id)", isDirectory: true)
            try FileManager.default.moveItem(at: folder(of: scene, in: project), to: aside)
            var moved = scene
            moved.order = index + 1
            moving.append((moved, aside))
        }
        for (scene, aside) in moving {
            try FileManager.default.moveItem(at: aside, to: folder(of: scene, in: project))
            try write(scene, in: project)
            if let script = script(of: scene, in: project) { try saveScript(script, of: scene, in: project) }
            if let animation = animation(of: scene, in: project) {
                try saveScript(animation: animation, of: scene, in: project)
            }
        }
    }
}
