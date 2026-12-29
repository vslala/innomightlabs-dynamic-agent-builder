import AgentKit
import Foundation

/// The parts of the Model Context Protocol an agent needs to use tools: initialise, list, call.
@MainActor
struct MCPProtocol {
    let tools: [AuraTool]
    let instructions: String
    /// Told of each call; returns what to do with its result.
    var observe: (String, JSONValue) -> (ToolResult) -> Void = { _, _ in { _ in } }

    /// - Returns: the reply, or nil for a notification, which takes none.
    func reply(to message: JSONValue) async -> JSONValue? {
        guard let id = message["id"], let method = message["method"]?.string else { return nil }
        let result: JSONValue
        switch method {
        case "initialize":
            result = [
                "protocolVersion": message["params"]?["protocolVersion"] ?? "2025-06-18",
                "capabilities": ["tools": [:]],
                "serverInfo": ["name": "aura", "version": "1"],
                "instructions": .string(instructions),
            ]
        case "ping":
            result = [:]
        case "tools/list":
            result = ["tools": .array(tools.map {
                ["name": .string($0.name), "description": .string($0.description), "inputSchema": $0.inputSchema]
            })]
        case "tools/call":
            let done = observe(message["params"]?["name"]?.string ?? "", message["params"]?["arguments"] ?? [:])
            let outcome = await call(message["params"])
            done(outcome)
            result = encode(outcome)
        default:
            return ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found"]]
        }
        return ["jsonrpc": "2.0", "id": id, "result": result]
    }

    private func call(_ params: JSONValue?) async -> ToolResult {
        let name = params?["name"]?.string ?? ""
        guard let tool = tools.first(where: { $0.name == name }) else {
            return .failure("There is no tool named \(name).")
        }
        let arguments = params?["arguments"] ?? [:]
        if case .object(let given) = arguments, case .object(let allowed)? = tool.inputSchema["properties"],
           let unknown = given.keys.first(where: { allowed[$0] == nil }) {
            return .failure("\(name) takes no argument named \(unknown).")
        }
        do {
            return try await tool.run(arguments)
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    private func encode(_ result: ToolResult) -> JSONValue {
        [
            "content": .array(result.content.map { content in
                switch content {
                case .text(let text): ["type": "text", "text": .string(text)]
                case .image(let data, let mimeType):
                    ["type": "image", "data": .string(data.base64EncodedString()), "mimeType": .string(mimeType)]
                }
            }),
            "isError": .bool(result.isError),
        ]
    }
}
