import AgentACP
import AgentKit
import Foundation

/// Which agent the person chose. Anything that needs an agent asks here.
struct AgentSelection {
    private static let key = "Aura.agentProvider"

    /// Every agent Aura can drive. A new ACP provider appears here without a change.
    let backends: [any AgentBackend]
    private let defaults: UserDefaults

    init(backends: [any AgentBackend] = ACPProviders.all.map { ACPBackend(provider: $0) },
         defaults: UserDefaults = .standard) {
        self.backends = backends
        self.defaults = defaults
    }

    /// Falls back to the first agent when nothing, or an agent since removed, is stored.
    var backend: (any AgentBackend)? {
        let stored = defaults.string(forKey: Self.key)
        return backends.first { $0.id == stored } ?? backends.first
    }

    func select(_ id: String) {
        defaults.set(id, forKey: Self.key)
    }
}
