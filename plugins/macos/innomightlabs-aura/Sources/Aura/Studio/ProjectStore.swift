import Foundation

/// One video the person is making, and the conversation about it.
struct StudioProject: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var title: String
    var createdAt = Date()
    var updatedAt = Date()
    /// The agent's own session, so reopening the project continues the conversation.
    var agentSession: String?
    /// Sites the agent has visited while exploring: the only ones a take may visit.
    var visitedOrigins: [String] = []
}

struct ChatItem: Identifiable, Codable, Equatable, Sendable {
    enum Content: Codable, Equatable, Sendable {
        case user(String)
        case agent(String)
        /// The agent's reasoning, when it shares it.
        case thought(String)
        case questions(QuestionSet)
        /// Files sent with a message.
        case attached([String])
        case notice(String)
        /// A site the agent's browser was signed into with the saved sign-in.
        case signedIn(String)
    }

    var id = UUID()
    var content: Content
}

/// Projects on disk: a folder each, under Movies/Aura so videos are where videos go.
struct ProjectStore: Sendable {
    let root: URL

    init(root: URL = ProjectStore.defaultRoot) {
        self.root = root
    }

    static var defaultRoot: URL {
        FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Aura/Projects", isDirectory: true)
    }

    func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    /// The agent's working directory.
    func workspace(_ id: UUID) -> URL { folder(id).appendingPathComponent("workspace", isDirectory: true) }
    /// The browser's cookies and storage for this project's sites.
    func browserProfile(_ id: UUID) -> URL { folder(id).appendingPathComponent("browser-profile", isDirectory: true) }
    func narrationCache(_ id: UUID) -> URL { folder(id).appendingPathComponent("narration", isDirectory: true) }
    private func chat(_ id: UUID) -> URL { folder(id).appendingPathComponent("chat.json") }
    private func record(_ id: UUID) -> URL { folder(id).appendingPathComponent("project.json") }

    func list() -> [StudioProject] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return folders
            .compactMap { try? Data(contentsOf: $0.appendingPathComponent("project.json")) }
            .compactMap { try? JSONDecoder().decode(StudioProject.self, from: $0) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    func create(title: String) throws -> StudioProject {
        let project = StudioProject(title: title)
        try FileManager.default.createDirectory(at: workspace(project.id), withIntermediateDirectories: true)
        try save(project)
        return project
    }

    func save(_ project: StudioProject) throws {
        try FileManager.default.createDirectory(at: folder(project.id), withIntermediateDirectories: true)
        try JSONEncoder().encode(project).write(to: record(project.id), options: .atomic)
    }

    /// The recordings a project made or copied, which are its own to delete, and the person's
    /// recordings it was made from.
    func recordings(of project: UUID) -> (copies: Set<String>, takes: Set<String>, sources: Set<String>) {
        struct Timeline: Decodable { let recording: String }
        let joined = (try? Data(contentsOf: folder(project).appendingPathComponent("timeline.json")))
            .flatMap { try? JSONDecoder().decode(Timeline.self, from: $0) }?.recording
        let all = scenes(project).flatMap(\.takes)
        return (
            Set(all.filter { $0.source != nil }.map(\.session) + (joined.map { [$0] } ?? [])),
            Set(all.filter { $0.source == nil }.map(\.session)),
            Set(all.compactMap(\.source))
        )
    }

    func delete(_ id: UUID) throws {
        try FileManager.default.removeItem(at: folder(id))
    }

    func messages(_ id: UUID) -> [ChatItem] {
        guard let data = try? Data(contentsOf: chat(id)) else { return [] }
        // Item by item, so a kind of entry this version no longer has does not lose the conversation.
        let items = (try? JSONDecoder().decode([Readable].self, from: data)) ?? []
        return items.compactMap(\.item)
    }

    private struct Readable: Decodable {
        let item: ChatItem?

        init(from decoder: any Decoder) {
            item = try? ChatItem(from: decoder)
        }
    }

    func save(_ messages: [ChatItem], for id: UUID) throws {
        try JSONEncoder().encode(messages).write(to: chat(id), options: .atomic)
    }
}
