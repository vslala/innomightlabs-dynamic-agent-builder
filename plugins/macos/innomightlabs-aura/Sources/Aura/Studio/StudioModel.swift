import AgentKit
import Combine
import Foundation

/// The studio's projects, and what every project shares: the browser engine, the recorder and the
/// choice of agent.
@MainActor
final class StudioModel: ObservableObject {
    static let untitled = "New video"

    @Published private(set) var projects: [StudioProject]
    @Published var selectedID: UUID?
    @Published private(set) var agentReadiness: AgentReadiness?
    @Published private(set) var isSigningIn = false

    let engine = BrowserEngineInstaller()
    private let store: ProjectStore
    private let recorder = RecordingController()
    private let vault = KeychainCredentialStore()
    private let agents: AgentSelection
    private let takes: TakeLibrary
    private let openRecording: (SessionFolder) -> Void
    private var sessions: [UUID: ProjectSession] = [:]
    private var engineChanges: AnyCancellable?

    init(
        takes: TakeLibrary, openRecording: @escaping (SessionFolder) -> Void,
        store: ProjectStore = ProjectStore(), agents: AgentSelection = AgentSelection()
    ) {
        self.takes = takes
        self.openRecording = openRecording
        self.store = store
        self.agents = agents
        projects = store.list()
        selectedID = projects.first?.id
        engineChanges = engine.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
    }

    var agentName: String { agents.backend?.displayName ?? "Agent" }

    var selected: ProjectSession? {
        guard let id = selectedID, let project = projects.first(where: { $0.id == id }) else { return nil }
        if let session = sessions[id] { return session }
        let session = ProjectSession(
            project: project, store: store, takes: takes, backend: { [agents] in agents.backend },
            makeToolbox: { [store, engine, recorder, vault] current, timeline in
                let profile = store.browserProfile(project.id)
                return StudioToolbox(
                    project: current, store: store,
                    producer: VideoProducer(engine: engine, recorder: recorder, vault: vault), vault: vault,
                    explorer: BrowserExplorer(
                        profile: profile, pages: store.pagesFolder(project.id), preview: store.liveView(project.id)
                    ) { try engine.browser() },
                    timeline: timeline
                )
            },
            openRecording: openRecording,
            changed: { [weak self] changed in
                guard let self, let index = projects.firstIndex(where: { $0.id == changed.id }) else { return }
                projects[index] = changed
            }
        )
        sessions[id] = session
        return session
    }

    func createProject() {
        guard let project = try? store.create(title: Self.untitled) else { return }
        projects.insert(project, at: 0)
        selectedID = project.id
    }

    func delete(_ id: UUID) {
        let session = sessions.removeValue(forKey: id)
        Task { [store] in
            // Its recorder and browser stop writing into the folder first.
            await session?.close()
            try? store.delete(id)
        }
        projects.removeAll { $0.id == id }
        if selectedID == id { selectedID = projects.first?.id }
    }

    func checkAgent() async {
        agentReadiness = nil
        agentReadiness = await agents.backend?.readiness() ?? .notInstalled
    }

    /// Opens the agent's sign-in in a browser, so only call it from a click.
    func signInToAgent() async {
        isSigningIn = true
        try? await agents.backend?.signIn()
        isSigningIn = false
        await checkAgent()
    }

    func shutdown() async {
        for session in sessions.values { await session.close() }
    }
}
