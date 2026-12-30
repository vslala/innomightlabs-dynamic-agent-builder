import Foundation

/// A project's whole video as one recording the person opens in the editor, kept saying the same
/// thing as its scenes. The person edits the whole; the agent edits and records scenes.
///
/// `timeline.json` remembers what both sides last agreed on, so a sync can tell which of them
/// changed. Edits made to the whole go into the scenes first; then anything the scenes changed is
/// joined again. The whole video's own record is therefore only ever derived.
@MainActor
final class SharedTimeline {
    private struct State: Codable {
        struct Part: Codable, Equatable {
            var scene: String
            var name: String
            var session: String
            var offset: TimeInterval
            var duration: TimeInterval
            /// The scene's edit as last agreed.
            var edit: SessionEdit
        }

        var recording: String
        var parts: [Part]
        /// The whole video's edit as last agreed.
        var edit: SessionEdit
    }

    let takes: TakeLibrary
    private let store: ProjectStore
    private let project: () -> StudioProject
    private var last: Task<String?, any Error>?
    private var scheduled: Task<Void, Never>?
    /// What changes on the whole video now is the agent's doing, not the person's.
    private var agentIsEditing = false

    init(store: ProjectStore, takes: TakeLibrary, project: @escaping () -> StudioProject) {
        self.store = store
        self.takes = takes
        self.project = project
    }

    /// The whole video's recording, once there is one.
    var recording: String? { state()?.recording }

    /// Where each scene sits on the whole video, as last synced.
    var places: [(scene: String, name: String, span: TimeSpan)] {
        (state()?.parts ?? []).map {
            ($0.scene, $0.name, TimeSpan(start: $0.offset, end: $0.offset + $0.duration))
        }
    }

    /// The recordings this keeps in step: the whole and the scenes'.
    var sessions: Set<String> {
        let takes = store.scenes(project().id).compactMap(\.take?.session)
        return Set(takes + (state().map { [$0.recording] + $0.parts.map(\.session) } ?? []))
    }

    /// Brings the whole video and the scenes into step.
    /// - Returns: the whole video's recording, or nil while no scene has been recorded.
    @discardableResult
    func sync() async throws -> String? {
        let previous = last
        let next = Task {
            _ = await previous?.result
            return try await reconcile()
        }
        last = next
        return try await next.value
    }

    /// The editor on the whole video, up to date with the scenes.
    func editor() async throws -> TakeEditor {
        guard let recording = try await sync() else { throw TakeError.unreadable("there is no video yet") }
        return try await takes.editor(recording)
    }

    /// Makes the agent's edits, which are kept apart from the person's own: re-recording a scene
    /// loses those, so the agent has to ask first.
    func agentEdit(_ edit: (TakeEditor) async throws -> [String]) async throws -> [String] {
        let editor = try await editor()
        agentIsEditing = true
        defer { agentIsEditing = false }
        let problems = try await edit(editor)
        try await sync()
        return problems
    }

