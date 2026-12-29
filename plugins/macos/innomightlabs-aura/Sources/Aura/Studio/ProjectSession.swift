import AgentKit
import Combine
import Foundation

/// One project's conversation: what was said, the agent behind it, and its tools.
@MainActor
final class ProjectSession: ObservableObject {
    @Published private(set) var project: StudioProject
    @Published private(set) var items: [ChatItem]
    @Published private(set) var isWorking = false
    /// Something outside Aura's tools the agent wants to do.
    @Published private(set) var permission: PermissionRequest?

    let toolbox: StudioToolbox

    private let store: ProjectStore
    private let backend: () -> (any AgentBackend)?
    private let changed: (StudioProject) -> Void
    private var agent: (any AgentSession)?
    private var server: MCPServer?
    private var turn: Task<Void, Never>?
    private var toolboxChanges: AnyCancellable?

    static let instructions: String = Bundle.main.url(forResource: "director", withExtension: "md")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""

    init(
        project: StudioProject, store: ProjectStore, backend: @escaping () -> (any AgentBackend)?,
        makeToolbox: (@escaping () -> StudioProject) -> StudioToolbox,
        changed: @escaping (StudioProject) -> Void
    ) {
        self.project = project
        self.store = store
        self.backend = backend
        self.changed = changed
        items = store.messages(project.id)
        let latest = Latest(project)
        self.latest = latest
        toolbox = makeToolbox { latest.value }
        toolbox.onProjectChange = { [weak self] change in self?.update(change) }
        toolbox.onVideo = { [weak self] video, title in
            self?.append(.video(file: video.file.path, take: video.take, title: title))
            self?.save()
        }
        toolboxChanges = toolbox.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
    }

    /// The project as the tools see it, always current.
    private final class Latest {
        var value: StudioProject
        init(_ value: StudioProject) { self.value = value }
    }
    private let latest: Latest

    func rename(_ title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { update { $0.title = trimmed } }
    }

    func send(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isWorking else { return }
        if items.isEmpty && project.title == StudioModel.untitled {
            rename(String(text.prefix(48)))
        }
        append(.user(text))
        update { $0.updatedAt = Date() }
        isWorking = true
        turn = Task {
            await run(text)
            isWorking = false
            permission = nil
            save()
        }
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
            let mcp = MCPProtocol(tools: toolbox.tools, instructions: Self.instructions)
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
            if case .agent(let said)? = items.last?.content {
                items[items.count - 1].content = .agent(said + chunk)
            } else {
                append(.agent(chunk))
            }
        case .tool(let activity):
            record(activity)
        case .permission(let request):
            // Aura's own tools are what the person asked for; anything else is theirs to decide.
            if let tool = request.tool, tool.server == "aura", toolbox.tools.contains(where: { $0.name == tool.name }),
               let allow = request.options.first(where: { $0.kind == "allow_once" }) {
                await request.respond(allow.id)
            } else {
                permission = request
            }
        case .thought, .plan, .finished:
            break
        }
    }

    private func record(_ activity: ToolActivity) {
        if let index = items.lastIndex(where: {
            if case .activity(activity.id, _, _) = $0.content { true } else { false }
        }), case .activity(_, let title, let status) = items[index].content {
            items[index].content = .activity(
                toolID: activity.id, title: activity.title ?? title, status: activity.status ?? status)
        } else {
            append(.activity(toolID: activity.id, title: activity.title ?? "Working",
                             status: activity.status ?? "pending"))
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
