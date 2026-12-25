import Darwin
import Foundation

/// A child process that talks in newline-delimited messages. It leads its own process group, so
/// terminating it also takes down whatever it started (agents run shells and MCP servers).
/// `Process` cannot set the group, hence `posix_spawn`.
public final class LineProcess: @unchecked Sendable {
    public struct LaunchFailed: Error { public let code: Int32 }

    /// Finishes when the process closes its output.
    public let lines: AsyncStream<Data>
    private let pid: pid_t
    private let input: FileHandle
    private let lock = NSLock()
    private var exited = false

    public init(executable: URL, arguments: [String], environment: [String: String], directory: URL) throws {
        let stdin = Pipe(), stdout = Pipe()

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, stdin.fileHandleForReading.fileDescriptor, STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&actions, stdout.fileHandleForWriting.fileDescriptor, STDOUT_FILENO)
        // Agent stderr can quote prompts and page text, so it is dropped rather than logged.
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addchdir_np(&actions, directory.path)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawnattr_setpgroup(&attributes, 0)

        let argv = ([executable.path] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }

        var spawned: pid_t = 0
        let status = posix_spawn(&spawned, executable.path, &actions, &attributes, argv, envp)
        guard status == 0 else { throw LaunchFailed(code: status) }
        let child = spawned
        pid = child
        try? stdin.fileHandleForReading.close()
        try? stdout.fileHandleForWriting.close()
        input = stdin.fileHandleForWriting
        // Writing to a child that has died must fail, not kill the app with SIGPIPE.
        _ = fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1)

        let (stream, continuation) = AsyncStream<Data>.makeStream()
        lines = stream
        let output = stdout.fileHandleForReading
        Thread.detachNewThread {
            var buffer = Data()
            while true {
                let chunk = output.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let newline = buffer.firstIndex(of: 10) {
                    continuation.yield(Data(buffer[buffer.startIndex..<newline]))
                    buffer.removeSubrange(buffer.startIndex...newline)
                }
            }
            continuation.finish()
        }
        Thread.detachNewThread { [weak self] in
            var status: Int32 = 0
            while waitpid(child, &status, 0) == -1 && errno == EINTR {}
            // Anything it left behind still holds the output pipe open.
            killpg(child, SIGKILL)
            self?.markExited()
        }
    }

    deinit { terminate() }

    public func write(_ line: Data) throws {
        try input.write(contentsOf: line + Data([10]))
    }

    public func terminate() {
        lock.lock()
        defer { lock.unlock() }
        guard !exited else { return }
        killpg(pid, SIGTERM)
        let group = pid
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [weak self] in
            if self?.hasExited == false { killpg(group, SIGKILL) }
        }
    }

    private var hasExited: Bool {
        lock.lock()
        defer { lock.unlock() }
        return exited
    }

    private func markExited() {
        lock.lock()
        defer { lock.unlock() }
        exited = true
    }
}