    /// Syncs shortly, once edits stop arriving.
    func schedule() {
        scheduled?.cancel()
        scheduled = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            _ = try? await sync()
        }
    }

    /// Renders the whole video as the editor shows it.
    func export(status: (String) -> Void) async throws -> URL {
        status("Putting the scenes together")
        guard let recording = try await sync() else { throw TakeError.export("no scene has been recorded yet") }
        let length = store.scenes(project().id).compactMap { $0.take?.duration }.reduce(0, +)
        try DiskSpace.require(seconds: length, at: DiskSpace.bytesPerExportedSecond, on: store.root)
        status("Rendering the video")
        let exported = store.exportedVideos(project().id).count
        let output = store.exports(project().id).appendingPathComponent("video-\(exported + 1).mp4")
        try await takes.editor(recording).render(to: output)
        return output
    }

    // MARK: - Reconciling

    private struct Current {
        var scene: VideoScene
        var session: String
        var editor: TakeEditor
        var edit: SessionEdit
    }

    private func reconcile() async throws -> String? {
        var saved = state()
        var whole: TakeEditor?
        if let recording = saved?.recording {
            whole = try? await takes.editor(recording)
            // Deleted from the editor: it is made again.
            if whole == nil { saved = nil }
        }

        let current = try await scenes()
        var changed = current.contains { item in
            guard let part = saved?.parts.first(where: { $0.session == item.session }) else { return true }
            return part.edit != item.edit
        }
        if var agreed = saved, let edit = whole?.review.document, edit != agreed.edit, let folder = whole?.review.folder {
            let changed = try await push(edit, into: &agreed, from: folder)
            if !agentIsEditing { markHandEdited(changed) }
            agreed.edit = edit
            try write(agreed)
            saved = agreed
        }
        guard !current.isEmpty else { return nil }
        // Pushing changed some scenes; read them as they are now.
        let scenes = try await scenes()

        var offset: TimeInterval = 0
        let parts = scenes.map { item in
            let part = State.Part(
                scene: item.scene.id, name: item.scene.name, session: item.session, offset: offset,
                duration: item.edit.recordingDuration, edit: item.edit)
            offset += item.edit.recordingDuration
            return part
        }
        let layout = { (parts: [State.Part]) in parts.map { "\($0.scene) \($0.name) \($0.session) \($0.offset)" } }
        let moved = saved.map { layout($0.parts) != layout(parts) } ?? true
        changed = changed || moved
        guard changed else {
            // Captions follow narration scene by scene; the whole picks them up.
            if let review = whole?.review, let document = review.document {
                review.adopt(document, transcript: WholeTimeline.join(timeline(scenes, parts)).transcript)
            }
            return saved?.recording
        }

        var (edit, transcript) = WholeTimeline.join(timeline(scenes, parts))
        let folder = try saved.map { try SessionFolder.recorded($0.recording, in: takes.directory) }
            ?? SessionFolder.make(date: Date(), suffix: SessionFolder.randomSuffix(), baseDirectory: takes.directory)
        edit.name = whole?.review.document?.name ?? project().title

        if !moved, let review = whole?.review {
            for item in scenes {
                try WholeRecording.shareClips(of: item.edit, from: item.editor.review.folder, to: folder)
            }
            review.adopt(edit, transcript: transcript)
            review.store?.flush()
        } else {
            let showing = takes.existing(folder.id)
            showing?.unload()
            let written = Result {
                try WholeRecording.write(zip(scenes, parts).map { item, part in
                    WholeRecording.Part(
                        title: item.scene.name, offset: part.offset, folder: item.editor.review.folder,
                        probes: item.editor.review.probes, edit: item.edit)
                }, edit: edit, transcript: transcript, to: folder)
            }
            // Whoever was showing it gets it back, even if writing failed.
            await showing?.load()
            try written.get()
        }
        let opened = try await takes.editor(folder.id).review.document ?? edit
        try write(State(recording: folder.id, parts: parts, edit: opened))
        return folder.id
    }

    /// The scenes that have a video, as their editors have them now.
    private func scenes() async throws -> [Current] {
        var result: [Current] = []
        for scene in store.scenes(project().id) {
            guard let session = scene.take?.session, let editor = try? await takes.editor(session),
                  let recordings = editor.review.store else { continue }
            // So the recorder's list of recordings says what each one is.
            recordings.repair {
                guard $0.name == nil else { return false }
                $0.name = "\(self.project().title) · Scene \(scene.order): \(scene.name)"
                return true
            }
            recordings.flush()
            result.append(Current(scene: scene, session: session, editor: editor, edit: recordings.document))
        }
        return result
    }

    /// Hands each scene what was changed on its stretch of the whole video.
    private func push(_ edit: SessionEdit, into state: inout State, from folder: SessionFolder) async throws -> Set<String> {
        var changed: Set<String> = []
        var editors: [TakeEditor?] = []
        for part in state.parts { editors.append(try? await takes.editor(part.session)) }
        let scenes = zip(state.parts, editors).map { part, editor in
            WholeTimeline.Scene(offset: part.offset, edit: part.edit, transcript: editor?.review.transcript)
        }
        for (index, editor) in editors.enumerated() {
            guard let editor, let recordings = editor.review.store else { continue }
            let updated = WholeTimeline.apply(
                WholeTimeline.part(index, of: edit, scenes: scenes),
                since: WholeTimeline.part(index, of: state.edit, scenes: scenes), to: recordings.document)
            guard updated != recordings.document else { continue }
            // Word timings are measured, not something the person changed.
            let edited = updated.withoutWordTimes != recordings.document.withoutWordTimes
            try WholeRecording.shareClips(of: updated, from: folder, to: editor.review.folder)
            recordings.replace(updated)
            recordings.flush()
            state.parts[index].edit = updated
            if edited { changed.insert(state.parts[index].scene) }
        }
        return changed
    }

    private func markHandEdited(_ ids: Set<String>) {
        for var scene in store.scenes(project().id) where ids.contains(scene.id) {
            guard let index = scene.chosen else { continue }
            scene.takes[index].handEdited = true
            try? store.save(scene, in: project().id)
        }
    }

    private func timeline(_ scenes: [Current], _ parts: [State.Part]) -> [WholeTimeline.Scene] {
        zip(scenes, parts).map { item, part in
            WholeTimeline.Scene(
                offset: part.offset, edit: item.edit, transcript: item.editor.review.transcript,
                hasScreen: item.editor.review.probes.contains { $0.kind == .screen },
                hasCamera: item.editor.review.probes.contains { $0.kind == .camera })
        }
    }

    // MARK: - State

    private var file: URL { store.folder(project().id).appendingPathComponent("timeline.json") }

    private func state() -> State? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(State.self, from: $0) }
    }

    private func write(_ state: State) throws {
        try JSONEncoder().encode(state).write(to: file, options: .atomic)
    }
}
