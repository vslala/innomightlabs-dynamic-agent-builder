import AgentKit
import Foundation

/// Something an agent can get from a tool call.
enum ToolContent: Equatable, Sendable {
    case text(String)
    case image(Data, mimeType: String)
}

struct ToolResult: Equatable, Sendable {
    var content: [ToolContent]
    var isError = false

    static func text(_ text: String) -> ToolResult { ToolResult(content: [.text(text)]) }

    static func json(_ value: some Encodable) -> ToolResult {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { return .failure("The result could not be encoded.") }
        return .text(String(decoding: data, as: UTF8.self))
    }

    /// The agent reads this to correct itself, so it says what was wrong and what to do.
    static func failure(_ message: String) -> ToolResult { ToolResult(content: [.text(message)], isError: true) }
}

/// One capability Aura offers an agent.
struct AuraTool {
    let name: String
    let description: String
    /// JSON Schema of the arguments.
    let inputSchema: JSONValue
    let run: @MainActor (JSONValue) async throws -> ToolResult

    init(
        _ name: String, _ description: String, properties: [String: JSONValue] = [:], required: [String] = [],
        run: @escaping @MainActor (JSONValue) async throws -> ToolResult
    ) {
        self.name = name
        self.description = description
        inputSchema = [
            "type": "object", "properties": .object(properties),
            "required": .array(required.map { .string($0) }), "additionalProperties": false,
        ]
        self.run = run
    }

    /// Runs the tool, first refusing arguments it does not take.
    @MainActor
    func call(_ arguments: JSONValue) async throws -> ToolResult {
        if case .object(let given) = arguments, case .object(let allowed)? = inputSchema["properties"],
           let unknown = given.keys.first(where: { allowed[$0] == nil }) {
            return .failure("\(name) takes no argument named \(unknown). It takes: \(allowed.keys.sorted().joined(separator: ", ")).")
        }
        return try await run(arguments)
    }
}
