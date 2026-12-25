import AgentKit
import Foundation

@MainActor
final class AgentPickerViewModel: ObservableObject {
    struct Agent: Identifiable, Equatable {
        let id: String
        let name: String
        /// Nil while the check is running.
        var readiness: AgentReadiness?
        var isSigningIn = false
        var signInFailure: String?
    }

    @Published private(set) var agents: [Agent]
    @Published private(set) var selectedID: String?
    private let selection: AgentSelection

    init(selection: AgentSelection = AgentSelection()) {
        self.selection = selection
        agents = selection.backends.map { Agent(id: $0.id, name: $0.displayName) }
        selectedID = selection.backend?.id
    }

    func select(_ id: String) {
        selection.select(id)
        selectedID = id
    }

    func refresh() async {
        for backend in selection.backends { await check(backend) }
    }

    /// Opens the provider's sign-in, so only ever call it from a click.
    func signIn(_ id: String) async {
        guard let backend = backend(id) else { return }
        update(id) { $0.isSigningIn = true; $0.signInFailure = nil }
        do { try await backend.signIn() }
        catch { update(id) { $0.signInFailure = error.localizedDescription } }
        update(id) { $0.isSigningIn = false }
        await check(backend)
    }

    private func check(_ backend: any AgentBackend) async {
        update(backend.id) { $0.readiness = nil }
        let readiness = await backend.readiness()
        update(backend.id) { $0.readiness = readiness }
    }

    private func backend(_ id: String) -> (any AgentBackend)? {
        selection.backends.first { $0.id == id }
    }

    private func update(_ id: String, _ change: (inout Agent) -> Void) {
        guard let index = agents.firstIndex(where: { $0.id == id }) else { return }
        change(&agents[index])
    }
}
