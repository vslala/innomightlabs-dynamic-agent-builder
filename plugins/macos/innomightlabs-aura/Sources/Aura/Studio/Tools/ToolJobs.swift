import Foundation

/// Long work behind a tool call. Agents give up on a call after about a minute, so recording and
/// editing return at once with a job id, and the agent asks after it.
@MainActor
final class ToolJobs {
    enum Status: String, Encodable {
        case running, waiting_for_person, done, failed
    }

    struct Snapshot: Encodable {
        let job_id: String
        var status: Status
        var progress: String
        var result: String?
    }

    /// Under the agent's own call timeout.
    static let longestWait: TimeInterval = 40

    private var jobs: [String: Snapshot] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]

    var isBusy: Bool { jobs.values.contains { $0.status == .running || $0.status == .waiting_for_person } }

    func start(
        _ work: @escaping @MainActor (_ progress: @escaping (Status, String) -> Void) async throws -> String
    ) -> Snapshot {
        let id = "job-\(jobs.count + 1)"
        jobs[id] = Snapshot(job_id: id, status: .running, progress: "Starting")
        tasks[id] = Task { [weak self] in
            do {
                let result = try await work { status, progress in
                    self?.jobs[id]?.status = status
                    self?.jobs[id]?.progress = progress
                }
                self?.jobs[id] = Snapshot(job_id: id, status: .done, progress: "Finished", result: result)
            } catch {
                self?.jobs[id] = Snapshot(job_id: id, status: .failed, progress: error.localizedDescription)
            }
        }
        return jobs[id]!
    }

    /// Waits until the job ends or `seconds` pass, whichever is first.
    func wait(_ id: String, seconds: TimeInterval) async -> Snapshot? {
        let deadline = ContinuousClock.now + .seconds(min(max(seconds, 0), Self.longestWait))
        while let job = jobs[id], job.status != .done, job.status != .failed, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(250))
        }
        return jobs[id]
    }

    var running: [String] {
        jobs.values.filter { $0.status != .done && $0.status != .failed }.map(\.job_id).sorted()
    }

    /// Waits for a job however long it takes.
    func outcome(_ id: String) async -> Snapshot? {
        await tasks[id]?.value
        return jobs[id]
    }

    func cancelAll() {
        tasks.values.forEach { $0.cancel() }
    }
}
