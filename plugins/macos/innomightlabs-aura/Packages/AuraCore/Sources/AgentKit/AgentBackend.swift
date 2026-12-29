import Foundation

/// A way of reaching an agent. The UI picks one of these and never learns which protocol it speaks.
public protocol AgentBackend: Sendable {
    var id: String { get }
    var displayName: String { get }
    /// Never throws: the result is what the picker shows.
    func readiness() async -> AgentReadiness
    /// Interactive. It may open a browser, so call it only when the person asks to sign in.
    func signIn() async throws
    func openSession(_ request: SessionRequest) async throws -> any AgentSession
}

public protocol AgentSession: Sendable {
    /// Persisted with the project and passed back in `SessionRequest.resuming`.
    var resumeToken: String? { get }
    func send(_ prompt: AgentPrompt) -> AsyncThrowingStream<AgentEvent, Error>
    func cancel() async
    func close() async
}

public enum AgentReadiness: Equatable, Sendable {
    case ready
    case notInstalled
    case needsSignIn(hint: String)
    /// Something has to be filled in first, in settings.
    case needsSetup(hint: String)
    case failed(String)
}

public enum AgentError: LocalizedError, Equatable {
    case notInstalled
    case signInRequired(hint: String)
    case busy
    case disconnected
    case timedOut
    case refused(code: Int, message: String)

    public var errorDescription: String? {
        switch self {
        case .notInstalled: "The agent is not installed."
        case .signInRequired(let hint): "The agent needs you to sign in. \(hint)"
        case .busy: "The agent is still answering the previous message."
        case .disconnected: "The agent stopped unexpectedly."
        case .timedOut: "The agent did not answer in time."
        case .refused(_, let message): "The agent refused the request: \(message)"
        }
    }
}

public struct SessionRequest: Sendable {
    /// The agent's working directory. It must be a folder Aura owns: providers may trust it.
    public var workspace: URL
    public var mcpServers: [MCPServerConfig]
    public var instructions: String?
    public var resuming: String?

    public init(workspace: URL, mcpServers: [MCPServerConfig] = [], instructions: String? = nil, resuming: String? = nil) {
        self.workspace = workspace
        self.mcpServers = mcpServers
        self.instructions = instructions
        self.resuming = resuming
    }
}

public struct MCPServerConfig: Equatable, Sendable {
    public var name: String
    public var command: String
    public var arguments: [String]
    public var environment: [String: String]

    public init(name: String, command: String, arguments: [String] = [], environment: [String: String] = [:]) {
        self.name = name
        self.command = command
        self.arguments = arguments
        self.environment = environment
    }
}

public struct AgentPrompt: Sendable {
    public var text: String
    public init(_ text: String) { self.text = text }
}

public enum AgentEvent: Sendable {
    case text(String)
    case thought(String)
    case plan([PlanEntry])
    case tool(ToolActivity)
    case permission(PermissionRequest)
    case finished(StopReason)
}

public struct PlanEntry: Equatable, Sendable {
    public let content: String
    public let status: String
    public init(content: String, status: String) {
        self.content = content
        self.status = status
    }
}

/// A tool call starting or changing. Updates carry only what changed, so the other fields are nil.
public struct ToolActivity: Equatable, Sendable {
    public let id: String
    public let title: String?
    public let status: String?
    public init(id: String, title: String?, status: String?) {
        self.id = id
        self.title = title
        self.status = status
    }
}

/// A tool offered by a server the client gave the agent.
public struct ToolReference: Equatable, Sendable {
    public let server: String
    public let name: String
    public init(server: String, name: String) {
        self.server = server
        self.name = name
    }
}

public struct PermissionRequest: Sendable {
    public struct Option: Equatable, Sendable {
        public let id: String
        public let name: String
        /// `allow_once`, `allow_always`, `reject_once` or `reject_always`.
        public let kind: String
        public init(id: String, name: String, kind: String) {
            self.id = id
            self.name = name
            self.kind = kind
        }
    }

    public let title: String
    /// The server tool being called, when the agent says. Nil for its own tools.
    public let tool: ToolReference?
    /// The whole input, so the person sees the full command they are allowing.
    public let detail: String
    public let options: [Option]
    private let answer: @Sendable (String?) async -> Void

    public init(title: String, tool: ToolReference? = nil, detail: String, options: [Option],
                answer: @escaping @Sendable (String?) async -> Void) {
        self.tool = tool
        self.title = title
        self.detail = detail
        self.options = options
        self.answer = answer
    }

    /// Nil cancels the request.
    public func respond(_ optionID: String?) async { await answer(optionID) }
}

public enum StopReason: String, Sendable {
    case endTurn = "end_turn"
    case maxTokens = "max_tokens"
    case maxTurnRequests = "max_turn_requests"
    case refusal
    case cancelled
}
