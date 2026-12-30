import AgentKit
import Foundation

/// A conversation with an agent that only takes text and gives text back.
protocol TextChat: Sendable {
    func reply(to message: String, in conversation: String) async throws -> String
}

/// An agent reached that way, such as one over Agent2Agent.
protocol TextAgent: AgentBackend {
    var chat: any TextChat { get }
}

/// Gives a text-only agent every tool Aura has: it asks for one in a fenced block, Aura runs it and
/// answers with the result in the next message, until a reply asks for nothing.
@MainActor
final class TextToolSession: AgentSession {
    /// The most text one message may carry.
    static let messageLimit = 30_000
    /// So that an agent going round in circles stops by itself.
    static let mostSteps = 60

    private let chat: any TextChat
    private let tools: MCPProtocol
    private let instructions: String
    /// Waits for anything still being filmed or exported, and says how it ended.
    private let finishJobs: () async -> String?
    private let conversation: String
    private var isIntroduced = false
    private var turn: Task<Void, Never>?

    init(
        chat: any TextChat, tools: MCPProtocol, instructions: String, conversation: String?,
        finishJobs: @escaping () async -> String? = { nil }
    ) {
        self.chat = chat
        self.tools = tools
        self.instructions = instructions
        self.conversation = conversation ?? "aura-\(UUID().uuidString)"
        self.finishJobs = finishJobs
    }

    nonisolated var resumeToken: String? { conversation }

    nonisolated func send(_ prompt: AgentPrompt) -> AsyncThrowingStream<AgentEvent, Error> {
        AsyncThrowingStream { continuation in
            Task { @MainActor in
                self.turn = Task {
                    do {
                        try await self.answer(prompt.text) { continuation.yield($0) }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
            }
        }
    }

    func cancel() async { turn?.cancel() }
    func close() async { turn?.cancel() }

    private func answer(_ prompt: String, send: (AgentEvent) -> Void) async throws {
        var message = isIntroduced ? prompt : "\(introduction)\n\n## The request\n\n\(prompt)"
        for step in 1...Self.mostSteps {
            let reply = try await chat.reply(to: message, in: conversation)
            isIntroduced = true
            try Task.checkCancellation()
            let request = ToolRequests(reply)
            if !request.said.isEmpty {
                send(.text(request.said))
                // What comes after is a new message, not more of this one.
                send(.tool(ToolActivity(id: "step-\(step)", title: nil, status: nil)))
            }
            guard !request.calls.isEmpty || request.problem != nil else { return }

            var results = request.problem.map { [$0] } ?? []
            for call in request.calls {
                let result = await run(call)
                try Task.checkCancellation()
                // Questions are on screen: the answers are the next message from the person.
                if call.tool == "ask_user", !result.failed { return }
                results.append("\(call.name) \(result.failed ? "failed" : "answered"):\n\(result.text)")
            }
            if let finished = await finishJobs() { results.append("What was still running has ended:\n\(finished)") }
            message = Self.capped("[Aura]\n" + results.joined(separator: "\n\n"))
        }
        send(.text("I stopped after \(Self.mostSteps) steps. Send a message to carry on."))
    }

    private func run(_ call: ToolRequests.Call) async -> (text: String, failed: Bool) {
        let reply = await tools.reply(to: [
            "id": 1, "method": "tools/call",
            "params": ["name": .string(call.tool), "arguments": call.arguments],
        ])
        let result = reply?["result"]
        let text = (result?["content"]?.array ?? []).map { part in
            part["text"]?.string ?? "(Aura made a picture, which you cannot see. Go by the text.)"
        }
        return (Self.capped(text.joined(separator: "\n")), result?["isError"]?.bool == true)
    }

    private static func capped(_ text: String) -> String {
        text.count <= messageLimit ? text : String(text.prefix(messageLimit)) + "\n… (cut short)"
    }

    private var introduction: String {
        let listed = tools.tools.map { tool in
            let schema = (try? JSONEncoder().encode(tool.inputSchema)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            return "### \(tool.name)\n\(tool.description)\nArguments: \(schema)"
        }
        return """
        \(instructions)

        ## How tools work here

        Aura's tools are not among your own connected tools or skills, and you need none of yours for this. To use
        an Aura tool, put a block like this in your reply, with JSON on its own lines:

        ```aura
        {"tool": "find_tools", "arguments": {"groups": ["animation"]}}
        ```

        Aura runs it and its result arrives as your next message. You may put several blocks in one reply; they run
        in order. A reply with no block ends your turn, so end that way only when the work is finished or you have
        asked the person something. You cannot see pictures or read files: judge your work by the text reports.
        Aura waits for filming and exporting itself, so there is no need to call job_status.

        \(listed.joined(separator: "\n\n"))
        """
    }
}

/// The tool calls in a reply, and what it says besides.
struct ToolRequests: Equatable {
    struct Call: Equatable {
        var tool: String
        var arguments: JSONValue

        /// The tool meant, when it is reached through the catalogue.
        var name: String { tool == "use_tool" ? arguments["name"]?.string ?? tool : tool }
    }

    private(set) var said = ""
    private(set) var calls: [Call] = []
    /// Why a block meant as a call could not be read.
    private(set) var problem: String?

    init(_ reply: String) {
        // A closing fence starts a line, which a string inside JSON cannot do.
        let fence = /```([a-zA-Z_]*)[ \t]*\r?\n([\s\S]*?)\r?\n[ \t]*```/
        var rest = reply[...]
        while let match = rest.firstMatch(of: fence) {
            said += rest[..<match.range.lowerBound]
            if let call = Self.call(String(match.2)) {
                calls.append(call)
            } else if match.1 == "aura" {
                problem = "A tool block could not be read. It must be one JSON object: "
                    + "{\"tool\": \"name\", \"arguments\": {…}}, with no line breaks inside strings."
            } else {
                said += rest[match.range]
            }
            rest = rest[match.range.upperBound...]
        }
        said += rest
        said = said.trimmingCharacters(in: .whitespacesAndNewlines)
        // Some leave the fence off a reply that is only a call.
        if calls.isEmpty, problem == nil, let call = Self.call(said) {
            calls = [call]
            said = ""
        }
    }

    private static func call(_ text: String) -> Call? {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)),
              let tool = value["tool"]?.string else { return nil }
        return Call(tool: tool, arguments: value["arguments"] ?? [:])
    }
}
