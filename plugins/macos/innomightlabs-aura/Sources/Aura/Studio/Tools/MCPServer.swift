import AgentKit
import Darwin
import Foundation

/// Serves Aura's tools to one project's agent over a private socket. The first line a connection
/// sends must be the session's token.
final class MCPServer: @unchecked Sendable {
    let socketPath: String
    let token = UUID().uuidString
    private let listener: Int32
    private let handle: @Sendable (JSONValue) async -> JSONValue?

    init(handle: @escaping @Sendable (JSONValue) async -> JSONValue?) throws {
        // Short on purpose: a socket path is limited to 104 bytes.
        socketPath = NSTemporaryDirectory() + "aura-\(UUID().uuidString.prefix(8)).sock"
        listener = try UnixSocket.listener(at: socketPath)
        self.handle = handle
        Thread.detachNewThread { [listener, weak self] in
            while true {
                let client = accept(listener, nil, nil)
                guard client >= 0 else { return }
                guard let self else { close(client); return }
                self.serve(client)
            }
        }
    }

    /// Not `deinit`: the accept thread holds no reference, so the owner says when it is over.
    func stop() {
        shutdown(listener, SHUT_RDWR)
        close(listener)
        unlink(socketPath)
    }

    /// The command line an agent starts to reach this server: Aura itself, as a bridge.
    var bridge: MCPServerConfig {
        MCPServerConfig(
            name: "aura",
            command: Bundle.main.executableURL!.path,
            arguments: [MCPBridge.flag],
            environment: [MCPBridge.socketVariable: socketPath, MCPBridge.tokenVariable: token]
        )
    }

    private func serve(_ client: Int32) {
        var on: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let token = token, handle = handle
        Thread.detachNewThread {
            let writing = NSLock()
            var pending = Data()
            var authorised = false
            UnixSocket.readAll(from: client) { data in
                pending += data
                while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
                    let line = Data(pending[pending.startIndex..<newline])
                    pending = Data(pending[pending.index(after: newline)...])
                    if !authorised {
                        guard String(decoding: line, as: UTF8.self) == token else { return false }
                        authorised = true
                        continue
                    }
                    guard let message = try? JSONDecoder().decode(JSONValue.self, from: line) else { continue }
                    // Each in its own task: a slow call must not hold up the agent's next one.
                    Task {
                        guard let reply = await handle(message), var out = try? JSONEncoder().encode(reply) else { return }
                        out.append(UInt8(ascii: "\n"))
                        writing.withLock { _ = UnixSocket.write(out, to: client) }
                    }
                }
                return true
            }
            writing.withLock { _ = close(client) }
        }
    }
}
