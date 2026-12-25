import Foundation

/// Runs one action after a quiet spell, which is how a loaded speech model is let go: it holds
/// gigabytes, so it is not kept for the life of the app.
struct IdleTimer {
    static let beforeUnloadingModel: Duration = .seconds(300)

    private var task: Task<Void, Never>?

    mutating func cancel() {
        task?.cancel()
    }

    mutating func restart(
        after delay: Duration = IdleTimer.beforeUnloadingModel,
        _ action: @escaping @Sendable () async -> Void
    ) {
        task?.cancel()
        task = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await action()
        }
    }
}
