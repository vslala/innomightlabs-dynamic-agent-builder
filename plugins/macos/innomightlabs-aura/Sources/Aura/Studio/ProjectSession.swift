import AgentKit
import AppKit
import Combine

/// One project's conversation: what was said, the agent behind it, and its tools.
@MainActor
final class ProjectSession: ObservableObject {
    @Published private(set) var project: StudioProject
    @Published private(set) var items: [ChatItem]
    @Published private(set) var isWorking = false
    /// Something outside Aura's tools the agent wants to do.
    @Published private(set) var permission: PermissionRequest?
    @Published private(set) var scenes: [VideoScene]
    /// The scene in the editor; nil shows the whole video.
    @Published var selectedScene: String?
    @Published var tab = InspectorTab.activity
    /// Choices made on a question card and not yet sent.
    @Published var drafts: [UUID: [String: QuestionSet.Answer]] = [:]
    /// Files chosen and not yet sent.
    @Published private(set) var attaching: [String] = []
    @Published private(set) var attachProblem: String?
    @Published private(set) var exporting = false
    @Published private(set) var importing = false

    let toolbox: StudioToolbox
    let takes: TakeLibrary
    let store: ProjectStore
    let timeline: SharedTimeline
    /// The whole video's recording, once a scene has been recorded.
    @Published private(set) var wholeRecording: String?
    @Published private(set) var timelineProblem: String?
    private var subscriptions: Set<AnyCancellable> = []

    private let backend: () -> (any AgentBackend)?
    private let changed: (StudioProject) -> Void
    private let openRecording: (SessionFolder) -> Void
    private var agent: (any AgentSession)?
    private var server: MCPServer?
    private var turn: Task<Void, Never>?
    /// Something happened since the agent last spoke.
    private var startsNewMessage = false
    /// Which part of its scene's script each line of an open recording came from.
    private var narrationSlots: [String: [UUID: SceneScript.Slot]] = [:]
    private var toolboxChanges: AnyCancellable?

    static let instructions: String = Bundle.main.url(forResource: "director", withExtension: "md")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""

    init(
        project: StudioProject, store: ProjectStore, takes: TakeLibrary, backend: @escaping () -> (any AgentBackend)?,
        makeToolbox: (@escaping () -> StudioProject, SharedTimeline) -> StudioToolbox,
        openRecording: @escaping (SessionFolder) -> Void = { _ in },
        changed: @escaping (StudioProject) -> Void
    ) {
        self.project = project
        self.store = store
        self.takes = takes
        self.backend = backend
        scenes = store.scenes(project.id)
        self.changed = changed
        self.openRecording = openRecording
        items = store.messages(project.id)
        let latest = Latest(project)
        self.latest = latest
        timeline = SharedTimeline(store: store, takes: takes) { latest.value }
        wholeRecording = timeline.recording
        toolbox = makeToolbox({ latest.value }, timeline)
        toolbox.onProjectChange = { [weak self] change in self?.update(change) }
        toolbox.onScenesChanged = { [weak self] scene in self?.refreshScenes(show: scene) }
        toolbox.onExport = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
        toolbox.onQuestions = { [weak self] questions in
            self?.append(.questions(questions))
            // What the agent says after asking belongs below the card.
            self?.startsNewMessage = true
            self?.save()
        }
        toolbox.hasAsked = { [weak self] in
            self?.items.contains { if case .questions = $0.content { true } else { false } } ?? false
        }
        takes.claim(for: self) { [timeline] in timeline.sessions }
        takes.opened.sink { [weak self] in self?.opened($0.session, $0.narration) }.store(in: &subscriptions)
        takes.edited.sink { [weak self] in self?.edited($0.session, $0.narration) }.store(in: &subscriptions)
        // Recordings a window opened before this project did.
        for review in takes.loaded { opened(review.folder.id, review.document?.narration ?? []) }
        toolboxChanges = toolbox.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
    }

    // MARK: - Scenes

    var shownScene: VideoScene? { scenes.first { $0.id == selectedScene } }

    /// The editor on screen, which keys and scrolling go to.
    var shownReview: ReviewViewModel? {
        (shownScene?.take?.session ?? wholeRecording).flatMap(takes.existing)
    }

    /// Brings the whole video up to date with the scenes.
    func syncTimeline() async {
        do {
            wholeRecording = try await timeline.sync()
            timelineProblem = nil
        } catch {
            timelineProblem = error.localizedDescription
        }
    }

    func refreshScenes(show: String? = nil) {
        scenes = store.scenes(project.id)
        if let show { selectedScene = show }
        if shownScene == nil { selectedScene = nil }
        if wholeRecording != nil { timeline.schedule() }
    }

    /// The person's recordings that are not already part of this project, newest first.
    var recordingsToAdd: [SessionFolder] {
        let used = timeline.sessions.union(scenes.flatMap { $0.takes.map(\.session) })
        return Array(SessionFolder.existingSessions(in: takes.directory).lazy.filter { !used.contains($0.id) }.prefix(15))
    }

