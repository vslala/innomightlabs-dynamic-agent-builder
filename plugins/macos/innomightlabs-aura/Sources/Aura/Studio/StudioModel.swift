import AgentKit
import Combine
import Foundation

/// The studio's projects, and what every project shares: the browser engine, the recorders and the
/// choice of agent.
@MainActor
final class StudioModel: ObservableObject {
    static let untitled = "New video"

    @Published private(set) var projects: [StudioProject]
    @Published var selectedID: UUID?
    @Published private(set) var agentReadiness: AgentReadiness?
    @Published private(set) var isSigningIn = false

    let engine = BrowserEngineInstaller()
    /// The person's recorder, which the menu bar drives too.
    let recorder: RecordingController
    let takes: TakeLibrary
    /// The window gets out of the picture while the person records from it.
    var onRecordingStarted: () -> Void = {}

    private let store: ProjectStore
    /// Films the agent's takes, so it can do that while the person records.
    private let takeRecorder = RecordingController()
    private let vault = KeychainCredentialStore()
    private let agents: AgentSelection
    private var sessions: [UUID: ProjectSession] = [:]
    /// The project whose Record button started the current recording.
    private var recordingInto: UUID?
    private var changes: Set<AnyCancellable> = []

    init(
        takes: TakeLibrary, recorder: RecordingController,
        store: ProjectStore = ProjectStore(), agents: AgentSelection = AgentSelection()
    ) {
        self.takes = takes
        self.recorder = recorder
        self.store = store
        self.agents = agents
        projects = store.list()
        selectedID = projects.first?.id
        engine.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &changes)
        NotificationCenter.default.publisher(for: AgentSelection.changed)
            .sink { [weak self] _ in Task { await self?.checkAgent() } }
            .store(in: &changes)
    }

    var agentName: String { agents.backend?.displayName ?? "Agent" }

    var selected: ProjectSession? {
        guard let id = selectedID, let project = projects.first(where: { $0.id == id }) else { return nil }
        return session(for: project)
    }

    private func session(for project: StudioProject) -> ProjectSession {
        if let session = sessions[project.id] { return session }
        let session = ProjectSession(
            project: project, store: store, takes: takes, backend: { [agents] in agents.backend },
            makeToolbox: { [store, takes, engine, takeRecorder, vault] current, timeline in
                let profile = store.browserProfile(project.id)
                return StudioToolbox(
                    project: current, store: store,
                    producer: VideoProducer(engine: engine, recorder: takeRecorder, vault: vault), vault: vault,
                    explorer: BrowserExplorer(
                        profile: WebBrowser.profile(otherwise: profile), pages: store.pagesFolder(project.id),
                        preview: store.liveView(project.id), personalBrowser: { WebBrowser.current }
                    ) { try engine.browser(for: WebBrowser.current) },
                    timeline: timeline,
                    animator: AnimationProducer(
                        browser: { try engine.browser() }, library: takes.assets, sounds: takes.sounds,
                        recordings: takes.directory)
                )
            },
            changed: { [weak self] changed in
                guard let self, let index = projects.firstIndex(where: { $0.id == changed.id }) else { return }
                projects[index] = changed
            }
        )
        sessions[project.id] = session
        return session
    }

    func createProject(titled title: String = StudioModel.untitled) {
        guard let project = try? store.create(title: title) else { return }
        projects.insert(project, at: 0)
        selectedID = project.id
    }

    /// Deletes a project and the copies it made. The person's own recordings and the agent's takes
    /// stay in Movies/Aura unless `recordingsToo`.
    func delete(_ id: UUID, recordingsToo: Bool) {
        let session = sessions.removeValue(forKey: id)
        projects.removeAll { $0.id == id }
        if selectedID == id { selectedID = projects.first?.id }
        // Recordings another project was also made from are kept.
        let shared = projects.reduce(into: Set<String>()) { $0.formUnion(store.recordings(of: $1.id).sources) }
        Task { [store, takes] in
            // Its recorder and browser stop writing into the folder first.
            await session?.close()
            let own = store.recordings(of: id)
            var doomed = own.copies
            if recordingsToo { doomed.formUnion(own.takes.union(own.sources).subtracting(shared)) }
            for recording in doomed {
                guard let folder = try? SessionFolder.recorded(recording, in: takes.directory) else { continue }
                takes.discard(recording)
                try? FileManager.default.removeItem(at: folder.rootURL)
            }
            try? store.delete(id)
        }
    }

    // MARK: - Recordings

    /// The person's recordings, newest first: not the copies and takes projects made.
    var ownRecordings: [SessionFolder] {
        let made = projects.reduce(into: Set<String>()) {
            let own = store.recordings(of: $1.id)
            $0.formUnion(own.copies.union(own.takes))
        }
        return SessionFolder.existingSessions(in: takes.directory).filter { !made.contains($0.id) }
    }

    /// Shows the project a recording belongs to, or makes one for it.
    func open(recording folder: SessionFolder) {
        let owner = projects.first {
            let own = store.recordings(of: $0.id)
            return own.copies.contains(folder.id) || own.takes.contains(folder.id) || own.sources.contains(folder.id)
        }
        if let owner {
            selectedID = owner.id
        } else {
            createProject(titled: ReviewViewModel.title(of: folder))
            selected?.addRecording(folder)
        }
    }

    /// Records, to add what is recorded to a project as a scene.
    func record(_ request: RecordingRequest, into project: UUID) async {
        recordingInto = project
        await recorder.start(request)
        if recorder.state == .idle {
            recordingInto = nil
        } else {
            onRecordingStarted()
        }
    }

    /// A recording finished, from the window or the menu bar.
    func recorded(_ folder: SessionFolder) {
        if let project = projects.first(where: { $0.id == recordingInto }) {
            selectedID = project.id
            session(for: project).addRecording(folder)
        } else {
            open(recording: folder)
        }
        recordingInto = nil
    }

    // MARK: - Agent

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
