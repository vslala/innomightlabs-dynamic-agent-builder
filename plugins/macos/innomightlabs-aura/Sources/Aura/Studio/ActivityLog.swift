import Foundation

/// One thing the agent did, as the action panel shows it.
struct AgentActivity: Identifiable, Codable, Equatable, Sendable {
    enum Status: String, Codable, Sendable {
        case running, done, failed
    }

    var id = UUID()
    var time = Date()
    var title: String
    var detail: String
    var status = Status.running
    var result: String?
}

/// The agent's actions, live, and kept with the project.
@MainActor
final class ActivityLog: ObservableObject {
    @Published private(set) var entries: [AgentActivity] = []
    private let file: URL
    private static let kept = 500

    init(file: URL) {
        self.file = file
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([AgentActivity].self, from: data) {
            entries = saved
            // Nothing is still running after a relaunch.
            for index in entries.indices where entries[index].status == .running { entries[index].status = .failed }
        }
    }

    @discardableResult
    func start(_ title: String, detail: String = "") -> UUID {
        let entry = AgentActivity(title: title, detail: detail)
        entries.append(entry)
        if entries.count > Self.kept { entries.removeFirst(entries.count - Self.kept) }
        save()
        return entry.id
    }

    func update(_ id: UUID, detail: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }), entries[index].detail != detail else { return }
        entries[index].detail = detail
    }

    func finish(_ id: UUID, failed: Bool, result: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].status = failed ? .failed : .done
        entries[index].result = String(result.prefix(600))
        save()
    }

    private func save() {
        try? JSONEncoder().encode(entries).write(to: file, options: .atomic)
    }
}