    /// Makes one of their recordings the next scene.
    func addRecording(_ source: SessionFolder) {
        guard !importing, !toolbox.isBusy else { return }
        importing = true
        let entry = toolbox.log.start("Add your recording")
        Task {
            do {
                let scene = try await RecordingImport(store: store, project: project.id, takes: takes)
                    .add(source) { toolbox.log.update(entry, detail: $0) }
                toolbox.log.finish(entry, failed: false, result: "Added as a scene.")
                refreshScenes(show: scene)
            } catch {
                toolbox.log.finish(entry, failed: true, result: error.localizedDescription)
            }
            importing = false
        }
    }

    /// Opens the editor window on a scene, or on the whole video.
    func openInEditor(_ scene: VideoScene? = nil) {
        Task {
            if scene == nil { await syncTimeline() }
            guard let recording = scene == nil ? wholeRecording : scene?.take?.session,
                  let folder = try? SessionFolder.recorded(recording, in: takes.directory) else { return }
            openRecording(folder)
        }
    }

    /// Makes an earlier recording of a scene the one in the video.
    func choose(take index: Int, of scene: VideoScene) {
        var scene = scene
        scene.chosen = index
        try? store.save(scene, in: project.id)
        if let script = scene.take?.script { try? store.saveScript(script, of: scene, in: project.id) }
        refreshScenes()
    }

    func export() {
        guard !exporting, !toolbox.isBusy else { return }
        exporting = true
        let entry = toolbox.log.start("Export video")
        Task {
            do {
                let output = try await timeline.export { toolbox.log.update(entry, detail: $0) }
                toolbox.log.finish(entry, failed: false, result: "Exported \(output.lastPathComponent).")
                NSWorkspace.shared.activateFileViewerSelecting([output])
            } catch {
                toolbox.log.finish(entry, failed: true, result: error.localizedDescription)
            }
            exporting = false
            refreshScenes()
        }
    }

    /// The scenes whose video is made from this recording.
    private func scenes(showing session: String) -> [VideoScene] {
        store.scenes(project.id).filter { $0.take?.session == session }
    }

    private func script(of scene: VideoScene) -> SceneScript? {
        scene.take?.script ?? store.script(of: scene, in: project.id)
    }

    private func opened(_ session: String, _ lines: [NarrationLine]) {
        guard let scene = scenes(showing: session).first else { return }
        narrationSlots[session] = script(of: scene)?.slots(of: lines)
    }

    private func edited(_ session: String, _ lines: [NarrationLine]) {
        if timeline.sessions.contains(session) { timeline.schedule() }
        for var scene in scenes(showing: session) {
            guard let index = scene.chosen else { continue }
            if let slots = narrationSlots[session], let current = script(of: scene) {
                let updated = current.updating(slots, from: lines)
                if updated != current {
                    scene.takes[index].script = updated
                    try? store.saveScript(updated, of: scene, in: project.id)
                }
            }
            try? store.save(scene, in: project.id)
        }
        scenes = store.scenes(project.id)
    }

    /// The project as the tools see it, always current.
    private final class Latest {
        var value: StudioProject
        init(_ value: StudioProject) { self.value = value }
    }
    private let latest: Latest

    func browserPreferenceChanged() {
        guard !isWorking else { return }
        Task { await toolbox.browserPreferenceChanged() }
    }

    func rename(_ title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { update { $0.title = trimmed } }
    }

    /// Copies files into the project; they go with the next message.
    func attach(_ files: [URL]) {
        attachProblem = nil
        for file in files {
            let scoped = file.startAccessingSecurityScopedResource()
            defer { if scoped { file.stopAccessingSecurityScopedResource() } }
            do {
                attaching.append(try store.attach(file, to: project.id))
            } catch {
                attachProblem = error.localizedDescription
            }
        }
    }

    func removeAttachment(_ name: String) {
        attaching.removeAll { $0 == name }
        store.removeAttachment(name, from: project.id)
    }

    func send(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attaching.isEmpty, !isWorking else { return }
        if items.isEmpty && project.title == StudioModel.untitled {
            rename(String((text.isEmpty ? attaching[0] : text).prefix(48)))
        }
        closeQuestions()
        let files = takeAttachments()
        if !text.isEmpty { append(.user(text)) }
        deliver(text.isEmpty ? "Here are files for the video." : text, attached: files)
    }

    private func takeAttachments() -> [String] {
        let files = attaching
        attaching = []
        attachProblem = nil
        if !files.isEmpty { append(.attached(files)) }
        return files
    }

    /// Sends a card's answers to the agent. The card itself shows them; no message is added.
    func answerQuestions(_ id: UUID, _ answers: [String: QuestionSet.Answer]) {
        guard !isWorking, let index = items.lastIndex(where: { $0.id == id }),
              case .questions(var asked) = items[index].content, !asked.isClosed else { return }
        asked.answers = answers
        asked.isClosed = true
        items[index].content = .questions(asked)
        drafts[id] = nil
        let files = takeAttachments()
        save()
        deliver(asked.reply, attached: files)
    }

