import AgentKit
import Foundation

/// Tools that belong together. A new capability is a new group in the toolbox's list.
struct ToolGroup {
    let name: String
    /// What the group is for, in one line: all an agent reads until it needs more.
    let summary: String
    let tools: [AuraTool]
}

/// Keeps an agent's context small however many tools there are: it sees an index of groups, reads
/// the details of the ones it needs, and calls them by name. Works with any agent that can call a
/// tool, with no need for the tool list to change while it runs.
@MainActor
struct ToolCatalogue {
    let groups: [ToolGroup]

    func tool(named name: String) -> AuraTool? {
        groups.lazy.flatMap(\.tools).first { $0.name == name }
    }

    var index: String {
        groups.map { "\($0.name): \($0.summary)\n  \($0.tools.map(\.name).joined(separator: ", "))" }.joined(separator: "\n")
    }

    var tools: [AuraTool] { [find, use] }

    private var find: AuraTool {
        AuraTool(
            "find_tools",
            "Aura's tools, by group. Name groups or tools to read their arguments; then call them with use_tool. "
                + "With nothing, lists the groups again.\n" + index,
            properties: [
                "groups": ["type": "array", "items": ["type": "string"]],
                "names": ["type": "array", "items": ["type": "string"]],
            ]
        ) { [self] arguments in
            let wanted = Set((arguments["groups"]?.array ?? []).compactMap(\.string))
            let named = Set((arguments["names"]?.array ?? []).compactMap(\.string))
            let unknown = wanted.subtracting(groups.map(\.name)).union(named.filter { tool(named: $0) == nil })
            if !unknown.isEmpty {
                return .failure("There is no \(unknown.sorted().joined(separator: ", ")). Groups:\n\(index)")
            }
            guard !wanted.isEmpty || !named.isEmpty else { return .text(index) }
            let found = groups.flatMap { group in group.tools.filter { wanted.contains(group.name) || named.contains($0.name) } }
            return .json(found.map { Described(name: $0.name, description: $0.description, arguments: $0.inputSchema) })
        }
    }

    private var use: AuraTool {
        AuraTool(
            "use_tool", "Call a tool from find_tools.",
            properties: ["name": ["type": "string"], "arguments": ["type": "object"]], required: ["name"]
        ) { [self] arguments in
            let name = arguments["name"]?.string ?? ""
            guard let tool = tool(named: name) else {
                return .failure("There is no tool named \(name). Groups:\n\(index)")
            }
            return try await tool.call(Self.arguments(of: arguments))
        }
    }

    /// The arguments given to `use_tool`. Some agents send the object as a string of JSON.
    static func arguments(of call: JSONValue) -> JSONValue {
        switch call["arguments"] {
        case .string(let text): (try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))) ?? [:]
        case .some(let value): value
        case nil: [:]
        }
    }

    private struct Described: Encodable {
        let name: String
        let description: String
        let arguments: JSONValue
    }
}
