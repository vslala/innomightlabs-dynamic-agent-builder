import Darwin
import Foundation

/// Aura run by an agent as its tool server: a pipe from the agent's standard input and output to
/// the app's socket. No window, no app: it returns only by exiting.
enum MCPBridge {
    static let flag = "--aura-mcp-bridge"
    static let socketVariable = "AURA_MCP_SOCKET"
    static let tokenVariable = "AURA_MCP_TOKEN"

    static func run() -> Never {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment[socketVariable], let token = environment[tokenVariable],
              let socket = try? UnixSocket.connection(to: path),
              UnixSocket.write(Data((token + "\n").utf8), to: socket) else { exit(1) }
        Thread.detachNewThread {
            UnixSocket.readAll(from: STDIN_FILENO) { UnixSocket.write($0, to: socket) }
            exit(0)
        }
        UnixSocket.readAll(from: socket) { UnixSocket.write($0, to: STDOUT_FILENO) }
        exit(0)
    }
}