    /// Questions left unanswered are overtaken by what the person says next.
    private func closeQuestions() {
        for index in items.indices {
            guard case .questions(var asked) = items[index].content, !asked.isClosed else { continue }
            asked.isClosed = true
            items[index].content = .questions(asked)
            drafts[items[index].id] = nil
        }
    }

    private func deliver(_ text: String, attached: [String]) {
        update { $0.updatedAt = Date() }
        isWorking = true
        turn = Task {
            let before = scenes
            await run(prompt(for: text, attached: attached))
            await toolbox.turnEnded()
            // The video changed: offer it in the editor, where the person can carry on.
            if scenes != before, scenes.contains(where: { $0.take != nil }) {
                await syncTimeline()
                append(.editorLink)
            }
            isWorking = false
            permission = nil
            save()
        }
    }

    /// What the agent is told: the message, files sent with it, and the scene on screen, which is what
    /// "this scene" means.
    private func prompt(for text: String, attached: [String]) -> String {
        var notes: [String] = []
        if !attached.isEmpty {
            let files = attached.map { "“\($0)” at \(store.attachmentPath($0, in: project.id))" }.joined(separator: ", ")
            notes.append("[Aura: the person attached \(files). Read them before you ask or plan.]")
        }
        if let scene = shownScene {
            notes.append("[Aura: the person has scene \(scene.order), “\(scene.name)” (id \(scene.id)), open.]")
        }
        return ([text] + notes).joined(separator: "\n\n")
    }

    func stop() async {
        await agent?.cancel()
        await toolbox.shutdown()
        turn?.cancel()
    }

    func answer(_ optionID: String?) {
        guard let request = permission else { return }
        permission = nil
        Task { await request.respond(optionID) }
    }

    /// The project is closing: the agent process, its tools and the browser end.
    func close() async {
        await stop()
        await agent?.close()
        agent = nil
        server?.stop()
        server = nil
        subscriptions = []
        takes.unclaim(self)
    }

    private func run(_ text: String) async {
        do {
            let agent = try await openAgent()
            for try await event in agent.send(AgentPrompt(text)) {
                await handle(event)
            }
        } catch is CancellationError {
            append(.notice("Stopped."))
        } catch {
            append(.notice(error.localizedDescription))
            // A broken agent process is replaced on the next message.
            await agent?.close()
            agent = nil
        }
    }

    private func openAgent() async throws -> any AgentSession {
        if let agent { return agent }
        guard let backend = backend() else { throw AgentError.notInstalled }
        if server == nil {
            let mcp = MCPProtocol(tools: toolbox.tools, instructions: Self.instructions) { [toolbox] in
                toolbox.observe($0, $1)
            }
            server = try MCPServer { await mcp.reply(to: $0) }
        }
        var request = SessionRequest(
            workspace: store.workspace(project.id), mcpServers: [server!.bridge],
            instructions: Self.instructions, resuming: project.agentSession
        )
        try FileManager.default.createDirectory(at: request.workspace, withIntermediateDirectories: true)
        let opened: any AgentSession
        do {
            opened = try await backend.openSession(request)
        } catch where request.resuming != nil {
            // The agent no longer has that conversation; a new one can still use the project.
            request.resuming = nil
            opened = try await backend.openSession(request)
        }
        agent = opened
        update { $0.agentSession = opened.resumeToken }
        return opened
    }

    private func handle(_ event: AgentEvent) async {
        switch event {
        case .text(let chunk):
            if !startsNewMessage, case .agent(let said)? = items.last?.content {
                items[items.count - 1].content = .agent(said + chunk)
            } else {
                append(.agent(chunk))
            }
            startsNewMessage = false
        case .thought(let chunk):
            if !startsNewMessage, case .thought(let said)? = items.last?.content {
                items[items.count - 1].content = .thought(said + chunk)
            } else {
                append(.thought(chunk))
            }
            startsNewMessage = false
        case .permission(let request):
            // Aura's own tools are what the person asked for; anything else is theirs to decide.
            if let tool = request.tool, tool.server == "aura", toolbox.tools.contains(where: { $0.name == tool.name }),
               let allow = request.options.first(where: { $0.kind == "allow_once" }) {
                await request.respond(allow.id)
            } else {
                permission = request
            }
        // Aura's tools log themselves, with what they did. What the agent says after one is a new
        // message, not the rest of the sentence before it.
        case .tool:
            startsNewMessage = true
        case .plan, .finished:
            break
        }
    }

    private func append(_ content: ChatItem.Content) {
        items.append(ChatItem(content: content))
    }

    private func update(_ change: (inout StudioProject) -> Void) {
        change(&project)
        latest.value = project
        try? store.save(project)
        changed(project)
    }

    private func save() {
        try? store.save(items, for: project.id)
    }
}
