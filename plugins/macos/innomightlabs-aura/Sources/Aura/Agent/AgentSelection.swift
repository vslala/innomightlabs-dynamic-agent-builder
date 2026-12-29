import AgentACP
import AgentKit
import Foundation

/// Which agent the person chose. Anything that needs an agent asks here.
struct AgentSelection {
    private static let key = "Aura.agentProvider"
    /// Posted when the chosen agent, or what it needs to work, changes.
    static let changed = Notification.Name("aura.agentChanged")

    /// Every agent Aura can drive. A new ACP provider appears here without a change.
    let backends: [any AgentBackend]
    private let defaults: UserDefaults

    /// Every agent Aura starts is confined to the project it is working on.
    static var confinement: Confinement {
        Confinement(
            home: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Aura/Agent", isDirectory: true),
            // The agent starts Aura itself to reach its tools.
            readable: [Bundle.main.bundleURL])
    }

    init(backends: [any AgentBackend] = ACPProviders.all.map { ACPBackend(provider: $0, confinement: Self.confinement) }
            + [InnomightLabsAgent()],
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
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }
}
