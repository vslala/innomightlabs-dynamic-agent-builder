import AgentKit
import AppKit
import Combine

/// One project's conversation: what was said, the agent behind it, and its tools.
@MainActor
final class ProjectSession: ObservableObject {
    @Published private(set) var project: StudioProject
    @Published private(set) var items: [ChatItem]
    @Published private(set) var isWorking = false {
        didSet { if isWorking != oldValue { showsBrowser = nil } }
    }
    /// Something outside Aura's tools the agent wants to do.
    @Published private(set) var permission: PermissionRequest?
    @Published private(set) var scenes: [VideoScene]
    /// The scene last jumped to, highlighted in the panels.
    @Published var selectedScene: String?
    @Published var tab = InspectorTab.chat
    /// Whether the person asked for the browser or the video in the middle. Nil follows the agent:
    /// the browser while it works, the video otherwise.
    @Published var showsBrowser: Bool?
    /// What the agent's browser shows.
    lazy var live: LiveBrowser = {
        let live = LiveBrowser(file: store.liveView(project.id))
        live.onOpenChange = { [weak self] open in
            self?.browserIsOpen = open
            if !open { self?.showsBrowser = nil }
        }
        return live
    }()
    @Published private(set) var browserIsOpen = false

    /// Whether the browser has the middle of the studio: the person has it, or it is open and either
    /// they asked for it or the agent is at work.
    var isBrowsing: Bool {
        if case .takeOver = toolbox.request { return true }
        return browserIsOpen && (showsBrowser ?? isWorking)
    }
    /// Words to add to what is being written, such as a library asset picked to use.
    @Published var mentioned: String?
    /// Counts changes to the library, so the panel showing it reads it again.
    @Published private(set) var libraryRevision = 0
    var assets: AssetLibrary { takes.assets }
    /// Choices made on a question card and not yet sent.
    @Published var drafts: [UUID: [String: QuestionSet.Answer]] = [:]
    /// Files chosen and not yet sent.
    @Published private(set) var attaching: [String] = []
    @Published private(set) var attachProblem: String?
    /// Recordings being added as scenes.
    @Published private(set) var imports = 0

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
    private var agent: (any AgentSession)?
    private var agentID: String?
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
        changed: @escaping (StudioProject) -> Void
    ) {
        self.project = project
        self.store = store
        self.takes = takes
        self.backend = backend
        scenes = store.scenes(project.id)
        self.changed = changed
        items = store.messages(project.id)
        let latest = Latest(project)
        self.latest = latest
        timeline = SharedTimeline(store: store, takes: takes) { latest.value }
        wholeRecording = timeline.recording
        toolbox = makeToolbox({ latest.value }, timeline)
        toolbox.onProjectChange = { [weak self] change in self?.update(change) }
        toolbox.onScenesChanged = { [weak self] scene in self?.refreshScenes(show: scene) }
        toolbox.onExport = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
        toolbox.onLibraryChanged = { [weak self] in self?.libraryRevision += 1 }
        toolbox.onSignedIn = { [weak self] host in
            self?.append(.signedIn(host))
            self?.startsNewMessage = true
            self?.save()
        }
        toolbox.$request.dropFirst().sink { request in
            if request != nil { NSApp.requestUserAttention(.informationalRequest) }
        }.store(in: &subscriptions)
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

    var importing: Bool { imports > 0 }

    /// The editor on the whole video, which is what is on screen and what keys and scrolling go to.
    var review: ReviewViewModel? { wholeRecording.flatMap(takes.review) }

    /// Brings the whole video up to date with the scenes.
    func syncTimeline() async {
        do {
            wholeRecording = try await timeline.sync()
            timelineProblem = nil
        } catch {
            timelineProblem = error.localizedDescription
        }
        guard let review else { return }
        review.onAgentPrompt = { [weak self] in self?.send($0) }
        let folder = store.exports(project.id)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        review.exportDestination = folder.appendingPathComponent(project.title.replacingOccurrences(of: "/", with: "-"))
    }

    func refreshScenes(show: String? = nil) {
        scenes = store.scenes(project.id)
        if let show { selectedScene = show }
        if wholeRecording != nil { timeline.schedule() }
    }

    /// Where each scene begins on the video, for the strip above the timeline.
    func jump(to scene: VideoScene) {
        selectedScene = scene.id
        guard let review, let place = timeline.places.first(where: { $0.scene == scene.id }),
              let time = review.projection.nearestCompositionTime(forSource: Stamp(place.span.start)) else { return }
        Task { await review.seek(to: Timeline.time(seconds: time.seconds), exact: true) }
    }

    /// Makes one of their recordings the next scene.
    func addRecording(_ source: SessionFolder) {
        imports += 1
        let entry = toolbox.log.start("Add your recording")
        Task {
            do {
                try await RecordingImport(store: store, project: project.id, takes: takes).add(source, added: { scene in
                    refreshScenes(show: scene)
                    await syncTimeline()
                }, status: { toolbox.log.update(entry, detail: $0) })
                toolbox.log.finish(entry, failed: false, result: "Added as a scene.")
            } catch {
                toolbox.log.finish(entry, failed: true, result: error.localizedDescription)
            }
            // Again, now that what was said is written down.
            await syncTimeline()
            imports -= 1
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

    /// The person takes the agent's browser for themselves.
    func takeOver() {
        Task { await toolbox.takeOver() }
    }

    func rename(_ title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { update { $0.title = trimmed } }
    }

    /// Copies files into the project; they go with the next message.
    func mention(_ words: String) {
        mentioned = words
        tab = .chat
    }

    func attach(_ files: [URL]) {
        attachProblem = nil
        for file in files {
            let scoped = file.startAccessingSecurityScopedResource()
            defer { if scoped { file.stopAccessingSecurityScopedResource() } }
            do {
                attaching.append(try store.attach(file, to: project.id))
                // A sound they give a project is theirs to use in any of them.
                if SoundLibrary.extensions.contains(file.pathExtension.lowercased()) { try takes.sounds.add(file) }
                if file.pathExtension.lowercased() == "vrm" { try takes.assets.addModel(file) }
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
            // What the person changed by hand is picked up first, as theirs.
            await syncTimeline()
            await run(prompt(for: text, attached: attached))
            await followUpJobs()
            await toolbox.turnEnded()
            await syncTimeline()
            isWorking = false
            permission = nil
            save()
        }
    }

    /// An agent may end its turn while a render or export is still going. It is told when that
    /// ends, so it can finish the work rather than leave it to the person to ask.
    private func followUpJobs() async {
        for _ in 0..<8 {
            let running = toolbox.runningJobs
            guard !running.isEmpty, !Task.isCancelled, !hasOpenQuestions else { return }
            let outcomes = await toolbox.outcomes(of: running)
            guard !Task.isCancelled, !outcomes.isEmpty else { return }
            startsNewMessage = true
            await run("[Aura: what you left running has ended.\n\(outcomes)\nCarry on if anything is left to do; "
                      + "otherwise tell them briefly.]")
        }
    }

    private var hasOpenQuestions: Bool {
        items.contains { if case .questions(let asked) = $0.content { !asked.isClosed } else { false } }
    }

    /// What the agent is told: the message, files sent with it, and where the person is on the video,
    /// which is what "this" means.
    private func prompt(for text: String, attached: [String]) -> String {
        var notes: [String] = []
        if !attached.isEmpty {
            let files = attached.map { "“\($0)” at \(store.attachmentPath($0, in: project.id))" }.joined(separator: ", ")
            notes.append("[Aura: the person attached \(files). Read them before you ask or plan.]")
        }
        if let place = viewNote() { notes.append(place) }
        return ([text] + notes).joined(separator: "\n\n")
    }

    private func viewNote() -> String? {
        guard let review else { return nil }
        let playhead = review.playheadSourceTime
        var note = String(format: "their playhead is at %.1f s", playhead)
        if let place = timeline.places.first(where: { $0.span.contains(playhead) }) {
            note += " in scene “\(place.name)” (id \(place.scene))"
        }
        if let selection = review.selection {
            note += String(format: "; they have selected %.1f to %.1f s", selection.start.seconds, selection.end.seconds)
        }
        return "[Aura: \(note).]"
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

    /// The session with the agent chosen in settings, which may have changed since the last message.
    private func openAgent() async throws -> any AgentSession {
        guard let backend = backend() else { throw AgentError.notInstalled }
        if let agent, agentID == backend.id { return agent }
        await agent?.close()
        agent = nil
        let opened: any AgentSession
        if let textual = backend as? any TextAgent {
            opened = openTextAgent(textual)
        } else {
            opened = try await openToolAgent(backend)
        }
        agent = opened
        agentID = backend.id
        if let token = opened.resumeToken { update { $0.agentSession = token } }
        return opened
    }

    private func toolProtocol() -> MCPProtocol {
        MCPProtocol(tools: toolbox.tools, instructions: Self.instructions) { [toolbox] in
            toolbox.observe($0, $1)
        }
    }

    /// An agent that only exchanges text, given Aura's tools that way.
    private func openTextAgent(_ backend: any TextAgent) -> any AgentSession {
        TextToolSession(
            chat: backend.chat, tools: toolProtocol(), instructions: Self.instructions,
            conversation: project.agentSession
        ) { [toolbox] in
            let running = toolbox.runningJobs
            return running.isEmpty ? nil : await toolbox.outcomes(of: running)
        }
    }

    /// An agent that works with Aura's tools, served to it over MCP.
    private func openToolAgent(_ backend: any AgentBackend) async throws -> any AgentSession {
        if server == nil {
            let mcp = toolProtocol()
            server = try MCPServer { await mcp.reply(to: $0) }
        }
        var request = SessionRequest(
            workspace: store.workspace(project.id), mcpServers: [server!.bridge],
            instructions: Self.instructions, resuming: project.agentSession
        )
        try FileManager.default.createDirectory(at: request.workspace, withIntermediateDirectories: true)
        do {
            return try await backend.openSession(request)
        } catch where request.resuming != nil {
            // The agent no longer has that conversation; a new one can still use the project.
            request.resuming = nil
            return try await backend.openSession(request)
        }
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
            if let tool = request.tool, tool.server == "aura", toolbox.tool(named: tool.name) != nil,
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
