import Foundation

public struct RPCError: Error, Equatable, Sendable {
    public let code: Int
    public let message: String
    public init(code: Int, message: String) {
        self.code = code
        self.message = message
    }
    public static let methodNotFound = RPCError(code: -32601, message: "Method not found")
}

/// What the other side of the connection sends on its own initiative.
public protocol RPCHandler: Sendable {
    func notification(_ method: String, _ params: JSONValue) async
    func request(_ method: String, _ params: JSONValue) async throws -> JSONValue
}

/// JSON-RPC 2.0 over a `LineProcess`, in both directions.
public actor JSONRPCPeer {
    private let process: LineProcess
    private var pending: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var nextID = 0
    private var closed = false

    public init(process: LineProcess) {
        self.process = process
    }

    /// Call once, before the first `call`.
    public func start(handler: any RPCHandler) {
        let lines = process.lines
        Task {
            for await line in lines {
                await receive(line, handler)
            }
            disconnect()
        }
    }

    public func call(_ method: String, _ params: JSONValue, timeout: Duration? = nil) async throws -> JSONValue {
        guard !closed else { throw AgentError.disconnected }
        nextID += 1
        let id = nextID
        let expiry = timeout.map { limit in
            Task {
                try await Task.sleep(for: limit)
                finish(id, .failure(AgentError.timedOut))
            }
        }
        defer { expiry?.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            do { try write(["jsonrpc": "2.0", "id": .int(id), "method": .string(method), "params": params]) }
            catch { finish(id, .failure(AgentError.disconnected)) }
        }
    }

    public func notify(_ method: String, _ params: JSONValue) {
        try? write(["jsonrpc": "2.0", "method": .string(method), "params": params])
    }

    public func close() {
        process.terminate()
        disconnect()
    }

    private func disconnect() {
        closed = true
        pending.keys.forEach { finish($0, .failure(AgentError.disconnected)) }
    }

    private func finish(_ id: Int, _ result: Result<JSONValue, Error>) {
        pending.removeValue(forKey: id)?.resume(with: result)
    }

    private func write(_ message: JSONValue) throws {
        try process.write(JSONEncoder().encode(message))
    }

    private func receive(_ line: Data, _ handler: any RPCHandler) async {
        // Some CLIs print warnings on stdout. They are not messages.
        guard let message = try? JSONDecoder().decode(JSONValue.self, from: line) else { return }
        let params = message["params"] ?? .null
        if let method = message["method"]?.string {
            if let id = message["id"] {
                // Answered off the read loop: a permission request waits for the person.
                Task { await answer(id, method, params, handler) }
            } else {
                // Awaited, so updates arrive in order and before the response that follows them.
                await handler.notification(method, params)
            }
        } else if let id = message["id"]?.int {
            if let error = message["error"] {
                let detail = error["data"]?["message"]?.string ?? error["message"]?.string ?? "Unknown error"
                finish(id, .failure(RPCError(code: error["code"]?.int ?? 0, message: detail)))
            } else {
                finish(id, .success(message["result"] ?? .null))
            }
        }
    }

    private func answer(_ id: JSONValue, _ method: String, _ params: JSONValue, _ handler: any RPCHandler) async {
        do {
            let result = try await handler.request(method, params)
            try? write(["jsonrpc": "2.0", "id": id, "result": result])
        } catch {
            let failure = error as? RPCError ?? RPCError(code: -32603, message: "Internal error")
            try? write(["jsonrpc": "2.0", "id": id,
                        "error": ["code": .int(failure.code), "message": .string(failure.message)]])
        }
    }
}
